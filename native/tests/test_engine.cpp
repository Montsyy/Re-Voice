#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iterator>
#include <string>
#include <thread>
#include <vector>

#include "audio_engine.h"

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

void checkNear(double actual, double expected, double tolerance, const char* expression, const char* file, int line) {
  ++g_checks;
  if (!(std::fabs(actual - expected) <= tolerance)) {
    ++g_failures;
    std::printf("    FAIL %s:%d: %s = %.6f, expected %.6f +/- %.6f\n", file, line, expression, actual, expected,
                tolerance);
  }
}

#define CHECK(cond) check((cond), #cond, __FILE__, __LINE__)
#define CHECK_NEAR(actual, expected, tol) checkNear((actual), (expected), (tol), #actual, __FILE__, __LINE__)

void sleepMs(int ms) {
  std::this_thread::sleep_for(std::chrono::milliseconds(ms));
}

std::string tempPath(const char* name) {
  const char* dir = std::getenv("TMPDIR");
#if defined(_WIN32)
  if (dir == nullptr) {
    dir = std::getenv("TEMP");
  }
#endif
  std::string base = dir != nullptr ? dir : "/tmp";
  return base + "/" + name;
}

std::vector<uint8_t> readFile(const std::string& path) {
  std::ifstream in(path, std::ios::binary);
  return std::vector<uint8_t>(std::istreambuf_iterator<char>(in), std::istreambuf_iterator<char>());
}

uint32_t u32At(const std::vector<uint8_t>& b, std::size_t offset) {
  return static_cast<uint32_t>(b[offset]) | (static_cast<uint32_t>(b[offset + 1]) << 8) |
         (static_cast<uint32_t>(b[offset + 2]) << 16) | (static_cast<uint32_t>(b[offset + 3]) << 24);
}

rv_snapshot snapshot(rv_engine* engine) {
  rv_snapshot s{};
  CHECK(rv_engine_get_snapshot(engine, &s) == RV_OK);
  return s;
}

rv_player_status playerStatus(rv_engine* engine) {
  rv_player_status s{};
  CHECK(rv_engine_player_get_status(engine, &s) == RV_OK);
  return s;
}

void testAbiAndParams() {
  CHECK(rv_abi_version() == RV_ABI_VERSION);
  float min_value = 0.0f;
  float max_value = 0.0f;
  float default_value = 0.0f;
  CHECK(rv_param_info(RV_PARAM_GAIN_DB, &min_value, &max_value, &default_value) == RV_OK);
  CHECK(min_value == -20.0f && max_value == 24.0f && default_value == 0.0f);
  CHECK(rv_param_info(RV_PARAM_GATE_THRESHOLD_DB, &min_value, &max_value, &default_value) == RV_OK);
  CHECK(min_value == -80.0f && max_value == 0.0f);
  CHECK(rv_param_info(RV_PARAM_GATE_ATTACK_MS, &min_value, &max_value, nullptr) == RV_OK);
  CHECK(min_value == 1.0f && max_value == 100.0f);
  CHECK(rv_param_info(RV_PARAM_GATE_HOLD_MS, &min_value, &max_value, nullptr) == RV_OK);
  CHECK(min_value == 10.0f && max_value == 500.0f);
  CHECK(rv_param_info(RV_PARAM_GATE_RELEASE_MS, &min_value, &max_value, nullptr) == RV_OK);
  CHECK(min_value == 10.0f && max_value == 1000.0f);
  CHECK(rv_param_info(RV_PARAM_COMP_THRESHOLD_DB, &min_value, &max_value, nullptr) == RV_OK);
  CHECK(min_value == -60.0f && max_value == 0.0f);
  CHECK(rv_param_info(RV_PARAM_COMP_RATIO, &min_value, &max_value, nullptr) == RV_OK);
  CHECK(min_value == 1.0f && max_value == 20.0f);
  CHECK(rv_param_info(RV_PARAM_COMP_ATTACK_MS, &min_value, &max_value, nullptr) == RV_OK);
  CHECK(min_value == 1.0f && max_value == 100.0f);
  CHECK(rv_param_info(RV_PARAM_COMP_RELEASE_MS, &min_value, &max_value, nullptr) == RV_OK);
  CHECK(min_value == 10.0f && max_value == 1000.0f);
  CHECK(rv_param_info(RV_PARAM_COMP_MAKEUP_DB, &min_value, &max_value, nullptr) == RV_OK);
  CHECK(min_value == 0.0f && max_value == 24.0f);
  CHECK(rv_param_info(RV_PARAM_COUNT, &min_value, &max_value, &default_value) == RV_ERROR_INVALID_ARGUMENT);

  rv_engine* engine = rv_engine_create(RV_ENGINE_FLAG_NULL_BACKEND);
  CHECK(engine != nullptr);
  if (engine == nullptr) {
    return;
  }
  CHECK(rv_engine_set_param(engine, RV_PARAM_GAIN_DB, 6.0f) == RV_OK);
  CHECK(rv_engine_get_param(engine, RV_PARAM_GAIN_DB) == 6.0f);
  CHECK(rv_engine_set_param(engine, RV_PARAM_GAIN_DB, 99.0f) == RV_OK);
  CHECK(rv_engine_get_param(engine, RV_PARAM_GAIN_DB) == 24.0f);
  CHECK(rv_engine_set_param(engine, 99, 1.0f) == RV_ERROR_INVALID_ARGUMENT);
  char name[64] = {};
  CHECK(rv_engine_backend_name(engine, name, sizeof(name)) > 0);
  CHECK(std::strcmp(name, "Null") == 0);
  rv_engine_destroy(engine);
}

void testDeviceEnumeration() {
  rv_engine* engine = rv_engine_create(RV_ENGINE_FLAG_NULL_BACKEND);
  CHECK(engine != nullptr);
  if (engine == nullptr) {
    return;
  }
  const int32_t count = rv_engine_refresh_devices(engine);
  CHECK(count >= 1);
  char name[256] = {};
  CHECK(rv_engine_device_name(engine, 0, name, sizeof(name)) > 0);
  char tiny[4] = {};
  CHECK(rv_engine_device_name(engine, 0, tiny, sizeof(tiny)) == 3);
  CHECK(tiny[3] == '\0');
  CHECK(rv_engine_device_name(engine, count, name, sizeof(name)) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_engine_device_is_default(engine, count) == 0);
  rv_engine_destroy(engine);
}

void testInvalidStateTransitions() {
  rv_engine* engine = rv_engine_create(RV_ENGINE_FLAG_NULL_BACKEND);
  CHECK(engine != nullptr);
  if (engine == nullptr) {
    return;
  }
  const std::string path = tempPath("revoice_engine_invalid.wav");
  CHECK(rv_engine_start_recording(engine, path.c_str(), RV_SAMPLE_FORMAT_S16) == RV_ERROR_INVALID_STATE);
  CHECK(rv_engine_stop_recording(engine) == RV_ERROR_INVALID_STATE);
  CHECK(rv_engine_set_recording_paused(engine, 1) == RV_ERROR_INVALID_STATE);
  CHECK(rv_engine_start(engine, RV_DEFAULT_DEVICE, 48000, 3) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_engine_start(engine, RV_DEFAULT_DEVICE, 1000, 1) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_engine_start(engine, 1000, 48000, 1) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_engine_start(engine, RV_DEFAULT_DEVICE, 48000, 1) == RV_OK);
  CHECK(rv_engine_start(engine, RV_DEFAULT_DEVICE, 48000, 1) == RV_ERROR_INVALID_STATE);
  CHECK(rv_engine_start_recording(engine, "", RV_SAMPLE_FORMAT_S16) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_engine_start_recording(engine, path.c_str(), 42) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_engine_start_recording(engine, tempPath("missing_revoice_dir/x.wav").c_str(), RV_SAMPLE_FORMAT_S16) ==
        RV_ERROR_FILE_OPEN);
  CHECK(snapshot(engine).state == RV_STATE_MONITORING);
  CHECK(rv_engine_stop(engine) == RV_OK);
  CHECK(snapshot(engine).state == RV_STATE_IDLE);
  CHECK(rv_engine_stop(engine) == RV_OK);
  rv_engine_destroy(engine);
}

void testRecordingLifecycle(uint32_t sample_rate) {
  rv_engine* engine = rv_engine_create(RV_ENGINE_FLAG_NULL_BACKEND);
  CHECK(engine != nullptr);
  if (engine == nullptr) {
    return;
  }
  CHECK(rv_engine_start(engine, RV_DEFAULT_DEVICE, sample_rate, 1) == RV_OK);
  sleepMs(100);
  rv_snapshot s = snapshot(engine);
  CHECK(s.state == RV_STATE_MONITORING);
  CHECK(s.device_running == 1);
  CHECK(s.sample_rate == sample_rate);
  CHECK(s.channels == 1u);
  CHECK(s.recorded_frames == 0u);

  const std::string path = tempPath(sample_rate == 44100 ? "revoice_engine_44k.wav" : "revoice_engine_48k.wav");
  CHECK(rv_engine_start_recording(engine, path.c_str(), RV_SAMPLE_FORMAT_S16) == RV_OK);
  CHECK(snapshot(engine).state == RV_STATE_RECORDING);
  sleepMs(400);
  CHECK(rv_engine_set_recording_paused(engine, 1) == RV_OK);
  CHECK(snapshot(engine).state == RV_STATE_PAUSED);
  sleepMs(50);
  const uint64_t paused_frames = snapshot(engine).recorded_frames;
  sleepMs(200);
  CHECK(snapshot(engine).recorded_frames == paused_frames);
  CHECK(rv_engine_set_recording_paused(engine, 0) == RV_OK);
  CHECK(snapshot(engine).state == RV_STATE_RECORDING);
  sleepMs(300);

  rv_engine_set_param(engine, RV_PARAM_GATE_ENABLED, 1.0f);
  rv_engine_set_param(engine, RV_PARAM_COMP_ENABLED, 1.0f);
  sleepMs(100);

  float points[4096];
  const int32_t point_count = rv_engine_read_waveform(engine, points, 4096);
  CHECK(point_count > 50);
  CHECK(rv_engine_read_waveform(engine, points, 4096) < 20);

  CHECK(rv_engine_stop_recording(engine) == RV_OK);
  s = snapshot(engine);
  CHECK(s.state == RV_STATE_MONITORING);
  CHECK(s.last_error == RV_OK);
  CHECK(s.dropped_frames == 0u);
  const uint64_t recorded = s.recorded_frames;
  CHECK(recorded > static_cast<uint64_t>(sample_rate) * 6 / 10);
  CHECK(recorded < static_cast<uint64_t>(sample_rate) * 12 / 10);

  const auto bytes = readFile(path);
  CHECK(bytes.size() == 44u + recorded * 2u);
  if (bytes.size() >= 44u) {
    CHECK(u32At(bytes, 24) == sample_rate);
    CHECK(u32At(bytes, 40) == recorded * 2u);
    CHECK(u32At(bytes, 4) == 36u + recorded * 2u);
  }

  CHECK(rv_engine_player_open(engine, path.c_str()) == RV_OK);
  rv_player_status p = playerStatus(engine);
  CHECK(p.state == RV_PLAYER_PAUSED);
  CHECK(p.length_frames == recorded);
  CHECK(p.sample_rate == sample_rate);
  CHECK(p.channels == 1u);
  CHECK(p.position_frames == 0u);
  CHECK(rv_engine_player_play(engine) == RV_OK);
  sleepMs(250);
  p = playerStatus(engine);
  CHECK(p.state == RV_PLAYER_PLAYING);
  CHECK(p.position_frames > 0u);
  CHECK(rv_engine_player_pause(engine) == RV_OK);
  const uint64_t paused_at = playerStatus(engine).position_frames;
  sleepMs(100);
  CHECK(playerStatus(engine).position_frames == paused_at);
  CHECK(playerStatus(engine).state == RV_PLAYER_PAUSED);
  CHECK(rv_engine_player_seek(engine, recorded - static_cast<uint64_t>(sample_rate) / 10) == RV_OK);
  CHECK(playerStatus(engine).position_frames == recorded - static_cast<uint64_t>(sample_rate) / 10);
  CHECK(rv_engine_player_play(engine) == RV_OK);
  sleepMs(600);
  p = playerStatus(engine);
  CHECK(p.state == RV_PLAYER_FINISHED);
  CHECK(p.position_frames == recorded);
  CHECK(rv_engine_player_play(engine) == RV_OK);
  sleepMs(100);
  p = playerStatus(engine);
  CHECK(p.state == RV_PLAYER_PLAYING);
  CHECK(p.position_frames < static_cast<uint64_t>(sample_rate) / 2);
  CHECK(rv_engine_player_close(engine) == RV_OK);
  CHECK(playerStatus(engine).state == RV_PLAYER_CLOSED);

  CHECK(rv_engine_stop(engine) == RV_OK);
  s = snapshot(engine);
  CHECK(s.state == RV_STATE_IDLE);
  CHECK(s.device_running == 0);
  rv_engine_destroy(engine);
  std::remove(path.c_str());
}

void testStopWhileRecordingFinalizesFile() {
  rv_engine* engine = rv_engine_create(RV_ENGINE_FLAG_NULL_BACKEND);
  CHECK(engine != nullptr);
  if (engine == nullptr) {
    return;
  }
  const std::string path = tempPath("revoice_engine_destroy.wav");
  CHECK(rv_engine_start(engine, RV_DEFAULT_DEVICE, 48000, 2) == RV_OK);
  CHECK(rv_engine_start_recording(engine, path.c_str(), RV_SAMPLE_FORMAT_S16) == RV_OK);
  sleepMs(300);
  rv_engine_destroy(engine);
  const auto bytes = readFile(path);
  CHECK(bytes.size() > 44u);
  if (bytes.size() > 44u) {
    CHECK(u32At(bytes, 40) == bytes.size() - 44u);
    CHECK((bytes.size() - 44u) % 4u == 0u);
  }
  std::remove(path.c_str());
}

void testOfflineProcessing() {
  rv_engine* engine = rv_engine_create(RV_ENGINE_FLAG_NULL_BACKEND);
  CHECK(engine != nullptr);
  if (engine == nullptr) {
    return;
  }
  rv_engine_set_param(engine, RV_PARAM_GAIN_DB, 6.0206f);
  std::vector<float> buffer(48000, 0.25f);
  CHECK(rv_engine_process_offline(engine, buffer.data(), 48000, 1, 48000, 1) == RV_OK);
  CHECK_NEAR(buffer.back(), 0.5, 1e-4);

  rv_engine_set_param(engine, RV_PARAM_GAIN_ENABLED, 0.0f);
  std::vector<float> bypass(48000, 0.25f);
  CHECK(rv_engine_process_offline(engine, bypass.data(), 48000, 1, 48000, 0) == RV_OK);
  CHECK_NEAR(bypass.back(), 0.25, 1e-7);
  CHECK_NEAR(bypass[0], 0.5, 0.002);

  rv_engine_set_param(engine, RV_PARAM_GAIN_ENABLED, 1.0f);
  rv_engine_set_param(engine, RV_PARAM_GAIN_DB, 0.0f);
  rv_engine_set_param(engine, RV_PARAM_COMP_ENABLED, 1.0f);
  rv_engine_set_param(engine, RV_PARAM_COMP_THRESHOLD_DB, -30.0f);
  rv_engine_set_param(engine, RV_PARAM_COMP_RATIO, 5.0f);
  std::vector<float> loud(48000, 0.5f);
  CHECK(rv_engine_process_offline(engine, loud.data(), 48000, 1, 48000, 1) == RV_OK);
  const double expected_db = -30.0 + (20.0 * std::log10(0.5) + 30.0) / 5.0;
  CHECK_NEAR(20.0 * std::log10(loud.back()), expected_db, 0.02);
  CHECK(rv_engine_process_offline(engine, loud.data(), 10, 3, 48000, 0) == RV_ERROR_INVALID_ARGUMENT);
  rv_engine_destroy(engine);
}

void testPlayerErrors() {
  rv_engine* engine = rv_engine_create(RV_ENGINE_FLAG_NULL_BACKEND);
  CHECK(engine != nullptr);
  if (engine == nullptr) {
    return;
  }
  CHECK(rv_engine_player_play(engine) == RV_ERROR_INVALID_STATE);
  CHECK(playerStatus(engine).state == RV_PLAYER_CLOSED);
  CHECK(rv_engine_player_open(engine, tempPath("revoice_missing_file.wav").c_str()) == RV_ERROR_FILE_OPEN);
  CHECK(rv_engine_player_play(engine) == RV_ERROR_INVALID_STATE);
  CHECK(rv_engine_player_seek(engine, 0) == RV_ERROR_INVALID_STATE);
  CHECK(rv_engine_player_close(engine) == RV_OK);
  rv_engine_destroy(engine);
}

struct TestCase {
  const char* name;
  void (*run)();
};

}

int main() {
  const TestCase tests[] = {
      {"abi and params", testAbiAndParams},
      {"device enumeration", testDeviceEnumeration},
      {"invalid state transitions", testInvalidStateTransitions},
      {"recording lifecycle 48 kHz", [] { testRecordingLifecycle(48000); }},
      {"recording lifecycle 44.1 kHz", [] { testRecordingLifecycle(44100); }},
      {"destroy while recording finalizes file", testStopWhileRecordingFinalizesFile},
      {"offline processing", testOfflineProcessing},
      {"player errors", testPlayerErrors},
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
