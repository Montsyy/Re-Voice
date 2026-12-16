#pragma once

#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

namespace revoice {

enum class WavSampleFormat { kInt16, kInt24, kFloat32 };

class WavWriter {
 public:
  static constexpr uint64_t kMaxDataBytes = 0xFFFFFFFFull - 256ull;

  WavWriter() = default;
  ~WavWriter();

  WavWriter(const WavWriter&) = delete;
  WavWriter& operator=(const WavWriter&) = delete;

  bool open(const std::string& utf8_path, uint32_t sample_rate, uint16_t channels, WavSampleFormat format);
  bool write(const float* interleaved, std::size_t frames);
  bool updateHeader();
  void setExactConversion(bool exact) { exact_ = exact; }
  bool close();

  bool isOpen() const { return file_ != nullptr; }
  bool limitReached() const { return limit_reached_; }
  uint64_t framesWritten() const { return block_align_ == 0 ? 0 : data_bytes_ / block_align_; }
  uint64_t dataBytes() const { return data_bytes_; }
  uint32_t headerBytes() const { return header_bytes_; }

 private:
  bool writeHeader();
  float nextDither();

  std::FILE* file_ = nullptr;
  uint32_t sample_rate_ = 0;
  uint16_t channels_ = 0;
  WavSampleFormat format_ = WavSampleFormat::kInt16;
  uint16_t bytes_per_sample_ = 2;
  uint16_t block_align_ = 0;
  uint32_t header_bytes_ = 0;
  uint32_t riff_size_offset_ = 4;
  uint32_t data_size_offset_ = 0;
  uint32_t fact_offset_ = 0;
  uint64_t data_bytes_ = 0;
  bool limit_reached_ = false;
  bool io_error_ = false;
  bool exact_ = false;
  uint32_t dither_state_ = 0x9E3779B9u;
  std::vector<uint8_t> scratch_;
  std::vector<char> file_buffer_;
};

}
