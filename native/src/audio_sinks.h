#pragma once

#include <cstdint>
#include <memory>
#include <string>

namespace revoice {

class AudioSink {
 public:
  virtual ~AudioSink() = default;
  virtual bool write(const float* interleaved, std::size_t frames) = 0;
  virtual bool checkpoint() = 0;
  virtual bool close() = 0;
  virtual bool limitReached() const { return false; }
  virtual uint64_t framesWritten() const = 0;
};

struct SinkSpec {
  int32_t format = 0;
  int32_t option = 0;
  uint32_t sample_rate = 48000;
  uint32_t channels = 1;
  bool dither = true;
  uint64_t total_frames_hint = 0;
};

int32_t validateSinkSpec(const SinkSpec& spec);
std::unique_ptr<AudioSink> openAudioSink(const std::string& utf8_path, const SinkSpec& spec, int32_t& error);

}
