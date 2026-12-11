#import <Foundation/Foundation.h>
#if defined(LUKMUSIC_EFFECTS_ACCEPTANCE) && LUKMUSIC_EFFECTS_ACCEPTANCE
#import "LukMusicIosEffectsSession.h"
#endif

NS_ASSUME_NONNULL_BEGIN

#if defined(LUKMUSIC_EFFECTS_ACCEPTANCE) && LUKMUSIC_EFFECTS_ACCEPTANCE
@interface LukMusicIosEffectsSession (SeekTraceAcceptance)
- (void)enableAcceptanceSeekTrace;
- (void)recordAcceptanceSeek:(AVPlayerItem *)item epoch:(uint64_t)epoch target:(CMTime)target
                    finished:(nullable NSNumber *)finished hostTime:(uint64_t)ticks;
- (NSDictionary *)acceptanceSeekTraceForItem:(AVPlayerItem *)item;
@end

/// 仅独立 Apple 验收构建编译，不对生产插件暴露。
@interface LukMusicIosEffectsAcceptance : NSObject
/// PCM 是完整的本机 Float32 双声道交错数据，不截断、不抽样。
/// settings 可包含 equalizer、spatial、impulse，内部字段与 Session 完全一致。
/// options: chunkFrames 为循环使用的分块帧数；resetAtFrame、transitionAtFrame
/// 指定精确帧边界；nextSettings 为切换后的完整配置。
/// smoothStart 默认 NO（便于频响比较）；smoothReset 默认 YES（生产行为）。
/// 返回 output NSData、processedFrames、mediaFrames、delayMicroseconds、
/// transitioning、resetEpoch；错误返回 error 且不返回部分输出。
+ (NSDictionary<NSString *, id> *)processStereo:(NSData *)pcm
                                    sampleRate:(NSInteger)sampleRate
                                      settings:(NSDictionary<NSString *, id> *)settings
                                       options:(NSDictionary<NSString *, id> *)options;
@end
#endif

NS_ASSUME_NONNULL_END
