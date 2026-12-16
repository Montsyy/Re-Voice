#pragma once

#include <cstdint>
#include <cstddef>
#include <functional>
#include <string>

namespace revoice {

struct AudioFileInfo {
  uint32_t sample_rate = 0;
  uint32_t channels = 0;
  uint64_t length_frames = 0;
  int32_t container = 0;
};

int32_t exportAudio(const std::string& source_utf8, const std::string& target_utf8, int32_t format, int32_t option);
int32_t trimAudio(const std::string& source_utf8, const std::string& target_utf8, uint64_t start_frame,
                  uint64_t end_frame, int32_t format, int32_t option);
int32_t readAudioInfo(const std::string& path_utf8, AudioFileInfo& info);
int32_t computeAudioPeaks(const std::string& path_utf8, int32_t buckets, float* out_min, float* out_max);
int32_t streamAudioMono(const std::string& path_utf8, const std::function<bool(const float*, std::size_t)>& consume);

}
