#include "noise_suppressor.h"

#include <rnnoise.h>

namespace revoice::dsp {

namespace {

constexpr float kPcmScale = 32768.0f;
constexpr float kInvPcmScale = 1.0f / 32768.0f;
constexpr float kAmountRampMs = 20.0f;
constexpr int kLatencyMargin = 64;

}

NoiseSuppressor::NoiseSuppressor() {
  for (Channel& channel : channels_state_) {
    channel.state = rnnoise_create(nullptr);
  }
  prepare(sample_rate_, channels_);
}

NoiseSuppressor::~NoiseSuppressor() {
  for (Channel& channel : channels_state_) {
    if (channel.state != nullptr) {
      rnnoise_destroy(channel.state);
      channel.state = nullptr;
    }
  }
}

void NoiseSuppressor::prepare(float sample_rate, int channels) {
  sample_rate_ = sample_rate;
  channels_ = std::clamp(channels, 1, RV_MAX_CHANNELS);
  const double rate = static_cast<double>(sample_rate_);
  const int frame_at_rate = static_cast<int>(std::ceil(kFrameSize * rate / kModelRate));
  latency_ = frame_at_rate + kLatencyMargin;
  for (Channel& channel : channels_state_) {
    channel.up.prepare(rate, kModelRate, kMaxBlockFrames);
    channel.down.prepare(kModelRate, rate, kFrameSize);
    channel.frame.assign(kFrameSize, 0.0f);
    channel.history.assign(static_cast<std::size_t>(kFrameSize * kModelDelayFrames), 0.0f);
    channel.scratch_in.assign(static_cast<std::size_t>(channel.up.maxOutputFor(kMaxBlockFrames)), 0.0f);
    channel.scratch_out.assign(static_cast<std::size_t>(channel.down.maxOutputFor(kFrameSize)), 0.0f);
    channel.fifo.assign(static_cast<std::size_t>(latency_ + kMaxBlockFrames + frame_at_rate * 2 + 256), 0.0f);
  }
  block_buffer_.assign(static_cast<std::size_t>(kMaxBlockFrames), 0.0f);
  wet_.assign(static_cast<std::size_t>(kMaxBlockFrames * RV_MAX_CHANNELS), 0.0f);
  rnn_in_.assign(kFrameSize, 0.0f);
  rnn_out_.assign(kFrameSize, 0.0f);
  reset();
}

void NoiseSuppressor::clearState() {
  for (Channel& channel : channels_state_) {
    if (channel.state != nullptr) {
      rnnoise_init(channel.state, nullptr);
    }
    channel.up.reset();
    channel.down.reset();
    std::fill(channel.frame.begin(), channel.frame.end(), 0.0f);
    std::fill(channel.history.begin(), channel.history.end(), 0.0f);
    std::fill(channel.fifo.begin(), channel.fifo.end(), 0.0f);
    channel.frame_fill = 0;
    channel.fifo_read = 0;
    channel.fifo_count = latency_;
  }
  voice_probability_ = 0.0f;
}

void NoiseSuppressor::reset() {
  clearState();
  for (Channel& channel : channels_state_) {
    channel.amount.reset(kModelRate, kAmountRampMs, amount_);
  }
  bypass_.reset(sample_rate_, enabled_);
}

void NoiseSuppressor::setParameters(bool enabled, float amount_percent) {
  const float amount = std::clamp(amount_percent * 0.01f, 0.0f, 1.0f);
  if (amount != amount_) {
    amount_ = amount;
    for (Channel& channel : channels_state_) {
      channel.amount.setTarget(amount);
    }
  }
  if (enabled != enabled_) {
    enabled_ = enabled;
    if (enabled && bypass_.isBypassed()) {
      clearState();
    }
    bypass_.setEnabled(enabled);
  }
}

void NoiseSuppressor::pushOutput(Channel& channel, const float* data, int count) {
  const int capacity = static_cast<int>(channel.fifo.size());
  for (int i = 0; i < count; ++i) {
    if (channel.fifo_count >= capacity) {
      return;
    }
    const int index = (channel.fifo_read + channel.fifo_count) % capacity;
    channel.fifo[static_cast<std::size_t>(index)] = data[i];
    ++channel.fifo_count;
  }
}

void NoiseSuppressor::runFrame(Channel& channel) {
  for (int i = 0; i < kFrameSize; ++i) {
    rnn_in_[static_cast<std::size_t>(i)] = channel.frame[static_cast<std::size_t>(i)] * kPcmScale;
  }
  float vad = 0.0f;
  if (channel.state != nullptr) {
    vad = rnnoise_process_frame(channel.state, rnn_out_.data(), rnn_in_.data());
  } else {
    std::copy(rnn_in_.begin(), rnn_in_.end(), rnn_out_.begin());
  }
  if (std::isfinite(vad)) {
    voice_probability_ = std::clamp(vad, 0.0f, 1.0f);
  }
  for (int i = 0; i < kFrameSize; ++i) {
    const float amount = channel.amount.next();
    float wet = rnn_out_[static_cast<std::size_t>(i)] * kInvPcmScale;
    if (!std::isfinite(wet)) {
      wet = 0.0f;
    }
    const int source = i + kFrameSize * kModelDelayFrames - kModelDelaySamples;
    const int history_size = kFrameSize * kModelDelayFrames;
    const float dry = source < history_size ? channel.history[static_cast<std::size_t>(source)]
                                            : channel.frame[static_cast<std::size_t>(source - history_size)];
    rnn_out_[static_cast<std::size_t>(i)] = dry + amount * (wet - dry);
  }
  std::copy(channel.history.begin() + kFrameSize, channel.history.end(), channel.history.begin());
  std::copy(channel.frame.begin(), channel.frame.end(), channel.history.end() - kFrameSize);
  if (channel.down.passthrough()) {
    pushOutput(channel, rnn_out_.data(), kFrameSize);
  } else {
    const int produced = channel.down.process(rnn_out_.data(), kFrameSize, channel.scratch_out.data(),
                                              static_cast<int>(channel.scratch_out.size()));
    pushOutput(channel, channel.scratch_out.data(), produced);
  }
}

void NoiseSuppressor::process(float* interleaved, int frames) {
  if (bypass_.isBypassed()) {
    for (Channel& channel : channels_state_) {
      channel.amount.skip(frames);
    }
    return;
  }
  for (int start = 0; start < frames; start += kMaxBlockFrames) {
    const int count = std::min(kMaxBlockFrames, frames - start);
    float* block = interleaved + start * channels_;
    for (int c = 0; c < channels_; ++c) {
      Channel& channel = channels_state_[static_cast<std::size_t>(c)];
      for (int f = 0; f < count; ++f) {
        block_buffer_[static_cast<std::size_t>(f)] = block[f * channels_ + c];
      }
      const float* upsampled = block_buffer_.data();
      int available = count;
      if (!channel.up.passthrough()) {
        available = channel.up.process(block_buffer_.data(), count, channel.scratch_in.data(),
                                       static_cast<int>(channel.scratch_in.size()));
        upsampled = channel.scratch_in.data();
      }
      int offset = 0;
      while (offset < available) {
        const int take = std::min(kFrameSize - channel.frame_fill, available - offset);
        std::copy(upsampled + offset, upsampled + offset + take, channel.frame.data() + channel.frame_fill);
        channel.frame_fill += take;
        offset += take;
        if (channel.frame_fill == kFrameSize) {
          runFrame(channel);
          channel.frame_fill = 0;
        }
      }
      const int capacity = static_cast<int>(channel.fifo.size());
      for (int f = 0; f < count; ++f) {
        float value = 0.0f;
        if (channel.fifo_count > 0) {
          value = channel.fifo[static_cast<std::size_t>(channel.fifo_read)];
          channel.fifo_read = (channel.fifo_read + 1) % capacity;
          --channel.fifo_count;
        } else {
          ++underruns_;
        }
        wet_[static_cast<std::size_t>(f * channels_ + c)] = value;
      }
    }
    if (bypass_.isActive()) {
      std::copy(wet_.begin(), wet_.begin() + count * channels_, block);
      continue;
    }
    for (int f = 0; f < count; ++f) {
      const float mix = bypass_.next();
      for (int c = 0; c < channels_; ++c) {
        float& sample = block[f * channels_ + c];
        sample += mix * (wet_[static_cast<std::size_t>(f * channels_ + c)] - sample);
      }
    }
  }
}

}
