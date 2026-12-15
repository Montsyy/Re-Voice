#pragma once

#include <atomic>
#include <cstdint>
#include <string>
#include <thread>
#include <vector>

#include "audio_engine.h"
#include "miniaudio.h"
#include "spsc_ring_buffer.h"

namespace revoice {

class AudioPlayer {
 public:
  static constexpr float kFadeMs = 5.0f;

  explicit AudioPlayer(ma_context* context);
  ~AudioPlayer();

  AudioPlayer(const AudioPlayer&) = delete;
  AudioPlayer& operator=(const AudioPlayer&) = delete;

  int32_t open(const std::string& utf8_path);
  int32_t play();
  int32_t pause();
  int32_t seek(uint64_t frame);
  void close();
  rv_player_status status();

 private:
  static void dataCallback(ma_device* device, void* output, const void* input, ma_uint32 frame_count);
  void render(float* output, ma_uint32 frame_count);
  void readerLoop();
  void startReader();
  void stopReader();
  void stopDeviceWithFade();
  void waitForPrefill();
  int32_t seekInternal(uint64_t frame);

  ma_context* context_;
  ma_decoder decoder_{};
  bool decoder_ready_ = false;
  ma_device device_{};
  bool device_ready_ = false;
  bool device_started_ = false;
  uint32_t sample_rate_ = 0;
  uint32_t channels_ = 0;
  uint64_t length_frames_ = 0;
  int32_t state_ = RV_PLAYER_CLOSED;

  SpscRingBuffer<float> ring_;
  std::vector<float> reader_chunk_;
  std::thread reader_;
  std::atomic<bool> reader_stop_{false};
  std::atomic<bool> end_of_stream_{false};
  std::atomic<bool> drained_{false};
  std::atomic<bool> fade_out_requested_{false};
  std::atomic<bool> faded_out_{false};
  std::atomic<uint64_t> position_frames_{0};
  std::atomic<int32_t> last_error_{RV_OK};
  float fade_gain_ = 0.0f;
  float fade_step_ = 1.0f;
};

}
