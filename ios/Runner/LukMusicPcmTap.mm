#import "LukMusicPcmTap.h"
#import <MediaToolbox/MediaToolbox.h>

#include <atomic>
#include <cmath>
#include <memory>

namespace {
struct PcmState {
  std::atomic<float> gain{1.0f};
  std::atomic<uint64_t> receivedFrames{0};
  std::atomic<uint64_t> processedFrames{0};
  std::atomic<uint64_t> callbacks{0};
  std::atomic<uint64_t> maximumCallbackFrames{0};
  std::atomic<uint64_t> prepareCount{0};
  std::atomic<uint64_t> startOfStreamCount{0};
  std::atomic<uint64_t> resetRequested{0};
  std::atomic<uint64_t> resetApplied{0};
  std::atomic<uint64_t> framesSinceReset{0};
  std::atomic<uint64_t> resetCallback{0};
  std::atomic<double> resetTargetSeconds{-1};
  std::atomic<double> resetFirstSourceSeconds{-1};
  std::atomic<double> lastSourceEndSeconds{-1};
  std::atomic<double> inputEnergy{0};
  std::atomic<double> outputEnergy{0};
  std::atomic<double> sampleRate{0};
  std::atomic<uint32_t> channels{0};
  std::atomic<int32_t> status{0};
  std::atomic<bool> supported{false};
};

using StateOwner = std::shared_ptr<PcmState>;

PcmState *stateOf(MTAudioProcessingTapRef tap) {
  return static_cast<StateOwner *>(MTAudioProcessingTapGetStorage(tap))->get();
}

void initializeTap(MTAudioProcessingTapRef, void *clientInfo, void **storage) {
  *storage = clientInfo;
}

void finalizeTap(MTAudioProcessingTapRef tap) {
  delete static_cast<StateOwner *>(MTAudioProcessingTapGetStorage(tap));
}

void prepareTap(MTAudioProcessingTapRef tap, CMItemCount,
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
}

void unprepareTap(MTAudioProcessingTapRef) {}

void processTap(MTAudioProcessingTapRef tap, CMItemCount requested,
                MTAudioProcessingTapFlags, AudioBufferList *buffers,
                CMItemCount *frames, MTAudioProcessingTapFlags *flags) {
  auto *state = stateOf(tap);
  // 在取源音频前读取请求，旧的在途回调不能认领后来提交的 seek 重置。
  const uint64_t resetRequest = state->resetRequested.load();
  const double resetTarget = state->resetTargetSeconds.load();
  CMTimeRange sourceRange = kCMTimeRangeInvalid;
  const OSStatus result = MTAudioProcessingTapGetSourceAudio(
      tap, requested, buffers, flags, &sourceRange, frames);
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
  const bool consumeReset = resetRequest != 0 &&
      resetRequest == state->resetRequested.load() &&
      resetRequest != state->resetApplied.load() &&
      std::isfinite(sourceStart) &&
      sourceStart + 1.0 / state->sampleRate.load() >= resetTarget &&
      sourceStart < resetTarget + 1.0;
  if (consumeReset) {
    // 后续 DSP 的历史也必须在此处理线程清空；控制线程只提交请求。
    state->framesSinceReset.store(0);
    state->resetFirstSourceSeconds.store(sourceStart);
    state->resetCallback.store(callback);
  }
  const float gain = state->gain.load();
  double inputEnergy = 0;
  double outputEnergy = 0;
  for (UInt32 index = 0; index < buffers->mNumberBuffers; ++index) {
    AudioBuffer &buffer = buffers->mBuffers[index];
    const size_t samples = static_cast<size_t>(*frames) * buffer.mNumberChannels;
    auto *values = static_cast<float *>(buffer.mData);
    for (size_t sample = 0; sample < samples; ++sample) {
      const float input = values[sample];
      const float output = input * gain;
      inputEnergy += static_cast<double>(input) * input;
      outputEnergy += static_cast<double>(output) * output;
      values[sample] = output;
    }
  }
  state->inputEnergy.store(state->inputEnergy.load() + inputEnergy);
  state->outputEnergy.store(state->outputEnergy.load() + outputEnergy);
  state->processedFrames.fetch_add(static_cast<uint64_t>(*frames));
  if (std::isfinite(sourceEnd)) state->lastSourceEndSeconds.store(sourceEnd);
  if (consumeReset || state->resetApplied.load() != 0) {
    state->framesSinceReset.fetch_add(static_cast<uint64_t>(*frames));
  }
  // 只有完成真实 PCM 写回后才发布确认，不能把控制请求当成已处理。
  if (consumeReset) state->resetApplied.store(resetRequest);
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
          kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap);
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
  return _state->resetRequested.fetch_add(1) + 1;
}

- (NSDictionary<NSString *, NSNumber *> *)snapshot {
  auto state = _state;
  return @{
    @"receivedFrames": @(state->receivedFrames.load()),
    @"processedFrames": @(state->processedFrames.load()),
    @"callbacks": @(state->callbacks.load()),
    @"maximumCallbackFrames": @(state->maximumCallbackFrames.load()),
    @"prepareCount": @(state->prepareCount.load()),
    @"startOfStreamCount": @(state->startOfStreamCount.load()),
    @"resetRequested": @(state->resetRequested.load()),
    @"resetApplied": @(state->resetApplied.load()),
    @"framesSinceReset": @(state->framesSinceReset.load()),
    @"resetCallback": @(state->resetCallback.load()),
    @"resetFirstSourceSeconds": @(state->resetFirstSourceSeconds.load()),
    @"lastSourceEndSeconds": @(state->lastSourceEndSeconds.load()),
    @"sampleRate": @(state->sampleRate.load()),
    @"channels": @(state->channels.load()),
    @"formatSupported": @(state->supported.load()),
    @"status": @(state->status.load()),
    @"inputEnergy": @(state->inputEnergy.load()),
    @"outputEnergy": @(state->outputEnergy.load()),
  };
}

@end
