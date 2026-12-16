#include "audio_sinks.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <vector>

#include <FLAC/stream_encoder.h>
#include <ogg/ogg.h>
#include <opus.h>

#include "audio_engine.h"
#include "file_util.h"
#include "resampler.h"
#include "wav_writer.h"

namespace revoice {

namespace {

constexpr uint32_t kOpusRate = 48000;
constexpr int kOpusFrame = 960;
constexpr int kOpusMaxPacket = 4000;
constexpr std::size_t kSinkChunk = 4096;

class WavSink final : public AudioSink {
 public:
  bool open(const std::string& path, const SinkSpec& spec, WavSampleFormat format) {
    writer_.setExactConversion(!spec.dither);
    return writer_.open(path, spec.sample_rate, static_cast<uint16_t>(spec.channels), format);
  }
  bool write(const float* interleaved, std::size_t frames) override { return writer_.write(interleaved, frames); }
  bool checkpoint() override { return writer_.updateHeader(); }
  bool close() override { return writer_.close(); }
  bool limitReached() const override { return writer_.limitReached(); }
  uint64_t framesWritten() const override { return writer_.framesWritten(); }

 private:
  WavWriter writer_;
};

struct FlacEncoderDeleter {
  void operator()(FLAC__StreamEncoder* encoder) const { FLAC__stream_encoder_delete(encoder); }
};

class FlacSink final : public AudioSink {
 public:
  ~FlacSink() override { close(); }

  int32_t open(const std::string& path, const SinkSpec& spec) {
    bits_ = spec.option;
    channels_ = spec.channels;
    dither_ = spec.dither && bits_ == 16;
    encoder_.reset(FLAC__stream_encoder_new());
    if (!encoder_) {
      return RV_ERROR_OUT_OF_MEMORY;
    }
    FLAC__StreamEncoder* enc = encoder_.get();
    FLAC__stream_encoder_set_channels(enc, channels_);
    FLAC__stream_encoder_set_bits_per_sample(enc, static_cast<uint32_t>(bits_));
    FLAC__stream_encoder_set_sample_rate(enc, spec.sample_rate);
    FLAC__stream_encoder_set_compression_level(enc, 5);
    FLAC__stream_encoder_set_total_samples_estimate(enc, spec.total_frames_hint);
    std::FILE* file = openFileUtf8(path, true);
    if (file == nullptr) {
      encoder_.reset();
      return RV_ERROR_FILE_OPEN;
    }
    if (FLAC__stream_encoder_init_FILE(enc, file, nullptr, nullptr) != FLAC__STREAM_ENCODER_INIT_STATUS_OK) {
      std::fclose(file);
      encoder_.reset();
      return RV_ERROR_FILE_OPEN;
    }
    scale_ = bits_ == 16 ? 32768.0 : 8388608.0;
    samples_.assign(kSinkChunk * channels_, 0);
    open_ = true;
    return RV_OK;
  }

  bool write(const float* interleaved, std::size_t frames) override {
    if (!open_ || failed_) {
      return false;
    }
    const double max_value = scale_ - 1.0;
    std::size_t offset = 0;
    while (offset < frames) {
      const std::size_t n = std::min(kSinkChunk, frames - offset);
      const std::size_t count = n * channels_;
      const float* source = interleaved + offset * channels_;
      for (std::size_t i = 0; i < count; ++i) {
        double value = static_cast<double>(source[i]) * scale_;
        if (dither_) {
          value += nextDither();
        }
        value = std::nearbyint(value);
        if (!std::isfinite(value)) {
          value = 0.0;
        }
        samples_[i] = static_cast<FLAC__int32>(std::clamp(value, -scale_, max_value));
      }
      if (!FLAC__stream_encoder_process_interleaved(encoder_.get(), samples_.data(), static_cast<uint32_t>(n))) {
        failed_ = true;
        return false;
      }
      frames_ += n;
      offset += n;
    }
    return true;
  }

  bool checkpoint() override { return open_ && !failed_; }

  bool close() override {
    if (!open_) {
      return !failed_;
    }
    open_ = false;
    const bool finished = FLAC__stream_encoder_finish(encoder_.get()) != 0;
    encoder_.reset();
    return finished && !failed_;
  }

  uint64_t framesWritten() const override { return frames_; }

 private:
  double nextDither() {
    auto next = [this]() {
      dither_state_ ^= dither_state_ << 13;
      dither_state_ ^= dither_state_ >> 17;
      dither_state_ ^= dither_state_ << 5;
      return static_cast<double>(dither_state_) / 4294967296.0;
    };
    return next() - next();
  }

  std::unique_ptr<FLAC__StreamEncoder, FlacEncoderDeleter> encoder_;
  std::vector<FLAC__int32> samples_;
  double scale_ = 32768.0;
  int32_t bits_ = 16;
  uint32_t channels_ = 1;
  uint64_t frames_ = 0;
  uint32_t dither_state_ = 0x2545F491u;
  bool dither_ = false;
  bool open_ = false;
  bool failed_ = false;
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

struct OpusEncoderDeleter {
  void operator()(OpusEncoder* encoder) const { opus_encoder_destroy(encoder); }
};

class OpusSink final : public AudioSink {
 public:
  ~OpusSink() override {
    if (stream_ready_) {
      ogg_stream_clear(&stream_);
    }
    if (file_ != nullptr) {
      std::fclose(file_);
    }
  }

  int32_t open(const std::string& path, const SinkSpec& spec) {
    channels_ = static_cast<int>(spec.channels);
    input_rate_ = spec.sample_rate;
    int error = OPUS_OK;
    encoder_.reset(opus_encoder_create(static_cast<opus_int32>(kOpusRate), channels_, OPUS_APPLICATION_AUDIO, &error));
    if (!encoder_ || error != OPUS_OK) {
      return RV_ERROR_OUT_OF_MEMORY;
    }
    opus_encoder_ctl(encoder_.get(), OPUS_SET_BITRATE(spec.option * 1000));
    opus_encoder_ctl(encoder_.get(), OPUS_SET_COMPLEXITY(10));
    opus_int32 lookahead = 0;
    opus_encoder_ctl(encoder_.get(), OPUS_GET_LOOKAHEAD(&lookahead));
    for (int c = 0; c < channels_; ++c) {
      resamplers_[static_cast<std::size_t>(c)].prepare(static_cast<double>(input_rate_), kOpusRate,
                                                       static_cast<int>(kSinkChunk));
    }
    const dsp::StreamResampler& first = resamplers_[0];
    resampler_delay_ = first.passthrough()
                           ? 0
                           : static_cast<ogg_int64_t>(std::lround((dsp::StreamResampler::kTaps / 2 + 1) / first.ratio()));
    pre_skip_ = lookahead + resampler_delay_;
    planar_in_.assign(kSinkChunk, 0.0f);
    planar_out_.assign(static_cast<std::size_t>(first.maxOutputFor(static_cast<int>(kSinkChunk))), 0.0f);
    resampled_.assign(planar_out_.size() * static_cast<std::size_t>(channels_), 0.0f);
    frame_.assign(static_cast<std::size_t>(kOpusFrame * channels_), 0.0f);
    file_ = openFileUtf8(path, true);
    if (file_ == nullptr) {
      return RV_ERROR_FILE_OPEN;
    }
    if (ogg_stream_init(&stream_, 0x52564F50) != 0) {
      return RV_ERROR_OUT_OF_MEMORY;
    }
    stream_ready_ = true;
    std::vector<unsigned char> head;
    putBytes(head, "OpusHead");
    head.push_back(1);
    head.push_back(static_cast<unsigned char>(channels_));
    putLe16(head, static_cast<uint32_t>(pre_skip_));
    putLe32(head, input_rate_);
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
    if (!packet(head.data(), static_cast<long>(head.size()), 0, true, false, true) ||
        !packet(tags.data(), static_cast<long>(tags.size()), 0, false, false, true)) {
      return RV_ERROR_FILE_WRITE;
    }
    open_ = true;
    return RV_OK;
  }

  bool write(const float* interleaved, std::size_t frames) override {
    if (!open_ || failed_) {
      return false;
    }
    std::size_t offset = 0;
    while (offset < frames) {
      const std::size_t n = std::min(kSinkChunk, frames - offset);
      if (!push(interleaved + offset * static_cast<std::size_t>(channels_), n)) {
        failed_ = true;
        return false;
      }
      input_frames_ += n;
      offset += n;
    }
    return true;
  }

  bool checkpoint() override {
    if (!open_ || failed_) {
      return false;
    }
    ogg_page page;
    while (ogg_stream_flush(&stream_, &page) != 0) {
      if (!writePage(page)) {
        failed_ = true;
        return false;
      }
    }
    return std::fflush(file_) == 0;
  }

  bool close() override {
    if (!open_) {
      return !failed_;
    }
    open_ = false;
    bool ok = !failed_;
    if (ok) {
      const ogg_int64_t target_samples =
          static_cast<ogg_int64_t>(std::llround(static_cast<double>(input_frames_) * kOpusRate / input_rate_));
      const ogg_int64_t final_granule = target_samples + pre_skip_;
      constexpr std::size_t kFlushStep = 16;
      std::vector<float> silence(kFlushStep * static_cast<std::size_t>(channels_), 0.0f);
      int guard = 0;
      while (ok && resampled_total_ < target_samples + resampler_delay_ && guard < 4096) {
        ok = push(silence.data(), kFlushStep);
        ++guard;
      }
      while (ok && encoded_ < final_granule) {
        ok = encodeFrame(final_granule, true);
      }
      if (ok && encoded_ == 0) {
        ok = encodeFrame(final_granule, true);
      }
    }
    ogg_stream_clear(&stream_);
    stream_ready_ = false;
    std::FILE* file = file_;
    file_ = nullptr;
    const bool closed = file != nullptr && std::fclose(file) == 0;
    return ok && closed;
  }

  uint64_t framesWritten() const override { return input_frames_; }

 private:
  bool push(const float* interleaved, std::size_t frames) {
    int produced = 0;
    for (int c = 0; c < channels_; ++c) {
      for (std::size_t f = 0; f < frames; ++f) {
        planar_in_[f] = interleaved[f * static_cast<std::size_t>(channels_) + static_cast<std::size_t>(c)];
      }
      dsp::StreamResampler& resampler = resamplers_[static_cast<std::size_t>(c)];
      produced = resampler.process(planar_in_.data(), static_cast<int>(frames), planar_out_.data(),
                                   static_cast<int>(planar_out_.size()));
      for (int f = 0; f < produced; ++f) {
        resampled_[static_cast<std::size_t>(f * channels_ + c)] = planar_out_[static_cast<std::size_t>(f)];
      }
    }
    int offset = 0;
    while (offset < produced) {
      const int take = std::min(kOpusFrame - frame_fill_, produced - offset);
      std::copy(resampled_.begin() + offset * channels_, resampled_.begin() + (offset + take) * channels_,
                frame_.begin() + frame_fill_ * channels_);
      frame_fill_ += take;
      offset += take;
      if (frame_fill_ == kOpusFrame) {
        if (!encodeFrame(-1, false)) {
          return false;
        }
      }
    }
    resampled_total_ += produced;
    return true;
  }

  bool encodeFrame(ogg_int64_t final_granule, bool finishing) {
    if (finishing && frame_fill_ < kOpusFrame) {
      std::fill(frame_.begin() + frame_fill_ * channels_, frame_.end(), 0.0f);
    }
    for (float& sample : frame_) {
      if (!std::isfinite(sample)) {
        sample = 0.0f;
      }
    }
    const opus_int32 bytes = opus_encode_float(encoder_.get(), frame_.data(), kOpusFrame, packet_.data(),
                                               static_cast<opus_int32>(packet_.size()));
    frame_fill_ = 0;
    if (bytes < 0) {
      return false;
    }
    encoded_ += kOpusFrame;
    const bool last = finishing && encoded_ >= final_granule;
    const ogg_int64_t granule = last ? final_granule : encoded_;
    return packet(packet_.data(), bytes, granule, false, last, last);
  }

  bool packet(const unsigned char* data, long bytes, ogg_int64_t granule, bool bos, bool eos, bool flush) {
    ogg_packet op{};
    op.packet = const_cast<unsigned char*>(data);
    op.bytes = bytes;
    op.b_o_s = bos ? 1 : 0;
    op.e_o_s = eos ? 1 : 0;
    op.granulepos = granule;
    op.packetno = packet_number_++;
    if (ogg_stream_packetin(&stream_, &op) != 0) {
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

  bool writePage(const ogg_page& page) {
    return std::fwrite(page.header, 1, static_cast<std::size_t>(page.header_len), file_) ==
               static_cast<std::size_t>(page.header_len) &&
           std::fwrite(page.body, 1, static_cast<std::size_t>(page.body_len), file_) ==
               static_cast<std::size_t>(page.body_len);
  }

  std::unique_ptr<OpusEncoder, OpusEncoderDeleter> encoder_;
  std::array<dsp::StreamResampler, RV_MAX_CHANNELS> resamplers_{};
  std::vector<float> planar_in_;
  std::vector<float> planar_out_;
  std::vector<float> resampled_;
  std::vector<float> frame_;
  std::array<unsigned char, kOpusMaxPacket> packet_{};
  ogg_stream_state stream_{};
  std::FILE* file_ = nullptr;
  int channels_ = 1;
  uint32_t input_rate_ = 48000;
  int frame_fill_ = 0;
  ogg_int64_t pre_skip_ = 0;
  ogg_int64_t resampler_delay_ = 0;
  ogg_int64_t encoded_ = 0;
  ogg_int64_t resampled_total_ = 0;
  ogg_int64_t packet_number_ = 0;
  uint64_t input_frames_ = 0;
  bool stream_ready_ = false;
  bool open_ = false;
  bool failed_ = false;
};

}

int32_t validateSinkSpec(const SinkSpec& spec) {
  if (spec.channels < 1 || spec.channels > RV_MAX_CHANNELS || spec.sample_rate < 8000 || spec.sample_rate > 192000) {
    return RV_ERROR_INVALID_ARGUMENT;
  }
  switch (spec.format) {
    case RV_FORMAT_WAV_S16:
    case RV_FORMAT_WAV_S24:
    case RV_FORMAT_WAV_F32:
      return RV_OK;
    case RV_FORMAT_FLAC:
      return spec.option == 16 || spec.option == 24 ? RV_OK : RV_ERROR_INVALID_ARGUMENT;
    case RV_FORMAT_OPUS:
      return spec.option >= 6 && spec.option <= 320 ? RV_OK : RV_ERROR_INVALID_ARGUMENT;
    default:
      return RV_ERROR_INVALID_ARGUMENT;
  }
}

std::unique_ptr<AudioSink> openAudioSink(const std::string& utf8_path, const SinkSpec& spec, int32_t& error) {
  error = validateSinkSpec(spec);
  if (error != RV_OK) {
    return nullptr;
  }
  switch (spec.format) {
    case RV_FORMAT_WAV_S16:
    case RV_FORMAT_WAV_S24:
    case RV_FORMAT_WAV_F32: {
      auto sink = std::make_unique<WavSink>();
      const WavSampleFormat format = spec.format == RV_FORMAT_WAV_S16   ? WavSampleFormat::kInt16
                                     : spec.format == RV_FORMAT_WAV_S24 ? WavSampleFormat::kInt24
                                                                        : WavSampleFormat::kFloat32;
      if (!sink->open(utf8_path, spec, format)) {
        error = RV_ERROR_FILE_OPEN;
        return nullptr;
      }
      return sink;
    }
    case RV_FORMAT_FLAC: {
      auto sink = std::make_unique<FlacSink>();
      error = sink->open(utf8_path, spec);
      return error == RV_OK ? std::move(sink) : nullptr;
    }
    case RV_FORMAT_OPUS: {
      auto sink = std::make_unique<OpusSink>();
      error = sink->open(utf8_path, spec);
      return error == RV_OK ? std::unique_ptr<AudioSink>(std::move(sink)) : nullptr;
    }
    default:
      error = RV_ERROR_INVALID_ARGUMENT;
      return nullptr;
  }
}

}
