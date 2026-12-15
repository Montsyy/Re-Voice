#include "wav_writer.h"

#include <algorithm>
#include <cmath>
#include <cstring>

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

constexpr uint16_t kFormatPcm = 1;
constexpr uint16_t kFormatIeeeFloat = 3;
constexpr std::size_t kFileBufferBytes = 1u << 16;

void putU16(std::vector<uint8_t>& out, uint16_t v) {
  out.push_back(static_cast<uint8_t>(v & 0xFFu));
  out.push_back(static_cast<uint8_t>((v >> 8) & 0xFFu));
}

void putU32(std::vector<uint8_t>& out, uint32_t v) {
  for (int i = 0; i < 4; ++i) {
    out.push_back(static_cast<uint8_t>((v >> (8 * i)) & 0xFFu));
  }
}

void putTag(std::vector<uint8_t>& out, const char* tag) {
  out.insert(out.end(), tag, tag + 4);
}

bool writeU32At(std::FILE* file, long offset, uint32_t value) {
  uint8_t bytes[4];
  for (int i = 0; i < 4; ++i) {
    bytes[i] = static_cast<uint8_t>((value >> (8 * i)) & 0xFFu);
  }
  return std::fseek(file, offset, SEEK_SET) == 0 && std::fwrite(bytes, 1, 4, file) == 4;
}

std::FILE* openForWriting(const std::string& utf8_path) {
#if defined(_WIN32)
  const int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8_path.c_str(), -1, nullptr, 0);
  if (length <= 0) {
    return nullptr;
  }
  std::wstring wide(static_cast<std::size_t>(length), L'\0');
  if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8_path.c_str(), -1, wide.data(), length) <= 0) {
    return nullptr;
  }
  return _wfopen(wide.c_str(), L"wb");
#else
  return std::fopen(utf8_path.c_str(), "wb");
#endif
}

}

WavWriter::~WavWriter() {
  close();
}

bool WavWriter::open(const std::string& utf8_path, uint32_t sample_rate, uint16_t channels, WavSampleFormat format) {
  close();
  if (utf8_path.empty() || sample_rate == 0 || channels == 0) {
    return false;
  }
  file_ = openForWriting(utf8_path);
  if (file_ == nullptr) {
    return false;
  }
  file_buffer_.assign(kFileBufferBytes, 0);
  std::setvbuf(file_, file_buffer_.data(), _IOFBF, file_buffer_.size());

  sample_rate_ = sample_rate;
  channels_ = channels;
  format_ = format;
  bytes_per_sample_ = format == WavSampleFormat::kInt16 ? 2 : (format == WavSampleFormat::kInt24 ? 3 : 4);
  block_align_ = static_cast<uint16_t>(bytes_per_sample_ * channels_);
  data_bytes_ = 0;
  limit_reached_ = false;
  io_error_ = false;
  if (!writeHeader()) {
    std::fclose(file_);
    file_ = nullptr;
    return false;
  }
  return true;
}

bool WavWriter::writeHeader() {
  const bool is_float = format_ == WavSampleFormat::kFloat32;
  const uint32_t fmt_size = is_float ? 18u : 16u;
  const uint32_t data_size = static_cast<uint32_t>(data_bytes_);
  std::vector<uint8_t> header;
  header.reserve(64);
  putTag(header, "RIFF");
  putU32(header, 0);
  putTag(header, "WAVE");
  putTag(header, "fmt ");
  putU32(header, fmt_size);
  putU16(header, is_float ? kFormatIeeeFloat : kFormatPcm);
  putU16(header, channels_);
  putU32(header, sample_rate_);
  putU32(header, sample_rate_ * block_align_);
  putU16(header, block_align_);
  putU16(header, static_cast<uint16_t>(bytes_per_sample_ * 8));
  if (is_float) {
    putU16(header, 0);
    putTag(header, "fact");
    putU32(header, 4);
    fact_offset_ = static_cast<uint32_t>(header.size());
    putU32(header, static_cast<uint32_t>(framesWritten()));
  } else {
    fact_offset_ = 0;
  }
  putTag(header, "data");
  data_size_offset_ = static_cast<uint32_t>(header.size());
  putU32(header, data_size);
  header_bytes_ = static_cast<uint32_t>(header.size());

  const uint32_t riff_size = header_bytes_ - 8u + data_size;
  for (int i = 0; i < 4; ++i) {
    header[4 + static_cast<std::size_t>(i)] = static_cast<uint8_t>((riff_size >> (8 * i)) & 0xFFu);
  }
  return std::fwrite(header.data(), 1, header.size(), file_) == header.size();
}

float WavWriter::nextDither() {
  dither_state_ ^= dither_state_ << 13;
  dither_state_ ^= dither_state_ >> 17;
  dither_state_ ^= dither_state_ << 5;
  return static_cast<float>(dither_state_ >> 8) * (1.0f / 16777216.0f);
}

bool WavWriter::write(const float* interleaved, std::size_t frames) {
  if (file_ == nullptr || io_error_) {
    return false;
  }
  if (limit_reached_) {
    return false;
  }
  const uint64_t remaining_frames = (kMaxDataBytes - data_bytes_) / block_align_;
  bool truncated = false;
  if (frames > remaining_frames) {
    frames = static_cast<std::size_t>(remaining_frames);
    truncated = true;
  }
  const std::size_t samples = frames * channels_;
  const std::size_t bytes = samples * bytes_per_sample_;
  if (bytes > 0) {
    scratch_.resize(bytes);
    uint8_t* out = scratch_.data();
    switch (format_) {
      case WavSampleFormat::kInt16:
        for (std::size_t i = 0; i < samples; ++i) {
          const float dither = nextDither() - nextDither();
          const float scaled = interleaved[i] * 32767.0f + dither;
          const long q = std::lrint(std::clamp(scaled, -32768.0f, 32767.0f));
          const uint16_t u = static_cast<uint16_t>(static_cast<int16_t>(q));
          out[2 * i] = static_cast<uint8_t>(u & 0xFFu);
          out[2 * i + 1] = static_cast<uint8_t>((u >> 8) & 0xFFu);
        }
        break;
      case WavSampleFormat::kInt24:
        for (std::size_t i = 0; i < samples; ++i) {
          const float scaled = interleaved[i] * 8388607.0f;
          const long q = std::lrint(std::clamp(scaled, -8388608.0f, 8388607.0f));
          const uint32_t u = static_cast<uint32_t>(static_cast<int32_t>(q));
          out[3 * i] = static_cast<uint8_t>(u & 0xFFu);
          out[3 * i + 1] = static_cast<uint8_t>((u >> 8) & 0xFFu);
          out[3 * i + 2] = static_cast<uint8_t>((u >> 16) & 0xFFu);
        }
        break;
      case WavSampleFormat::kFloat32:
        for (std::size_t i = 0; i < samples; ++i) {
          uint32_t u = 0;
          std::memcpy(&u, &interleaved[i], sizeof(u));
          out[4 * i] = static_cast<uint8_t>(u & 0xFFu);
          out[4 * i + 1] = static_cast<uint8_t>((u >> 8) & 0xFFu);
          out[4 * i + 2] = static_cast<uint8_t>((u >> 16) & 0xFFu);
          out[4 * i + 3] = static_cast<uint8_t>((u >> 24) & 0xFFu);
        }
        break;
    }
    if (std::fwrite(out, 1, bytes, file_) != bytes) {
      io_error_ = true;
      return false;
    }
    data_bytes_ += bytes;
  }
  if (truncated) {
    limit_reached_ = true;
    return false;
  }
  return true;
}

bool WavWriter::updateHeader() {
  if (file_ == nullptr) {
    return false;
  }
  const uint32_t data_size = static_cast<uint32_t>(data_bytes_);
  const uint32_t riff_size = header_bytes_ - 8u + data_size;
  bool ok = std::fflush(file_) == 0;
  ok = ok && writeU32At(file_, static_cast<long>(riff_size_offset_), riff_size);
  ok = ok && writeU32At(file_, static_cast<long>(data_size_offset_), data_size);
  if (fact_offset_ != 0) {
    ok = ok && writeU32At(file_, static_cast<long>(fact_offset_), static_cast<uint32_t>(framesWritten()));
  }
  ok = ok && std::fseek(file_, 0, SEEK_END) == 0;
  ok = ok && std::fflush(file_) == 0;
  if (!ok) {
    io_error_ = true;
  }
  return ok;
}

bool WavWriter::close() {
  if (file_ == nullptr) {
    return true;
  }
  bool ok = !io_error_;
  uint32_t pad_bytes = 0;
  if (!io_error_ && (data_bytes_ & 1u) != 0u) {
    const uint8_t pad = 0;
    if (std::fwrite(&pad, 1, 1, file_) == 1) {
      pad_bytes = 1;
    } else {
      ok = false;
    }
  }
  const uint32_t data_size = static_cast<uint32_t>(data_bytes_);
  const uint32_t riff_size = header_bytes_ - 8u + data_size + pad_bytes;
  bool header_ok = std::fflush(file_) == 0;
  header_ok = writeU32At(file_, static_cast<long>(riff_size_offset_), riff_size) && header_ok;
  header_ok = writeU32At(file_, static_cast<long>(data_size_offset_), data_size) && header_ok;
  if (fact_offset_ != 0) {
    header_ok = writeU32At(file_, static_cast<long>(fact_offset_), static_cast<uint32_t>(framesWritten())) && header_ok;
  }
  ok = header_ok && ok;
  ok = std::fclose(file_) == 0 && ok;
  file_ = nullptr;
  file_buffer_.clear();
  file_buffer_.shrink_to_fit();
  return ok;
}

}
