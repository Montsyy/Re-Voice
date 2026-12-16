#include "audio_export.h"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <memory>
#include <vector>

#include "audio_engine.h"
#include "audio_sinks.h"
#include "decoder_util.h"

namespace revoice {

namespace {

constexpr ma_uint64 kChunkFrames = 4096;
constexpr double kTrimFadeSeconds = 0.003;

struct Decoder {
  ma_decoder decoder{};
  bool ready = false;

  ~Decoder() {
    if (ready) {
      ma_decoder_uninit(&decoder);
    }
  }

  int32_t open(const std::string& path) {
    ma_decoder_config config = ma_decoder_config_init(ma_format_f32, 0, 0);
    if (initDecoderUtf8(path, &config, &decoder) != MA_SUCCESS) {
      return RV_ERROR_FILE_READ;
    }
    ready = true;
    if (decoder.outputChannels < 1 || decoder.outputChannels > RV_MAX_CHANNELS || decoder.outputSampleRate == 0) {
      return RV_ERROR_INVALID_ARGUMENT;
    }
    return RV_OK;
  }

  uint32_t channels() const { return decoder.outputChannels; }
  uint32_t sampleRate() const { return decoder.outputSampleRate; }

  uint64_t length() {
    ma_uint64 frames = 0;
    if (ma_decoder_get_length_in_pcm_frames(&decoder, &frames) != MA_SUCCESS) {
      return 0;
    }
    return frames;
  }

  ma_uint64 read(float* out, ma_uint64 frames, bool& failed) {
    ma_uint64 got = 0;
    const ma_result result = ma_decoder_read_pcm_frames(&decoder, out, frames, &got);
    if (result != MA_SUCCESS && result != MA_AT_END) {
      failed = true;
    }
    return got;
  }
};

int32_t containerOf(const ma_decoder& decoder, const std::string& path) {
  (void)decoder;
  const auto dot = path.find_last_of('.');
  std::string ext = dot == std::string::npos ? std::string() : path.substr(dot + 1);
  std::transform(ext.begin(), ext.end(), ext.begin(), [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
  if (ext == "wav") {
    return RV_CONTAINER_WAV;
  }
  if (ext == "flac") {
    return RV_CONTAINER_FLAC;
  }
  if (ext == "opus" || ext == "ogg") {
    return RV_CONTAINER_OPUS;
  }
  return RV_CONTAINER_OTHER;
}

int32_t transcode(const std::string& source, const std::string& target, int32_t format, int32_t option,
                  uint64_t start, uint64_t end, bool fade, bool& created) {
  Decoder input;
  const int32_t status = input.open(source);
  if (status != RV_OK) {
    return status;
  }
  const uint64_t length = input.length();
  if (end == UINT64_MAX) {
    end = length > 0 ? length : UINT64_MAX;
  } else if (length > 0) {
    end = std::min<uint64_t>(end, length);
  }
  if (end != UINT64_MAX && start >= end) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  if (start > 0 && ma_decoder_seek_to_pcm_frame(&input.decoder, start) != MA_SUCCESS) {
    return RV_ERROR_FILE_READ;
  }
  SinkSpec spec;
  spec.format = format;
  spec.option = option;
  spec.sample_rate = input.sampleRate();
  spec.channels = input.channels();
  spec.dither = false;
  spec.total_frames_hint = end == UINT64_MAX ? 0 : end - start;
  int32_t error = RV_OK;
  std::unique_ptr<AudioSink> sink = openAudioSink(target, spec, error);
  created = error != RV_ERROR_INVALID_ARGUMENT && error != RV_ERROR_FILE_OPEN;
  if (!sink) {
    return error;
  }
  const std::size_t channels = input.channels();
  const uint64_t fade_frames =
      fade ? static_cast<uint64_t>(std::max(1.0, std::round(kTrimFadeSeconds * input.sampleRate()))) : 0;
  const uint64_t span = end == UINT64_MAX ? 0 : end - start;
  std::vector<float> buffer(static_cast<std::size_t>(kChunkFrames) * channels);
  uint64_t position = 0;
  bool failed = false;
  for (;;) {
    ma_uint64 want = kChunkFrames;
    if (end != UINT64_MAX) {
      if (position >= span) {
        break;
      }
      want = std::min<ma_uint64>(want, span - position);
    }
    const ma_uint64 got = input.read(buffer.data(), want, failed);
    if (failed) {
      sink->close();
      return RV_ERROR_FILE_READ;
    }
    if (got == 0) {
      break;
    }
    if (fade_frames > 0 && span > 0) {
      for (ma_uint64 f = 0; f < got; ++f) {
        const uint64_t index = position + f;
        float gain = 1.0f;
        if (index < fade_frames) {
          gain = static_cast<float>(index) / static_cast<float>(fade_frames);
        }
        if (span - index <= fade_frames) {
          gain = std::min(gain, static_cast<float>(span - index - 1) / static_cast<float>(fade_frames));
        }
        if (gain < 1.0f) {
          for (std::size_t c = 0; c < channels; ++c) {
            buffer[static_cast<std::size_t>(f) * channels + c] *= std::max(0.0f, gain);
          }
        }
      }
    }
    if (!sink->write(buffer.data(), static_cast<std::size_t>(got))) {
      const bool limit = sink->limitReached();
      sink->close();
      return limit ? RV_ERROR_FILE_LIMIT : RV_ERROR_FILE_WRITE;
    }
    position += got;
  }
  return sink->close() ? RV_OK : RV_ERROR_FILE_WRITE;
}

int32_t runTranscode(const std::string& source, const std::string& target, int32_t format, int32_t option,
                     uint64_t start, uint64_t end, bool fade) {
  if (source.empty() || target.empty() || source == target) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  SinkSpec probe;
  probe.format = format;
  probe.option = option;
  if (validateSinkSpec(probe) != RV_OK) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  bool created = false;
  const int32_t result = transcode(source, target, format, option, start, end, fade, created);
  if (result != RV_OK && created) {
    removeFileUtf8(target);
  }
  return result;
}

}

int32_t exportAudio(const std::string& source_utf8, const std::string& target_utf8, int32_t format, int32_t option) {
  if (format == RV_FORMAT_WAV_S16 || format == RV_FORMAT_WAV_S24 || format == RV_FORMAT_WAV_F32) {
    option = 0;
  }
  return runTranscode(source_utf8, target_utf8, format, option, 0, UINT64_MAX, false);
}

int32_t trimAudio(const std::string& source_utf8, const std::string& target_utf8, uint64_t start_frame,
                  uint64_t end_frame, int32_t format, int32_t option) {
  if (end_frame <= start_frame) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  if (format == RV_FORMAT_WAV_S16 || format == RV_FORMAT_WAV_S24 || format == RV_FORMAT_WAV_F32) {
    option = 0;
  }
  return runTranscode(source_utf8, target_utf8, format, option, start_frame, end_frame, true);
}

int32_t readAudioInfo(const std::string& path_utf8, AudioFileInfo& info) {
  if (path_utf8.empty()) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  Decoder input;
  const int32_t status = input.open(path_utf8);
  if (status != RV_OK) {
    return status;
  }
  info.sample_rate = input.sampleRate();
  info.channels = input.channels();
  info.length_frames = input.length();
  info.container = containerOf(input.decoder, path_utf8);
  return RV_OK;
}

int32_t computeAudioPeaks(const std::string& path_utf8, int32_t buckets, float* out_min, float* out_max) {
  if (path_utf8.empty() || buckets <= 0 || out_min == nullptr || out_max == nullptr) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  Decoder input;
  const int32_t status = input.open(path_utf8);
  if (status != RV_OK) {
    return status;
  }
  std::fill(out_min, out_min + buckets, 0.0f);
  std::fill(out_max, out_max + buckets, 0.0f);
  const uint64_t length = input.length();
  if (length == 0) {
    return RV_OK;
  }
  const std::size_t channels = input.channels();
  std::vector<float> buffer(static_cast<std::size_t>(kChunkFrames) * channels);
  uint64_t position = 0;
  bool failed = false;
  for (;;) {
    const ma_uint64 got = input.read(buffer.data(), kChunkFrames, failed);
    if (failed) {
      return RV_ERROR_FILE_READ;
    }
    if (got == 0) {
      break;
    }
    for (ma_uint64 f = 0; f < got; ++f) {
      const uint64_t index = position + f;
      const int32_t bucket = static_cast<int32_t>(
          std::min<uint64_t>(static_cast<uint64_t>(buckets - 1), index * static_cast<uint64_t>(buckets) / length));
      float low = out_min[bucket];
      float high = out_max[bucket];
      for (std::size_t c = 0; c < channels; ++c) {
        const float v = buffer[static_cast<std::size_t>(f) * channels + c];
        if (std::isfinite(v)) {
          low = std::min(low, v);
          high = std::max(high, v);
        }
      }
      out_min[bucket] = low;
      out_max[bucket] = high;
    }
    position += got;
  }
  return RV_OK;
}

int32_t streamAudioMono(const std::string& path_utf8, const std::function<bool(const float*, std::size_t)>& consume) {
  if (path_utf8.empty()) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  Decoder input;
  const int32_t status = input.open(path_utf8);
  if (status != RV_OK) {
    return status;
  }
  const std::size_t channels = input.channels();
  std::vector<float> buffer(static_cast<std::size_t>(kChunkFrames) * channels);
  std::vector<float> mono(static_cast<std::size_t>(kChunkFrames));
  bool failed = false;
  for (;;) {
    const ma_uint64 got = input.read(buffer.data(), kChunkFrames, failed);
    if (failed) {
      return RV_ERROR_FILE_READ;
    }
    if (got == 0) {
      return RV_OK;
    }
    const float scale = 1.0f / static_cast<float>(channels);
    for (ma_uint64 f = 0; f < got; ++f) {
      float sum = 0.0f;
      for (std::size_t c = 0; c < channels; ++c) {
        sum += buffer[static_cast<std::size_t>(f) * channels + c];
      }
      mono[static_cast<std::size_t>(f)] = std::isfinite(sum) ? sum * scale : 0.0f;
    }
    if (!consume(mono.data(), static_cast<std::size_t>(got))) {
      return RV_ERROR_INVALID_STATE;
    }
  }
}

}
