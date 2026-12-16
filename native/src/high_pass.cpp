#include "high_pass.h"

#include <complex>

namespace revoice::dsp {

namespace {

constexpr float kPi = 3.14159265358979323846f;
constexpr std::array<float, HighPassFilter::kSections> kButterworthQ = {0.54119610f, 1.30656296f};
constexpr int kSubBlock = 32;

}

void HighPassFilter::prepare(float sample_rate, int channels) {
  sample_rate_ = sample_rate;
  channels_ = std::clamp(channels, 1, RV_MAX_CHANNELS);
  smoothing_ = 1.0f - std::exp(-static_cast<float>(kSubBlock) / msToSamples(kSmoothingMs, sample_rate_));
  reset();
}

void HighPassFilter::reset() {
  current_hz_ = target_hz_;
  updateCoefficients(current_hz_);
  for (auto& channel : state_) {
    for (auto& section : channel) {
      section = {0.0f, 0.0f};
    }
  }
  bypass_.reset(sample_rate_, enabled_);
}

void HighPassFilter::setParameters(bool enabled, float cutoff_hz) {
  const float nyquist_limit = sample_rate_ * 0.45f;
  target_hz_ = std::clamp(cutoff_hz, 10.0f, nyquist_limit);
  if (enabled != enabled_) {
    enabled_ = enabled;
    if (enabled && bypass_.isBypassed()) {
      for (auto& channel : state_) {
        for (auto& section : channel) {
          section = {0.0f, 0.0f};
        }
      }
      current_hz_ = target_hz_;
      updateCoefficients(current_hz_);
    }
    bypass_.setEnabled(enabled);
  }
}

void HighPassFilter::updateCoefficients(float cutoff_hz) {
  const float w0 = 2.0f * kPi * cutoff_hz / sample_rate_;
  const float cos_w0 = std::cos(w0);
  const float sin_w0 = std::sin(w0);
  for (int s = 0; s < kSections; ++s) {
    const float alpha = sin_w0 / (2.0f * kButterworthQ[static_cast<std::size_t>(s)]);
    const float a0 = 1.0f + alpha;
    Biquad& q = sections_[static_cast<std::size_t>(s)];
    q.b0 = (1.0f + cos_w0) * 0.5f / a0;
    q.b1 = -(1.0f + cos_w0) / a0;
    q.b2 = q.b0;
    q.a1 = -2.0f * cos_w0 / a0;
    q.a2 = (1.0f - alpha) / a0;
  }
}

float HighPassFilter::magnitudeDb(float frequency_hz) const {
  const float w = 2.0f * kPi * frequency_hz / sample_rate_;
  const std::complex<float> z1 = std::polar(1.0f, -w);
  const std::complex<float> z2 = z1 * z1;
  float magnitude = 1.0f;
  for (const Biquad& q : sections_) {
    const std::complex<float> num = q.b0 + q.b1 * z1 + q.b2 * z2;
    const std::complex<float> den = 1.0f + q.a1 * z1 + q.a2 * z2;
    magnitude *= std::abs(num / den);
  }
  return gainToDb(magnitude);
}

void HighPassFilter::filterBlock(float* interleaved, int start, int count, bool crossfade) {
  for (int f = start; f < start + count; ++f) {
    const float mix = crossfade ? bypass_.next() : 1.0f;
    float* frame = interleaved + f * channels_;
    for (int c = 0; c < channels_; ++c) {
      const float dry = frame[c];
      float x = dry;
      auto& channel_state = state_[static_cast<std::size_t>(c)];
      for (int s = 0; s < kSections; ++s) {
        const Biquad& q = sections_[static_cast<std::size_t>(s)];
        auto& z = channel_state[static_cast<std::size_t>(s)];
        const float y = q.b0 * x + z[0];
        z[0] = q.b1 * x - q.a1 * y + z[1];
        z[1] = q.b2 * x - q.a2 * y;
        x = y;
      }
      frame[c] = crossfade ? dry + mix * (x - dry) : x;
    }
  }
}

void HighPassFilter::process(float* interleaved, int frames) {
  if (bypass_.isBypassed()) {
    return;
  }
  for (int start = 0; start < frames; start += kSubBlock) {
    const int count = std::min(kSubBlock, frames - start);
    if (current_hz_ != target_hz_) {
      const float ratio = target_hz_ / current_hz_;
      current_hz_ *= std::pow(ratio, smoothing_);
      if (std::fabs(current_hz_ - target_hz_) < 0.01f) {
        current_hz_ = target_hz_;
      }
      updateCoefficients(current_hz_);
    }
    filterBlock(interleaved, start, count, !bypass_.isActive());
  }
}

}
