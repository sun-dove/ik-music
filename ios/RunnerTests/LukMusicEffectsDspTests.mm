#import <CommonCrypto/CommonDigest.h>
#import <XCTest/XCTest.h>
#import "../../native/ik_spatial/ios/LukMusicIosEffectsAcceptance.h"
#import "../../native/ik_spatial/ios/LukMusicIosEffectsSession.h"
#include "../../native/ik_impulse/ik_clear_data.h"
#include "../../native/ik_impulse/ik_preset_data.h"
#include "../../native/ik_impulse/ik_impulse_import.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <iterator>
#include <limits>
#include <vector>

namespace {
constexpr double kPi = 3.14159265358979323846;
const int kNativePresets[] = {0, 35, 109, 211, 255, 4371, 5741, 5895, 6347};
NSArray<NSDictionary *> *importedFixtures() {
  return @[
    @{@"name": @"通用耳机（脉冲部分）.irs", @"id": @-700001,
      @"sha256": @"f914c3adc2143b71428d8fbbc0933e6275205f7bd5aef3c5d1a41243a4dfdd28"},
    @{@"name": @"通用汽车音效.irs", @"id": @-700002,
      @"sha256": @"962ed1c46c0ba81a8e4451a1017043083c2c3d467a95a3816a44778508d220b2"},
    @{@"name": @"虚拟空间氛围感音效.irs", @"id": @-700003,
      @"sha256": @"ed18183ad9ae663714c72f4b43dcd4a0811860b9aa0c931169805e8843086a0f"},
    @{@"name": @"Adaptive EQ Pro™.wav", @"id": @-700004,
      @"sha256": @"b60ff166329ce343ea0864e5bd51d32b25039d8569100ef9b385b91321525d44"},
    @{@"name": @"ClearAudio+音效.irs", @"id": @-700005,
      @"sha256": @"43708f4c8e75057ee7fc2f145f46eddedb3cb40c85d05275e263b250e88863c1"},
  ];
}
NSDictionary *impulseSettings(int preset) {
  return @{@"impulse": @{@"enabled": @YES, @"presetId": @(preset)}};
}
NSDictionary *eqSettings(size_t band, double gain) {
  NSMutableArray *gains = [@[@0, @0, @0, @0, @0] mutableCopy];
  gains[band] = @(gain);
  return @{@"equalizer": @{@"enabled": @YES, @"bandGains": gains}};
}
NSData *pcmData(const std::vector<float>& samples) {
  return [NSData dataWithBytes:samples.data() length:samples.size() * sizeof(float)];
}
std::vector<float> tone(int rate, size_t frames, double frequency, double amplitude = 0.035) {
  std::vector<float> samples(frames * 2);
  for (size_t frame = 0; frame < frames; ++frame) {
    samples[frame * 2] = static_cast<float>(amplitude * std::sin(2 * kPi * frequency * frame / rate));
    samples[frame * 2 + 1] = static_cast<float>(amplitude * std::sin(2 * kPi * frequency * frame / rate + 0.41));
  }
  return samples;
}
std::vector<float> noise(size_t frames, uint32_t seed = 1901) {
  std::vector<float> result(frames * 2);
  for (float& value : result) {
    seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5;
    value = (static_cast<int32_t>(seed >> 8) - 8388608) / 8388608.0f * 0.035f;
  }
  return result;
}
double energy(const std::vector<float>& samples, size_t first, size_t last) {
  double result = 0;
  for (size_t sample = first; sample < last; ++sample)
    result += static_cast<double>(samples[sample]) * samples[sample];
  return result;
}
double difference(const std::vector<float>& first, const std::vector<float>& second) {
  if (first.size() != second.size()) return std::numeric_limits<double>::infinity();
  double largest = 0;
  for (size_t sample = 0; sample < first.size(); ++sample)
    largest = std::max(largest, std::fabs(static_cast<double>(first[sample]) - second[sample]));
  return largest;
}
std::vector<float> referenceImpulse(int preset, int rate, size_t frames) {
  std::vector<float> result(frames * 2);
  const float *channels[2]{};
  size_t length = 0;
  float gain = 0;
  std::shared_ptr<const IkImportedPreset> imported;
  if (preset < 0) {
    imported = ik_impulse_find_imported(preset);
    if (!imported) return {};
    const auto& kernel = imported->kernels[rate == 44100 ? 0 : 1];
    length = kernel.channels[0].size(); gain = kernel.gain;
    channels[0] = kernel.channels[0].data(); channels[1] = kernel.channels[1].data();
  } else if (preset == 0) {
    gain = kClearGain;
    length = rate == 44100 ? kClearFrames44100 : kClearFrames48000;
    channels[0] = rate == 44100 ? kClear44100[0] : kClear48000[0];
    channels[1] = rate == 44100 ? kClear44100[1] : kClear48000[1];
  } else {
    for (const auto& kernel : kPresetKernels) {
      if (kernel.preset != preset || kernel.rate != rate) continue;
      length = kernel.frames; gain = kernel.gain;
      channels[0] = kernel.channels[0]; channels[1] = kernel.channels[1];
      break;
    }
  }
  if (!length || length > frames || !channels[0] || !channels[1]) return {};
  // 单位脉冲的解析卷积等于完整IR；该参照不经过 FFT 或被测 Graph。
  for (size_t frame = 0; frame < length; ++frame) {
    result[frame * 2] = channels[0][frame] * gain * 0.05f;
    result[frame * 2 + 1] = channels[1][frame] * gain * -0.04f;
  }
  return result;
}
NSData *waveBytes(int encoding, int bits, int frames, bool nonfinite = false) {
  const uint32_t rate = 8000, channels = 1, width = bits / 8;
  NSMutableData *data = [NSMutableData data];
  auto u16 = [&](uint16_t value) { [data appendBytes:&value length:2]; };
  auto u32 = [&](uint32_t value) { [data appendBytes:&value length:4]; };
  [data appendBytes:"RIFF" length:4]; u32(36 + frames * width);
  [data appendBytes:"WAVEfmt " length:8]; u32(16); u16(encoding); u16(channels);
  u32(rate); u32(rate * width); u16(width); u16(bits);
  [data appendBytes:"data" length:4]; u32(frames * width);
  NSMutableData *samples = [NSMutableData dataWithLength:frames * width];
  if (nonfinite && encoding == 3 && bits == 32) {
    const float value = std::numeric_limits<float>::quiet_NaN();
    std::memcpy(samples.mutableBytes, &value, sizeof(value));
  }
  [data appendData:samples];
  return data;
}
}

/// 正式数值门：完整输出逐样本比较，不抽样；同一 Graph 和平滑代码用于生产 tap。
@interface LukMusicEffectsDspTests : XCTestCase
@property(nonatomic, strong) NSURL *temporaryRoot;
@property(nonatomic, strong) NSMutableArray<LukMusicIosEffectsSession *> *sessions;
@end

@implementation LukMusicEffectsDspTests
- (void)setUp {
  [super setUp];
  XCTAssertTrue(NSThread.isMainThread);
  self.sessions = [NSMutableArray array];
  self.temporaryRoot = [NSURL fileURLWithPath:[NSTemporaryDirectory()
      stringByAppendingPathComponent:[@"lukmusic-effects-dsp-" stringByAppendingString:NSUUID.UUID.UUIDString]]];
  NSError *error = nil;
  [[NSFileManager defaultManager] createDirectoryAtURL:self.temporaryRoot
      withIntermediateDirectories:NO attributes:nil error:&error];
  XCTAssertNil(error);
}
- (void)tearDown {
  for (LukMusicIosEffectsSession *session in self.sessions) [session dispose];
  NSError *error = nil;
  [[NSFileManager defaultManager] removeItemAtURL:self.temporaryRoot error:&error];
  XCTAssertNil(error);
  self.sessions = nil;
  [super tearDown];
}
- (LukMusicIosEffectsSession *)session {
  LukMusicIosEffectsSession *session = [LukMusicIosEffectsSession new];
  [self.sessions addObject:session];
  return session;
}
- (NSError *)control:(void (^)(void (^)(NSError *)))operation {
  __block BOOL complete = NO;
  __block NSError *failure = nil;
  operation(^(NSError *error) { failure = error; complete = YES; });
  NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:30];
  while (!complete && deadline.timeIntervalSinceNow > 0)
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
  XCTAssertTrue(complete, @"原生控制命令超时");
  return complete ? failure : [NSError errorWithDomain:@"acceptance_timeout" code:1 userInfo:nil];
}
- (NSURL *)fixture:(NSString *)name {
  NSURL *directory = [[NSBundle bundleForClass:self.class] URLForResource:@"lukmusic-effects-fixtures" withExtension:nil];
  XCTAssertNotNil(directory, @"必须复制全部五个真实导入资源");
  return [directory URLByAppendingPathComponent:name];
}
- (std::vector<int>)importAll:(LukMusicIosEffectsSession *)session {
  std::vector<int> result(std::begin(kNativePresets), std::end(kNativePresets));
  for (NSDictionary *fixture in importedFixtures()) {
    NSURL *url = [self fixture:fixture[@"name"]];
    if (!url) return result;
    NSError *readError = nil;
    NSData *data = [NSData dataWithContentsOfURL:url options:0 error:&readError];
    XCTAssertNil(readError);
    XCTAssertGreaterThan(data.length, 0u);
    if (!data.length) return result;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, static_cast<CC_LONG>(data.length), digest);
    NSMutableString *hash = [NSMutableString string];
    for (unsigned char value : digest) [hash appendFormat:@"%02x", value];
    XCTAssertEqualObjects(hash, fixture[@"sha256"]);
    int preset = [fixture[@"id"] intValue];
    NSError *error = [self control:^(void (^done)(NSError *)) {
      [session importImpulse:preset path:url.path completion:done];
    }];
    XCTAssertNil(error, @"%@", fixture[@"name"]);
    result.push_back(preset);
  }
  XCTAssertEqual(result.size(), 14u);
  return result;
}
- (std::vector<float>)process:(const std::vector<float>&)input rate:(int)rate
                     settings:(NSDictionary *)settings options:(NSDictionary *)options {
  NSDictionary *report = [LukMusicIosEffectsAcceptance processStereo:pcmData(input)
      sampleRate:rate settings:settings options:options];
  XCTAssertNil(report[@"error"], @"rate=%d settings=%@ options=%@", rate, settings, options);
  NSData *output = report[@"output"];
  XCTAssertEqual(output.length, input.size() * sizeof(float));
  XCTAssertEqual([report[@"mediaFrames"] unsignedLongLongValue], input.size() / 2);
  std::vector<float> result(output.length / sizeof(float));
  if (output.length) std::memcpy(result.data(), output.bytes, output.length);
  bool finite = true;
  for (float value : result) finite = finite && std::isfinite(value);
  XCTAssertTrue(finite, @"每一个输出样本必须有限");
  return result;
}

- (void)testBypassAndFlatEqualizerAreExactAndRejectInvalidInput {
  for (int rate : {44100, 48000}) {
    auto input = noise(rate + 17);
    for (NSDictionary *settings in @[@{}, eqSettings(0, 0),
          @{@"equalizer": @{@"enabled": @NO, @"bandGains": @[@12,@-12,@6,@-6,@3]}}]) {
      auto output = [self process:input rate:rate settings:settings options:@{@"chunkFrames": @[@1,@31,@257,@4096]}];
      XCTAssertEqual(difference(input, output), 0.0, @"禁用或平直EQ必须逐样本保持原声");
    }
    input[13] = std::numeric_limits<float>::infinity();
    NSDictionary *invalid = [LukMusicIosEffectsAcceptance processStereo:pcmData(input)
        sampleRate:rate settings:@{} options:@{}];
    XCTAssertEqualObjects(invalid[@"error"], @"nonfinite_pcm_sample");
    XCTAssertNil(invalid[@"output"]);
  }
  NSDictionary *invalid = [LukMusicIosEffectsAcceptance processStereo:pcmData(noise(100))
      sampleRate:32000 settings:@{} options:@{}];
  XCTAssertEqualObjects(invalid[@"error"], @"invalid_acceptance_input");
  XCTAssertNil(invalid[@"output"]);
}

- (void)testFiveEqualizerBandsAtBothRatesAndBothGainDirections {
  const double frequencies[] = {60, 230, 910, 3600, 14000};
  size_t checked = 0;
  for (int rate : {44100, 48000}) {
    for (size_t band = 0; band < 5; ++band) {
      auto input = tone(rate, rate * 2, frequencies[band]);
      for (double gain : {-6.0, 6.0}) {
        auto output = [self process:input rate:rate settings:eqSettings(band, gain)
                              options:@{@"chunkFrames": @[@17,@257,@1021]}];
        if (output.size() != input.size()) continue;
        const double measured = 10 * std::log10(energy(output, rate * 2, output.size()) /
                                                energy(input, rate * 2, input.size()));
        XCTAssertEqualWithAccuracy(measured, gain, 0.04,
            @"rate=%d band=%zu frequency=%.0f expected=%.1f", rate, band, frequencies[band], gain);
        ++checked;
      }
    }
  }
  XCTAssertEqual(checked, 20u);
}

- (void)testAllFourteenPresetsChunkEquivalenceResetAndRealSilenceTail {
  const auto presets = [self importAll:[self session]];
  size_t checked = 0;
  for (int rate : {44100, 48000}) {
    std::vector<float> impulse(rate * 5 * 2);
    impulse[0] = 0.05f; impulse[1] = -0.04f;
    const size_t segmentFrames = rate + 37;
    auto repeated = noise(segmentFrames);
    std::fill(repeated.begin() + rate / 8 * 2, repeated.end(), 0);
    const auto firstSegment = repeated;
    repeated.insert(repeated.end(), firstSegment.begin(), firstSegment.end());
    for (int preset : presets) {
      @autoreleasepool {
        NSDictionary *settings = impulseSettings(preset);
        auto output = [self process:impulse rate:rate settings:settings options:@{}];
        auto partitioned = [self process:impulse rate:rate settings:settings
                                   options:@{@"chunkFrames": @[@1,@31,@255,@257,@997,@4096]}];
        if (output.size() != impulse.size() || partitioned.size() != impulse.size()) continue;
        const auto reference = referenceImpulse(preset, rate, impulse.size() / 2);
        XCTAssertEqual(reference.size(), impulse.size(), @"必须比较完整IR，不截断尾部");
        XCTAssertLessThanOrEqual(difference(output, reference), 0.000001,
            @"真实IR的解析脉冲响应必须逐样本吻合：rate=%d preset=%d", rate, preset);
        XCTAssertLessThanOrEqual(difference(output, partitioned), 0.000001,
            @"每个输出样本均比较：rate=%d preset=%d", rate, preset);
        XCTAssertGreaterThan(energy(output, 2, output.size()), 1e-12,
            @"合法零输入必须继续处理真实卷积尾音：rate=%d preset=%d", rate, preset);
        XCTAssertGreaterThan(difference(output, impulse), 0.000001,
            @"音效不能伪装为旁路：rate=%d preset=%d", rate, preset);
        const double endingRms = std::sqrt(energy(output, output.size() - rate / 2, output.size()) / (rate / 2));
        XCTAssertLessThan(endingRms, 0.0000001, @"有限IR尾部必须结束：rate=%d preset=%d", rate, preset);
        auto reset = [self process:repeated rate:rate settings:settings options:@{
          @"chunkFrames": @[@17,@257,@509], @"resetAtFrame": @(segmentFrames), @"smoothReset": @NO}];
        if (reset.size() != repeated.size()) continue;
        double resetDifference = 0;
        for (size_t sample = 0; sample < firstSegment.size(); ++sample)
          resetDifference = std::max(resetDifference,
              std::fabs(static_cast<double>(reset[sample]) - reset[firstSegment.size() + sample]));
        XCTAssertLessThanOrEqual(resetDifference, 0.000001,
            @"重置后完整输出必须复现，不能残留上一段历史：rate=%d preset=%d", rate, preset);
        ++checked;
        NSLog(@"LUKMUSIC_IOS_DSP_PRESET_PASS=rate:%d,preset:%d,samples:%zu,chunkMaxError:%.9g,resetMaxError:%.9g,endingRms:%.9g",
            rate, preset, output.size(), difference(output, partitioned), resetDifference, endingRms);
      }
    }
  }
  XCTAssertEqual(checked, 28u, @"两个采样率下全部14音效必须执行，不允许采样或截断");
}

- (void)testAllFourteenPresetTransitionsUseWarmupAnd150MillisecondEnvelope {
  const auto presets = [self importAll:[self session]];
  size_t checked = 0;
  for (int rate : {44100, 48000}) {
    const size_t transitionAt = rate / 4 + 13;
    auto input = tone(rate, rate * 2, 230, 0.025);
    const std::vector<float> suffix(input.begin() + transitionAt * 2, input.end());
    for (int preset : presets) {
      @autoreleasepool {
        NSDictionary *settings = impulseSettings(preset);
        NSDictionary *wetReport = [LukMusicIosEffectsAcceptance processStereo:pcmData(suffix)
            sampleRate:rate settings:settings options:@{}];
        XCTAssertNil(wetReport[@"error"]);
        NSData *wetData = wetReport[@"output"];
        std::vector<float> wet(wetData.length / sizeof(float));
        if (wetData.length) std::memcpy(wet.data(), wetData.bytes, wetData.length);
        auto mixed = [self process:input rate:rate settings:@{} options:@{
          @"transitionAtFrame": @(transitionAt), @"nextSettings": settings,
          @"chunkFrames": @[@19,@255,@257,@1021]}];
        if (mixed.size() != input.size() || wet.size() != suffix.size()) continue;
        const int64_t delay = [wetReport[@"delayMicroseconds"] longLongValue];
        const size_t warmup = static_cast<size_t>((delay * rate + 999999) / 1000000);
        const size_t ramp = static_cast<size_t>(rate * 0.15);
        XCTAssertLessThan(transitionAt + warmup + ramp, input.size() / 2);
        double largest = 0;
        for (size_t frame = 0; frame < input.size() / 2; ++frame) {
          double mix = 0;
          if (frame >= transitionAt + warmup)
            mix = std::min(1.0, static_cast<double>(frame - transitionAt - warmup + 1) / ramp);
          for (size_t channel = 0; channel < 2; ++channel) {
            const size_t sample = frame * 2 + channel;
            const double expected = frame < transitionAt ? input[sample]
                : input[sample] * (1 - mix) + wet[(frame - transitionAt) * 2 + channel] * mix;
            largest = std::max(largest, std::fabs(mixed[sample] - expected));
          }
        }
        XCTAssertLessThanOrEqual(largest, 0.000001,
            @"完整输出必须符合IR延迟预热和150ms包络：rate=%d preset=%d", rate, preset);
        XCTAssertEqual(mixed[(transitionAt - 1) * 2], input[(transitionAt - 1) * 2]);
        ++checked;
      }
    }
  }
  XCTAssertEqual(checked, 28u);
}

- (void)testSpatialEqualizerAndCombinedChainResetAndSwitchBackToDry {
  for (int rate : {44100, 48000}) {
    NSDictionary *spatial = @{@"spatial": @{@"enabled": @YES, @"strength": @0.8,
        @"azimuth": @75, @"elevation": @15}};
    NSMutableDictionary *combined = [eqSettings(1, 6) mutableCopy];
    combined[@"spatial"] = spatial[@"spatial"];
    combined[@"impulse"] = impulseSettings(109)[@"impulse"];
    const size_t segmentFrames = rate / 2 + 29;
    auto one = noise(segmentFrames);
    auto repeated = one;
    repeated.insert(repeated.end(), one.begin(), one.end());
    for (NSDictionary *settings in @[eqSettings(1, 6), spatial, combined]) {
      auto full = [self process:repeated rate:rate settings:settings options:@{}];
      auto chunks = [self process:repeated rate:rate settings:settings options:@{@"chunkFrames": @[@1,@255,@257,@1023]}];
      XCTAssertLessThanOrEqual(difference(full, chunks), 0.000001);
      XCTAssertGreaterThan(difference(full, repeated), 0.000001);
      auto reset = [self process:repeated rate:rate settings:settings options:@{
          @"resetAtFrame": @(segmentFrames), @"smoothReset": @NO}];
      if (reset.size() != repeated.size()) continue;
      double resetDifference = 0;
      for (size_t sample = 0; sample < one.size(); ++sample)
        resetDifference = std::max(resetDifference,
            std::fabs(static_cast<double>(reset[sample]) - reset[one.size() + sample]));
      XCTAssertLessThanOrEqual(resetDifference, 0.000001);
      auto smoothReset = [self process:repeated rate:rate settings:settings options:@{@"resetAtFrame": @(segmentFrames)}];
      auto freshSmooth = [self process:one rate:rate settings:settings options:@{@"smoothStart": @YES}];
      if (smoothReset.size() == repeated.size() && freshSmooth.size() == one.size()) {
        double smoothDifference = 0;
        for (size_t sample = 0; sample < one.size(); ++sample)
          smoothDifference = std::max(smoothDifference,
              std::fabs(static_cast<double>(freshSmooth[sample]) - smoothReset[one.size() + sample]));
        XCTAssertLessThanOrEqual(smoothDifference, 0.000001, @"生产重置必须淡入新历史，不重用旧媒体尾音");
      }
      auto disabled = [self process:repeated rate:rate settings:settings options:@{
          @"transitionAtFrame": @(segmentFrames), @"nextSettings": @{}}];
      if (full.size() != repeated.size() || disabled.size() != repeated.size()) continue;
      const size_t ramp = static_cast<size_t>(rate * 0.15);
      double largest = 0;
      for (size_t frame = 0; frame < repeated.size() / 2; ++frame) {
        const double mix = frame < segmentFrames ? 0
            : std::min(1.0, static_cast<double>(frame - segmentFrames + 1) / ramp);
        for (size_t channel = 0; channel < 2; ++channel) {
          const size_t sample = frame * 2 + channel;
          const double expected = full[sample] * (1 - mix) + repeated[sample] * mix;
          largest = std::max(largest, std::fabs(disabled[sample] - expected));
        }
      }
      XCTAssertLessThanOrEqual(largest, 0.000001, @"关闭音效必须从旧图连续淡回原声");
    }
  }
}

- (void)testImportErrorsAndOwnerIsolationDeletionAndDisposal {
  LukMusicIosEffectsSession *first = [self session], *second = [self session];
  const int preset = -710001;
  NSURL *source = [self fixture:importedFixtures()[0][@"name"]];
  NSURL *different = [self fixture:importedFixtures()[1][@"name"]];
  NSError *missing = [self control:^(void (^done)(NSError *)) {
    [first importImpulse:preset path:[self.temporaryRoot.path stringByAppendingPathComponent:@"missing.irs"] completion:done];
  }];
  XCTAssertEqual(missing.code, 1);
  NSArray<NSData *> *invalidFiles = @[
    [@"invalid impulse" dataUsingEncoding:NSUTF8StringEncoding], waveBytes(1, 8, 256),
    waveBytes(1, 16, 8000 * 11), waveBytes(1, 16, 256), waveBytes(3, 32, 256, true)
  ];
  const NSInteger expectedCodes[] = {2, 3, 4, 5, 5};
  for (NSUInteger i = 0; i < invalidFiles.count; ++i) {
    NSURL *url = [self.temporaryRoot URLByAppendingPathComponent:[NSString stringWithFormat:@"invalid-%lu.irs", (unsigned long)i]];
    NSError *writeError = nil;
    [invalidFiles[i] writeToURL:url options:NSDataWritingAtomic error:&writeError];
    XCTAssertNil(writeError);
    NSError *failure = [self control:^(void (^done)(NSError *)) {
      [first importImpulse:preset path:url.path completion:done];
    }];
    XCTAssertEqual(failure.code, expectedCodes[i], @"导入错误必须保留原有错误分类");
  }
  NSError *invalidId = [self control:^(void (^done)(NSError *)) {
    [first importImpulse:0 path:source.path completion:done];
  }];
  XCTAssertEqual(invalidId.code, 2);
  for (LukMusicIosEffectsSession *session in @[first, first, second]) {
    NSError *failure = [self control:^(void (^done)(NSError *)) {
      [session importImpulse:preset path:source.path completion:done];
    }];
    XCTAssertNil(failure, @"同owner重复导入幂等，另一owner可持有同内容");
  }
  NSError *conflict = [self control:^(void (^done)(NSError *)) {
    [second importImpulse:preset path:different.path completion:done];
  }];
  XCTAssertEqual(conflict.code, 8);
  NSError *failure = [self control:^(void (^done)(NSError *)) { [first removeImportedImpulse:preset completion:done]; }];
  XCTAssertNil(failure);
  NSError *unowned = [self control:^(void (^done)(NSError *)) {
    [first applyImpulse:impulseSettings(preset)[@"impulse"] requestId:1 completion:done];
  }];
  XCTAssertNotNil(unowned, @"删除后不能借用另一owner的导入");
  failure = [self control:^(void (^done)(NSError *)) {
    [second applyImpulse:impulseSettings(preset)[@"impulse"] requestId:2 completion:done];
  }];
  XCTAssertNil(failure);
  XCTAssertEqualObjects([second readImpulse][@"requestId"], @2);
  XCTAssertEqualObjects([second readImpulse][@"processedFrames"], @0, @"控制面成功不冒充实际PCM");
  NSError *active = [self control:^(void (^done)(NSError *)) { [second removeImportedImpulse:preset completion:done]; }];
  XCTAssertEqual(active.code, 17);
  failure = [self control:^(void (^done)(NSError *)) {
    [second applyImpulse:@{@"enabled": @NO} requestId:3 completion:done];
  }];
  XCTAssertNil(failure);
  XCTAssertEqualObjects([second readImpulse][@"presetId"], @0);
  XCTAssertEqualObjects([second readImpulse][@"enabled"], @NO);
  failure = [self control:^(void (^done)(NSError *)) { [second removeImportedImpulse:preset completion:done]; }];
  XCTAssertNil(failure);
  NSDictionary *removed = [LukMusicIosEffectsAcceptance processStereo:pcmData(noise(512))
      sampleRate:48000 settings:impulseSettings(preset) options:@{}];
  XCTAssertNotNil(removed[@"error"], @"最后owner删除后注册表必须释放，重复导入不能泄漏引用");
  for (LukMusicIosEffectsSession *session in @[first, second]) {
    failure = [self control:^(void (^done)(NSError *)) { [session importImpulse:preset path:source.path completion:done]; }];
    XCTAssertNil(failure);
  }
  [first dispose];
  failure = [self control:^(void (^done)(NSError *)) {
    [second applyImpulse:impulseSettings(preset)[@"impulse"] requestId:4 completion:done];
  }];
  XCTAssertNil(failure, @"释放一个session不应清除另一个owner");
  [second dispose];
  LukMusicIosEffectsSession *barrier = [self session];
  failure = [self control:^(void (^done)(NSError *)) {
    [barrier applyImpulse:@{@"enabled": @NO, @"presetId": @0} requestId:5 completion:done];
  }];
  XCTAssertNil(failure);
  failure = [self control:^(void (^done)(NSError *)) {
    [barrier applyImpulse:@{@"enabled": @YES} requestId:6 completion:done];
  }];
  XCTAssertNil(failure);
  XCTAssertEqualObjects([barrier readImpulse][@"presetId"], @0);
  XCTAssertEqualObjects([barrier readImpulse][@"requestId"], @6);
  XCTAssertEqualObjects([barrier readImpulse][@"processedFrames"], @0);
  for (id invalidPreset in @[NSNull.null, @"35", @1.5]) {
    failure = [self control:^(void (^done)(NSError *)) {
      [barrier applyImpulse:@{@"enabled": @YES, @"presetId": invalidPreset} requestId:7 completion:done];
    }];
    XCTAssertEqual(failure.code, 16);
    XCTAssertEqualObjects([barrier readImpulse][@"requestId"], @6);
  }
  removed = [LukMusicIosEffectsAcceptance processStereo:pcmData(noise(512))
      sampleRate:48000 settings:impulseSettings(preset) options:@{}];
  XCTAssertNotNil(removed[@"error"], @"所有owner释放后不能遗留注册内核");
  XCTAssertEqualObjects([first readImpulse][@"processedFrames"], @0);
  XCTAssertEqualObjects([first readImpulse][@"error"], @"session_disposed");
}

- (void)testConcurrentControlRequestsComposeAndSupersededRequestCannotWin {
  LukMusicIosEffectsSession *session = [self session];
  __block NSUInteger completed = 0;
  NSMutableArray *failures = [NSMutableArray array];
  void (^record)(NSError *) = ^(NSError *error) { if (error) [failures addObject:error]; ++completed; };
  [session applyEqualizer:eqSettings(1, 6)[@"equalizer"] requestId:11 completion:record];
  [session applySpatial:@{@"enabled": @YES, @"strength": @0.7, @"azimuth": @45, @"elevation": @0}
      requestId:12 completion:record];
  [session applyImpulse:impulseSettings(109)[@"impulse"] requestId:13 completion:record];
  NSError *failure = [self control:^(void (^done)(NSError *)) {
    [session applyEqualizer:eqSettings(1, -6)[@"equalizer"] requestId:14 completion:done];
  }];
  XCTAssertNil(failure);
  XCTAssertEqual(completed, 3u);
  XCTAssertEqual(failures.count, 1u);
  XCTAssertEqual([(NSError *)failures.firstObject code], 15);
  XCTAssertEqualObjects([session readEqualizer][@"requestId"], @14);
  XCTAssertEqualObjects([session readSpatial][@"requestId"], @12);
  XCTAssertEqualObjects([session readImpulse][@"requestId"], @13);
  for (NSDictionary *report in @[[session readEqualizer], [session readSpatial], [session readImpulse]]) {
    XCTAssertEqualObjects(report[@"needsPCM"], @YES);
    XCTAssertEqualObjects(report[@"processedFrames"], @0);
    XCTAssertNil(report[@"error"]);
  }
}
@end
