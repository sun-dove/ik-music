#import "LukMusicIosEffectsSession.h"
#import <MediaToolbox/MediaToolbox.h>
#if defined(LUKMUSIC_EFFECTS_ACCEPTANCE) && LUKMUSIC_EFFECTS_ACCEPTANCE
#import "LukMusicIosEffectsAcceptance.h"
#import <mach/mach_time.h>
#define SEEK_TRACE_ONLY(...) __VA_ARGS__
#define SEEK_TRACE_EXIT(reason) return trace.finish(reason)
#define SEEK_TRACE_CHECK(value, reason) trace.reject((value), reason)
#else
#define SEEK_TRACE_ONLY(...)
#define SEEK_TRACE_EXIT(reason) return
#define SEEK_TRACE_CHECK(value, reason) value
#endif

#include "ik_spatial/ik_spatial.h"
#include "ik_impulse/ik_impulse.h"
#include "ik_impulse/ik_impulse_import.h"
#include <algorithm>
#include <array>
#include <atomic>
#include <climits>
#include <cmath>
#include <cstring>
#include <map>
#include <memory>
#include <new>
#include <set>
#include <stdexcept>
#include <vector>

namespace {
constexpr size_t kChunkFrames = 256;
constexpr size_t kMaximumFrames = 32768;
constexpr double kPi = 3.14159265358979323846;
static_assert(std::atomic<uint64_t>::is_always_lock_free &&
              std::atomic<double>::is_always_lock_free &&
              std::atomic<void *>::is_always_lock_free,
              "音频回调需要无锁的原子类型");
enum Failure { NoFailure, UnsupportedFormat, InvalidBuffer, InvalidSample,
               InvalidSourceTime, SourceFailure, ProcessingFailure, SeekFailure, TapReplacementFailure };

struct Configuration {
  bool equalizer = false;
  std::array<double, 5> gains{};
  bool spatial = false;
  double strength = 0.5, azimuth = 30, elevation = 0;
  bool impulse = false;
  int preset = 0;
  uint64_t request[3]{};
  uint64_t revision = 0;
  bool needsPCM(size_t effect) const {
    if (effect == 1) return spatial && strength > 0;
    if (effect == 2) return impulse;
    return equalizer && std::any_of(gains.begin(), gains.end(),
                                   [](double value) { return value != 0; });
  }
  bool needsPCM() const { return needsPCM(0) || needsPCM(1) || needsPCM(2); }
};

struct Biquad {
  double b0 = 1, b1 = 0, b2 = 0, a1 = 0, a2 = 0;
  double z1[2]{}, z2[2]{};
  Biquad() = default;
  Biquad(double gain, double frequency, int rate) {
    if (gain == 0) return;
    const double a = std::pow(10.0, gain / 40.0);
    const double w = 2 * kPi * frequency / rate;
    const double alpha = std::sin(w) / 2;
    const double denominator = 1 + alpha / a;
    b0 = (1 + alpha * a) / denominator;
    b1 = -2 * std::cos(w) / denominator;
    b2 = (1 - alpha * a) / denominator;
    a1 = b1;
    a2 = (1 - alpha / a) / denominator;
  }
  void reset() { std::fill_n(z1, 2, 0); std::fill_n(z2, 2, 0); }
  float process(float value, size_t channel) {
    const double out = value * b0 + z1[channel];
    z1[channel] = value * b1 - out * a1 + z2[channel];
    z2[channel] = value * b2 - out * a2;
    return static_cast<float>(out);
  }
};

struct Graph {
  const int rate;
  const bool equalizer;
  std::array<Biquad, 5> filters;
  std::unique_ptr<IkSpatial, decltype(&ik_spatial_destroy)> spatial{nullptr, ik_spatial_destroy};
  std::unique_ptr<IkImpulse, decltype(&ik_impulse_destroy)> impulse{nullptr, ik_impulse_destroy};
  const bool processing;
  int64_t delay = 0;
  Graph(int sampleRate, const Configuration& config)
      : rate(sampleRate), equalizer(config.needsPCM(0)), processing(config.needsPCM()) {
    const double frequencies[] = {60, 230, 910, 3600, 14000};
    if (equalizer) {
      for (size_t i = 0; i < filters.size(); ++i)
        filters[i] = Biquad(config.gains[i], frequencies[i], rate);
    }
    if (config.needsPCM(1)) {
      spatial.reset(ik_spatial_create(rate));
      if (!spatial || ik_spatial_configure(spatial.get(), 1, config.strength,
                                           config.azimuth, config.elevation, 0) != 0)
        throw std::runtime_error("spatial_initialization_failed");
    }
    if (config.impulse) {
      impulse.reset(ik_impulse_create_preset(rate, config.preset));
      if (!impulse || ik_impulse_configure(impulse.get(), 1, 0) != 0)
        throw std::runtime_error("impulse_initialization_failed");
      delay = ik_impulse_delay_microseconds(impulse.get());
    }
  }
  void reset() {
    for (auto& filter : filters) filter.reset();
    if (spatial) ik_spatial_reset(spatial.get());
    if (impulse) ik_impulse_reset(impulse.get());
  }
  bool process(const float *input, float *output, size_t frames) {
    if (input != output) std::memcpy(output, input, frames * 2 * sizeof(float));
    if (equalizer) {
      for (size_t frame = 0; frame < frames; ++frame)
        for (size_t channel = 0; channel < 2; ++channel)
          for (auto& filter : filters)
            output[frame * 2 + channel] = filter.process(output[frame * 2 + channel], channel);
    }
    if (spatial && ik_spatial_process(spatial.get(), output, output, frames) != 0) return false;
    if (impulse && ik_impulse_process(impulse.get(), output, output, frames) != 0) return false;
    for (size_t sample = 0; sample < frames * 2; ++sample)
      if (!std::isfinite(output[sample])) return false;
    return true;
  }
};

struct GraphSet {
  const Configuration config;
  Graph at44100, at48000;
  explicit GraphSet(const Configuration& value)
      : config(value), at44100(44100, value), at48000(48000, value) {}
  Graph& at(int rate) { return rate == 44100 ? at44100 : at48000; }
};

struct ReportValues {
  uint64_t revision = 0, frames = 0, mediaFrames = 0, zeroMediaFrames = 0, ignoredSinkFrames = 0;
  uint64_t seekEpoch = 0, resetEpoch = 0, prepareGeneration = 0;
  double inputEnergy = 0, outputEnergy = 0, differenceEnergy = 0, maximumAbsOutput = 0;
  int rate = 0, error = NoFailure;
  int64_t delay = 0;
  bool transitioning = false;
};

// 各字段均为原子；读方遇到写入中的快照返回空报告，不拼接不同代的数据。
struct Report {
  std::atomic<uint64_t> stamp{0}, revision{0}, frames{0}, mediaFrames{0}, zeroMediaFrames{0}, ignoredSinkFrames{0};
  std::atomic<uint64_t> seekEpoch{0}, resetEpoch{0}, prepareGeneration{0};
  std::atomic<double> inputEnergy{0}, outputEnergy{0}, differenceEnergy{0}, maximumAbsOutput{0};
  std::atomic<int> rate{0}, error{NoFailure};
  std::atomic<int64_t> delay{0};
  std::atomic<bool> transitioning{false};
  void write(const ReportValues& value) {
    stamp.fetch_add(1);
    revision.store(value.revision); frames.store(value.frames);
    mediaFrames.store(value.mediaFrames); zeroMediaFrames.store(value.zeroMediaFrames);
    ignoredSinkFrames.store(value.ignoredSinkFrames);
    seekEpoch.store(value.seekEpoch); resetEpoch.store(value.resetEpoch);
    prepareGeneration.store(value.prepareGeneration);
    inputEnergy.store(value.inputEnergy); outputEnergy.store(value.outputEnergy);
    differenceEnergy.store(value.differenceEnergy); maximumAbsOutput.store(value.maximumAbsOutput);
    rate.store(value.rate); error.store(value.error); delay.store(value.delay);
    transitioning.store(value.transitioning);
    stamp.fetch_add(1);
  }
  ReportValues read() const {
    for (size_t attempt = 0; attempt < 3; ++attempt) {
      const auto before = stamp.load();
      if (before & 1) continue;
      ReportValues value;
      value.revision = revision.load(); value.frames = frames.load();
      value.mediaFrames = mediaFrames.load(); value.zeroMediaFrames = zeroMediaFrames.load();
      value.ignoredSinkFrames = ignoredSinkFrames.load();
      value.seekEpoch = seekEpoch.load(); value.resetEpoch = resetEpoch.load();
      value.prepareGeneration = prepareGeneration.load();
      value.inputEnergy = inputEnergy.load(); value.outputEnergy = outputEnergy.load();
      value.differenceEnergy = differenceEnergy.load(); value.maximumAbsOutput = maximumAbsOutput.load();
      value.rate = rate.load(); value.error = error.load(); value.delay = delay.load();
      value.transitioning = transitioning.load();
      if (before == stamp.load()) return value;
    }
    return {};
  }
};

#if defined(LUKMUSIC_EFFECTS_ACCEPTANCE) && LUKMUSIC_EFFECTS_ACCEPTANCE
struct SeekTraceRow {
  std::atomic<bool> published{false};
  const char *event = nullptr, *reason = nullptr;
  uint64_t binding = 0, entryStamp = 0, sourceStamp = 0, formatStamp = 0;
  uint64_t began = 0, sourceReturned = 0, ended = 0, prefix = 0;
  uint64_t requestEpoch = 0, commandTicks = 0;
  bool activeAfterSource = false;
  CMTimeRange range = kCMTimeRangeInvalid;
  CMItemCount requested = 0, received = 0;
  MTAudioProcessingTapFlags flagsIn = 0, flagsOut = 0;
  OSStatus status = 0;
  AudioStreamBasicDescription format{};
};
struct SeekTrace {
  static constexpr size_t capacity = 1024;
  SeekTraceRow rows[capacity];
  std::atomic<uint64_t> attempted{0};
  uint64_t nextBinding = 0, cutoff = UINT64_MAX;  // 仅主线程访问。
};
struct SeekTraceWrite {
  SeekTraceRow *row = nullptr;
  SeekTraceWrite(SeekTrace *trace, const char *event, uint64_t binding, uint64_t stamp) {
    if (!trace) return;
    const auto i = trace->attempted.fetch_add(1, std::memory_order_relaxed);
    if (i >= SeekTrace::capacity) return;
    row = &trace->rows[i];
    row->event = event; row->binding = binding; row->entryStamp = stamp;
    row->began = mach_absolute_time();
  }
  void finish(const char *reason) { if (row) row->reason = reason; }
  bool reject(bool value, const char *reason) { if (value) finish(reason); return value; }
  ~SeekTraceWrite() {
    if (!row) return;
    row->ended = mach_absolute_time();
    row->published.store(true, std::memory_order_release);
  }
};
#endif

struct TapBinding;
struct ItemState {
  SEEK_TRACE_ONLY(std::unique_ptr<SeekTrace> seekTrace;)
  std::atomic<bool> retired{false};
  std::atomic<GraphSet *> published{nullptr};
  std::atomic<uint64_t> publishedRevision{0};
  std::atomic<GraphSet *> hazards[3]{};
  // 所有权容器仅在主线程读写；RT 只使用已发布且有 hazard 保护的裸指针。
  std::vector<std::unique_ptr<GraphSet>> graphs;
  std::atomic<uint64_t> seekStamp{0}, acknowledgedSeek{0}, rejectedSeek{0};
  std::atomic<double> targetSeconds{-1}, completedTargetSeconds{-1};
  Report report;
  // 新旧 tap 可短暂重叠，只有取得处理权的回调可访问下面的 DSP 状态。
  std::atomic<TapBinding *> processing{nullptr};
  GraphSet *current = nullptr, *old = nullptr;
  int currentSlot = -1, oldSlot = -1, acquiringSlot = -1;
  uint64_t rtPrepare = 0, rtSeek = 0, resetCount = 0;
  size_t warmup = 0, fadePosition = 0, fadeFrames = 0;
  double lastEnd = -1;
  bool restart = true;
  ReportValues values;
  float input[kChunkFrames * 2]{}, currentOutput[kChunkFrames * 2]{}, oldOutput[kChunkFrames * 2]{};
  float output[kMaximumFrames * 2]{};

  ItemState() {
    for (auto& hazard : hazards) hazard.store(nullptr);
    graphs.reserve(5);
  }
  GraphSet *acquire() {
    acquiringSlot = 0;
    while (acquiringSlot == currentSlot || acquiringSlot == oldSlot) ++acquiringSlot;
    for (size_t attempt = 0; attempt < 3; ++attempt) {
      auto *candidate = published.load();
      hazards[acquiringSlot].store(candidate);
      if (candidate == published.load()) return candidate;
    }
    hazards[acquiringSlot].store(nullptr);
    acquiringSlot = -1;
    return nullptr;
  }
  void clearSlot(int& slot) {
    if (slot >= 0) hazards[slot].store(nullptr);
    slot = -1;
  }
  void reclaim() {
    const auto *keepPublished = published.load();
    const auto *keep0 = hazards[0].load();
    const auto *keep1 = hazards[1].load();
    const auto *keep2 = hazards[2].load();
    graphs.erase(std::remove_if(graphs.begin(), graphs.end(), [&](const auto& entry) {
      const auto *value = entry.get();
      return value != keepPublished && value != keep0 && value != keep1 && value != keep2;
    }), graphs.end());
  }
  void publish(std::unique_ptr<GraphSet> graph) {
    auto *pointer = graph.get();
    graphs.push_back(std::move(graph));
    publishedRevision.store(pointer->config.revision);
    published.store(pointer);
    reclaim();
  }
  void startGraph(GraphSet *next, int sampleRate, bool historyReset) {
    clearSlot(oldSlot);
    old = nullptr;
    if (next == current) {
      clearSlot(acquiringSlot);
    } else {
      if (historyReset) clearSlot(currentSlot);
      else { old = current; oldSlot = currentSlot; }
      current = next;
      currentSlot = acquiringSlot;
      acquiringSlot = -1;
    }
    Graph& graph = current->at(sampleRate);
    graph.reset();
    warmup = static_cast<size_t>((graph.delay * sampleRate + 999999) / 1000000);
    fadeFrames = (graph.processing || old) ? static_cast<size_t>(sampleRate * 0.15) : 0;
    fadePosition = 0;
    const auto ignored = values.ignoredSinkFrames;
    values = {};
    values.ignoredSinkFrames = ignored;
    values.revision = current->config.revision;
    values.rate = sampleRate;
    values.seekEpoch = rtSeek;
    values.resetEpoch = ++resetCount;
    values.prepareGeneration = rtPrepare;
    values.delay = graph.delay;
    values.transitioning = warmup != 0 || fadePosition < fadeFrames;
  }
};
using StateOwner = std::shared_ptr<ItemState>;

struct TapBinding {
  const StateOwner item;
  SEEK_TRACE_ONLY(const uint64_t traceId = item->seekTrace ? ++item->seekTrace->nextBinding : 0;)
  std::atomic<bool> active{true}, planar{false}, supported{false};
  std::atomic<uint64_t> prepareGeneration{0};
  std::atomic<int> rate{0}, controlError{NoFailure};
#if defined(LUKMUSIC_EFFECTS_ACCEPTANCE) && LUKMUSIC_EFFECTS_ACCEPTANCE
  std::atomic<uint64_t> timedCallbacks{0};
  std::atomic<double> firstMediaStart{-1}, lastMediaEnd{-1}, firstProcessedSeekTime{-1};
#endif
  explicit TapBinding(const StateOwner& state) : item(state) {}
};
using TapOwner = std::shared_ptr<TapBinding>;

TapBinding *bindingOf(MTAudioProcessingTapRef tap) {
  return static_cast<TapOwner *>(MTAudioProcessingTapGetStorage(tap))->get();
}
void initializeTap(MTAudioProcessingTapRef, void *info, void **storage) { *storage = info; }
void destroyTapOwner(void *context) { delete static_cast<TapOwner *>(context); }
void finalizeTap(MTAudioProcessingTapRef tap) {
  // 最后的 FFT 及图所有权不能在音频回调线程销毁。
  dispatch_async_f(dispatch_get_main_queue(), MTAudioProcessingTapGetStorage(tap), destroyTapOwner);
}
void prepareTap(MTAudioProcessingTapRef tap, CMItemCount maximumFrames,
                const AudioStreamBasicDescription *format) {
  TapBinding *binding = bindingOf(tap);
  SEEK_TRACE_ONLY(SeekTraceWrite trace(binding->item->seekTrace.get(), "prepare", binding->traceId,
                                       binding->item->seekStamp.load());
                  if (trace.row) { trace.row->format = *format; trace.row->requested = maximumFrames; })
  const bool planar = (format->mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0;
  const bool valid = maximumFrames > 0 && maximumFrames <= kMaximumFrames &&
      format->mFormatID == kAudioFormatLinearPCM &&
      (format->mFormatFlags & kAudioFormatFlagIsFloat) != 0 &&
      (format->mFormatFlags & kAudioFormatFlagIsBigEndian) == 0 &&
      (format->mFormatFlags & kAudioFormatFlagIsPacked) != 0 &&
      format->mBitsPerChannel == 32 && format->mChannelsPerFrame == 2 &&
      format->mBytesPerFrame == (planar ? 4 : 8) &&
      (format->mSampleRate == 44100 || format->mSampleRate == 48000);
  binding->prepareGeneration.fetch_add(1);
  binding->supported.store(false);
  binding->rate.store(valid ? static_cast<int>(format->mSampleRate) : 0);
  binding->planar.store(planar);
  binding->supported.store(valid);
  binding->prepareGeneration.fetch_add(1);
  SEEK_TRACE_ONLY(if (trace.row) trace.row->formatStamp = binding->prepareGeneration.load();
                  trace.finish(valid ? "supported" : "unsupported");)
}
void unprepareTap(MTAudioProcessingTapRef tap) {
  TapBinding *binding = bindingOf(tap);
  SEEK_TRACE_ONLY(SeekTraceWrite trace(binding->item->seekTrace.get(), "unprepare", binding->traceId,
                                       binding->item->seekStamp.load()); trace.finish("unprepared");)
  binding->prepareGeneration.fetch_add(1);
  binding->supported.store(false);
  binding->prepareGeneration.fetch_add(1);
}

bool validBuffers(const AudioBufferList *buffers, bool planar, size_t frames) {
  if (buffers->mNumberBuffers != (planar ? 2 : 1)) return false;
  for (UInt32 i = 0; i < buffers->mNumberBuffers; ++i) {
    const AudioBuffer& buffer = buffers->mBuffers[i];
    if (!buffer.mData || buffer.mNumberChannels != (planar ? 1 : 2) ||
        buffer.mDataByteSize < frames * (planar ? 1 : 2) * sizeof(float)) return false;
  }
  return true;
}
float sampleAt(const AudioBufferList *buffers, bool planar, size_t frame, size_t channel) {
  return planar ? static_cast<const float *>(buffers->mBuffers[channel].mData)[frame]
                : static_cast<const float *>(buffers->mBuffers[0].mData)[frame * 2 + channel];
}
void reportFailure(TapBinding *binding, Failure error, uint64_t sourceSeekStamp) {
  ItemState *state = binding->item.get();
  if (!binding->active.load() || sourceSeekStamp != state->seekStamp.load()) return;
  const auto ignored = state->values.ignoredSinkFrames;
  state->values = {};
  state->values.ignoredSinkFrames = ignored;
  state->values.revision = error == ProcessingFailure && state->current
      ? state->current->config.revision : state->publishedRevision.load();
  state->values.seekEpoch = sourceSeekStamp / 2;
  state->values.prepareGeneration = binding->prepareGeneration.load() / 2;
  state->values.error = error;
  state->values.frames = 0;
  state->report.write(state->values);
  state->restart = true;
}

bool processChunk(ItemState *state, float *destination, size_t count, int rate,
                  uint64_t& effectiveFrames) {
  if (!state->current->at(rate).process(state->input, state->currentOutput, count) ||
      (state->old && !state->old->at(rate).process(state->input, state->oldOutput, count))) return false;
  for (size_t frame = 0; frame < count; ++frame) {
    double mix = 1;
    if (state->warmup) { --state->warmup; mix = 0; }
    else if (state->fadePosition < state->fadeFrames)
      mix = static_cast<double>(++state->fadePosition) / state->fadeFrames;
    if (mix == 1) ++effectiveFrames;
    for (size_t channel = 0; channel < 2; ++channel) {
      const size_t sample = frame * 2 + channel;
      const float dry = state->old ? state->oldOutput[sample] : state->input[sample];
      const float value = mix == 1 ? state->currentOutput[sample]
          : mix == 0 ? dry : static_cast<float>(dry + (state->currentOutput[sample] - dry) * mix);
      if (!std::isfinite(value)) return false;
      destination[sample] = value;
    }
  }
  return true;
}

void processTap(MTAudioProcessingTapRef tap, CMItemCount requested,
                MTAudioProcessingTapFlags SEEK_TRACE_ONLY(flagsIn), AudioBufferList *buffers,
                CMItemCount *received, MTAudioProcessingTapFlags *flags) {
  TapBinding *binding = bindingOf(tap);
  ItemState *state = binding->item.get();
  const uint64_t sourceSeekStamp = state->seekStamp.load();
  SEEK_TRACE_ONLY(SeekTraceWrite trace(state->seekTrace.get(), "process", binding->traceId, sourceSeekStamp);
                  if (trace.row) { trace.row->requested = requested; trace.row->flagsIn = flagsIn; })
  CMTimeRange range = kCMTimeRangeInvalid;
  *received = 0;
  *flags = 0;
  const OSStatus sourceStatus = MTAudioProcessingTapGetSourceAudio(
      tap, requested, buffers, flags, &range, received);
  SEEK_TRACE_ONLY(if (trace.row) {
    trace.row->sourceReturned = mach_absolute_time(); trace.row->range = range;
    trace.row->status = sourceStatus; trace.row->received = *received; trace.row->flagsOut = *flags;
    trace.row->sourceStamp = state->seekStamp.load(); trace.row->activeAfterSource = binding->active.load();
    trace.row->formatStamp = binding->prepareGeneration.load();
  })
  if (SEEK_TRACE_CHECK(state->retired.load(), "retired_after_source") ||
      SEEK_TRACE_CHECK(!binding->active.load(), "inactive_after_source") ||
      SEEK_TRACE_CHECK((sourceSeekStamp & 1), "seek_changing_at_entry") ||
      SEEK_TRACE_CHECK(sourceSeekStamp != state->seekStamp.load(), "seek_changed_during_source")) return;
  TapBinding *running = nullptr;
  if (!state->processing.compare_exchange_strong(running, binding)) {
    if (running == binding) binding->controlError.store(ProcessingFailure);
    SEEK_TRACE_EXIT(running == binding ? "same_binding_busy" : "other_binding_busy");
  }
  struct Exit { ItemState *state; ~Exit() { state->processing.store(nullptr); } } exit{state};
  if (SEEK_TRACE_CHECK(!binding->active.load(), "inactive_after_acquire") ||
      SEEK_TRACE_CHECK(sourceSeekStamp != state->seekStamp.load(), "seek_changed_after_acquire")) return;
  if (sourceStatus != noErr) { reportFailure(binding, SourceFailure, sourceSeekStamp); SEEK_TRACE_EXIT("source_error"); }
  if (*received <= 0) SEEK_TRACE_EXIT("empty");
  const uint64_t formatStamp = binding->prepareGeneration.load();
  if (formatStamp & 1) SEEK_TRACE_EXIT("format_changing");
  if (!binding->supported.load()) { reportFailure(binding, UnsupportedFormat, sourceSeekStamp); SEEK_TRACE_EXIT("unsupported_format"); }
  const size_t frames = static_cast<size_t>(*received);
  const int rate = binding->rate.load();
  const bool planar = binding->planar.load();
  const uint64_t prepare = formatStamp / 2;
  if (formatStamp != binding->prepareGeneration.load()) SEEK_TRACE_EXIT("format_changed");
  if (frames > kMaximumFrames || !validBuffers(buffers, planar, frames)) {
    reportFailure(binding, InvalidBuffer, sourceSeekStamp); SEEK_TRACE_EXIT("invalid_buffer");
  }
  bool allZero = true;
  for (size_t frame = 0; frame < frames; ++frame) {
    for (size_t channel = 0; channel < 2; ++channel) {
      const float value = sampleAt(buffers, planar, frame, channel);
      if (!std::isfinite(value)) { reportFailure(binding, InvalidSample, sourceSeekStamp); SEEK_TRACE_EXIT("invalid_sample"); }
      allZero = allZero && value == 0;
    }
  }
  const double start = CMTimeGetSeconds(range.start);
  const double duration = CMTimeGetSeconds(range.duration);
  if (!CMTIME_IS_NUMERIC(range.start) || !CMTIME_IS_NUMERIC(range.duration) ||
      !std::isfinite(start) || !std::isfinite(duration) || duration <= 0) {
    if (allZero) {
      state->values.ignoredSinkFrames += frames;
      state->report.write(state->values);
    } else reportFailure(binding, InvalidSourceTime, sourceSeekStamp);
    SEEK_TRACE_EXIT(allZero ? "untimed_zero_sink" : "invalid_source_time");
  }
  const uint64_t seekStamp = state->seekStamp.load();
  if (SEEK_TRACE_CHECK(!binding->active.load(), "inactive_after_validation") ||
      SEEK_TRACE_CHECK(seekStamp != sourceSeekStamp, "seek_changed_after_validation")) return;
#if defined(LUKMUSIC_EFFECTS_ACCEPTANCE) && LUKMUSIC_EFFECTS_ACCEPTANCE
  if (binding->timedCallbacks.fetch_add(1) == 0) binding->firstMediaStart.store(start);
  binding->lastMediaEnd.store(start + duration);
#endif
  const uint64_t seek = seekStamp / 2;
  if (seek && state->rejectedSeek.load() == seek) {
    reportFailure(binding, SeekFailure, sourceSeekStamp); SEEK_TRACE_EXIT("rejected_seek");
  }
  size_t prefix = 0;
  bool historyReset = state->restart || prepare != state->rtPrepare;
  const bool startsSeek = seek != state->rtSeek;
  if (startsSeek) {
    double target = state->targetSeconds.load();
    if (target < 0 && state->acknowledgedSeek.load() == seek)
      target = state->completedTargetSeconds.load();
    if (SEEK_TRACE_CHECK(target < 0, "target_unknown") ||
        SEEK_TRACE_CHECK(start > target + 1.5 / rate, "starts_after_target") ||
        SEEK_TRACE_CHECK(start + duration <= target, "ends_before_target")) return;
    const double beforeTarget = std::max(0.0, (target - start) * rate);
    prefix = std::min(frames, static_cast<size_t>(std::max(0.0, std::ceil(beforeTarget - 0.000001))));
    if (prefix == frames) SEEK_TRACE_EXIT("entire_prefix");
    historyReset = true;
  }
  const double processedStart = start + static_cast<double>(prefix) / rate;
  if (state->lastEnd >= 0 && std::fabs(processedStart - state->lastEnd) > 2.0 / rate)
    historyReset = true;
  if ((*flags & kMTAudioProcessingTapFlag_StartOfStream) != 0) historyReset = true;
  state->rtPrepare = prepare;
  if (!state->current || historyReset || !state->values.transitioning) {
    GraphSet *next = state->acquire();
    if (!next) SEEK_TRACE_EXIT("no_published_graph");
    if (next != state->current || historyReset) state->startGraph(next, rate, historyReset);
    else state->clearSlot(state->acquiringSlot);
  }
  if (!state->current) SEEK_TRACE_EXIT("no_current_graph");
  state->restart = false;
  for (size_t frame = 0; frame < prefix; ++frame)
    for (size_t channel = 0; channel < 2; ++channel)
      state->output[frame * 2 + channel] = sampleAt(buffers, planar, frame, channel);
  uint64_t effectiveFrames = 0;
  uint64_t zeroMediaFrames = 0;
  double inputEnergy = 0, outputEnergy = 0, differenceEnergy = 0, maximumAbsOutput = 0;
  for (size_t offset = prefix; offset < frames; offset += kChunkFrames) {
    const size_t count = std::min(kChunkFrames, frames - offset);
    for (size_t frame = 0; frame < count; ++frame)
      for (size_t channel = 0; channel < 2; ++channel)
        state->input[frame * 2 + channel] = sampleAt(buffers, planar, offset + frame, channel);
    if (!processChunk(state, state->output + offset * 2, count, rate, effectiveFrames)) {
      reportFailure(binding, ProcessingFailure, sourceSeekStamp); SEEK_TRACE_EXIT("dsp_failed");
    }
    for (size_t frame = 0; frame < count; ++frame) {
      if (state->input[frame * 2] == 0 && state->input[frame * 2 + 1] == 0) ++zeroMediaFrames;
      for (size_t channel = 0; channel < 2; ++channel) {
        const size_t sample = frame * 2 + channel;
        const float value = state->output[(offset + frame) * 2 + channel];
        inputEnergy += static_cast<double>(state->input[sample]) * state->input[sample];
        outputEnergy += static_cast<double>(value) * value;
        const double difference = static_cast<double>(value) - state->input[sample];
        differenceEnergy += difference * difference;
        maximumAbsOutput = std::max(maximumAbsOutput, std::fabs(static_cast<double>(value)));
      }
    }
  }
  if (SEEK_TRACE_CHECK(seekStamp != state->seekStamp.load(), "seek_changed_before_commit") ||
      SEEK_TRACE_CHECK(!binding->active.load(), "inactive_before_commit") ||
      SEEK_TRACE_CHECK(state->retired.load(), "retired_before_commit") ||
      SEEK_TRACE_CHECK(formatStamp != binding->prepareGeneration.load(), "format_changed_before_commit")) { state->restart = true; return; }
  // 整个缓冲验证、处理成功后才覆盖原声，失败时保留播放器原始 PCM。
  if (planar) {
    for (size_t channel = 0; channel < 2; ++channel) {
      float *destination = static_cast<float *>(buffers->mBuffers[channel].mData);
      for (size_t frame = 0; frame < frames; ++frame)
        destination[frame] = state->output[frame * 2 + channel];
    }
  } else std::memcpy(buffers->mBuffers[0].mData, state->output, frames * 2 * sizeof(float));
  state->rtSeek = seek;
  state->values.seekEpoch = seek;
#if defined(LUKMUSIC_EFFECTS_ACCEPTANCE) && LUKMUSIC_EFFECTS_ACCEPTANCE
  if (startsSeek) binding->firstProcessedSeekTime.store(processedStart);
#endif
  state->lastEnd = start + duration;
  state->values.frames += effectiveFrames;
  state->values.mediaFrames += frames - prefix;
  state->values.zeroMediaFrames += zeroMediaFrames;
  state->values.inputEnergy += inputEnergy;
  state->values.outputEnergy += outputEnergy;
  state->values.differenceEnergy += differenceEnergy;
  state->values.maximumAbsOutput = std::max(state->values.maximumAbsOutput, maximumAbsOutput);
  state->values.error = NoFailure;
  state->values.transitioning = state->warmup != 0 || state->fadePosition < state->fadeFrames;
  if (!state->values.transitioning) {
    state->old = nullptr;
    state->clearSlot(state->oldSlot);
  }
  state->report.write(state->values);
  SEEK_TRACE_ONLY(if (trace.row) trace.row->prefix = prefix; trace.finish("committed");)
}

NSError *makeError(NSInteger code, NSString *message) {
  return [NSError errorWithDomain:@"app.lukmusic.ios.effects" code:code
                        userInfo:@{NSLocalizedDescriptionKey: message}];
}
NSString *failureName(int error) {
  switch (error) {
    case UnsupportedFormat: return @"unsupported_pcm_format";
    case InvalidBuffer: return @"invalid_pcm_buffer";
    case InvalidSample: return @"nonfinite_pcm_sample";
    case InvalidSourceTime: return @"unverified_source_time";
    case SourceFailure: return @"source_audio_failed";
    case ProcessingFailure: return @"effect_processing_failed";
    case SeekFailure: return @"seek_failed";
    case TapReplacementFailure: return @"audio_tap_replacement_failed";
    default: return nil;
  }
}
dispatch_queue_t buildQueue() {
  static dispatch_queue_t queue;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ queue = dispatch_queue_create("app.lukmusic.ios.effects.build", DISPATCH_QUEUE_SERIAL); });
  return queue;
}
struct ImportedOwners {
  std::shared_ptr<const IkImportedPreset> preset;
  std::set<uint64_t> owners;
};
// 该表仅在 buildQueue 上访问，PCM 回调不接触导入注册表。
std::map<int, ImportedOwners>& importedOwners() {
  static std::map<int, ImportedOwners> values;
  return values;
}
void releaseImports(uint64_t owner, int selected = 0) {
  auto& values = importedOwners();
  for (auto entry = values.begin(); entry != values.end();) {
    if (selected == 0 || entry->first == selected) entry->second.owners.erase(owner);
    if (entry->second.owners.empty()) {
      ik_impulse_remove_imported(entry->first);
      entry = values.erase(entry);
    } else ++entry;
  }
}
std::atomic<uint64_t> nextOwner{1};
}

@interface LukMusicEffectsItem : NSObject {
@public
  StateOwner state;
  TapOwner binding;
}
@property(nonatomic, strong) AVPlayerItem *item;
@property(nonatomic, strong, nullable) AVAssetTrack *track;
@property(nonatomic, strong, nullable) AVAudioMix *mix;
@property(nonatomic, weak, nullable) AVPlayer *seekingPlayer;
@property(nonatomic, copy, nullable) float (^intendedRate)(void);
@property(nonatomic) BOOL resumeAfterSeek;
@property(nonatomic, copy, nullable) void (^completion)(NSError * _Nullable);
@end
@implementation LukMusicEffectsItem
- (instancetype)init {
  if ((self = [super init])) state = std::make_shared<ItemState>();
  return self;
}
@end

static NSError *attachFreshTap(LukMusicEffectsItem *record) {
  if (record.item.audioMix != record.mix) return makeError(13, @"item_audio_mix_already_owned");
  TapOwner next;
  try { next = std::make_shared<TapBinding>(record->state); }
  catch (...) { return makeError(14, @"effect_state_creation_failed"); }
  auto *owner = new (std::nothrow) TapOwner(next);
  if (!owner) return makeError(14, @"effect_state_creation_failed");
  MTAudioProcessingTapCallbacks callbacks{};
  callbacks.version = kMTAudioProcessingTapCallbacksVersion_0;
  callbacks.clientInfo = owner;
  callbacks.init = initializeTap; callbacks.finalize = finalizeTap;
  callbacks.prepare = prepareTap; callbacks.unprepare = unprepareTap; callbacks.process = processTap;
  MTAudioProcessingTapRef tap = nullptr;
  const OSStatus status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks,
      kMTAudioProcessingTapCreationFlag_PreEffects, &tap);
  if (status != noErr || !tap) { delete owner; return makeError(status, @"audio_tap_creation_failed"); }
  AVMutableAudioMixInputParameters *parameters =
      [AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:record.track];
  parameters.audioTapProcessor = tap;
  AVMutableAudioMix *mix = [AVMutableAudioMix audioMix];
  mix.inputParameters = @[parameters];
  if (record->binding) {
    record->binding->active.store(false);
    record.item.audioMix = nil;
  }
  record->binding = std::move(next);
  record.item.audioMix = mix;
  record.mix = record.item.audioMix;
  SEEK_TRACE_ONLY(SeekTraceWrite trace(record->state->seekTrace.get(), "installed", record->binding->traceId,
                                       record->state->seekStamp.load()); trace.finish("installed");)
  CFRelease(tap);
  return nil;
}

@interface LukMusicEffectsOperation : NSObject
@property(nonatomic) NSUInteger effect;
@property(nonatomic) uint64_t revision;
@property(nonatomic, copy) void (^completion)(NSError * _Nullable);
@end
@implementation LukMusicEffectsOperation
@end

@interface LukMusicIosEffectsSession () {
  NSMapTable<AVPlayerItem *, LukMusicEffectsItem *> *_items;
  __weak AVPlayerItem *_currentItem;
  NSMutableArray<LukMusicEffectsOperation *> *_operations;
  Configuration _desired, _committed;
  uint64_t _revision, _owner, _seekSerial;
  BOOL _disposed, _building, _rebuildNeeded;
  SEEK_TRACE_ONLY(BOOL _captureAcceptanceSeek;)
  dispatch_source_t _reclaimer;
}
- (void)scheduleBuild;
- (void)attachIfReady:(LukMusicEffectsItem *)record;
- (void)applyConfiguration:(Configuration)configuration effect:(NSUInteger)effect
               completion:(void (^)(NSError * _Nullable))completion;
- (NSDictionary<NSString *, id> *)readEffect:(NSUInteger)effect;
@end

@implementation LukMusicIosEffectsSession

- (instancetype)init {
  if ((self = [super init])) {
    _items = [NSMapTable strongToStrongObjectsMapTable];
    _operations = [NSMutableArray array];
    _owner = nextOwner.fetch_add(1);
    _reclaimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(_reclaimer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC),
                             NSEC_PER_SEC, NSEC_PER_SEC / 10);
    __weak LukMusicIosEffectsSession *weakSelf = self;
    dispatch_source_set_event_handler(_reclaimer, ^{
      LukMusicIosEffectsSession *session = weakSelf;
      if (!session) return;
      for (LukMusicEffectsItem *record in session->_items.objectEnumerator.allObjects)
        record->state->reclaim();
    });
    dispatch_resume(_reclaimer);
  }
  return self;
}

- (void)prepareItem:(AVPlayerItem *)item completion:(void (^)(NSError * _Nullable))completion {
  if (_disposed) { completion(makeError(10, @"session_disposed")); return; }
  LukMusicEffectsItem *existing = [_items objectForKey:item];
  if (existing) {
    completion(existing.mix ? nil : makeError(11, @"item_preparation_in_progress"));
    return;
  }
  LukMusicEffectsItem *record;
  try { record = [[LukMusicEffectsItem alloc] init];
    SEEK_TRACE_ONLY(if (_captureAcceptanceSeek) record->state->seekTrace = std::make_unique<SeekTrace>();)
  }
  catch (...) { completion(makeError(14, @"effect_state_creation_failed")); return; }
  record.item = item;
  record.completion = completion;
  [_items setObject:record forKey:item];
  [self scheduleBuild];
  __weak LukMusicIosEffectsSession *weakSelf = self;
  [item.asset loadValuesAsynchronouslyForKeys:@[@"tracks"] completionHandler:^{
    dispatch_async(dispatch_get_main_queue(), ^{
      LukMusicIosEffectsSession *session = weakSelf;
      if (!session || session->_disposed || [session->_items objectForKey:item] != record) return;
      NSError *error = nil;
      if ([item.asset statusOfValueForKey:@"tracks" error:&error] == AVKeyValueStatusLoaded)
        record.track = [item.asset tracksWithMediaType:AVMediaTypeAudio].firstObject;
      if (!record.track) {
        void (^callback)(NSError *) = record.completion;
        record.completion = nil;
        [session retireItem:item];
        if (callback) callback(error ?: makeError(12, @"audio_track_unavailable"));
        return;
      }
      [session attachIfReady:record];
    });
  }];
}

- (void)attachIfReady:(LukMusicEffectsItem *)record {
  if (_disposed || record->state->retired.load() || record.mix || !record.track ||
      !record->state->published.load() || _building || _rebuildNeeded) return;
  NSError *error = attachFreshTap(record);
  void (^callback)(NSError *) = record.completion;
  record.completion = nil;
  if (error) [self retireItem:record.item];
  if (callback) callback(error);
}

- (void)scheduleBuild {
  if (_disposed) return;
  _rebuildNeeded = YES;
  if (_building) return;
  _building = YES;
  _rebuildNeeded = NO;
  const Configuration configuration = _desired;
  const uint64_t owner = _owner;
  NSArray<LukMusicEffectsItem *> *records = _items.objectEnumerator.allObjects;
  NSMutableArray<LukMusicEffectsItem *> *pending = [NSMutableArray array];
  for (LukMusicEffectsItem *record in records) {
    if (!record->state->published.load() ||
        record->state->publishedRevision.load() != configuration.revision) [pending addObject:record];
  }
  NSArray<LukMusicEffectsItem *> *buildRecords = [pending copy];
  __weak LukMusicIosEffectsSession *weakSelf = self;
  dispatch_async(buildQueue(), ^{
    std::shared_ptr<std::vector<std::unique_ptr<GraphSet>>> graphs;
    NSError *error = nil;
    try {
      if (configuration.impulse && configuration.preset < 0) {
        const auto existing = importedOwners().find(configuration.preset);
        if (existing == importedOwners().end() || !existing->second.owners.count(owner))
          throw std::runtime_error("impulse_import_not_owned");
      }
      graphs = std::make_shared<std::vector<std::unique_ptr<GraphSet>>>();
      const NSUInteger count = std::max<NSUInteger>(1, buildRecords.count);
      graphs->reserve(count);
      for (NSUInteger i = 0; i < count; ++i)
        graphs->push_back(std::make_unique<GraphSet>(configuration));
    } catch (const std::exception& exception) {
      error = makeError(14, [NSString stringWithUTF8String:exception.what()]);
    } catch (...) { error = makeError(14, @"effect_graph_creation_failed"); }
    dispatch_async(dispatch_get_main_queue(), ^{
      LukMusicIosEffectsSession *session = weakSelf;
      if (!session || session->_disposed) return;
      session->_building = NO;
      if (session->_rebuildNeeded) { [session scheduleBuild]; return; }
      if (!error) {
        for (NSUInteger i = 0; i < buildRecords.count; ++i) {
          LukMusicEffectsItem *record = buildRecords[i];
          if (!record->state->retired.load()) record->state->publish(std::move((*graphs)[i]));
        }
        session->_committed = configuration;
      } else session->_desired = session->_committed;
      NSArray<LukMusicEffectsOperation *> *operations = [session->_operations copy];
      [session->_operations removeAllObjects];
      for (LukMusicEffectsOperation *operation in operations) operation.completion(error);
      for (LukMusicEffectsItem *record in records) {
        if (error && record.completion) {
          void (^callback)(NSError *) = record.completion;
          record.completion = nil;
          [session retireItem:record.item];
          callback(error);
        } else [session attachIfReady:record];
      }
    });
  });
}

- (void)applyConfiguration:(Configuration)configuration effect:(NSUInteger)effect
               completion:(void (^)(NSError * _Nullable))completion {
  if (_disposed) { completion(makeError(10, @"session_disposed")); return; }
  NSMutableArray<LukMusicEffectsOperation *> *superseded = [NSMutableArray array];
  for (LukMusicEffectsOperation *operation in [_operations copy]) {
    if (operation.effect == effect) {
      [_operations removeObject:operation];
      [superseded addObject:operation];
    }
  }
  configuration.revision = ++_revision;
  _desired = configuration;
  LukMusicEffectsOperation *operation = [[LukMusicEffectsOperation alloc] init];
  operation.effect = effect; operation.revision = _revision; operation.completion = completion;
  [_operations addObject:operation];
  [self scheduleBuild];
  for (LukMusicEffectsOperation *old in superseded)
    old.completion(makeError(15, @"effect_request_superseded"));
}

- (void)applyEqualizer:(NSDictionary<NSString *, id> *)settings requestId:(uint64_t)requestId
            completion:(void (^)(NSError * _Nullable))completion {
  NSArray *gains = settings[@"bandGains"];
  if (!requestId || ![gains isKindOfClass:NSArray.class] || gains.count != 5 ||
      ![settings[@"enabled"] isKindOfClass:NSNumber.class]) {
    completion(makeError(16, @"invalid_equalizer_settings")); return;
  }
  Configuration configuration = _desired;
  for (NSUInteger i = 0; i < 5; ++i) {
    if (![gains[i] isKindOfClass:NSNumber.class]) { completion(makeError(16, @"invalid_equalizer_settings")); return; }
    const double gain = [gains[i] doubleValue];
    if (!std::isfinite(gain) || gain < -12 || gain > 12) { completion(makeError(16, @"invalid_equalizer_settings")); return; }
    configuration.gains[i] = gain;
  }
  configuration.equalizer = [settings[@"enabled"] boolValue];
  configuration.request[0] = requestId;
  [self applyConfiguration:configuration effect:0 completion:completion];
}

- (void)applySpatial:(NSDictionary<NSString *, id> *)settings requestId:(uint64_t)requestId
          completion:(void (^)(NSError * _Nullable))completion {
  for (NSString *key in @[@"enabled", @"strength", @"azimuth", @"elevation"]) {
    if (![settings[key] isKindOfClass:NSNumber.class]) { completion(makeError(16, @"invalid_spatial_settings")); return; }
  }
  Configuration configuration = _desired;
  configuration.spatial = [settings[@"enabled"] boolValue];
  configuration.strength = [settings[@"strength"] doubleValue];
  configuration.azimuth = [settings[@"azimuth"] doubleValue];
  configuration.elevation = [settings[@"elevation"] doubleValue];
  if (!requestId || !std::isfinite(configuration.strength) || configuration.strength < 0 || configuration.strength > 1 ||
      !std::isfinite(configuration.azimuth) || configuration.azimuth < -180 || configuration.azimuth > 180 ||
      !std::isfinite(configuration.elevation) || configuration.elevation < -30 || configuration.elevation > 30) {
    completion(makeError(16, @"invalid_spatial_settings")); return;
  }
  configuration.request[1] = requestId;
  [self applyConfiguration:configuration effect:1 completion:completion];
}

- (void)applyImpulse:(NSDictionary<NSString *, id> *)settings requestId:(uint64_t)requestId
          completion:(void (^)(NSError * _Nullable))completion {
  NSNumber *presetId = settings[@"presetId"] ?: @0;
  if (!requestId || ![settings[@"enabled"] isKindOfClass:NSNumber.class] ||
      ![presetId isKindOfClass:NSNumber.class]) {
    completion(makeError(16, @"invalid_impulse_settings")); return;
  }
  Configuration configuration = _desired;
  configuration.impulse = [settings[@"enabled"] boolValue];
  const double preset = presetId.doubleValue;
  if (!std::isfinite(preset) || preset <= INT_MIN || preset > INT_MAX || preset != std::floor(preset)) {
    completion(makeError(16, @"invalid_impulse_settings")); return;
  }
  configuration.preset = presetId.intValue;
  configuration.request[2] = requestId;
  [self applyConfiguration:configuration effect:2 completion:completion];
}

- (void)setCurrentItem:(AVPlayerItem *)item {
  if (_disposed || _currentItem == item) return;
  if (_currentItem) {
    LukMusicEffectsItem *previous = [_items objectForKey:_currentItem];
    previous.seekingPlayer = nil;
    previous.intendedRate = nil;
    previous.resumeAfterSeek = NO;
  }
  _currentItem = item;
}

- (BOOL)deferPlaybackForPlayer:(AVPlayer *)player callerWillResume:(BOOL)callerWillResume {
  AVPlayerItem *item = player.currentItem;
  LukMusicEffectsItem *record = item ? [_items objectForKey:item] : nil;
  if (!record || record.seekingPlayer != player) return NO;
  if (!callerWillResume) record.resumeAfterSeek = YES;
  return YES;
}

- (uint64_t)seekItem:(AVPlayerItem *)item toTime:(CMTime)time player:(AVPlayer *)player
         intendedRate:(float (^)(void))intendedRate completion:(void (^)(BOOL))completion {
  LukMusicEffectsItem *record = [_items objectForKey:item];
  const BOOL currentItem = player.currentItem == item;
  const BOOL coordinate = player && record.mix && intendedRate &&
      (_committed.needsPCM() || record.seekingPlayer == player);
  if (coordinate) {
    if (record.seekingPlayer != player) record.resumeAfterSeek = NO;
    record.seekingPlayer = player;
    record.intendedRate = intendedRate;
    // 正在播放时重挂 tap 会让 AVPlayer 消耗目标首段。先停实际时钟，再让原控制方决定是否恢复。
    if (currentItem && player.rate != 0) {
      record.resumeAfterSeek = YES;
      [player pause];
    }
  }
  const uint64_t epoch = [self willSeekItem:item toTime:time];
  __weak LukMusicIosEffectsSession *weakSession = self;
  __weak AVPlayerItem *weakItem = item;
  __weak AVPlayer *weakPlayer = player;
  SEEK_TRACE_ONLY(const BOOL traceSeek = epoch && record->state->seekTrace;
                  if (traceSeek) [self recordAcceptanceSeek:item epoch:epoch target:time
                                                   finished:nil hostTime:mach_absolute_time()];)
  [item seekToTime:time toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero completionHandler:^(BOOL finished) {
    SEEK_TRACE_ONLY(const uint64_t returned = traceSeek ? mach_absolute_time() : 0;)
    dispatch_async(dispatch_get_main_queue(), ^{
      LukMusicIosEffectsSession *session = weakSession;
      AVPlayerItem *source = weakItem;
      LukMusicEffectsItem *latest = session && source ? [session->_items objectForKey:source] : nil;
      const BOOL current = latest && epoch && latest->state->seekStamp.load() == epoch * 2;
      AVPlayer *transport = weakPlayer;
      const BOOL sameItem = !currentItem || (transport && transport.currentItem == source &&
                                             (!coordinate || latest.seekingPlayer == transport));
      if (current) {
        SEEK_TRACE_ONLY(if (traceSeek) [session recordAcceptanceSeek:source epoch:epoch target:time
                                                            finished:@(finished) hostTime:returned];)
        [session didSeekItem:source atTime:time epoch:epoch finished:finished && sameItem];
      }
      if (completion) completion(finished && sameItem && (!epoch || current));
    });
  }];
  return epoch;
}

- (uint64_t)willSeekItem:(AVPlayerItem *)item { return [self willSeekItem:item toTime:kCMTimeInvalid]; }

- (uint64_t)willSeekItem:(AVPlayerItem *)item toTime:(CMTime)time {
  LukMusicEffectsItem *record = [_items objectForKey:item];
  if (_disposed || !record || record->state->retired.load()) return 0;
  ItemState *state = record->state.get();
  const uint64_t previousEpoch = state->seekStamp.load() / 2;
  const bool superseded = previousEpoch && state->acknowledgedSeek.load() != previousEpoch;
  const uint64_t epoch = ++_seekSerial;
  const double target = CMTimeGetSeconds(time);
  state->seekStamp.store(epoch * 2 - 1);
  state->targetSeconds.store(CMTIME_IS_NUMERIC(time) && std::isfinite(target) && target >= 0 ? target : -1);
  state->completedTargetSeconds.store(-1);
  state->acknowledgedSeek.store(0); state->rejectedSeek.store(0);
  // 同一已启动的 PreEffects tap 在 seek 后可能丢失目标首段；为这次定位建立独立的源回调。
  // 还未 prepare 的入队 / clip 初始定位直接使用原来的新 tap。
  if (record->binding && (superseded || record->binding->prepareGeneration.load() != 0)) {
    if (attachFreshTap(record)) {
      record->binding->active.store(false);
      record->binding->controlError.store(TapReplacementFailure);
    }
  }
  state->seekStamp.store(epoch * 2);
  return epoch;
}

- (void)didSeekItem:(AVPlayerItem *)item atTime:(CMTime)time epoch:(uint64_t)epoch finished:(BOOL)finished {
  LukMusicEffectsItem *record = [_items objectForKey:item];
  if (_disposed || !record || !epoch || record->state->retired.load()) return;
  ItemState *state = record->state.get();
  if (state->seekStamp.load() != epoch * 2) return;
  const double target = CMTimeGetSeconds(time);
  if (finished && CMTIME_IS_NUMERIC(time) && std::isfinite(target) && target >= 0) {
    state->completedTargetSeconds.store(target);
    state->acknowledgedSeek.store(epoch);
  } else {
    state->rejectedSeek.store(epoch);
  }
  AVPlayer *player = record.seekingPlayer;
  const BOOL resume = record.resumeAfterSeek;
  float (^intendedRate)(void) = record.intendedRate;
  record.seekingPlayer = nil;
  record.intendedRate = nil;
  record.resumeAfterSeek = NO;
  // 最新一次失败也应归还我们暂持的时钟，旧请求、换曲、用户暂停都不能重新开播。
  if (resume && player.currentItem == item && player.rate == 0 && intendedRate) {
    const float rate = intendedRate();
    if (std::isfinite(rate) && rate != 0) player.rate = rate;
  }
}

- (NSDictionary<NSString *, id> *)readEffect:(NSUInteger)effect {
  const Configuration configuration = _committed;
  const bool needsPCM = configuration.needsPCM(effect);
  AVPlayerItem *current = _currentItem;
  LukMusicEffectsItem *record = current ? [_items objectForKey:current] : nil;
  ReportValues report;
  uint64_t seek = 0;
  bool accepted = false;
  int errorCode = NoFailure;
  if (record && !record->state->retired.load()) {
    const uint64_t stamp = record->state->seekStamp.load();
    seek = stamp / 2;
    report = record->state->report.read();
    TapBinding *binding = record->binding.get();
    const bool supported = binding && binding->active.load() && binding->supported.load();
    const uint64_t prepare = binding ? binding->prepareGeneration.load() : 0;
    accepted = !(stamp & 1) && stamp == record->state->seekStamp.load() &&
        (!seek || (record->state->acknowledgedSeek.load() == seek &&
                   record->state->rejectedSeek.load() != seek)) &&
        report.seekEpoch == seek && report.revision == configuration.revision &&
        supported && report.prepareGeneration * 2 == prepare;
    if (report.revision == configuration.revision && report.seekEpoch == seek &&
        report.prepareGeneration * 2 == prepare) errorCode = report.error;
    if (seek && record->state->rejectedSeek.load() == seek) errorCode = SeekFailure;
    const int controlError = binding ? binding->controlError.load() : NoFailure;
    if (controlError != NoFailure) { errorCode = controlError; accepted = false; }
  }
  const uint64_t frames = accepted ? report.frames : 0;
  NSMutableDictionary<NSString *, id> *result = [@{
    @"requestId": @(configuration.request[effect]), @"processedFrames": @(frames),
    @"needsPCM": @(needsPCM), @"inputEnergy": @(accepted ? report.inputEnergy : 0),
    @"outputEnergy": @(accepted ? report.outputEnergy : 0),
    @"inputOutputDifferenceEnergy": @(accepted ? report.differenceEnergy : 0),
    @"maximumAbsOutput": @(accepted ? report.maximumAbsOutput : 0),
    @"mediaFrames": @(accepted ? report.mediaFrames : 0),
    @"zeroMediaFrames": @(accepted ? report.zeroMediaFrames : 0),
    @"ignoredSinkFrames": @(report.ignoredSinkFrames), @"seekEpoch": @(seek),
    @"appliedSeekEpoch": @(accepted ? report.seekEpoch : 0),
    @"resetEpoch": @(accepted ? report.resetEpoch : 0),
    @"prepareGeneration": @(accepted ? report.prepareGeneration : 0),
    @"enabled": @(needsPCM && frames > 0), @"sampleRate": @(accepted ? report.rate : 0),
    @"delayMicroseconds": @(effect == 2 && accepted ? report.delay : 0),
    @"transitioning": @(needsPCM && (!accepted || report.transitioning)),
    @"presetId": @(configuration.preset)
  } mutableCopy];
#if defined(LUKMUSIC_EFFECTS_ACCEPTANCE) && LUKMUSIC_EFFECTS_ACCEPTANCE
  if (record && record->binding) {
    TapBinding *binding = record->binding.get();
    result[@"tapTimedCallbacks"] = @(binding->timedCallbacks.load());
    result[@"tapFirstMediaStart"] = @(binding->firstMediaStart.load());
    result[@"tapLastMediaEnd"] = @(binding->lastMediaEnd.load());
    result[@"firstProcessedSeekTime"] = @(binding->firstProcessedSeekTime.load());
    result[@"acknowledgedSeekEpoch"] = @(record->state->acknowledgedSeek.load());
    result[@"reportedSeekEpoch"] = @(report.seekEpoch);
  }
#endif
  NSString *error = needsPCM ? failureName(errorCode) : nil;
  NSString *processingError = failureName(errorCode);
  if (processingError) result[@"processingError"] = processingError;
  if (_disposed) result[@"error"] = @"session_disposed";
  else if (error) result[@"error"] = error;
  return result;
}
- (NSDictionary<NSString *, id> *)readEqualizer { return [self readEffect:0]; }
- (NSDictionary<NSString *, id> *)readSpatial { return [self readEffect:1]; }
- (NSDictionary<NSString *, id> *)readImpulse { return [self readEffect:2]; }

- (void)importImpulse:(int)presetId path:(NSString *)path completion:(void (^)(NSError * _Nullable))completion {
  if (_disposed) { completion(makeError(10, @"session_disposed")); return; }
  if (presetId >= 0 || presetId == INT_MIN || !path.length) { completion(makeError(2, @"invalid_impulse_import")); return; }
  const uint64_t owner = _owner;
  __weak LukMusicIosEffectsSession *weakSelf = self;
  dispatch_async(buildQueue(), ^{
    int code = 0;
    try {
      std::shared_ptr<const IkImportedPreset> candidate;
      code = ik_impulse_read_imported(path.fileSystemRepresentation, candidate);
      if (!code) {
        auto& registry = importedOwners();
        auto existing = registry.find(presetId);
        if (existing != registry.end()) {
          if (existing->second.preset->original != candidate->original) code = 8;
          else existing->second.owners.insert(owner);
        } else {
          auto inserted = registry.emplace(presetId, ImportedOwners{candidate, {owner}}).first;
          code = ik_impulse_import_file(presetId, path.fileSystemRepresentation);
          if (code) registry.erase(inserted);
          else {
            const auto stored = ik_impulse_find_imported(presetId);
            if (!stored) { registry.erase(inserted); code = 6; }
            else inserted->second.preset = stored;
          }
        }
      }
    } catch (...) { code = 6; }
    dispatch_async(dispatch_get_main_queue(), ^{
      LukMusicIosEffectsSession *session = weakSelf;
      if (!session || session->_disposed) { completion(makeError(10, @"session_disposed")); return; }
      completion(code ? makeError(code, @"impulse_import_failed") : nil);
    });
  });
}

- (void)removeImportedImpulse:(int)presetId completion:(void (^)(NSError * _Nullable))completion {
  if (_disposed) { completion(makeError(10, @"session_disposed")); return; }
  if (presetId >= 0) { completion(makeError(2, @"invalid_impulse_import")); return; }
  if (_desired.impulse && _desired.preset == presetId) {
    completion(makeError(17, @"disable_impulse_before_removing")); return;
  }
  const uint64_t owner = _owner;
  dispatch_async(buildQueue(), ^{
    releaseImports(owner, presetId);
    dispatch_async(dispatch_get_main_queue(), ^{ completion(nil); });
  });
}

- (void)retireItem:(AVPlayerItem *)item {
  LukMusicEffectsItem *record = [_items objectForKey:item];
  if (!record) return;
  record->state->retired.store(true);
  record->state->published.store(nullptr);
  if (record.mix && item.audioMix == record.mix) item.audioMix = nil;
  record.mix = nil;
  if (_currentItem == item) _currentItem = nil;
  [_items removeObjectForKey:item];
  void (^callback)(NSError *) = record.completion;
  record.completion = nil;
  if (callback) callback(makeError(18, @"item_retired"));
}

- (void)dispose {
  if (_disposed) return;
  _disposed = YES;
  if (_reclaimer) { dispatch_source_cancel(_reclaimer); _reclaimer = nil; }
  NSArray<LukMusicEffectsOperation *> *operations = [_operations copy];
  [_operations removeAllObjects];
  for (LukMusicEffectsOperation *operation in operations)
    operation.completion(makeError(10, @"session_disposed"));
  for (LukMusicEffectsItem *record in _items.objectEnumerator.allObjects) [self retireItem:record.item];
  _currentItem = nil;
  const uint64_t owner = _owner;
  dispatch_async(buildQueue(), ^{ releaseImports(owner); });
}
- (void)dealloc { [self dispose]; }
@end

#if defined(LUKMUSIC_EFFECTS_ACCEPTANCE) && LUKMUSIC_EFFECTS_ACCEPTANCE
static NSArray *seekTraceTime(CMTime time) {
  return @[@(time.value), @(time.timescale), @(time.flags), @(time.epoch)];
}

@implementation LukMusicIosEffectsSession (SeekTraceAcceptance)
- (void)enableAcceptanceSeekTrace { _captureAcceptanceSeek = YES; }

- (void)recordAcceptanceSeek:(AVPlayerItem *)item epoch:(uint64_t)epoch target:(CMTime)target
                    finished:(NSNumber *)finished hostTime:(uint64_t)ticks {
  LukMusicEffectsItem *itemRecord = [_items objectForKey:item];
  if (!itemRecord || !itemRecord->binding) return;
  SeekTraceWrite trace(itemRecord->state->seekTrace.get(), finished ? "seek_completion" : "seek_issue",
                       itemRecord->binding->traceId, itemRecord->state->seekStamp.load());
  if (trace.row) {
    trace.row->commandTicks = ticks; trace.row->requestEpoch = epoch; trace.row->range.start = target;
  }
  trace.finish(!finished ? "issued" : finished.boolValue ? "finished" : "cancelled");
}

- (NSDictionary *)acceptanceSeekTraceForItem:(AVPlayerItem *)item {
  LukMusicEffectsItem *record = [_items objectForKey:item];
  SeekTrace *log = record ? record->state->seekTrace.get() : nullptr;
  if (!log) return @{@"complete": @NO, @"error": @"trace_not_enabled"};
  // 首次读取固定到该时刻已经预留的槽；之后到达的回调不阻塞停止后的快照。
  if (log->cutoff == UINT64_MAX) log->cutoff = log->attempted.load();
  const uint64_t count = std::min<uint64_t>(log->cutoff, SeekTrace::capacity);
  NSMutableArray *rows = [NSMutableArray arrayWithCapacity:count];
  uint64_t pending = 0, unknown = 0;
  for (uint64_t i = 0; i < count; ++i) {
    const auto& r = log->rows[i];
    if (!r.published.load(std::memory_order_acquire)) { ++pending; continue; }
    if (!r.reason) ++unknown;
    NSMutableDictionary *row = [@{
      @"sequence": @(i + 1), @"event": @(r.event), @"reason": r.reason ? @(r.reason) : @"unclassified",
      @"binding": @(r.binding), @"entrySeekStamp": @(r.entryStamp),
      @"beganTicks": @(r.began), @"endedTicks": @(r.ended)
    } mutableCopy];
    if (r.sourceReturned) {
      [row addEntriesFromDictionary:@{
        @"sourceTicks": @(r.sourceReturned), @"sourceSeekStamp": @(r.sourceStamp),
        @"activeAfterSource": @(r.activeAfterSource), @"prepareStamp": @(r.formatStamp),
        @"requested": @(r.requested), @"received": @(r.received), @"status": @(r.status),
        @"flagsIn": @(r.flagsIn), @"flagsOut": @(r.flagsOut), @"prefix": @(r.prefix),
        @"start": seekTraceTime(r.range.start), @"duration": seekTraceTime(r.range.duration)
      }];
    } else if (r.commandTicks) {
      row[@"commandTicks"] = @(r.commandTicks); row[@"requestedEpoch"] = @(r.requestEpoch);
      row[@"target"] = seekTraceTime(r.range.start);
    } else if (std::strcmp(r.event, "prepare") == 0) {
      const auto& f = r.format;
      row[@"asbd"] = @{@"rate": @(f.mSampleRate), @"formatID": @(f.mFormatID), @"flags": @(f.mFormatFlags),
                       @"channels": @(f.mChannelsPerFrame), @"bits": @(f.mBitsPerChannel),
                       @"bytesPerFrame": @(f.mBytesPerFrame), @"maximumFrames": @(r.requested),
                       @"prepareStamp": @(r.formatStamp)};
    }
    [rows addObject:row];
  }
  mach_timebase_info_data_t tb{};
  mach_timebase_info(&tb);
  return @{@"complete": @(count != 0 && !pending && !unknown && count == log->cutoff),
           @"attemptedThroughCutoff": @(log->cutoff), @"overflow": @(log->cutoff - count),
           @"pending": @(pending), @"unclassified": @(unknown), @"capacity": @(SeekTrace::capacity),
           @"machTimebaseNumer": @(tb.numer), @"machTimebaseDenom": @(tb.denom),
           @"cmTimeFields": @[@"value", @"timescale", @"flags", @"epoch"], @"rows": rows};
}
@end

namespace {
bool acceptanceNumber(NSDictionary *values, NSString *key, double minimum,
                      double maximum, double& output) {
  id value = values[key];
  if (![value isKindOfClass:NSNumber.class]) return false;
  const double number = [value doubleValue];
  if (!std::isfinite(number) || number < minimum || number > maximum) return false;
  output = number;
  return true;
}
bool acceptanceConfiguration(NSDictionary *settings, Configuration& configuration) {
  if (![settings isKindOfClass:NSDictionary.class]) return false;
  for (NSString *key in @[@"equalizer", @"spatial", @"impulse"]) {
    id section = settings[key];
    if (section && (![section isKindOfClass:NSDictionary.class] ||
                    ![section[@"enabled"] isKindOfClass:NSNumber.class])) return false;
  }
  NSDictionary *eq = settings[@"equalizer"];
  if (eq) {
    NSArray *gains = eq[@"bandGains"];
    if (![gains isKindOfClass:NSArray.class] || gains.count != 5) return false;
    configuration.equalizer = [eq[@"enabled"] boolValue];
    for (NSUInteger i = 0; i < gains.count; ++i) {
      if (![gains[i] isKindOfClass:NSNumber.class]) return false;
      const double gain = [gains[i] doubleValue];
      if (!std::isfinite(gain) || gain < -12 || gain > 12) return false;
      configuration.gains[i] = gain;
    }
  }
  NSDictionary *spatial = settings[@"spatial"];
  if (spatial) {
    configuration.spatial = [spatial[@"enabled"] boolValue];
    if (!acceptanceNumber(spatial, @"strength", 0, 1, configuration.strength) ||
        !acceptanceNumber(spatial, @"azimuth", -180, 180, configuration.azimuth) ||
        !acceptanceNumber(spatial, @"elevation", -30, 30, configuration.elevation)) return false;
  }
  NSDictionary *impulse = settings[@"impulse"];
  if (impulse) {
    configuration.impulse = [impulse[@"enabled"] boolValue];
    double preset = 0;
    if (!acceptanceNumber(impulse, @"presetId", static_cast<double>(INT_MIN) + 1,
                          INT_MAX, preset) || preset != std::floor(preset)) return false;
    configuration.preset = static_cast<int>(preset);
  }
  return true;
}
bool acceptanceBoundary(NSDictionary *options, NSString *key, size_t frames, size_t& target) {
  if (!options[key]) { target = frames + 1; return true; }
  double value = 0;
  if (!acceptanceNumber(options, key, 0, frames, value) || value != std::floor(value)) return false;
  target = static_cast<size_t>(value);
  return true;
}
}

@implementation LukMusicIosEffectsAcceptance
+ (NSDictionary<NSString *, id> *)processStereo:(NSData *)pcm
                                    sampleRate:(NSInteger)sampleRate
                                      settings:(NSDictionary<NSString *, id> *)settings
                                       options:(NSDictionary<NSString *, id> *)options {
  if (![pcm isKindOfClass:NSData.class] || pcm.length % (2 * sizeof(float)) ||
      (sampleRate != 44100 && sampleRate != 48000) ||
      ![options isKindOfClass:NSDictionary.class]) return @{@"error": @"invalid_acceptance_input"};
  Configuration configuration, nextConfiguration;
  configuration.revision = 1; nextConfiguration.revision = 2;
  if (!acceptanceConfiguration(settings, configuration)) return @{@"error": @"invalid_acceptance_settings"};
  const size_t frames = pcm.length / (2 * sizeof(float));
  size_t resetAt = 0, transitionAt = 0;
  if (!acceptanceBoundary(options, @"resetAtFrame", frames, resetAt) ||
      !acceptanceBoundary(options, @"transitionAtFrame", frames, transitionAt) ||
      (transitionAt <= frames && !acceptanceConfiguration(options[@"nextSettings"], nextConfiguration)))
    return @{@"error": @"invalid_acceptance_options"};
  NSArray *chunks = options[@"chunkFrames"] ?: @[@256];
  if (![chunks isKindOfClass:NSArray.class] || !chunks.count) return @{@"error": @"invalid_acceptance_chunks"};
  for (id chunk in chunks) {
    if (![chunk isKindOfClass:NSNumber.class] || !std::isfinite([chunk doubleValue]) ||
        [chunk doubleValue] < 1 || [chunk doubleValue] > kMaximumFrames ||
        [chunk doubleValue] != std::floor([chunk doubleValue]))
      return @{@"error": @"invalid_acceptance_chunks"};
  }
  for (NSString *key in @[@"smoothStart", @"smoothReset"]) {
    if (options[key] && ![options[key] isKindOfClass:NSNumber.class])
      return @{@"error": @"invalid_acceptance_options"};
  }
  try {
    std::vector<float> input(frames * 2), output(frames * 2);
    if (pcm.length) std::memcpy(input.data(), pcm.bytes, pcm.length);
    for (float value : input)
      if (!std::isfinite(value)) return @{@"error": @"nonfinite_pcm_sample"};
    auto state = std::make_unique<ItemState>();
    state->publish(std::make_unique<GraphSet>(configuration));
    state->rtPrepare = 1;
    state->startGraph(state->acquire(), static_cast<int>(sampleRate), true);
    if (![options[@"smoothStart"] boolValue]) {
      state->warmup = 0; state->fadePosition = state->fadeFrames;
    }
    std::unique_ptr<GraphSet> nextGraph;
    if (transitionAt <= frames) nextGraph = std::make_unique<GraphSet>(nextConfiguration);
    uint64_t effectiveFrames = 0;
    size_t chunkIndex = 0;
    bool resetDone = false, transitionDone = false;
    for (size_t offset = 0; offset < frames;) {
      const bool reset = !resetDone && offset == resetAt;
      const bool transition = !transitionDone && offset == transitionAt;
      if (transition) {
        state->publish(std::move(nextGraph));
        state->startGraph(state->acquire(), static_cast<int>(sampleRate), reset);
        transitionDone = true;
      } else if (reset) state->startGraph(state->current, static_cast<int>(sampleRate), true);
      if (reset) {
        resetDone = true;
        const bool smooth = options[@"smoothReset"] ? [options[@"smoothReset"] boolValue] : true;
        if (!smooth) { state->warmup = 0; state->fadePosition = state->fadeFrames; }
      }
      size_t count = std::min(frames - offset, static_cast<size_t>([chunks[chunkIndex++ % chunks.count] unsignedLongLongValue]));
      if (!resetDone && resetAt > offset) count = std::min(count, resetAt - offset);
      if (!transitionDone && transitionAt > offset) count = std::min(count, transitionAt - offset);
      for (size_t inner = 0; inner < count; inner += kChunkFrames) {
        const size_t amount = std::min(kChunkFrames, count - inner);
        std::memcpy(state->input, input.data() + (offset + inner) * 2, amount * 2 * sizeof(float));
        if (!processChunk(state.get(), output.data() + (offset + inner) * 2, amount,
                          static_cast<int>(sampleRate), effectiveFrames))
          return @{@"error": @"effect_processing_failed"};
      }
      offset += count;
      if (!state->warmup && state->fadePosition == state->fadeFrames) {
        state->old = nullptr;
        state->clearSlot(state->oldSlot);
      }
    }
    // 位于输入末端的事件不消耗任何 PCM，因此不伪造一次重置或切换。
    return @{
      @"output": [NSData dataWithBytes:output.data() length:pcm.length],
      @"processedFrames": @(effectiveFrames), @"mediaFrames": @(frames),
      @"delayMicroseconds": @(state->current->at(static_cast<int>(sampleRate)).delay),
      @"transitioning": @(state->warmup != 0 || state->fadePosition < state->fadeFrames),
      @"resetEpoch": @(state->resetCount)
    };
  } catch (const std::exception& exception) {
    return @{@"error": [NSString stringWithUTF8String:exception.what()]};
  } catch (...) { return @{@"error": @"acceptance_processing_failed"}; }
}
@end
#endif
