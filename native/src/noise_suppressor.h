#pragma once

#include <array>
#include <vector>

#include "audio_engine.h"
#include "dsp_common.h"
#include "resampler.h"

struct DenoiseState;

namespace revoice::dsp {

class NoiseSuppressor {
 public:
  static constexpr int kFrameSize = 480;
  static constexpr int kModelDelayFrames = 2;
  static constexpr int kModelDelaySamples = 959;
  static constexpr float kModelRate = 48000.0f;
  static constexpr int kMaxBlockFrames = 4096;

  NoiseSuppressor();
  ~NoiseSuppressor();
  NoiseSuppressor(const NoiseSuppressor&) = delete;
  NoiseSuppressor& operator=(const NoiseSuppressor&) = delete;

  void prepare(float sample_rate, int channels);
  void reset();
  void setParameters(bool enabled, float amount_percent);
  void process(float* interleaved, int frames);

  bool enabled() const { return enabled_; }
  float bypassMix() const { return bypass_.mix(); }
  int latencyFrames() const { return latency_; }
  float voiceProbability() const { return voice_probability_; }
  long long underruns() const { return underruns_; }

 private:
  struct Channel {
    DenoiseState* state = nullptr;
    StreamResampler up;
    StreamResampler down;
    std::vector<float> frame;
    std::vector<float> history;
    std::vector<float> scratch_in;
    std::vector<float> scratch_out;
    std::vector<float> fifo;
    LinearSmoother amount;
    int frame_fill = 0;
    int fifo_read = 0;
    int fifo_count = 0;
  };

  void clearState();
  void runFrame(Channel& channel);
  void pushOutput(Channel& channel, const float* data, int count);

  float sample_rate_ = 48000.0f;
  int channels_ = 1;
  bool enabled_ = false;
  float amount_ = 1.0f;
  int latency_ = 0;
  float voice_probability_ = 0.0f;
  long long underruns_ = 0;
  BypassFader bypass_;
  std::array<Channel, RV_MAX_CHANNELS> channels_state_{};
  std::vector<float> block_buffer_;
  std::vector<float> wet_;
  std::vector<float> rnn_in_;
  std::vector<float> rnn_out_;
};

}
