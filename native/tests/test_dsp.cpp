#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <iterator>
#include <string>
#include <thread>
#include <vector>

#include "compressor.h"
#include "dsp_chain.h"
#include "dsp_common.h"
#include "equalizer.h"
#include "gain.h"
#include "high_pass.h"
#include "monitor_buffer.h"
#include "noise_gate.h"
#include "noise_suppressor.h"
#include "resampler.h"
#include "spsc_ring_buffer.h"
#include "wav_writer.h"

namespace {

using namespace revoice;
using namespace revoice::dsp;

constexpr float kSampleRate = 48000.0f;
constexpr double kPi = 3.14159265358979323846;

int g_checks = 0;
int g_failures = 0;

void check(bool condition, const char* expression, const char* file, int line) {
  ++g_checks;
  if (!condition) {
    ++g_failures;
    std::printf("    FAIL %s:%d: %s\n", file, line, expression);
  }
}

void checkNear(double actual, double expected, double tolerance, const char* expression, const char* file, int line) {
  ++g_checks;
  if (!(std::fabs(actual - expected) <= tolerance)) {
    ++g_failures;
    std::printf("    FAIL %s:%d: %s = %.6f, expected %.6f +/- %.6f\n", file, line, expression, actual, expected,
                tolerance);
  }
}

#define CHECK(cond) check((cond), #cond, __FILE__, __LINE__)
#define CHECK_NEAR(actual, expected, tol) checkNear((actual), (expected), (tol), #actual, __FILE__, __LINE__)

int frames(float seconds) {
  return static_cast<int>(std::lround(seconds * kSampleRate));
}

std::vector<float> constantSignal(float value, int frame_count, int channels = 1) {
  return std::vector<float>(static_cast<std::size_t>(frame_count) * static_cast<std::size_t>(channels), value);
}

std::vector<float> sineSignal(float frequency, float amplitude_db, int frame_count, int channels = 1) {
  std::vector<float> out(static_cast<std::size_t>(frame_count) * static_cast<std::size_t>(channels));
  const float amplitude = dbToGain(amplitude_db);
  for (int f = 0; f < frame_count; ++f) {
    const float v = amplitude * static_cast<float>(std::sin(2.0 * kPi * frequency * f / kSampleRate));
    for (int c = 0; c < channels; ++c) {
      out[static_cast<std::size_t>(f * channels + c)] = v;
    }
  }
  return out;
}

void append(std::vector<float>& target, const std::vector<float>& source) {
  target.insert(target.end(), source.begin(), source.end());
}

float peakDb(const std::vector<float>& signal, int from_frame, int to_frame, int channels = 1) {
  float peak = 0.0f;
  for (int i = from_frame * channels; i < to_frame * channels; ++i) {
    peak = std::max(peak, std::fabs(signal[static_cast<std::size_t>(i)]));
  }
  return gainToDb(peak);
}

bool allFinite(const std::vector<float>& signal) {
  for (float v : signal) {
    if (!std::isfinite(v)) {
      return false;
    }
  }
  return true;
}

template <typename Processor>
void processInBlocks(Processor& processor, std::vector<float>& signal, int channels, int block = 256) {
  const int total = static_cast<int>(signal.size()) / channels;
  for (int offset = 0; offset < total; offset += block) {
    const int n = std::min(block, total - offset);
    processor.process(signal.data() + static_cast<std::size_t>(offset * channels), n);
  }
}

void chainInBlocks(DspChain& chain, std::vector<float>& signal, const ParameterBank& params, int block = 480) {
  const int channels = chain.channels();
  const int total = static_cast<int>(signal.size()) / channels;
  for (int offset = 0; offset < total; offset += block) {
    const int n = std::min(block, total - offset);
    chain.process(signal.data() + static_cast<std::size_t>(offset * channels), n, params);
  }
}

void testDecibelConversions() {
  CHECK_NEAR(dbToGain(0.0f), 1.0, 1e-6);
  CHECK_NEAR(dbToGain(-6.0206f), 0.5, 1e-4);
  CHECK_NEAR(dbToGain(20.0f), 10.0, 1e-4);
  CHECK_NEAR(gainToDb(0.5f), -6.0206, 1e-3);
  CHECK_NEAR(gainToDb(0.0f), kSilenceDb, 1e-6);
  CHECK_NEAR(powerToDb(0.25f), -6.0206, 1e-3);
  CHECK_NEAR(onePoleCoefficient(10.0f, kSampleRate), std::exp(-1.0 / 480.0), 1e-6);
}

void testLinearSmoother() {
  LinearSmoother s;
  s.reset(kSampleRate, 20.0f, 0.0f);
  CHECK(s.rampSamples() == 960);
  s.setTarget(1.0f);
  float previous = 0.0f;
  bool monotonic = true;
  for (int i = 0; i < 959; ++i) {
    const float v = s.next();
    monotonic = monotonic && v > previous && v < 1.0f;
    previous = v;
  }
  CHECK(monotonic);
  CHECK(s.next() == 1.0f);
  CHECK(!s.isSmoothing());
  CHECK(s.next() == 1.0f);
}

std::vector<float> noiseSignal(float rms_db, int frame_count, int channels = 1, uint32_t seed = 0x1234567u) {
  std::vector<float> out(static_cast<std::size_t>(frame_count) * static_cast<std::size_t>(channels));
  const float amplitude = dbToGain(rms_db) * std::sqrt(3.0f);
  uint32_t state = seed;
  for (float& v : out) {
    state ^= state << 13;
    state ^= state >> 17;
    state ^= state << 5;
    v = amplitude * (static_cast<float>(state >> 8) * (2.0f / 16777216.0f) - 1.0f);
  }
  return out;
}

float rmsDb(const std::vector<float>& signal, int from_frame, int to_frame, int channels = 1) {
  double sum = 0.0;
  const int from = from_frame * channels;
  const int to = to_frame * channels;
  for (int i = from; i < to; ++i) {
    sum += static_cast<double>(signal[static_cast<std::size_t>(i)]) * signal[static_cast<std::size_t>(i)];
  }
  return powerToDb(static_cast<float>(sum / std::max(1, to - from)));
}

double rmsLinear(const std::vector<float>& signal, int from_frame, int to_frame, int channels = 1) {
  double sum = 0.0;
  const int from = from_frame * channels;
  const int to = to_frame * channels;
  for (int i = from; i < to; ++i) {
    sum += static_cast<double>(signal[static_cast<std::size_t>(i)]) * signal[static_cast<std::size_t>(i)];
  }
  return std::sqrt(sum / std::max(1, to - from));
}

float maxStep(const std::vector<float>& signal, int from_frame, int to_frame, int channels = 1) {
  float step = 0.0f;
  for (int f = std::max(1, from_frame); f < to_frame; ++f) {
    for (int c = 0; c < channels; ++c) {
      const std::size_t i = static_cast<std::size_t>(f * channels + c);
      step = std::max(step, std::fabs(signal[i] - signal[i - static_cast<std::size_t>(channels)]));
    }
  }
  return step;
}

int settleFrame(const std::vector<float>& signal, int from_frame, float target, float tolerance) {
  int last_off = from_frame - 1;
  for (int f = from_frame; f < static_cast<int>(signal.size()); ++f) {
    if (std::fabs(signal[static_cast<std::size_t>(f)] - target) > tolerance) {
      last_off = f;
    }
  }
  return last_off + 1;
}

void testGainAccuracy() {
  const float levels[] = {-20.0f, -6.0206f, 0.0f, 6.0206f, 12.0f, 24.0f};
  for (float level : levels) {
    Gain gain;
    gain.prepare(kSampleRate, 1);
    gain.setGainDb(level);
    gain.reset();
    auto signal = sineSignal(997.0f, -30.0f, frames(0.5f));
    const float input_rms = rmsDb(signal, 0, frames(0.5f));
    processInBlocks(gain, signal, 1);
    CHECK_NEAR(rmsDb(signal, 0, frames(0.5f)) - input_rms, level, 0.001);
  }
}

void testGainRampIsSmooth() {
  Gain gain;
  gain.prepare(kSampleRate, 2);
  gain.setGainDb(20.0f);
  auto signal = constantSignal(0.05f, frames(0.05f), 2);
  processInBlocks(gain, signal, 2, 64);
  const float max_step = (10.0f - 1.0f) * 0.05f / static_cast<float>(frames(Gain::kParameterRampMs * 0.001f));
  bool same_channels = true;
  for (std::size_t i = 0; i < signal.size(); i += 2) {
    same_channels = same_channels && signal[i] == signal[i + 1];
  }
  CHECK(same_channels);
  CHECK(maxStep(signal, 0, frames(0.05f), 2) <= max_step * 1.01f);
  CHECK_NEAR(signal.back(), 0.5, 1e-4);
}

void testGainBypassIsBitExact() {
  Gain gain;
  gain.prepare(kSampleRate, 1);
  gain.setGainDb(12.0f);
  gain.setEnabled(false);
  gain.reset();
  auto signal = sineSignal(440.0f, -12.0f, frames(0.1f));
  append(signal, noiseSignal(-30.0f, frames(0.1f)));
  const auto original = signal;
  processInBlocks(gain, signal, 1);
  CHECK(signal == original);
  CHECK(gain.appliedGain() == 1.0f);
}

void testGainToggleRampsWithinTenMs() {
  Gain gain;
  gain.prepare(kSampleRate, 1);
  gain.setGainDb(12.0f);
  gain.reset();
  const float level = 0.1f;
  const float boosted = level * dbToGain(12.0f);
  auto first = constantSignal(level, frames(0.1f));
  processInBlocks(gain, first, 1);
  CHECK_NEAR(first.back(), boosted, 1e-6);

  gain.setEnabled(false);
  auto off = constantSignal(level, frames(0.1f));
  processInBlocks(gain, off, 1, 32);
  const int ramp = frames(BypassFader::kRampMs * 0.001f);
  CHECK(settleFrame(off, 0, level, 1e-6f) <= ramp);
  CHECK(maxStep(off, 0, frames(0.1f)) <= (boosted - level) / static_cast<float>(ramp) * 1.01f);
  CHECK(std::fabs(off[0] - boosted) <= (boosted - level) / static_cast<float>(ramp) * 1.01f);

  gain.setEnabled(true);
  auto on = constantSignal(level, frames(0.1f));
  processInBlocks(gain, on, 1, 32);
  CHECK(settleFrame(on, 0, boosted, 1e-6f) <= ramp);
  CHECK(maxStep(on, 0, frames(0.1f)) <= (boosted - level) / static_cast<float>(ramp) * 1.01f);
}

NoiseGate makeGate(float threshold_db, float attack_ms, float hold_ms, float release_ms, int channels = 1) {
  NoiseGate gate;
  gate.prepare(kSampleRate, channels);
  gate.setParameters(true, threshold_db, attack_ms, hold_ms, release_ms);
  gate.reset();
  return gate;
}

void testGateCutsNoiseBelowThreshold() {
  NoiseGate gate = makeGate(-40.0f, 2.0f, 50.0f, 100.0f);
  auto signal = noiseSignal(-60.0f, frames(1.0f));
  processInBlocks(gate, signal, 1);
  CHECK(rmsDb(signal, frames(0.5f), frames(1.0f)) <= kSilenceDb + 0.5f);
  CHECK(!gate.isOpen());
  CHECK_NEAR(gate.appliedGainDb(), NoiseGate::kFloorDb, 0.01);
}

void testGatePassesSineAboveThreshold() {
  NoiseGate gate = makeGate(-40.0f, 2.0f, 50.0f, 100.0f);
  auto signal = sineSignal(200.0f, -20.0f, frames(1.0f));
  const auto original = signal;
  processInBlocks(gate, signal, 1);
  CHECK(gate.isOpen());
  bool exact = true;
  for (int i = frames(0.5f); i < frames(1.0f); ++i) {
    exact = exact && signal[static_cast<std::size_t>(i)] == original[static_cast<std::size_t>(i)];
  }
  CHECK(exact);
}

void testGateSpeechBurstsWithNoiseFloor() {
  NoiseGate gate = makeGate(-45.0f, 5.0f, 80.0f, 150.0f);
  std::vector<float> signal;
  std::vector<float> clean;
  for (int burst = 0; burst < 3; ++burst) {
    auto tone = sineSignal(220.0f, -12.0f, frames(0.4f));
    auto noise_a = noiseSignal(-65.0f, frames(0.4f), 1, 17u + static_cast<uint32_t>(burst));
    for (std::size_t i = 0; i < tone.size(); ++i) {
      tone[i] += noise_a[i];
    }
    append(signal, tone);
    append(signal, noiseSignal(-65.0f, frames(0.6f), 1, 99u + static_cast<uint32_t>(burst)));
  }
  clean = signal;
  processInBlocks(gate, signal, 1);
  for (int burst = 0; burst < 3; ++burst) {
    const int tone_start = burst * frames(1.0f);
    const int noise_start = tone_start + frames(0.4f);
    CHECK_NEAR(rmsDb(signal, tone_start + frames(0.05f), noise_start),
               rmsDb(clean, tone_start + frames(0.05f), noise_start), 0.01);
    const double attenuation_db =
        20.0 * std::log10(rmsLinear(signal, noise_start + frames(0.45f), noise_start + frames(0.6f)) /
                          rmsLinear(clean, noise_start + frames(0.45f), noise_start + frames(0.6f)));
    CHECK_NEAR(attenuation_db, NoiseGate::kFloorDb, 0.01);
  }
}

void testGateAttackIsLinearRamp() {
  NoiseGate gate = makeGate(-40.0f, 10.0f, 50.0f, 100.0f);
  auto signal = constantSignal(0.0f, frames(0.2f));
  append(signal, constantSignal(0.5f, frames(0.1f)));
  processInBlocks(gate, signal, 1);
  const int onset = frames(0.2f);
  const int attack = frames(0.010f);
  CHECK_NEAR(signal[static_cast<std::size_t>(onset)], 0.5 * (dbToGain(NoiseGate::kFloorDb) + 1.0 / attack), 1e-4);
  CHECK_NEAR(signal[static_cast<std::size_t>(onset + attack / 2)], 0.25, 0.005);
  CHECK_NEAR(signal[static_cast<std::size_t>(onset + attack)], 0.5, 1e-5);
}

void testGateHoldAndRelease() {
  const float threshold_db = -40.0f;
  const float hold_ms = 80.0f;
  const float release_ms = 150.0f;
  NoiseGate gate = makeGate(threshold_db, 1.0f, hold_ms, release_ms);
  const float loud = 0.5f;
  const float quiet = 0.001f;
  auto signal = constantSignal(loud, frames(0.3f));
  append(signal, constantSignal(quiet, frames(1.0f)));
  processInBlocks(gate, signal, 1, 128);

  const int drop = frames(0.3f);
  const double close_level = dbToGain(threshold_db - NoiseGate::kHysteresisDb);
  const double detector_tau = NoiseGate::kDetectorReleaseMs * 0.001 * kSampleRate;
  const double key_off = drop + std::ceil(detector_tau * std::log((loud - quiet) / (close_level - quiet)));
  const double release_start = key_off + hold_ms * 0.001 * kSampleRate;

  int first_attenuated = -1;
  for (int i = drop; i < static_cast<int>(signal.size()); ++i) {
    if (signal[static_cast<std::size_t>(i)] < quiet * 0.9999f) {
      first_attenuated = i;
      break;
    }
  }
  CHECK(first_attenuated > 0);
  CHECK_NEAR(first_attenuated, release_start, 3.0);

  auto gain_db_at = [&](double frame) {
    return gainToDb(signal[static_cast<std::size_t>(std::lround(frame))] / quiet);
  };
  const double release_samples = release_ms * 0.001 * kSampleRate;
  CHECK_NEAR(gain_db_at(release_start + release_samples * 0.5), NoiseGate::kFloorDb * 0.5, 0.5);
  CHECK_NEAR(gain_db_at(release_start + release_samples + 10.0), NoiseGate::kFloorDb, 0.05);
}

void testGateBypassIsBitExact() {
  NoiseGate gate;
  gate.prepare(kSampleRate, 2);
  gate.setParameters(false, -10.0f, 1.0f, 10.0f, 20.0f);
  gate.reset();
  auto signal = noiseSignal(-50.0f, frames(0.3f), 2);
  const auto original = signal;
  processInBlocks(gate, signal, 2);
  CHECK(signal == original);
  CHECK(gate.appliedGain() == 1.0f);
}

void testGateToggleRampsWithinTenMs() {
  NoiseGate gate = makeGate(-40.0f, 1.0f, 10.0f, 20.0f);
  const float level = 0.001f;
  auto closed = constantSignal(level, frames(0.3f));
  processInBlocks(gate, closed, 1);
  CHECK_NEAR(gainToDb(closed.back() / level), NoiseGate::kFloorDb, 0.01);

  gate.setParameters(false, -40.0f, 1.0f, 10.0f, 20.0f);
  auto off = constantSignal(level, frames(0.1f));
  processInBlocks(gate, off, 1, 32);
  const int ramp = frames(BypassFader::kRampMs * 0.001f);
  CHECK(settleFrame(off, 0, level, 1e-9f) <= ramp);
  CHECK(maxStep(off, 0, frames(0.1f)) <= level / static_cast<float>(ramp) * 1.01f);

  gate.setParameters(true, -40.0f, 1.0f, 10.0f, 20.0f);
  auto on = constantSignal(level, frames(0.1f));
  processInBlocks(gate, on, 1, 32);
  CHECK(settleFrame(on, 0, level * dbToGain(NoiseGate::kFloorDb), 1e-9f) <= ramp);
  CHECK(maxStep(on, 0, frames(0.1f)) <= level / static_cast<float>(ramp) * 1.01f);
}

void testGateStereoLinked() {
  NoiseGate gate = makeGate(-40.0f, 1.0f, 10.0f, 20.0f, 2);
  std::vector<float> signal(static_cast<std::size_t>(frames(0.3f)) * 2u);
  for (std::size_t i = 0; i < signal.size(); i += 2) {
    signal[i] = 0.3f;
    signal[i + 1] = 0.0001f;
  }
  processInBlocks(gate, signal, 2);
  CHECK_NEAR(signal[signal.size() - 2], 0.3, 1e-6);
  CHECK_NEAR(signal.back(), 0.0001, 1e-9);
}

Compressor makeCompressor(float threshold_db, float ratio, float attack_ms, float release_ms, float makeup_db,
                          float knee_db = 0.0f) {
  Compressor comp;
  comp.prepare(kSampleRate, 1);
  comp.setKneeDb(knee_db);
  comp.setParameters(true, threshold_db, ratio, attack_ms, release_ms, makeup_db);
  comp.reset();
  return comp;
}

void testCompressorStaticCurveHardKnee() {
  Compressor comp = makeCompressor(-20.0f, 4.0f, 1.0f, 50.0f, 0.0f);
  CHECK_NEAR(comp.staticOutputDb(-10.0f), -17.5, 1e-4);
  CHECK_NEAR(comp.staticOutputDb(-30.0f), -30.0, 1e-4);
  CHECK_NEAR(comp.staticOutputDb(0.0f), -15.0, 1e-4);

  auto signal = constantSignal(dbToGain(-10.0f), frames(0.5f));
  processInBlocks(comp, signal, 1);
  CHECK_NEAR(gainToDb(signal.back()), -17.5, 0.01);
  CHECK_NEAR(comp.detectorReductionDb(), 7.5, 0.01);
  CHECK_NEAR(comp.appliedReductionDb(), 7.5, 0.01);
}

void testCompressorRatios() {
  const float ratios[] = {1.0f, 2.0f, 4.0f, 10.0f, 20.0f};
  for (float ratio : ratios) {
    float outputs[2] = {0.0f, 0.0f};
    const float inputs[2] = {-12.0f, -2.0f};
    for (int k = 0; k < 2; ++k) {
      Compressor comp = makeCompressor(-24.0f, ratio, 1.0f, 20.0f, 0.0f, Compressor::kDefaultKneeDb);
      auto signal = constantSignal(dbToGain(inputs[k]), frames(0.3f));
      processInBlocks(comp, signal, 1);
      outputs[k] = gainToDb(signal.back());
    }
    CHECK_NEAR((outputs[1] - outputs[0]) / (inputs[1] - inputs[0]), 1.0 / ratio, 0.002);
    CHECK_NEAR(outputs[0], -24.0 + (inputs[0] + 24.0) / ratio, 0.01);
  }
}

void testCompressorSineRatio() {
  Compressor comp = makeCompressor(-30.0f, 4.0f, 1.0f, 1000.0f, 0.0f);
  auto signal = sineSignal(1000.0f, -10.0f, frames(2.0f));
  processInBlocks(comp, signal, 1);
  CHECK_NEAR(peakDb(signal, frames(1.5f), frames(2.0f)), -30.0 + 20.0 / 4.0, 0.25);
}

void testCompressorBelowThresholdIsUnity() {
  Compressor comp = makeCompressor(-20.0f, 4.0f, 5.0f, 50.0f, 0.0f);
  auto signal = sineSignal(1000.0f, -30.0f, frames(0.3f));
  const auto original = signal;
  processInBlocks(comp, signal, 1);
  CHECK(signal == original);
  CHECK(comp.detectorReductionDb() == 0.0f);
}

void testCompressorSoftKnee() {
  Compressor comp = makeCompressor(-20.0f, 4.0f, 5.0f, 50.0f, 0.0f, 10.0f);
  CHECK_NEAR(comp.staticOutputDb(-20.0f), -20.0 + (0.25 - 1.0) * 10.0 / 8.0, 1e-4);
  CHECK_NEAR(comp.staticOutputDb(-25.0f), -25.0, 1e-4);
  CHECK_NEAR(comp.staticOutputDb(-15.0f), -20.0 + 5.0 / 4.0, 1e-4);
  CHECK_NEAR(comp.staticOutputDb(-40.0f), -40.0, 1e-4);
  CHECK_NEAR(comp.staticOutputDb(0.0f), -15.0, 1e-4);
  bool monotonic = true;
  float previous = comp.staticOutputDb(-60.0f);
  for (float x = -59.9f; x <= 0.0f; x += 0.1f) {
    const float y = comp.staticOutputDb(x);
    monotonic = monotonic && y >= previous - 1e-5f && y <= x + 1e-5f;
    previous = y;
  }
  CHECK(monotonic);
}

void testCompressorMakeupGain() {
  Compressor comp = makeCompressor(-20.0f, 4.0f, 5.0f, 50.0f, 6.0f);
  auto signal = constantSignal(dbToGain(-40.0f), frames(0.2f));
  processInBlocks(comp, signal, 1);
  CHECK_NEAR(gainToDb(signal.back()), -34.0, 0.01);
  CHECK_NEAR(comp.currentMakeupDb(), 6.0, 1e-5);
}

void testCompressorAttackReleaseTiming() {
  const float attack_ms = 10.0f;
  const float release_ms = 120.0f;
  Compressor comp = makeCompressor(-20.0f, 4.0f, attack_ms, release_ms, 0.0f);
  const float low = dbToGain(-40.0f);
  const float high = dbToGain(-10.0f);
  auto signal = constantSignal(low, frames(0.1f));
  append(signal, constantSignal(high, frames(1.0f)));
  append(signal, constantSignal(low, frames(1.0f)));
  std::vector<float> reduction(signal.size());
  for (std::size_t i = 0; i < signal.size(); ++i) {
    comp.process(&signal[i], 1);
    reduction[i] = comp.detectorReductionDb();
  }
  const int step_up = frames(0.1f);
  const int step_down = frames(1.1f);
  const double full = 7.5;
  CHECK_NEAR(reduction[static_cast<std::size_t>(step_up + frames(attack_ms * 0.001f) - 1)],
             full * (1.0 - std::exp(-1.0)), 0.05);
  CHECK_NEAR(reduction[static_cast<std::size_t>(step_down - 1)], full, 1e-3);
  CHECK_NEAR(reduction[static_cast<std::size_t>(step_down + frames(release_ms * 0.001f) - 1)], full * std::exp(-1.0),
             0.05);
  CHECK(reduction.back() < 0.01f);
}

void testCompressorBypassIsBitExact() {
  Compressor comp;
  comp.prepare(kSampleRate, 2);
  comp.setParameters(false, -40.0f, 20.0f, 1.0f, 10.0f, 24.0f);
  comp.reset();
  auto signal = sineSignal(500.0f, -3.0f, frames(0.2f), 2);
  append(signal, noiseSignal(-20.0f, frames(0.2f), 2));
  const auto original = signal;
  processInBlocks(comp, signal, 2);
  CHECK(signal == original);
  CHECK(comp.appliedReductionDb() == 0.0f);
}

void testCompressorToggleRampsWithinTenMs() {
  Compressor comp = makeCompressor(-30.0f, 8.0f, 1.0f, 50.0f, 12.0f);
  const float level = dbToGain(-6.0f);
  auto signal = constantSignal(level, frames(0.3f));
  processInBlocks(comp, signal, 1);
  const float wet = signal.back();
  CHECK_NEAR(gainToDb(wet), -6.0 + 12.0 - 24.0 * (1.0 - 1.0 / 8.0), 0.01);

  comp.setParameters(false, -30.0f, 8.0f, 1.0f, 50.0f, 12.0f);
  auto off = constantSignal(level, frames(0.1f));
  processInBlocks(comp, off, 1, 32);
  const int ramp = frames(BypassFader::kRampMs * 0.001f);
  CHECK(settleFrame(off, 0, level, 1e-6f) <= ramp);
  CHECK(maxStep(off, 0, frames(0.1f)) <= std::fabs(level - wet) / static_cast<float>(ramp) * 1.01f);
  CHECK(comp.appliedReductionDb() == 0.0f);

  comp.setParameters(true, -30.0f, 8.0f, 1.0f, 50.0f, 12.0f);
  auto on = constantSignal(level, frames(0.1f));
  processInBlocks(comp, on, 1, 32);
  CHECK(settleFrame(on, 0, wet, 1e-6f) <= ramp);
  CHECK(maxStep(on, 0, frames(0.1f)) <= std::fabs(level - wet) / static_cast<float>(ramp) * 1.01f);
}

void testParameterBank() {
  ParameterBank bank;
  CHECK_NEAR(bank.get(RV_PARAM_GAIN_DB), 0.0, 1e-9);
  CHECK_NEAR(bank.get(RV_PARAM_COMP_RATIO), 3.0, 1e-9);
  CHECK(bank.set(RV_PARAM_GAIN_DB, 100.0f));
  CHECK_NEAR(bank.get(RV_PARAM_GAIN_DB), 24.0, 1e-9);
  CHECK(bank.set(RV_PARAM_GAIN_DB, -100.0f));
  CHECK_NEAR(bank.get(RV_PARAM_GAIN_DB), -20.0, 1e-9);
  CHECK(bank.set(RV_PARAM_GATE_HOLD_MS, 0.0f));
  CHECK_NEAR(bank.get(RV_PARAM_GATE_HOLD_MS), 10.0, 1e-9);
  CHECK(bank.set(RV_PARAM_COMP_RATIO, 50.0f));
  CHECK_NEAR(bank.get(RV_PARAM_COMP_RATIO), 20.0, 1e-9);
  CHECK(bank.set(RV_PARAM_GATE_ENABLED, 0.7f));
  CHECK(bank.get(RV_PARAM_GATE_ENABLED) == 1.0f);
  CHECK(!bank.set(-1, 0.0f));
  CHECK(!bank.set(RV_PARAM_COUNT, 0.0f));
  CHECK(!bank.set(RV_PARAM_GAIN_DB, std::nanf("")));
  CHECK(!bank.set(RV_PARAM_GAIN_DB, INFINITY));
  CHECK_NEAR(bank.get(RV_PARAM_HPF_CUTOFF_HZ), 100.0, 1e-9);
  CHECK(bank.get(RV_PARAM_HPF_ENABLED) == 0.0f && bank.get(RV_PARAM_NS_ENABLED) == 0.0f);
  CHECK(bank.set(RV_PARAM_HPF_CUTOFF_HZ, 10.0f));
  CHECK_NEAR(bank.get(RV_PARAM_HPF_CUTOFF_HZ), 40.0, 1e-9);
  CHECK(bank.set(RV_PARAM_NS_ENABLED, 0.6f));
  CHECK(bank.get(RV_PARAM_NS_ENABLED) == 1.0f);
  for (int id = 0; id < RV_PARAM_COUNT; ++id) {
    const ParamSpec* spec = findParamSpec(id);
    CHECK(spec != nullptr);
    CHECK(spec->min_value < spec->max_value);
    CHECK(spec->default_value >= spec->min_value && spec->default_value <= spec->max_value);
  }
  bank.resetToDefaults();
  CHECK_NEAR(bank.get(RV_PARAM_GAIN_DB), 0.0, 1e-9);
}

void testChainMetersAndOrder() {
  ParameterBank params;
  params.set(RV_PARAM_GAIN_DB, 6.0f);
  params.set(RV_PARAM_GATE_ENABLED, 1.0f);
  params.set(RV_PARAM_GATE_THRESHOLD_DB, -40.0f);
  params.set(RV_PARAM_COMP_ENABLED, 1.0f);
  params.set(RV_PARAM_COMP_THRESHOLD_DB, -20.0f);
  params.set(RV_PARAM_COMP_RATIO, 4.0f);

  DspChain chain;
  chain.prepare(kSampleRate, 1);
  auto signal = sineSignal(1000.0f, -12.0f, frames(1.0f));
  chainInBlocks(chain, signal, params);
  MeterSnapshot m = chain.meters();
  CHECK_NEAR(m.input_peak_db, -12.0, 0.1);
  CHECK_NEAR(m.input_rms_db, -15.01, 0.2);
  CHECK(m.gate_open);
  CHECK(m.compressor_reduction_db > 3.0f);
  CHECK_NEAR(m.gate_gain_db, 0.0, 1e-3);
  CHECK(m.output_peak_db < -6.0f + 0.5f);
  CHECK(m.output_peak_db > -20.0f);
  CHECK(!m.clipped);
  CHECK(allFinite(signal));

  auto silence = constantSignal(0.0f, frames(3.0f));
  chainInBlocks(chain, silence, params);
  m = chain.meters();
  CHECK(!m.gate_open);
  CHECK_NEAR(m.input_peak_db, -12.0 - LevelMeter::kPeakFallDbPerSecond * 3.0, 0.5);
  CHECK(m.output_rms_db < -50.0f);
  CHECK(m.compressor_reduction_db < 0.01f);
  CHECK(allFinite(silence));
}

void testChainAllBypassedIsBitExact() {
  ParameterBank params;
  params.set(RV_PARAM_GAIN_ENABLED, 0.0f);
  params.set(RV_PARAM_GAIN_DB, 18.0f);
  params.set(RV_PARAM_GATE_ENABLED, 0.0f);
  params.set(RV_PARAM_GATE_THRESHOLD_DB, -10.0f);
  params.set(RV_PARAM_COMP_ENABLED, 0.0f);
  params.set(RV_PARAM_COMP_THRESHOLD_DB, -50.0f);
  params.set(RV_PARAM_COMP_MAKEUP_DB, 12.0f);
  params.set(RV_PARAM_HPF_CUTOFF_HZ, 250.0f);
  params.set(RV_PARAM_NS_AMOUNT, 50.0f);
  DspChain chain;
  chain.prepare(kSampleRate, 2, params);
  auto signal = sineSignal(330.0f, -18.0f, frames(0.5f), 2);
  append(signal, noiseSignal(-55.0f, frames(0.5f), 2));
  const auto original = signal;
  chainInBlocks(chain, signal, params);
  CHECK(signal == original);
  const MeterSnapshot m = chain.meters();
  CHECK(m.compressor_reduction_db == 0.0f);
  CHECK(m.gate_gain_db == 0.0f);
}

void testChainToggleDuringSineHasNoClicks() {
  ParameterBank params;
  params.set(RV_PARAM_GAIN_DB, 9.0f);
  params.set(RV_PARAM_GATE_ENABLED, 1.0f);
  params.set(RV_PARAM_GATE_THRESHOLD_DB, -30.0f);
  params.set(RV_PARAM_COMP_ENABLED, 1.0f);
  params.set(RV_PARAM_COMP_THRESHOLD_DB, -30.0f);
  params.set(RV_PARAM_COMP_RATIO, 10.0f);
  params.set(RV_PARAM_COMP_MAKEUP_DB, 15.0f);
  DspChain chain;
  chain.prepare(kSampleRate, 1, params);
  const float frequency = 150.0f;
  const float amplitude_db = -12.0f;
  auto signal = sineSignal(frequency, amplitude_db, frames(3.0f));
  const int block = 480;
  const int total = frames(3.0f);
  const int toggle_frames[] = {frames(0.5f), frames(0.9f), frames(1.3f), frames(1.7f), frames(2.1f), frames(2.5f)};
  const int toggle_params[] = {RV_PARAM_GAIN_ENABLED, RV_PARAM_GATE_ENABLED, RV_PARAM_COMP_ENABLED,
                               RV_PARAM_COMP_ENABLED, RV_PARAM_GATE_ENABLED, RV_PARAM_GAIN_ENABLED};
  int next_toggle = 0;
  for (int offset = 0; offset < total; offset += block) {
    if (next_toggle < 6 && offset >= toggle_frames[next_toggle]) {
      const int id = toggle_params[next_toggle];
      params.set(id, params.get(id) >= 0.5f ? 0.0f : 1.0f);
      ++next_toggle;
    }
    chain.process(signal.data() + offset, std::min(block, total - offset), params);
  }
  const float max_gain = dbToGain(9.0f + 15.0f);
  const float natural_step =
      max_gain * dbToGain(amplitude_db) * 2.0f * static_cast<float>(kPi) * frequency / kSampleRate;
  const int ramp = frames(BypassFader::kRampMs * 0.001f);
  const float ramp_step = max_gain * dbToGain(amplitude_db) / static_cast<float>(ramp);
  CHECK(maxStep(signal, frames(0.2f), total) <= natural_step + ramp_step);
  CHECK(allFinite(signal));
}

void testChainClipDetection() {
  ParameterBank params;
  params.set(RV_PARAM_GAIN_DB, 30.0f);
  DspChain chain;
  chain.prepare(kSampleRate, 2);
  auto signal = sineSignal(440.0f, -10.0f, frames(0.2f), 2);
  chainInBlocks(chain, signal, params);
  CHECK(chain.meters().clipped);
  params.set(RV_PARAM_GAIN_DB, 0.0f);
  auto settle = sineSignal(440.0f, -20.0f, frames(0.1f), 2);
  chainInBlocks(chain, settle, params);
  chain.resetClip();
  CHECK(!chain.meters().clipped);
  auto quiet = sineSignal(440.0f, -20.0f, frames(0.2f), 2);
  chainInBlocks(chain, quiet, params);
  CHECK(!chain.meters().clipped);
}

void testChainNumericalSafety() {
  ParameterBank params;
  params.set(RV_PARAM_GATE_ENABLED, 1.0f);
  params.set(RV_PARAM_COMP_ENABLED, 1.0f);
  params.set(RV_PARAM_COMP_MAKEUP_DB, 24.0f);
  params.set(RV_PARAM_GAIN_DB, 30.0f);
  DspChain chain;
  chain.prepare(44100.0f, 2);
  auto signal = sineSignal(80.0f, 0.0f, frames(0.5f), 2);
  append(signal, constantSignal(1.0e-30f, frames(2.0f), 2));
  append(signal, constantSignal(-1.0f, frames(0.1f), 2));
  append(signal, constantSignal(0.0f, frames(2.0f), 2));
  chainInBlocks(chain, signal, params, 333);
  CHECK(allFinite(signal));
  const MeterSnapshot m = chain.meters();
  CHECK(std::isfinite(m.output_peak_db) && std::isfinite(m.output_rms_db) && std::isfinite(m.gate_gain_db));
}

float sampleRmsDb(const std::vector<float>& signal, int from, int to) {
  double sum = 0.0;
  for (int i = from; i < to; ++i) {
    const double v = signal[static_cast<std::size_t>(i)];
    sum += v * v;
  }
  return powerToDb(static_cast<float>(sum / std::max(1, to - from)));
}

std::vector<float> sineAt(float frequency, float amplitude, float rate, int count) {
  std::vector<float> out(static_cast<std::size_t>(count));
  for (int i = 0; i < count; ++i) {
    out[static_cast<std::size_t>(i)] =
        amplitude * static_cast<float>(std::sin(2.0 * kPi * frequency * i / static_cast<double>(rate)));
  }
  return out;
}

std::vector<float> runResampler(StreamResampler& resampler, const std::vector<float>& input, int block) {
  std::vector<float> output;
  std::vector<float> scratch(static_cast<std::size_t>(resampler.maxOutputFor(block)));
  for (std::size_t offset = 0; offset < input.size(); offset += static_cast<std::size_t>(block)) {
    const int n = static_cast<int>(std::min<std::size_t>(static_cast<std::size_t>(block), input.size() - offset));
    const int produced = resampler.process(input.data() + offset, n, scratch.data(), static_cast<int>(scratch.size()));
    output.insert(output.end(), scratch.begin(), scratch.begin() + produced);
  }
  return output;
}

int zeroCrossings(const std::vector<float>& signal, int from, int to) {
  int count = 0;
  for (int i = from + 1; i < to; ++i) {
    if ((signal[static_cast<std::size_t>(i - 1)] < 0.0f) != (signal[static_cast<std::size_t>(i)] < 0.0f)) {
      ++count;
    }
  }
  return count;
}

void testResamplerConvertsRateAndPreservesLevel() {
  for (const int block : {1, 37, 512, 1024}) {
    StreamResampler up;
    up.prepare(44100.0, 48000.0, 1024);
    const auto input = sineAt(1000.0f, 0.5f, 44100.0f, 44100);
    const auto output = runResampler(up, input, block);
    CHECK(std::abs(static_cast<int>(output.size()) - 48000) <= 40);
    CHECK_NEAR(sampleRmsDb(output, 4800, 43200), gainToDb(0.5f / std::sqrt(2.0f)), 0.05);
    CHECK(std::abs(zeroCrossings(output, 4800, 43200) - 1600) <= 2);
  }
  StreamResampler down;
  down.prepare(48000.0, 44100.0, 1024);
  const auto passband = runResampler(down, sineAt(5000.0f, 0.5f, 48000.0f, 48000), 480);
  CHECK(std::abs(static_cast<int>(passband.size()) - 44100) <= 40);
  CHECK_NEAR(sampleRmsDb(passband, 4410, 39690), gainToDb(0.5f / std::sqrt(2.0f)), 0.05);
  StreamResampler alias;
  alias.prepare(48000.0, 44100.0, 1024);
  const auto stopband = runResampler(alias, sineAt(23500.0f, 0.5f, 48000.0f, 48000), 480);
  CHECK(sampleRmsDb(stopband, 4410, 39690) < -60.0f);
  StreamResampler same;
  same.prepare(48000.0, 48000.0, 256);
  CHECK(same.passthrough());
}

void testHighPassResponse() {
  HighPassFilter hpf;
  hpf.prepare(kSampleRate, 1);
  hpf.setParameters(true, 100.0f);
  hpf.reset();
  CHECK_NEAR(hpf.magnitudeDb(100.0f), -3.01, 0.05);
  CHECK_NEAR(hpf.magnitudeDb(50.0f), -24.08, 0.2);
  CHECK_NEAR(hpf.magnitudeDb(1000.0f), 0.0, 0.01);
  for (const auto& probe : {std::pair<float, float>{30.0f, -40.0f}, std::pair<float, float>{1000.0f, -0.05f}}) {
    HighPassFilter filter;
    filter.prepare(kSampleRate, 2);
    filter.setParameters(true, 120.0f);
    filter.reset();
    auto signal = sineSignal(probe.first, -6.0f, frames(2.0f), 2);
    processInBlocks(filter, signal, 2);
    const float level = peakDb(signal, frames(1.0f), frames(2.0f), 2) + 6.0f;
    if (probe.first < 100.0f) {
      CHECK(level < probe.second);
    } else {
      CHECK(level > probe.second && level < 0.05f);
    }
  }
}

void testHighPassCutoffSweepIsSmoothAndBypassExact() {
  HighPassFilter hpf;
  hpf.prepare(44100.0f, 1);
  hpf.setParameters(true, 40.0f);
  hpf.reset();
  auto signal = sineSignal(440.0f, -6.0f, frames(1.0f));
  const int total = frames(1.0f);
  for (int offset = 0; offset < total; offset += 256) {
    hpf.setParameters(true, offset < total / 2 ? 250.0f : 40.0f);
    hpf.process(signal.data() + offset, std::min(256, total - offset));
  }
  CHECK(allFinite(signal));
  const float natural = dbToGain(-6.0f) * 2.0f * static_cast<float>(kPi) * 440.0f / 44100.0f;
  CHECK(maxStep(signal, frames(0.1f), total) < natural * 1.3f);

  HighPassFilter off;
  off.prepare(kSampleRate, 2);
  off.setParameters(false, 200.0f);
  off.reset();
  auto noise = noiseSignal(-20.0f, frames(0.5f), 2);
  const auto original = noise;
  processInBlocks(off, noise, 2);
  CHECK(noise == original);
}

void configureFlatEq(Equalizer& eq) {
  eq.setBand(0, 100.0f, 0.0f, 0.71f);
  eq.setBand(1, 250.0f, 0.0f, 1.0f);
  eq.setBand(2, 1000.0f, 0.0f, 1.0f);
  eq.setBand(3, 3500.0f, 0.0f, 1.0f);
  eq.setBand(4, 8000.0f, 0.0f, 0.71f);
}

void testEqualizerMagnitudeResponse() {
  Equalizer eq;
  eq.prepare(kSampleRate, 1);
  configureFlatEq(eq);
  eq.setEnabled(true);
  eq.reset();
  for (float f : {50.0f, 300.0f, 1000.0f, 5000.0f, 15000.0f}) {
    CHECK_NEAR(eq.magnitudeDb(f), 0.0, 0.01);
  }
  eq.setBand(2, 1000.0f, 9.0f, 2.0f);
  eq.reset();
  CHECK_NEAR(eq.magnitudeDb(1000.0f), 9.0, 0.05);
  CHECK(eq.magnitudeDb(250.0f) < 1.0f);
  CHECK(eq.magnitudeDb(4000.0f) < 1.0f);
  eq.setBand(2, 1000.0f, 0.0f, 1.0f);
  eq.setBand(0, 120.0f, -12.0f, 0.71f);
  eq.setBand(4, 6000.0f, 6.0f, 0.71f);
  eq.reset();
  CHECK_NEAR(eq.magnitudeDb(20.0f), -12.0, 0.3);
  CHECK_NEAR(eq.magnitudeDb(120.0f), -6.0, 0.3);
  CHECK_NEAR(eq.magnitudeDb(6000.0f), 3.0, 0.3);
  CHECK_NEAR(eq.magnitudeDb(20000.0f), 6.0, 0.4);
  CHECK(std::fabs(eq.magnitudeDb(1500.0f)) < 0.3f);
  CHECK(Equalizer::bandType(0) == EqBandType::LowShelf);
  CHECK(Equalizer::bandType(2) == EqBandType::Peak);
  CHECK(Equalizer::bandType(4) == EqBandType::HighShelf);
}

void testEqualizerSineGain() {
  struct Probe {
    float frequency;
    float expected_db;
  };
  const Probe probes[] = {{80.0f, 6.0f}, {1000.0f, -9.0f}, {2500.0f, 0.0f}};
  for (const Probe& probe : probes) {
    Equalizer eq;
    eq.prepare(kSampleRate, 2);
    configureFlatEq(eq);
    eq.setBand(0, 200.0f, 6.0f, 0.71f);
    eq.setBand(2, 1000.0f, -9.0f, 4.0f);
    eq.setEnabled(true);
    eq.reset();
    auto signal = sineSignal(probe.frequency, -20.0f, frames(1.5f), 2);
    processInBlocks(eq, signal, 2, 333);
    const float measured = peakDb(signal, frames(0.5f), frames(1.5f), 2) + 20.0f;
    CHECK_NEAR(measured, eq.magnitudeDb(probe.frequency), 0.1);
    CHECK_NEAR(measured, probe.expected_db, 0.6);
    CHECK(allFinite(signal));
  }
}

void testEqualizerBypassIsBitExact() {
  Equalizer eq;
  eq.prepare(kSampleRate, 2);
  eq.setBand(1, 300.0f, 12.0f, 3.0f);
  eq.setBand(3, 4000.0f, -12.0f, 2.0f);
  eq.setEnabled(false);
  eq.reset();
  auto noise = noiseSignal(-18.0f, frames(0.5f), 2);
  const auto original = noise;
  processInBlocks(eq, noise, 2);
  CHECK(noise == original);

  eq.setEnabled(true);
  auto on = noiseSignal(-18.0f, frames(0.3f), 2, 77u);
  processInBlocks(eq, on, 2);
  eq.setEnabled(false);
  auto tail = noiseSignal(-18.0f, frames(0.5f), 2, 99u);
  const auto tail_original = tail;
  processInBlocks(eq, tail, 2);
  bool exact_after = true;
  for (std::size_t i = static_cast<std::size_t>(frames(0.02f)) * 2; i < tail.size(); ++i) {
    exact_after = exact_after && tail[i] == tail_original[i];
  }
  CHECK(exact_after);
  CHECK(eq.bypassMix() == 0.0f);
}

void testEqualizerSweepIsSmoothAndFinite() {
  Equalizer eq;
  eq.prepare(44100.0f, 1);
  configureFlatEq(eq);
  eq.setEnabled(true);
  eq.reset();
  const int total = frames(2.0f);
  auto signal = sineSignal(440.0f, -12.0f, total);
  int step = 0;
  for (int offset = 0; offset < total; offset += 256, ++step) {
    const bool high = (step / 20) % 2 == 0;
    eq.setBand(2, high ? 4000.0f : 300.0f, high ? 15.0f : -15.0f, high ? 8.0f : 0.3f);
    eq.setBand(0, high ? 500.0f : 30.0f, high ? -15.0f : 15.0f, 0.3f);
    eq.process(signal.data() + offset, std::min(256, total - offset));
  }
  CHECK(allFinite(signal));
  CHECK(peakDb(signal, 0, total) < 12.0f);
  const float natural = dbToGain(-12.0f + 15.0f) * 2.0f * static_cast<float>(kPi) * 440.0f / 44100.0f;
  CHECK(maxStep(signal, frames(0.05f), total) < natural * 3.0f);
  eq.setBand(2, 1000.0f, 3.0f, 1.0f);
  eq.setBand(0, 100.0f, 0.0f, 0.71f);
  auto settle = sineSignal(440.0f, -12.0f, frames(0.5f));
  processInBlocks(eq, settle, 1);
  CHECK(eq.settled());
  auto tiny = constantSignal(1.0e-30f, frames(0.5f));
  processInBlocks(eq, tiny, 1);
  CHECK(allFinite(tiny));
}

void testChainEqualizerInOrder() {
  ParameterBank params;
  params.set(RV_PARAM_EQ_ENABLED, 1.0f);
  params.set(RV_PARAM_EQ_BAND_FREQ(2), 1000.0f);
  params.set(RV_PARAM_EQ_BAND_GAIN(2), 6.0f);
  params.set(RV_PARAM_EQ_BAND_Q(2), 1.0f);
  CHECK(!params.set(RV_PARAM_EQ_BAND_GAIN(2), std::nanf("")));
  params.set(RV_PARAM_EQ_BAND_GAIN(4), 40.0f);
  CHECK_NEAR(params.get(RV_PARAM_EQ_BAND_GAIN(4)), 15.0, 1e-6);
  params.set(RV_PARAM_EQ_BAND_GAIN(4), 0.0f);
  DspChain chain;
  chain.prepare(kSampleRate, 1, params);
  CHECK(chain.equalizer().enabled());
  auto signal = sineSignal(1000.0f, -24.0f, frames(1.0f));
  chainInBlocks(chain, signal, params);
  CHECK_NEAR(peakDb(signal, frames(0.5f), frames(1.0f)), -18.0, 0.2);
  params.set(RV_PARAM_EQ_ENABLED, 0.0f);
  auto off = sineSignal(1000.0f, -24.0f, frames(0.5f));
  const auto original = off;
  chainInBlocks(chain, off, params);
  bool exact_after = true;
  for (int i = frames(0.02f); i < frames(0.5f); ++i) {
    exact_after = exact_after && off[static_cast<std::size_t>(i)] == original[static_cast<std::size_t>(i)];
  }
  CHECK(exact_after);
}

std::vector<float> rampSignal(uint32_t frame_count, uint32_t channels, float start) {
  std::vector<float> out(static_cast<std::size_t>(frame_count) * channels);
  for (std::size_t i = 0; i < out.size(); ++i) {
    out[i] = start + static_cast<float>(i) * 1.0e-6f;
  }
  return out;
}

void testMonitorBufferPrimesAndPasses() {
  MonitorBuffer monitor;
  monitor.prepare(48000, 2, 20, 60);
  std::vector<float> out(480 * 2, -1.0f);
  monitor.pull(out.data(), 480);
  CHECK(std::all_of(out.begin(), out.end(), [](float v) { return v == 0.0f; }));
  auto ignored = constantSignal(0.25f, 480, 2);
  monitor.push(ignored.data(), 480);
  monitor.pull(out.data(), 480);
  CHECK(std::all_of(out.begin(), out.end(), [](float v) { return v == 0.0f; }));

  monitor.start(0.0f);
  auto block = constantSignal(0.25f, 480, 2);
  monitor.push(block.data(), 480);
  monitor.pull(out.data(), 480);
  CHECK(std::all_of(out.begin(), out.end(), [](float v) { return v == 0.0f; }));
  monitor.push(block.data(), 480);
  monitor.push(block.data(), 480);
  monitor.pull(out.data(), 480);
  CHECK(out[0] < 0.25f * 0.01f);
  CHECK(out[2 * 479] > 0.0f);
  bool rising = true;
  for (int f = 1; f < 480; ++f) {
    rising = rising && out[static_cast<std::size_t>(f) * 2] >= out[static_cast<std::size_t>(f - 1) * 2];
    rising = rising && out[static_cast<std::size_t>(f) * 2] == out[static_cast<std::size_t>(f) * 2 + 1];
  }
  CHECK(rising);
  for (int i = 0; i < 4; ++i) {
    monitor.push(block.data(), 480);
    monitor.pull(out.data(), 480);
  }
  CHECK(std::all_of(out.begin(), out.end(), [](float v) { return v == 0.25f; }));
  CHECK(monitor.latencyFrames() >= 480 && monitor.latencyFrames() <= 480 + 960);
  CHECK(!monitor.tripped() && monitor.feeding());
}

void testMonitorBufferTrimsAndRecovers() {
  MonitorBuffer monitor;
  monitor.prepare(48000, 1, 20, 60);
  monitor.start(0.0f);
  auto block = rampSignal(480, 1, 0.1f);
  for (int i = 0; i < 20; ++i) {
    monitor.push(block.data(), 480);
  }
  std::vector<float> out(480);
  monitor.pull(out.data(), 480);
  CHECK(monitor.latencyFrames() <= 960 + 480);
  for (int i = 0; i < 5; ++i) {
    monitor.pull(out.data(), 480);
  }
  CHECK(std::all_of(out.begin(), out.end(), [](float v) { return v == 0.0f; }));
  CHECK(monitor.feeding());
  auto steady = constantSignal(0.5f, 480, 1);
  for (int i = 0; i < 10; ++i) {
    monitor.push(steady.data(), 480);
    if (i >= 1) {
      monitor.pull(out.data(), 480);
    }
  }
  CHECK(std::all_of(out.begin(), out.end(), [](float v) { return v == 0.5f; }));

  monitor.setGainDb(-6.0f);
  for (int i = 0; i < 4; ++i) {
    monitor.push(steady.data(), 480);
    monitor.pull(out.data(), 480);
  }
  CHECK_NEAR(out.back(), 0.5 * dbToGain(-6.0f), 1e-5);
  monitor.setGainDb(std::nanf(""));
  monitor.setGainDb(100.0f);
  for (int i = 0; i < 4; ++i) {
    monitor.push(steady.data(), 480);
    monitor.pull(out.data(), 480);
  }
  CHECK_NEAR(out.back(), 0.5 * dbToGain(12.0f), 1e-4);

  monitor.stop();
  monitor.push(steady.data(), 480);
  monitor.pull(out.data(), 480);
  CHECK(out.back() < 0.5f * dbToGain(12.0f) * 0.01f);
  CHECK(out.front() > out[240]);
  monitor.pull(out.data(), 480);
  CHECK(std::all_of(out.begin(), out.end(), [](float v) { return v == 0.0f; }));
}

void testMonitorBufferFeedbackGuard() {
  MonitorBuffer monitor;
  monitor.prepare(48000, 1, 20, 60);
  monitor.start(0.0f);
  auto speech = sineSignal(300.0f, -3.0f, 480);
  auto quiet = sineSignal(300.0f, -12.0f, 480);
  for (int i = 0; i < 60; ++i) {
    const auto& block = (i % 4 == 3) ? quiet : speech;
    monitor.push(block.data(), 480);
    std::vector<float> out(480);
    monitor.pull(out.data(), 480);
  }
  CHECK(!monitor.tripped());
  auto howl = sineSignal(2000.0f, -0.2f, 480);
  int pushed = 0;
  while (!monitor.tripped() && pushed < 200) {
    monitor.push(howl.data(), 480);
    ++pushed;
  }
  CHECK(monitor.tripped());
  CHECK(!monitor.feeding());
  CHECK(pushed * 480 >= static_cast<int>(48000 * MonitorBuffer::kFeedbackMs / 1000) / 2);
  CHECK(pushed * 480 <= static_cast<int>(48000 * MonitorBuffer::kFeedbackMs / 1000) * 3);
  std::vector<float> out(480);
  for (int i = 0; i < 4; ++i) {
    monitor.pull(out.data(), 480);
  }
  CHECK(std::all_of(out.begin(), out.end(), [](float v) { return v == 0.0f; }));

  monitor.resetConsumer();
  monitor.start(0.0f);
  CHECK(!monitor.tripped() && monitor.feeding());
  for (int i = 0; i < 8; ++i) {
    monitor.push(quiet.data(), 480);
    monitor.pull(out.data(), 480);
  }
  CHECK(!monitor.tripped());
  CHECK(peakDb(out, 0, 480) > -13.0f);
}

void testMonitorBufferConcurrent() {
  MonitorBuffer monitor;
  monitor.prepare(48000, 2, 20, 60);
  monitor.start(-3.0f);
  std::atomic<bool> done{false};
  std::atomic<bool> finite{true};
  std::thread consumer([&] {
    std::vector<float> out(256 * 2);
    while (!done.load(std::memory_order_acquire)) {
      monitor.pull(out.data(), 256);
      for (float v : out) {
        if (!std::isfinite(v) || std::fabs(v) > 1.0f) {
          finite.store(false);
        }
      }
      std::this_thread::yield();
    }
  });
  auto block = sineSignal(440.0f, -6.0f, 240, 2);
  for (int i = 0; i < 4000; ++i) {
    monitor.push(block.data(), 240);
    if (i % 500 == 0) {
      monitor.setGainDb(static_cast<float>(-(i / 500)));
    }
    std::this_thread::yield();
  }
  done.store(true, std::memory_order_release);
  consumer.join();
  CHECK(finite.load());
  CHECK(!monitor.tripped());
}

std::vector<float> runSuppressor(NoiseSuppressor& ns, std::vector<float> signal, int channels, int block) {
  processInBlocks(ns, signal, channels, block);
  return signal;
}

void testNoiseSuppressorDryPathLatencyIsExact() {
  NoiseSuppressor ns;
  ns.prepare(kSampleRate, 1);
  ns.setParameters(true, 0.0f);
  ns.reset();
  const auto input = noiseSignal(-20.0f, frames(1.0f), 1);
  const auto output = runSuppressor(ns, input, 1, 333);
  const int delay = ns.latencyFrames() + NoiseSuppressor::kModelDelaySamples;
  bool exact = true;
  for (int i = delay; i < static_cast<int>(input.size()); ++i) {
    if (output[static_cast<std::size_t>(i)] != input[static_cast<std::size_t>(i - delay)]) {
      exact = false;
      break;
    }
  }
  CHECK(exact);
  CHECK(ns.underruns() == 0);
}

void testNoiseSuppressorReducesStationaryNoise() {
  for (const float rate : {48000.0f, 44100.0f}) {
    for (const int channels : {1, 2}) {
      NoiseSuppressor ns;
      ns.prepare(rate, channels);
      ns.setParameters(true, 100.0f);
      ns.reset();
      const int count = static_cast<int>(rate * 4.0f);
      auto noise = noiseSignal(-35.0f, count, channels);
      const float before = sampleRmsDb(noise, count * channels / 2, count * channels);
      const auto output = runSuppressor(ns, noise, channels, 441);
      const float after = sampleRmsDb(output, count * channels / 2, count * channels);
      CHECK(after < before - 12.0f);
      CHECK(allFinite(output));
      CHECK(ns.underruns() == 0);
    }
  }
}

void testNoiseSuppressorWetPathIsAligned() {
  for (const float rate : {48000.0f, 44100.0f}) {
    const int count = static_cast<int>(rate * 2.0f);
    std::vector<float> input(static_cast<std::size_t>(count));
    for (int i = 0; i < count; ++i) {
      const double t = i / static_cast<double>(rate);
      const double envelope = 0.5 + 0.5 * std::sin(2.0 * kPi * 3.0 * t);
      double v = 0.0;
      for (int h = 1; h <= 20; ++h) {
        v += std::sin(2.0 * kPi * 140.0 * h * t + h * 0.7) / h;
      }
      input[static_cast<std::size_t>(i)] = static_cast<float>(0.15 * envelope * v);
    }
    NoiseSuppressor dry_ns;
    dry_ns.prepare(rate, 1);
    dry_ns.setParameters(true, 0.0f);
    dry_ns.reset();
    NoiseSuppressor wet_ns;
    wet_ns.prepare(rate, 1);
    wet_ns.setParameters(true, 100.0f);
    wet_ns.reset();
    const auto dry = runSuppressor(dry_ns, input, 1, 256);
    const auto wet = runSuppressor(wet_ns, input, 1, 256);
    int best_lag = 0;
    double best = -1.0e30;
    for (int lag = -64; lag <= 64; ++lag) {
      double sum = 0.0;
      for (int i = count / 2; i < count - 64; ++i) {
        sum += static_cast<double>(dry[static_cast<std::size_t>(i)]) * wet[static_cast<std::size_t>(i + lag)];
      }
      if (sum > best) {
        best = sum;
        best_lag = lag;
      }
    }
    CHECK(best_lag == 0);
    CHECK(sampleRmsDb(wet, count / 2, count) > sampleRmsDb(dry, count / 2, count) - 6.0f);
  }
}

void testNoiseSuppressorBlockSizesAndToggle() {
  for (const int block : {1, 7, 333, 1024, 4096}) {
    NoiseSuppressor ns;
    ns.prepare(44100.0f, 2);
    ns.setParameters(true, 100.0f);
    ns.reset();
    const auto output = runSuppressor(ns, noiseSignal(-30.0f, 44100, 2), 2, block);
    CHECK(ns.underruns() == 0);
    CHECK(allFinite(output));
  }
  NoiseSuppressor ns;
  ns.prepare(kSampleRate, 1);
  ns.setParameters(false, 100.0f);
  ns.reset();
  auto signal = sineSignal(200.0f, -12.0f, frames(2.0f));
  const auto original = signal;
  const int total = frames(2.0f);
  for (int offset = 0; offset < total; offset += 480) {
    if (offset == frames(0.5f)) {
      ns.setParameters(true, 100.0f);
    }
    if (offset == frames(1.5f)) {
      ns.setParameters(false, 100.0f);
    }
    ns.process(signal.data() + offset, std::min(480, total - offset));
  }
  const float amplitude = dbToGain(-12.0f);
  const float natural = amplitude * 2.0f * static_cast<float>(kPi) * 200.0f / kSampleRate;
  const float ramp = 2.0f * amplitude / static_cast<float>(frames(BypassFader::kRampMs * 0.001f));
  CHECK(maxStep(signal, 0, total) <= natural * 1.5f + ramp * 1.5f);
  bool exact_before = true;
  for (int i = 0; i < frames(0.5f); ++i) {
    exact_before = exact_before && signal[static_cast<std::size_t>(i)] == original[static_cast<std::size_t>(i)];
  }
  CHECK(exact_before);
  bool exact_after = true;
  for (int i = frames(1.6f); i < total; ++i) {
    exact_after = exact_after && signal[static_cast<std::size_t>(i)] == original[static_cast<std::size_t>(i)];
  }
  CHECK(exact_after);
}

void testChainWithNewModulesIsSafe() {
  ParameterBank params;
  params.set(RV_PARAM_HPF_ENABLED, 1.0f);
  params.set(RV_PARAM_HPF_CUTOFF_HZ, 120.0f);
  params.set(RV_PARAM_NS_ENABLED, 1.0f);
  params.set(RV_PARAM_NS_AMOUNT, 80.0f);
  params.set(RV_PARAM_GAIN_DB, 30.0f);
  params.set(RV_PARAM_COMP_ENABLED, 1.0f);
  DspChain chain;
  chain.prepare(44100.0f, 2, params);
  auto signal = sineSignal(40.0f, 0.0f, frames(0.5f), 2);
  append(signal, constantSignal(1.0e-30f, frames(1.0f), 2));
  append(signal, noiseSignal(-30.0f, frames(1.0f), 2));
  chainInBlocks(chain, signal, params, 333);
  CHECK(allFinite(signal));
  const MeterSnapshot m = chain.meters();
  CHECK(std::isfinite(m.output_peak_db) && m.voice_probability >= 0.0f && m.voice_probability <= 1.0f);
  CHECK(chain.highPass().enabled() && chain.noiseSuppressor().enabled());
  CHECK(chain.noiseSuppressor().underruns() == 0);
}

void testRingBufferBasics() {
  SpscRingBuffer<float> ring(10);
  CHECK(ring.capacity() == 16);
  CHECK(ring.availableToRead() == 0);
  CHECK(ring.availableToWrite() == 16);
  std::vector<float> data(20);
  for (std::size_t i = 0; i < data.size(); ++i) {
    data[i] = static_cast<float>(i);
  }
  CHECK(ring.write(data.data(), 12) == 12);
  std::vector<float> out(20, -1.0f);
  CHECK(ring.read(out.data(), 8) == 8);
  CHECK(out[0] == 0.0f && out[7] == 7.0f);
  CHECK(ring.write(data.data() + 12, 8) == 8);
  CHECK(ring.write(data.data(), 10) == 4);
  CHECK(ring.availableToWrite() == 0);
  CHECK(ring.read(out.data(), 20) == 16);
  bool ordered = true;
  for (int i = 0; i < 12; ++i) {
    ordered = ordered && out[static_cast<std::size_t>(i)] == static_cast<float>(i + 8);
  }
  CHECK(ordered);
  CHECK(out[12] == 0.0f && out[15] == 3.0f);
  CHECK(ring.write(data.data(), 5) == 5);
  CHECK(ring.discard(3) == 3);
  CHECK(ring.availableToRead() == 2);
}

void testRingBufferConcurrent() {
  SpscRingBuffer<uint32_t> ring(1024);
  constexpr uint32_t kTotal = 2000000;
  std::atomic<bool> ok{true};
  std::thread consumer([&] {
    uint32_t expected = 0;
    std::vector<uint32_t> buffer(97);
    while (expected < kTotal) {
      const std::size_t n = ring.read(buffer.data(), buffer.size());
      for (std::size_t i = 0; i < n; ++i) {
        if (buffer[i] != expected++) {
          ok.store(false);
        }
      }
      if (n == 0) {
        std::this_thread::yield();
      }
    }
  });
  uint32_t next = 0;
  std::vector<uint32_t> chunk(61);
  while (next < kTotal) {
    const std::size_t want = std::min<std::size_t>(chunk.size(), kTotal - next);
    for (std::size_t i = 0; i < want; ++i) {
      chunk[i] = next + static_cast<uint32_t>(i);
    }
    const std::size_t written = ring.write(chunk.data(), want);
    next += static_cast<uint32_t>(written);
    if (written == 0) {
      std::this_thread::yield();
    }
  }
  consumer.join();
  CHECK(ok.load());
}

std::vector<uint8_t> readFile(const std::string& path) {
  std::ifstream in(path, std::ios::binary);
  return std::vector<uint8_t>(std::istreambuf_iterator<char>(in), std::istreambuf_iterator<char>());
}

uint32_t u32At(const std::vector<uint8_t>& b, std::size_t offset) {
  return static_cast<uint32_t>(b[offset]) | (static_cast<uint32_t>(b[offset + 1]) << 8) |
         (static_cast<uint32_t>(b[offset + 2]) << 16) | (static_cast<uint32_t>(b[offset + 3]) << 24);
}

uint16_t u16At(const std::vector<uint8_t>& b, std::size_t offset) {
  return static_cast<uint16_t>(b[offset] | (b[offset + 1] << 8));
}

bool tagAt(const std::vector<uint8_t>& b, std::size_t offset, const char* tag) {
  return b.size() >= offset + 4 && std::memcmp(b.data() + offset, tag, 4) == 0;
}

std::string tempPath(const char* name) {
  const char* dir = std::getenv("TMPDIR");
#if defined(_WIN32)
  if (dir == nullptr) {
    dir = std::getenv("TEMP");
  }
#endif
  std::string base = dir != nullptr ? dir : "/tmp";
  return base + "/" + name;
}

void testWavWriterPcm16() {
  const std::string path = tempPath("revoice_test_s16.wav");
  WavWriter writer;
  CHECK(writer.open(path, 48000, 1, WavSampleFormat::kInt16));
  auto signal = sineSignal(1000.0f, -6.0f, 1000);
  signal[10] = 1.5f;
  signal[11] = -1.5f;
  signal[12] = 0.0f;
  CHECK(writer.write(signal.data(), 500));
  CHECK(writer.updateHeader());
  auto partial = readFile(path);
  CHECK(partial.size() == 44u + 1000u);
  CHECK(u32At(partial, 40) == 1000u);
  CHECK(writer.write(signal.data() + 500, 500));
  CHECK(writer.framesWritten() == 1000u);
  CHECK(writer.close());

  const auto bytes = readFile(path);
  CHECK(bytes.size() == 44u + 2000u);
  CHECK(tagAt(bytes, 0, "RIFF") && tagAt(bytes, 8, "WAVE") && tagAt(bytes, 12, "fmt ") && tagAt(bytes, 36, "data"));
  CHECK(u32At(bytes, 4) == 36u + 2000u);
  CHECK(u32At(bytes, 16) == 16u);
  CHECK(u16At(bytes, 20) == 1u);
  CHECK(u16At(bytes, 22) == 1u);
  CHECK(u32At(bytes, 24) == 48000u);
  CHECK(u32At(bytes, 28) == 96000u);
  CHECK(u16At(bytes, 32) == 2u);
  CHECK(u16At(bytes, 34) == 16u);
  CHECK(u32At(bytes, 40) == 2000u);
  CHECK(static_cast<int16_t>(u16At(bytes, 44 + 20)) == 32767);
  CHECK(static_cast<int16_t>(u16At(bytes, 44 + 22)) == -32768);
  CHECK(std::abs(static_cast<int16_t>(u16At(bytes, 44 + 24))) <= 1);
  std::remove(path.c_str());
}

void testWavWriterPcm24OddPadding() {
  const std::string path = tempPath("revoice_test_s24.wav");
  WavWriter writer;
  CHECK(writer.open(path, 44100, 1, WavSampleFormat::kInt24));
  std::vector<float> signal = {0.5f, -0.5f, 1.0f};
  CHECK(writer.write(signal.data(), 3));
  CHECK(writer.close());
  const auto bytes = readFile(path);
  CHECK(bytes.size() == 44u + 9u + 1u);
  CHECK(u32At(bytes, 40) == 9u);
  CHECK(u32At(bytes, 4) == 36u + 9u + 1u);
  CHECK(u16At(bytes, 34) == 24u);
  CHECK(u16At(bytes, 32) == 3u);
  const int32_t first = static_cast<int32_t>(bytes[44] | (bytes[45] << 8) | (bytes[46] << 16));
  CHECK(first == 4194304 || first == 4194303);
  const int32_t third = static_cast<int32_t>(bytes[50] | (bytes[51] << 8) | (bytes[52] << 16));
  CHECK(third == 8388607);
  std::remove(path.c_str());
}

void testWavWriterFloatStereo() {
  const std::string path = tempPath("revoice_test_f32.wav");
  WavWriter writer;
  CHECK(writer.open(path, 48000, 2, WavSampleFormat::kFloat32));
  std::vector<float> signal = {0.25f, -0.75f, 0.5f, 0.125f};
  CHECK(writer.write(signal.data(), 2));
  CHECK(writer.close());
  const auto bytes = readFile(path);
  CHECK(bytes.size() == 58u + 16u);
  CHECK(u32At(bytes, 16) == 18u);
  CHECK(u16At(bytes, 20) == 3u);
  CHECK(u16At(bytes, 22) == 2u);
  CHECK(u16At(bytes, 32) == 8u);
  CHECK(u16At(bytes, 34) == 32u);
  CHECK(tagAt(bytes, 38, "fact"));
  CHECK(u32At(bytes, 46) == 2u);
  CHECK(tagAt(bytes, 50, "data"));
  CHECK(u32At(bytes, 54) == 16u);
  CHECK(u32At(bytes, 4) == 50u + 16u);
  float second = 0.0f;
  std::memcpy(&second, bytes.data() + 58 + 4, sizeof(float));
  CHECK(second == -0.75f);
  std::remove(path.c_str());
}

void testWavWriterRejectsBadPath() {
  WavWriter writer;
  CHECK(!writer.open(tempPath("missing_dir_revoice/x.wav"), 48000, 1, WavSampleFormat::kInt16));
  CHECK(!writer.isOpen());
  CHECK(!writer.write(nullptr, 0));
}

struct TestCase {
  const char* name;
  void (*run)();
};

}

int main() {
  const TestCase tests[] = {
      {"decibel conversions", testDecibelConversions},
      {"linear smoother", testLinearSmoother},
      {"gain accuracy", testGainAccuracy},
      {"gain ramp is smooth", testGainRampIsSmooth},
      {"gain bypass is bit exact", testGainBypassIsBitExact},
      {"gain toggle ramps within 10 ms", testGainToggleRampsWithinTenMs},
      {"gate cuts noise below threshold", testGateCutsNoiseBelowThreshold},
      {"gate passes sine above threshold", testGatePassesSineAboveThreshold},
      {"gate speech bursts with noise floor", testGateSpeechBurstsWithNoiseFloor},
      {"gate attack is linear ramp", testGateAttackIsLinearRamp},
      {"gate hold and release", testGateHoldAndRelease},
      {"gate bypass is bit exact", testGateBypassIsBitExact},
      {"gate toggle ramps within 10 ms", testGateToggleRampsWithinTenMs},
      {"gate stereo linked", testGateStereoLinked},
      {"compressor static curve hard knee", testCompressorStaticCurveHardKnee},
      {"compressor ratios", testCompressorRatios},
      {"compressor sine ratio", testCompressorSineRatio},
      {"compressor below threshold is unity", testCompressorBelowThresholdIsUnity},
      {"compressor soft knee", testCompressorSoftKnee},
      {"compressor makeup gain", testCompressorMakeupGain},
      {"compressor attack release timing", testCompressorAttackReleaseTiming},
      {"compressor bypass is bit exact", testCompressorBypassIsBitExact},
      {"compressor toggle ramps within 10 ms", testCompressorToggleRampsWithinTenMs},
      {"parameter bank", testParameterBank},
      {"chain meters and order", testChainMetersAndOrder},
      {"chain all bypassed is bit exact", testChainAllBypassedIsBitExact},
      {"chain toggle during sine has no clicks", testChainToggleDuringSineHasNoClicks},
      {"chain clip detection", testChainClipDetection},
      {"chain numerical safety", testChainNumericalSafety},
      {"resampler converts rate and preserves level", testResamplerConvertsRateAndPreservesLevel},
      {"high pass response", testHighPassResponse},
      {"high pass sweep smooth and bypass exact", testHighPassCutoffSweepIsSmoothAndBypassExact},
      {"noise suppressor dry path latency exact", testNoiseSuppressorDryPathLatencyIsExact},
      {"noise suppressor reduces stationary noise", testNoiseSuppressorReducesStationaryNoise},
      {"noise suppressor wet path aligned", testNoiseSuppressorWetPathIsAligned},
      {"noise suppressor block sizes and toggle", testNoiseSuppressorBlockSizesAndToggle},
      {"chain with new modules is safe", testChainWithNewModulesIsSafe},
      {"equalizer magnitude response", testEqualizerMagnitudeResponse},
      {"equalizer sine gain", testEqualizerSineGain},
      {"equalizer bypass is bit exact", testEqualizerBypassIsBitExact},
      {"equalizer sweep smooth and finite", testEqualizerSweepIsSmoothAndFinite},
      {"chain equalizer in order", testChainEqualizerInOrder},
      {"monitor buffer primes and passes", testMonitorBufferPrimesAndPasses},
      {"monitor buffer trims and recovers", testMonitorBufferTrimsAndRecovers},
      {"monitor buffer feedback guard", testMonitorBufferFeedbackGuard},
      {"monitor buffer concurrent", testMonitorBufferConcurrent},
      {"ring buffer basics", testRingBufferBasics},
      {"ring buffer concurrent", testRingBufferConcurrent},
      {"wav writer pcm16", testWavWriterPcm16},
      {"wav writer pcm24 odd padding", testWavWriterPcm24OddPadding},
      {"wav writer float stereo", testWavWriterFloatStereo},
      {"wav writer rejects bad path", testWavWriterRejectsBadPath},
  };
  int failed_tests = 0;
  for (const TestCase& test : tests) {
    const int before = g_failures;
    test.run();
    const bool passed = g_failures == before;
    if (!passed) {
      ++failed_tests;
    }
    std::printf("[%s] %s\n", passed ? "PASS" : "FAIL", test.name);
  }
  std::printf("\n%d checks, %d failed checks, %d failed tests\n", g_checks, g_failures, failed_tests);
  return g_failures == 0 ? 0 : 1;
}
