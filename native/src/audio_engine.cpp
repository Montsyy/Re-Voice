#include "audio_engine.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstring>
#include <memory>
#include <mutex>
#include <new>
#include <string>
#include <thread>
#include <vector>

#include "audio_export.h"
#include "audio_player.h"
#include "audio_sinks.h"
#include "dsp_chain.h"
#include "miniaudio.h"
#include "monitor_buffer.h"
#include "spsc_ring_buffer.h"
#include "transcriber.h"
#include "whisper_recognizer.h"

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
constexpr uint32_t kMonitorTargetMs = 20;
constexpr uint32_t kMonitorMaxMs = 60;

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

  std::unique_ptr<revoice::AudioSink> sink;
  std::vector<float> writer_chunk;
  std::thread writer_thread;
  std::atomic<bool> writer_stop{false};

  std::unique_ptr<revoice::AudioPlayer> player;

  ma_device monitor_device{};
  bool monitor_device_ready = false;
  bool monitor_wanted = false;
  float monitor_gain_db = 0.0f;
  std::atomic<int32_t> monitor_error{RV_OK};
  revoice::dsp::MonitorBuffer monitor;

  revoice::Transcriber transcriber;
  std::mutex transcribe_mutex;
  std::thread model_loader;
  std::thread file_feeder;
  std::atomic<int32_t> model_state{RV_MODEL_NONE};
  std::atomic<int32_t> model_error{RV_OK};
  bool live_enabled = false;
  std::string live_language = "auto";
  std::atomic<bool> live_session{false};
  std::vector<float> transcribe_mono;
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
      e->monitor.push(block, n);
      if (recording) {
        pushRecording(*e, block, n);
      }
      offset += n;
    }
  }
  e->callback_count.fetch_add(1, std::memory_order_release);
}

void onMonitorData(ma_device* device, void* output, const void* input, ma_uint32 frame_count) {
  (void)input;
  auto* e = static_cast<rv_engine*>(device->pUserData);
  if (e == nullptr || output == nullptr) {
    return;
  }
  e->monitor.pull(static_cast<float*>(output), frame_count);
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

void feedTranscriber(rv_engine& e, const float* interleaved, std::size_t frames) {
  const uint32_t ch = e.channels;
  std::size_t offset = 0;
  while (offset < frames) {
    const std::size_t n = std::min(frames - offset, e.transcribe_mono.size());
    if (n == 0) {
      return;
    }
    const float scale = 1.0f / static_cast<float>(ch);
    for (std::size_t f = 0; f < n; ++f) {
      float sum = 0.0f;
      for (uint32_t c = 0; c < ch; ++c) {
        sum += interleaved[(offset + f) * ch + c];
      }
      e.transcribe_mono[f] = sum * scale;
    }
    e.transcriber.push(e.transcribe_mono.data(), n);
    offset += n;
  }
}

void writerLoopImpl(rv_engine& e) {
  const uint32_t ch = e.channels;
  const bool feed = e.live_session.load(std::memory_order_acquire);
  const uint64_t header_interval = e.sample_rate;
  uint64_t since_header = 0;
  bool failed = false;
  for (;;) {
    const bool stopping = e.writer_stop.load(std::memory_order_acquire);
    const std::size_t got = e.record_ring.read(e.writer_chunk.data(), e.writer_chunk.size());
    if (got > 0) {
      if (!failed) {
        const std::size_t frames = got / ch;
        if (feed) {
          feedTranscriber(e, e.writer_chunk.data(), frames);
        }
        if (e.sink->write(e.writer_chunk.data(), frames)) {
          since_header += frames;
          if (since_header >= header_interval) {
            since_header = 0;
            if (!e.sink->checkpoint()) {
              failed = true;
              e.last_error.store(RV_ERROR_FILE_WRITE, std::memory_order_release);
            }
          }
        } else {
          failed = true;
          e.last_error.store(e.sink->limitReached() ? RV_ERROR_FILE_LIMIT : RV_ERROR_FILE_WRITE,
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
  if (e.live_session.exchange(false, std::memory_order_acq_rel)) {
    e.transcriber.finish();
  }
  const bool closed = e.sink ? e.sink->close() : true;
  e.sink.reset();
  e.writer_stop.store(false, std::memory_order_relaxed);
  e.recording_paused.store(false, std::memory_order_relaxed);
  e.state.store(e.device_ready ? RV_STATE_MONITORING : RV_STATE_IDLE, std::memory_order_release);
  return closed ? RV_OK : RV_ERROR_FILE_WRITE;
}

void stopMonitorInternal(rv_engine& e) {
  e.monitor.stop();
  if (e.monitor_device_ready) {
    ma_device_uninit(&e.monitor_device);
    e.monitor_device_ready = false;
  }
}

int32_t startMonitorInternal(rv_engine& e) {
  if (!e.device_ready) {
    return RV_OK;
  }
  if (e.monitor_device_ready) {
    if (!e.monitor.feeding() && !e.monitor.tripped()) {
      e.monitor.start(e.monitor_gain_db);
    } else {
      e.monitor.setGainDb(e.monitor_gain_db);
    }
    return RV_OK;
  }
  e.monitor.resetConsumer();
  ma_device_config config = ma_device_config_init(ma_device_type_playback);
  config.playback.pDeviceID = nullptr;
  config.playback.format = ma_format_f32;
  config.playback.channels = e.channels;
  config.playback.shareMode = ma_share_mode_shared;
  config.sampleRate = e.sample_rate;
  config.periodSizeInMilliseconds = kPeriodMs;
  config.performanceProfile = ma_performance_profile_low_latency;
  config.dataCallback = onMonitorData;
  config.pUserData = &e;
  config.wasapi.usage = ma_wasapi_usage_pro_audio;
  config.pulse.pStreamNamePlayback = "Revoice Monitor";
  config.aaudio.usage = ma_aaudio_usage_media;
  if (ma_device_init(&e.context, &config, &e.monitor_device) != MA_SUCCESS) {
    e.monitor_error.store(RV_ERROR_DEVICE, std::memory_order_release);
    return RV_ERROR_DEVICE;
  }
  e.monitor_device_ready = true;
  e.monitor.start(e.monitor_gain_db);
  if (ma_device_start(&e.monitor_device) != MA_SUCCESS) {
    stopMonitorInternal(e);
    e.monitor_error.store(RV_ERROR_DEVICE, std::memory_order_release);
    return RV_ERROR_DEVICE;
  }
  e.monitor_error.store(RV_OK, std::memory_order_release);
  return RV_OK;
}

int32_t stopEngineInternal(rv_engine& e) {
  int32_t result = RV_OK;
  const int32_t state = e.state.load(std::memory_order_acquire);
  if (state == RV_STATE_RECORDING || state == RV_STATE_PAUSED) {
    result = stopRecordingInternal(e);
  }
  stopMonitorInternal(e);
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
  transcriber.cancel();
  if (file_feeder.joinable()) {
    file_feeder.join();
  }
  if (model_loader.joinable()) {
    model_loader.join();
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

namespace {

int32_t startCapture(rv_engine& e, const ma_device_id* device_id, uint32_t sample_rate, uint32_t channels) {
  try {
    ma_device_config config = ma_device_config_init(ma_device_type_capture);
    config.capture.pDeviceID = device_id;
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
    e.monitor.prepare(e.sample_rate, e.channels, kMonitorTargetMs, kMonitorMaxMs);

    if (ma_device_start(&e.device) != MA_SUCCESS) {
      ma_device_uninit(&e.device);
      e.device_ready = false;
      return RV_ERROR_DEVICE;
    }
    e.device_running.store(true, std::memory_order_release);
    e.state.store(RV_STATE_MONITORING, std::memory_order_release);
    if (e.monitor_wanted) {
      startMonitorInternal(e);
    }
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

int32_t validateStart(const rv_engine& e, uint32_t sample_rate, uint32_t channels) {
  if (e.state.load(std::memory_order_acquire) != RV_STATE_IDLE || e.device_ready) {
    return RV_ERROR_INVALID_STATE;
  }
  if (channels < 1 || channels > RV_MAX_CHANNELS) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  if (sample_rate != 0 && (sample_rate < kMinSampleRate || sample_rate > kMaxSampleRate)) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  return RV_OK;
}

}

int32_t rv_engine_start(rv_engine* engine, int32_t device_index, uint32_t sample_rate, uint32_t channels) {
  if (engine == nullptr) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  rv_engine& e = *engine;
  const int32_t valid = validateStart(e, sample_rate, channels);
  if (valid != RV_OK) {
    return valid;
  }
  if (device_index < RV_DEFAULT_DEVICE || device_index >= static_cast<int32_t>(e.devices.size())) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  const ma_device_id* id = device_index >= 0 ? &e.devices[static_cast<std::size_t>(device_index)].id : nullptr;
  return startCapture(e, id, sample_rate, channels);
}

int32_t rv_engine_start_platform_device(rv_engine* engine, int32_t platform_device_id, uint32_t sample_rate,
                                        uint32_t channels) {
  if (engine == nullptr || platform_device_id <= 0) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  rv_engine& e = *engine;
  const int32_t valid = validateStart(e, sample_rate, channels);
  if (valid != RV_OK) {
    return valid;
  }
  if (!e.context_ready || e.context.backend != ma_backend_aaudio) {
    return RV_ERROR_UNSUPPORTED;
  }
  ma_device_id id;
  std::memset(&id, 0, sizeof(id));
  id.aaudio = platform_device_id;
  return startCapture(e, &id, sample_rate, channels);
}

int32_t rv_engine_set_monitor(rv_engine* engine, int32_t enabled, float gain_db) {
  if (engine == nullptr || !std::isfinite(gain_db)) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  rv_engine& e = *engine;
  try {
    e.monitor_gain_db = std::clamp(gain_db, -40.0f, 12.0f);
    if (enabled == 0) {
      e.monitor_wanted = false;
      stopMonitorInternal(e);
      e.monitor_error.store(RV_OK, std::memory_order_release);
      return RV_OK;
    }
    e.monitor_wanted = true;
    return startMonitorInternal(e);
  } catch (...) {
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

int32_t rv_engine_start_recording(rv_engine* engine, const char* path_utf8, int32_t format, int32_t option) {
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
  revoice::SinkSpec spec;
  spec.format = format;
  spec.option = option;
  spec.sample_rate = e.sample_rate;
  spec.channels = e.channels;
  spec.dither = true;
  if (revoice::validateSinkSpec(spec) != RV_OK) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  try {
    const std::size_t chunk_frames =
        std::max<std::size_t>(256u, static_cast<std::size_t>(e.sample_rate) * kWriterChunkMs / 1000u);
    e.writer_chunk.assign(chunk_frames * e.channels, 0.0f);
    int32_t error = RV_OK;
    e.sink = revoice::openAudioSink(std::string(path_utf8), spec, error);
    if (!e.sink) {
      return error == RV_OK ? RV_ERROR_FILE_OPEN : error;
    }
    e.record_ring.discard(e.record_ring.availableToRead());
    e.recorded_frames.store(0, std::memory_order_relaxed);
    e.dropped_frames.store(0, std::memory_order_relaxed);
    e.last_error.store(RV_OK, std::memory_order_relaxed);
    e.writer_stop.store(false, std::memory_order_relaxed);
    e.recording_paused.store(false, std::memory_order_relaxed);
    e.live_session.store(false, std::memory_order_relaxed);
    {
      std::lock_guard<std::mutex> lock(e.transcribe_mutex);
      if (e.live_enabled && e.model_state.load(std::memory_order_acquire) == RV_MODEL_READY && !e.transcriber.active()) {
        e.transcribe_mono.assign(chunk_frames, 0.0f);
        if (e.transcriber.begin(e.sample_rate, e.live_language)) {
          e.live_session.store(true, std::memory_order_release);
        }
      }
    }
    e.writer_thread = std::thread(writerLoop, &e);
    e.recording_active.store(true, std::memory_order_release);
    e.state.store(RV_STATE_RECORDING, std::memory_order_release);
    return RV_OK;
  } catch (const std::bad_alloc&) {
    if (e.live_session.exchange(false)) {
      e.transcriber.cancel();
    }
    if (e.sink) {
      e.sink->close();
      e.sink.reset();
    }
    return RV_ERROR_OUT_OF_MEMORY;
  } catch (...) {
    if (e.live_session.exchange(false)) {
      e.transcriber.cancel();
    }
    if (e.sink) {
      e.sink->close();
      e.sink.reset();
    }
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
  if (!e.monitor_wanted) {
    s.monitor_state = RV_MONITOR_OFF;
  } else if (e.monitor.tripped()) {
    s.monitor_state = RV_MONITOR_FEEDBACK;
  } else if (e.monitor_error.load(std::memory_order_acquire) != RV_OK) {
    s.monitor_state = RV_MONITOR_ERROR;
  } else if (e.monitor_device_ready && e.monitor.feeding()) {
    s.monitor_state = RV_MONITOR_RUNNING;
  } else {
    s.monitor_state = RV_MONITOR_OFF;
  }
  s.monitor_latency_ms = s.monitor_state == RV_MONITOR_RUNNING && e.sample_rate > 0
                             ? static_cast<int32_t>(e.monitor.latencyFrames() * 1000u / e.sample_rate + kPeriodMs)
                             : 0;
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

int32_t rv_trim_audio(const char* source_utf8, const char* target_utf8, uint64_t start_frame, uint64_t end_frame,
                      int32_t format, int32_t option) {
  if (source_utf8 == nullptr || target_utf8 == nullptr) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  try {
    return revoice::trimAudio(std::string(source_utf8), std::string(target_utf8), start_frame, end_frame, format,
                              option);
  } catch (const std::bad_alloc&) {
    return RV_ERROR_OUT_OF_MEMORY;
  } catch (...) {
    return RV_ERROR_UNKNOWN;
  }
}

int32_t rv_audio_get_info(const char* path_utf8, rv_audio_info* out_info) {
  if (path_utf8 == nullptr || out_info == nullptr) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  try {
    revoice::AudioFileInfo info;
    const int32_t result = revoice::readAudioInfo(std::string(path_utf8), info);
    if (result != RV_OK) {
      return result;
    }
    out_info->sample_rate = info.sample_rate;
    out_info->channels = info.channels;
    out_info->length_frames = info.length_frames;
    out_info->container = info.container;
    out_info->reserved = 0;
    return RV_OK;
  } catch (const std::bad_alloc&) {
    return RV_ERROR_OUT_OF_MEMORY;
  } catch (...) {
    return RV_ERROR_UNKNOWN;
  }
}

int32_t rv_audio_get_peaks(const char* path_utf8, int32_t buckets, float* out_min, float* out_max) {
  if (path_utf8 == nullptr) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  try {
    return revoice::computeAudioPeaks(std::string(path_utf8), buckets, out_min, out_max);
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

int32_t rv_transcriber_available(void) {
  return revoice::transcriptionCompiled() && revoice::transcriptionCpuSupported() ? 1 : 0;
}

int32_t rv_engine_transcriber_load_model(rv_engine* engine, const char* model_path_utf8, int32_t threads) {
  if (engine == nullptr || model_path_utf8 == nullptr || model_path_utf8[0] == '\0') {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  if (!revoice::transcriptionCompiled() || !revoice::transcriptionCpuSupported()) {
    return RV_ERROR_UNSUPPORTED;
  }
  rv_engine& e = *engine;
  try {
    std::lock_guard<std::mutex> lock(e.transcribe_mutex);
    if (e.model_state.load(std::memory_order_acquire) == RV_MODEL_LOADING || e.transcriber.active() ||
        e.live_session.load(std::memory_order_acquire)) {
      return RV_ERROR_INVALID_STATE;
    }
    if (e.model_loader.joinable()) {
      e.model_loader.join();
    }
    if (!e.transcriber.setRecognizer(nullptr)) {
      return RV_ERROR_INVALID_STATE;
    }
    e.model_error.store(RV_OK, std::memory_order_relaxed);
    e.model_state.store(RV_MODEL_LOADING, std::memory_order_release);
    std::string path(model_path_utf8);
    e.model_loader = std::thread([&e, path, threads] {
      int32_t error = RV_OK;
      std::shared_ptr<revoice::SpeechRecognizer> recognizer;
      try {
        recognizer = revoice::loadWhisperRecognizer(path, threads, error);
      } catch (const std::bad_alloc&) {
        error = RV_ERROR_OUT_OF_MEMORY;
      } catch (...) {
        error = RV_ERROR_UNKNOWN;
      }
      if (recognizer && e.transcriber.setRecognizer(recognizer)) {
        e.model_error.store(RV_OK, std::memory_order_relaxed);
        e.model_state.store(RV_MODEL_READY, std::memory_order_release);
      } else {
        e.model_error.store(error == RV_OK ? RV_ERROR_INVALID_STATE : error, std::memory_order_relaxed);
        e.model_state.store(RV_MODEL_FAILED, std::memory_order_release);
      }
    });
    return RV_OK;
  } catch (const std::bad_alloc&) {
    e.model_state.store(RV_MODEL_FAILED, std::memory_order_release);
    return RV_ERROR_OUT_OF_MEMORY;
  } catch (...) {
    e.model_state.store(RV_MODEL_FAILED, std::memory_order_release);
    return RV_ERROR_UNKNOWN;
  }
}

int32_t rv_engine_transcriber_unload_model(rv_engine* engine) {
  if (engine == nullptr) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  rv_engine& e = *engine;
  try {
    std::lock_guard<std::mutex> lock(e.transcribe_mutex);
    if (e.model_state.load(std::memory_order_acquire) == RV_MODEL_LOADING || e.transcriber.active() ||
        e.live_session.load(std::memory_order_acquire)) {
      return RV_ERROR_INVALID_STATE;
    }
    if (e.model_loader.joinable()) {
      e.model_loader.join();
    }
    if (!e.transcriber.setRecognizer(nullptr)) {
      return RV_ERROR_INVALID_STATE;
    }
    e.model_error.store(RV_OK, std::memory_order_relaxed);
    e.model_state.store(RV_MODEL_NONE, std::memory_order_release);
    return RV_OK;
  } catch (...) {
    return RV_ERROR_UNKNOWN;
  }
}

int32_t rv_engine_transcriber_set_live(rv_engine* engine, int32_t enabled, const char* language) {
  if (engine == nullptr) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  try {
    const std::string lang = language == nullptr || language[0] == '\0' ? std::string("auto") : std::string(language);
    if (!revoice::transcriptionLanguageSupported(lang)) {
      return RV_ERROR_INVALID_ARGUMENT;
    }
    std::lock_guard<std::mutex> lock(engine->transcribe_mutex);
    engine->live_enabled = enabled != 0;
    engine->live_language = lang;
    return RV_OK;
  } catch (...) {
    return RV_ERROR_UNKNOWN;
  }
}

int32_t rv_engine_transcriber_get_status(rv_engine* engine, rv_transcriber_status* out_status) {
  if (engine == nullptr || out_status == nullptr) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  try {
    const revoice::TranscriberStatus s = engine->transcriber.status();
    rv_transcriber_status out{};
    out.model_state = engine->model_state.load(std::memory_order_acquire);
    out.model_error = engine->model_error.load(std::memory_order_acquire);
    out.session_active = s.session_active ? 1 : 0;
    out.input_open = s.input_open ? 1 : 0;
    out.live = engine->live_session.load(std::memory_order_acquire) ? 1 : 0;
    out.segment_count = s.segment_count;
    out.last_error = s.last_error;
    out.pending_ms = s.pending_ms;
    out.processed_ms = s.processed_ms;
    out.dropped_ms = s.dropped_ms;
    out.realtime_factor = s.realtime_factor;
    *out_status = out;
    return RV_OK;
  } catch (...) {
    return RV_ERROR_UNKNOWN;
  }
}

int32_t rv_engine_transcriber_get_segment(rv_engine* engine, int32_t index, rv_transcript_segment* out_segment,
                                          char* text_buffer, int32_t buffer_size) {
  if (engine == nullptr || out_segment == nullptr || buffer_size < 0 || (buffer_size > 0 && text_buffer == nullptr)) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  try {
    revoice::TranscriptSegment segment;
    if (!engine->transcriber.segment(index, segment)) {
      return RV_ERROR_INVALID_ARGUMENT;
    }
    out_segment->start_ms = segment.start_ms;
    out_segment->end_ms = segment.end_ms;
    out_segment->text_length = static_cast<int32_t>(std::min<std::size_t>(segment.text.size(), INT32_MAX));
    out_segment->reserved = 0;
    if (buffer_size > 0) {
      copyUtf8(segment.text, text_buffer, buffer_size);
    }
    return RV_OK;
  } catch (...) {
    return RV_ERROR_UNKNOWN;
  }
}

int32_t rv_engine_transcribe_file(rv_engine* engine, const char* path_utf8, const char* language) {
  if (engine == nullptr || path_utf8 == nullptr || path_utf8[0] == '\0') {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  rv_engine& e = *engine;
  try {
    const std::string lang = language == nullptr || language[0] == '\0' ? std::string("auto") : std::string(language);
    if (!revoice::transcriptionLanguageSupported(lang)) {
      return RV_ERROR_INVALID_ARGUMENT;
    }
    std::lock_guard<std::mutex> lock(e.transcribe_mutex);
    if (e.model_state.load(std::memory_order_acquire) != RV_MODEL_READY || e.transcriber.active() ||
        e.live_session.load(std::memory_order_acquire)) {
      return RV_ERROR_INVALID_STATE;
    }
    const std::string path(path_utf8);
    revoice::AudioFileInfo info;
    const int32_t status = revoice::readAudioInfo(path, info);
    if (status != RV_OK) {
      return status;
    }
    if (e.file_feeder.joinable()) {
      e.file_feeder.join();
    }
    if (!e.transcriber.begin(info.sample_rate, lang, false)) {
      return RV_ERROR_INVALID_STATE;
    }
    e.file_feeder = std::thread([&e, path] {
      int32_t result = RV_OK;
      try {
        result = revoice::streamAudioMono(path, [&e](const float* data, std::size_t count) {
          return e.transcriber.pushWait(data, count);
        });
      } catch (const std::bad_alloc&) {
        result = RV_ERROR_OUT_OF_MEMORY;
      } catch (...) {
        result = RV_ERROR_UNKNOWN;
      }
      if (result != RV_OK && !e.transcriber.cancelled()) {
        e.transcriber.setLastError(result);
      }
      e.transcriber.finish();
    });
    return RV_OK;
  } catch (const std::bad_alloc&) {
    e.transcriber.cancel();
    return RV_ERROR_OUT_OF_MEMORY;
  } catch (...) {
    e.transcriber.cancel();
    return RV_ERROR_UNKNOWN;
  }
}

int32_t rv_engine_transcriber_cancel(rv_engine* engine) {
  if (engine == nullptr) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  engine->transcriber.cancel();
  return RV_OK;
}

}
