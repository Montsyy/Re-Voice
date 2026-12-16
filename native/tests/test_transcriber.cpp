#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "audio_engine.h"
#include "transcriber.h"
#include "transcript_filter.h"

namespace {

int g_checks = 0;
int g_failures = 0;

void check(bool condition, const char* expression, const char* file, int line) {
  ++g_checks;
  if (!condition) {
    ++g_failures;
    std::printf("    FAIL %s:%d: %s\n", file, line, expression);
  }
}

#define CHECK(expr) check((expr), #expr, __FILE__, __LINE__)

constexpr double kPi = 3.14159265358979323846;

struct ChunkRecord {
  std::size_t samples = 0;
  double rms = 0.0;
  std::string language;
  std::string prompt;
  bool live = true;
};

class FakeRecognizer final : public revoice::SpeechRecognizer {
 public:
  explicit FakeRecognizer(int delay_ms = 0, bool fail = false) : delay_ms_(delay_ms), fail_(fail) {}

  bool recognize(const float* samples, std::size_t count, const revoice::RecognizeOptions& options,
                 const std::function<bool()>& aborted, std::vector<revoice::TranscriptSegment>& out) override {
    double energy = 0.0;
    for (std::size_t i = 0; i < count; ++i) {
      energy += static_cast<double>(samples[i]) * samples[i];
    }
    const auto until = std::chrono::steady_clock::now() + std::chrono::milliseconds(delay_ms_);
    while (std::chrono::steady_clock::now() < until) {
      if (aborted()) {
        return false;
      }
      std::this_thread::sleep_for(std::chrono::milliseconds(2));
    }
    std::lock_guard<std::mutex> lock(mutex_);
    ChunkRecord record;
    record.samples = count;
    record.rms = std::sqrt(energy / static_cast<double>(std::max<std::size_t>(1, count)));
    record.language = options.language;
    record.prompt = options.prompt;
    record.live = options.live;
    chunks_.push_back(record);
    if (fail_) {
      return false;
    }
    std::size_t first = count;
    std::size_t last = 0;
    for (std::size_t i = 0; i < count; ++i) {
      if (std::fabs(samples[i]) > 0.02f) {
        first = std::min(first, i);
        last = i;
      }
    }
    if (first < count) {
      revoice::TranscriptSegment segment;
      segment.start_ms = static_cast<int64_t>(first * 1000 / revoice::Transcriber::kRate);
      segment.end_ms = static_cast<int64_t>((last + 1) * 1000 / revoice::Transcriber::kRate);
      segment.text = "  kata " + std::to_string(chunks_.size()) + " ";
      out.push_back(segment);
      revoice::TranscriptSegment blank;
      blank.start_ms = segment.end_ms;
      blank.end_ms = segment.end_ms + 10;
      blank.text = "   ";
      out.push_back(blank);
    }
    return true;
  }

  std::vector<ChunkRecord> chunks() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return chunks_;
  }

 private:
  int delay_ms_;
  bool fail_;
  mutable std::mutex mutex_;
  std::vector<ChunkRecord> chunks_;
};

class FakeDetector final : public revoice::VoiceDetector {
 public:
  std::size_t windowSamples() const override { return 512; }
  void reset() override { ++resets; }
  bool detect(const float* samples, std::size_t windows, float* probabilities) override {
    for (std::size_t w = 0; w < windows; ++w) {
      double energy = 0.0;
      for (std::size_t i = 0; i < 512; ++i) {
        const double v = samples[w * 512 + i];
        energy += v * v;
      }
      probabilities[w] = std::sqrt(energy / 512.0) > 0.01 ? 0.95f : 0.05f;
    }
    calls += windows;
    return true;
  }

  int resets = 0;
  std::size_t calls = 0;
};

class ScriptedRecognizer final : public revoice::SpeechRecognizer {
 public:
  struct Reply {
    std::string text;
    float confidence;
  };

  explicit ScriptedRecognizer(std::vector<std::vector<Reply>> replies, bool with_detector)
      : replies_(std::move(replies)), with_detector_(with_detector) {}

  bool recognize(const float* samples, std::size_t count, const revoice::RecognizeOptions& options,
                 const std::function<bool()>&, std::vector<revoice::TranscriptSegment>& out) override {
    float peak = 0.0f;
    for (std::size_t i = 0; i < count; ++i) {
      peak = std::max(peak, std::fabs(samples[i]));
    }
    ChunkRecord record;
    record.samples = count;
    record.rms = peak;
    record.language = options.language;
    record.prompt = options.prompt;
    record.live = options.live;
    const std::size_t index = chunks_.size();
    chunks_.push_back(record);
    if (index < replies_.size()) {
      int64_t at = 0;
      for (const Reply& reply : replies_[index]) {
        revoice::TranscriptSegment segment;
        segment.start_ms = at;
        segment.end_ms = at + 400;
        at += 400;
        segment.text = reply.text;
        segment.confidence = reply.confidence;
        out.push_back(segment);
      }
    }
    return true;
  }

  revoice::VoiceDetector* voiceDetector() override { return with_detector_ ? &detector : nullptr; }

  const std::vector<ChunkRecord>& chunks() const { return chunks_; }

  FakeDetector detector;

 private:
  std::vector<std::vector<Reply>> replies_;
  bool with_detector_;
  std::vector<ChunkRecord> chunks_;
};

struct Burst {
  double start_s;
  double end_s;
};

std::vector<float> makeSignal(uint32_t rate, double seconds, const std::vector<Burst>& bursts, double noise_level) {
  const std::size_t frames = static_cast<std::size_t>(seconds * rate);
  std::vector<float> out(frames, 0.0f);
  uint32_t seed = 777u;
  for (std::size_t i = 0; i < frames; ++i) {
    const double t = static_cast<double>(i) / rate;
    seed = seed * 1664525u + 1013904223u;
    double v = (static_cast<double>(seed >> 8) / 16777216.0 - 0.5) * 2.0 * noise_level;
    for (const Burst& b : bursts) {
      if (t >= b.start_s && t < b.end_s) {
        v += 0.3 * std::sin(2.0 * kPi * 220.0 * t) * (0.7 + 0.3 * std::sin(2.0 * kPi * 4.0 * t));
      }
    }
    out[i] = static_cast<float>(v);
  }
  return out;
}

void feed(revoice::Transcriber& transcriber, const std::vector<float>& signal, uint32_t rate, bool realtime_pace) {
  const std::size_t block = rate / 100;
  for (std::size_t i = 0; i < signal.size(); i += block) {
    const std::size_t n = std::min(block, signal.size() - i);
    if (!transcriber.pushWait(signal.data() + i, n)) {
      CHECK(false);
      return;
    }
    if (realtime_pace && (i / block) % 50 == 0) {
      std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
  }
}

std::vector<revoice::TranscriptSegment> segmentsOf(const revoice::Transcriber& transcriber) {
  std::vector<revoice::TranscriptSegment> out;
  for (int32_t i = 0; i < transcriber.segmentCount(); ++i) {
    revoice::TranscriptSegment s;
    if (transcriber.segment(i, s)) {
      out.push_back(s);
    }
  }
  return out;
}

void testBurstsSplitAtSilence() {
  for (uint32_t rate : {44100u, 48000u, 16000u}) {
    revoice::Transcriber transcriber;
    auto fake = std::make_shared<FakeRecognizer>();
    CHECK(!transcriber.begin(rate, "id"));
    CHECK(transcriber.setRecognizer(fake));
    CHECK(transcriber.begin(rate, "id"));
    CHECK(transcriber.active());
    CHECK(!transcriber.begin(rate, "id"));
    CHECK(!transcriber.setRecognizer(nullptr));
    const std::vector<Burst> bursts = {{0.5, 3.5}, {4.6, 7.4}, {8.5, 11.0}, {12.2, 13.0}};
    const std::vector<float> signal = makeSignal(rate, 14.5, bursts, 0.0005);
    feed(transcriber, signal, rate, true);
    transcriber.finish();
    CHECK(transcriber.waitIdle(20000));
    CHECK(!transcriber.active());
    const auto segments = segmentsOf(transcriber);
    CHECK(segments.size() == bursts.size());
    for (std::size_t i = 0; i < segments.size() && i < bursts.size(); ++i) {
      CHECK(std::fabs(segments[i].start_ms - bursts[i].start_s * 1000.0) < 40.0);
      CHECK(std::fabs(segments[i].end_ms - bursts[i].end_s * 1000.0) < 40.0);
      CHECK(segments[i].text.rfind("kata ", 0) == 0);
      CHECK(segments[i].text.back() != ' ');
      if (i > 0) {
        CHECK(segments[i].start_ms >= segments[i - 1].end_ms);
      }
    }
    const auto chunks = fake->chunks();
    CHECK(chunks.size() == bursts.size());
    for (const ChunkRecord& c : chunks) {
      CHECK(c.language == "id");
      CHECK(c.samples >= revoice::Transcriber::kRate * 11 / 10);
      CHECK(c.samples <= revoice::Transcriber::kRate * revoice::Transcriber::kMaxChunkMs / 1000);
    }
    if (chunks.size() >= 2) {
      CHECK(chunks[0].prompt == revoice::languagePrompt("id"));
      CHECK(chunks[1].prompt == revoice::languagePrompt("id") + " kata 1");
      CHECK(chunks[0].live);
    }
    const revoice::TranscriberStatus status = transcriber.status();
    CHECK(status.last_error == RV_OK);
    CHECK(status.pending_ms == 0u);
    CHECK(status.dropped_ms == 0u);
    CHECK(std::fabs(static_cast<double>(status.processed_ms) - 14500.0) < 30.0);
  }
}

void testContinuousSpeechIsChunked() {
  revoice::Transcriber transcriber;
  auto fake = std::make_shared<FakeRecognizer>();
  CHECK(transcriber.setRecognizer(fake));
  CHECK(transcriber.begin(48000, "auto"));
  const std::vector<float> signal = makeSignal(48000, 31.0, {{0.0, 31.0}}, 0.0005);
  feed(transcriber, signal, 48000, false);
  transcriber.finish();
  CHECK(transcriber.waitIdle(20000));
  const auto chunks = fake->chunks();
  CHECK(chunks.size() == 3 || chunks.size() == 4);
  std::size_t total = 0;
  for (std::size_t i = 0; i < chunks.size(); ++i) {
    const ChunkRecord& c = chunks[i];
    CHECK(c.samples <= revoice::Transcriber::kRate * revoice::Transcriber::kMaxChunkMs / 1000);
    if (i + 1 < chunks.size()) {
      CHECK(c.samples >= revoice::Transcriber::kRate * revoice::Transcriber::kMaxChunkMs * 2 / 3000 - 1);
    }
    CHECK(c.language == "auto");
    total += c.samples;
  }
  CHECK(std::fabs(static_cast<double>(total) - 31.0 * revoice::Transcriber::kRate) < 64.0);
  const auto segments = segmentsOf(transcriber);
  CHECK(segments.size() == chunks.size());
  if (!segments.empty()) {
    CHECK(segments.front().start_ms == 0);
    CHECK(std::fabs(segments.back().end_ms - 31000.0) < 40.0);
  }
  for (std::size_t i = 1; i < segments.size(); ++i) {
    CHECK(segments[i].start_ms >= segments[i - 1].end_ms);
    CHECK(segments[i].start_ms - segments[i - 1].end_ms < 40);
  }
}

void testSilenceSkipsRecognizer() {
  revoice::Transcriber transcriber;
  auto fake = std::make_shared<FakeRecognizer>();
  CHECK(transcriber.setRecognizer(fake));
  CHECK(transcriber.begin(44100, "en"));
  feed(transcriber, makeSignal(44100, 20.0, {}, 0.001), 44100, false);
  transcriber.finish();
  CHECK(transcriber.waitIdle(20000));
  CHECK(fake->chunks().empty());
  CHECK(transcriber.segmentCount() == 0);
  CHECK(transcriber.status().processed_ms >= 19900u);
}

void testShortTailIsPadded() {
  revoice::Transcriber transcriber;
  auto fake = std::make_shared<FakeRecognizer>();
  CHECK(transcriber.setRecognizer(fake));
  CHECK(transcriber.begin(16000, "auto"));
  feed(transcriber, makeSignal(16000, 0.6, {{0.1, 0.5}}, 0.0), 16000, false);
  transcriber.finish();
  CHECK(transcriber.waitIdle(5000));
  const auto chunks = fake->chunks();
  CHECK(chunks.size() == 1);
  if (!chunks.empty()) {
    CHECK(chunks[0].samples >= 16000u);
  }
  const auto segments = segmentsOf(transcriber);
  CHECK(segments.size() == 1);
  if (!segments.empty()) {
    CHECK(segments[0].end_ms <= 600);
  }
}

void testCancelAndRestart() {
  revoice::Transcriber transcriber;
  auto slow = std::make_shared<FakeRecognizer>(3000);
  CHECK(transcriber.setRecognizer(slow));
  CHECK(transcriber.begin(48000, "auto"));
  const std::vector<float> signal = makeSignal(48000, 13.0, {{0.0, 13.0}}, 0.0005);
  feed(transcriber, signal, 48000, false);
  std::this_thread::sleep_for(std::chrono::milliseconds(300));
  const auto started = std::chrono::steady_clock::now();
  transcriber.cancel();
  CHECK(transcriber.waitIdle(2000));
  CHECK(std::chrono::steady_clock::now() - started < std::chrono::milliseconds(1500));
  CHECK(transcriber.segmentCount() == 0);
  CHECK(transcriber.status().last_error == RV_OK);
  CHECK(!transcriber.pushWait(signal.data(), 100));
  CHECK(transcriber.push(signal.data(), 100) == 0u);
  auto fast = std::make_shared<FakeRecognizer>();
  CHECK(transcriber.setRecognizer(fast));
  CHECK(transcriber.begin(48000, "auto"));
  feed(transcriber, makeSignal(48000, 3.0, {{0.5, 2.0}}, 0.0005), 48000, false);
  transcriber.finish();
  CHECK(transcriber.waitIdle(5000));
  CHECK(transcriber.segmentCount() == 1);
  CHECK(fast->chunks().size() == 1);
}

void testOverflowNeverBlocks() {
  revoice::Transcriber transcriber;
  auto slow = std::make_shared<FakeRecognizer>(1500);
  CHECK(transcriber.setRecognizer(slow));
  CHECK(transcriber.begin(48000, "auto"));
  const std::vector<float> signal = makeSignal(48000, 70.0, {{0.0, 70.0}}, 0.0005);
  const auto started = std::chrono::steady_clock::now();
  std::size_t written = 0;
  for (std::size_t i = 0; i < signal.size(); i += 480) {
    written += transcriber.push(signal.data() + i, std::min<std::size_t>(480, signal.size() - i));
  }
  CHECK(std::chrono::steady_clock::now() - started < std::chrono::milliseconds(500));
  CHECK(written < signal.size());
  const revoice::TranscriberStatus status = transcriber.status();
  CHECK(status.dropped_ms > 0u);
  CHECK(status.pending_ms > 0u);
  transcriber.cancel();
  CHECK(transcriber.waitIdle(5000));
}

void testRecognizerFailureReported() {
  revoice::Transcriber transcriber;
  auto failing = std::make_shared<FakeRecognizer>(0, true);
  CHECK(transcriber.setRecognizer(failing));
  CHECK(transcriber.begin(16000, "auto"));
  feed(transcriber, makeSignal(16000, 3.0, {{0.2, 2.5}}, 0.0), 16000, false);
  transcriber.finish();
  CHECK(transcriber.waitIdle(5000));
  CHECK(transcriber.status().last_error == RV_ERROR_TRANSCRIBE);
  CHECK(transcriber.segmentCount() == 0);
}

void testDestroyWhileActive() {
  auto slow = std::make_shared<FakeRecognizer>(5000);
  const auto started = std::chrono::steady_clock::now();
  {
    revoice::Transcriber transcriber;
    CHECK(transcriber.setRecognizer(slow));
    CHECK(transcriber.begin(48000, "auto"));
    feed(transcriber, makeSignal(48000, 13.0, {{0.0, 13.0}}, 0.0005), 48000, false);
    std::this_thread::sleep_for(std::chrono::milliseconds(200));
  }
  CHECK(std::chrono::steady_clock::now() - started < std::chrono::milliseconds(3000));
}


void testVoiceDetectorSegments() {
  for (const bool live : {true, false}) {
    revoice::Transcriber transcriber;
    auto scripted = std::make_shared<ScriptedRecognizer>(std::vector<std::vector<ScriptedRecognizer::Reply>>{}, true);
    CHECK(transcriber.setRecognizer(scripted));
    CHECK(transcriber.begin(48000, "id", live));
    const std::vector<Burst> bursts = {{1.0, 3.6}, {5.5, 7.8}, {10.0, 10.1}, {12.0, 14.5}};
    feed(transcriber, makeSignal(48000, 16.0, bursts, 0.0005), 48000, false);
    transcriber.finish();
    CHECK(transcriber.waitIdle(20000));
    CHECK(scripted->detector.resets == 1);
    CHECK(scripted->detector.calls >= 490u);
    const auto& chunks = scripted->chunks();
    CHECK(chunks.size() == 3);
    for (const ChunkRecord& c : chunks) {
      CHECK(c.live == live);
      CHECK(c.samples >= revoice::Transcriber::kRate * 11 / 10);
      CHECK(c.samples <= revoice::Transcriber::kRate * 4);
      CHECK(c.rms > 0.6 && c.rms < 0.75);
    }
    CHECK(transcriber.status().processed_ms >= 15900u);
  }
}

void testVoiceDetectorLongSpeech() {
  for (const bool live : {true, false}) {
    revoice::Transcriber transcriber;
    auto scripted = std::make_shared<ScriptedRecognizer>(std::vector<std::vector<ScriptedRecognizer::Reply>>{}, true);
    CHECK(transcriber.setRecognizer(scripted));
    CHECK(transcriber.begin(16000, "en", live));
    feed(transcriber, makeSignal(16000, 52.0, {{0.0, 52.0}}, 0.0005), 16000, false);
    transcriber.finish();
    CHECK(transcriber.waitIdle(20000));
    const revoice::ChunkPolicy& policy = live ? revoice::Transcriber::kLivePolicy : revoice::Transcriber::kFilePolicy;
    const std::size_t max_samples = revoice::Transcriber::kRate * policy.max_chunk_ms / 1000;
    const auto& chunks = scripted->chunks();
    std::size_t total = 0;
    for (std::size_t i = 0; i < chunks.size(); ++i) {
      CHECK(chunks[i].samples <= max_samples);
      if (i + 1 < chunks.size()) {
        CHECK(chunks[i].samples >= max_samples * 2 / 3 - 512);
      }
      CHECK(chunks[i].prompt.empty());
      total += chunks[i].samples;
    }
    CHECK(chunks.size() == (live ? 6u : 3u));
    CHECK(std::fabs(static_cast<double>(total) - 52.0 * revoice::Transcriber::kRate) < 64.0);
  }
}

void testHallucinationFilters() {
  using Reply = ScriptedRecognizer::Reply;
  std::vector<std::vector<Reply>> replies = {
      {{"Selamat pagi semuanya.", 0.9f}, {"Terima kasih.", 0.5f}},
      {{"rapat rapat rapat rapat rapat dimulai", 0.8f}, {"\xd0\xb3\xd0\xbb\xd1\x83\xd0\xb1 film", 0.7f}},
      {{"film", 0.9f}, {"suara pelan sekali", 0.2f}},
      {{"Subtitle by Amara.org", 0.95f}, {"Terima kasih.", 0.9f}},
  };
  revoice::Transcriber transcriber;
  auto scripted = std::make_shared<ScriptedRecognizer>(replies, false);
  CHECK(transcriber.setRecognizer(scripted));
  CHECK(transcriber.begin(16000, "id", true));
  const std::vector<Burst> bursts = {{0.5, 3.0}, {4.0, 6.5}, {7.5, 10.0}, {11.0, 13.5}};
  feed(transcriber, makeSignal(16000, 14.5, bursts, 0.0005), 16000, false);
  transcriber.finish();
  CHECK(transcriber.waitIdle(20000));
  const auto segments = segmentsOf(transcriber);
  CHECK(segments.size() == 4);
  if (segments.size() == 4) {
    CHECK(segments[0].text == "Selamat pagi semuanya.");
    CHECK(segments[1].text == "rapat dimulai");
    CHECK(segments[2].text == "film");
    CHECK(segments[3].text == "Terima kasih.");
  }
  const auto& chunks = scripted->chunks();
  CHECK(chunks.size() == 4);
  if (chunks.size() == 4) {
    const std::string anchor = revoice::languagePrompt("id");
    CHECK(chunks[0].prompt == anchor);
    CHECK(chunks[1].prompt == anchor + " Selamat pagi semuanya.");
    CHECK(chunks[3].prompt == anchor + " Selamat pagi semuanya. rapat dimulai film");
  }
}

void testFilterHelpers() {
  CHECK(revoice::collapseRepeats("banyak banyak banyak banyak") == "banyak");
  CHECK(revoice::collapseRepeats("kata-kata kita sama sama") == "kata-kata kita sama sama");
  CHECK(revoice::collapseRepeats("Terima kasih kerana kita. Terima kasih kerana kita. Oke") == "Terima kasih kerana kita. Oke");
  CHECK(revoice::collapseRepeats("a b c a b c") == "a b c");
  CHECK(revoice::collapseRepeats("") == "");
  CHECK(revoice::removeForeignScript("nutzen film \xd0\xb3\xd0\xbb\xd1\x83\xd0\xb1.", "id") == "nutzen film");
  CHECK(revoice::removeForeignScript("caf\xc3\xa9 \xe2\x80\x94 ok", "id") == "caf\xc3\xa9 \xe2\x80\x94 ok");
  CHECK(revoice::removeForeignScript("\xe6\x97\xa5\xe6\x9c\xac", "ja") == "\xe6\x97\xa5\xe6\x9c\xac");
  CHECK(revoice::removeForeignScript("\xe6\x97\xa5\xe6\x9c\xac", "en").empty());
  CHECK(revoice::isKnownHallucination("Terima kasih!"));
  CHECK(revoice::isKnownHallucination("Thanks for watching."));
  CHECK(revoice::isCreditLine("Subtitle oleh tim"));
  CHECK(!revoice::isCreditLine("Subtitle filmnya bagus"));
  CHECK(!revoice::isKnownHallucination("Terima kasih atas kerja kerasnya"));
  CHECK(revoice::normalizedForCompare("  Halo,   Dunia! ") == "halo dunia");
  CHECK(!revoice::languagePrompt("id").empty());
  CHECK(revoice::languagePrompt("en").empty());
}

struct TestCase {
  const char* name;
  void (*run)();
};

}

int main() {
  const TestCase tests[] = {
      {"bursts split at silence", testBurstsSplitAtSilence},
      {"continuous speech is chunked", testContinuousSpeechIsChunked},
      {"silence skips recognizer", testSilenceSkipsRecognizer},
      {"short tail is padded", testShortTailIsPadded},
      {"cancel and restart", testCancelAndRestart},
      {"overflow never blocks", testOverflowNeverBlocks},
      {"recognizer failure reported", testRecognizerFailureReported},
      {"destroy while active", testDestroyWhileActive},
      {"voice detector segments", testVoiceDetectorSegments},
      {"voice detector long speech", testVoiceDetectorLongSpeech},
      {"hallucination filters", testHallucinationFilters},
      {"filter helpers", testFilterHelpers},
  };
  int failed_tests = 0;
  for (const TestCase& test : tests) {
    const int before = g_failures;
    test.run();
    const bool passed = g_failures == before;
    if (!passed) {
      ++failed_tests;
    }
    std::printf("[%s] %s\n", passed ? "PASS" : "FAIL", test.name);
  }
  std::printf("\n%d checks, %d failed checks, %d failed tests\n", g_checks, g_failures, failed_tests);
  return g_failures == 0 ? 0 : 1;
}
