#pragma once

#include <array>

#include "audio_engine.h"
#include "dsp_common.h"
#include "high_pass.h"

namespace revoice::dsp {

enum class EqBandType { LowShelf, Peak, HighShelf };

struct EqBandSettings {
  float frequency_hz = 1000.0f;
  float gain_db = 0.0f;
  float q = 1.0f;
};

class Equalizer {
 public:
  static constexpr int kBands = RV_EQ_BANDS;
  static constexpr float kSmoothingMs = 20.0f;

  static EqBandType bandType(int band);

  void prepare(float sample_rate, int channels);
  void reset();
  void setEnabled(bool enabled);
  void setBand(int band, float frequency_hz, float gain_db, float q);
  void process(float* interleaved, int frames);

  bool enabled() const { return enabled_; }
  float bypassMix() const { return bypass_.mix(); }
  float magnitudeDb(float frequency_hz) const;
  bool settled() const;

 private:
  struct Band {
    EqBandSettings target;
    EqBandSettings current;
    Biquad coefficients;
  };

  static Biquad design(EqBandType type, const EqBandSettings& settings, float sample_rate);
  void updateBand(int band, bool snap);
  void filterBlock(float* interleaved, int start, int count, bool crossfade);
  void clearState();

  float sample_rate_ = 48000.0f;
  int channels_ = 1;
  bool enabled_ = false;
  float smoothing_ = 0.0f;
  std::array<Band, kBands> bands_{};
  std::array<std::array<std::array<float, 2>, kBands>, RV_MAX_CHANNELS> state_{};
  BypassFader bypass_;
};

}
