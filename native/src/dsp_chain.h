#pragma once

#include <array>
#include <atomic>

#include "audio_engine.h"
#include "compressor.h"
#include "dsp_common.h"
#include "equalizer.h"
#include "gain.h"
#include "high_pass.h"
#include "noise_gate.h"
#include "noise_suppressor.h"

namespace revoice::dsp {

struct ParamSpec {
  float min_value;
  float max_value;
  float default_value;
};

const ParamSpec* findParamSpec(int id);

class ParameterBank {
 public:
  ParameterBank();

  bool set(int id, float value);
  float get(int id) const;
  void resetToDefaults();

 private:
  std::array<std::atomic<float>, RV_PARAM_COUNT> values_;
};

struct MeterSnapshot {
  float input_peak_db = kSilenceDb;
  float input_rms_db = kSilenceDb;
  float output_peak_db = kSilenceDb;
  float output_rms_db = kSilenceDb;
  float gate_gain_db = 0.0f;
  float compressor_reduction_db = 0.0f;
  float voice_probability = 0.0f;
  bool gate_open = false;
  bool clipped = false;
};

class LevelMeter {
 public:
  static constexpr float kPeakFallDbPerSecond = 20.0f;
  static constexpr float kRmsWindowMs = 300.0f;

  void prepare(float sample_rate);
  void reset();
  bool process(const float* interleaved, int frames, int channels);

  float peakDb() const { return gainToDb(peak_); }
  float rmsDb() const { return powerToDb(mean_square_); }

 private:
  float peak_ = 0.0f;
  float mean_square_ = 0.0f;
  float peak_decay_ = 0.0f;
  float rms_coeff_ = 0.0f;
};

class DspChain {
 public:
  DspChain();

  void prepare(float sample_rate, int channels);
  void prepare(float sample_rate, int channels, const ParameterBank& params);
  void reset();
  void process(float* interleaved, int frames, const ParameterBank& params);

  MeterSnapshot meters() const;
  const HighPassFilter& highPass() const { return high_pass_; }
  const NoiseSuppressor& noiseSuppressor() const { return noise_suppressor_; }
  const Gain& gain() const { return gain_; }
  const NoiseGate& gate() const { return gate_; }
  const Equalizer& equalizer() const { return equalizer_; }
  const Compressor& compressor() const { return compressor_; }
  void resetClip();

  float sampleRate() const { return sample_rate_; }
  int channels() const { return channels_; }

 private:
  void applyParameters(const ParameterBank& params);
  void publishMeters(bool clipped);

  float sample_rate_ = 48000.0f;
  int channels_ = 1;
  HighPassFilter high_pass_;
  Gain gain_;
  NoiseSuppressor noise_suppressor_;
  NoiseGate gate_;
  Equalizer equalizer_;
  Compressor compressor_;
  LevelMeter input_meter_;
  LevelMeter output_meter_;

  std::atomic<float> input_peak_db_{kSilenceDb};
  std::atomic<float> input_rms_db_{kSilenceDb};
  std::atomic<float> output_peak_db_{kSilenceDb};
  std::atomic<float> output_rms_db_{kSilenceDb};
  std::atomic<float> gate_gain_db_{0.0f};
  std::atomic<float> compressor_reduction_db_{0.0f};
  std::atomic<float> voice_probability_{0.0f};
  std::atomic<bool> gate_open_{false};
  std::atomic<bool> clipped_{false};
};

}
