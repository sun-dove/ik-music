/* 本机原引擎的导入、真实信号、分块、生命周期与零分配正式门。 */
#include "ik_vpf.h"
#include "ik_impulse.h"
#define WIN32_LEAN_AND_MEAN
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <algorithm>
#include <atomic>
#include <cassert>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <limits>
#include <new>
#include <string>
#include <vector>

static std::atomic<size_t> allocations{0};
void* operator new(size_t size) {
  ++allocations;
  if (void* pointer = std::malloc(size)) return pointer;
  throw std::bad_alloc();
}
void* operator new[](size_t size) { return ::operator new(size); }
void operator delete(void* pointer) noexcept { std::free(pointer); }
void operator delete[](void* pointer) noexcept { std::free(pointer); }
void operator delete(void* pointer, size_t) noexcept { std::free(pointer); }
void operator delete[](void* pointer, size_t) noexcept { std::free(pointer); }

static void process(IkImpulse* state, const std::vector<float>& input,
                    std::vector<float>& output, bool chunks) {
  const size_t sizes[] = {1, 17, 255, 256, 257, 1019, 37};
  size_t frame = 0, block = 0;
  while (frame < input.size() / 2) {
    const size_t count = std::min(input.size() / 2 - frame,
        chunks ? sizes[block++ % 7] : input.size() / 2);
    assert(ik_impulse_process(state, input.data() + frame * 2,
        output.data() + frame * 2, count) == 0);
    frame += count;
  }
}

static void signal(int id, int rate) {
  IkImpulse* state = ik_impulse_create_preset(rate, id);
  assert(state && ik_impulse_preset(state) == id);
  const size_t frames = rate * 2;
  std::vector<float> input(frames * 2), output(frames * 2), repeated(frames * 2);
  for (size_t frame = 0; frame < frames; ++frame) {
    input[frame * 2] = 0.1f * std::sin(float(frame) * 0.071f);
    input[frame * 2 + 1] = 0.07f * std::cos(float(frame) * 0.123f);
  }
  assert(ik_impulse_process(state, input.data(), output.data(), frames) == 0);
  assert(input == output);
  assert(ik_impulse_configure(state, 1, 0) == 0);
  const auto before = allocations.load();
  const auto start = std::chrono::steady_clock::now();
  process(state, input, output, false);
  const double seconds = std::chrono::duration<double>(std::chrono::steady_clock::now() - start).count();
  assert(allocations.load() == before && seconds < 2);
  assert(input != output && ik_impulse_enabled(state));
  assert(ik_impulse_delay_microseconds(state) > 0 && ik_impulse_tail_frames(state) > 0);
  for (float value : output) assert(std::isfinite(value) && std::fabs(value) <= 0.99901f);
  ik_impulse_reset(state);
  process(state, input, repeated, true);
  assert(output == repeated && allocations.load() == before);
  ik_impulse_reset(state);
  repeated = input;
  process(state, repeated, repeated, false);
  assert(output == repeated && allocations.load() == before);
  assert(ik_impulse_process(state, nullptr, nullptr, 0) == 0);
  assert(ik_impulse_process(state, nullptr, output.data(), 1) == -1);
  assert(ik_impulse_configure(state, 0, 1) == 0);
  process(state, input, repeated, false);
  assert(!ik_impulse_enabled(state) && !ik_impulse_transitioning(state));
  assert(ik_impulse_delay_microseconds(state) == 0 && ik_impulse_tail_frames(state) == 0);
  assert(std::equal(input.end() - rate, input.end(), repeated.end() - rate));
  assert(ik_impulse_configure(state, 1, 1) == 0);
  process(state, input, repeated, false);
  assert(ik_impulse_enabled(state) && !ik_impulse_transitioning(state));
  input[4] = std::numeric_limits<float>::quiet_NaN();
  input[7] = std::numeric_limits<float>::infinity();
  process(state, input, repeated, true);
  for (float value : repeated) assert(std::isfinite(value));
  std::printf("VPF_CORE id=%d rate=%d delay_us=%lld tail=%zu two_seconds_wall=%.5f no_allocation=true\n",
      id, rate, static_cast<long long>(ik_impulse_delay_microseconds(state)),
      ik_impulse_tail_frames(state), seconds);
  ik_impulse_destroy(state);
}

int wmain(int argc, wchar_t** argv) {
  assert(argc == 2 && ik_vpf_import_version() == 1 && ik_kugou_engine_available() == 1);
  assert(ik_impulse_preset_count() == 9);
  assert(ik_kugou_import_builtin(0, 1) == 3);
  assert(ik_kugou_import_builtin(-1, 9) == 3);
  assert(ik_vpf_import_file(-1, nullptr, nullptr) == 1);
  assert(ik_vpf_import_file(std::numeric_limits<int>::min(), nullptr, nullptr) == 3);
  assert(ik_kugou_import_builtin(-1000, 1) == 0);
  assert(ik_kugou_import_builtin(-1000, 1) == 0);
  const int length = WideCharToMultiByte(CP_UTF8, 0, argv[1], -1, nullptr, 0, nullptr, nullptr);
  std::string folder(length, '\0');
  assert(WideCharToMultiByte(CP_UTF8, 0, argv[1], -1, &folder[0], length, nullptr, nullptr));
  folder.resize(length - 1);
  const std::string irs = folder + "/通用耳机（脉冲部分）.irs";
  const char* names[] = {"iPod入耳式耳塞.vpf", "AirPods.vpf", "AirPods Pro.vpf", "通用耳机.vpf"};
  for (int index = 0; index < 4; ++index) {
    const int id = -1001 - index;
    const std::string path = folder + "/" + names[index];
    const char* impulse = index == 3 ? irs.c_str() : nullptr;
    if (index == 3) assert(ik_vpf_import_file(id, path.c_str(), nullptr) == 7);
    assert(ik_vpf_import_file(id, path.c_str(), impulse) == 0);
    assert(ik_vpf_import_file(id, path.c_str(), impulse) == 0);
    assert(ik_kugou_import_builtin(id, 1) == 6);
    assert(ik_impulse_import_file(id, irs.c_str()) == 8);
    for (int rate : {44100, 48000}) signal(id, rate);
    IkImpulse* active = ik_impulse_create_preset(48000, id);
    assert(active);
    ik_vpf_remove_imported(id);
    assert(!ik_impulse_has_preset(id) && !ik_impulse_create_preset(48000, id));
    assert(ik_impulse_configure(active, 1, 0) == 0);
    std::vector<float> samples(48000 * 2, 0.05f);
    assert(ik_impulse_process(active, samples.data(), samples.data(), 48000) == 0);
    ik_impulse_reset(active);
    assert(ik_impulse_process(active, samples.data(), samples.data(), 48000) == 0);
    ik_impulse_destroy(active);
  }
  for (int rate : {44100, 48000}) signal(-1000, rate);
  ik_vpf_remove_imported(-1000);
  std::puts("IK_VPF_GATE PASS 4_vpf/3d/2_rates/full_output/chunks/in_place/no_allocation/finite/bypass/ramp/reset/remove_active/conflicts");
  return 0;
}
