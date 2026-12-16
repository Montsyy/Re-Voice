#include "monitor_buffer.h"

#include <algorithm>
#include <cmath>
#include <cstring>

namespace revoice::dsp {

void MonitorBuffer::prepare(uint32_t sample_rate, uint32_t channels, uint32_t target_ms, uint32_t max_ms) {
  feeding_.store(false, std::memory_order_release);
  sample_rate_ = std::max<uint32_t>(1u, sample_rate);
  channels_ = std::clamp<uint32_t>(channels, 1u, 8u);
  target_frames_ = std::max<uint32_t>(1u, sample_rate_ * target_ms / 1000u);
  max_frames_ = std::max(target_frames_ + 1u, sample_rate_ * max_ms / 1000u);
  feedback_frames_ = sample_rate_ * kFeedbackMs / 1000u;
  ring_.allocate(static_cast<std::size_t>(sample_rate_) * kCapacityMs / 1000u * channels_);
  hot_frames_ = 0;
  primed_ = false;
  current_gain_ = 0.0f;
  ramp_target_ = -1.0f;
  ramp_frames_ = std::max(1.0f, static_cast<float>(sample_rate_) * 0.01f);
  tripped_.store(false, std::memory_order_release);
  latency_frames_.store(0, std::memory_order_relaxed);
}

void MonitorBuffer::resetConsumer() {
  ring_.discard(ring_.availableToRead());
  primed_ = false;
  current_gain_ = 0.0f;
  ramp_target_ = -1.0f;
  latency_frames_.store(0, std::memory_order_relaxed);
}

void MonitorBuffer::start(float gain_db) {
  setGainDb(gain_db);
  tripped_.store(false, std::memory_order_release);
  reset_hot_.store(true, std::memory_order_release);
  feeding_.store(true, std::memory_order_release);
}

void MonitorBuffer::stop() {
  feeding_.store(false, std::memory_order_release);
}

void MonitorBuffer::setGainDb(float gain_db) {
  const float db = std::isfinite(gain_db) ? std::clamp(gain_db, -40.0f, 12.0f) : 0.0f;
  target_gain_.store(dbToGain(db), std::memory_order_relaxed);
}

void MonitorBuffer::push(const float* interleaved, uint32_t frames) {
  if (interleaved == nullptr || frames == 0 || !feeding_.load(std::memory_order_acquire)) {
    return;
  }
  if (reset_hot_.exchange(false, std::memory_order_acq_rel)) {
    hot_frames_ = 0;
  }
  float peak = 0.0f;
  const std::size_t samples = static_cast<std::size_t>(frames) * channels_;
  for (std::size_t i = 0; i < samples; ++i) {
    peak = std::max(peak, std::fabs(interleaved[i]));
  }
  if (peak >= kFeedbackPeak) {
    hot_frames_ += frames;
  } else {
    hot_frames_ = hot_frames_ > frames / 2 ? hot_frames_ - frames / 2 : 0;
  }
  if (hot_frames_ >= feedback_frames_) {
    tripped_.store(true, std::memory_order_release);
    feeding_.store(false, std::memory_order_release);
    return;
  }
  const std::size_t writable = ring_.availableToWrite() / channels_;
  const std::size_t accepted = std::min<std::size_t>(frames, writable);
  if (accepted > 0) {
    ring_.write(interleaved, accepted * channels_);
  }
}

void MonitorBuffer::pull(float* interleaved, uint32_t frames) {
  if (interleaved == nullptr || frames == 0) {
    return;
  }
  const std::size_t total = static_cast<std::size_t>(frames) * channels_;
  std::size_t available = ring_.availableToRead() / channels_;
  if (!primed_ && available >= target_frames_) {
    primed_ = true;
  }
  std::size_t produced = 0;
  if (primed_) {
    if (available > max_frames_) {
      ring_.discard((available - target_frames_) * channels_);
      available = target_frames_;
    }
    produced = std::min<std::size_t>(frames, available);
    if (produced > 0) {
      ring_.read(interleaved, produced * channels_);
    }
    if (produced < frames) {
      primed_ = false;
    }
  }
  std::fill(interleaved + produced * channels_, interleaved + total, 0.0f);
  const float target = feeding_.load(std::memory_order_acquire) ? target_gain_.load(std::memory_order_relaxed) : 0.0f;
  if (target != ramp_target_) {
    ramp_target_ = target;
    ramp_delta_ = std::max(std::fabs(target - current_gain_) / ramp_frames_, 1.0e-6f);
  }
  for (std::size_t f = 0; f < produced; ++f) {
    if (current_gain_ < target) {
      current_gain_ = std::min(target, current_gain_ + ramp_delta_);
    } else if (current_gain_ > target) {
      current_gain_ = std::max(target, current_gain_ - ramp_delta_);
    }
    float* frame = interleaved + f * channels_;
    for (uint32_t c = 0; c < channels_; ++c) {
      frame[c] *= current_gain_;
    }
  }
  if (produced < frames) {
    current_gain_ = 0.0f;
    ramp_target_ = -1.0f;
  }
  const std::size_t remaining = ring_.availableToRead() / channels_;
  latency_frames_.store(static_cast<uint32_t>(remaining + frames), std::memory_order_relaxed);
}

}
