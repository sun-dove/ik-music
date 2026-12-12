#import <AVFoundation/AVFoundation.h>
#import <XCTest/XCTest.h>
#import "../../native/ik_spatial/ios/LukMusicIosEffectsSession.h"
#if defined(LUKMUSIC_EFFECTS_ACCEPTANCE) && LUKMUSIC_EFFECTS_ACCEPTANCE
#import "../../native/ik_spatial/ios/LukMusicIosEffectsAcceptance.h"
#define MP3_TRACE_ONLY(...) __VA_ARGS__
#else
#define MP3_TRACE_ONLY(...)
#endif

#include <cmath>
#include <cstdint>

/// 独立原生门使用真实 AVPlayer/PreEffects 回调，不以控制确认或时钟代替 DSP。
@interface LukMusicEffectsLifecycleTests : XCTestCase
MP3_TRACE_ONLY(@property(nonatomic) NSUInteger seekTraceAttempt;)
@property(nonatomic, strong) NSURL *fixtureRoot;
@property(nonatomic, strong) NSMutableArray<AVPlayer *> *players;
@property(nonatomic, strong) NSMutableArray<LukMusicIosEffectsSession *> *sessions;
@property(nonatomic, strong) NSMutableArray<NSDictionary *> *seekMeasurements;
@end

@implementation LukMusicEffectsLifecycleTests

- (void)setUp {
  [super setUp];
  XCTAssertTrue(NSThread.isMainThread);
  self.players = [NSMutableArray array];
  self.sessions = [NSMutableArray array];
  self.seekMeasurements = [NSMutableArray array];
  self.fixtureRoot = [NSURL fileURLWithPath:[NSTemporaryDirectory()
      stringByAppendingPathComponent:[@"lukmusic-effects-lifecycle-" stringByAppendingString:NSUUID.UUID.UUIDString]]];
  NSError *error = nil;
  [[NSFileManager defaultManager] createDirectoryAtURL:self.fixtureRoot
      withIntermediateDirectories:NO attributes:nil error:&error];
  XCTAssertNil(error);
  [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback error:&error];
  XCTAssertNil(error);
  [[AVAudioSession sharedInstance] setActive:YES error:&error];
  XCTAssertNil(error);
}

- (void)tearDown {
  for (AVPlayer *player in self.players) {
    [player pause];
    [player replaceCurrentItemWithPlayerItem:nil];
  }
  for (LukMusicIosEffectsSession *session in self.sessions) [session dispose];
  // 结束播放后再写附件，连续定位期间只保留当时读回的数据。
  for (NSDictionary *measurement in self.seekMeasurements) {
    NSError *jsonError = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:measurement options:NSJSONWritingSortedKeys error:&jsonError];
    XCTAssertNotNil(data, @"定位首帧记录无效 %@", jsonError);
    if (!data) continue;
    XCTAttachment *proof = [XCTAttachment attachmentWithData:data uniformTypeIdentifier:@"public.json"];
    proof.name = [NSString stringWithFormat:@"LukMusic-SeekPCM-%@-%@", measurement[@"fixture"], measurement[@"requestedEpoch"]];
    proof.lifetime = XCTAttachmentLifetimeKeepAlways;
    [self addAttachment:proof];
    NSLog(@"LUKMUSIC_IOS_EFFECTS_TARGET_PCM=%@", [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]);
  }
  NSError *error = nil;
  [[NSFileManager defaultManager] removeItemAtURL:self.fixtureRoot error:&error];
  XCTAssertNil(error);
  self.sessions = nil;
  self.players = nil;
  self.seekMeasurements = nil;
  [super tearDown];
}

- (BOOL)waitFor:(BOOL (^)(void))predicate seconds:(double)seconds failure:(NSString *(^)(void))failure {
  NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
  do {
    if (predicate()) return YES;
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.025]];
  } while ([deadline timeIntervalSinceNow] > 0);
  XCTFail(@"%@", failure());
  return NO;
}

- (BOOL)waitFor:(BOOL (^)(void))predicate seconds:(double)seconds label:(NSString *)label {
  return [self waitFor:predicate seconds:seconds failure:^NSString *{ return [label stringByAppendingString:@" 超时"]; }];
}

- (void)observeFor:(double)seconds {
  NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
  while ([deadline timeIntervalSinceNow] > 0)
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.025]];
}

- (NSURL *)wave:(int)rate mono:(BOOL)mono silence:(BOOL)silence {
  const unsigned channels = mono ? 1 : 2;
  const uint32_t frames = rate * 8;
  const uint32_t bytes = frames * channels * 2;
  NSMutableData *data = [NSMutableData dataWithCapacity:44 + bytes];
  auto u16 = [&](uint16_t value) { [data appendBytes:&value length:2]; };
  auto u32 = [&](uint32_t value) { [data appendBytes:&value length:4]; };
  [data appendBytes:"RIFF" length:4]; u32(36 + bytes);
  [data appendBytes:"WAVEfmt " length:8]; u32(16); u16(1); u16(channels);
  u32(rate); u32(rate * channels * 2); u16(channels * 2); u16(16);
  [data appendBytes:"data" length:4]; u32(bytes);
  for (uint32_t frame = 0; frame < frames; ++frame) {
    double time = static_cast<double>(frame) / rate;
    const bool zero = silence && time >= 1 && time < 3;
    for (unsigned channel = 0; channel < channels; ++channel) {
      double value = zero ? 0 : 0.11 * sin(2 * M_PI * 230 * time + channel * 0.25)
          + 0.04 * sin(2 * M_PI * 3600 * time + channel * 0.7);
      int16_t sample = static_cast<int16_t>(value * 32767);
      [data appendBytes:&sample length:2];
    }
  }
  NSURL *url = [self.fixtureRoot URLByAppendingPathComponent:
      [NSString stringWithFormat:@"%d-%d-%d.wav", rate, mono, silence]];
  NSError *error = nil;
  [data writeToURL:url options:NSDataWritingAtomic error:&error];
  XCTAssertNil(error);
  return url;
}

- (LukMusicIosEffectsSession *)session {
  LukMusicIosEffectsSession *session = [LukMusicIosEffectsSession new];
  [self.sessions addObject:session];
  return session;
}

- (BOOL)prepare:(LukMusicIosEffectsSession *)session item:(AVPlayerItem *)item {
  __block BOOL complete = NO;
  __block NSError *failure;
  [session prepareItem:item completion:^(NSError *error) { failure = error; complete = YES; }];
  if (![self waitFor:^BOOL { return complete; } seconds:15 label:@"prepareItem"]) return NO;
  XCTAssertNil(failure);
  return failure == nil;
}

- (BOOL)equalizer:(LukMusicIosEffectsSession *)session request:(uint64_t)request enabled:(BOOL)enabled {
  __block BOOL complete = NO;
  __block NSError *failure;
  [session applyEqualizer:@{@"enabled": @(enabled), @"bandGains": @[@0, @6, @0, @0, @0]}
      requestId:request completion:^(NSError *error) { failure = error; complete = YES; }];
  if (![self waitFor:^BOOL { return complete; } seconds:15 label:@"equalizer.apply"]) return NO;
  XCTAssertNil(failure);
  return failure == nil;
}

- (AVPlayer *)player:(AVPlayerItem *)item session:(LukMusicIosEffectsSession *)session {
  AVPlayer *player = [AVPlayer playerWithPlayerItem:item];
  player.automaticallyWaitsToMinimizeStalling = NO;
  [session setCurrentItem:item];
  [self.players addObject:player];
  return player;
}

- (BOOL)processed:(LukMusicIosEffectsSession *)session player:(AVPlayer *)player
           request:(uint64_t)request position:(double)position {
  BOOL ready = [self waitFor:^BOOL {
    NSDictionary *report = [session readEqualizer];
    return [report[@"requestId"] unsignedLongLongValue] == request &&
        [report[@"processedFrames"] unsignedLongLongValue] >= 2048 &&
        ![report[@"transitioning"] boolValue] && !report[@"processingError"] &&
        player.rate > 0 && CMTimeGetSeconds(player.currentTime) >= position;
  } seconds:18 label:[NSString stringWithFormat:@"实际PCM request=%llu", request]];
  NSDictionary *report = [session readEqualizer];
  NSLog(@"LUKMUSIC_IOS_EFFECTS_NATIVE=%@", report);
  XCTAssertNil(player.error);
  XCTAssertNil(player.currentItem.error);
  XCTAssertNil(report[@"processingError"]);
  return ready;
}

- (NSDictionary *)processedSeek:(AVPlayer *)player session:(LukMusicIosEffectsSession *)session
    epoch:(uint64_t)epoch seconds:(double)seconds previous:(double)previous {
  __block NSDictionary *report;
  const BOOL ready = [self waitFor:^BOOL {
    report = [session readEqualizer];
    return [report[@"seekEpoch"] unsignedLongLongValue] == epoch &&
        [report[@"appliedSeekEpoch"] unsignedLongLongValue] == epoch &&
        [report[@"processedFrames"] unsignedLongLongValue] >= 2048 &&
        [report[@"resetEpoch"] unsignedLongLongValue] > 0 &&
        !report[@"processingError"] && CMTimeGetSeconds(player.currentTime) >= seconds + 0.1;
  } seconds:18 failure:^NSString *{
    AVPlayerItem *item = player.currentItem;
    return [NSString stringWithFormat:@"seek 后同代真实PCM与历史重置 超时，epoch=%llu 上次位置=%.6f 目标=%.6f 当前=%.6f 速度=%g 播放器状态=%ld 播放项状态=%ld 错误=%@ 报告=%@",
        epoch, previous, seconds, CMTimeGetSeconds(player.currentTime), player.rate,
        (long)player.timeControlStatus, (long)item.status, player.error ?: item.error, [session readEqualizer]];
  }];
  AVURLAsset *asset = (AVURLAsset *)player.currentItem.asset;
  NSString *fixture = [asset isKindOfClass:AVURLAsset.class] ? asset.URL.lastPathComponent : @"";
  const double rate = [report[@"sampleRate"] doubleValue];
  NSNumber *first = report[@"firstProcessedSeekTime"];
  NSMutableDictionary *measurement = [@{
    @"test": self.name, @"fixture": fixture, @"targetSeconds": @(seconds), @"requestedEpoch": @(epoch),
    @"sampleRate": @(rate), @"firstProcessedSeekTime": first ?: NSNull.null,
    @"frameError": (ready && rate > 0 && first && first.doubleValue >= 0)
        ? @((first.doubleValue - seconds) * rate) : NSNull.null,
    @"acknowledgedSeekEpoch": report[@"acknowledgedSeekEpoch"] ?: NSNull.null,
    @"appliedSeekEpoch": report[@"appliedSeekEpoch"] ?: NSNull.null,
    @"processedFrames": report[@"processedFrames"] ?: NSNull.null, @"pcmObserved": @(ready)
  } mutableCopy];
  MP3_TRACE_ONLY(measurement[@"attempt"] = @(self.seekTraceAttempt);)
  [self.seekMeasurements addObject:measurement];
  if (!ready) return nil;
  XCTAssertNotNil(report[@"firstProcessedSeekTime"]);
  XCTAssertGreaterThan([report[@"sampleRate"] doubleValue], 0.0);
  XCTAssertEqualWithAccuracy([report[@"firstProcessedSeekTime"] doubleValue], seconds,
      1.5 / [report[@"sampleRate"] doubleValue], @"首个实际写回的目标 PCM 帧必须与定位一致");
  return report;
}

- (BOOL)seek:(AVPlayer *)player session:(LukMusicIosEffectsSession *)session seconds:(double)seconds
    pauseBeforeSeek:(BOOL)pauseBeforeSeek recordMP3:(BOOL)recordMP3 {
  AVPlayerItem *item = player.currentItem;
  const double previous = CMTimeGetSeconds(player.currentTime);
  const float intendedRate = player.rate;
  XCTAssertGreaterThan(intendedRate, 0.0f, @"对照开始前须已有播放意图");
  if (pauseBeforeSeek) {
    [player pause];
    XCTAssertEqual(player.rate, 0.0f);
  }
  const float rateAtRequest = player.rate;
  const CMTime target = CMTimeMakeWithSeconds(seconds, 48000);
  __block BOOL complete = NO, succeeded = NO;
  const uint64_t epoch = [session seekItem:item toTime:target player:player
      intendedRate:^float { return intendedRate; } completion:^(BOOL finished) {
    // 同 just_audio 已主动暂停的对照路径，调用方持有恢复权。
    if (pauseBeforeSeek && finished) player.rate = intendedRate;
    succeeded = finished;
    complete = YES;
  }];
  XCTAssertGreaterThan(epoch, 0ULL);
  const float rateAfterIssue = player.rate;
  XCTAssertEqual(rateAfterIssue, 0.0f);
  void (^record)(NSString *, NSDictionary *) = ^(NSString *stage, NSDictionary *snapshot) {
    if (!recordMP3) return;
    NSMutableDictionary *entry = [@{
      @"mode": pauseBeforeSeek ? @"pause_seek_resume" : @"continuous",
      @"fixture": @"probe-48000.mp3", @"target": @(seconds), @"requestedEpoch": @(epoch),
      @"intendedRate": @(intendedRate), @"rateAtSeek": @(rateAtRequest),
      @"rateAfterIssue": @(rateAfterIssue),
      @"seekCompleted": @(complete), @"seekSucceeded": @(succeeded), @"stage": stage
    } mutableCopy];
    MP3_TRACE_ONLY(entry[@"attempt"] = @(self.seekTraceAttempt);)
    for (NSString *key in @[@"seekEpoch", @"acknowledgedSeekEpoch", @"appliedSeekEpoch", @"resetEpoch",
                            @"firstProcessedSeekTime", @"tapFirstMediaStart", @"tapTimedCallbacks",
                            @"processedFrames", @"sampleRate", @"processingError"])
      entry[key] = snapshot[key] ?: NSNull.null;
    NSError *error = nil;
    NSData *json = [NSJSONSerialization dataWithJSONObject:entry options:NSJSONWritingSortedKeys error:&error];
    XCTAssertNotNil(json, @"MP3 定位记录序列化失败 %@", error);
    if (json) NSLog(@"LUKMUSIC_IOS_EFFECTS_MP3_SEEK=%@", [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding]);
  };
  if (![self waitFor:^BOOL { return complete; } seconds:15 label:@"真实AVPlayer seek"]) {
    record(@"seek_callback_timeout", [session readEqualizer]);
    return NO;
  }
  XCTAssertTrue(succeeded);
  if (!succeeded) {
    record(@"seek_failed", [session readEqualizer]);
    return NO;
  }
  XCTAssertEqual(player.rate, intendedRate);
  NSDictionary *report = [self processedSeek:player session:session epoch:epoch seconds:seconds previous:previous];
  record(report ? @"pcm_observed" : @"pcm_timeout", report ?: [session readEqualizer]);
  return report != nil;
}

- (BOOL)seek:(AVPlayer *)player session:(LukMusicIosEffectsSession *)session seconds:(double)seconds {
  return [self seek:player session:session seconds:seconds pauseBeforeSeek:NO recordMP3:NO];
}

- (void)testBypassIdentityAtBothRates {
  for (NSNumber *sampleRate in @[@44100, @48000]) {
    int rate = sampleRate.intValue;
    LukMusicIosEffectsSession *session = [self session];
    AVPlayerItem *item = [AVPlayerItem playerItemWithURL:[self wave:rate mono:NO silence:NO]];
    if (![self prepare:session item:item] || ![self equalizer:session request:10 enabled:NO]) continue;
    AVPlayer *player = [self player:item session:session];
    [player play];
    if ([self processed:session player:player request:10 position:0.35]) {
      NSDictionary *report = [session readEqualizer];
      XCTAssertEqual([report[@"sampleRate"] intValue], rate);
      XCTAssertGreaterThan([report[@"inputEnergy"] doubleValue], 0);
      XCTAssertEqual([report[@"inputOutputDifferenceEnergy"] doubleValue], 0.0);
      XCTAssertEqual([report[@"inputEnergy"] doubleValue], [report[@"outputEnergy"] doubleValue]);
      XCTAssertFalse([report[@"needsPCM"] boolValue]);
    }
    [player pause];
    [player replaceCurrentItemWithPlayerItem:nil];
    [session dispose];
  }
}

- (void)testEqualizerAndItemRateReplacement {
  LukMusicIosEffectsSession *session = [self session];
  if (![self equalizer:session request:20 enabled:YES]) return;
  AVPlayerItem *first = [AVPlayerItem playerItemWithURL:[self wave:44100 mono:NO silence:NO]];
  if (![self prepare:session item:first]) return;
  AVPlayer *player = [self player:first session:session];
  [player play];
  if (![self processed:session player:player request:20 position:0.35]) return;
  XCTAssertGreaterThan([[session readEqualizer][@"inputOutputDifferenceEnergy"] doubleValue], 0.01);
  const uint64_t firstReset = [[session readEqualizer][@"resetEpoch"] unsignedLongLongValue];
  AVPlayerItem *next = [AVPlayerItem playerItemWithURL:[self wave:48000 mono:NO silence:NO]];
  if (![self prepare:session item:next]) return;
  [self observeFor:0.15];
  XCTAssertEqual([[session readEqualizer][@"resetEpoch"] unsignedLongLongValue], firstReset,
                 @"预加载下一首不能重建当前相同配置的音效图");
  [session setCurrentItem:next];
  XCTAssertEqual([[session readEqualizer][@"processedFrames"] unsignedLongLongValue], 0ULL);
  [player replaceCurrentItemWithPlayerItem:next];
  [session retireItem:first];
  [player play];
  if (![self processed:session player:player request:20 position:0.35]) return;
  XCTAssertEqual([[session readEqualizer][@"sampleRate"] intValue], 48000);
  XCTAssertGreaterThan([[session readEqualizer][@"inputOutputDifferenceEnergy"] doubleValue], 0.01);
}

- (void)testLegalSilenceSeekAndResume {
  LukMusicIosEffectsSession *session = [self session];
  if (![self equalizer:session request:30 enabled:YES]) return;
  AVPlayerItem *item = [AVPlayerItem playerItemWithURL:[self wave:48000 mono:NO silence:YES]];
  if (![self prepare:session item:item]) return;
  AVPlayer *player = [self player:item session:session];
  [player play];
  if (![self processed:session player:player request:30 position:0.2]) return;
  const uint64_t oldReset = [[session readEqualizer][@"resetEpoch"] unsignedLongLongValue];
  if (![self seek:player session:session seconds:1.5]) return;
  NSDictionary *silent = [session readEqualizer];
  XCTAssertGreaterThan([silent[@"resetEpoch"] unsignedLongLongValue], oldReset);
  XCTAssertGreaterThan([silent[@"zeroMediaFrames"] unsignedLongLongValue], 0ULL);
  XCTAssertLessThan(CMTimeGetSeconds(player.currentTime), 3.0,
                    @"必须在真实静音内确认处理，不能等下一段有声再冒充静音通过");
  [player pause];
  const double paused = CMTimeGetSeconds(player.currentTime);
  for (int index = 0; index < 7; ++index) {
    [self observeFor:0.1];
    XCTAssertEqualWithAccuracy(CMTimeGetSeconds(player.currentTime), paused, 0.02);
    XCTAssertEqual(player.rate, 0.0f);
    XCTAssertNil([session readEqualizer][@"processingError"]);
  }
  [player play];
  [self waitFor:^BOOL { return CMTimeGetSeconds(player.currentTime) >= paused + 0.3; }
      seconds:8 label:@"静音内恢复播放"];
  XCTAssertLessThan(CMTimeGetSeconds(player.currentTime), 3.0);
  XCTAssertGreaterThan([[session readEqualizer][@"zeroMediaFrames"] unsignedLongLongValue], 0ULL);
}

- (void)verifyForwardBackwardSeekInFixture:(NSString *)name pauseBeforeSeek:(BOOL)pauseBeforeSeek {
  NSURL *fixtures = [[NSBundle bundleForClass:self.class] URLForResource:@"lukmusic-pcm-fixtures" withExtension:nil];
  XCTAssertNotNil(fixtures);
  LukMusicIosEffectsSession *session = [self session];
  MP3_TRACE_ONLY(if ([name isEqualToString:@"probe-48000.mp3"]) [session enableAcceptanceSeekTrace];)
  if (![self equalizer:session request:40 enabled:YES]) return;
  AVPlayerItem *item = [AVPlayerItem playerItemWithURL:[fixtures URLByAppendingPathComponent:name]];
  if (![self prepare:session item:item]) return;
  AVPlayer *player = [self player:item session:session];
  const BOOL recordMP3 = [name isEqualToString:@"probe-48000.mp3"];
  [player play];
  if ([self processed:session player:player request:40 position:0.3] &&
      [self seek:player session:session seconds:6.0 pauseBeforeSeek:pauseBeforeSeek recordMP3:recordMP3]) {
    NSDictionary *forward = [session readEqualizer];
    if ([self seek:player session:session seconds:0.25 pauseBeforeSeek:pauseBeforeSeek recordMP3:recordMP3]) {
      NSDictionary *backward = [session readEqualizer];
      XCTAssertGreaterThan([backward[@"seekEpoch"] unsignedLongLongValue],
                           [forward[@"seekEpoch"] unsignedLongLongValue]);
      XCTAssertGreaterThan([backward[@"inputOutputDifferenceEnergy"] doubleValue], 0);
    }
  }
  if (!pauseBeforeSeek) NSLog(@"LUKMUSIC_IOS_EFFECTS_CODEC=%@ %@", name, [session readEqualizer]);
  [player pause];
  [player replaceCurrentItemWithPlayerItem:nil];
  MP3_TRACE_ONLY(if (recordMP3) [self attachMP3TraceForSession:session item:item paused:pauseBeforeSeek];)
  [session dispose];
}

#if defined(LUKMUSIC_EFFECTS_ACCEPTANCE) && LUKMUSIC_EFFECTS_ACCEPTANCE
- (void)attachMP3TraceForSession:(LukMusicIosEffectsSession *)session item:(AVPlayerItem *)item paused:(BOOL)paused {
  __block NSDictionary *trace;
  [self waitFor:^BOOL {
    trace = [session acceptanceSeekTraceForItem:item];
    return [trace[@"pending"] unsignedLongLongValue] == 0;
  } seconds:2 label:@"已开始的 MP3 回调发布完成"];
  NSString *mode = paused ? @"pause_seek_resume" : @"continuous";
  NSUInteger issued = 0;
  for (NSDictionary *row in trace[@"rows"])
    if ([row[@"event"] isEqualToString:@"seek_issue"]) ++issued;
  NSDictionary *document = @{@"fixture": @"probe-48000.mp3", @"mode": mode, @"attempt": @(self.seekTraceAttempt),
                             @"expectedTargets": @[@6.0, @0.25], @"issuedCount": @(issued), @"trace": trace};
  NSError *error = nil;
  NSData *json = [NSJSONSerialization dataWithJSONObject:document options:NSJSONWritingSortedKeys error:&error];
  XCTAssertNotNil(json, @"MP3 原始回调记录序列化失败 %@", error);
  if (json) {
    XCTAttachment *attachment = [XCTAttachment attachmentWithData:json uniformTypeIdentifier:@"public.json"];
    attachment.name = [NSString stringWithFormat:@"LukMusic-MP3-seek-%@-%lu", mode, (unsigned long)self.seekTraceAttempt];
    attachment.lifetime = XCTAttachmentLifetimeKeepAlways;
    [self addAttachment:attachment];
  }
  XCTAssertTrue([trace[@"complete"] boolValue], @"MP3 回调记录不完整，预留=%@ 溢出=%@ 未发布=%@ 未分类=%@",
                trace[@"attemptedThroughCutoff"], trace[@"overflow"], trace[@"pending"], trace[@"unclassified"]);
  XCTAssertEqual(issued, 2UL, @"MP3 往返定位实际发起了 %lu 次", (unsigned long)issued);
}
#endif

- (void)testForwardBackwardSeekAcrossCodecs {
  for (NSString *name in @[@"probe-48000.m4a", @"probe-44100.flac", @"probe-48000.mp3"]) {
    MP3_TRACE_ONLY(self.seekTraceAttempt = 1;)
    [self verifyForwardBackwardSeekInFixture:name pauseBeforeSeek:NO];
    MP3_TRACE_ONLY(if ([name isEqualToString:@"probe-48000.mp3"]) {
      self.seekTraceAttempt = 2;
      [self verifyForwardBackwardSeekInFixture:name pauseBeforeSeek:NO];
    })
  }
}

- (void)testMP3ForwardBackwardSeekWithPlaybackIntentRestored {
  MP3_TRACE_ONLY(self.seekTraceAttempt = 1;)
  [self verifyForwardBackwardSeekInFixture:@"probe-48000.mp3" pauseBeforeSeek:YES];
  MP3_TRACE_ONLY(self.seekTraceAttempt = 2;
                 [self verifyForwardBackwardSeekInFixture:@"probe-48000.mp3" pauseBeforeSeek:YES];)
}

- (void)testPausedApplyNeedsNewFramesAndResume {
  LukMusicIosEffectsSession *session = [self session];
  AVPlayerItem *item = [AVPlayerItem playerItemWithURL:[self wave:48000 mono:NO silence:NO]];
  if (![self prepare:session item:item] || ![self equalizer:session request:50 enabled:YES]) return;
  AVPlayer *player = [self player:item session:session];
  [player play];
  if (![self processed:session player:player request:50 position:0.3]) return;
  [player pause];
  const double position = CMTimeGetSeconds(player.currentTime);
  [self observeFor:0.6];
  XCTAssertEqualWithAccuracy(CMTimeGetSeconds(player.currentTime), position, 0.02);
  if (![self equalizer:session request:51 enabled:YES]) return;
  NSDictionary *report = [session readEqualizer];
  // 预取可能产生真实帧；绝不把旧request的帧当成新设置处理过的证据。
  XCTAssertEqual([report[@"requestId"] unsignedLongLongValue], 51ULL);
  XCTAssertTrue([report[@"processedFrames"] unsignedLongLongValue] == 0 ||
                [report[@"inputOutputDifferenceEnergy"] doubleValue] > 0);
  [player play];
  [self processed:session player:player request:51 position:position + 0.3];
}

- (void)testRapidRequestsAndFailedSeekNeverAcknowledgeStale {
  LukMusicIosEffectsSession *session = [self session];
  AVPlayerItem *item = [AVPlayerItem playerItemWithURL:[self wave:48000 mono:NO silence:NO]];
  if (![self prepare:session item:item]) return;
  AVPlayer *player = [self player:item session:session];
  [player play];
  __block unsigned completed = 0;
  for (uint64_t request = 60; request < 68; ++request) {
    [session applyEqualizer:@{@"enabled": @YES, @"bandGains": @[@0, @(request % 2 ? 6 : -6), @0, @0, @0]}
        requestId:request completion:^(NSError *error) {
      if (request == 67) XCTAssertNil(error);
      else if (error) XCTAssertEqual(error.code, 15);
      ++completed;
    }];
  }
  if (![self waitFor:^BOOL { return completed == 8; } seconds:15 label:@"全部八个设置回调"]) return;
  if (![self processed:session player:player request:67 position:0.3]) return;
  const CMTime target = CMTimeMakeWithSeconds(5, 48000);
  uint64_t stale = [session willSeekItem:item toTime:target];
  uint64_t current = [session willSeekItem:item toTime:target];
  [session didSeekItem:item atTime:target epoch:stale finished:YES];
  XCTAssertEqual([[session readEqualizer][@"processedFrames"] unsignedLongLongValue], 0ULL);
  [session didSeekItem:item atTime:target epoch:current finished:NO];
  XCTAssertEqualObjects([session readEqualizer][@"error"], @"seek_failed");
  XCTAssertEqual([[session readEqualizer][@"processedFrames"] unsignedLongLongValue], 0ULL);
  AVAudioMix *rejectedMix = item.audioMix;
  if (![self seek:player session:session seconds:0.5]) return;
  XCTAssertNotEqual(item.audioMix, rejectedMix);
  XCTAssertGreaterThan([[session readEqualizer][@"appliedSeekEpoch"] unsignedLongLongValue], current);

  // 两条真实请求连续进入主线程，第一条系统回调还未交回播放控制权。
  __block float wantedRate = player.rate;
  float (^intent)(void) = ^float { return wantedRate; };
  __block unsigned oldReplies = 0, newestReplies = 0;
  const double beforeOverlap = CMTimeGetSeconds(player.currentTime);
  const uint64_t oldEpoch = [session seekItem:item toTime:target player:player intendedRate:intent
      completion:^(BOOL finished) { ++oldReplies; XCTAssertFalse(finished); }];
  const uint64_t newestEpoch = [session seekItem:item toTime:CMTimeMake(2, 1) player:player intendedRate:intent
      completion:^(BOOL finished) { ++newestReplies; XCTAssertTrue(finished); }];
  XCTAssertGreaterThan(oldEpoch, current);
  XCTAssertGreaterThan(newestEpoch, oldEpoch);
  wantedRate = 1.25f;
  if (![self waitFor:^BOOL { return oldReplies && newestReplies; } seconds:15 label:@"两次重叠定位全部回执"]) return;
  XCTAssertEqual(player.rate, wantedRate);
  if (![self processedSeek:player session:session epoch:newestEpoch seconds:2 previous:beforeOverlap]) return;

  // 用户在精确定位尚未完成时暂停，回执到达后继续停在新位置。
  __block unsigned pausedReplies = 0;
  const double beforePause = CMTimeGetSeconds(player.currentTime);
  const uint64_t pausedEpoch = [session seekItem:item toTime:CMTimeMake(3, 4) player:player intendedRate:intent
      completion:^(BOOL finished) { ++pausedReplies; XCTAssertTrue(finished); }];
  XCTAssertGreaterThan(pausedEpoch, newestEpoch);
  wantedRate = 0;
  [player pause];
  if (![self waitFor:^BOOL { return pausedReplies != 0; } seconds:15 label:@"等待暂停中定位回执"]) return;
  [self observeFor:0.2];
  XCTAssertEqual(player.rate, 0.0f);
  XCTAssertEqualWithAccuracy(CMTimeGetSeconds(player.currentTime), 0.75, 0.02);
  wantedRate = 1;
  player.rate = wantedRate;
  [self processedSeek:player session:session epoch:pausedEpoch seconds:0.75 previous:beforePause];
  XCTAssertEqual(oldReplies, 1U);
  XCTAssertEqual(newestReplies, 1U);
  XCTAssertEqual(pausedReplies, 1U);
}

- (void)testRetireDisposeAndNewOwnerIsolation {
  LukMusicIosEffectsSession *session = [self session];
  AVPlayerItem *item = [AVPlayerItem playerItemWithURL:[self wave:44100 mono:NO silence:NO]];
  if (![self prepare:session item:item] || ![self equalizer:session request:70 enabled:YES]) return;
  AVPlayer *player = [self player:item session:session];
  [player play];
  if (![self processed:session player:player request:70 position:0.3]) return;
  uint64_t epoch = [session willSeekItem:item toTime:kCMTimeZero];
  __block unsigned retiredReplies = 0;
  const uint64_t pending = [session seekItem:item toTime:CMTimeMake(1, 1) player:player
      intendedRate:^float { return 1; } completion:^(BOOL finished) { ++retiredReplies; XCTAssertFalse(finished); }];
  XCTAssertGreaterThan(pending, epoch);
  [player pause];
  [player replaceCurrentItemWithPlayerItem:nil];
  [session setCurrentItem:nil];
  [session retireItem:item];
  [session didSeekItem:item atTime:kCMTimeZero epoch:epoch finished:YES];
  XCTAssertEqual([[session readEqualizer][@"processedFrames"] unsignedLongLongValue], 0ULL);
  [session dispose];
  if (![self waitFor:^BOOL { return retiredReplies != 0; } seconds:15 label:@"退役播放项的定位回执"]) return;
  XCTAssertEqual(retiredReplies, 1U);
  XCTAssertEqual(player.rate, 0.0f);
  XCTAssertEqualObjects([session readEqualizer][@"error"], @"session_disposed");
  LukMusicIosEffectsSession *next = [self session];
  XCTAssertEqual([[next readEqualizer][@"requestId"] unsignedLongLongValue], 0ULL);
  AVPlayerItem *nextItem = [AVPlayerItem playerItemWithURL:[self wave:48000 mono:NO silence:NO]];
  if (![self prepare:next item:nextItem] || ![self equalizer:next request:71 enabled:YES]) return;
  AVPlayer *nextPlayer = [self player:nextItem session:next];
  [nextPlayer play];
  [self processed:next player:nextPlayer request:71 position:0.3];
  XCTAssertEqual([[session readEqualizer][@"processedFrames"] unsignedLongLongValue], 0ULL);
}

- (void)testMissingAudioPreparationFailsWithoutHang {
  LukMusicIosEffectsSession *session = [self session];
  AVPlayerItem *item = [AVPlayerItem playerItemWithURL:[self.fixtureRoot URLByAppendingPathComponent:@"absent.wav"]];
  __block BOOL completed = NO;
  __block NSError *failure;
  [session prepareItem:item completion:^(NSError *error) { failure = error; completed = YES; }];
  if (![self waitFor:^BOOL { return completed; } seconds:15 label:@"无音轨失败回调"]) return;
  XCTAssertNotNil(failure);
  XCTAssertEqual([[session readEqualizer][@"processedFrames"] unsignedLongLongValue], 0ULL);
}

@end
