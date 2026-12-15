#pragma once

#include "dsp_common.h"

namespace revoice::dsp {

class NoiseGate {
 public:
  static constexpr float kFloorDb = -80.0f;
  static constexpr float kHysteresisDb = 3.0f;
  static constexpr float kDetectorReleaseMs = 20.0f;

  void prepare(float sample_rate, int channels);
  void reset();
  void setParameters(bool enabled, float threshold_db, float attack_ms, float hold_ms, float release_ms);
  void process(float* interleaved, int frames);

  bool enabled() const { return enabled_; }
  bool isOpen() const { return open_; }
  float bypassMix() const { return bypass_.mix(); }
  float detectorGain() const { return gain_; }
  float appliedGain() const { return applyMix(gain_, bypass_.mix()); }
  float appliedGainDb() const { return gainToDb(appliedGain()); }

 private:
  void updateCoefficients();

  float sample_rate_ = 48000.0f;
  int channels_ = 1;
  bool enabled_ = false;
  float threshold_db_ = -50.0f;
  float attack_ms_ = 5.0f;
  float hold_ms_ = 80.0f;
  float release_ms_ = 150.0f;
  bool dirty_ = true;

  float open_threshold_ = 0.0f;
  float close_threshold_ = 0.0f;
  float floor_gain_ = 0.0f;
  float attack_step_ = 1.0f;
  float release_factor_ = 0.0f;
  float detector_release_ = 0.0f;
  int hold_samples_ = 0;

  BypassFader bypass_;
  float envelope_ = 0.0f;
  float gain_ = 1.0f;
  int hold_counter_ = 0;
  bool open_ = false;
};

}
