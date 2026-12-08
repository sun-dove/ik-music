#import "LukMusicPcmTap.h"
#import <MediaToolbox/MediaToolbox.h>

#include <atomic>
#include <cmath>
#include <cstring>
#include <memory>

namespace {
enum TraceField {
  Event, Callback, Entered, Completed, InFlight, PrepareGeneration,
  RequestedFrames, ReturnedFrames, FlagsIn, FlagsOut, Result,
  StartValue, StartScale, StartFlags, StartEpoch,
  DurationValue, DurationScale, DurationFlags, DurationEpoch,
  ResetBefore, ResetAfterSource, ResetAfterProcess, ResetConsumed,
  InputEnergyBits, NonzeroSamples, HeadFingerprint, TailFingerprint,
  FirstSampleBits, LastSampleBits, Buffers, SampleCount,
  SampleRate, FormatFlags, BytesPerFrame, Channels, MaximumFrames,
  TraceFieldCount
};
constexpr size_t kTraceCapacity = 512;
struct TraceEntry {
  std::atomic<uint64_t> stamp{0};
  std::atomic<int64_t> fields[TraceFieldCount];
};

struct PcmState {
  std::atomic<float> gain{1.0f};
  std::atomic<uint64_t> receivedFrames{0};
  std::atomic<uint64_t> processedFrames{0};
  std::atomic<uint64_t> callbacks{0};
  std::atomic<uint64_t> callbacksEntered{0};
  std::atomic<uint64_t> callbacksCompleted{0};
  std::atomic<uint64_t> inFlight{0};
  std::atomic<uint64_t> maximumCallbackFrames{0};
  std::atomic<uint64_t> prepareCount{0};
  std::atomic<uint64_t> startOfStreamCount{0};
  std::atomic<uint64_t> resetRequested{0};
  std::atomic<uint64_t> resetApplied{0};
  std::atomic<uint64_t> framesSinceReset{0};
  std::atomic<uint64_t> nonzeroSamples{0};
  std::atomic<uint64_t> audibleCallbacks{0};
  std::atomic<uint64_t> nonzeroSamplesSinceReset{0};
  std::atomic<uint64_t> audibleCallbacksSinceReset{0};
  std::atomic<double> inputEnergySinceReset{0};
  std::atomic<double> outputEnergySinceReset{0};
  std::atomic<uint64_t> resetCallback{0};
  std::atomic<double> resetTargetSeconds{-1};
  std::atomic<double> resetFirstSourceSeconds{-1};
  std::atomic<double> lastSourceEndSeconds{-1};
  std::atomic<double> lastAudibleSourceEndSeconds{-1};
  std::atomic<double> inputEnergy{0};
  std::atomic<double> outputEnergy{0};
  std::atomic<double> sampleRate{0};
  std::atomic<uint32_t> channels{0};
  std::atomic<int32_t> status{0};
  std::atomic<bool> supported{false};
  std::atomic<uint64_t> traceCount{0};
  TraceEntry trace[kTraceCapacity];
};

using StateOwner = std::shared_ptr<PcmState>;

struct TraceWriter {
  PcmState *state;
  TraceEntry *entry;
  const uint64_t sequence;
  TraceWriter(PcmState *state, int event)
      : state(state), sequence(state->traceCount.fetch_add(1) + 1) {
    entry = &state->trace[(sequence - 1) % kTraceCapacity];
    entry->stamp.store(sequence * 2 - 1);
    for (size_t i = 0; i < TraceFieldCount; ++i) entry->fields[i].store(0);
    set(Event, event);
    set(Entered, state->callbacksEntered.load());
    set(Completed, state->callbacksCompleted.load());
    set(InFlight, state->inFlight.load());
    set(PrepareGeneration, state->prepareCount.load());
    set(ResetBefore, state->resetRequested.load());
  }
  void set(TraceField field, int64_t value) { entry->fields[field].store(value); }
  void time(CMTime value, bool duration = false) {
    const int base = duration ? DurationValue : StartValue;
    entry->fields[base].store(value.value);
    entry->fields[base + 1].store(value.timescale);
    entry->fields[base + 2].store(value.flags);
    entry->fields[base + 3].store(value.epoch);
  }
  ~TraceWriter() { entry->stamp.store(sequence * 2); }
};

struct CallbackLifetime {
  PcmState *state;
  uint64_t callback;
  explicit CallbackLifetime(PcmState *state) : state(state) {
    callback = state->callbacksEntered.fetch_add(1) + 1;
    state->inFlight.fetch_add(1);
  }
  ~CallbackLifetime() {
    state->callbacksCompleted.store(callback);
    state->inFlight.fetch_sub(1);
  }
};

PcmState *stateOf(MTAudioProcessingTapRef tap) {
  return static_cast<StateOwner *>(MTAudioProcessingTapGetStorage(tap))->get();
}

void initializeTap(MTAudioProcessingTapRef, void *clientInfo, void **storage) {
  *storage = clientInfo;
}

void finalizeTap(MTAudioProcessingTapRef tap) {
  delete static_cast<StateOwner *>(MTAudioProcessingTapGetStorage(tap));
}

void prepareTap(MTAudioProcessingTapRef tap, CMItemCount maximumFrames,
                const AudioStreamBasicDescription *format) {
  auto *state = stateOf(tap);
  state->sampleRate.store(format->mSampleRate);
  state->channels.store(format->mChannelsPerFrame);
  const bool valid = format->mFormatID == kAudioFormatLinearPCM &&
      (format->mFormatFlags & kAudioFormatFlagIsFloat) != 0 &&
      (format->mFormatFlags & kAudioFormatFlagIsBigEndian) == 0 &&
      format->mBitsPerChannel == 32 &&
      format->mChannelsPerFrame > 0 && format->mChannelsPerFrame <= 2;
  state->supported.store(valid);
  state->status.store(valid ? 0 : -1);
  state->prepareCount.fetch_add(1);
  TraceWriter trace(state, 2);
  trace.set(SampleRate, static_cast<int64_t>(format->mSampleRate));
  trace.set(FormatFlags, format->mFormatFlags);
  trace.set(BytesPerFrame, format->mBytesPerFrame);
  trace.set(Channels, format->mChannelsPerFrame);
  trace.set(MaximumFrames, maximumFrames);
}

void unprepareTap(MTAudioProcessingTapRef tap) {
  TraceWriter trace(stateOf(tap), 3);
}

void processTap(MTAudioProcessingTapRef tap, CMItemCount requested,
                MTAudioProcessingTapFlags flagsIn, AudioBufferList *buffers,
                CMItemCount *frames, MTAudioProcessingTapFlags *flags) {
  auto *state = stateOf(tap);
  CallbackLifetime callbackLifetime(state);
  TraceWriter trace(state, 1);
  trace.set(Callback, callbackLifetime.callback);
  trace.set(RequestedFrames, requested);
  trace.set(FlagsIn, flagsIn);
  // 在取源音频前读取请求，旧的在途回调不能认领后来提交的 seek 重置。
  const uint64_t resetRequest = state->resetRequested.load();
  const double resetTarget = state->resetTargetSeconds.load();
  CMTimeRange sourceRange = kCMTimeRangeInvalid;
  *frames = 0;
  *flags = 0;
  const OSStatus result = MTAudioProcessingTapGetSourceAudio(
      tap, requested, buffers, flags, &sourceRange, frames);
  trace.set(ReturnedFrames, *frames);
  trace.set(FlagsOut, *flags);
  trace.set(Result, result);
  trace.set(ResetAfterSource, state->resetRequested.load());
  trace.time(sourceRange.start);
  trace.time(sourceRange.duration, true);
  if (result != noErr) {
    state->status.store(result);
    *frames = 0;
    return;
  }
  const uint64_t callback = state->callbacks.fetch_add(1) + 1;
  if (*frames <= 0) return;
  state->receivedFrames.fetch_add(static_cast<uint64_t>(*frames));
  uint64_t maximum = state->maximumCallbackFrames.load();
  while (static_cast<uint64_t>(*frames) > maximum &&
         !state->maximumCallbackFrames.compare_exchange_weak(
             maximum, static_cast<uint64_t>(*frames))) {}
  if ((*flags & kMTAudioProcessingTapFlag_StartOfStream) != 0) {
    state->startOfStreamCount.fetch_add(1);
  }
  if (!state->supported.load()) return;

  // 先验证整个 buffer list，确保一次回调不会只改写部分声道。
  for (UInt32 index = 0; index < buffers->mNumberBuffers; ++index) {
    const AudioBuffer &buffer = buffers->mBuffers[index];
    const size_t samples = static_cast<size_t>(*frames) * buffer.mNumberChannels;
    if (buffer.mData == nullptr || buffer.mDataByteSize < samples * sizeof(float)) {
      state->status.store(-2);
      return;
    }
  }
  const double sourceStart = CMTimeGetSeconds(sourceRange.start);
  const double sourceEnd = CMTimeGetSeconds(CMTimeRangeGetEnd(sourceRange));
  const float gain = state->gain.load();
  double inputEnergy = 0;
  double outputEnergy = 0;
  uint64_t nonzeroSamples = 0;
  uint64_t sampleCount = 0;
  uint32_t head = 2166136261u, tail = 2166136261u;
  uint32_t firstBits = 0, lastBits = 0;
  trace.set(Buffers, buffers->mNumberBuffers);
  for (UInt32 index = 0; index < buffers->mNumberBuffers; ++index) {
    AudioBuffer &buffer = buffers->mBuffers[index];
    const size_t samples = static_cast<size_t>(*frames) * buffer.mNumberChannels;
    auto *values = static_cast<float *>(buffer.mData);
    for (size_t sample = 0; sample < samples; ++sample) {
      const float input = values[sample];
      uint32_t bits = 0;
      std::memcpy(&bits, &input, sizeof(bits));
      if (sampleCount == 0) firstBits = bits;
      lastBits = bits;
      ++sampleCount;
      if (input != 0) ++nonzeroSamples;
      if (sample < 16) head = (head ^ bits) * 16777619u;
      if (sample + 16 >= samples) tail = (tail ^ bits) * 16777619u;
      inputEnergy += static_cast<double>(input) * input;
    }
  }
  int64_t energyBits = 0;
  std::memcpy(&energyBits, &inputEnergy, sizeof(energyBits));
  trace.set(InputEnergyBits, energyBits);
  trace.set(NonzeroSamples, nonzeroSamples);
  trace.set(SampleCount, sampleCount);
  trace.set(HeadFingerprint, head);
  trace.set(TailFingerprint, tail);
  trace.set(FirstSampleBits, firstBits);
  trace.set(LastSampleBits, lastBits);
  // 这是无状态增益首门的真实输入证据；暂停产生的全零 sink buffer 不能确认 seek。
  const bool audible = nonzeroSamples > 0 && inputEnergy > 0;
  const double blockSeconds = static_cast<double>(*frames) / state->sampleRate.load();
  const bool consumeReset = audible && resetRequest != 0 &&
      resetRequest == state->resetRequested.load() &&
      resetRequest != state->resetApplied.load() &&
      std::isfinite(sourceStart) && std::isfinite(sourceEnd) &&
      sourceEnd + 1.0 / state->sampleRate.load() >= resetTarget &&
      sourceStart >= resetTarget - blockSeconds &&
      sourceStart < resetTarget + 1.0;
  if (consumeReset) {
    state->framesSinceReset.store(0);
    state->nonzeroSamplesSinceReset.store(0);
    state->audibleCallbacksSinceReset.store(0);
    state->inputEnergySinceReset.store(0);
    state->outputEnergySinceReset.store(0);
    state->resetFirstSourceSeconds.store(sourceStart);
    state->resetCallback.store(callback);
  }
  trace.set(ResetConsumed, consumeReset ? resetRequest : 0);
  // 请求消费先于目标非零 PCM 写回；以后任何有状态处理都必须位于此边界之后。
  for (UInt32 index = 0; index < buffers->mNumberBuffers; ++index) {
    AudioBuffer &buffer = buffers->mBuffers[index];
    const size_t samples = static_cast<size_t>(*frames) * buffer.mNumberChannels;
    auto *values = static_cast<float *>(buffer.mData);
    for (size_t sample = 0; sample < samples; ++sample) {
      const float output = values[sample] * gain;
      outputEnergy += static_cast<double>(output) * output;
      values[sample] = output;
    }
  }
  state->inputEnergy.store(state->inputEnergy.load() + inputEnergy);
  state->outputEnergy.store(state->outputEnergy.load() + outputEnergy);
  state->processedFrames.fetch_add(static_cast<uint64_t>(*frames));
  if (std::isfinite(sourceEnd)) state->lastSourceEndSeconds.store(sourceEnd);
  state->nonzeroSamples.fetch_add(nonzeroSamples);
  if (audible) {
    state->audibleCallbacks.fetch_add(1);
    if (std::isfinite(sourceEnd)) state->lastAudibleSourceEndSeconds.store(sourceEnd);
  }
  if (consumeReset || state->resetApplied.load() != 0) {
    state->framesSinceReset.fetch_add(static_cast<uint64_t>(*frames));
    state->nonzeroSamplesSinceReset.fetch_add(nonzeroSamples);
    if (audible) state->audibleCallbacksSinceReset.fetch_add(1);
    state->inputEnergySinceReset.store(state->inputEnergySinceReset.load() + inputEnergy);
    state->outputEnergySinceReset.store(state->outputEnergySinceReset.load() + outputEnergy);
  }
  // 只有完成真实 PCM 写回后才发布确认，不能把控制请求当成已处理。
  if (consumeReset) state->resetApplied.store(resetRequest);
  trace.set(ResetAfterProcess, state->resetApplied.load());
}

NSError *tapError(NSInteger code, NSString *message) {
  return [NSError errorWithDomain:@"app.lukmusic.pcm" code:code
                        userInfo:@{NSLocalizedDescriptionKey: message}];
}
}  // namespace

@implementation LukMusicPcmTap {
  StateOwner _state;
  __weak AVPlayerItem *_item;
  NSUInteger _generation;
  float _probeGain;
}

- (instancetype)init {
  self = [super init];
  if (self) {
    _state = std::make_shared<PcmState>();
    _probeGain = 1.0f;
  }
  return self;
}

- (float)probeGain { return _probeGain; }

- (void)setProbeGain:(float)gain {
  _probeGain = std::isfinite(gain) ? gain : 1.0f;
  _state->gain.store(_probeGain);
}

- (void)attachToItem:(AVPlayerItem *)item
          completion:(void (^)(NSError * _Nullable))completion {
  [self detach];
  const NSUInteger generation = _generation;
  _item = item;
  _state = std::make_shared<PcmState>();
  _state->gain.store(_probeGain);
  const BOOL preEffects = self.probePreEffects;
  __weak LukMusicPcmTap *weakSelf = self;
  [item.asset loadTracksWithMediaType:AVMediaTypeAudio
                   completionHandler:^(NSArray<AVAssetTrack *> *tracks, NSError *error) {
    dispatch_async(dispatch_get_main_queue(), ^{
      LukMusicPcmTap *owner = weakSelf;
      if (!owner || owner->_generation != generation || owner->_item != item) {
        completion(tapError(-3, @"PCM item was replaced before its tracks loaded"));
        return;
      }
      AVAssetTrack *track = tracks.firstObject;
      if (error || !track) {
        completion(error ?: tapError(-4, @"No audio track is available for PCM processing"));
        return;
      }
      auto *context = new StateOwner(owner->_state);
      MTAudioProcessingTapCallbacks callbacks = {
          kMTAudioProcessingTapCallbacksVersion_0, context,
          initializeTap, finalizeTap, prepareTap, unprepareTap, processTap};
      MTAudioProcessingTapRef tap = nullptr;
      OSStatus result = MTAudioProcessingTapCreate(
          kCFAllocatorDefault, &callbacks,
          preEffects ? kMTAudioProcessingTapCreationFlag_PreEffects
                     : kMTAudioProcessingTapCreationFlag_PostEffects, &tap);
      if (result != noErr || !tap) {
        delete context;
        completion(tapError(result, @"Could not create the PCM processing tap"));
        return;
      }
      AVMutableAudioMixInputParameters *parameters =
          [AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:track];
      parameters.audioTapProcessor = tap;
      CFRelease(tap);
      AVMutableAudioMix *mix = [AVMutableAudioMix audioMix];
      mix.inputParameters = @[parameters];
      item.audioMix = mix;
      completion(nil);
    });
  }];
}

- (void)detach {
  ++_generation;
  _item.audioMix = nil;
  _item = nil;
}

- (uint64_t)requestHistoryResetAfterSeekToTime:(CMTime)time {
  const double seconds = CMTimeGetSeconds(time);
  if (!std::isfinite(seconds) || seconds < 0) return 0;
  _state->resetTargetSeconds.store(seconds);
  const uint64_t request = _state->resetRequested.fetch_add(1) + 1;
  TraceWriter trace(_state.get(), 14);
  trace.time(time);
  trace.set(ResetAfterProcess, request);
  return request;
}

- (void)markProbeEvent:(NSInteger)event atTime:(CMTime)time {
  TraceWriter trace(_state.get(), static_cast<int>(event));
  trace.time(time);
}

- (NSArray<NSDictionary<NSString *, NSNumber *> *> *)traceSnapshot {
  auto state = _state;
  const uint64_t count = state->traceCount.load();
  const uint64_t first = count > kTraceCapacity ? count - kTraceCapacity + 1 : 1;
  NSArray<NSString *> *keys = @[
    @"event", @"callback", @"entered", @"completed", @"inFlight", @"prepare",
    @"requested", @"returned", @"flagsIn", @"flagsOut", @"result",
    @"startValue", @"startScale", @"startFlags", @"startEpoch",
    @"durationValue", @"durationScale", @"durationFlags", @"durationEpoch",
    @"resetBefore", @"resetAfterSource", @"resetAfterProcess", @"resetConsumed",
    @"inputEnergyBits", @"nonzeroSamples", @"headHash", @"tailHash",
    @"firstSampleBits", @"lastSampleBits", @"buffers", @"sampleCount",
    @"sampleRate", @"formatFlags", @"bytesPerFrame", @"channels", @"maximumFrames"
  ];
  NSMutableArray *rows = [NSMutableArray array];
  for (uint64_t sequence = first; sequence <= count; ++sequence) {
    TraceEntry &entry = state->trace[(sequence - 1) % kTraceCapacity];
    if (entry.stamp.load() != sequence * 2) continue;
    NSMutableDictionary *row = [NSMutableDictionary dictionaryWithObject:@(sequence) forKey:@"sequence"];
    for (size_t i = 0; i < TraceFieldCount; ++i) {
      row[keys[i]] = @(entry.fields[i].load());
    }
    if (entry.stamp.load() == sequence * 2) [rows addObject:row];
  }
  return rows;
}

- (NSDictionary<NSString *, NSNumber *> *)snapshot {
  auto state = _state;
  return @{
    @"receivedFrames": @(state->receivedFrames.load()),
    @"processedFrames": @(state->processedFrames.load()),
    @"callbacks": @(state->callbacks.load()),
    @"callbacksEntered": @(state->callbacksEntered.load()),
    @"callbacksCompleted": @(state->callbacksCompleted.load()),
    @"inFlight": @(state->inFlight.load()),
    @"traceCount": @(state->traceCount.load()),
    @"traceCapacity": @(kTraceCapacity),
    @"maximumCallbackFrames": @(state->maximumCallbackFrames.load()),
    @"prepareCount": @(state->prepareCount.load()),
    @"startOfStreamCount": @(state->startOfStreamCount.load()),
    @"resetRequested": @(state->resetRequested.load()),
    @"resetApplied": @(state->resetApplied.load()),
    @"framesSinceReset": @(state->framesSinceReset.load()),
    @"nonzeroSamples": @(state->nonzeroSamples.load()),
    @"audibleCallbacks": @(state->audibleCallbacks.load()),
    @"nonzeroSamplesSinceReset": @(state->nonzeroSamplesSinceReset.load()),
    @"audibleCallbacksSinceReset": @(state->audibleCallbacksSinceReset.load()),
    @"inputEnergySinceReset": @(state->inputEnergySinceReset.load()),
    @"outputEnergySinceReset": @(state->outputEnergySinceReset.load()),
    @"resetCallback": @(state->resetCallback.load()),
    @"resetFirstSourceSeconds": @(state->resetFirstSourceSeconds.load()),
    @"lastSourceEndSeconds": @(state->lastSourceEndSeconds.load()),
    @"lastAudibleSourceEndSeconds": @(state->lastAudibleSourceEndSeconds.load()),
    @"probePreEffects": @(self.probePreEffects),
    @"sampleRate": @(state->sampleRate.load()),
    @"channels": @(state->channels.load()),
    @"formatSupported": @(state->supported.load()),
    @"status": @(state->status.load()),
    @"inputEnergy": @(state->inputEnergy.load()),
    @"outputEnergy": @(state->outputEnergy.load()),
  };
}

@end
