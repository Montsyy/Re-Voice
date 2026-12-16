#ifndef REVOICE_AUDIO_ENGINE_H
#define REVOICE_AUDIO_ENGINE_H

#include <stdint.h>

#if defined(_WIN32)
#if defined(REVOICE_ENGINE_EXPORTS)
#define RV_API __declspec(dllexport)
#else
#define RV_API
#endif
#elif defined(__GNUC__) || defined(__clang__)
#define RV_API __attribute__((visibility("default")))
#else
#define RV_API
#endif

#ifdef __cplusplus
extern "C" {
#endif

#define RV_ABI_VERSION 4

#define RV_OK 0
#define RV_ERROR_INVALID_ARGUMENT (-1)
#define RV_ERROR_INVALID_STATE (-2)
#define RV_ERROR_BACKEND (-3)
#define RV_ERROR_DEVICE (-4)
#define RV_ERROR_FILE_OPEN (-5)
#define RV_ERROR_FILE_WRITE (-6)
#define RV_ERROR_FILE_LIMIT (-7)
#define RV_ERROR_OUT_OF_MEMORY (-8)
#define RV_ERROR_FILE_READ (-9)
#define RV_ERROR_UNSUPPORTED (-10)
#define RV_ERROR_TRANSCRIBE (-11)
#define RV_ERROR_UNKNOWN (-100)

#define RV_STATE_IDLE 0
#define RV_STATE_MONITORING 1
#define RV_STATE_RECORDING 2
#define RV_STATE_PAUSED 3

#define RV_FORMAT_WAV_S16 0
#define RV_FORMAT_WAV_S24 1
#define RV_FORMAT_WAV_F32 2
#define RV_FORMAT_FLAC 3
#define RV_FORMAT_OPUS 4

#define RV_SAMPLE_FORMAT_S16 RV_FORMAT_WAV_S16
#define RV_SAMPLE_FORMAT_S24 RV_FORMAT_WAV_S24
#define RV_SAMPLE_FORMAT_F32 RV_FORMAT_WAV_F32

#define RV_EXPORT_WAV_S16 RV_FORMAT_WAV_S16
#define RV_EXPORT_WAV_S24 RV_FORMAT_WAV_S24
#define RV_EXPORT_WAV_F32 RV_FORMAT_WAV_F32
#define RV_EXPORT_FLAC RV_FORMAT_FLAC
#define RV_EXPORT_OPUS RV_FORMAT_OPUS

#define RV_MODEL_NONE 0
#define RV_MODEL_LOADING 1
#define RV_MODEL_READY 2
#define RV_MODEL_FAILED 3

#define RV_CONTAINER_OTHER 0
#define RV_CONTAINER_WAV 1
#define RV_CONTAINER_FLAC 2
#define RV_CONTAINER_OPUS 3

#define RV_ENGINE_FLAG_NULL_BACKEND 1u

#define RV_DEFAULT_DEVICE (-1)
#define RV_MAX_CHANNELS 2
#define RV_WAVEFORM_POINTS_PER_SECOND 100

#define RV_PARAM_GAIN_ENABLED 0
#define RV_PARAM_GAIN_DB 1
#define RV_PARAM_GATE_ENABLED 2
#define RV_PARAM_GATE_THRESHOLD_DB 3
#define RV_PARAM_GATE_ATTACK_MS 4
#define RV_PARAM_GATE_HOLD_MS 5
#define RV_PARAM_GATE_RELEASE_MS 6
#define RV_PARAM_COMP_ENABLED 7
#define RV_PARAM_COMP_THRESHOLD_DB 8
#define RV_PARAM_COMP_RATIO 9
#define RV_PARAM_COMP_ATTACK_MS 10
#define RV_PARAM_COMP_RELEASE_MS 11
#define RV_PARAM_COMP_MAKEUP_DB 12
#define RV_PARAM_HPF_ENABLED 13
#define RV_PARAM_HPF_CUTOFF_HZ 14
#define RV_PARAM_NS_ENABLED 15
#define RV_PARAM_NS_AMOUNT 16
#define RV_PARAM_EQ_ENABLED 17
#define RV_EQ_BANDS 5
#define RV_PARAM_EQ_BAND_FREQ(band) (18 + 3 * (band))
#define RV_PARAM_EQ_BAND_GAIN(band) (19 + 3 * (band))
#define RV_PARAM_EQ_BAND_Q(band) (20 + 3 * (band))
#define RV_PARAM_COUNT 33

#define RV_MONITOR_OFF 0
#define RV_MONITOR_RUNNING 1
#define RV_MONITOR_FEEDBACK 2
#define RV_MONITOR_ERROR 3

#define RV_PLAYER_CLOSED 0
#define RV_PLAYER_PAUSED 1
#define RV_PLAYER_PLAYING 2
#define RV_PLAYER_FINISHED 3

typedef struct rv_engine rv_engine;

typedef struct rv_snapshot {
  int32_t state;
  int32_t device_running;
  uint32_t sample_rate;
  uint32_t channels;
  uint64_t recorded_frames;
  uint64_t dropped_frames;
  float input_peak_db;
  float input_rms_db;
  float output_peak_db;
  float output_rms_db;
  float gate_gain_db;
  float compressor_gain_reduction_db;
  int32_t gate_open;
  int32_t clipped;
  int32_t last_error;
  int32_t monitor_state;
  int32_t monitor_latency_ms;
  int32_t reserved;
} rv_snapshot;

typedef struct rv_audio_info {
  uint32_t sample_rate;
  uint32_t channels;
  uint64_t length_frames;
  int32_t container;
  int32_t reserved;
} rv_audio_info;

typedef struct rv_transcriber_status {
  int32_t model_state;
  int32_t model_error;
  int32_t session_active;
  int32_t input_open;
  int32_t live;
  int32_t segment_count;
  int32_t last_error;
  int32_t reserved;
  uint64_t pending_ms;
  uint64_t processed_ms;
  uint64_t dropped_ms;
  float realtime_factor;
  float reserved_f;
} rv_transcriber_status;

typedef struct rv_transcript_segment {
  int64_t start_ms;
  int64_t end_ms;
  int32_t text_length;
  int32_t reserved;
} rv_transcript_segment;

typedef struct rv_player_status {
  int32_t state;
  int32_t last_error;
  uint32_t sample_rate;
  uint32_t channels;
  uint64_t position_frames;
  uint64_t length_frames;
} rv_player_status;

RV_API int32_t rv_abi_version(void);
RV_API int32_t rv_param_info(int32_t param_id, float* min_value, float* max_value, float* default_value);

RV_API rv_engine* rv_engine_create(uint32_t flags);
RV_API void rv_engine_destroy(rv_engine* engine);

RV_API int32_t rv_engine_backend_name(rv_engine* engine, char* buffer, int32_t buffer_size);
RV_API int32_t rv_engine_refresh_devices(rv_engine* engine);
RV_API int32_t rv_engine_device_name(rv_engine* engine, int32_t index, char* buffer, int32_t buffer_size);
RV_API int32_t rv_engine_device_is_default(rv_engine* engine, int32_t index);

RV_API int32_t rv_engine_start(rv_engine* engine, int32_t device_index, uint32_t sample_rate, uint32_t channels);
RV_API int32_t rv_engine_start_platform_device(rv_engine* engine, int32_t platform_device_id, uint32_t sample_rate,
                                               uint32_t channels);
RV_API int32_t rv_engine_set_monitor(rv_engine* engine, int32_t enabled, float gain_db);
RV_API int32_t rv_engine_stop(rv_engine* engine);

RV_API int32_t rv_engine_start_recording(rv_engine* engine, const char* path_utf8, int32_t format, int32_t option);
RV_API int32_t rv_engine_set_recording_paused(rv_engine* engine, int32_t paused);
RV_API int32_t rv_engine_stop_recording(rv_engine* engine);

RV_API int32_t rv_engine_set_param(rv_engine* engine, int32_t param_id, float value);
RV_API float rv_engine_get_param(rv_engine* engine, int32_t param_id);

RV_API int32_t rv_engine_get_snapshot(rv_engine* engine, rv_snapshot* out_snapshot);
RV_API int32_t rv_engine_read_waveform(rv_engine* engine, float* out_points, int32_t max_points);
RV_API void rv_engine_reset_clip(rv_engine* engine);

RV_API int32_t rv_engine_player_open(rv_engine* engine, const char* path_utf8);
RV_API int32_t rv_engine_player_play(rv_engine* engine);
RV_API int32_t rv_engine_player_pause(rv_engine* engine);
RV_API int32_t rv_engine_player_seek(rv_engine* engine, uint64_t frame);
RV_API int32_t rv_engine_player_close(rv_engine* engine);
RV_API int32_t rv_engine_player_get_status(rv_engine* engine, rv_player_status* out_status);

RV_API int32_t rv_engine_process_offline(rv_engine* engine, float* interleaved, uint32_t frames, uint32_t channels,
                                         uint32_t sample_rate, int32_t reset_state);

RV_API int32_t rv_export_audio(const char* source_utf8, const char* target_utf8, int32_t format, int32_t option);
RV_API int32_t rv_trim_audio(const char* source_utf8, const char* target_utf8, uint64_t start_frame, uint64_t end_frame,
                             int32_t format, int32_t option);
RV_API int32_t rv_audio_get_info(const char* path_utf8, rv_audio_info* out_info);

RV_API int32_t rv_transcriber_available(void);
RV_API int32_t rv_engine_transcriber_load_model(rv_engine* engine, const char* model_path_utf8, int32_t threads);
RV_API int32_t rv_engine_transcriber_unload_model(rv_engine* engine);
RV_API int32_t rv_engine_transcriber_set_live(rv_engine* engine, int32_t enabled, const char* language);
RV_API int32_t rv_engine_transcriber_get_status(rv_engine* engine, rv_transcriber_status* out_status);
RV_API int32_t rv_engine_transcriber_get_segment(rv_engine* engine, int32_t index, rv_transcript_segment* out_segment,
                                                 char* text_buffer, int32_t buffer_size);
RV_API int32_t rv_engine_transcribe_file(rv_engine* engine, const char* path_utf8, const char* language);
RV_API int32_t rv_engine_transcriber_cancel(rv_engine* engine);
RV_API int32_t rv_audio_get_peaks(const char* path_utf8, int32_t buckets, float* out_min, float* out_max);

#ifdef __cplusplus
}
#endif

#endif
