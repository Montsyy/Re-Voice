#include "resampler.h"

#include <algorithm>
#include <cmath>

namespace revoice::dsp {

namespace {

constexpr double kPi = 3.14159265358979323846;

constexpr double kKaiserBeta = 8.6;

double besselI0(double x) {
  double sum = 1.0;
  double term = 1.0;
  const double half = x * 0.5;
  for (int k = 1; k < 40; ++k) {
    term *= (half / k) * (half / k);
    sum += term;
    if (term < sum * 1.0e-12) {
      break;
    }
  }
  return sum;
}

double kaiser(double x) {
  const double r = 2.0 * x - 1.0;
  const double inside = std::max(0.0, 1.0 - r * r);
  return besselI0(kKaiserBeta * std::sqrt(inside)) / besselI0(kKaiserBeta);
}

}

void StreamResampler::prepare(double input_rate, double output_rate, int max_input_block) {
  step_ = input_rate / output_rate;
  passthrough_ = std::fabs(step_ - 1.0) < 1.0e-12;
  const double cutoff = 0.9 * std::min(1.0, output_rate / input_rate);
  table_.assign(static_cast<std::size_t>((kPhases + 1) * kTaps), 0.0f);
  constexpr int half = kTaps / 2;
  for (int phase = 0; phase <= kPhases; ++phase) {
    const double frac = static_cast<double>(phase) / kPhases;
    double sum = 0.0;
    for (int k = 0; k < kTaps; ++k) {
      const double t = static_cast<double>(k - half + 1) - frac;
      const double x = kPi * cutoff * t;
      const double sinc = std::fabs(t) < 1.0e-12 ? 1.0 : std::sin(x) / x;
      const double w = kaiser((t + half) / kTaps);
      const double v = cutoff * sinc * w;
      table_[static_cast<std::size_t>(phase * kTaps + k)] = static_cast<float>(v);
      sum += v;
    }
    for (int k = 0; k < kTaps; ++k) {
      table_[static_cast<std::size_t>(phase * kTaps + k)] =
          static_cast<float>(table_[static_cast<std::size_t>(phase * kTaps + k)] / sum);
    }
  }
  buffer_.assign(static_cast<std::size_t>(kTaps + std::max(1, max_input_block) + 4), 0.0f);
  reset();
}

void StreamResampler::reset() {
  std::fill(buffer_.begin(), buffer_.end(), 0.0f);
  filled_ = kTaps;
  position_ = static_cast<double>(kTaps / 2 - 1);
}

int StreamResampler::maxOutputFor(int input_count) const {
  if (passthrough_) {
    return input_count;
  }
  return static_cast<int>(std::ceil(static_cast<double>(input_count) / step_)) + 2;
}

int StreamResampler::process(const float* input, int input_count, float* output, int output_capacity) {
  if (passthrough_) {
    const int n = std::min(input_count, output_capacity);
    std::copy(input, input + n, output);
    return n;
  }
  const int capacity = static_cast<int>(buffer_.size());
  int produced = 0;
  int consumed = 0;
  constexpr int half = kTaps / 2;
  while (consumed < input_count || produced < output_capacity) {
    const int space = capacity - filled_;
    const int take = std::min(space, input_count - consumed);
    if (take > 0) {
      std::copy(input + consumed, input + consumed + take, buffer_.data() + filled_);
      filled_ += take;
      consumed += take;
    }
    while (produced < output_capacity) {
      const double base = std::floor(position_);
      const int index = static_cast<int>(base);
      if (index + half >= filled_) {
        break;
      }
      const double frac = position_ - base;
      const double scaled = frac * kPhases;
      const int phase = std::min(kPhases - 1, static_cast<int>(scaled));
      const float mix = static_cast<float>(scaled - phase);
      const float* a = table_.data() + phase * kTaps;
      const float* b = a + kTaps;
      const float* x = buffer_.data() + index - half + 1;
      float acc = 0.0f;
      for (int k = 0; k < kTaps; ++k) {
        acc += x[k] * (a[k] + mix * (b[k] - a[k]));
      }
      output[produced++] = acc;
      position_ += step_;
    }
    const int keep_from = std::max(0, static_cast<int>(std::floor(position_)) - half + 1);
    if (keep_from > 0) {
      const int remaining = filled_ - keep_from;
      if (remaining > 0) {
        std::copy(buffer_.data() + keep_from, buffer_.data() + filled_, buffer_.data());
      }
      filled_ = std::max(0, remaining);
      position_ -= keep_from;
    }
    if (consumed >= input_count) {
      break;
    }
    if (produced >= output_capacity && filled_ >= capacity) {
      break;
    }
  }
  return produced;
}

}
