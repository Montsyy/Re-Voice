#include "audio_player.h"

#include <algorithm>
#include <chrono>

#if defined(_WIN32)
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#endif

namespace revoice {

namespace {

constexpr uint32_t kRingSeconds = 2;
constexpr uint32_t kReaderChunkMs = 50;
constexpr uint32_t kPrefillMs = 100;
constexpr uint32_t kMaxPlaybackChannels = 8;
constexpr auto kReaderIdleSleep = std::chrono::milliseconds(5);
constexpr auto kFadeTimeout = std::chrono::milliseconds(150);
constexpr auto kPrefillTimeout = std::chrono::milliseconds(300);

ma_result initDecoder(const std::string& utf8_path, const ma_decoder_config* config, ma_decoder* decoder) {
#if defined(_WIN32)
  const int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8_path.c_str(), -1, nullptr, 0);
  if (length <= 0) {
    return MA_INVALID_ARGS;
  }
  std::wstring wide(static_cast<std::size_t>(length), L'\0');
  if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8_path.c_str(), -1, wide.data(), length) <= 0) {
    return MA_INVALID_ARGS;
  }
  return ma_decoder_init_file_w(wide.c_str(), config, decoder);
#else
  return ma_decoder_init_file(utf8_path.c_str(), config, decoder);
#endif
}

}

AudioPlayer::AudioPlayer(ma_context* context) : context_(context) {}

AudioPlayer::~AudioPlayer() {
  close();
}

void AudioPlayer::dataCallback(ma_device* device, void* output, const void* input, ma_uint32 frame_count) {
  (void)input;
  auto* player = static_cast<AudioPlayer*>(device->pUserData);
  if (player != nullptr && output != nullptr) {
    player->render(static_cast<float*>(output), frame_count);
  }
}

void AudioPlayer::render(float* output, ma_uint32 frame_count) {
  const uint32_t ch = channels_;
  const std::size_t wanted = static_cast<std::size_t>(frame_count) * ch;
  const std::size_t got = ring_.read(output, wanted);
  if (got < wanted) {
    std::fill(output + got, output + wanted, 0.0f);
  }
  const bool fade_out = fade_out_requested_.load(std::memory_order_acquire);
  const float target = fade_out ? 0.0f : 1.0f;
  for (ma_uint32 f = 0; f < frame_count; ++f) {
    if (fade_gain_ < target) {
      fade_gain_ = std::min(target, fade_gain_ + fade_step_);
    } else if (fade_gain_ > target) {
      fade_gain_ = std::max(target, fade_gain_ - fade_step_);
    }
    if (fade_gain_ != 1.0f) {
      float* frame = output + static_cast<std::size_t>(f) * ch;
      for (uint32_t c = 0; c < ch; ++c) {
        frame[c] *= fade_gain_;
      }
    }
  }
  if (fade_out && fade_gain_ <= 0.0f) {
    faded_out_.store(true, std::memory_order_release);
  }
  position_frames_.fetch_add(got / ch, std::memory_order_relaxed);
  if (got < wanted && end_of_stream_.load(std::memory_order_acquire) && ring_.availableToRead() == 0) {
    drained_.store(true, std::memory_order_release);
  }
}

void AudioPlayer::readerLoop() {
  const uint32_t ch = channels_;
  const std::size_t chunk_frames = reader_chunk_.size() / ch;
  for (;;) {
    if (reader_stop_.load(std::memory_order_acquire)) {
      return;
    }
    if (ring_.availableToWrite() < reader_chunk_.size()) {
      std::this_thread::sleep_for(kReaderIdleSleep);
      continue;
    }
    ma_uint64 frames_read = 0;
    const ma_result result = ma_decoder_read_pcm_frames(&decoder_, reader_chunk_.data(), chunk_frames, &frames_read);
    if (frames_read > 0) {
      ring_.write(reader_chunk_.data(), static_cast<std::size_t>(frames_read) * ch);
    }
    if (result != MA_SUCCESS || frames_read < chunk_frames) {
      if (result != MA_SUCCESS && result != MA_AT_END) {
        last_error_.store(RV_ERROR_FILE_READ, std::memory_order_release);
      }
      end_of_stream_.store(true, std::memory_order_release);
      return;
    }
  }
}

void AudioPlayer::startReader() {
  reader_stop_.store(false, std::memory_order_release);
  reader_ = std::thread(&AudioPlayer::readerLoop, this);
}

void AudioPlayer::stopReader() {
  reader_stop_.store(true, std::memory_order_release);
  if (reader_.joinable()) {
    reader_.join();
  }
  reader_stop_.store(false, std::memory_order_release);
}

void AudioPlayer::stopDeviceWithFade() {
  if (!device_started_) {
    return;
  }
  fade_out_requested_.store(true, std::memory_order_release);
  const auto deadline = std::chrono::steady_clock::now() + kFadeTimeout;
  while (!faded_out_.load(std::memory_order_acquire) && !drained_.load(std::memory_order_acquire) &&
         std::chrono::steady_clock::now() < deadline) {
    std::this_thread::sleep_for(std::chrono::milliseconds(1));
  }
  ma_device_stop(&device_);
  device_started_ = false;
  fade_out_requested_.store(false, std::memory_order_release);
  faded_out_.store(false, std::memory_order_release);
}

void AudioPlayer::waitForPrefill() {
  const std::size_t wanted = std::min<std::size_t>(
      ring_.capacity(), static_cast<std::size_t>(sample_rate_) * kPrefillMs / 1000u * channels_);
  const auto deadline = std::chrono::steady_clock::now() + kPrefillTimeout;
  while (ring_.availableToRead() < wanted && !end_of_stream_.load(std::memory_order_acquire) &&
         std::chrono::steady_clock::now() < deadline) {
    std::this_thread::sleep_for(std::chrono::milliseconds(1));
  }
}

int32_t AudioPlayer::open(const std::string& utf8_path) {
  close();
  if (utf8_path.empty()) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  ma_decoder_config decoder_config = ma_decoder_config_init(ma_format_f32, 0, 0);
  decoder_config.encodingFormat = ma_encoding_format_wav;
  if (initDecoder(utf8_path, &decoder_config, &decoder_) != MA_SUCCESS) {
    return RV_ERROR_FILE_OPEN;
  }
  decoder_ready_ = true;
  sample_rate_ = decoder_.outputSampleRate;
  channels_ = decoder_.outputChannels;
  if (sample_rate_ == 0 || channels_ == 0 || channels_ > kMaxPlaybackChannels) {
    close();
    return RV_ERROR_FILE_READ;
  }
  ma_uint64 length = 0;
  if (ma_decoder_get_length_in_pcm_frames(&decoder_, &length) != MA_SUCCESS) {
    length = 0;
  }
  length_frames_ = length;

  ring_.allocate(static_cast<std::size_t>(sample_rate_) * kRingSeconds * channels_);
  reader_chunk_.assign(std::max<std::size_t>(256u, static_cast<std::size_t>(sample_rate_) * kReaderChunkMs / 1000u) *
                           channels_,
                       0.0f);

  ma_device_config device_config = ma_device_config_init(ma_device_type_playback);
  device_config.playback.format = ma_format_f32;
  device_config.playback.channels = channels_;
  device_config.sampleRate = sample_rate_;
  device_config.dataCallback = &AudioPlayer::dataCallback;
  device_config.pUserData = this;
  device_config.performanceProfile = ma_performance_profile_conservative;
  device_config.pulse.pStreamNamePlayback = "Re-Voice";
  device_config.aaudio.usage = ma_aaudio_usage_media;
  device_config.aaudio.contentType = ma_aaudio_content_type_speech;
  if (ma_device_init(context_, &device_config, &device_) != MA_SUCCESS) {
    close();
    return RV_ERROR_DEVICE;
  }
  device_ready_ = true;
  fade_step_ = 1.0f / std::max(1.0f, kFadeMs * 0.001f * static_cast<float>(sample_rate_));
  position_frames_.store(0, std::memory_order_relaxed);
  end_of_stream_.store(false, std::memory_order_relaxed);
  drained_.store(false, std::memory_order_relaxed);
  last_error_.store(RV_OK, std::memory_order_relaxed);
  startReader();
  state_ = RV_PLAYER_PAUSED;
  return RV_OK;
}

int32_t AudioPlayer::play() {
  if (state_ == RV_PLAYER_CLOSED) {
    return RV_ERROR_INVALID_STATE;
  }
  if (state_ == RV_PLAYER_PLAYING) {
    return RV_OK;
  }
  if (state_ == RV_PLAYER_FINISHED || drained_.load(std::memory_order_acquire)) {
    const int32_t result = seekInternal(0);
    if (result != RV_OK) {
      return result;
    }
  }
  waitForPrefill();
  fade_gain_ = 0.0f;
  fade_out_requested_.store(false, std::memory_order_release);
  faded_out_.store(false, std::memory_order_release);
  if (ma_device_start(&device_) != MA_SUCCESS) {
    return RV_ERROR_DEVICE;
  }
  device_started_ = true;
  state_ = RV_PLAYER_PLAYING;
  return RV_OK;
}

int32_t AudioPlayer::pause() {
  if (state_ == RV_PLAYER_CLOSED) {
    return RV_ERROR_INVALID_STATE;
  }
  if (state_ != RV_PLAYER_PLAYING) {
    return RV_OK;
  }
  stopDeviceWithFade();
  state_ = drained_.load(std::memory_order_acquire) ? RV_PLAYER_FINISHED : RV_PLAYER_PAUSED;
  return RV_OK;
}

int32_t AudioPlayer::seekInternal(uint64_t frame) {
  stopDeviceWithFade();
  stopReader();
  if (length_frames_ > 0) {
    frame = std::min(frame, length_frames_);
  }
  if (ma_decoder_seek_to_pcm_frame(&decoder_, frame) != MA_SUCCESS) {
    last_error_.store(RV_ERROR_FILE_READ, std::memory_order_release);
    state_ = RV_PLAYER_PAUSED;
    return RV_ERROR_FILE_READ;
  }
  ring_.discard(ring_.availableToRead());
  position_frames_.store(frame, std::memory_order_relaxed);
  end_of_stream_.store(false, std::memory_order_release);
  drained_.store(false, std::memory_order_release);
  startReader();
  state_ = RV_PLAYER_PAUSED;
  return RV_OK;
}

int32_t AudioPlayer::seek(uint64_t frame) {
  if (state_ == RV_PLAYER_CLOSED) {
    return RV_ERROR_INVALID_STATE;
  }
  const bool resume = state_ == RV_PLAYER_PLAYING;
  const int32_t result = seekInternal(frame);
  if (result != RV_OK) {
    return result;
  }
  return resume ? play() : RV_OK;
}

void AudioPlayer::close() {
  stopDeviceWithFade();
  stopReader();
  if (device_ready_) {
    ma_device_uninit(&device_);
    device_ready_ = false;
  }
  if (decoder_ready_) {
    ma_decoder_uninit(&decoder_);
    decoder_ready_ = false;
  }
  ring_.discard(ring_.availableToRead());
  position_frames_.store(0, std::memory_order_relaxed);
  end_of_stream_.store(false, std::memory_order_relaxed);
  drained_.store(false, std::memory_order_relaxed);
  length_frames_ = 0;
  sample_rate_ = 0;
  channels_ = 0;
  state_ = RV_PLAYER_CLOSED;
}

rv_player_status AudioPlayer::status() {
  if (state_ == RV_PLAYER_PLAYING && drained_.load(std::memory_order_acquire)) {
    stopDeviceWithFade();
    state_ = RV_PLAYER_FINISHED;
  }
  rv_player_status s{};
  s.state = state_;
  s.last_error = last_error_.load(std::memory_order_acquire);
  s.sample_rate = sample_rate_;
  s.channels = channels_;
  const uint64_t position = position_frames_.load(std::memory_order_relaxed);
  s.length_frames = length_frames_;
  s.position_frames = length_frames_ > 0 ? std::min(position, length_frames_) : position;
  if (state_ == RV_PLAYER_FINISHED && length_frames_ > 0) {
    s.position_frames = length_frames_;
  }
  return s;
}

}
