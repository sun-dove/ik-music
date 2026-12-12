#import <AVFoundation/AVFoundation.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 方案 A 的独立 iOS 控制面。全部方法从主线程调用，声音由原 AVPlayer 的 tap 处理。
@interface LukMusicIosEffectsSession : NSObject
- (void)prepareItem:(AVPlayerItem *)item completion:(void (^)(NSError * _Nullable))completion;
- (void)retireItem:(AVPlayerItem *)item;
- (uint64_t)willSeekItem:(AVPlayerItem *)item;
- (uint64_t)willSeekItem:(AVPlayerItem *)item toTime:(CMTime)time;
- (void)didSeekItem:(AVPlayerItem *)item atTime:(CMTime)time epoch:(uint64_t)epoch finished:(BOOL)finished;
/// 在精确定位期间暂持当前播放项的速度。恢复时从播放控制方读取最新意图，0 表示暂停。
- (uint64_t)seekItem:(AVPlayerItem *)item toTime:(CMTime)time player:(nullable AVPlayer *)player
         intendedRate:(float (^ _Nullable)(void))intendedRate completion:(void (^ _Nullable)(BOOL))completion;
- (BOOL)deferPlaybackForPlayer:(AVPlayer *)player callerWillResume:(BOOL)callerWillResume;
- (void)setCurrentItem:(nullable AVPlayerItem *)item;
- (void)applyEqualizer:(NSDictionary<NSString *, id> *)settings requestId:(uint64_t)requestId
            completion:(void (^)(NSError * _Nullable))completion;
- (void)applySpatial:(NSDictionary<NSString *, id> *)settings requestId:(uint64_t)requestId
          completion:(void (^)(NSError * _Nullable))completion;
- (void)applyImpulse:(NSDictionary<NSString *, id> *)settings requestId:(uint64_t)requestId
          completion:(void (^)(NSError * _Nullable))completion;
- (NSDictionary<NSString *, id> *)readEqualizer;
- (NSDictionary<NSString *, id> *)readSpatial;
- (NSDictionary<NSString *, id> *)readImpulse;
- (void)importImpulse:(int)presetId path:(NSString *)path completion:(void (^)(NSError * _Nullable))completion;
- (void)removeImportedImpulse:(int)presetId completion:(void (^)(NSError * _Nullable))completion;
- (void)dispose;
@end

NS_ASSUME_NONNULL_END
