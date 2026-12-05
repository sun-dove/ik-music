/* 多预设完整核、旧接口兼容与实时预算的正式门。 */
#include "ik_impulse.h"
#include "ik_preset_data.h"
#include <algorithm>
#include <cassert>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <vector>

static void kernelGate(const IkPresetKernel& kernel) {
  IkImpulse *state = ik_impulse_create_preset(kernel.rate, kernel.preset);
  assert(state && ik_impulse_preset(state) == kernel.preset);
  const int length = kernel.frames + kernel.rate / 2;
  std::vector<float> input(length * 2), output(length * 2);
  input[0] = 0.125f;
  input[1] = -0.0625f;
  assert(ik_impulse_process(state, input.data(), output.data(), length) == 0);
  assert(input == output && ik_impulse_delay_microseconds(state) == 0);
  assert(ik_impulse_configure(state, 1, 0) == 0);
  const int chunks[] = {1, 17, 255, 256, 257, 1019, 37};
  int offset = 0, index = 0;
  while (offset < length) {
    const int count = std::min(chunks[index++ % 7], length - offset);
    assert(ik_impulse_process(state, input.data() + offset * 2,
                              output.data() + offset * 2, count) == 0);
    offset += count;
  }
  float error = 0;
  for (int frame = 0; frame < length; ++frame) {
    for (int channel = 0; channel < 2; ++channel) {
      const float expected = frame < kernel.frames
          ? kernel.channels[channel][frame] * kernel.gain * input[channel] : 0;
      error = std::max(error, std::fabs(output[frame * 2 + channel] - expected));
    }
  }
  assert(error < 0.000002f);
  assert(ik_impulse_delay_microseconds(state) == kernel.delayMicroseconds);
  assert(ik_impulse_tail_frames(state) == size_t(kernel.frames - 1));
  ik_impulse_reset(state);
  std::fill(input.begin(), input.end(), 0.0f);
  assert(ik_impulse_process(state, input.data(), output.data(), length) == 0);
  for (float value : output) assert(value == 0);
  assert(ik_impulse_configure(state, 0, 1) == 0);
  assert(ik_impulse_process(state, input.data(), output.data(), length) == 0);
  assert(!ik_impulse_enabled(state) && !ik_impulse_transitioning(state));
  assert(ik_impulse_delay_microseconds(state) == 0);

  for (int frame = 0; frame < kernel.frames; ++frame) {
    input[frame * 2] = kernel.channels[0][kernel.frames - frame - 1] < 0 ? -1 : 1;
    input[frame * 2 + 1] = kernel.channels[1][kernel.frames - frame - 1] < 0 ? -1 : 1;
  }
  assert(ik_impulse_configure(state, 1, 0) == 0);
  assert(ik_impulse_process(state, input.data(), output.data(), length) == 0);
  for (float value : output) assert(std::isfinite(value) && std::fabs(value) <= 0.99901f);

  ik_impulse_reset(state);
  const auto start = std::chrono::steady_clock::now();
  for (int turn = 0; turn < kernel.rate * 2 / 256; ++turn) {
    assert(ik_impulse_process(state, input.data(), output.data(), 256) == 0);
  }
  const double seconds = std::chrono::duration<double>(std::chrono::steady_clock::now() - start).count();
  assert(seconds < 2);
  std::printf("IK_PRESET_SIGNAL preset=%d rate=%d frames=%d delay_us=%d error=%.9g audio_seconds=2 cpu_seconds=%.5f\n",
              kernel.preset, kernel.rate, kernel.frames, kernel.delayMicroseconds, error, seconds);
  ik_impulse_destroy(state);
}

int main() {
  assert(ik_impulse_abi_version() == 1 && ik_impulse_preset_count() == 9);
  assert(!ik_impulse_create_preset(48000, -1));
  assert(!ik_impulse_create_preset(48000, 999999));
  assert(!ik_impulse_create_preset(96000, 35));
  assert(ik_impulse_preset(nullptr) == -1);
  for (int rate : {44100, 48000}) {
    IkImpulse *legacy = ik_impulse_create(rate);
    IkImpulse *clear = ik_impulse_create_preset(rate, 0);
    assert(legacy && clear && ik_impulse_preset(legacy) == 0);
    std::vector<float> input(rate * 2), oldOutput(input.size()), newOutput(input.size());
    input[0] = 0.125f;
    ik_impulse_configure(legacy, 1, 0);
    ik_impulse_configure(clear, 1, 0);
    ik_impulse_process(legacy, input.data(), oldOutput.data(), rate);
    ik_impulse_process(clear, input.data(), newOutput.data(), rate);
    assert(oldOutput == newOutput);
    ik_impulse_destroy(legacy);
    ik_impulse_destroy(clear);
  }
  for (const auto& kernel : kPresetKernels) kernelGate(kernel);
  std::puts("IK_PRESETS_GATE PASS legacy/bypass/full_kernel/stereo/chunks/reset/tail/disable/limiter/performance");
}
