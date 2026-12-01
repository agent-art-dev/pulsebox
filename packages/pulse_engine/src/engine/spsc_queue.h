// spsc_queue.h — bounded lock-free single-producer/single-consumer ring.
//
// Wait-free on both sides; storage is inline (no allocation after construction).
// Counters are free-running size_t values, so full/empty never become ambiguous.
// Each side caches the other side's index to avoid touching the remote cache
// line on every operation.
#pragma once

#include <atomic>
#include <cstddef>
#include <type_traits>

namespace pulse {

template <typename T, std::size_t Capacity>
class SpscQueue {
  static_assert(Capacity >= 2 && (Capacity & (Capacity - 1)) == 0,
                "SpscQueue capacity must be a power of two");
  static_assert(std::is_trivially_copyable<T>::value,
                "SpscQueue elements must be trivially copyable");

 public:
  static constexpr std::size_t kCapacity = Capacity;

  /// Producer side. Returns false (and leaves the queue untouched) when full.
  bool tryPush(const T& value) noexcept {
    const std::size_t head = producer_.head.load(std::memory_order_relaxed);
    if (head - producer_.tailCache >= Capacity) {
      producer_.tailCache = consumer_.tail.load(std::memory_order_acquire);
      if (head - producer_.tailCache >= Capacity) return false;
    }
    buffer_[head & kMask] = value;
    producer_.head.store(head + 1, std::memory_order_release);  // publish slot
    return true;
  }

  /// Consumer side. Returns false when empty.
  bool tryPop(T& out) noexcept {
    const std::size_t tail = consumer_.tail.load(std::memory_order_relaxed);
    if (tail == consumer_.headCache) {
      consumer_.headCache = producer_.head.load(std::memory_order_acquire);
      if (tail == consumer_.headCache) return false;
    }
    out = buffer_[tail & kMask];
    consumer_.tail.store(tail + 1, std::memory_order_release);  // free slot
    return true;
  }

  /// Approximate fill level (exact when called from either side while the
  /// other side is idle). For diagnostics only.
  std::size_t sizeApprox() const noexcept {
    const std::size_t head = producer_.head.load(std::memory_order_acquire);
    const std::size_t tail = consumer_.tail.load(std::memory_order_acquire);
    return head - tail;
  }

 private:
  static constexpr std::size_t kMask = Capacity - 1;

  // Producer-owned line: head index + cached tail.
  struct alignas(64) ProducerSide {
    std::atomic<std::size_t> head{0};
    std::size_t tailCache = 0;
  };
  // Consumer-owned line: tail index + cached head.
  struct alignas(64) ConsumerSide {
    std::atomic<std::size_t> tail{0};
    std::size_t headCache = 0;
  };

  // Slots first: (also sidesteps a GCC 13 -O3 -Wstringop-overflow false
  // positive that mis-attributes stores into an array that follows atomics).
  alignas(64) T buffer_[Capacity] = {};
  ProducerSide producer_;
  ConsumerSide consumer_;
};

}  // namespace pulse
