#include "noise_gate.h"

namespace revoice::dsp {

void NoiseGate::prepare(float sample_rate, int channels) {
  sample_rate_ = sample_rate;
  channels_ = std::max(1, channels);
  dirty_ = true;
  updateCoefficients();
  reset();
}

void NoiseGate::reset() {
  envelope_ = 0.0f;
  hold_counter_ = 0;
  open_ = false;
  gain_ = floor_gain_;
  bypass_.reset(sample_rate_, enabled_);
}

void NoiseGate::setParameters(bool enabled, float threshold_db, float attack_ms, float hold_ms, float release_ms) {
  if (enabled != enabled_) {
    enabled_ = enabled;
    bypass_.setEnabled(enabled);
  }
  if (!dirty_ && threshold_db == threshold_db_ && attack_ms == attack_ms_ && hold_ms == hold_ms_ &&
      release_ms == release_ms_) {
    return;
  }
  threshold_db_ = threshold_db;
  attack_ms_ = attack_ms;
  hold_ms_ = hold_ms;
  release_ms_ = release_ms;
  updateCoefficients();
}

void NoiseGate::updateCoefficients() {
  open_threshold_ = dbToGain(threshold_db_);
  close_threshold_ = dbToGain(threshold_db_ - kHysteresisDb);
  floor_gain_ = dbToGain(kFloorDb);
  attack_step_ = 1.0f / msToSamples(attack_ms_, sample_rate_);
  release_factor_ = std::pow(floor_gain_, 1.0f / msToSamples(release_ms_, sample_rate_));
  hold_samples_ = static_cast<int>(std::lround(std::max(0.0f, hold_ms_) * 0.001f * sample_rate_));
  detector_release_ = onePoleCoefficient(kDetectorReleaseMs, sample_rate_);
  dirty_ = false;
}

void NoiseGate::process(float* interleaved, int frames) {
  for (int f = 0; f < frames; ++f) {
    float* frame = interleaved + f * channels_;
    float peak = 0.0f;
    for (int c = 0; c < channels_; ++c) {
      peak = std::max(peak, std::fabs(frame[c]));
    }
    envelope_ = peak > envelope_ ? peak : peak + (envelope_ - peak) * detector_release_;
    if (envelope_ < 1.0e-12f) {
      envelope_ = 0.0f;
    }

    const bool keyed = envelope_ >= open_threshold_ || (open_ && envelope_ >= close_threshold_);
    if (keyed) {
      open_ = true;
      hold_counter_ = hold_samples_;
    } else if (hold_counter_ > 0) {
      --hold_counter_;
    } else {
      open_ = false;
    }

    if (open_) {
      gain_ = std::min(1.0f, gain_ + attack_step_);
    } else if (gain_ > floor_gain_) {
      gain_ = std::max(floor_gain_, gain_ * release_factor_);
    } else {
      gain_ = floor_gain_;
    }

    const float applied = applyMix(gain_, bypass_.next());
    if (applied != 1.0f) {
      for (int c = 0; c < channels_; ++c) {
        frame[c] *= applied;
      }
    }
  }
}

}
