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
      {"export flac lossless", testExportFlacLossless},
      {"export wav formats", testExportWavFormats},
      {"export opus", testExportOpus},
      {"export errors", testExportErrors},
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
