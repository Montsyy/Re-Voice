#include "compressor.h"

namespace revoice::dsp {

void Compressor::prepare(float sample_rate, int channels) {
  sample_rate_ = sample_rate;
  channels_ = std::max(1, channels);
  dirty_ = true;
  reset();
}

void Compressor::reset() {
  reduction_db_ = 0.0f;
  makeup_db_smoothed_.reset(sample_rate_, kMakeupRampMs, makeup_db_);
  bypass_.reset(sample_rate_, enabled_);
  updateCoefficients();
}

void Compressor::setParameters(bool enabled, float threshold_db, float ratio, float attack_ms, float release_ms,
                               float makeup_db) {
  if (enabled != enabled_) {
    enabled_ = enabled;
    bypass_.setEnabled(enabled);
  }
  if (makeup_db != makeup_db_) {
    makeup_db_ = makeup_db;
    makeup_db_smoothed_.setTarget(makeup_db_);
  }
  if (!dirty_ && threshold_db == threshold_db_ && ratio == ratio_ && attack_ms == attack_ms_ &&
      release_ms == release_ms_) {
    return;
  }
  threshold_db_ = threshold_db;
  ratio_ = std::max(1.0f, ratio);
  attack_ms_ = attack_ms;
  release_ms_ = release_ms;
  updateCoefficients();
}

void Compressor::setKneeDb(float knee_db) {
  knee_db_ = std::max(0.0f, knee_db);
}

void Compressor::updateCoefficients() {
  attack_coeff_ = onePoleCoefficient(attack_ms_, sample_rate_);
  release_coeff_ = onePoleCoefficient(release_ms_, sample_rate_);
  dirty_ = false;
}

float Compressor::staticOutputDb(float input_db) const {
  if (ratio_ <= 1.0f) {
    return input_db;
  }
  const float over = input_db - threshold_db_;
  const float slope = 1.0f / ratio_ - 1.0f;
  if (knee_db_ > 0.0f && 2.0f * std::fabs(over) <= knee_db_) {
    const float t = over + knee_db_ * 0.5f;
    return input_db + slope * t * t / (2.0f * knee_db_);
  }
  if (over > 0.0f) {
    return threshold_db_ + over / ratio_;
  }
  return input_db;
}

void Compressor::process(float* interleaved, int frames) {
  for (int f = 0; f < frames; ++f) {
    float* frame = interleaved + f * channels_;
    float peak = 0.0f;
    for (int c = 0; c < channels_; ++c) {
      peak = std::max(peak, std::fabs(frame[c]));
    }
    const float input_db = gainToDb(peak);
    const float target = std::max(0.0f, input_db - staticOutputDb(input_db));
    const float coeff = target > reduction_db_ ? attack_coeff_ : release_coeff_;
    reduction_db_ = target + coeff * (reduction_db_ - target);
    if (reduction_db_ < 1.0e-6f) {
      reduction_db_ = 0.0f;
    }

    const float makeup_db = makeup_db_smoothed_.next();
    const float mix = bypass_.next();
    if (mix <= 0.0f) {
      continue;
    }
    const float total_db = makeup_db - reduction_db_;
    const float wet = total_db == 0.0f ? 1.0f : dbToGain(total_db);
    const float applied = applyMix(wet, mix);
    if (applied != 1.0f) {
      for (int c = 0; c < channels_; ++c) {
        frame[c] *= applied;
      }
    }
  }
}

}
