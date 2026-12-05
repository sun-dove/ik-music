#include "ik_impulse.h"
#include "ik_clear_data.h"
#include "ik_preset_data.h"
#include "ik_impulse_import.h"
#include "fftconvolver/FFTConvolver.h"
#ifdef IK_ENABLE_VPF
#include "ik_vpf.h"
#endif

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <memory>

struct IkImpulse {
  fftconvolver::FFTConvolver channels[2];
#ifdef IK_ENABLE_VPF
  std::unique_ptr<IkVpf, void (*)(IkVpf*)> vpf{nullptr, ik_vpf_destroy};
#endif
  const int rate;
  const int preset;
  const int impulseFrames;
  const int delayMicroseconds;
  const float gain;
  const int rampFrames;
  int rampLeft = 0;
  int warmupLeft = 0;
  bool target = false;
  float mix = 0;
  float mixStep = 0;
  float peakGain = 1;
  const float release;
  std::atomic<uint64_t> frames{0};
  std::atomic<bool> effective{false};
  std::atomic<bool> transitioning{false};
  float input[2][256] = {};
  float output[2][256] = {};

  explicit IkImpulse(const IkPresetKernel& kernel)
      : rate(kernel.rate), preset(kernel.preset), impulseFrames(kernel.frames),
        delayMicroseconds(kernel.delayMicroseconds), gain(kernel.gain),
        rampFrames(kernel.rate * 150 / 1000),
        release(std::exp(-1.0f / (kernel.rate * 0.050f))) {}

  void clearHistory() {
#ifdef IK_ENABLE_VPF
    if (vpf) ik_vpf_reset(vpf.get());
#endif
    channels[0].clearHistory();
    channels[1].clearHistory();
    peakGain = 1;
  }
};

int ik_impulse_abi_version(void) { return 1; }

int ik_impulse_preset_count(void) { return 1 + sizeof(kPresetKernels) / sizeof(kPresetKernels[0]) / 2; }

int ik_impulse_has_preset(int presetId) {
#ifdef IK_ENABLE_VPF
  if (presetId < 0 && ik_vpf_has_imported(presetId)) return 1;
#endif
  if (presetId < 0) return ik_impulse_find_imported(presetId) ? 1 : 0;
  if (presetId == 0) return 1;
  for (const auto& kernel : kPresetKernels) {
    if (kernel.preset == presetId) return 1;
  }
  return 0;
}

IkImpulse *ik_impulse_create(int sampleRate) { return ik_impulse_create_preset(sampleRate, 0); }

IkImpulse *ik_impulse_create_preset(int sampleRate, int presetId) {
  if (sampleRate != 44100 && sampleRate != 48000) return nullptr;
  const IkPresetKernel clear = sampleRate == 48000
      ? IkPresetKernel{0, 48000, kClearFrames48000, kClearDelay48000, kClearGain, {kClear48000[0], kClear48000[1]}}
      : IkPresetKernel{0, 44100, kClearFrames44100, kClearDelay44100, kClearGain, {kClear44100[0], kClear44100[1]}};
  const IkPresetKernel *selected = presetId == 0 ? &clear : nullptr;
  for (const auto& kernel : kPresetKernels) {
    if (kernel.preset == presetId && kernel.rate == sampleRate) selected = &kernel;
  }
  try {
#ifdef IK_ENABLE_VPF
    if (presetId < 0 && ik_vpf_has_imported(presetId)) {
      std::unique_ptr<IkVpf, void (*)(IkVpf*)> vpf(ik_vpf_create(sampleRate, presetId), ik_vpf_destroy);
      if (!vpf) return nullptr;
      const IkPresetKernel profile{presetId, sampleRate,
          static_cast<int>(ik_vpf_tail_frames(vpf.get()) + 1),
          static_cast<int>(ik_vpf_delay_microseconds(vpf.get())), 1, {nullptr, nullptr}};
      std::unique_ptr<IkImpulse> state(new IkImpulse(profile));
      state->vpf = std::move(vpf);
      return state.release();
    }
#endif
    // 创建过程持有原始核，初始化结束后卷积器自行持有 FFT 数据。
    const auto imported = presetId < 0 ? ik_impulse_find_imported(presetId) : nullptr;
    IkPresetKernel importedKernel{};
    if (imported) {
      const auto& kernel = imported->kernels[sampleRate == 48000 ? 1 : 0];
      importedKernel = IkPresetKernel{presetId, sampleRate,
          static_cast<int>(kernel.channels[0].size()), kernel.delayMicroseconds,
          kernel.gain, {kernel.channels[0].data(), kernel.channels[1].data()}};
      selected = &importedKernel;
    }
    if (!selected) return nullptr;
    std::unique_ptr<IkImpulse> state(new IkImpulse(*selected));
    for (int channel = 0; channel < 2; ++channel) {
      if (!state->channels[channel].init(256, selected->channels[channel], state->impulseFrames)) return nullptr;
    }
    return state.release();
  } catch (...) {
    return nullptr;
  }
}

int ik_impulse_preset(const IkImpulse *state) { return state ? state->preset : -1; }

void ik_impulse_destroy(IkImpulse *state) { delete state; }

void ik_impulse_reset(IkImpulse *state) {
  if (!state) return;
  state->clearHistory();
  state->mix = state->target ? 1.0f : 0.0f;
  state->mixStep = 0;
  state->rampLeft = 0;
  state->warmupLeft = 0;
  state->effective.store(state->target);
  state->transitioning.store(false);
  state->frames.store(0);
}

int ik_impulse_configure(IkImpulse *state, int enabled, int smooth) {
  if (!state) return -1;
  const bool target = enabled != 0;
  if (target == state->target) return 0;
  if (target && state->mix == 0) {
    state->clearHistory();
    state->warmupLeft = static_cast<int>((static_cast<int64_t>(state->delayMicroseconds) * state->rate + 500000) / 1000000);
  }
  if (!target) state->warmupLeft = 0;
  state->target = target;
  state->frames.store(0);
  if (!smooth) {
    ik_impulse_reset(state);
    return 0;
  }
  state->rampLeft = state->rampFrames;
  state->mixStep = ((target ? 1.0f : 0.0f) - state->mix) / state->rampLeft;
  state->transitioning.store(true);
  return 0;
}

int ik_impulse_process(IkImpulse *state, const float *input, float *output, size_t frames) {
  if (!state || (!input && frames) || (!output && frames)) return -1;
  if (frames == 0) return 0;
  if (!state->target && state->rampLeft == 0) {
    if (input != output) std::memcpy(output, input, frames * 2 * sizeof(float));
    state->frames.fetch_add(frames);
    return 0;
  }
  size_t processed = 0;
  while (processed < frames) {
    const size_t count = std::min<size_t>(256, frames - processed);
    for (size_t frame = 0; frame < count; ++frame) {
      for (int channel = 0; channel < 2; ++channel) {
        const float value = input[(processed + frame) * 2 + channel];
        state->input[channel][frame] = std::isfinite(value) ? value : 0;
      }
    }
#ifdef IK_ENABLE_VPF
    if (state->vpf) {
      for (int channel = 0; channel < 2; ++channel) {
        std::copy_n(state->input[channel], count, state->output[channel]);
      }
      if (ik_vpf_process(state->vpf.get(), state->output[0], state->output[1], count) < 0) {
        if (input != output) std::memcpy(output + processed * 2, input + processed * 2,
            (frames - processed) * 2 * sizeof(float));
        return -1;
      }
    } else
#endif
    {
      for (int channel = 0; channel < 2; ++channel) {
        state->channels[channel].process(state->input[channel], state->output[channel], count);
      }
    }
    for (size_t frame = 0; frame < count; ++frame) {
      if (state->warmupLeft > 0) {
        output[(processed + frame) * 2] = state->input[0][frame];
        output[(processed + frame) * 2 + 1] = state->input[1][frame];
        --state->warmupLeft;
        continue;
      }
      if (!state->target && state->rampLeft == 0) {
        output[(processed + frame) * 2] = state->input[0][frame];
        output[(processed + frame) * 2 + 1] = state->input[1][frame];
        continue;
      }
      float result[2];
      for (int channel = 0; channel < 2; ++channel) {
        result[channel] = state->input[channel][frame] * (1 - state->mix)
            + state->output[channel][frame] * (state->gain * state->mix);
      }
      const float peak = std::max(std::fabs(result[0]), std::fabs(result[1]));
      const float requiredGain = peak > 0.999f ? 0.999f / peak : 1.0f;
      state->peakGain = requiredGain < state->peakGain ? requiredGain
          : requiredGain + state->release * (state->peakGain - requiredGain);
      for (int channel = 0; channel < 2; ++channel) {
        output[(processed + frame) * 2 + channel] = result[channel] * state->peakGain;
      }
      if (state->rampLeft > 0) {
        state->mix += state->mixStep;
        if (--state->rampLeft == 0) {
          state->mix = state->target ? 1.0f : 0.0f;
          state->effective.store(state->target);
          state->transitioning.store(false);
          if (!state->target) state->peakGain = 1;
        }
      }
    }
    processed += count;
  }
  state->frames.fetch_add(frames);
  return 0;
}

uint64_t ik_impulse_frames(const IkImpulse *state) { return state ? state->frames.load() : 0; }
int ik_impulse_enabled(const IkImpulse *state) { return state && state->effective.load(); }
int ik_impulse_transitioning(const IkImpulse *state) { return state && state->transitioning.load(); }
int ik_impulse_sample_rate(const IkImpulse *state) { return state ? state->rate : 0; }
int64_t ik_impulse_delay_microseconds(const IkImpulse *state) {
  return state && state->effective.load() ? state->delayMicroseconds : 0;
}
size_t ik_impulse_tail_frames(const IkImpulse *state) {
  return state && (state->effective.load() || state->transitioning.load())
      ? static_cast<size_t>(state->impulseFrames - 1) : 0;
}
