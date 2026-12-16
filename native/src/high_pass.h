#pragma once

#include <array>

#include "audio_engine.h"
#include "dsp_common.h"

namespace revoice::dsp {

struct Biquad {
  float b0 = 1.0f;
  float b1 = 0.0f;
  float b2 = 0.0f;
  float a1 = 0.0f;
  float a2 = 0.0f;
};

class HighPassFilter {
 public:
  static constexpr int kSections = 2;
  static constexpr float kSmoothingMs = 20.0f;

  void prepare(float sample_rate, int channels);
  void reset();
  void setParameters(bool enabled, float cutoff_hz);
  void process(float* interleaved, int frames);

  bool enabled() const { return enabled_; }
  float cutoffHz() const { return target_hz_; }
  float currentCutoffHz() const { return current_hz_; }
  float bypassMix() const { return bypass_.mix(); }
  float magnitudeDb(float frequency_hz) const;

 private:
  void updateCoefficients(float cutoff_hz);
  void filterBlock(float* interleaved, int start, int count, bool crossfade);

  float sample_rate_ = 48000.0f;
  int channels_ = 1;
  bool enabled_ = false;
  float target_hz_ = 100.0f;
  float current_hz_ = 100.0f;
  float smoothing_ = 0.0f;
  std::array<Biquad, kSections> sections_{};
  std::array<std::array<std::array<float, 2>, kSections>, RV_MAX_CHANNELS> state_{};
  BypassFader bypass_;
};

}
