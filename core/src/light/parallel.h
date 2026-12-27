#pragma once

#include <algorithm>
#include <atomic>
#include <thread>
#include <vector>

namespace bs::light {

template <class F>
void parallelFor(int n, F&& fn) {
  // One core stays free for the interface.
  int cores = (int)std::thread::hardware_concurrency();
  int workers = std::min(n, std::max(1, cores > 2 ? cores - 1 : cores));
  std::atomic<int> next{0};
  auto run = [&] {
    for (int i; (i = next.fetch_add(1)) < n;) fn(i);
  };
  std::vector<std::thread> pool;
  for (int t = 1; t < workers; ++t) {
    try {
      pool.emplace_back(run);
    } catch (...) {
      break;  // no more threads: the ones we have do the work
    }
  }
  run();
  for (auto& t : pool) t.join();
}

}  // namespace bs::light
