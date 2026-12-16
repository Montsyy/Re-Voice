#include "equalizer.h"

#include <complex>

namespace revoice::dsp {

namespace {

constexpr float kPi = 3.14159265358979323846f;
constexpr int kSubBlock = 32;

float approach(float current, float target, float amount, float epsilon) {
  const float next = current + (target - current) * amount;
  return std::fabs(next - target) < epsilon ? target : next;
}

float approachGeometric(float current, float target, float amount, float epsilon) {
  const float next = current * std::pow(target / current, amount);
  return std::fabs(next - target) < epsilon ? target : next;
}

}

EqBandType Equalizer::bandType(int band) {
  if (band <= 0) {
    return EqBandType::LowShelf;
  }
  if (band >= kBands - 1) {
    return EqBandType::HighShelf;
  }
  return EqBandType::Peak;
}

void Equalizer::prepare(float sample_rate, int channels) {
  sample_rate_ = sample_rate;
  channels_ = std::clamp(channels, 1, RV_MAX_CHANNELS);
  smoothing_ = 1.0f - std::exp(-static_cast<float>(kSubBlock) / msToSamples(kSmoothingMs, sample_rate_));
  for (int b = 0; b < kBands; ++b) {
    Band& band = bands_[static_cast<std::size_t>(b)];
    band.target.frequency_hz = std::clamp(band.target.frequency_hz, 10.0f, sample_rate_ * 0.45f);
  }
  reset();
}

void Equalizer::clearState() {
  for (auto& channel : state_) {
    for (auto& band : channel) {
      band = {0.0f, 0.0f};
    }
  }
}

void Equalizer::reset() {
  for (int b = 0; b < kBands; ++b) {
    updateBand(b, true);
  }
  clearState();
  bypass_.reset(sample_rate_, enabled_);
}

void Equalizer::setEnabled(bool enabled) {
  if (enabled == enabled_) {
    return;
  }
  enabled_ = enabled;
  if (enabled && bypass_.isBypassed()) {
    clearState();
    for (int b = 0; b < kBands; ++b) {
      updateBand(b, true);
    }
  }
  bypass_.setEnabled(enabled);
}

void Equalizer::setBand(int band, float frequency_hz, float gain_db, float q) {
  if (band < 0 || band >= kBands) {
    return;
  }
  EqBandSettings& target = bands_[static_cast<std::size_t>(band)].target;
  target.frequency_hz = std::clamp(frequency_hz, 10.0f, sample_rate_ * 0.45f);
  target.gain_db = std::clamp(gain_db, -24.0f, 24.0f);
  target.q = std::clamp(q, 0.1f, 16.0f);
}

Biquad Equalizer::design(EqBandType type, const EqBandSettings& s, float sample_rate) {
  const float a = std::pow(10.0f, s.gain_db / 40.0f);
  const float w0 = 2.0f * kPi * s.frequency_hz / sample_rate;
  const float cos_w0 = std::cos(w0);
  const float sin_w0 = std::sin(w0);
  const float alpha = sin_w0 / (2.0f * s.q);
  float b0 = 1.0f;
  float b1 = 0.0f;
  float b2 = 0.0f;
  float a0 = 1.0f;
  float a1 = 0.0f;
  float a2 = 0.0f;
  switch (type) {
    case EqBandType::Peak:
      b0 = 1.0f + alpha * a;
      b1 = -2.0f * cos_w0;
      b2 = 1.0f - alpha * a;
      a0 = 1.0f + alpha / a;
      a1 = -2.0f * cos_w0;
      a2 = 1.0f - alpha / a;
      break;
    case EqBandType::LowShelf: {
      const float k = 2.0f * std::sqrt(a) * alpha;
      b0 = a * ((a + 1.0f) - (a - 1.0f) * cos_w0 + k);
      b1 = 2.0f * a * ((a - 1.0f) - (a + 1.0f) * cos_w0);
      b2 = a * ((a + 1.0f) - (a - 1.0f) * cos_w0 - k);
      a0 = (a + 1.0f) + (a - 1.0f) * cos_w0 + k;
      a1 = -2.0f * ((a - 1.0f) + (a + 1.0f) * cos_w0);
      a2 = (a + 1.0f) + (a - 1.0f) * cos_w0 - k;
      break;
    }
    case EqBandType::HighShelf: {
      const float k = 2.0f * std::sqrt(a) * alpha;
      b0 = a * ((a + 1.0f) + (a - 1.0f) * cos_w0 + k);
      b1 = -2.0f * a * ((a - 1.0f) + (a + 1.0f) * cos_w0);
      b2 = a * ((a + 1.0f) + (a - 1.0f) * cos_w0 - k);
      a0 = (a + 1.0f) - (a - 1.0f) * cos_w0 + k;
      a1 = 2.0f * ((a - 1.0f) - (a + 1.0f) * cos_w0);
      a2 = (a + 1.0f) - (a - 1.0f) * cos_w0 - k;
      break;
    }
  }
  Biquad q;
  q.b0 = b0 / a0;
  q.b1 = b1 / a0;
  q.b2 = b2 / a0;
  q.a1 = a1 / a0;
  q.a2 = a2 / a0;
  return q;
}

void Equalizer::updateBand(int index, bool snap) {
  Band& band = bands_[static_cast<std::size_t>(index)];
  if (snap) {
    band.current = band.target;
  } else {
    band.current.frequency_hz =
        approachGeometric(band.current.frequency_hz, band.target.frequency_hz, smoothing_, 0.01f);
    band.current.gain_db = approach(band.current.gain_db, band.target.gain_db, smoothing_, 0.001f);
    band.current.q = approachGeometric(band.current.q, band.target.q, smoothing_, 0.0005f);
  }
  band.coefficients = design(bandType(index), band.current, sample_rate_);
}

bool Equalizer::settled() const {
  for (const Band& band : bands_) {
    if (band.current.frequency_hz != band.target.frequency_hz || band.current.gain_db != band.target.gain_db ||
        band.current.q != band.target.q) {
      return false;
    }
  }
  return true;
}

float Equalizer::magnitudeDb(float frequency_hz) const {
  const float w = 2.0f * kPi * frequency_hz / sample_rate_;
  const std::complex<float> z1 = std::polar(1.0f, -w);
  const std::complex<float> z2 = z1 * z1;
  float magnitude = 1.0f;
  for (const Band& band : bands_) {
    const Biquad& q = band.coefficients;
    const std::complex<float> num = q.b0 + q.b1 * z1 + q.b2 * z2;
    const std::complex<float> den = 1.0f + q.a1 * z1 + q.a2 * z2;
    magnitude *= std::abs(num / den);
  }
  return gainToDb(magnitude);
}

void Equalizer::filterBlock(float* interleaved, int start, int count, bool crossfade) {
  for (int f = start; f < start + count; ++f) {
    const float mix = crossfade ? bypass_.next() : 1.0f;
    float* frame = interleaved + f * channels_;
    for (int c = 0; c < channels_; ++c) {
      const float dry = frame[c];
      float x = dry;
      auto& channel_state = state_[static_cast<std::size_t>(c)];
      for (int b = 0; b < kBands; ++b) {
        const Biquad& q = bands_[static_cast<std::size_t>(b)].coefficients;
        auto& z = channel_state[static_cast<std::size_t>(b)];
        const float y = q.b0 * x + z[0];
        z[0] = q.b1 * x - q.a1 * y + z[1];
        z[1] = q.b2 * x - q.a2 * y;
        x = y;
      }
      frame[c] = crossfade ? dry + mix * (x - dry) : x;
    }
  }
}

void Equalizer::process(float* interleaved, int frames) {
  if (bypass_.isBypassed()) {
    return;
  }
  for (int start = 0; start < frames; start += kSubBlock) {
    const int count = std::min(kSubBlock, frames - start);
    for (int b = 0; b < kBands; ++b) {
      const Band& band = bands_[static_cast<std::size_t>(b)];
      if (band.current.frequency_hz != band.target.frequency_hz || band.current.gain_db != band.target.gain_db ||
          band.current.q != band.target.q) {
        updateBand(b, false);
      }
    }
    filterBlock(interleaved, start, count, !bypass_.isActive());
  }
}

}
