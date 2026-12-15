#include "audio_export.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <memory>
#include <vector>

#include <FLAC/stream_encoder.h>
#include <ogg/ogg.h>
#include <opus.h>

#include "audio_engine.h"
#include "decoder_util.h"
#include "wav_writer.h"

namespace revoice {

namespace {

constexpr ma_uint64 kChunkFrames = 4096;
constexpr uint32_t kOpusRate = 48000;
constexpr int kOpusFrame = 960;
constexpr int kOpusMaxPacket = 4000;

struct Decoder {
  ma_decoder decoder{};
  bool ready = false;

  ~Decoder() {
    if (ready) {
      ma_decoder_uninit(&decoder);
    }
  }

  int32_t open(const std::string& path, uint32_t sample_rate) {
    ma_decoder_config config = ma_decoder_config_init(ma_format_f32, 0, sample_rate);
    config.resampling.algorithm = ma_resample_algorithm_linear;
    config.resampling.linear.lpfOrder = MA_MAX_FILTER_ORDER;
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

  ma_uint64 read(float* out, ma_uint64 frames, bool& failed) {
    ma_uint64 got = 0;
    const ma_result result = ma_decoder_read_pcm_frames(&decoder, out, frames, &got);
    if (result != MA_SUCCESS && result != MA_AT_END) {
      failed = true;
    }
    return got;
  }
};

int32_t exportWav(const std::string& source, const std::string& target, WavSampleFormat format) {
  Decoder input;
  int32_t status = input.open(source, 0);
  if (status != RV_OK) {
    return status;
  }
  WavWriter writer;
  if (!writer.open(target, input.sampleRate(), static_cast<uint16_t>(input.channels()), format)) {
    return RV_ERROR_FILE_OPEN;
  }
  std::vector<float> buffer(static_cast<std::size_t>(kChunkFrames * input.channels()));
  bool failed = false;
  for (;;) {
    const ma_uint64 got = input.read(buffer.data(), kChunkFrames, failed);
    if (failed) {
      writer.close();
      return RV_ERROR_FILE_READ;
    }
    if (got == 0) {
      break;
    }
    if (!writer.write(buffer.data(), static_cast<std::size_t>(got))) {
      writer.close();
      return writer.limitReached() ? RV_ERROR_FILE_LIMIT : RV_ERROR_FILE_WRITE;
    }
  }
  return writer.close() ? RV_OK : RV_ERROR_FILE_WRITE;
}

struct FlacEncoderDeleter {
  void operator()(FLAC__StreamEncoder* encoder) const { FLAC__stream_encoder_delete(encoder); }
};

int32_t exportFlac(const std::string& source, const std::string& target, int32_t bits) {
  if (bits != 16 && bits != 24) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  Decoder input;
  int32_t status = input.open(source, 0);
  if (status != RV_OK) {
    return status;
  }
  ma_uint64 total_frames = 0;
  if (ma_decoder_get_length_in_pcm_frames(&input.decoder, &total_frames) != MA_SUCCESS) {
    total_frames = 0;
  }
  std::unique_ptr<FLAC__StreamEncoder, FlacEncoderDeleter> encoder(FLAC__stream_encoder_new());
  if (!encoder) {
    return RV_ERROR_OUT_OF_MEMORY;
  }
  FLAC__StreamEncoder* enc = encoder.get();
  FLAC__stream_encoder_set_channels(enc, input.channels());
  FLAC__stream_encoder_set_bits_per_sample(enc, static_cast<uint32_t>(bits));
  FLAC__stream_encoder_set_sample_rate(enc, input.sampleRate());
  FLAC__stream_encoder_set_compression_level(enc, 5);
  FLAC__stream_encoder_set_total_samples_estimate(enc, total_frames);
  std::FILE* file = openFileUtf8(target, true);
  if (file == nullptr) {
    return RV_ERROR_FILE_OPEN;
  }
  if (FLAC__stream_encoder_init_FILE(enc, file, nullptr, nullptr) != FLAC__STREAM_ENCODER_INIT_STATUS_OK) {
    std::fclose(file);
    return RV_ERROR_FILE_OPEN;
  }
  const double scale = bits == 16 ? 32768.0 : 8388608.0;
  const double max_value = scale - 1.0;
  const std::size_t channels = input.channels();
  std::vector<float> buffer(static_cast<std::size_t>(kChunkFrames) * channels);
  std::vector<FLAC__int32> samples(buffer.size());
  bool failed = false;
  bool write_ok = true;
  for (;;) {
    const ma_uint64 got = input.read(buffer.data(), kChunkFrames, failed);
    if (failed || got == 0) {
      break;
    }
    const std::size_t count = static_cast<std::size_t>(got) * channels;
    for (std::size_t i = 0; i < count; ++i) {
      double value = std::nearbyint(static_cast<double>(buffer[i]) * scale);
      if (!std::isfinite(value)) {
        value = 0.0;
      }
      samples[i] = static_cast<FLAC__int32>(std::clamp(value, -scale, max_value));
    }
    if (!FLAC__stream_encoder_process_interleaved(enc, samples.data(), static_cast<uint32_t>(got))) {
      write_ok = false;
      break;
    }
  }
  const bool finished = FLAC__stream_encoder_finish(enc) != 0;
  if (failed) {
    return RV_ERROR_FILE_READ;
  }
  return write_ok && finished ? RV_OK : RV_ERROR_FILE_WRITE;
}

struct OpusEncoderDeleter {
  void operator()(OpusEncoder* encoder) const { opus_encoder_destroy(encoder); }
};

class OggWriter {
 public:
  explicit OggWriter(std::FILE* file) : file_(file) { ogg_stream_init(&stream_, 0x52564F50); }
  ~OggWriter() {
    ogg_stream_clear(&stream_);
    if (file_ != nullptr) {
      std::fclose(file_);
    }
  }

  OggWriter(const OggWriter&) = delete;
  OggWriter& operator=(const OggWriter&) = delete;

  bool packet(const unsigned char* data, long bytes, ogg_int64_t granule, bool bos, bool eos, bool flush) {
    ogg_packet packet{};
    packet.packet = const_cast<unsigned char*>(data);
    packet.bytes = bytes;
    packet.b_o_s = bos ? 1 : 0;
    packet.e_o_s = eos ? 1 : 0;
    packet.granulepos = granule;
    packet.packetno = packet_number_++;
    if (ogg_stream_packetin(&stream_, &packet) != 0) {
      return false;
    }
    ogg_page page;
    if (flush) {
      while (ogg_stream_flush(&stream_, &page) != 0) {
        if (!writePage(page)) {
          return false;
        }
      }
      return true;
    }
    while (ogg_stream_pageout(&stream_, &page) != 0) {
      if (!writePage(page)) {
        return false;
      }
    }
    return true;
  }

  bool close() {
    std::FILE* file = file_;
    file_ = nullptr;
    return file != nullptr && std::fclose(file) == 0;
  }

 private:
  bool writePage(const ogg_page& page) {
    return std::fwrite(page.header, 1, static_cast<std::size_t>(page.header_len), file_) ==
               static_cast<std::size_t>(page.header_len) &&
           std::fwrite(page.body, 1, static_cast<std::size_t>(page.body_len), file_) ==
               static_cast<std::size_t>(page.body_len);
  }

  std::FILE* file_;
  ogg_stream_state stream_{};
  ogg_int64_t packet_number_ = 0;
};

void putLe16(std::vector<unsigned char>& out, uint32_t value) {
  out.push_back(static_cast<unsigned char>(value & 0xFFu));
  out.push_back(static_cast<unsigned char>((value >> 8) & 0xFFu));
}

void putLe32(std::vector<unsigned char>& out, uint32_t value) {
  putLe16(out, value & 0xFFFFu);
  putLe16(out, value >> 16);
}

void putBytes(std::vector<unsigned char>& out, const char* text) {
  out.insert(out.end(), text, text + std::strlen(text));
}

int32_t exportOpus(const std::string& source, const std::string& target, int32_t bitrate_kbps) {
  if (bitrate_kbps < 16 || bitrate_kbps > 320) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  uint32_t original_rate = 0;
  {
    Decoder probe;
    const int32_t status = probe.open(source, 0);
    if (status != RV_OK) {
      return status;
    }
    original_rate = probe.sampleRate();
  }
  Decoder input;
  int32_t status = input.open(source, kOpusRate);
  if (status != RV_OK) {
    return status;
  }
  const int channels = static_cast<int>(input.channels());
  int error = OPUS_OK;
  std::unique_ptr<OpusEncoder, OpusEncoderDeleter> encoder(
      opus_encoder_create(static_cast<opus_int32>(kOpusRate), channels, OPUS_APPLICATION_AUDIO, &error));
  if (!encoder || error != OPUS_OK) {
    return RV_ERROR_OUT_OF_MEMORY;
  }
  opus_encoder_ctl(encoder.get(), OPUS_SET_BITRATE(bitrate_kbps * 1000));
  opus_encoder_ctl(encoder.get(), OPUS_SET_COMPLEXITY(10));
  opus_int32 lookahead = 0;
  opus_encoder_ctl(encoder.get(), OPUS_GET_LOOKAHEAD(&lookahead));
  const ogg_int64_t pre_skip = lookahead;

  std::FILE* file = openFileUtf8(target, true);
  if (file == nullptr) {
    return RV_ERROR_FILE_OPEN;
  }
  OggWriter ogg(file);

  std::vector<unsigned char> head;
  putBytes(head, "OpusHead");
  head.push_back(1);
  head.push_back(static_cast<unsigned char>(channels));
  putLe16(head, static_cast<uint32_t>(pre_skip));
  putLe32(head, original_rate);
  putLe16(head, 0);
  head.push_back(0);
  std::vector<unsigned char> tags;
  putBytes(tags, "OpusTags");
  const char* vendor = opus_get_version_string();
  putLe32(tags, static_cast<uint32_t>(std::strlen(vendor)));
  putBytes(tags, vendor);
  putLe32(tags, 1);
  const char* comment = "ENCODER=Revoice";
  putLe32(tags, static_cast<uint32_t>(std::strlen(comment)));
  putBytes(tags, comment);
  if (!ogg.packet(head.data(), static_cast<long>(head.size()), 0, true, false, true) ||
      !ogg.packet(tags.data(), static_cast<long>(tags.size()), 0, false, false, true)) {
    return RV_ERROR_FILE_WRITE;
  }

  const std::size_t frame_samples = static_cast<std::size_t>(kOpusFrame) * static_cast<std::size_t>(channels);
  std::vector<float> frame(frame_samples);
  std::array<unsigned char, kOpusMaxPacket> packet{};
  ogg_int64_t input_frames = 0;
  ogg_int64_t encoded_frames = 0;
  bool source_done = false;
  bool failed = false;
  for (;;) {
    std::size_t filled = 0;
    if (!source_done) {
      while (filled < static_cast<std::size_t>(kOpusFrame)) {
        const ma_uint64 got = input.read(frame.data() + filled * static_cast<std::size_t>(channels),
                                         static_cast<ma_uint64>(kOpusFrame) - filled, failed);
        if (failed) {
          return RV_ERROR_FILE_READ;
        }
        if (got == 0) {
          source_done = true;
          break;
        }
        filled += static_cast<std::size_t>(got);
      }
      input_frames += static_cast<ogg_int64_t>(filled);
    }
    std::fill(frame.begin() + static_cast<std::ptrdiff_t>(filled * static_cast<std::size_t>(channels)), frame.end(),
              0.0f);
    for (float& sample : frame) {
      if (!std::isfinite(sample)) {
        sample = 0.0f;
      }
    }
    const opus_int32 bytes =
        opus_encode_float(encoder.get(), frame.data(), kOpusFrame, packet.data(), static_cast<opus_int32>(packet.size()));
    if (bytes < 0) {
      return RV_ERROR_UNKNOWN;
    }
    encoded_frames += kOpusFrame;
    const bool last = source_done && encoded_frames >= input_frames + pre_skip;
    const ogg_int64_t granule = last ? input_frames + pre_skip : encoded_frames;
    if (!ogg.packet(packet.data(), bytes, granule, false, last, last)) {
      return RV_ERROR_FILE_WRITE;
    }
    if (last) {
      break;
    }
  }
  return ogg.close() ? RV_OK : RV_ERROR_FILE_WRITE;
}

}

int32_t exportAudio(const std::string& source_utf8, const std::string& target_utf8, int32_t format, int32_t option) {
  if (source_utf8.empty() || target_utf8.empty() || source_utf8 == target_utf8) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  int32_t result = RV_ERROR_INVALID_ARGUMENT;
  switch (format) {
    case RV_EXPORT_WAV_S16:
      result = exportWav(source_utf8, target_utf8, WavSampleFormat::kInt16);
      break;
    case RV_EXPORT_WAV_S24:
      result = exportWav(source_utf8, target_utf8, WavSampleFormat::kInt24);
      break;
    case RV_EXPORT_WAV_F32:
      result = exportWav(source_utf8, target_utf8, WavSampleFormat::kFloat32);
      break;
    case RV_EXPORT_FLAC:
      result = exportFlac(source_utf8, target_utf8, option);
      break;
    case RV_EXPORT_OPUS:
      result = exportOpus(source_utf8, target_utf8, option);
      break;
    default:
      return RV_ERROR_INVALID_ARGUMENT;
  }
  if (result != RV_OK && result != RV_ERROR_INVALID_ARGUMENT && result != RV_ERROR_FILE_READ) {
    removeFileUtf8(target_utf8);
  }
  return result;
}

}
