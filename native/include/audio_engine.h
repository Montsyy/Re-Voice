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

#define RV_ABI_VERSION 2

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
#define RV_ERROR_UNKNOWN (-100)

#define RV_STATE_IDLE 0
#define RV_STATE_MONITORING 1
#define RV_STATE_RECORDING 2
#define RV_STATE_PAUSED 3

#define RV_SAMPLE_FORMAT_S16 0
#define RV_SAMPLE_FORMAT_S24 1
#define RV_SAMPLE_FORMAT_F32 2

#define RV_EXPORT_WAV_S16 0
#define RV_EXPORT_WAV_S24 1
#define RV_EXPORT_WAV_F32 2
#define RV_EXPORT_FLAC 3
#define RV_EXPORT_OPUS 4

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
#define RV_PARAM_COUNT 13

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
  int32_t reserved;
} rv_snapshot;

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
RV_API int32_t rv_engine_stop(rv_engine* engine);

RV_API int32_t rv_engine_start_recording(rv_engine* engine, const char* path_utf8, int32_t sample_format);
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

#ifdef __cplusplus
}
#endif

#endif
