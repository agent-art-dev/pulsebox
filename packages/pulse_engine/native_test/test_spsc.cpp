// test_spsc.cpp — SPSC ring correctness + 2-thread stress (run under TSan).
#include <atomic>
#include <cstdint>
#include <thread>

#include "engine/spsc_queue.h"
#include "test_common.h"

namespace {

struct Item {
  uint64_t seq;
  uint64_t check;  // = ~seq, detects torn/overwritten slots
};

void singleThreaded() {
  pulse::SpscQueue<Item, 8> q;
  Item it{};
  CHECK(!q.tryPop(it), "pop on empty queue must fail");
  for (uint64_t i = 0; i < 8; ++i) CHECK(q.tryPush(Item{i, ~i}), "push %llu into non-full queue failed", (unsigned long long)i);
  CHECK(!q.tryPush(Item{99, ~99ull}), "push into full queue must fail");
  CHECK(q.sizeApprox() == 8, "size should be 8, got %zu", q.sizeApprox());
  for (uint64_t i = 0; i < 8; ++i) {
    CHECK(q.tryPop(it) && it.seq == i && it.check == ~i, "FIFO order broken at %llu", (unsigned long long)i);
  }
  CHECK(!q.tryPop(it), "queue must be empty again");

  // Interleaved push/pop across many wrap-arounds.
  uint64_t next = 0, expect = 0;
  for (int round = 0; round < 10000; ++round) {
    const int pushes = round % 7 + 1;
    for (int k = 0; k < pushes; ++k)
      if (q.tryPush(Item{next, ~next})) ++next;
    const int pops = round % 5 + 1;
    for (int k = 0; k < pops; ++k) {
      if (!q.tryPop(it)) break;
      CHECK(it.seq == expect && it.check == ~expect, "wrap-around order broken: got %llu want %llu",
            (unsigned long long)it.seq, (unsigned long long)expect);
      ++expect;
    }
  }
  while (q.tryPop(it)) {
    CHECK(it.seq == expect, "drain order broken");
    ++expect;
  }
  CHECK(expect == next, "lost items: popped %llu pushed %llu", (unsigned long long)expect, (unsigned long long)next);
}

void stress() {
#if defined(__SANITIZE_THREAD__)
  constexpr uint64_t kCount = 1000000;
#else
  constexpr uint64_t kCount = 10000000;
#endif
  static pulse::SpscQueue<Item, 1024> q;  // static: large inline buffer
  std::atomic<bool> failed{false};
  std::thread producer([&] {
    for (uint64_t i = 0; i < kCount;) {
      if (q.tryPush(Item{i, ~i})) ++i;
      else std::this_thread::yield();
    }
  });
  std::thread consumer([&] {
    Item it{};
    for (uint64_t expect = 0; expect < kCount;) {
      if (!q.tryPop(it)) {
        std::this_thread::yield();
        continue;
      }
      if (it.seq != expect || it.check != ~expect) {
        failed.store(true);
        return;
      }
      ++expect;
    }
  });
  producer.join();
  consumer.join();
  CHECK(!failed.load(), "2-thread stress: order/content mismatch");
  std::printf("  stress: %llu items transferred\n", (unsigned long long)kCount);
}

}  // namespace

int main() {
  singleThreaded();
  stress();
  return finish("test_spsc");
}
