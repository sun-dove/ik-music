#import <AVFoundation/AVFoundation.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// iOS PCM 可行性门。只有真实 AVPlayer 回调才增加帧数。
/// 目前不向 Flutter 声明 EQ、空间或卷积能力。
@interface LukMusicPcmTap : NSObject

/// 首门使用非单位增益验证 PCM 确实被改写；默认保持原样。
@property(nonatomic) float probeGain;
/// 仅用于首门对照；缺省仍为 PostEffects，不改变正式播放器。
@property(nonatomic) BOOL probePreEffects;
/// 仅内容对齐验收开启；固定容量采样，回调内不分配或输出日志。
@property(nonatomic) BOOL probeContentCapture;

- (void)attachToItem:(AVPlayerItem *)item
          completion:(void (^)(NSError * _Nullable error))completion
    NS_SWIFT_NAME(attach(to:completion:));
- (void)detach;
/// 必须在 seek 完成后提交；只由随后实际处理新时间范围 PCM 的回调确认。
- (uint64_t)requestHistoryResetAfterSeekToTime:(CMTime)time
    NS_SWIFT_NAME(requestHistoryReset(afterSeekTo:));
- (NSDictionary<NSString *, NSNumber *> *)snapshot;
/// 正式首门诊断：固定容量原子记录；回调内不分配、不输出日志。
- (NSArray<NSDictionary<NSString *, NSNumber *> *> *)traceSnapshot;
/// 主线程提取固定窗口的原始 Float32 位模式；只供正式原生验收附件。
- (NSArray<NSDictionary<NSString *, id> *> *)contentSnapshot;
- (void)markProbeEvent:(NSInteger)event atTime:(CMTime)time
    NS_SWIFT_NAME(markProbeEvent(_:at:));

@end

NS_ASSUME_NONNULL_END
