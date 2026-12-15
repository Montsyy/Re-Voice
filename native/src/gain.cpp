#include "gain.h"

namespace revoice::dsp {

void Gain::prepare(float sample_rate, int channels) {
  sample_rate_ = sample_rate;
  channels_ = std::max(1, channels);
  reset();
}

void Gain::reset() {
  gain_.reset(sample_rate_, kParameterRampMs, dbToGain(gain_db_));
  bypass_.reset(sample_rate_, enabled_);
}

void Gain::setEnabled(bool enabled) {
  if (enabled == enabled_) {
    return;
  }
  enabled_ = enabled;
  bypass_.setEnabled(enabled);
}

void Gain::setGainDb(float gain_db) {
  if (gain_db == gain_db_) {
    return;
  }
  gain_db_ = gain_db;
  gain_.setTarget(dbToGain(gain_db));
}

void Gain::process(float* interleaved, int frames) {
  if (bypass_.isBypassed()) {
    gain_.skip(frames);
    return;
  }
  if (bypass_.isActive() && !gain_.isSmoothing()) {
    const float g = gain_.current();
    if (g == 1.0f) {
      return;
    }
    const int samples = frames * channels_;
    for (int i = 0; i < samples; ++i) {
      interleaved[i] *= g;
    }
    return;
  }
  for (int f = 0; f < frames; ++f) {
    const float g = applyMix(gain_.next(), bypass_.next());
    float* frame = interleaved + f * channels_;
    for (int c = 0; c < channels_; ++c) {
      frame[c] *= g;
    }
  }
}

}
