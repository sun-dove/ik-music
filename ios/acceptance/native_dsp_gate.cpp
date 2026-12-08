// LukMusic 共享 DSP 数值门：仅验收已有内核，不接入播放器或解锁 PCM 首门。
// 卷积以原始系数、HRTF 以公开 kernel 做独立的双精度时域参考。
// HRTF 只验证 process 与该 kernel 一致，不独立验证方向及插值系数生成。
// 所有比较覆盖完整输出、完整尾部及其后 513 帧，不裁主峰、不截短长预设。
// 不覆盖平滑切换、限幅、外部导入、VPF、Apple ABI 或 AVPlayer 生命周期。
// 定义 LUKMUSIC_DSP_GATE_MAIN 可独立运行；否则供原生验收宿主调用。
#include "../../native/ik_impulse/ik_impulse.h"
#include "../../native/ik_impulse/ik_clear_data.h"
#include "../../native/ik_impulse/ik_preset_data.h"
#include "../../native/ik_spatial/ik_spatial.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <exception>
#include <limits>
#include <memory>
#include <string>
#include <vector>

namespace {
const float kAmplitude = 1e-4f;
const size_t kGuardFrames = 513;
const double kAbsoluteTolerance = 1e-9;
const double kRelativeRmsTolerance = 2e-5;

struct Gate {
  int checks = 0;
  int failures = 0;
  size_t comparedSamples = 0;
  double maximumError = 0;
  double maximumRelativeRms = 0;

  void require(bool passed, const std::string& label) {
    ++checks;
    if (!passed) {
      ++failures;
      std::printf("FAIL %s\n", label.c_str());
    }
  }

  void compare(const std::vector<float>& actual,
               const std::vector<float>& expected,
               const std::string& label) {
    require(actual.size() == expected.size(), label + "/length");
    if (actual.size() != expected.size()) return;
    double maxError = 0, errorEnergy = 0, referenceEnergy = 0;
    size_t worstSample = 0;
    bool finite = true;
    for (size_t i = 0; i < actual.size(); ++i) {
      if (!std::isfinite(actual[i]) || !std::isfinite(expected[i])) {
        finite = false;
        continue;
      }
      const double error = static_cast<double>(actual[i]) - expected[i];
      if (std::fabs(error) > maxError) {
        maxError = std::fabs(error);
        worstSample = i;
      }
      errorEnergy += error * error;
      referenceEnergy += static_cast<double>(expected[i]) * expected[i];
    }
    const double relativeRms = referenceEnergy > 0
        ? std::sqrt(errorEnergy / referenceEnergy) : 0;
    comparedSamples += actual.size();
    maximumError = std::max(maximumError, maxError);
    maximumRelativeRms = std::max(maximumRelativeRms, relativeRms);
    const bool passed = finite && maxError <= kAbsoluteTolerance &&
        relativeRms <= kRelativeRmsTolerance;
    require(passed, label + "/all-samples");
    if (!passed) {
      std::printf("  max_error=%.9g relative_rms=%.9g frame=%zu channel=%zu\n",
                  maxError, relativeRms, worstSample / 2, worstSample % 2);
    }
  }

  void exact(const std::vector<float>& actual,
             const std::vector<float>& expected,
             const std::string& label) {
    require(actual.size() == expected.size() &&
            std::memcmp(actual.data(), expected.data(),
                        expected.size() * sizeof(float)) == 0, label);
  }
};

std::vector<float> impulses() {
  std::vector<float> samples(8 * 2, 0);
  samples[0] = kAmplitude;
  samples[7 * 2 + 1] = -0.75f * kAmplitude;
  return samples;
}

std::vector<float> noise(size_t frames, uint32_t seed) {
  std::vector<float> samples(frames * 2);
  for (float& sample : samples) {
    seed ^= seed << 13;
    seed ^= seed >> 17;
    seed ^= seed << 5;
    const int value = static_cast<int>(seed & 0xffffu) - 32768;
    sample = kAmplitude * (static_cast<float>(value) / 32768.0f);
  }
  return samples;
}

std::vector<float> padded(const std::vector<float>& input, size_t tail) {
  std::vector<float> result = input;
  result.resize(input.size() + 2 * (tail + kGuardFrames), 0);
  return result;
}

template <typename State>
std::vector<float> process(Gate& gate, State* state,
                          int (*run)(State*, const float*, float*, size_t),
                          const std::vector<float>& input, bool irregular,
                          bool inPlace, const std::string& label) {
  const size_t chunks[] = {1, 17, 255, 256, 257, 4474};
  const size_t frames = input.size() / 2;
  std::vector<float> output = inPlace ? input : std::vector<float>(
      input.size(), std::numeric_limits<float>::quiet_NaN());
  size_t offset = 0, chunk = 0;
  bool success = true;
  while (offset < frames) {
    const size_t count = irregular
        ? std::min(frames - offset, chunks[chunk++ % 6]) : frames;
    const float* source = inPlace ? output.data() : input.data();
    if (run(state, source + offset * 2, output.data() + offset * 2, count)) {
      success = false;
      break;
    }
    offset += count;
  }
  gate.require(success, label + "/process");
  return output;
}

std::vector<float> impulseOracle(const std::vector<float>& input,
                                 const IkPresetKernel& kernel) {
  const size_t frames = input.size() / 2 + kernel.frames - 1 + kGuardFrames;
  std::vector<double> sums(frames * 2, 0);
  for (size_t frame = 0; frame < input.size() / 2; ++frame) {
    for (int channel = 0; channel < 2; ++channel) {
      const double value = input[frame * 2 + channel];
      if (value == 0) continue;
      for (int tap = 0; tap < kernel.frames; ++tap) {
        sums[(frame + tap) * 2 + channel] +=
            value * kernel.channels[channel][tap];
      }
    }
  }
  std::vector<float> output(sums.size());
  for (size_t i = 0; i < sums.size(); ++i) {
    output[i] = static_cast<float>(sums[i] * kernel.gain);
  }
  return output;
}

void requireLowPeak(Gate& gate, const std::vector<float>& samples,
                    const std::string& label) {
  float peak = 0;
  for (float sample : samples) peak = std::max(peak, std::fabs(sample));
  // 参考必须有真实非零信号，且远离限幅区域，避免把限幅误差当线性误差。
  gate.require(peak > 1e-7f && peak < 0.01f, label + "/linear-reference");
}

void impulseCase(Gate& gate, const IkPresetKernel& kernel) {
  const std::string label = "impulse/" + std::to_string(kernel.preset) +
      "/" + std::to_string(kernel.rate);
  const int before = gate.failures;
  std::unique_ptr<IkImpulse, decltype(&ik_impulse_destroy)> state(
      ik_impulse_create_preset(kernel.rate, kernel.preset), ik_impulse_destroy);
  gate.require(state != nullptr, label + "/create");
  if (!state) return;
  gate.require(ik_impulse_has_preset(kernel.preset) == 1 &&
      ik_impulse_preset(state.get()) == kernel.preset &&
      ik_impulse_sample_rate(state.get()) == kernel.rate,
      label + "/identity");
  gate.require(ik_impulse_enabled(state.get()) == 0 &&
      ik_impulse_tail_frames(state.get()) == 0 &&
      ik_impulse_delay_microseconds(state.get()) == 0 &&
      ik_impulse_frames(state.get()) == 0, label + "/initial-bypass");

  const auto random = noise(513, 731);
  const auto bypass = process(gate, state.get(), ik_impulse_process, random,
                              true, false, label + "/initial-bypass");
  gate.exact(bypass, random, label + "/initial-bypass-exact");
  gate.require(ik_impulse_frames(state.get()) == random.size() / 2,
               label + "/bypass-count");
  gate.require(ik_impulse_configure(state.get(), 1, 0) == 0,
               label + "/enable");
  gate.require(ik_impulse_enabled(state.get()) == 1 &&
      ik_impulse_transitioning(state.get()) == 0 &&
      ik_impulse_tail_frames(state.get()) == size_t(kernel.frames - 1) &&
      ik_impulse_delay_microseconds(state.get()) == kernel.delayMicroseconds &&
      ik_impulse_frames(state.get()) == 0, label + "/enabled-contract");

  for (int kind = 0; kind < 2; ++kind) {
    const std::string scenario = label + (kind == 0 ? "/delta" : "/noise");
    const auto input = kind == 0 ? impulses() : random;
    const auto feed = padded(input, kernel.frames - 1);
    const auto expected = impulseOracle(input, kernel);
    requireLowPeak(gate, expected, scenario);
    ik_impulse_reset(state.get());
    const auto whole = process(gate, state.get(), ik_impulse_process, feed,
                               false, false, scenario + "/whole");
    gate.compare(whole, expected, scenario + "/whole-oracle");
    gate.require(ik_impulse_frames(state.get()) == feed.size() / 2,
                 scenario + "/whole-count");
    ik_impulse_reset(state.get());
    const auto split = process(gate, state.get(), ik_impulse_process, feed,
                               true, false, scenario + "/irregular");
    gate.compare(split, expected, scenario + "/irregular-oracle");
    gate.compare(split, whole, scenario + "/chunk-invariance");
    gate.require(ik_impulse_frames(state.get()) == feed.size() / 2,
                 scenario + "/irregular-count");
    ik_impulse_reset(state.get());
    const auto inPlace = process(gate, state.get(), ik_impulse_process, feed,
                                 true, true, scenario + "/in-place");
    gate.compare(inPlace, expected, scenario + "/in-place-oracle");
    gate.exact(inPlace, split, scenario + "/in-place-exact");

    // 有意留下旧音频历史；reset 后第一帧起应与新实例的参考完全对应。
    process(gate, state.get(), ik_impulse_process, noise(257, 923),
             true, false, scenario + "/dirty-history");
    ik_impulse_reset(state.get());
    gate.require(ik_impulse_frames(state.get()) == 0 &&
        ik_impulse_enabled(state.get()) == 1 &&
        ik_impulse_transitioning(state.get()) == 0,
        scenario + "/reset-contract");
    const auto reset = process(gate, state.get(), ik_impulse_process, feed,
                               true, false, scenario + "/reset");
    gate.compare(reset, expected, scenario + "/reset-oracle");
    gate.exact(reset, split, scenario + "/reset-repeatability");
  }

  process(gate, state.get(), ik_impulse_process, random, true, false,
           label + "/before-disable");
  gate.require(ik_impulse_configure(state.get(), 0, 0) == 0 &&
      ik_impulse_enabled(state.get()) == 0 &&
      ik_impulse_tail_frames(state.get()) == 0 &&
      ik_impulse_delay_microseconds(state.get()) == 0,
      label + "/disable-contract");
  const auto disabled = process(gate, state.get(), ik_impulse_process, random,
                                true, true, label + "/disabled");
  gate.exact(disabled, random, label + "/disabled-exact");
  gate.require(ik_impulse_process(state.get(), nullptr, nullptr, 0) == 0 &&
      ik_impulse_frames(state.get()) == random.size() / 2,
      label + "/empty-no-advance");
  std::printf("%s %s kernel_frames=%d tail_frames=%d\n",
              gate.failures == before ? "PASS" : "FAIL", label.c_str(),
              kernel.frames, kernel.frames - 1);
}

using HrtfKernel = std::vector<std::vector<std::vector<float>>>;

HrtfKernel spatialKernel(Gate& gate, IkSpatial* state,
                         const std::string& label) {
  HrtfKernel result(2, std::vector<std::vector<float>>(
      2, std::vector<float>(IK_SPATIAL_TAPS, 0)));
  for (int source = 0; source < 2; ++source) {
    for (int ear = 0; ear < 2; ++ear) {
      const float* taps = ik_spatial_kernel(state, source, ear);
      gate.require(taps != nullptr, label + "/public-kernel");
      if (taps) std::copy_n(taps, IK_SPATIAL_TAPS, result[source][ear].begin());
    }
  }
  return result;
}

std::vector<float> spatialOracle(const std::vector<float>& input,
                                 const HrtfKernel& kernel) {
  const size_t frames = input.size() / 2 + IK_SPATIAL_TAPS - 1 + kGuardFrames;
  std::vector<double> sums(frames * 2, 0);
  for (size_t frame = 0; frame < input.size() / 2; ++frame) {
    for (int source = 0; source < 2; ++source) {
      const double value = input[frame * 2 + source];
      if (value == 0) continue;
      for (int ear = 0; ear < 2; ++ear) {
        for (int tap = 0; tap < IK_SPATIAL_TAPS; ++tap) {
          sums[(frame + tap) * 2 + ear] += value * kernel[source][ear][tap];
        }
      }
    }
  }
  return std::vector<float>(sums.begin(), sums.end());
}

void spatialCase(Gate& gate, int rate, float strength, float azimuth,
                 float elevation) {
  const std::string label = "hrtf/" + std::to_string(rate) + "/" +
      std::to_string(static_cast<int>(azimuth)) + "/" +
      std::to_string(static_cast<int>(elevation));
  const int before = gate.failures;
  std::unique_ptr<IkSpatial, decltype(&ik_spatial_destroy)> state(
      ik_spatial_create(rate), ik_spatial_destroy);
  gate.require(state != nullptr, label + "/create");
  if (!state) return;
  const auto random = noise(513, 731);
  const auto initial = process(gate, state.get(), ik_spatial_process, random,
                               true, false, label + "/initial-bypass");
  gate.exact(initial, random, label + "/initial-bypass-exact");
  gate.require(ik_spatial_configure(state.get(), 1, strength, azimuth,
                                    elevation, 0) == 0, label + "/enable");
  const auto kernel = spatialKernel(gate, state.get(), label);
  for (int kind = 0; kind < 2; ++kind) {
    const std::string scenario = label + (kind == 0 ? "/delta" : "/noise");
    const auto input = kind == 0 ? impulses() : random;
    const auto feed = padded(input, IK_SPATIAL_TAPS - 1);
    const auto expected = spatialOracle(input, kernel);
    requireLowPeak(gate, expected, scenario);
    ik_spatial_reset(state.get());
    gate.require(ik_spatial_frames(state.get()) == 0, scenario + "/reset-count");
    const auto whole = process(gate, state.get(), ik_spatial_process, feed,
                               false, false, scenario + "/whole");
    gate.compare(whole, expected, scenario + "/whole-oracle");
    gate.require(ik_spatial_frames(state.get()) == feed.size() / 2,
                 scenario + "/whole-count");
    ik_spatial_reset(state.get());
    const auto split = process(gate, state.get(), ik_spatial_process, feed,
                               true, false, scenario + "/irregular");
    gate.compare(split, expected, scenario + "/irregular-oracle");
    gate.exact(split, whole, scenario + "/chunk-invariance");
    ik_spatial_reset(state.get());
    const auto inPlace = process(gate, state.get(), ik_spatial_process, feed,
                                 true, true, scenario + "/in-place");
    gate.compare(inPlace, expected, scenario + "/in-place-oracle");
    gate.exact(inPlace, split, scenario + "/in-place-exact");

    process(gate, state.get(), ik_spatial_process, noise(257, 923),
             true, false, scenario + "/dirty-history");
    ik_spatial_reset(state.get());
    gate.require(ik_spatial_frames(state.get()) == 0,
                 scenario + "/dirty-reset-count");
    const auto reset = process(gate, state.get(), ik_spatial_process, feed,
                               true, false, scenario + "/reset");
    gate.compare(reset, expected, scenario + "/reset-oracle");
    gate.exact(reset, split, scenario + "/reset-repeatability");
  }
  process(gate, state.get(), ik_spatial_process, random, true, false,
           label + "/before-disable");
  gate.require(ik_spatial_configure(state.get(), 0, strength, azimuth,
                                    elevation, 0) == 0, label + "/disable");
  const auto disabled = process(gate, state.get(), ik_spatial_process, random,
                                true, true, label + "/disabled");
  gate.exact(disabled, random, label + "/disabled-exact");
  const auto frames = ik_spatial_frames(state.get());
  float unused[2] = {0, 0};
  gate.require(ik_spatial_process(state.get(), unused, unused, 0) == 0 &&
      ik_spatial_frames(state.get()) == frames, label + "/empty-no-advance");
  std::printf("%s %s strength=%.2f tail_frames=%d\n",
              gate.failures == before ? "PASS" : "FAIL", label.c_str(),
              strength, IK_SPATIAL_TAPS - 1);
}
}  // namespace

extern "C" int lukmusic_run_shared_dsp_gate() {
  Gate gate;
  try {
    gate.require(ik_impulse_abi_version() == 1, "impulse/abi");
    gate.require(ik_spatial_abi_version() == 1, "hrtf/abi");
    gate.require(ik_impulse_preset_count() == 9, "impulse/all-nine-presets");
    const IkPresetKernel clear[] = {
      {0, 44100, kClearFrames44100, kClearDelay44100, kClearGain,
       {kClear44100[0], kClear44100[1]}},
      {0, 48000, kClearFrames48000, kClearDelay48000, kClearGain,
       {kClear48000[0], kClear48000[1]}}
    };
    gate.require(sizeof(kPresetKernels) / sizeof(kPresetKernels[0]) == 16,
                 "impulse/all-other-rate-combinations");
    for (const auto& kernel : clear) impulseCase(gate, kernel);
    for (const auto& kernel : kPresetKernels) impulseCase(gate, kernel);
    for (int rate : {44100, 48000}) {
      spatialCase(gate, rate, 0.65f, 37, 11);
      spatialCase(gate, rate, 1, -180, -30);
      spatialCase(gate, rate, 1, 180, 30);
    }
  } catch (const std::exception& error) {
    gate.require(false, std::string("exception/") + error.what());
  } catch (...) {
    gate.require(false, "exception/unknown");
  }
  std::printf("DSP_GATE checks=%d failures=%d samples=%zu max_error=%.9g "
              "max_relative_rms=%.9g abs_tolerance=%.9g relative_tolerance=%.9g\n",
              gate.checks, gate.failures, gate.comparedSamples,
              gate.maximumError, gate.maximumRelativeRms,
              kAbsoluteTolerance, kRelativeRmsTolerance);
  return gate.failures;
}

#ifdef LUKMUSIC_DSP_GATE_MAIN
int main() { return lukmusic_run_shared_dsp_gate() == 0 ? 0 : 1; }
#endif
