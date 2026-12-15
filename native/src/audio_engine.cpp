#include "audio_engine.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstring>
#include <memory>
#include <new>
#include <string>
#include <thread>
#include <vector>

#include "audio_export.h"
#include "audio_player.h"
#include "dsp_chain.h"
#include "miniaudio.h"
#include "spsc_ring_buffer.h"
#include "wav_writer.h"

namespace {

constexpr uint32_t kMaxBlockFrames = 1024;
constexpr std::size_t kWaveformCapacity = 4096;
constexpr uint32_t kRecordBufferSeconds = 4;
constexpr uint32_t kWriterChunkMs = 50;
constexpr uint32_t kPeriodMs = 10;
constexpr uint32_t kMinSampleRate = 8000;
constexpr uint32_t kMaxSampleRate = 192000;
constexpr auto kWriterIdleSleep = std::chrono::milliseconds(5);
constexpr auto kCallbackWaitTimeout = std::chrono::milliseconds(500);

struct DeviceEntry {
  ma_device_id id;
  std::string name;
  bool is_default;
};

}

struct rv_engine {
  ~rv_engine();

  ma_context context{};
  bool context_ready = false;
  ma_device device{};
  bool device_ready = false;
  std::vector<DeviceEntry> devices;

  revoice::dsp::ParameterBank params;
  revoice::dsp::DspChain chain;
  std::unique_ptr<revoice::dsp::DspChain> offline_chain;

  uint32_t sample_rate = 0;
  uint32_t channels = 0;
  std::vector<float> process_buffer;

  revoice::SpscRingBuffer<float> record_ring;
  revoice::SpscRingBuffer<float> waveform_ring;
  uint32_t waveform_bucket_frames = 480;
  uint32_t waveform_counter = 0;
  float waveform_peak = 0.0f;

  std::atomic<int32_t> state{RV_STATE_IDLE};
  std::atomic<bool> device_running{false};
  std::atomic<bool> recording_active{false};
  std::atomic<bool> recording_paused{false};
  std::atomic<uint64_t> recorded_frames{0};
  std::atomic<uint64_t> dropped_frames{0};
  std::atomic<uint64_t> callback_count{0};
  std::atomic<int32_t> last_error{RV_OK};

  revoice::WavWriter wav;
  std::vector<float> writer_chunk;
  std::thread writer_thread;
  std::atomic<bool> writer_stop{false};

  std::unique_ptr<revoice::AudioPlayer> player;
};

namespace {

int32_t copyUtf8(const std::string& text, char* buffer, int32_t buffer_size) {
  if (buffer == nullptr || buffer_size <= 0) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  std::size_t n = std::min(text.size(), static_cast<std::size_t>(buffer_size) - 1u);
  while (n > 0 && n < text.size() && (static_cast<unsigned char>(text[n]) & 0xC0u) == 0x80u) {
    --n;
  }
  std::memcpy(buffer, text.data(), n);
  buffer[n] = '\0';
  return static_cast<int32_t>(n);
}

int32_t refreshDevices(rv_engine& e) {
  ma_device_info* playback = nullptr;
  ma_uint32 playback_count = 0;
  ma_device_info* capture = nullptr;
  ma_uint32 capture_count = 0;
  if (ma_context_get_devices(&e.context, &playback, &playback_count, &capture, &capture_count) != MA_SUCCESS) {
    e.devices.clear();
    return RV_ERROR_BACKEND;
  }
  std::vector<DeviceEntry> list;
  list.reserve(capture_count);
  for (ma_uint32 i = 0; i < capture_count; ++i) {
    list.push_back(DeviceEntry{capture[i].id, std::string(capture[i].name), capture[i].isDefault != 0});
  }
  e.devices = std::move(list);
  return static_cast<int32_t>(e.devices.size());
}

void pushWaveform(rv_engine& e, const float* block, uint32_t frames) {
  const uint32_t ch = e.channels;
  for (uint32_t f = 0; f < frames; ++f) {
    const float* frame = block + static_cast<std::size_t>(f) * ch;
    for (uint32_t c = 0; c < ch; ++c) {
      e.waveform_peak = std::max(e.waveform_peak, std::fabs(frame[c]));
    }
    if (++e.waveform_counter >= e.waveform_bucket_frames) {
      e.waveform_ring.write(&e.waveform_peak, 1);
      e.waveform_peak = 0.0f;
      e.waveform_counter = 0;
    }
  }
}

void pushRecording(rv_engine& e, const float* block, uint32_t frames) {
  const uint32_t ch = e.channels;
  const std::size_t writable = e.record_ring.availableToWrite() / ch;
  const std::size_t accepted = std::min<std::size_t>(frames, writable);
  if (accepted > 0) {
    e.record_ring.write(block, accepted * ch);
    e.recorded_frames.fetch_add(accepted, std::memory_order_relaxed);
  }
  if (accepted < frames) {
    e.dropped_frames.fetch_add(frames - accepted, std::memory_order_relaxed);
  }
}

void onData(ma_device* device, void* output, const void* input, ma_uint32 frame_count) {
  (void)output;
  auto* e = static_cast<rv_engine*>(device->pUserData);
  if (e == nullptr) {
    return;
  }
  const bool recording = e->recording_active.load(std::memory_order_acquire) &&
                         !e->recording_paused.load(std::memory_order_acquire);
  if (input != nullptr && e->channels > 0) {
    const float* in = static_cast<const float*>(input);
    const uint32_t ch = e->channels;
    float* block = e->process_buffer.data();
    uint32_t offset = 0;
    while (offset < frame_count) {
      const uint32_t n = std::min<uint32_t>(kMaxBlockFrames, frame_count - offset);
      std::memcpy(block, in + static_cast<std::size_t>(offset) * ch, sizeof(float) * n * ch);
      e->chain.process(block, static_cast<int>(n), e->params);
      pushWaveform(*e, block, n);
      if (recording) {
        pushRecording(*e, block, n);
      }
      offset += n;
    }
  }
  e->callback_count.fetch_add(1, std::memory_order_release);
}

void onNotification(const ma_device_notification* notification) {
  if (notification == nullptr || notification->pDevice == nullptr) {
    return;
  }
  auto* e = static_cast<rv_engine*>(notification->pDevice->pUserData);
  if (e == nullptr) {
    return;
  }
  switch (notification->type) {
    case ma_device_notification_type_started:
      e->device_running.store(true, std::memory_order_release);
      break;
    case ma_device_notification_type_stopped:
      e->device_running.store(false, std::memory_order_release);
      break;
    default:
      break;
  }
}

void waitForCallbackBoundary(rv_engine& e) {
  const uint64_t start = e.callback_count.load(std::memory_order_acquire);
  const auto deadline = std::chrono::steady_clock::now() + kCallbackWaitTimeout;
  while (e.device_running.load(std::memory_order_acquire) &&
         e.callback_count.load(std::memory_order_acquire) == start && std::chrono::steady_clock::now() < deadline) {
    std::this_thread::sleep_for(std::chrono::milliseconds(1));
  }
}

void drainUntilStopped(rv_engine& e) {
  for (;;) {
    const bool stopping = e.writer_stop.load(std::memory_order_acquire);
    const std::size_t discarded = e.record_ring.discard(e.record_ring.availableToRead());
    if (discarded == 0) {
      if (stopping) {
        return;
      }
      std::this_thread::sleep_for(kWriterIdleSleep);
    }
  }
}

void writerLoopImpl(rv_engine& e) {
  const uint32_t ch = e.channels;
  const uint64_t header_interval = e.sample_rate;
  uint64_t since_header = 0;
  bool failed = false;
  for (;;) {
    const bool stopping = e.writer_stop.load(std::memory_order_acquire);
    const std::size_t got = e.record_ring.read(e.writer_chunk.data(), e.writer_chunk.size());
    if (got > 0) {
      if (!failed) {
        const std::size_t frames = got / ch;
        if (e.wav.write(e.writer_chunk.data(), frames)) {
          since_header += frames;
          if (since_header >= header_interval) {
            since_header = 0;
            if (!e.wav.updateHeader()) {
              failed = true;
              e.last_error.store(RV_ERROR_FILE_WRITE, std::memory_order_release);
            }
          }
        } else {
          failed = true;
          e.last_error.store(e.wav.limitReached() ? RV_ERROR_FILE_LIMIT : RV_ERROR_FILE_WRITE,
                             std::memory_order_release);
        }
      }
      continue;
    }
    if (stopping) {
      return;
    }
    std::this_thread::sleep_for(kWriterIdleSleep);
  }
}

void writerLoop(rv_engine* e) noexcept {
  try {
    writerLoopImpl(*e);
  } catch (...) {
    e->last_error.store(RV_ERROR_UNKNOWN, std::memory_order_release);
    drainUntilStopped(*e);
  }
}

int32_t stopRecordingInternal(rv_engine& e) {
  e.recording_active.store(false, std::memory_order_release);
  waitForCallbackBoundary(e);
  e.writer_stop.store(true, std::memory_order_release);
  if (e.writer_thread.joinable()) {
    e.writer_thread.join();
  }
  const bool closed = e.wav.close();
  e.writer_stop.store(false, std::memory_order_relaxed);
  e.recording_paused.store(false, std::memory_order_relaxed);
  e.state.store(e.device_ready ? RV_STATE_MONITORING : RV_STATE_IDLE, std::memory_order_release);
  return closed ? RV_OK : RV_ERROR_FILE_WRITE;
}

int32_t stopEngineInternal(rv_engine& e) {
  int32_t result = RV_OK;
  const int32_t state = e.state.load(std::memory_order_acquire);
  if (state == RV_STATE_RECORDING || state == RV_STATE_PAUSED) {
    result = stopRecordingInternal(e);
  }
  if (e.device_ready) {
    ma_device_uninit(&e.device);
    e.device_ready = false;
  }
  e.device_running.store(false, std::memory_order_release);
  e.chain.reset();
  e.state.store(RV_STATE_IDLE, std::memory_order_release);
  return result;
}

}

rv_engine::~rv_engine() {
  try {
    player.reset();
    stopEngineInternal(*this);
  } catch (...) {
  }
  if (context_ready) {
    ma_context_uninit(&context);
    context_ready = false;
  }
}

extern "C" {

int32_t rv_abi_version(void) {
  return RV_ABI_VERSION;
}

int32_t rv_param_info(int32_t param_id, float* min_value, float* max_value, float* default_value) {
  const revoice::dsp::ParamSpec* spec = revoice::dsp::findParamSpec(param_id);
  if (spec == nullptr) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  if (min_value != nullptr) {
    *min_value = spec->min_value;
  }
  if (max_value != nullptr) {
    *max_value = spec->max_value;
  }
  if (default_value != nullptr) {
    *default_value = spec->default_value;
  }
  return RV_OK;
}

rv_engine* rv_engine_create(uint32_t flags) {
  try {
    auto engine = std::make_unique<rv_engine>();
    ma_context_config config = ma_context_config_init();
    config.pulse.pApplicationName = "Revoice";
    ma_result result = MA_ERROR;
    if ((flags & RV_ENGINE_FLAG_NULL_BACKEND) != 0u) {
      ma_backend backends[] = {ma_backend_null};
      result = ma_context_init(backends, 1, &config, &engine->context);
    } else {
      result = ma_context_init(nullptr, 0, &config, &engine->context);
    }
    if (result != MA_SUCCESS) {
      return nullptr;
    }
    engine->context_ready = true;
    engine->waveform_ring.allocate(kWaveformCapacity);
    engine->process_buffer.assign(static_cast<std::size_t>(kMaxBlockFrames) * RV_MAX_CHANNELS, 0.0f);
    refreshDevices(*engine);
    return engine.release();
  } catch (...) {
    return nullptr;
  }
}

void rv_engine_destroy(rv_engine* engine) {
  delete engine;
}

int32_t rv_engine_backend_name(rv_engine* engine, char* buffer, int32_t buffer_size) {
  if (engine == nullptr || !engine->context_ready) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  try {
    const char* name = ma_get_backend_name(engine->context.backend);
    return copyUtf8(name != nullptr ? std::string(name) : std::string(), buffer, buffer_size);
  } catch (...) {
    return RV_ERROR_UNKNOWN;
  }
}

int32_t rv_engine_refresh_devices(rv_engine* engine) {
  if (engine == nullptr) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  try {
    return refreshDevices(*engine);
  } catch (const std::bad_alloc&) {
    return RV_ERROR_OUT_OF_MEMORY;
  } catch (...) {
    return RV_ERROR_UNKNOWN;
  }
}

int32_t rv_engine_device_name(rv_engine* engine, int32_t index, char* buffer, int32_t buffer_size) {
  if (engine == nullptr || index < 0 || index >= static_cast<int32_t>(engine->devices.size())) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  return copyUtf8(engine->devices[static_cast<std::size_t>(index)].name, buffer, buffer_size);
}

int32_t rv_engine_device_is_default(rv_engine* engine, int32_t index) {
  if (engine == nullptr || index < 0 || index >= static_cast<int32_t>(engine->devices.size())) {
    return 0;
  }
  return engine->devices[static_cast<std::size_t>(index)].is_default ? 1 : 0;
}

int32_t rv_engine_start(rv_engine* engine, int32_t device_index, uint32_t sample_rate, uint32_t channels) {
  if (engine == nullptr) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  rv_engine& e = *engine;
  if (e.state.load(std::memory_order_acquire) != RV_STATE_IDLE || e.device_ready) {
    return RV_ERROR_INVALID_STATE;
  }
  if (channels < 1 || channels > RV_MAX_CHANNELS) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  if (sample_rate != 0 && (sample_rate < kMinSampleRate || sample_rate > kMaxSampleRate)) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  if (device_index < RV_DEFAULT_DEVICE || device_index >= static_cast<int32_t>(e.devices.size())) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  try {
    ma_device_config config = ma_device_config_init(ma_device_type_capture);
    config.capture.pDeviceID = device_index >= 0 ? &e.devices[static_cast<std::size_t>(device_index)].id : nullptr;
    config.capture.format = ma_format_f32;
    config.capture.channels = channels;
    config.capture.shareMode = ma_share_mode_shared;
    config.sampleRate = sample_rate;
    config.periodSizeInMilliseconds = kPeriodMs;
    config.performanceProfile = ma_performance_profile_low_latency;
    config.dataCallback = onData;
    config.notificationCallback = onNotification;
    config.pUserData = &e;
    config.wasapi.usage = ma_wasapi_usage_pro_audio;
    config.pulse.pStreamNameCapture = "Revoice";
    config.aaudio.inputPreset = ma_aaudio_input_preset_voice_recognition;
    config.opensl.recordingPreset = ma_opensl_recording_preset_voice_recognition;

    if (ma_device_init(&e.context, &config, &e.device) != MA_SUCCESS) {
      return RV_ERROR_DEVICE;
    }
    e.device_ready = true;
    e.sample_rate = e.device.sampleRate;
    e.channels = std::clamp<uint32_t>(e.device.capture.channels, 1u, RV_MAX_CHANNELS);
    e.process_buffer.assign(static_cast<std::size_t>(kMaxBlockFrames) * e.channels, 0.0f);
    e.record_ring.allocate(static_cast<std::size_t>(e.sample_rate) * kRecordBufferSeconds * e.channels);
    e.waveform_bucket_frames = std::max<uint32_t>(1u, e.sample_rate / RV_WAVEFORM_POINTS_PER_SECOND);
    e.waveform_counter = 0;
    e.waveform_peak = 0.0f;
    e.waveform_ring.discard(e.waveform_ring.availableToRead());
    e.chain.prepare(static_cast<float>(e.sample_rate), static_cast<int>(e.channels), e.params);
    e.recorded_frames.store(0, std::memory_order_relaxed);
    e.dropped_frames.store(0, std::memory_order_relaxed);
    e.last_error.store(RV_OK, std::memory_order_relaxed);

    if (ma_device_start(&e.device) != MA_SUCCESS) {
      ma_device_uninit(&e.device);
      e.device_ready = false;
      return RV_ERROR_DEVICE;
    }
    e.device_running.store(true, std::memory_order_release);
    e.state.store(RV_STATE_MONITORING, std::memory_order_release);
    return RV_OK;
  } catch (const std::bad_alloc&) {
    if (e.device_ready) {
      ma_device_uninit(&e.device);
      e.device_ready = false;
    }
    return RV_ERROR_OUT_OF_MEMORY;
  } catch (...) {
    if (e.device_ready) {
      ma_device_uninit(&e.device);
      e.device_ready = false;
    }
    return RV_ERROR_UNKNOWN;
  }
}

int32_t rv_engine_stop(rv_engine* engine) {
  if (engine == nullptr) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  try {
    return stopEngineInternal(*engine);
  } catch (...) {
    return RV_ERROR_UNKNOWN;
  }
}

int32_t rv_engine_start_recording(rv_engine* engine, const char* path_utf8, int32_t sample_format) {
  if (engine == nullptr || path_utf8 == nullptr || path_utf8[0] == '\0') {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  rv_engine& e = *engine;
  if (e.state.load(std::memory_order_acquire) != RV_STATE_MONITORING) {
    return RV_ERROR_INVALID_STATE;
  }
  if (!e.device_running.load(std::memory_order_acquire)) {
    return RV_ERROR_DEVICE;
  }
  revoice::WavSampleFormat format = revoice::WavSampleFormat::kInt16;
  switch (sample_format) {
    case RV_SAMPLE_FORMAT_S16:
      format = revoice::WavSampleFormat::kInt16;
      break;
    case RV_SAMPLE_FORMAT_S24:
      format = revoice::WavSampleFormat::kInt24;
      break;
    case RV_SAMPLE_FORMAT_F32:
      format = revoice::WavSampleFormat::kFloat32;
      break;
    default:
      return RV_ERROR_INVALID_ARGUMENT;
  }
  try {
    const std::size_t chunk_frames =
        std::max<std::size_t>(256u, static_cast<std::size_t>(e.sample_rate) * kWriterChunkMs / 1000u);
    e.writer_chunk.assign(chunk_frames * e.channels, 0.0f);
    if (!e.wav.open(std::string(path_utf8), e.sample_rate, static_cast<uint16_t>(e.channels), format)) {
      return RV_ERROR_FILE_OPEN;
    }
    e.record_ring.discard(e.record_ring.availableToRead());
    e.recorded_frames.store(0, std::memory_order_relaxed);
    e.dropped_frames.store(0, std::memory_order_relaxed);
    e.last_error.store(RV_OK, std::memory_order_relaxed);
    e.writer_stop.store(false, std::memory_order_relaxed);
    e.recording_paused.store(false, std::memory_order_relaxed);
    e.writer_thread = std::thread(writerLoop, &e);
    e.recording_active.store(true, std::memory_order_release);
    e.state.store(RV_STATE_RECORDING, std::memory_order_release);
    return RV_OK;
  } catch (const std::bad_alloc&) {
    e.wav.close();
    return RV_ERROR_OUT_OF_MEMORY;
  } catch (...) {
    e.wav.close();
    return RV_ERROR_UNKNOWN;
  }
}

int32_t rv_engine_set_recording_paused(rv_engine* engine, int32_t paused) {
  if (engine == nullptr) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  const int32_t state = engine->state.load(std::memory_order_acquire);
  if (state != RV_STATE_RECORDING && state != RV_STATE_PAUSED) {
    return RV_ERROR_INVALID_STATE;
  }
  engine->recording_paused.store(paused != 0, std::memory_order_release);
  engine->state.store(paused != 0 ? RV_STATE_PAUSED : RV_STATE_RECORDING, std::memory_order_release);
  return RV_OK;
}

int32_t rv_engine_stop_recording(rv_engine* engine) {
  if (engine == nullptr) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  const int32_t state = engine->state.load(std::memory_order_acquire);
  if (state != RV_STATE_RECORDING && state != RV_STATE_PAUSED) {
    return RV_ERROR_INVALID_STATE;
  }
  try {
    return stopRecordingInternal(*engine);
  } catch (...) {
    return RV_ERROR_UNKNOWN;
  }
}

int32_t rv_engine_set_param(rv_engine* engine, int32_t param_id, float value) {
  if (engine == nullptr) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  return engine->params.set(param_id, value) ? RV_OK : RV_ERROR_INVALID_ARGUMENT;
}

float rv_engine_get_param(rv_engine* engine, int32_t param_id) {
  if (engine == nullptr) {
    return 0.0f;
  }
  return engine->params.get(param_id);
}

int32_t rv_engine_get_snapshot(rv_engine* engine, rv_snapshot* out_snapshot) {
  if (engine == nullptr || out_snapshot == nullptr) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  const rv_engine& e = *engine;
  const revoice::dsp::MeterSnapshot meters = e.chain.meters();
  rv_snapshot s{};
  s.state = e.state.load(std::memory_order_acquire);
  s.device_running = e.device_running.load(std::memory_order_acquire) ? 1 : 0;
  s.sample_rate = e.device_ready ? e.sample_rate : 0u;
  s.channels = e.device_ready ? e.channels : 0u;
  s.recorded_frames = e.recorded_frames.load(std::memory_order_relaxed);
  s.dropped_frames = e.dropped_frames.load(std::memory_order_relaxed);
  s.input_peak_db = meters.input_peak_db;
  s.input_rms_db = meters.input_rms_db;
  s.output_peak_db = meters.output_peak_db;
  s.output_rms_db = meters.output_rms_db;
  s.gate_gain_db = meters.gate_gain_db;
  s.compressor_gain_reduction_db = meters.compressor_reduction_db;
  s.gate_open = meters.gate_open ? 1 : 0;
  s.clipped = meters.clipped ? 1 : 0;
  s.last_error = e.last_error.load(std::memory_order_acquire);
  s.reserved = 0;
  *out_snapshot = s;
  return RV_OK;
}

int32_t rv_engine_read_waveform(rv_engine* engine, float* out_points, int32_t max_points) {
  if (engine == nullptr || out_points == nullptr || max_points <= 0) {
    return 0;
  }
  const std::size_t limit = static_cast<std::size_t>(max_points);
  const std::size_t available = engine->waveform_ring.availableToRead();
  if (available > limit) {
    engine->waveform_ring.discard(available - limit);
  }
  return static_cast<int32_t>(engine->waveform_ring.read(out_points, limit));
}

void rv_engine_reset_clip(rv_engine* engine) {
  if (engine != nullptr) {
    engine->chain.resetClip();
  }
}

int32_t rv_engine_player_open(rv_engine* engine, const char* path_utf8) {
  if (engine == nullptr || path_utf8 == nullptr || path_utf8[0] == '\0' || !engine->context_ready) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  try {
    if (!engine->player) {
      engine->player = std::make_unique<revoice::AudioPlayer>(&engine->context);
    }
    return engine->player->open(std::string(path_utf8));
  } catch (const std::bad_alloc&) {
    return RV_ERROR_OUT_OF_MEMORY;
  } catch (...) {
    return RV_ERROR_UNKNOWN;
  }
}

int32_t rv_engine_player_play(rv_engine* engine) {
  if (engine == nullptr || !engine->player) {
    return RV_ERROR_INVALID_STATE;
  }
  try {
    return engine->player->play();
  } catch (...) {
    return RV_ERROR_UNKNOWN;
  }
}

int32_t rv_engine_player_pause(rv_engine* engine) {
  if (engine == nullptr || !engine->player) {
    return RV_ERROR_INVALID_STATE;
  }
  try {
    return engine->player->pause();
  } catch (...) {
    return RV_ERROR_UNKNOWN;
  }
}

int32_t rv_engine_player_seek(rv_engine* engine, uint64_t frame) {
  if (engine == nullptr || !engine->player) {
    return RV_ERROR_INVALID_STATE;
  }
  try {
    return engine->player->seek(frame);
  } catch (...) {
    return RV_ERROR_UNKNOWN;
  }
}

int32_t rv_engine_player_close(rv_engine* engine) {
  if (engine == nullptr) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  try {
    if (engine->player) {
      engine->player->close();
    }
    return RV_OK;
  } catch (...) {
    return RV_ERROR_UNKNOWN;
  }
}

int32_t rv_engine_player_get_status(rv_engine* engine, rv_player_status* out_status) {
  if (engine == nullptr || out_status == nullptr) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  try {
    if (!engine->player) {
      *out_status = rv_player_status{};
      out_status->state = RV_PLAYER_CLOSED;
      return RV_OK;
    }
    *out_status = engine->player->status();
    return RV_OK;
  } catch (...) {
    return RV_ERROR_UNKNOWN;
  }
}

int32_t rv_engine_process_offline(rv_engine* engine, float* interleaved, uint32_t frames, uint32_t channels,
                                  uint32_t sample_rate, int32_t reset_state) {
  if (engine == nullptr || interleaved == nullptr) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  if (channels < 1 || channels > RV_MAX_CHANNELS || sample_rate < kMinSampleRate || sample_rate > kMaxSampleRate) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  try {
    if (!engine->offline_chain) {
      engine->offline_chain = std::make_unique<revoice::dsp::DspChain>();
      reset_state = 1;
    }
    revoice::dsp::DspChain& chain = *engine->offline_chain;
    if (reset_state != 0 || chain.sampleRate() != static_cast<float>(sample_rate) ||
        chain.channels() != static_cast<int>(channels)) {
      chain.prepare(static_cast<float>(sample_rate), static_cast<int>(channels), engine->params);
    }
    uint32_t offset = 0;
    while (offset < frames) {
      const uint32_t n = std::min<uint32_t>(kMaxBlockFrames, frames - offset);
      chain.process(interleaved + static_cast<std::size_t>(offset) * channels, static_cast<int>(n), engine->params);
      offset += n;
    }
    return RV_OK;
  } catch (const std::bad_alloc&) {
    return RV_ERROR_OUT_OF_MEMORY;
  } catch (...) {
    return RV_ERROR_UNKNOWN;
  }
}

int32_t rv_export_audio(const char* source_utf8, const char* target_utf8, int32_t format, int32_t option) {
  if (source_utf8 == nullptr || target_utf8 == nullptr) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  try {
    return revoice::exportAudio(std::string(source_utf8), std::string(target_utf8), format, option);
  } catch (const std::bad_alloc&) {
    return RV_ERROR_OUT_OF_MEMORY;
  } catch (...) {
    return RV_ERROR_UNKNOWN;
  }
}

}
