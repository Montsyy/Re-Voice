#pragma once

#include "dsp_common.h"

namespace revoice::dsp {

class Gain {
 public:
  static constexpr float kParameterRampMs = 20.0f;

  void prepare(float sample_rate, int channels);
  void reset();
  void setEnabled(bool enabled);
  void setGainDb(float gain_db);
  void process(float* interleaved, int frames);

  bool enabled() const { return enabled_; }
  float gainDb() const { return gain_db_; }
  float bypassMix() const { return bypass_.mix(); }
  float appliedGain() const { return applyMix(gain_.current(), bypass_.mix()); }

 private:
  LinearSmoother gain_;
  BypassFader bypass_;
  float sample_rate_ = 48000.0f;
  int channels_ = 1;
  float gain_db_ = 0.0f;
  bool enabled_ = true;
};

}
