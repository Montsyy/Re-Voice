#pragma once

#include <atomic>
#include <cstdint>

#include "dsp_common.h"
#include "spsc_ring_buffer.h"

namespace revoice::dsp {

class MonitorBuffer {
 public:
  static constexpr float kFeedbackPeak = 0.89f;
  static constexpr uint32_t kFeedbackMs = 400;
  static constexpr uint32_t kCapacityMs = 500;

  void prepare(uint32_t sample_rate, uint32_t channels, uint32_t target_ms, uint32_t max_ms);
  void resetConsumer();
  void start(float gain_db);
  void stop();
  void setGainDb(float gain_db);

  void push(const float* interleaved, uint32_t frames);
  void pull(float* interleaved, uint32_t frames);

  bool feeding() const { return feeding_.load(std::memory_order_acquire); }
  bool tripped() const { return tripped_.load(std::memory_order_acquire); }
  uint32_t latencyFrames() const { return latency_frames_.load(std::memory_order_relaxed); }
  uint32_t channels() const { return channels_; }
  uint32_t sampleRate() const { return sample_rate_; }

 private:
  SpscRingBuffer<float> ring_;
  uint32_t sample_rate_ = 48000;
  uint32_t channels_ = 1;
  uint32_t target_frames_ = 960;
  uint32_t max_frames_ = 2880;
  uint32_t feedback_frames_ = 19200;
  uint32_t hot_frames_ = 0;
  bool primed_ = false;
  float current_gain_ = 0.0f;
  float ramp_target_ = -1.0f;
  float ramp_delta_ = 0.0f;
  float ramp_frames_ = 480.0f;
  std::atomic<float> target_gain_{1.0f};
  std::atomic<bool> feeding_{false};
  std::atomic<bool> tripped_{false};
  std::atomic<bool> reset_hot_{false};
  std::atomic<uint32_t> latency_frames_{0};
};

}
