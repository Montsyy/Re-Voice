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
  float confidence = 1.0f;
};

struct RecognizeOptions {
  std::string language;
  std::string prompt;
  bool live = true;
};

class VoiceDetector {
 public:
  virtual ~VoiceDetector() = default;
  virtual std::size_t windowSamples() const = 0;
  virtual void reset() = 0;
  virtual bool detect(const float* samples, std::size_t windows, float* probabilities) = 0;
};

class SpeechRecognizer {
 public:
  virtual ~SpeechRecognizer() = default;
  virtual bool recognize(const float* samples, std::size_t count, const RecognizeOptions& options,
                         const std::function<bool()>& aborted, std::vector<TranscriptSegment>& out) = 0;
  virtual VoiceDetector* voiceDetector() { return nullptr; }
};

struct ChunkPolicy {
  uint32_t max_chunk_ms;
  uint32_t end_silence_ms;
  uint32_t short_end_silence_ms;
  uint32_t long_speech_ms;
  uint32_t min_speech_ms;
  uint32_t pad_ms;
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
  static constexpr float kSpeechOn = 0.5f;
  static constexpr float kSpeechOff = 0.35f;
  static constexpr float kMinConfidence = 0.4f;
  static constexpr ChunkPolicy kLivePolicy{10000, 500, 900, 2000, 250, 200};
  static constexpr ChunkPolicy kFilePolicy{25000, 700, 1400, 5000, 250, 250};

  Transcriber();
  ~Transcriber();

  Transcriber(const Transcriber&) = delete;
  Transcriber& operator=(const Transcriber&) = delete;

  bool setRecognizer(std::shared_ptr<SpeechRecognizer> recognizer);
  bool hasRecognizer() const;
  bool begin(uint32_t input_rate, const std::string& language, bool live = true);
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
  struct ChunkPlan {
    std::size_t recognize = 0;
    std::size_t erase = 0;
  };

  void updateVoiceProbabilities();
  bool processReady(bool flush);
  ChunkPlan planChunk(bool flush) const;
  ChunkPlan planVoiceChunk(bool flush) const;
  std::size_t findCut(bool flush) const;
  bool isSilentChunk(const float* data, std::size_t count) const;
  void recognizeChunk(std::size_t count, bool voiced);
  void erasePending(std::size_t count);
  void acceptSegments(std::vector<TranscriptSegment>& found, int64_t offset_ms, int64_t length_ms);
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
  bool live_ = true;
  VoiceDetector* detector_ = nullptr;
  std::vector<float> voice_probs_;
  std::atomic<uint32_t> input_rate_{kRate};

  SpscRingBuffer<float> ring_;
  dsp::StreamResampler resampler_;
  std::vector<float> input_block_;
  std::vector<float> resampled_block_;
  std::vector<float> pending_;
  uint64_t pending_start_ = 0;
  std::string prompt_;
  std::string last_text_key_;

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
