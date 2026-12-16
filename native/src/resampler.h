#pragma once

#include <vector>

namespace revoice::dsp {

class StreamResampler {
 public:
  static constexpr int kTaps = 64;
  static constexpr int kPhases = 256;

  void prepare(double input_rate, double output_rate, int max_input_block);
  void reset();
  int process(const float* input, int input_count, float* output, int output_capacity);
  int maxOutputFor(int input_count) const;
  bool passthrough() const { return passthrough_; }
  double ratio() const { return step_; }

 private:
  std::vector<float> table_;
  std::vector<float> buffer_;
  double step_ = 1.0;
  double position_ = 0.0;
  int filled_ = 0;
  bool passthrough_ = true;
};

}
