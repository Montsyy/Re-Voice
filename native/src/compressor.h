#pragma once

#include "dsp_common.h"

namespace revoice::dsp {

class Compressor {
 public:
  static constexpr float kDefaultKneeDb = 6.0f;
  static constexpr float kMakeupRampMs = 20.0f;

  void prepare(float sample_rate, int channels);
  void reset();
  void setParameters(bool enabled, float threshold_db, float ratio, float attack_ms, float release_ms,
                     float makeup_db);
  void setKneeDb(float knee_db);
  void process(float* interleaved, int frames);

  float staticOutputDb(float input_db) const;
  bool enabled() const { return enabled_; }
  float bypassMix() const { return bypass_.mix(); }
  float detectorReductionDb() const { return reduction_db_; }
  float appliedReductionDb() const { return reduction_db_ * bypass_.mix(); }
  float currentMakeupDb() const { return makeup_db_smoothed_.current(); }

 private:
  void updateCoefficients();

  float sample_rate_ = 48000.0f;
  int channels_ = 1;
  bool enabled_ = false;
  float threshold_db_ = -18.0f;
  float ratio_ = 3.0f;
  float attack_ms_ = 10.0f;
  float release_ms_ = 120.0f;
  float knee_db_ = kDefaultKneeDb;
  float makeup_db_ = 0.0f;
  bool dirty_ = true;

  float attack_coeff_ = 0.0f;
  float release_coeff_ = 0.0f;
  float reduction_db_ = 0.0f;
  LinearSmoother makeup_db_smoothed_;
  BypassFader bypass_;
};

}
