#include "dsp_chain.h"

namespace revoice::dsp {

namespace {

static_assert(std::atomic<float>::is_always_lock_free, "std::atomic<float> must be lock-free");
static_assert(std::atomic<bool>::is_always_lock_free, "std::atomic<bool> must be lock-free");

constexpr std::array<ParamSpec, RV_PARAM_COUNT> makeParamSpecs() {
  std::array<ParamSpec, RV_PARAM_COUNT> specs{};
  specs[RV_PARAM_GAIN_ENABLED] = {0.0f, 1.0f, 1.0f};
  specs[RV_PARAM_GAIN_DB] = {-20.0f, 24.0f, 0.0f};
  specs[RV_PARAM_GATE_ENABLED] = {0.0f, 1.0f, 0.0f};
  specs[RV_PARAM_GATE_THRESHOLD_DB] = {-80.0f, 0.0f, -50.0f};
  specs[RV_PARAM_GATE_ATTACK_MS] = {1.0f, 100.0f, 5.0f};
  specs[RV_PARAM_GATE_HOLD_MS] = {10.0f, 500.0f, 80.0f};
  specs[RV_PARAM_GATE_RELEASE_MS] = {10.0f, 1000.0f, 150.0f};
  specs[RV_PARAM_COMP_ENABLED] = {0.0f, 1.0f, 0.0f};
  specs[RV_PARAM_COMP_THRESHOLD_DB] = {-60.0f, 0.0f, -18.0f};
  specs[RV_PARAM_COMP_RATIO] = {1.0f, 20.0f, 3.0f};
  specs[RV_PARAM_COMP_ATTACK_MS] = {1.0f, 100.0f, 10.0f};
  specs[RV_PARAM_COMP_RELEASE_MS] = {10.0f, 1000.0f, 120.0f};
  specs[RV_PARAM_COMP_MAKEUP_DB] = {0.0f, 24.0f, 0.0f};
  specs[RV_PARAM_HPF_ENABLED] = {0.0f, 1.0f, 0.0f};
  specs[RV_PARAM_HPF_CUTOFF_HZ] = {40.0f, 250.0f, 100.0f};
  specs[RV_PARAM_NS_ENABLED] = {0.0f, 1.0f, 0.0f};
  specs[RV_PARAM_NS_AMOUNT] = {0.0f, 100.0f, 100.0f};
  specs[RV_PARAM_EQ_ENABLED] = {0.0f, 1.0f, 0.0f};
  specs[RV_PARAM_EQ_BAND_FREQ(0)] = {30.0f, 500.0f, 100.0f};
  specs[RV_PARAM_EQ_BAND_FREQ(1)] = {60.0f, 1000.0f, 250.0f};
  specs[RV_PARAM_EQ_BAND_FREQ(2)] = {200.0f, 5000.0f, 1000.0f};
  specs[RV_PARAM_EQ_BAND_FREQ(3)] = {1000.0f, 12000.0f, 3500.0f};
  specs[RV_PARAM_EQ_BAND_FREQ(4)] = {2000.0f, 18000.0f, 8000.0f};
  for (int band = 0; band < RV_EQ_BANDS; ++band) {
    const bool shelf = band == 0 || band == RV_EQ_BANDS - 1;
    specs[static_cast<std::size_t>(RV_PARAM_EQ_BAND_GAIN(band))] = {-15.0f, 15.0f, 0.0f};
    specs[static_cast<std::size_t>(RV_PARAM_EQ_BAND_Q(band))] = shelf ? ParamSpec{0.3f, 2.0f, 0.71f} : ParamSpec{0.3f, 8.0f, 1.0f};
  }
  return specs;
}

constexpr std::array<ParamSpec, RV_PARAM_COUNT> kParamSpecs = makeParamSpecs();

bool isFlagParam(int id) {
  return id == RV_PARAM_GAIN_ENABLED || id == RV_PARAM_GATE_ENABLED || id == RV_PARAM_COMP_ENABLED ||
         id == RV_PARAM_HPF_ENABLED || id == RV_PARAM_NS_ENABLED || id == RV_PARAM_EQ_ENABLED;
}

}

const ParamSpec* findParamSpec(int id) {
  if (id < 0 || id >= RV_PARAM_COUNT) {
    return nullptr;
  }
  return &kParamSpecs[static_cast<std::size_t>(id)];
}

ParameterBank::ParameterBank() {
  resetToDefaults();
}

bool ParameterBank::set(int id, float value) {
  const ParamSpec* spec = findParamSpec(id);
  if (spec == nullptr || !std::isfinite(value)) {
    return false;
  }
  float clamped = std::clamp(value, spec->min_value, spec->max_value);
  if (isFlagParam(id)) {
    clamped = clamped >= 0.5f ? 1.0f : 0.0f;
  }
  values_[static_cast<std::size_t>(id)].store(clamped, std::memory_order_relaxed);
  return true;
}

float ParameterBank::get(int id) const {
  if (id < 0 || id >= RV_PARAM_COUNT) {
    return 0.0f;
  }
  return values_[static_cast<std::size_t>(id)].load(std::memory_order_relaxed);
}

void ParameterBank::resetToDefaults() {
  for (int id = 0; id < RV_PARAM_COUNT; ++id) {
    values_[static_cast<std::size_t>(id)].store(kParamSpecs[static_cast<std::size_t>(id)].default_value,
                                                std::memory_order_relaxed);
  }
}

void LevelMeter::prepare(float sample_rate) {
  peak_decay_ = dbToGain(-kPeakFallDbPerSecond / sample_rate);
  rms_coeff_ = 1.0f - onePoleCoefficient(kRmsWindowMs, sample_rate);
  reset();
}

void LevelMeter::reset() {
  peak_ = 0.0f;
  mean_square_ = 0.0f;
}

bool LevelMeter::process(const float* interleaved, int frames, int channels) {
  bool clipped = false;
  const float inv_channels = 1.0f / static_cast<float>(channels);
  for (int f = 0; f < frames; ++f) {
    const float* frame = interleaved + f * channels;
    float peak = 0.0f;
    float sum = 0.0f;
    for (int c = 0; c < channels; ++c) {
      const float v = frame[c];
      peak = std::max(peak, std::fabs(v));
      sum += v * v;
    }
    if (peak >= 1.0f) {
      clipped = true;
    }
    peak_ = peak > peak_ ? peak : peak_ * peak_decay_;
    mean_square_ += (sum * inv_channels - mean_square_) * rms_coeff_;
  }
  if (peak_ < 1.0e-9f) {
    peak_ = 0.0f;
  }
  if (mean_square_ < 1.0e-18f) {
    mean_square_ = 0.0f;
  }
  return clipped;
}

DspChain::DspChain() {
  prepare(sample_rate_, channels_);
}

void DspChain::prepare(float sample_rate, int channels) {
  sample_rate_ = sample_rate;
  channels_ = std::clamp(channels, 1, RV_MAX_CHANNELS);
  high_pass_.prepare(sample_rate_, channels_);
  gain_.prepare(sample_rate_, channels_);
  noise_suppressor_.prepare(sample_rate_, channels_);
  gate_.prepare(sample_rate_, channels_);
  equalizer_.prepare(sample_rate_, channels_);
  compressor_.prepare(sample_rate_, channels_);
  input_meter_.prepare(sample_rate_);
  output_meter_.prepare(sample_rate_);
  reset();
}

void DspChain::reset() {
  high_pass_.reset();
  gain_.reset();
  noise_suppressor_.reset();
  gate_.reset();
  equalizer_.reset();
  compressor_.reset();
  input_meter_.reset();
  output_meter_.reset();
  input_peak_db_.store(kSilenceDb, std::memory_order_relaxed);
  input_rms_db_.store(kSilenceDb, std::memory_order_relaxed);
  output_peak_db_.store(kSilenceDb, std::memory_order_relaxed);
  output_rms_db_.store(kSilenceDb, std::memory_order_relaxed);
  gate_gain_db_.store(gate_.appliedGainDb(), std::memory_order_relaxed);
  compressor_reduction_db_.store(0.0f, std::memory_order_relaxed);
  voice_probability_.store(0.0f, std::memory_order_relaxed);
  gate_open_.store(gate_.isOpen(), std::memory_order_relaxed);
}

void DspChain::prepare(float sample_rate, int channels, const ParameterBank& params) {
  prepare(sample_rate, channels);
  applyParameters(params);
  reset();
}

void DspChain::applyParameters(const ParameterBank& p) {
  high_pass_.setParameters(p.get(RV_PARAM_HPF_ENABLED) >= 0.5f, p.get(RV_PARAM_HPF_CUTOFF_HZ));
  noise_suppressor_.setParameters(p.get(RV_PARAM_NS_ENABLED) >= 0.5f, p.get(RV_PARAM_NS_AMOUNT));
  gain_.setEnabled(p.get(RV_PARAM_GAIN_ENABLED) >= 0.5f);
  gain_.setGainDb(p.get(RV_PARAM_GAIN_DB));
  gate_.setParameters(p.get(RV_PARAM_GATE_ENABLED) >= 0.5f, p.get(RV_PARAM_GATE_THRESHOLD_DB),
                      p.get(RV_PARAM_GATE_ATTACK_MS), p.get(RV_PARAM_GATE_HOLD_MS), p.get(RV_PARAM_GATE_RELEASE_MS));
  equalizer_.setEnabled(p.get(RV_PARAM_EQ_ENABLED) >= 0.5f);
  for (int band = 0; band < RV_EQ_BANDS; ++band) {
    equalizer_.setBand(band, p.get(RV_PARAM_EQ_BAND_FREQ(band)), p.get(RV_PARAM_EQ_BAND_GAIN(band)),
                       p.get(RV_PARAM_EQ_BAND_Q(band)));
  }
  compressor_.setParameters(p.get(RV_PARAM_COMP_ENABLED) >= 0.5f, p.get(RV_PARAM_COMP_THRESHOLD_DB),
                            p.get(RV_PARAM_COMP_RATIO), p.get(RV_PARAM_COMP_ATTACK_MS),
                            p.get(RV_PARAM_COMP_RELEASE_MS), p.get(RV_PARAM_COMP_MAKEUP_DB));
}

void DspChain::process(float* interleaved, int frames, const ParameterBank& params) {
  if (interleaved == nullptr || frames <= 0) {
    return;
  }
  ScopedNoDenormals no_denormals;
  applyParameters(params);
  input_meter_.process(interleaved, frames, channels_);
  high_pass_.process(interleaved, frames);
  gain_.process(interleaved, frames);
  noise_suppressor_.process(interleaved, frames);
  gate_.process(interleaved, frames);
  equalizer_.process(interleaved, frames);
  compressor_.process(interleaved, frames);
  const bool clipped = output_meter_.process(interleaved, frames, channels_);
  publishMeters(clipped);
}

void DspChain::publishMeters(bool clipped) {
  input_peak_db_.store(input_meter_.peakDb(), std::memory_order_relaxed);
  input_rms_db_.store(input_meter_.rmsDb(), std::memory_order_relaxed);
  output_peak_db_.store(output_meter_.peakDb(), std::memory_order_relaxed);
  output_rms_db_.store(output_meter_.rmsDb(), std::memory_order_relaxed);
  gate_gain_db_.store(gate_.appliedGainDb(), std::memory_order_relaxed);
  compressor_reduction_db_.store(compressor_.appliedReductionDb(), std::memory_order_relaxed);
  voice_probability_.store(noise_suppressor_.bypassMix() > 0.0f ? noise_suppressor_.voiceProbability() : 0.0f,
                           std::memory_order_relaxed);
  gate_open_.store(gate_.isOpen(), std::memory_order_relaxed);
  if (clipped) {
    clipped_.store(true, std::memory_order_relaxed);
  }
}

MeterSnapshot DspChain::meters() const {
  MeterSnapshot m;
  m.input_peak_db = input_peak_db_.load(std::memory_order_relaxed);
  m.input_rms_db = input_rms_db_.load(std::memory_order_relaxed);
  m.output_peak_db = output_peak_db_.load(std::memory_order_relaxed);
  m.output_rms_db = output_rms_db_.load(std::memory_order_relaxed);
  m.gate_gain_db = gate_gain_db_.load(std::memory_order_relaxed);
  m.compressor_reduction_db = compressor_reduction_db_.load(std::memory_order_relaxed);
  m.voice_probability = voice_probability_.load(std::memory_order_relaxed);
  m.gate_open = gate_open_.load(std::memory_order_relaxed);
  m.clipped = clipped_.load(std::memory_order_relaxed);
  return m;
}

void DspChain::resetClip() {
  clipped_.store(false, std::memory_order_relaxed);
}

}
