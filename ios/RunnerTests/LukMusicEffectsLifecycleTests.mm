#import <AVFoundation/AVFoundation.h>
#import <XCTest/XCTest.h>
#import "../../native/ik_spatial/ios/LukMusicIosEffectsSession.h"

#include <cmath>
#include <cstdint>

/// 独立原生门使用真实 AVPlayer/PreEffects 回调，不以控制确认或时钟代替 DSP。
@interface LukMusicEffectsLifecycleTests : XCTestCase
@property(nonatomic, strong) NSURL *fixtureRoot;
@property(nonatomic, strong) NSMutableArray<AVPlayer *> *players;
@property(nonatomic, strong) NSMutableArray<LukMusicIosEffectsSession *> *sessions;
@end

@implementation LukMusicEffectsLifecycleTests

- (void)setUp {
  [super setUp];
  XCTAssertTrue(NSThread.isMainThread);
  self.players = [NSMutableArray array];
  self.sessions = [NSMutableArray array];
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
  NSError *error = nil;
  [[NSFileManager defaultManager] removeItemAtURL:self.fixtureRoot error:&error];
  XCTAssertNil(error);
  self.sessions = nil;
  self.players = nil;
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

- (BOOL)seek:(AVPlayer *)player session:(LukMusicIosEffectsSession *)session seconds:(double)seconds {
  AVPlayerItem *item = player.currentItem;
  const double previous = CMTimeGetSeconds(player.currentTime);
  const CMTime target = CMTimeMakeWithSeconds(seconds, 48000);
  const uint64_t epoch = [session willSeekItem:item toTime:target];
  XCTAssertGreaterThan(epoch, 0ULL);
  __block BOOL complete = NO, succeeded = NO;
  [item seekToTime:target toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero completionHandler:^(BOOL finished) {
    dispatch_async(dispatch_get_main_queue(), ^{
      [session didSeekItem:item atTime:target epoch:epoch finished:finished];
      succeeded = finished;
      complete = YES;
    });
  }];
  if (![self waitFor:^BOOL { return complete; } seconds:15 label:@"真实AVPlayer seek"]) return NO;
  XCTAssertTrue(succeeded);
  if (!succeeded) return NO;
  [player play];
  __block NSDictionary *report;
  const BOOL ready = [self waitFor:^BOOL {
    report = [session readEqualizer];
    return [report[@"seekEpoch"] unsignedLongLongValue] == epoch &&
        [report[@"appliedSeekEpoch"] unsignedLongLongValue] == epoch &&
        [report[@"processedFrames"] unsignedLongLongValue] >= 2048 &&
        [report[@"resetEpoch"] unsignedLongLongValue] > 0 &&
        !report[@"processingError"] && CMTimeGetSeconds(player.currentTime) >= seconds + 0.1;
  } seconds:18 failure:^NSString *{
    return [NSString stringWithFormat:@"seek 后同代真实PCM与历史重置 超时，epoch=%llu 上次位置=%.6f 目标=%.6f 当前=%.6f 速度=%g 播放器状态=%ld 播放项状态=%ld 错误=%@ 报告=%@",
        epoch, previous, seconds, CMTimeGetSeconds(player.currentTime), player.rate,
        (long)player.timeControlStatus, (long)item.status, player.error ?: item.error, [session readEqualizer]];
  }];
  if (ready) {
    XCTAssertNotNil(report[@"firstProcessedSeekTime"]);
    XCTAssertGreaterThan([report[@"sampleRate"] doubleValue], 0.0);
    XCTAssertEqualWithAccuracy([report[@"firstProcessedSeekTime"] doubleValue], seconds,
        1.5 / [report[@"sampleRate"] doubleValue], @"首个实际写回的目标 PCM 帧必须与定位一致");
  }
  return ready;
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

- (void)testForwardBackwardSeekAcrossCodecs {
  NSURL *fixtures = [[NSBundle bundleForClass:self.class] URLForResource:@"lukmusic-pcm-fixtures" withExtension:nil];
  XCTAssertNotNil(fixtures);
  for (NSString *name in @[@"probe-48000.m4a", @"probe-44100.flac", @"probe-48000.mp3"]) {
    LukMusicIosEffectsSession *session = [self session];
    if (![self equalizer:session request:40 enabled:YES]) continue;
    AVPlayerItem *item = [AVPlayerItem playerItemWithURL:[fixtures URLByAppendingPathComponent:name]];
    if (![self prepare:session item:item]) continue;
    AVPlayer *player = [self player:item session:session];
    [player play];
    if ([self processed:session player:player request:40 position:0.3]) {
      if ([self seek:player session:session seconds:6.0]) {
        NSDictionary *forward = [session readEqualizer];
        if ([self seek:player session:session seconds:0.25]) {
          NSDictionary *backward = [session readEqualizer];
          XCTAssertGreaterThan([backward[@"seekEpoch"] unsignedLongLongValue],
                               [forward[@"seekEpoch"] unsignedLongLongValue]);
          XCTAssertGreaterThan([backward[@"inputOutputDifferenceEnergy"] doubleValue], 0);
        }
      }
    }
    NSLog(@"LUKMUSIC_IOS_EFFECTS_CODEC=%@ %@", name, [session readEqualizer]);
    [player pause];
    [player replaceCurrentItemWithPlayerItem:nil];
    [session dispose];
  }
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
  [self seek:player session:session seconds:0.5];
}

- (void)testRetireDisposeAndNewOwnerIsolation {
  LukMusicIosEffectsSession *session = [self session];
  AVPlayerItem *item = [AVPlayerItem playerItemWithURL:[self wave:44100 mono:NO silence:NO]];
  if (![self prepare:session item:item] || ![self equalizer:session request:70 enabled:YES]) return;
  AVPlayer *player = [self player:item session:session];
  [player play];
  if (![self processed:session player:player request:70 position:0.3]) return;
  uint64_t epoch = [session willSeekItem:item toTime:kCMTimeZero];
  [player pause];
  [player replaceCurrentItemWithPlayerItem:nil];
  [session setCurrentItem:nil];
  [session retireItem:item];
  [session didSeekItem:item atTime:kCMTimeZero epoch:epoch finished:YES];
  XCTAssertEqual([[session readEqualizer][@"processedFrames"] unsignedLongLongValue], 0ULL);
  [session dispose];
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
