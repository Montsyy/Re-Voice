#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>

#if defined(__SSE__) || defined(_M_X64) || defined(_M_AMD64) || (defined(_M_IX86_FP) && _M_IX86_FP >= 1)
#include <xmmintrin.h>
#define REVOICE_HAS_SSE_CSR 1
#endif

namespace revoice::dsp {

constexpr float kSilenceDb = -120.0f;
constexpr float kSilenceGain = 1.0e-6f;

inline float dbToGain(float db) {
  return std::pow(10.0f, db * 0.05f);
}

inline float gainToDb(float gain) {
  return gain > kSilenceGain ? 20.0f * std::log10(gain) : kSilenceDb;
}

inline float powerToDb(float power) {
  return power > kSilenceGain * kSilenceGain ? 10.0f * std::log10(power) : kSilenceDb;
}

inline float msToSamples(float ms, float sample_rate) {
  return std::max(1.0f, ms * 0.001f * sample_rate);
}

inline float onePoleCoefficient(float ms, float sample_rate) {
  return std::exp(-1.0f / msToSamples(ms, sample_rate));
}

class LinearSmoother {
 public:
  void reset(float sample_rate, float ramp_ms, float value) {
    ramp_samples_ = static_cast<int>(msToSamples(ramp_ms, sample_rate));
    current_ = value;
    target_ = value;
    step_ = 0.0f;
    remaining_ = 0;
  }

  void setTarget(float target) {
    if (target == target_) {
      return;
    }
    target_ = target;
    remaining_ = ramp_samples_;
    step_ = (target_ - current_) / static_cast<float>(remaining_);
  }

  float next() {
    if (remaining_ > 0) {
      --remaining_;
      current_ = remaining_ == 0 ? target_ : current_ + step_;
    }
    return current_;
  }

  void skip(int samples) {
    if (remaining_ <= 0 || samples <= 0) {
      return;
    }
    if (samples >= remaining_) {
      current_ = target_;
      remaining_ = 0;
      return;
    }
    current_ += step_ * static_cast<float>(samples);
    remaining_ -= samples;
  }

  float current() const { return current_; }
  float target() const { return target_; }
  bool isSmoothing() const { return remaining_ > 0; }
  int rampSamples() const { return ramp_samples_; }

 private:
  float current_ = 0.0f;
  float target_ = 0.0f;
  float step_ = 0.0f;
  int ramp_samples_ = 1;
  int remaining_ = 0;
};

inline float applyMix(float gain, float mix) {
  return 1.0f + mix * (gain - 1.0f);
}

class BypassFader {
 public:
  static constexpr float kRampMs = 10.0f;

  void reset(float sample_rate, bool enabled) { mix_.reset(sample_rate, kRampMs, enabled ? 1.0f : 0.0f); }
  void setEnabled(bool enabled) { mix_.setTarget(enabled ? 1.0f : 0.0f); }
  float next() { return mix_.next(); }
  void skip(int samples) { mix_.skip(samples); }

  float mix() const { return mix_.current(); }
  bool enabled() const { return mix_.target() > 0.5f; }
  bool isBypassed() const { return !mix_.isSmoothing() && mix_.current() <= 0.0f; }
  bool isActive() const { return !mix_.isSmoothing() && mix_.current() >= 1.0f; }
  int rampSamples() const { return mix_.rampSamples(); }

 private:
  LinearSmoother mix_;
};

class ScopedNoDenormals {
 public:
  ScopedNoDenormals() noexcept {
#if defined(REVOICE_HAS_SSE_CSR)
    saved_ = _mm_getcsr();
    _mm_setcsr(static_cast<unsigned int>(saved_) | 0x8040u);
#elif defined(__aarch64__)
    uint64_t fpcr = 0;
    __asm__ __volatile__("mrs %0, fpcr" : "=r"(fpcr));
    saved_ = fpcr;
    __asm__ __volatile__("msr fpcr, %0" : : "r"(fpcr | (1ull << 24)));
#elif defined(__arm__) && defined(__ARM_FP)
    uint32_t fpscr = 0;
    __asm__ __volatile__("vmrs %0, fpscr" : "=r"(fpscr));
    saved_ = fpscr;
    __asm__ __volatile__("vmsr fpscr, %0" : : "r"(fpscr | (1u << 24)));
#endif
  }

  ~ScopedNoDenormals() noexcept {
#if defined(REVOICE_HAS_SSE_CSR)
    _mm_setcsr(static_cast<unsigned int>(saved_));
#elif defined(__aarch64__)
    __asm__ __volatile__("msr fpcr, %0" : : "r"(saved_));
#elif defined(__arm__) && defined(__ARM_FP)
    uint32_t value = static_cast<uint32_t>(saved_);
    __asm__ __volatile__("vmsr fpscr, %0" : : "r"(value));
#endif
  }

  ScopedNoDenormals(const ScopedNoDenormals&) = delete;
  ScopedNoDenormals& operator=(const ScopedNoDenormals&) = delete;

 private:
  uint64_t saved_ = 0;
};

}
