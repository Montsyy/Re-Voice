#include "transcriber.h"

#include "audio_engine.h"
#include "transcript_filter.h"

#include <algorithm>
#include <chrono>
#include <cmath>

namespace revoice {

namespace {

constexpr std::size_t kInputBlock = 4096;
constexpr std::size_t kFrameSamples = Transcriber::kRate / 50;
constexpr std::size_t kMaxPromptChars = 200;
constexpr float kSilenceFloorDb = -55.0f;
constexpr float kSpeechMinDb = -50.0f;
constexpr float kTargetPeak = 0.7f;
constexpr float kMaxNormalizeGain = 16.0f;
constexpr float kHallucinationConfidence = 0.75f;
constexpr float kPromptConfidence = 0.6f;

std::size_t msToSamples(uint32_t ms) {
  return static_cast<std::size_t>(ms) * Transcriber::kRate / 1000u;
}

float frameDb(const float* data, std::size_t count) {
  double energy = 0.0;
  for (std::size_t i = 0; i < count; ++i) {
    energy += static_cast<double>(data[i]) * data[i];
  }
  const double rms = std::sqrt(energy / static_cast<double>(std::max<std::size_t>(1, count)));
  return static_cast<float>(20.0 * std::log10(std::max(rms, 1.0e-9)));
}

std::vector<float> frameLevels(const float* data, std::size_t count) {
  std::vector<float> levels;
  levels.reserve(count / kFrameSamples + 1);
  for (std::size_t i = 0; i + kFrameSamples <= count; i += kFrameSamples) {
    levels.push_back(frameDb(data + i, kFrameSamples));
  }
  return levels;
}

float percentile(std::vector<float> values, double fraction) {
  if (values.empty()) {
    return -120.0f;
  }
  const std::size_t index =
      std::min(values.size() - 1, static_cast<std::size_t>(fraction * static_cast<double>(values.size() - 1) + 0.5));
  std::nth_element(values.begin(), values.begin() + static_cast<std::ptrdiff_t>(index), values.end());
  return values[index];
}

float silenceThreshold(const std::vector<float>& levels) {
  const float floor_db = percentile(levels, 0.1);
  const float loud_db = percentile(levels, 0.9);
  return std::max(kSilenceFloorDb, floor_db + std::max(6.0f, 0.3f * (loud_db - floor_db)));
}

std::string trimText(const std::string& text) {
  const auto begin = text.find_first_not_of(" \t\r\n");
  if (begin == std::string::npos) {
    return std::string();
  }
  const auto end = text.find_last_not_of(" \t\r\n");
  return text.substr(begin, end - begin + 1);
}

}

Transcriber::Transcriber() = default;

Transcriber::~Transcriber() {
  {
    std::lock_guard<std::mutex> lock(mutex_);
    quit_ = true;
    cancel_.store(true, std::memory_order_release);
  }
  wake_.notify_all();
  if (worker_.joinable()) {
    worker_.join();
  }
}

bool Transcriber::setRecognizer(std::shared_ptr<SpeechRecognizer> recognizer) {
  std::lock_guard<std::mutex> lock(mutex_);
  if (has_session_) {
    return false;
  }
  recognizer_ = std::move(recognizer);
  return true;
}

bool Transcriber::hasRecognizer() const {
  std::lock_guard<std::mutex> lock(mutex_);
  return recognizer_ != nullptr;
}

bool Transcriber::begin(uint32_t input_rate, const std::string& language, bool live) {
  if (input_rate == 0) {
    return false;
  }
  std::lock_guard<std::mutex> lock(mutex_);
  if (has_session_ || !recognizer_ || quit_) {
    return false;
  }
  session_recognizer_ = recognizer_;
  language_ = language.empty() ? std::string("auto") : language;
  live_ = live;
  detector_ = session_recognizer_->voiceDetector();
  if (detector_ != nullptr) {
    detector_->reset();
  }
  voice_probs_.clear();
  last_text_key_.clear();
  input_rate_.store(input_rate, std::memory_order_relaxed);
  ring_.allocate(static_cast<std::size_t>(input_rate) * kRingSeconds);
  resampler_.prepare(static_cast<double>(input_rate), static_cast<double>(kRate), static_cast<int>(kInputBlock));
  input_block_.assign(kInputBlock, 0.0f);
  resampled_block_.assign(static_cast<std::size_t>(resampler_.maxOutputFor(static_cast<int>(kInputBlock))) + 8u, 0.0f);
  pending_.clear();
  pending_.reserve(msToSamples(kMaxChunkMs * 2));
  pending_start_ = 0;
  prompt_.clear();
  segments_.clear();
  received_frames_.store(0, std::memory_order_relaxed);
  dropped_frames_.store(0, std::memory_order_relaxed);
  processed_samples_.store(0, std::memory_order_relaxed);
  pending_samples_.store(0, std::memory_order_relaxed);
  busy_us_.store(0, std::memory_order_relaxed);
  last_error_.store(0, std::memory_order_relaxed);
  cancel_.store(false, std::memory_order_relaxed);
  input_open_.store(true, std::memory_order_relaxed);
  has_session_ = true;
  session_active_.store(true, std::memory_order_release);
  if (!worker_.joinable()) {
    worker_ = std::thread([this] { run(); });
  }
  wake_.notify_all();
  return true;
}

std::size_t Transcriber::push(const float* mono, std::size_t frames) {
  if (mono == nullptr || frames == 0 || !input_open_.load(std::memory_order_acquire)) {
    return 0;
  }
  const std::size_t written = ring_.write(mono, frames);
  received_frames_.fetch_add(frames, std::memory_order_relaxed);
  if (written < frames) {
    dropped_frames_.fetch_add(frames - written, std::memory_order_relaxed);
  }
  return written;
}

bool Transcriber::pushWait(const float* mono, std::size_t frames) {
  std::size_t offset = 0;
  while (offset < frames) {
    if (cancel_.load(std::memory_order_acquire) || !input_open_.load(std::memory_order_acquire)) {
      return false;
    }
    const std::size_t written = ring_.write(mono + offset, frames - offset);
    received_frames_.fetch_add(written, std::memory_order_relaxed);
    offset += written;
    if (offset < frames) {
      std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
  }
  return true;
}

void Transcriber::finish() {
  input_open_.store(false, std::memory_order_release);
  wake_.notify_all();
}

void Transcriber::cancel() {
  cancel_.store(true, std::memory_order_release);
  input_open_.store(false, std::memory_order_release);
  wake_.notify_all();
}

bool Transcriber::waitIdle(int timeout_ms) {
  std::unique_lock<std::mutex> lock(mutex_);
  return idle_.wait_for(lock, std::chrono::milliseconds(std::max(0, timeout_ms)), [this] { return !has_session_; });
}

TranscriberStatus Transcriber::status() const {
  TranscriberStatus s;
  s.session_active = session_active_.load(std::memory_order_acquire);
  s.input_open = input_open_.load(std::memory_order_acquire);
  s.last_error = last_error_.load(std::memory_order_acquire);
  const uint32_t rate = std::max<uint32_t>(1, input_rate_.load(std::memory_order_relaxed));
  const uint64_t received_ms = received_frames_.load(std::memory_order_relaxed) * 1000u / rate;
  const uint64_t processed_ms = processed_samples_.load(std::memory_order_relaxed) * 1000u / kRate;
  s.processed_ms = processed_ms;
  s.dropped_ms = dropped_frames_.load(std::memory_order_relaxed) * 1000u / rate;
  s.pending_ms = s.session_active && received_ms > processed_ms + s.dropped_ms ? received_ms - processed_ms - s.dropped_ms : 0;
  const uint64_t busy_us = busy_us_.load(std::memory_order_relaxed);
  s.realtime_factor = processed_ms > 0 ? static_cast<float>(static_cast<double>(busy_us) / 1000.0 / processed_ms) : 0.0f;
  s.segment_count = segmentCount();
  return s;
}

int32_t Transcriber::segmentCount() const {
  std::lock_guard<std::mutex> lock(mutex_);
  return static_cast<int32_t>(segments_.size());
}

bool Transcriber::segment(int32_t index, TranscriptSegment& out) const {
  std::lock_guard<std::mutex> lock(mutex_);
  if (index < 0 || static_cast<std::size_t>(index) >= segments_.size()) {
    return false;
  }
  out = segments_[static_cast<std::size_t>(index)];
  return true;
}

void Transcriber::run() {
  for (;;) {
    {
      std::unique_lock<std::mutex> lock(mutex_);
      wake_.wait_for(lock, std::chrono::milliseconds(40), [this] { return quit_ || has_session_; });
      if (quit_) {
        if (has_session_) {
          has_session_ = false;
          session_active_.store(false, std::memory_order_release);
          idle_.notify_all();
        }
        return;
      }
      if (!has_session_) {
        continue;
      }
    }
    if (cancel_.load(std::memory_order_acquire)) {
      ring_.discard(ring_.availableToRead());
      endSession();
      continue;
    }
    const bool closed = !input_open_.load(std::memory_order_acquire);
    drainInput();
    const bool flush = closed && ring_.availableToRead() == 0;
    bool worked = processReady(flush);
    if (flush && pending_.empty()) {
      endSession();
      continue;
    }
    if (!worked && !flush) {
      std::unique_lock<std::mutex> lock(mutex_);
      wake_.wait_for(lock, std::chrono::milliseconds(60),
                     [this] { return quit_ || cancel_.load(std::memory_order_acquire) || !input_open_.load(std::memory_order_acquire); });
    }
  }
}

void Transcriber::drainInput() {
  for (;;) {
    const std::size_t got = ring_.read(input_block_.data(), input_block_.size());
    if (got == 0) {
      break;
    }
    if (resampler_.passthrough()) {
      pending_.insert(pending_.end(), input_block_.begin(), input_block_.begin() + static_cast<std::ptrdiff_t>(got));
    } else {
      const int produced = resampler_.process(input_block_.data(), static_cast<int>(got), resampled_block_.data(),
                                              static_cast<int>(resampled_block_.size()));
      pending_.insert(pending_.end(), resampled_block_.begin(), resampled_block_.begin() + produced);
    }
  }
  updateVoiceProbabilities();
  pending_samples_.store(pending_.size(), std::memory_order_relaxed);
}

void Transcriber::updateVoiceProbabilities() {
  if (detector_ == nullptr) {
    return;
  }
  const std::size_t window = std::max<std::size_t>(1, detector_->windowSamples());
  const std::size_t complete = pending_.size() / window;
  const std::size_t known = voice_probs_.size();
  if (complete <= known) {
    return;
  }
  voice_probs_.resize(complete, 0.0f);
  bool ok = false;
  try {
    ok = detector_->detect(pending_.data() + known * window, complete - known, voice_probs_.data() + known);
  } catch (...) {
    ok = false;
  }
  if (!ok) {
    std::fill(voice_probs_.begin() + static_cast<std::ptrdiff_t>(known), voice_probs_.end(), 1.0f);
  }
}

bool Transcriber::processReady(bool flush) {
  bool worked = false;
  for (;;) {
    if (cancel_.load(std::memory_order_acquire)) {
      return worked;
    }
    const ChunkPlan plan = planChunk(flush);
    if (plan.recognize == 0 && plan.erase == 0) {
      return worked;
    }
    if (plan.recognize > 0) {
      recognizeChunk(plan.recognize, detector_ != nullptr);
    }
    erasePending(std::max(plan.erase, plan.recognize));
    worked = true;
    drainInput();
  }
}

Transcriber::ChunkPlan Transcriber::planChunk(bool flush) const {
  if (detector_ != nullptr) {
    return planVoiceChunk(flush);
  }
  const std::size_t cut = findCut(flush);
  return ChunkPlan{cut, cut};
}

Transcriber::ChunkPlan Transcriber::planVoiceChunk(bool flush) const {
  const ChunkPolicy& policy = live_ ? kLivePolicy : kFilePolicy;
  const std::size_t window = std::max<std::size_t>(1, detector_->windowSamples());
  const auto windowsFor = [window](uint32_t ms) {
    return std::max<std::size_t>(1, (msToSamples(ms) + window - 1) / window);
  };
  const std::size_t total = voice_probs_.size();
  const std::size_t pad = windowsFor(policy.pad_ms);
  const std::size_t max_windows = std::max<std::size_t>(pad + 2, msToSamples(policy.max_chunk_ms) / window);
  std::size_t first = total;
  for (std::size_t i = 0; i < total; ++i) {
    if (voice_probs_[i] >= kSpeechOn) {
      first = i;
      break;
    }
  }
  if (first == total) {
    if (flush) {
      return ChunkPlan{0, pending_.size()};
    }
    return ChunkPlan{0, total > pad ? (total - pad) * window : 0};
  }
  if (first > pad) {
    return ChunkPlan{0, (first - pad) * window};
  }
  std::size_t silence = 0;
  for (std::size_t i = first; i < total; ++i) {
    silence = voice_probs_[i] >= kSpeechOff ? 0 : silence + 1;
    const std::size_t speech_end = i + 1 - silence;
    const std::size_t speech = speech_end - first;
    const std::size_t needed =
        windowsFor(speech * window >= msToSamples(policy.long_speech_ms) ? policy.end_silence_ms : policy.short_end_silence_ms);
    if (silence >= needed) {
      if (speech < windowsFor(policy.min_speech_ms)) {
        return ChunkPlan{0, speech_end * window};
      }
      const std::size_t end = std::min(total, speech_end + pad);
      return ChunkPlan{end * window, end * window};
    }
    if (i + 1 >= max_windows) {
      std::size_t cut = max_windows;
      float lowest = 2.0f;
      const std::size_t from = std::max(first + 1, max_windows * 2 / 3);
      for (std::size_t j = max_windows - 1; j >= from; --j) {
        if (voice_probs_[j] < lowest - 0.02f) {
          lowest = voice_probs_[j];
          cut = j;
        }
      }
      return ChunkPlan{cut * window, cut * window};
    }
  }
  if (flush) {
    return ChunkPlan{pending_.size(), pending_.size()};
  }
  return ChunkPlan{};
}

std::size_t Transcriber::findCut(bool flush) const {
  const std::size_t n = pending_.size();
  if (n == 0) {
    return 0;
  }
  const std::size_t max_samples = msToSamples(kMaxChunkMs);
  const std::size_t min_frames = msToSamples(kMinChunkMs) / kFrameSamples;
  const std::size_t max_frames = max_samples / kFrameSamples;
  const std::size_t quiet_frames = msToSamples(kSilenceCutMs) / kFrameSamples;
  const std::size_t margin = quiet_frames / 2;
  const std::vector<float> levels = frameLevels(pending_.data(), n);
  const float threshold = silenceThreshold(levels);
  std::size_t run_start = 0;
  bool in_run = false;
  for (std::size_t i = 0; i <= levels.size(); ++i) {
    const bool quiet = i < levels.size() && levels[i] <= threshold;
    if (quiet && !in_run) {
      in_run = true;
      run_start = i;
    }
    if (!quiet && in_run) {
      in_run = false;
      const std::size_t run_end = i;
      if (run_end - run_start >= quiet_frames) {
        const std::size_t cut = std::max(run_start + margin, min_frames);
        if (cut > max_frames) {
          break;
        }
        const bool open_end = run_end == levels.size() && !flush;
        if (cut + margin <= run_end || (!open_end && cut <= run_end)) {
          return cut * kFrameSamples;
        }
      }
    }
    if (i >= max_frames + quiet_frames) {
      break;
    }
  }
  if (n >= max_samples) {
    const std::size_t window = msToSamples(200);
    const std::size_t search_from = max_samples * 2 / 3;
    std::size_t best = max_samples;
    float best_db = 1000.0f;
    for (std::size_t start = max_samples - window; start >= search_from; start -= kFrameSamples) {
      const float db = frameDb(pending_.data() + start, window);
      if (db < best_db - 1.0f) {
        best_db = db;
        best = start + window / 2;
      }
      if (start < kFrameSamples) {
        break;
      }
    }
    return best;
  }
  return flush ? n : 0;
}

bool Transcriber::isSilentChunk(const float* data, std::size_t count) const {
  const std::vector<float> levels = frameLevels(data, count);
  if (levels.empty()) {
    return true;
  }
  const float loud = percentile(levels, 0.95);
  const float floor_db = percentile(levels, 0.1);
  if (loud < kSpeechMinDb) {
    return true;
  }
  return loud - floor_db < 4.0f && loud < -35.0f;
}

void Transcriber::recognizeChunk(std::size_t count, bool voiced) {
  count = std::min(count, pending_.size());
  const int64_t offset_ms = static_cast<int64_t>(pending_start_ * 1000u / kRate);
  const int64_t length_ms = static_cast<int64_t>(count * 1000u / kRate);
  if (count == 0 || !session_recognizer_ || (!voiced && isSilentChunk(pending_.data(), count))) {
    return;
  }
  std::vector<float> chunk(pending_.begin(), pending_.begin() + static_cast<std::ptrdiff_t>(count));
  float peak = 0.0f;
  for (const float v : chunk) {
    peak = std::max(peak, std::fabs(v));
  }
  if (peak > 1.0e-6f) {
    const float gain = std::min(kMaxNormalizeGain, kTargetPeak / peak);
    if (gain > 1.0f) {
      for (float& v : chunk) {
        v *= gain;
      }
    }
  }
  const std::size_t min_samples = msToSamples(1100);
  if (chunk.size() < min_samples) {
    chunk.resize(min_samples, 0.0f);
  }
  RecognizeOptions options;
  options.language = language_;
  options.live = live_;
  const std::string anchor = languagePrompt(language_);
  options.prompt = anchor.empty() ? prompt_ : (prompt_.empty() ? anchor : anchor + " " + prompt_);
  std::vector<TranscriptSegment> found;
  const auto started = std::chrono::steady_clock::now();
  bool ok = false;
  try {
    ok = session_recognizer_->recognize(chunk.data(), chunk.size(), options,
                                        [this] { return cancel_.load(std::memory_order_acquire); }, found);
  } catch (...) {
    ok = false;
  }
  const auto elapsed = std::chrono::steady_clock::now() - started;
  busy_us_.fetch_add(static_cast<uint64_t>(std::chrono::duration_cast<std::chrono::microseconds>(elapsed).count()),
                     std::memory_order_relaxed);
  if (!ok && !cancel_.load(std::memory_order_acquire)) {
    last_error_.store(RV_ERROR_TRANSCRIBE, std::memory_order_release);
  }
  if (ok && !cancel_.load(std::memory_order_acquire)) {
    acceptSegments(found, offset_ms, length_ms);
  }
}

void Transcriber::acceptSegments(std::vector<TranscriptSegment>& found, int64_t offset_ms, int64_t length_ms) {
  std::lock_guard<std::mutex> lock(mutex_);
  int64_t last_end = segments_.empty() ? 0 : segments_.back().end_ms;
  for (TranscriptSegment& s : found) {
    s.text = trimText(removeForeignScript(collapseRepeats(trimText(s.text)), language_));
    if (s.text.empty() || s.confidence < kMinConfidence || isCreditLine(s.text)) {
      continue;
    }
    if (isKnownHallucination(s.text) && s.confidence < kHallucinationConfidence) {
      continue;
    }
    std::string key = normalizedForCompare(s.text);
    if (key.empty() || key == last_text_key_) {
      continue;
    }
    last_text_key_ = std::move(key);
    const int64_t start = std::clamp<int64_t>(s.start_ms, 0, length_ms);
    const int64_t end = std::clamp<int64_t>(std::max(s.end_ms, start), start, length_ms);
    s.start_ms = std::max(offset_ms + start, last_end);
    s.end_ms = std::max(offset_ms + end, s.start_ms);
    last_end = s.end_ms;
    if (s.confidence >= kPromptConfidence) {
      prompt_ += (prompt_.empty() ? "" : " ") + s.text;
    }
    segments_.push_back(std::move(s));
  }
  if (prompt_.size() > kMaxPromptChars) {
    std::size_t cut = prompt_.size() - kMaxPromptChars;
    while (cut < prompt_.size() && (static_cast<unsigned char>(prompt_[cut]) & 0xC0u) == 0x80u) {
      ++cut;
    }
    const auto space = prompt_.find(' ', cut);
    prompt_ = prompt_.substr(space == std::string::npos ? cut : space + 1);
  }
}

void Transcriber::erasePending(std::size_t count) {
  count = std::min(count, pending_.size());
  if (count == 0) {
    return;
  }
  pending_.erase(pending_.begin(), pending_.begin() + static_cast<std::ptrdiff_t>(count));
  pending_start_ += count;
  processed_samples_.fetch_add(count, std::memory_order_relaxed);
  pending_samples_.store(pending_.size(), std::memory_order_relaxed);
  if (detector_ != nullptr) {
    const std::size_t window = std::max<std::size_t>(1, detector_->windowSamples());
    if (pending_.empty()) {
      voice_probs_.clear();
    } else {
      const std::size_t windows = std::min(voice_probs_.size(), count / window);
      voice_probs_.erase(voice_probs_.begin(), voice_probs_.begin() + static_cast<std::ptrdiff_t>(windows));
    }
  }
}

void Transcriber::endSession() {
  pending_.clear();
  voice_probs_.clear();
  detector_ = nullptr;
  std::lock_guard<std::mutex> lock(mutex_);
  session_recognizer_.reset();
  has_session_ = false;
  input_open_.store(false, std::memory_order_release);
  session_active_.store(false, std::memory_order_release);
  idle_.notify_all();
}

}
