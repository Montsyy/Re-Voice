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
};

class FakeRecognizer final : public revoice::SpeechRecognizer {
 public:
  explicit FakeRecognizer(int delay_ms = 0, bool fail = false) : delay_ms_(delay_ms), fail_(fail) {}

  bool recognize(const float* samples, std::size_t count, const std::string& language, const std::string& prompt,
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
    record.language = language;
    record.prompt = prompt;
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
      CHECK(chunks[0].prompt.empty());
      CHECK(chunks[1].prompt == "kata 1");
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
