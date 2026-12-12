#import <AVFoundation/AVFoundation.h>
#import <Flutter/Flutter.h>

NS_ASSUME_NONNULL_BEGIN

/// 每个 Flutter 引擎拥有独立注册表，每个原生播放器拥有独立世代。
@interface LukMusicJustAudioRegistry : NSObject
- (instancetype)initWithMessenger:(NSObject<FlutterBinaryMessenger> *)messenger;
- (void)dispose;
@end

@interface LukMusicJustAudioAdapter : NSObject
+ (instancetype)adapterForMessenger:(NSObject<FlutterBinaryMessenger> *)messenger
                           playerId:(NSString *)playerId;
- (BOOL)isRegistered;
- (void)bindPlayer:(AVPlayer *)player intendedRate:(float (^)(void))intendedRate;
- (BOOL)deferPlaybackDuringSeekWithCallerResume:(BOOL)callerWillResume;
- (void)prepareItems:(NSArray<AVPlayerItem *> *)items completion:(void (^)(void))completion;
- (void)retireItem:(AVPlayerItem *)item;
- (void)setCurrentItem:(nullable AVPlayerItem *)item;
- (void)invalidate;
@end

/// 封装真正的 AVPlayerItem seek，覆盖初始定位、clip、loop 和普通拖动。
FOUNDATION_EXPORT void LukMusicSeekItem(AVPlayerItem *item, CMTime time,
                                       void (^ _Nullable completion)(BOOL));

FOUNDATION_EXPORT void LukMusicRewindEndedItem(AVPlayerItem *item, void (^rewind)(void));

NS_ASSUME_NONNULL_END
