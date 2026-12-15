#pragma once

#include <algorithm>
#include <atomic>
#include <cstddef>
#include <vector>

namespace revoice {

template <typename T>
class SpscRingBuffer {
 public:
  SpscRingBuffer() = default;
  explicit SpscRingBuffer(std::size_t min_capacity) { allocate(min_capacity); }

  SpscRingBuffer(const SpscRingBuffer&) = delete;
  SpscRingBuffer& operator=(const SpscRingBuffer&) = delete;

  void allocate(std::size_t min_capacity) {
    std::size_t capacity = 1;
    while (capacity < min_capacity) {
      capacity <<= 1;
    }
    storage_.assign(capacity, T{});
    mask_ = capacity - 1;
    write_index_.store(0, std::memory_order_relaxed);
    read_index_.store(0, std::memory_order_relaxed);
  }

  std::size_t capacity() const { return storage_.size(); }

  std::size_t availableToRead() const {
    return write_index_.load(std::memory_order_acquire) - read_index_.load(std::memory_order_relaxed);
  }

  std::size_t availableToWrite() const {
    return capacity() - (write_index_.load(std::memory_order_relaxed) - read_index_.load(std::memory_order_acquire));
  }

  std::size_t write(const T* data, std::size_t count) {
    if (storage_.empty()) {
      return 0;
    }
    const std::size_t w = write_index_.load(std::memory_order_relaxed);
    const std::size_t r = read_index_.load(std::memory_order_acquire);
    const std::size_t n = std::min(count, capacity() - (w - r));
    const std::size_t start = w & mask_;
    const std::size_t first = std::min(n, capacity() - start);
    std::copy_n(data, first, storage_.data() + start);
    if (n > first) {
      std::copy_n(data + first, n - first, storage_.data());
    }
    write_index_.store(w + n, std::memory_order_release);
    return n;
  }

  std::size_t read(T* out, std::size_t max_count) {
    if (storage_.empty()) {
      return 0;
    }
    const std::size_t r = read_index_.load(std::memory_order_relaxed);
    const std::size_t w = write_index_.load(std::memory_order_acquire);
    const std::size_t n = std::min(max_count, w - r);
    const std::size_t start = r & mask_;
    const std::size_t first = std::min(n, capacity() - start);
    std::copy_n(storage_.data() + start, first, out);
    if (n > first) {
      std::copy_n(storage_.data(), n - first, out + first);
    }
    read_index_.store(r + n, std::memory_order_release);
    return n;
  }

  std::size_t discard(std::size_t max_count) {
    const std::size_t r = read_index_.load(std::memory_order_relaxed);
    const std::size_t w = write_index_.load(std::memory_order_acquire);
    const std::size_t n = std::min(max_count, w - r);
    read_index_.store(r + n, std::memory_order_release);
    return n;
  }

 private:
  std::vector<T> storage_;
  std::size_t mask_ = 0;
  alignas(64) std::atomic<std::size_t> write_index_{0};
  alignas(64) std::atomic<std::size_t> read_index_{0};
};

}
