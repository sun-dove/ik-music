#import "LukMusicJustAudioAdapter.h"
#import "LukMusicIosEffectsSession.h"
#import <objc/runtime.h>

@class LukMusicJustAudioOwner;
static NSMapTable *registries;
static char adapterKey, initialSeekKey;

@interface LukMusicItemOwner : NSObject
@property(nonatomic, weak) LukMusicJustAudioAdapter *adapter;
@property(nonatomic, strong) NSMutableArray *completions;
@property(nonatomic, strong, nullable) NSError *error;
@property(nonatomic) BOOL ready;
@property(nonatomic) BOOL retired;
@property(nonatomic) BOOL rewinding;
@end
@implementation LukMusicItemOwner
@end

@interface LukMusicJustAudioOwner : NSObject
@property(nonatomic, copy) NSString *ownerId;
@property(nonatomic, copy) NSString *playerId;
@property(nonatomic, strong) LukMusicIosEffectsSession *session;
@end
@implementation LukMusicJustAudioOwner
@end

@interface LukMusicJustAudioRegistry ()
@property(nonatomic, strong) FlutterMethodChannel *channel;
@property(nonatomic, weak) NSObject<FlutterBinaryMessenger> *messenger;
@property(nonatomic, strong) NSMutableDictionary<NSString *, LukMusicJustAudioOwner *> *owners;
@property(nonatomic, strong) NSMapTable<NSString *, LukMusicJustAudioAdapter *> *adapters;
- (void)handle:(FlutterMethodCall *)call result:(FlutterResult)result;
@end

@interface LukMusicJustAudioAdapter ()
@property(nonatomic, weak) LukMusicJustAudioRegistry *registry;
@property(nonatomic, copy) NSString *playerId;
@property(nonatomic, strong) NSHashTable<AVPlayerItem *> *items;
@property(nonatomic, weak) AVPlayerItem *currentItem;
@property(nonatomic, weak) AVPlayer *player;
@property(nonatomic, copy) float (^intendedRate)(void);
@property(nonatomic) BOOL invalidated;
- (nullable LukMusicIosEffectsSession *)session;
- (NSDictionary *)report:(NSDictionary *)report;
@end

static FlutterError *LukMusicError(NSError *error) {
    return [FlutterError errorWithCode:@"ios_effects" message:error.localizedDescription
                              details:@{@"code": @(error.code), @"domain": error.domain}];
}

@implementation LukMusicJustAudioRegistry
- (instancetype)initWithMessenger:(NSObject<FlutterBinaryMessenger> *)messenger {
    if ((self = [super init])) {
        if (!registries) registries = [NSMapTable weakToWeakObjectsMapTable];
        _messenger = messenger;
        _owners = [NSMutableDictionary dictionary];
        _adapters = [NSMapTable strongToWeakObjectsMapTable];
        _channel = [FlutterMethodChannel methodChannelWithName:@"ik.music/ios.effects"
                                               binaryMessenger:messenger];
        LukMusicJustAudioRegistry *__weak weakSelf = self;
        [_channel setMethodCallHandler:^(FlutterMethodCall *call, FlutterResult result) {
            [weakSelf handle:call result:result];
        }];
        [registries setObject:self forKey:messenger];
    }
    return self;
}

- (void)handle:(FlutterMethodCall *)call result:(FlutterResult)result {
    NSAssert(NSThread.isMainThread, @"音效控制面必须在主线程");
    NSDictionary *args = [call.arguments isKindOfClass:NSDictionary.class] ? call.arguments : nil;
    NSString *ownerId = args[@"ownerId"], *playerId = args[@"playerId"];
    if (![ownerId isKindOfClass:NSString.class] || !ownerId.length ||
        ![playerId isKindOfClass:NSString.class] || !playerId.length) {
        result([FlutterError errorWithCode:@"invalid_owner" message:@"缺少播放器归属" details:nil]);
        return;
    }
    LukMusicJustAudioOwner *owner = _owners[playerId];
    if ([call.method isEqualToString:@"register"]) {
        if (owner && ![owner.ownerId isEqualToString:ownerId]) {
            result([FlutterError errorWithCode:@"owner_conflict" message:@"播放器已有其他音效会话" details:nil]);
            return;
        }
        if (!owner) {
            owner = [LukMusicJustAudioOwner new];
            owner.ownerId = ownerId;
            owner.playerId = playerId;
            owner.session = [LukMusicIosEffectsSession new];
            _owners[playerId] = owner;
        }
        result(@YES);
        return;
    }
    if (!owner || ![owner.ownerId isEqualToString:ownerId]) {
        result([FlutterError errorWithCode:@"stale_owner" message:@"音效会话已结束" details:nil]);
        return;
    }
    if ([call.method isEqualToString:@"release"]) {
        [[_adapters objectForKey:playerId] invalidate];
        [owner.session dispose];
        [_owners removeObjectForKey:playerId];
        result(nil);
    } else if ([call.method isEqualToString:@"supports"]) {
        result(@YES);
    } else if ([call.method isEqualToString:@"equalizer.read"]) {
        result([[_adapters objectForKey:playerId] report:[owner.session readEqualizer]] ?: [owner.session readEqualizer]);
    } else if ([call.method isEqualToString:@"spatial.read"]) {
        result([[_adapters objectForKey:playerId] report:[owner.session readSpatial]] ?: [owner.session readSpatial]);
    } else if ([call.method isEqualToString:@"impulse.read"]) {
        result([[_adapters objectForKey:playerId] report:[owner.session readImpulse]] ?: [owner.session readImpulse]);
    } else {
        LukMusicJustAudioRegistry *__weak weakSelf = self;
        void (^done)(NSError *) = ^(NSError *error) {
            // 旧 owner 的异步导入/图构建绝不能把成功交给新 owner。
            if (weakSelf.owners[playerId] != owner) {
                result([FlutterError errorWithCode:@"stale_owner" message:@"音效会话已结束" details:nil]);
            } else {
                result(error ? LukMusicError(error) : nil);
            }
        };
        NSDictionary *settings = args[@"settings"];
        uint64_t requestId = [args[@"requestId"] unsignedLongLongValue];
        if ([call.method isEqualToString:@"equalizer.apply"] && [settings isKindOfClass:NSDictionary.class]) {
            [owner.session applyEqualizer:settings requestId:requestId completion:done];
        } else if ([call.method isEqualToString:@"spatial.apply"] && [settings isKindOfClass:NSDictionary.class]) {
            [owner.session applySpatial:settings requestId:requestId completion:done];
        } else if ([call.method isEqualToString:@"impulse.apply"] && [settings isKindOfClass:NSDictionary.class]) {
            [owner.session applyImpulse:settings requestId:requestId completion:done];
        } else if ([call.method isEqualToString:@"impulse.import"] && [args[@"path"] isKindOfClass:NSString.class]) {
            [owner.session importImpulse:[args[@"presetId"] intValue] path:args[@"path"] completion:done];
        } else if ([call.method isEqualToString:@"impulse.remove"]) {
            [owner.session removeImportedImpulse:[args[@"presetId"] intValue] completion:done];
        } else {
            result(FlutterMethodNotImplemented);
        }
    }
}

- (void)dispose {
    [_channel setMethodCallHandler:nil];
    for (LukMusicJustAudioAdapter *adapter in _adapters.objectEnumerator.allObjects) [adapter invalidate];
    for (LukMusicJustAudioOwner *owner in _owners.allValues) [owner.session dispose];
    [_owners removeAllObjects];
    [_adapters removeAllObjects];
    if ([registries objectForKey:_messenger] == self) [registries removeObjectForKey:_messenger];
}
@end

@implementation LukMusicJustAudioAdapter
+ (instancetype)adapterForMessenger:(NSObject<FlutterBinaryMessenger> *)messenger playerId:(NSString *)playerId {
    LukMusicJustAudioAdapter *adapter = [self new];
    adapter.registry = [registries objectForKey:messenger];
    adapter.playerId = playerId;
    adapter.items = [NSHashTable weakObjectsHashTable];
    [[adapter.registry.adapters objectForKey:playerId] invalidate];
    [adapter.registry.adapters setObject:adapter forKey:playerId];
    return adapter;
}

- (LukMusicIosEffectsSession *)session {
    if (_invalidated || [_registry.adapters objectForKey:_playerId] != self) return nil;
    return _registry.owners[_playerId].session;
}

- (BOOL)isRegistered { return self.session != nil; }

- (void)bindPlayer:(AVPlayer *)player intendedRate:(float (^)(void))intendedRate {
    _player = player;
    _intendedRate = [intendedRate copy];
}

- (BOOL)deferPlaybackDuringSeekWithCallerResume:(BOOL)callerWillResume {
    return [self.session deferPlaybackForPlayer:_player callerWillResume:callerWillResume];
}

- (NSDictionary *)report:(NSDictionary *)report {
    LukMusicItemOwner *holder = _currentItem ? objc_getAssociatedObject(_currentItem, &adapterKey) : nil;
    if (!holder.error || ![report[@"needsPCM"] boolValue]) return report;
    NSMutableDictionary *result = [report mutableCopy];
    result[@"error"] = holder.error.localizedDescription;
    result[@"processedFrames"] = @0;
    return result;
}

- (void)prepareItems:(NSArray<AVPlayerItem *> *)items completion:(void (^)(void))completion {
    LukMusicIosEffectsSession *session = self.session;
    if (!session || items.count == 0) { completion(); return; }
    dispatch_group_t group = dispatch_group_create();
    for (AVPlayerItem *item in items) {
        LukMusicItemOwner *holder = objc_getAssociatedObject(item, &adapterKey);
        if (holder.adapter && holder.adapter != self) [holder.adapter retireItem:item];
        if (holder.adapter == self) {
            if (holder.ready) continue;
            dispatch_group_enter(group);
            [holder.completions addObject:[^{ dispatch_group_leave(group); } copy]];
            continue;
        }
        holder = [LukMusicItemOwner new];
        holder.adapter = self;
        holder.completions = [NSMutableArray array];
        objc_setAssociatedObject(item, &adapterKey, holder, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [_items addObject:item];
        dispatch_group_enter(group);
        [holder.completions addObject:[^{ dispatch_group_leave(group); } copy]];
        [session prepareItem:item completion:^(NSError *error) {
            holder.ready = YES;
            holder.error = error;
            if (self.session == session && !holder.retired &&
                objc_getAssociatedObject(item, &adapterKey) == holder) {
                NSValue *initialSeek = objc_getAssociatedObject(item, &initialSeekKey);
                objc_setAssociatedObject(item, &initialSeekKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                // 未入队 item 的完成回调可以延后；先注册目标 epoch，再允许入队。
                if (initialSeek && !error) LukMusicSeekItem(item, initialSeek.CMTimeValue, nil);
            }
            NSArray *callbacks = [holder.completions copy];
            [holder.completions removeAllObjects];
            for (void (^callback)(void) in callbacks) callback();
        }];
    }
    dispatch_group_notify(group, dispatch_get_main_queue(), completion);
}

- (void)retireItem:(AVPlayerItem *)item {
    LukMusicItemOwner *holder = objc_getAssociatedObject(item, &adapterKey);
    if (holder.adapter != self) return;
    holder.retired = YES;
    [self.session retireItem:item];
    [_items removeObject:item];
    objc_setAssociatedObject(item, &adapterKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (_currentItem == item) [self setCurrentItem:nil];
}

- (void)setCurrentItem:(AVPlayerItem *)item {
    _currentItem = item;
    [self.session setCurrentItem:item];
}

- (void)invalidate {
    if (_invalidated) return;
    for (AVPlayerItem *item in _items.allObjects) [self retireItem:item];
    [self.session setCurrentItem:nil];
    _invalidated = YES;
    if ([_registry.adapters objectForKey:_playerId] == self) [_registry.adapters removeObjectForKey:_playerId];
}
@end

void LukMusicRewindEndedItem(AVPlayerItem *item, void (^rewind)(void)) {
    LukMusicItemOwner *holder = objc_getAssociatedObject(item, &adapterKey);
    const BOOL previous = holder.rewinding;
    holder.rewinding = YES;
    @try {
        rewind();
    } @finally {
        holder.rewinding = previous;
    }
}

void LukMusicSeekItem(AVPlayerItem *item, CMTime time, void (^completion)(BOOL)) {
    LukMusicItemOwner *holder = objc_getAssociatedObject(item, &adapterKey);
    LukMusicJustAudioAdapter *adapter = holder.adapter;
    LukMusicIosEffectsSession *session = adapter.session;
    if (!session) {
        // 新 clip 的 loop item 会在 addItemObservers 之前设置起点；准备 tap 后重放这一 seek。
        objc_setAssociatedObject(item, &initialSeekKey, [NSValue valueWithCMTime:time], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [item seekToTime:time toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero completionHandler:completion];
        return;
    }
    if (holder.rewinding) {
        [session seekItem:item toTime:time player:nil intendedRate:nil completion:completion];
        return;
    }
    [session seekItem:item toTime:time player:adapter.player intendedRate:adapter.intendedRate completion:completion];
}
