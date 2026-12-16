#pragma once

#include <atomic>
#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "resampler.h"
#include "spsc_ring_buffer.h"

namespace revoice {

struct TranscriptSegment {
  int64_t start_ms = 0;
  int64_t end_ms = 0;
  std::string text;
};

class SpeechRecognizer {
 public:
  virtual ~SpeechRecognizer() = default;
  virtual bool recognize(const float* samples, std::size_t count, const std::string& language,
                         const std::string& prompt, const std::function<bool()>& aborted,
                         std::vector<TranscriptSegment>& out) = 0;
};

struct TranscriberStatus {
  bool session_active = false;
  bool input_open = false;
  int32_t segment_count = 0;
  int32_t last_error = 0;
  uint64_t pending_ms = 0;
  uint64_t processed_ms = 0;
  uint64_t dropped_ms = 0;
  float realtime_factor = 0.0f;
};

class Transcriber {
 public:
  static constexpr uint32_t kRate = 16000;
  static constexpr uint32_t kMinChunkMs = 2500;
  static constexpr uint32_t kMaxChunkMs = 12000;
  static constexpr uint32_t kSilenceCutMs = 500;
  static constexpr uint32_t kRingSeconds = 30;

  Transcriber();
  ~Transcriber();

  Transcriber(const Transcriber&) = delete;
  Transcriber& operator=(const Transcriber&) = delete;

  bool setRecognizer(std::shared_ptr<SpeechRecognizer> recognizer);
  bool hasRecognizer() const;
  bool begin(uint32_t input_rate, const std::string& language);
  std::size_t push(const float* mono, std::size_t frames);
  bool pushWait(const float* mono, std::size_t frames);
  void finish();
  void cancel();
  bool waitIdle(int timeout_ms);
  bool active() const { return session_active_.load(std::memory_order_acquire); }
  bool cancelled() const { return cancel_.load(std::memory_order_acquire); }
  TranscriberStatus status() const;
  int32_t segmentCount() const;
  bool segment(int32_t index, TranscriptSegment& out) const;
  void setLastError(int32_t error) { last_error_.store(error, std::memory_order_release); }

 private:
  void run();
  void drainInput();
  bool processReady(bool flush);
  std::size_t findCut(bool flush) const;
  bool isSilentChunk(const float* data, std::size_t count) const;
  void recognizeChunk(std::size_t count);
  void endSession();

  mutable std::mutex mutex_;
  std::condition_variable wake_;
  std::condition_variable idle_;
  std::thread worker_;
  bool quit_ = false;
  bool has_session_ = false;

  std::shared_ptr<SpeechRecognizer> recognizer_;
  std::shared_ptr<SpeechRecognizer> session_recognizer_;
  std::string language_;
  std::atomic<uint32_t> input_rate_{kRate};

  SpscRingBuffer<float> ring_;
  dsp::StreamResampler resampler_;
  std::vector<float> input_block_;
  std::vector<float> resampled_block_;
  std::vector<float> pending_;
  uint64_t pending_start_ = 0;
  std::string prompt_;

  std::vector<TranscriptSegment> segments_;

  std::atomic<bool> session_active_{false};
  std::atomic<bool> input_open_{false};
  std::atomic<bool> cancel_{false};
  std::atomic<int32_t> last_error_{0};
  std::atomic<uint64_t> received_frames_{0};
  std::atomic<uint64_t> dropped_frames_{0};
  std::atomic<uint64_t> processed_samples_{0};
  std::atomic<uint64_t> pending_samples_{0};
  std::atomic<uint64_t> busy_us_{0};
};

}
