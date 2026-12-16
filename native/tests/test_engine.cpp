#include <algorithm>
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

#include <FLAC/stream_decoder.h>
#include <ogg/ogg.h>
#include <opus.h>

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
  CHECK(rv_param_info(RV_PARAM_EQ_BAND_FREQ(4), &min_value, &max_value, &default_value) == RV_OK);
  CHECK(min_value == 2000.0f && max_value == 18000.0f && default_value == 8000.0f);
  CHECK(rv_param_info(RV_PARAM_EQ_BAND_Q(2), &min_value, &max_value, &default_value) == RV_OK);
  CHECK(min_value == 0.3f && max_value == 8.0f && default_value == 1.0f);
  CHECK(rv_param_info(RV_PARAM_EQ_BAND_GAIN(0), &min_value, &max_value, &default_value) == RV_OK);
  CHECK(min_value == -15.0f && max_value == 15.0f && default_value == 0.0f);
  CHECK(RV_PARAM_EQ_BAND_Q(RV_EQ_BANDS - 1) == RV_PARAM_COUNT - 1);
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
  CHECK(rv_engine_start_recording(engine, path.c_str(), RV_SAMPLE_FORMAT_S16, 0) == RV_ERROR_INVALID_STATE);
  CHECK(rv_engine_stop_recording(engine) == RV_ERROR_INVALID_STATE);
  CHECK(rv_engine_set_recording_paused(engine, 1) == RV_ERROR_INVALID_STATE);
  CHECK(rv_engine_start(engine, RV_DEFAULT_DEVICE, 48000, 3) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_engine_start(engine, RV_DEFAULT_DEVICE, 1000, 1) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_engine_start(engine, 1000, 48000, 1) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_engine_start(engine, RV_DEFAULT_DEVICE, 48000, 1) == RV_OK);
  CHECK(rv_engine_start(engine, RV_DEFAULT_DEVICE, 48000, 1) == RV_ERROR_INVALID_STATE);
  CHECK(rv_engine_start_recording(engine, "", RV_SAMPLE_FORMAT_S16, 0) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_engine_start_recording(engine, path.c_str(), 42, 0) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_engine_start_recording(engine, tempPath("missing_revoice_dir/x.wav").c_str(), RV_SAMPLE_FORMAT_S16, 0) ==
        RV_ERROR_FILE_OPEN);
  CHECK(snapshot(engine).state == RV_STATE_MONITORING);
  CHECK(rv_engine_stop(engine) == RV_OK);
  CHECK(snapshot(engine).state == RV_STATE_IDLE);
  CHECK(rv_engine_stop(engine) == RV_OK);
  rv_engine_destroy(engine);
}

void testMonitorAndPlatformDevice() {
  rv_engine* engine = rv_engine_create(RV_ENGINE_FLAG_NULL_BACKEND);
  CHECK(engine != nullptr);
  if (engine == nullptr) {
    return;
  }
  CHECK(sizeof(rv_snapshot) == 80);
  CHECK(rv_engine_set_monitor(nullptr, 1, 0.0f) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_engine_set_monitor(engine, 1, std::nanf("")) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_engine_start_platform_device(engine, 0, 48000, 1) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_engine_start_platform_device(engine, 7, 48000, 1) == RV_ERROR_UNSUPPORTED);
  CHECK(rv_engine_start_platform_device(engine, 7, 48000, 9) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(snapshot(engine).state == RV_STATE_IDLE);

  CHECK(rv_engine_set_monitor(engine, 1, -6.0f) == RV_OK);
  CHECK(snapshot(engine).monitor_state == RV_MONITOR_OFF);
  CHECK(rv_engine_start(engine, RV_DEFAULT_DEVICE, 48000, 2) == RV_OK);
  sleepMs(200);
  rv_snapshot s = snapshot(engine);
  CHECK(s.state == RV_STATE_MONITORING);
  CHECK(s.monitor_state == RV_MONITOR_RUNNING);
  CHECK(s.monitor_latency_ms >= 10 && s.monitor_latency_ms <= 200);
  CHECK(rv_engine_start_platform_device(engine, 7, 48000, 1) == RV_ERROR_INVALID_STATE);

  const std::string path = tempPath("revoice_engine_monitor.wav");
  CHECK(rv_engine_start_recording(engine, path.c_str(), RV_SAMPLE_FORMAT_S16, 0) == RV_OK);
  CHECK(rv_engine_set_monitor(engine, 1, 3.0f) == RV_OK);
  sleepMs(150);
  CHECK(snapshot(engine).monitor_state == RV_MONITOR_RUNNING);
  CHECK(rv_engine_set_monitor(engine, 0, 0.0f) == RV_OK);
  s = snapshot(engine);
  CHECK(s.monitor_state == RV_MONITOR_OFF && s.monitor_latency_ms == 0);
  CHECK(s.state == RV_STATE_RECORDING);
  CHECK(rv_engine_set_monitor(engine, 1, 0.0f) == RV_OK);
  sleepMs(100);
  CHECK(snapshot(engine).monitor_state == RV_MONITOR_RUNNING);
  CHECK(rv_engine_stop_recording(engine) == RV_OK);
  CHECK(rv_engine_stop(engine) == RV_OK);
  CHECK(snapshot(engine).monitor_state == RV_MONITOR_OFF);

  CHECK(rv_engine_start(engine, RV_DEFAULT_DEVICE, 44100, 1) == RV_OK);
  sleepMs(100);
  CHECK(snapshot(engine).monitor_state == RV_MONITOR_RUNNING);
  for (int i = 0; i < 20; ++i) {
    CHECK(rv_engine_set_monitor(engine, i % 2, static_cast<float>(-i)) == RV_OK);
  }
  CHECK(rv_engine_stop(engine) == RV_OK);
  rv_engine_destroy(engine);
  std::remove(path.c_str());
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
  CHECK(rv_engine_start_recording(engine, path.c_str(), RV_SAMPLE_FORMAT_S16, 0) == RV_OK);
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
  CHECK(rv_engine_start_recording(engine, path.c_str(), RV_SAMPLE_FORMAT_S16, 0) == RV_OK);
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

void putLe(std::vector<uint8_t>& out, uint32_t value, int bytes) {
  for (int i = 0; i < bytes; ++i) {
    out.push_back(static_cast<uint8_t>((value >> (8 * i)) & 0xFFu));
  }
}

void writePcmWav(const std::string& path, uint32_t rate, uint16_t channels, uint16_t bits,
                 const std::vector<int32_t>& samples) {
  const uint32_t bytes_per_sample = bits / 8u;
  const uint32_t data_bytes = static_cast<uint32_t>(samples.size()) * bytes_per_sample;
  std::vector<uint8_t> out;
  out.insert(out.end(), {'R', 'I', 'F', 'F'});
  putLe(out, 36u + data_bytes, 4);
  out.insert(out.end(), {'W', 'A', 'V', 'E', 'f', 'm', 't', ' '});
  putLe(out, 16, 4);
  putLe(out, 1, 2);
  putLe(out, channels, 2);
  putLe(out, rate, 4);
  putLe(out, rate * channels * bytes_per_sample, 4);
  putLe(out, channels * bytes_per_sample, 2);
  putLe(out, bits, 2);
  out.insert(out.end(), {'d', 'a', 't', 'a'});
  putLe(out, data_bytes, 4);
  for (int32_t sample : samples) {
    putLe(out, static_cast<uint32_t>(sample), static_cast<int>(bytes_per_sample));
  }
  std::ofstream file(path, std::ios::binary);
  file.write(reinterpret_cast<const char*>(out.data()), static_cast<std::streamsize>(out.size()));
}

std::vector<int32_t> syntheticPcm(uint32_t rate, uint16_t channels, uint32_t frames, double full_scale) {
  std::vector<int32_t> samples;
  samples.reserve(static_cast<std::size_t>(frames) * channels);
  uint32_t seed = 12345u;
  for (uint32_t i = 0; i < frames; ++i) {
    for (uint16_t c = 0; c < channels; ++c) {
      seed = seed * 1664525u + 1013904223u;
      const double noise = (static_cast<double>(seed >> 8) / 16777216.0 - 0.5) * 0.02;
      const double tone = 0.5 * std::sin(2.0 * 3.14159265358979 * (440.0 + 110.0 * c) * i / rate);
      samples.push_back(static_cast<int32_t>(std::lround((tone + noise) * full_scale)));
    }
  }
  return samples;
}

struct FlacCapture {
  std::vector<int32_t> samples;
  uint32_t bits = 0;
  uint32_t channels = 0;
  uint32_t rate = 0;
};

FLAC__StreamDecoderWriteStatus flacWrite(const FLAC__StreamDecoder*, const FLAC__Frame* frame,
                                         const FLAC__int32* const buffer[], void* client) {
  auto* capture = static_cast<FlacCapture*>(client);
  for (uint32_t i = 0; i < frame->header.blocksize; ++i) {
    for (uint32_t c = 0; c < frame->header.channels; ++c) {
      capture->samples.push_back(buffer[c][i]);
    }
  }
  return FLAC__STREAM_DECODER_WRITE_STATUS_CONTINUE;
}

void flacMetadata(const FLAC__StreamDecoder*, const FLAC__StreamMetadata* metadata, void* client) {
  if (metadata->type == FLAC__METADATA_TYPE_STREAMINFO) {
    auto* capture = static_cast<FlacCapture*>(client);
    capture->bits = metadata->data.stream_info.bits_per_sample;
    capture->channels = metadata->data.stream_info.channels;
    capture->rate = metadata->data.stream_info.sample_rate;
  }
}

void flacError(const FLAC__StreamDecoder*, FLAC__StreamDecoderErrorStatus, void*) {}

bool decodeFlac(const std::string& path, FlacCapture& capture) {
  FLAC__StreamDecoder* decoder = FLAC__stream_decoder_new();
  if (decoder == nullptr) {
    return false;
  }
  bool ok = FLAC__stream_decoder_init_file(decoder, path.c_str(), flacWrite, flacMetadata, flacError, &capture) ==
            FLAC__STREAM_DECODER_INIT_STATUS_OK;
  ok = ok && FLAC__stream_decoder_process_until_end_of_stream(decoder);
  FLAC__stream_decoder_finish(decoder);
  FLAC__stream_decoder_delete(decoder);
  return ok;
}

void testExportFlacLossless() {
  for (uint16_t bits : {static_cast<uint16_t>(16), static_cast<uint16_t>(24)}) {
    const uint32_t rate = 44100;
    const uint16_t channels = 2;
    const uint32_t frames = rate + 777;
    const double full_scale = bits == 16 ? 32767.0 : 8388607.0;
    const std::vector<int32_t> source = syntheticPcm(rate, channels, frames, full_scale);
    const std::string wav = tempPath(bits == 16 ? "revoice_export_src16.wav" : "revoice_export_src24.wav");
    const std::string flac = tempPath(bits == 16 ? "revoice_export16.flac" : "revoice_export24.flac");
    writePcmWav(wav, rate, channels, bits, source);
    CHECK(rv_export_audio(wav.c_str(), flac.c_str(), RV_EXPORT_FLAC, bits) == RV_OK);
    FlacCapture capture;
    CHECK(decodeFlac(flac, capture));
    CHECK(capture.bits == bits);
    CHECK(capture.channels == channels);
    CHECK(capture.rate == rate);
    CHECK(capture.samples == source);
    CHECK(readFile(flac).size() < readFile(wav).size());
    std::remove(wav.c_str());
    std::remove(flac.c_str());
  }
}

void testExportWavFormats() {
  const uint32_t rate = 48000;
  const uint32_t frames = 4800;
  const std::vector<int32_t> source = syntheticPcm(rate, 1, frames, 32767.0);
  const std::string wav = tempPath("revoice_export_wav_src.wav");
  writePcmWav(wav, rate, 1, 16, source);
  struct Case {
    int32_t format;
    uint16_t tag;
    uint16_t bits;
    const char* name;
  };
  const Case cases[] = {
      {RV_EXPORT_WAV_S16, 1, 16, "revoice_export_s16.wav"},
      {RV_EXPORT_WAV_S24, 1, 24, "revoice_export_s24.wav"},
      {RV_EXPORT_WAV_F32, 3, 32, "revoice_export_f32.wav"},
  };
  for (const Case& c : cases) {
    const std::string target = tempPath(c.name);
    CHECK(rv_export_audio(wav.c_str(), target.c_str(), c.format, 0) == RV_OK);
    const std::vector<uint8_t> bytes = readFile(target);
    CHECK(bytes.size() > 44);
    if (bytes.size() > 44) {
      CHECK(std::memcmp(bytes.data(), "RIFF", 4) == 0);
      const uint16_t tag = static_cast<uint16_t>(bytes[20] | (bytes[21] << 8));
      const uint16_t bits = static_cast<uint16_t>(bytes[34] | (bytes[35] << 8));
      CHECK(tag == c.tag);
      CHECK(bits == c.bits);
      CHECK(bytes.size() >= static_cast<std::size_t>(frames) * (c.bits / 8u));
    }
    std::remove(target.c_str());
  }
  std::remove(wav.c_str());
}

void testExportOpus() {
  const uint32_t rate = 44100;
  const uint32_t frames = rate * 2;
  std::vector<int32_t> source;
  for (uint32_t i = 0; i < frames; ++i) {
    source.push_back(static_cast<int32_t>(std::lround(0.5 * 32767.0 * std::sin(2.0 * 3.14159265358979 * 440.0 * i / rate))));
  }
  const std::string wav = tempPath("revoice_export_opus_src.wav");
  const std::string opus_path = tempPath("revoice_export.opus");
  writePcmWav(wav, rate, 1, 16, source);
  CHECK(rv_export_audio(wav.c_str(), opus_path.c_str(), RV_EXPORT_OPUS, 96) == RV_OK);
  const std::vector<uint8_t> bytes = readFile(opus_path);
  CHECK(bytes.size() > 100 && bytes.size() < readFile(wav).size() / 5);
  CHECK(bytes.size() > 4 && std::memcmp(bytes.data(), "OggS", 4) == 0);

  ogg_sync_state sync;
  ogg_sync_init(&sync);
  char* buffer = ogg_sync_buffer(&sync, static_cast<long>(bytes.size()));
  std::memcpy(buffer, bytes.data(), bytes.size());
  ogg_sync_wrote(&sync, static_cast<long>(bytes.size()));
  ogg_stream_state stream;
  bool stream_ready = false;
  ogg_page page;
  ogg_packet packet;
  int packet_index = 0;
  int pre_skip = -1;
  uint32_t input_rate = 0;
  ogg_int64_t final_granule = -1;
  bool eos = false;
  int error = OPUS_OK;
  OpusDecoder* decoder = opus_decoder_create(48000, 1, &error);
  CHECK(decoder != nullptr && error == OPUS_OK);
  std::vector<float> decoded;
  std::vector<float> pcm(5760);
  while (ogg_sync_pageout(&sync, &page) == 1) {
    if (!stream_ready) {
      ogg_stream_init(&stream, ogg_page_serialno(&page));
      stream_ready = true;
    }
    ogg_stream_pagein(&stream, &page);
    while (ogg_stream_packetout(&stream, &packet) == 1) {
      if (packet_index == 0) {
        CHECK(packet.bytes == 19 && std::memcmp(packet.packet, "OpusHead", 8) == 0);
        CHECK(packet.b_o_s != 0);
        if (packet.bytes == 19) {
          CHECK(packet.packet[9] == 1);
          pre_skip = packet.packet[10] | (packet.packet[11] << 8);
          input_rate = static_cast<uint32_t>(packet.packet[12] | (packet.packet[13] << 8) | (packet.packet[14] << 16) |
                                             (packet.packet[15] << 24));
        }
      } else if (packet_index == 1) {
        CHECK(packet.bytes > 8 && std::memcmp(packet.packet, "OpusTags", 8) == 0);
      } else if (decoder != nullptr) {
        const int n = opus_decode_float(decoder, packet.packet, static_cast<opus_int32>(packet.bytes), pcm.data(), 5760, 0);
        CHECK(n > 0);
        if (n > 0) {
          decoded.insert(decoded.end(), pcm.begin(), pcm.begin() + n);
        }
        if (packet.e_o_s != 0) {
          eos = true;
          final_granule = packet.granulepos;
        }
      }
      ++packet_index;
    }
  }
  CHECK(eos);
  CHECK(input_rate == rate);
  CHECK(pre_skip > 0);
  const double expected_frames = static_cast<double>(frames) * 48000.0 / rate;
  CHECK_NEAR(static_cast<double>(final_granule - pre_skip), expected_frames, 64.0);
  CHECK(static_cast<ogg_int64_t>(decoded.size()) >= final_granule);
  if (decoded.size() > 48000 && pre_skip > 0) {
    double energy = 0.0;
    const std::size_t begin = static_cast<std::size_t>(pre_skip) + 24000;
    for (std::size_t i = begin; i < begin + 48000 && i < decoded.size(); ++i) {
      energy += static_cast<double>(decoded[i]) * decoded[i];
    }
    const double rms = std::sqrt(energy / 48000.0);
    CHECK_NEAR(rms, 0.5 / std::sqrt(2.0), 0.03);
  }
  if (decoder != nullptr) {
    opus_decoder_destroy(decoder);
  }
  if (stream_ready) {
    ogg_stream_clear(&stream);
  }
  ogg_sync_clear(&sync);
  std::remove(wav.c_str());
  std::remove(opus_path.c_str());
}

void testExportErrors() {
  const std::string wav = tempPath("revoice_export_err.wav");
  writePcmWav(wav, 48000, 1, 16, syntheticPcm(48000, 1, 480, 32767.0));
  const std::string missing = tempPath("revoice_export_missing.wav");
  const std::string target = tempPath("revoice_export_err.flac");
  CHECK(rv_export_audio(nullptr, target.c_str(), RV_EXPORT_FLAC, 16) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_export_audio(wav.c_str(), wav.c_str(), RV_EXPORT_WAV_S24, 0) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_export_audio(missing.c_str(), target.c_str(), RV_EXPORT_FLAC, 16) == RV_ERROR_FILE_READ);
  CHECK(rv_export_audio(wav.c_str(), target.c_str(), 99, 0) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_export_audio(wav.c_str(), target.c_str(), RV_EXPORT_FLAC, 20) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_export_audio(wav.c_str(), target.c_str(), RV_EXPORT_OPUS, 4) == RV_ERROR_INVALID_ARGUMENT);
  const std::string bad_dir = tempPath("revoice_no_such_dir/out.opus");
  CHECK(rv_export_audio(wav.c_str(), bad_dir.c_str(), RV_EXPORT_OPUS, 64) == RV_ERROR_FILE_OPEN);
  CHECK(readFile(target).empty());
  std::remove(wav.c_str());
}

struct WavData {
  uint16_t tag = 0;
  uint16_t channels = 0;
  uint16_t bits = 0;
  uint32_t rate = 0;
  std::vector<double> samples;
};

bool readWav(const std::string& path, WavData& out) {
  const std::vector<uint8_t> b = readFile(path);
  if (b.size() < 12 || std::memcmp(b.data(), "RIFF", 4) != 0 || std::memcmp(b.data() + 8, "WAVE", 4) != 0) {
    return false;
  }
  std::size_t offset = 12;
  bool have_fmt = false;
  while (offset + 8 <= b.size()) {
    const uint32_t size = u32At(b, offset + 4);
    const std::size_t body = offset + 8;
    if (std::memcmp(b.data() + offset, "fmt ", 4) == 0 && body + 16 <= b.size()) {
      out.tag = static_cast<uint16_t>(b[body] | (b[body + 1] << 8));
      out.channels = static_cast<uint16_t>(b[body + 2] | (b[body + 3] << 8));
      out.rate = u32At(b, body + 4);
      out.bits = static_cast<uint16_t>(b[body + 14] | (b[body + 15] << 8));
      have_fmt = true;
    } else if (std::memcmp(b.data() + offset, "data", 4) == 0 && have_fmt) {
      const std::size_t end = std::min<std::size_t>(b.size(), body + size);
      const std::size_t step = out.bits / 8u;
      for (std::size_t i = body; i + step <= end; i += step) {
        if (out.tag == 3 && out.bits == 32) {
          float v = 0.0f;
          std::memcpy(&v, b.data() + i, 4);
          out.samples.push_back(v);
        } else if (out.bits == 16) {
          out.samples.push_back(static_cast<int16_t>(b[i] | (b[i + 1] << 8)));
        } else if (out.bits == 24) {
          int32_t v = static_cast<int32_t>(b[i] | (b[i + 1] << 8) | (b[i + 2] << 16));
          if ((v & 0x800000) != 0) {
            v -= 0x1000000;
          }
          out.samples.push_back(v);
        }
      }
      return true;
    }
    offset = body + size + (size & 1u);
  }
  return false;
}

void testRecordingCompressedFormats() {
  struct Case {
    int32_t format;
    int32_t option;
    uint32_t rate;
    uint32_t channels;
    int32_t container;
    const char* name;
  };
  const Case cases[] = {
      {RV_FORMAT_FLAC, 16, 44100, 1, RV_CONTAINER_FLAC, "revoice_rec16.flac"},
      {RV_FORMAT_FLAC, 24, 48000, 2, RV_CONTAINER_FLAC, "revoice_rec24.flac"},
      {RV_FORMAT_OPUS, 32, 44100, 1, RV_CONTAINER_OPUS, "revoice_rec32.opus"},
      {RV_FORMAT_OPUS, 96, 48000, 2, RV_CONTAINER_OPUS, "revoice_rec96.opus"},
  };
  for (const Case& c : cases) {
    rv_engine* engine = rv_engine_create(RV_ENGINE_FLAG_NULL_BACKEND);
    CHECK(engine != nullptr);
    if (engine == nullptr) {
      continue;
    }
    CHECK(rv_engine_start(engine, RV_DEFAULT_DEVICE, c.rate, c.channels) == RV_OK);
    const std::string path = tempPath(c.name);
    CHECK(rv_engine_start_recording(engine, path.c_str(), c.format, c.option) == RV_OK);
    sleepMs(500);
    CHECK(rv_engine_stop_recording(engine) == RV_OK);
    const rv_snapshot s = snapshot(engine);
    CHECK(s.last_error == RV_OK);
    CHECK(s.dropped_frames == 0u);
    const uint64_t recorded = s.recorded_frames;
    CHECK(recorded > c.rate / 4u);
    rv_audio_info info{};
    CHECK(rv_audio_get_info(path.c_str(), &info) == RV_OK);
    CHECK(info.container == c.container);
    CHECK(info.channels == c.channels);
    const double expected = c.format == RV_FORMAT_OPUS ? static_cast<double>(recorded) * 48000.0 / c.rate
                                                       : static_cast<double>(recorded);
    CHECK(info.sample_rate == (c.format == RV_FORMAT_OPUS ? 48000u : c.rate));
    CHECK_NEAR(static_cast<double>(info.length_frames), expected, c.format == RV_FORMAT_OPUS ? 2.0 : 0.0);
    if (c.format == RV_FORMAT_FLAC) {
      FlacCapture capture;
      CHECK(decodeFlac(path, capture));
      CHECK(capture.bits == static_cast<uint32_t>(c.option));
      CHECK(capture.samples.size() == recorded * c.channels);
    }
    const std::size_t bytes = readFile(path).size();
    CHECK(bytes > 0u && bytes < recorded * c.channels * 2u);
    CHECK(rv_engine_player_open(engine, path.c_str()) == RV_OK);
    rv_player_status p = playerStatus(engine);
    CHECK(p.length_frames == info.length_frames);
    CHECK(p.sample_rate == info.sample_rate);
    CHECK(rv_engine_player_seek(engine, info.length_frames / 2) == RV_OK);
    CHECK(rv_engine_player_play(engine) == RV_OK);
    sleepMs(500);
    p = playerStatus(engine);
    CHECK(p.state == RV_PLAYER_FINISHED);
    CHECK(p.position_frames == info.length_frames);
    CHECK(rv_engine_player_close(engine) == RV_OK);
    CHECK(rv_engine_stop(engine) == RV_OK);
    rv_engine_destroy(engine);
    std::remove(path.c_str());
  }
}

void testAudioInfoAndPeaks() {
  const uint32_t rate = 44100;
  const uint32_t frames = rate;
  std::vector<int32_t> source;
  for (uint32_t i = 0; i < frames; ++i) {
    const double amplitude = i < frames / 2 ? 0.25 : 0.75;
    const int32_t v = static_cast<int32_t>(std::lround(amplitude * 32767.0 * std::sin(2.0 * 3.14159265358979 * 300.0 * i / rate)));
    source.push_back(v);
    source.push_back(-v / 2);
  }
  const std::string wav = tempPath("revoice_info.wav");
  const std::string flac = tempPath("revoice_info.flac");
  const std::string opus = tempPath("revoice_info.opus");
  writePcmWav(wav, rate, 2, 16, source);
  CHECK(rv_export_audio(wav.c_str(), flac.c_str(), RV_FORMAT_FLAC, 16) == RV_OK);
  CHECK(rv_export_audio(wav.c_str(), opus.c_str(), RV_FORMAT_OPUS, 64) == RV_OK);
  struct Case {
    const std::string* path;
    int32_t container;
    uint32_t rate;
    uint64_t length;
  };
  const Case cases[] = {
      {&wav, RV_CONTAINER_WAV, rate, frames},
      {&flac, RV_CONTAINER_FLAC, rate, frames},
      {&opus, RV_CONTAINER_OPUS, 48000, static_cast<uint64_t>(frames) * 48000u / rate},
  };
  for (const Case& c : cases) {
    rv_audio_info info{};
    CHECK(rv_audio_get_info(c.path->c_str(), &info) == RV_OK);
    CHECK(info.container == c.container);
    CHECK(info.channels == 2u);
    CHECK(info.sample_rate == c.rate);
    CHECK_NEAR(static_cast<double>(info.length_frames), static_cast<double>(c.length), 1.0);
    const int32_t buckets = 20;
    float low[buckets];
    float high[buckets];
    CHECK(rv_audio_get_peaks(c.path->c_str(), buckets, low, high) == RV_OK);
    for (int32_t b = 1; b < buckets - 1; ++b) {
      const double expected = b < buckets / 2 ? 0.25 : 0.75;
      if (b == buckets / 2 - 1 || b == buckets / 2) {
        continue;
      }
      CHECK_NEAR(high[b], expected, 0.03);
      CHECK_NEAR(low[b], -expected, 0.03);
    }
  }
  rv_audio_info info{};
  float low[4];
  float high[4];
  CHECK(rv_audio_get_info(nullptr, &info) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_audio_get_info(wav.c_str(), nullptr) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_audio_get_info(tempPath("revoice_missing_info.wav").c_str(), &info) == RV_ERROR_FILE_READ);
  CHECK(rv_audio_get_peaks(wav.c_str(), 0, low, high) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_audio_get_peaks(wav.c_str(), 4, nullptr, high) == RV_ERROR_INVALID_ARGUMENT);
  const std::string junk = tempPath("revoice_junk.opus");
  {
    std::ofstream file(junk, std::ios::binary);
    file << "OggS this is not a real ogg opus stream";
  }
  CHECK(rv_audio_get_info(junk.c_str(), &info) == RV_ERROR_FILE_READ);
  std::remove(junk.c_str());
  std::remove(wav.c_str());
  std::remove(flac.c_str());
  std::remove(opus.c_str());
}

void testTrimWavExact() {
  const uint32_t rate = 48000;
  const uint16_t channels = 2;
  const std::vector<int32_t> source = syntheticPcm(rate, channels, rate * 2, 32767.0);
  const std::string wav = tempPath("revoice_trim_src.wav");
  const std::string out = tempPath("revoice_trim_out.wav");
  writePcmWav(wav, rate, channels, 16, source);
  const uint64_t start = 12345;
  const uint64_t end = 60000;
  CHECK(rv_trim_audio(wav.c_str(), out.c_str(), start, end, RV_FORMAT_WAV_S16, 0) == RV_OK);
  WavData data;
  CHECK(readWav(out, data));
  CHECK(data.channels == channels);
  CHECK(data.rate == rate);
  CHECK(data.bits == 16);
  const uint64_t span = end - start;
  CHECK(data.samples.size() == span * channels);
  const uint64_t fade = 144;
  if (data.samples.size() == span * channels) {
    int mismatches = 0;
    for (uint64_t f = fade; f + fade < span; ++f) {
      for (uint16_t c = 0; c < channels; ++c) {
        if (data.samples[f * channels + c] != source[(start + f) * channels + c]) {
          ++mismatches;
        }
      }
    }
    CHECK(mismatches == 0);
    CHECK(data.samples[0] == 0.0);
    CHECK(data.samples[(span - 1) * channels] == 0.0);
    CHECK(std::fabs(data.samples[(fade / 2) * channels]) <= std::fabs(source[(start + fade / 2) * channels]) * 0.5 + 1.0);
  }
  CHECK(rv_trim_audio(wav.c_str(), out.c_str(), rate * 2 - 100, rate * 10, RV_FORMAT_WAV_S16, 0) == RV_OK);
  WavData tail;
  CHECK(readWav(out, tail));
  CHECK(tail.samples.size() == 100u * channels);
  const std::string flac = tempPath("revoice_trim_out.flac");
  CHECK(rv_trim_audio(wav.c_str(), flac.c_str(), start, end, RV_FORMAT_FLAC, 16) == RV_OK);
  FlacCapture capture;
  CHECK(decodeFlac(flac, capture));
  CHECK(capture.samples.size() == span * channels);
  if (capture.samples.size() == data.samples.size()) {
    bool same = true;
    for (std::size_t i = 0; i < data.samples.size(); ++i) {
      same = same && capture.samples[i] == static_cast<int32_t>(data.samples[i]);
    }
    CHECK(same);
  }
  CHECK(rv_trim_audio(wav.c_str(), out.c_str(), 500, 500, RV_FORMAT_WAV_S16, 0) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_trim_audio(wav.c_str(), out.c_str(), rate * 3, rate * 4, RV_FORMAT_WAV_S16, 0) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_trim_audio(wav.c_str(), wav.c_str(), 0, 100, RV_FORMAT_WAV_S16, 0) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_trim_audio(wav.c_str(), out.c_str(), 0, 100, RV_FORMAT_OPUS, 1000) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_trim_audio(nullptr, out.c_str(), 0, 100, RV_FORMAT_WAV_S16, 0) == RV_ERROR_INVALID_ARGUMENT);
  std::remove(wav.c_str());
  std::remove(out.c_str());
  std::remove(flac.c_str());
}

void testTrimOpusSeekAccuracy() {
  const uint32_t rate = 48000;
  const uint32_t frames = rate * 3;
  std::vector<int32_t> source;
  for (uint32_t i = 0; i < frames; ++i) {
    const double t = static_cast<double>(i) / rate;
    const double v = 0.4 * std::sin(2.0 * 3.14159265358979 * (200.0 * t + 150.0 * t * t)) * (0.6 + 0.4 * std::sin(7.0 * t));
    source.push_back(static_cast<int32_t>(std::lround(v * 32767.0)));
  }
  const std::string wav = tempPath("revoice_seek_src.wav");
  const std::string opus = tempPath("revoice_seek.opus");
  const std::string full = tempPath("revoice_seek_full.wav");
  const std::string part = tempPath("revoice_seek_part.wav");
  const std::string part_opus = tempPath("revoice_seek_part.opus");
  writePcmWav(wav, rate, 1, 16, source);
  CHECK(rv_export_audio(wav.c_str(), opus.c_str(), RV_FORMAT_OPUS, 64) == RV_OK);
  CHECK(rv_export_audio(opus.c_str(), full.c_str(), RV_FORMAT_WAV_F32, 0) == RV_OK);
  WavData whole;
  CHECK(readWav(full, whole));
  CHECK(whole.samples.size() == frames);
  double lag_error = 0.0;
  double lag_energy = 0.0;
  for (std::size_t i = 2000; i + 2000 < whole.samples.size() && i < source.size(); ++i) {
    const double diff = whole.samples[i] - source[i] / 32768.0;
    lag_error += diff * diff;
    lag_energy += (source[i] / 32768.0) * (source[i] / 32768.0);
  }
  CHECK(lag_energy > 0.0 && 10.0 * std::log10(lag_energy / std::max(lag_error, 1e-12)) > 10.0);
  const uint64_t starts[] = {1, 960, 4321, 50000, 96000, 120001};
  for (uint64_t start : starts) {
    const uint64_t end = std::min<uint64_t>(frames, start + 9000);
    CHECK(rv_trim_audio(opus.c_str(), part.c_str(), start, end, RV_FORMAT_WAV_F32, 0) == RV_OK);
    WavData cut;
    CHECK(readWav(part, cut));
    CHECK(cut.samples.size() == end - start);
    double worst = 0.0;
    for (std::size_t f = 200; f + 200 < cut.samples.size(); ++f) {
      worst = std::max(worst, std::fabs(cut.samples[f] - whole.samples[start + f]));
    }
    CHECK(worst < 0.02);
  }
  CHECK(rv_trim_audio(opus.c_str(), part_opus.c_str(), 24000, 72000, RV_FORMAT_OPUS, 48) == RV_OK);
  rv_audio_info info{};
  CHECK(rv_audio_get_info(part_opus.c_str(), &info) == RV_OK);
  CHECK_NEAR(static_cast<double>(info.length_frames), 48000.0, 1.0);
  std::remove(wav.c_str());
  std::remove(opus.c_str());
  std::remove(full.c_str());
  std::remove(part.c_str());
  std::remove(part_opus.c_str());
}

rv_transcriber_status transcriberStatus(rv_engine* engine) {
  rv_transcriber_status s{};
  rv_engine_transcriber_get_status(engine, &s);
  return s;
}

bool waitFor(rv_engine* engine, int timeout_ms, bool (*done)(const rv_transcriber_status&)) {
  for (int waited = 0; waited < timeout_ms; waited += 20) {
    if (done(transcriberStatus(engine))) {
      return true;
    }
    sleepMs(20);
  }
  return done(transcriberStatus(engine));
}

void testTranscriptionApi() {
  rv_engine* engine = rv_engine_create(RV_ENGINE_FLAG_NULL_BACKEND);
  CHECK(engine != nullptr);
  if (engine == nullptr) {
    return;
  }
  rv_transcriber_status s = transcriberStatus(engine);
  CHECK(s.model_state == RV_MODEL_NONE);
  CHECK(s.session_active == 0);
  CHECK(rv_engine_transcriber_get_status(engine, nullptr) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_engine_transcriber_get_status(nullptr, &s) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_engine_transcriber_set_live(engine, 1, "auto") == RV_OK);
  CHECK(rv_engine_transcriber_set_live(engine, 1, nullptr) == RV_OK);
  CHECK(rv_engine_transcriber_set_live(engine, 1, "this-is-not-a-language") == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_engine_transcribe_file(engine, tempPath("revoice_none.wav").c_str(), "auto") == RV_ERROR_INVALID_STATE);
  rv_transcript_segment segment{};
  char text[64];
  CHECK(rv_engine_transcriber_get_segment(engine, 0, &segment, text, sizeof(text)) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_engine_transcriber_get_segment(engine, 0, nullptr, text, sizeof(text)) == RV_ERROR_INVALID_ARGUMENT);
  CHECK(rv_engine_transcriber_cancel(engine) == RV_OK);
  CHECK(rv_engine_transcriber_unload_model(engine) == RV_OK);

  CHECK(rv_engine_start(engine, RV_DEFAULT_DEVICE, 48000, 1) == RV_OK);
  const std::string path = tempPath("revoice_live_without_model.wav");
  CHECK(rv_engine_start_recording(engine, path.c_str(), RV_FORMAT_WAV_S16, 0) == RV_OK);
  sleepMs(100);
  CHECK(transcriberStatus(engine).live == 0);
  CHECK(rv_engine_stop_recording(engine) == RV_OK);
  std::remove(path.c_str());

  if (rv_transcriber_available() == 0) {
    CHECK(rv_engine_transcriber_load_model(engine, "model.bin", 0) == RV_ERROR_UNSUPPORTED);
    rv_engine_destroy(engine);
    return;
  }
  CHECK(rv_engine_transcriber_load_model(engine, tempPath("revoice_missing_model.bin").c_str(), 0) == RV_OK);
  CHECK(waitFor(engine, 5000, [](const rv_transcriber_status& st) { return st.model_state != RV_MODEL_LOADING; }));
  s = transcriberStatus(engine);
  CHECK(s.model_state == RV_MODEL_FAILED);
  CHECK(s.model_error == RV_ERROR_FILE_OPEN);
  const std::string junk = tempPath("revoice_junk_model.bin");
  {
    std::ofstream file(junk, std::ios::binary);
    file << "not a whisper model at all";
  }
  CHECK(rv_engine_transcriber_load_model(engine, junk.c_str(), 0) == RV_OK);
  CHECK(waitFor(engine, 5000, [](const rv_transcriber_status& st) { return st.model_state != RV_MODEL_LOADING; }));
  s = transcriberStatus(engine);
  CHECK(s.model_state == RV_MODEL_FAILED);
  CHECK(s.model_error == RV_ERROR_FILE_READ);
  std::remove(junk.c_str());
  rv_engine_destroy(engine);
}

#if defined(REVOICE_WHISPER_TEST_MODEL)
void testTranscriptionWithWhisper() {
  if (rv_transcriber_available() == 0) {
    return;
  }
  rv_engine* engine = rv_engine_create(RV_ENGINE_FLAG_NULL_BACKEND);
  CHECK(engine != nullptr);
  if (engine == nullptr) {
    return;
  }
  CHECK(rv_engine_transcriber_load_model(engine, REVOICE_WHISPER_TEST_MODEL, 2) == RV_OK);
  CHECK(rv_engine_transcriber_load_model(engine, REVOICE_WHISPER_TEST_MODEL, 2) == RV_ERROR_INVALID_STATE ||
        transcriberStatus(engine).model_state != RV_MODEL_LOADING);
  CHECK(waitFor(engine, 20000, [](const rv_transcriber_status& st) { return st.model_state != RV_MODEL_LOADING; }));
  rv_transcriber_status s = transcriberStatus(engine);
  CHECK(s.model_state == RV_MODEL_READY);
  CHECK(s.model_error == RV_OK);
  CHECK(rv_engine_transcriber_set_live(engine, 1, "en") == RV_OK);

  const uint32_t rate = 44100;
  std::vector<int32_t> source;
  for (uint32_t i = 0; i < rate * 4; ++i) {
    const double t = static_cast<double>(i) / rate;
    const double envelope = (t > 0.3 && t < 1.6) || (t > 2.4 && t < 3.6) ? 0.4 : 0.0;
    source.push_back(static_cast<int32_t>(std::lround(envelope * 32767.0 * std::sin(2.0 * 3.14159265358979 * (180.0 + 60.0 * t) * t))));
  }
  const std::string wav = tempPath("revoice_transcribe.wav");
  writePcmWav(wav, rate, 1, 16, source);
  CHECK(rv_engine_transcribe_file(engine, wav.c_str(), "en") == RV_OK);
  CHECK(rv_engine_transcribe_file(engine, wav.c_str(), "en") == RV_ERROR_INVALID_STATE);
  CHECK(rv_engine_transcriber_unload_model(engine) == RV_ERROR_INVALID_STATE);
  CHECK(waitFor(engine, 120000, [](const rv_transcriber_status& st) { return st.session_active == 0; }));
  s = transcriberStatus(engine);
  CHECK(s.last_error == RV_OK);
  CHECK(s.processed_ms >= 3900u);
  CHECK(s.pending_ms == 0u);
  for (int32_t i = 0; i < s.segment_count; ++i) {
    rv_transcript_segment segment{};
    char text[512];
    CHECK(rv_engine_transcriber_get_segment(engine, i, &segment, text, sizeof(text)) == RV_OK);
    CHECK(segment.start_ms >= 0 && segment.end_ms >= segment.start_ms && segment.end_ms <= 4100);
    CHECK(segment.text_length >= 0);
    CHECK(std::strlen(text) <= static_cast<std::size_t>(segment.text_length));
  }

  CHECK(rv_engine_transcribe_file(engine, wav.c_str(), "auto") == RV_OK);
  sleepMs(30);
  CHECK(rv_engine_transcriber_cancel(engine) == RV_OK);
  CHECK(waitFor(engine, 20000, [](const rv_transcriber_status& st) { return st.session_active == 0; }));
  CHECK(transcriberStatus(engine).last_error == RV_OK);

  CHECK(rv_engine_start(engine, RV_DEFAULT_DEVICE, 48000, 2) == RV_OK);
  const std::string live = tempPath("revoice_live.opus");
  CHECK(rv_engine_start_recording(engine, live.c_str(), RV_FORMAT_OPUS, 32) == RV_OK);
  s = transcriberStatus(engine);
  CHECK(s.live == 1);
  CHECK(s.session_active == 1);
  CHECK(s.input_open == 1);
  CHECK(rv_engine_transcribe_file(engine, wav.c_str(), "en") == RV_ERROR_INVALID_STATE);
  CHECK(rv_engine_transcriber_load_model(engine, REVOICE_WHISPER_TEST_MODEL, 2) == RV_ERROR_INVALID_STATE);
  sleepMs(600);
  CHECK(rv_engine_stop_recording(engine) == RV_OK);
  CHECK(transcriberStatus(engine).live == 0);
  CHECK(waitFor(engine, 20000, [](const rv_transcriber_status& st) { return st.session_active == 0; }));
  s = transcriberStatus(engine);
  CHECK(s.segment_count == 0);
  CHECK(s.processed_ms >= 500u);
  CHECK(s.last_error == RV_OK);

  CHECK(rv_engine_start_recording(engine, live.c_str(), RV_FORMAT_WAV_S16, 0) == RV_OK);
  sleepMs(200);
  rv_engine_destroy(engine);
  std::remove(wav.c_str());
  std::remove(live.c_str());
}
#endif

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
      {"monitor and platform device", testMonitorAndPlatformDevice},
      {"recording lifecycle 48 kHz", [] { testRecordingLifecycle(48000); }},
      {"recording lifecycle 44.1 kHz", [] { testRecordingLifecycle(44100); }},
      {"destroy while recording finalizes file", testStopWhileRecordingFinalizesFile},
      {"offline processing", testOfflineProcessing},
      {"player errors", testPlayerErrors},
      {"export flac lossless", testExportFlacLossless},
      {"export wav formats", testExportWavFormats},
      {"export opus", testExportOpus},
      {"export errors", testExportErrors},
      {"recording flac and opus", testRecordingCompressedFormats},
      {"audio info and peaks", testAudioInfoAndPeaks},
      {"trim wav exact", testTrimWavExact},
      {"trim opus seek accuracy", testTrimOpusSeekAccuracy},
      {"transcription api", testTranscriptionApi},
#if defined(REVOICE_WHISPER_TEST_MODEL)
      {"transcription with whisper", testTranscriptionWithWhisper},
#endif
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
