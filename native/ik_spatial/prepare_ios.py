#!/usr/bin/env python3
"""向固定 0.9.46 隔离副本接入 iOS PCM 音效；绝不修改全局 Pub 缓存。"""

import argparse
import hashlib
from pathlib import Path
import re
import shutil


def replace_once(text: str, before: str, after: str) -> str:
    if text.count(before) != 1:
        raise ValueError(f"just_audio 接缝变化：{before[:90]!r}")
    return text.replace(before, after, 1)


def captured_ivars(text: str) -> str:
    return re.sub(r"(?<![A-Za-z0-9>])(_[A-Za-z][A-Za-z0-9_]*)", r"self->\1", text)


QUEUE_ADAPTER = r'''
- (void)lukMusicApplyPlaybackRate:(float)rate callerWillResume:(BOOL)callerWillResume {
#if TARGET_OS_IOS
    if ([_lukMusicEffects deferPlaybackDuringSeekWithCallerResume:callerWillResume]) return;
#endif
    _player.rate = rate;
}

- (void)lukMusicCancelEnqueue {
#if TARGET_OS_IOS
    ++_lukMusicQueueEpoch;
    _lukMusicQueuePending = NO;
    NSArray *callbacks = [_lukMusicQueueCompletions copy];
    [_lukMusicQueueCompletions removeAllObjects];
    for (void (^callback)(BOOL) in callbacks) callback(NO);
#endif
}

- (void)enqueueFrom:(int)index {
    [self lukMusicEnqueueFrom:index completion:nil];
}

- (void)lukMusicAfterEnqueue:(FlutterResult)result {
#if TARGET_OS_IOS
    if (_lukMusicQueuePending && [_lukMusicEffects isRegistered]) {
        [_lukMusicQueueCompletions addObject:[^(BOOL finished) {
            result(finished ? @{} : [FlutterError errorWithCode:@"abort" message:@"队列请求已被替换" details:nil]);
        } copy]];
        return;
    }
#endif
    result(@{});
}

- (void)lukMusicEnqueueFrom:(int)index completion:(void (^ _Nullable)(BOOL))completion {
#if TARGET_OS_IOS
    if ([_lukMusicEffects isRegistered]) {
        _index = index;
        const uint64_t epoch = ++_lukMusicQueueEpoch;
        _lukMusicQueuePending = YES;
        if (!_lukMusicQueueCompletions) _lukMusicQueueCompletions = [NSMutableArray array];
        if (completion) [_lukMusicQueueCompletions addObject:[completion copy]];
        NSMutableArray<AVPlayerItem *> *items = [NSMutableArray array];
        BOOL include = NO, enqueuedAll = YES;
        for (NSNumber *sourceIndex in _order) {
            int si = sourceIndex.intValue;
            if (si == index) include = YES;
            if (!include) continue;
            IndexedAudioSource *source = _indexedAudioSources[si];
            if (source.lazyLoading && items.count >= TREADMILL_SIZE) {
                enqueuedAll = NO;
                break;
            }
            [items addObject:source.playerItem];
            if (_loopMode == loopOne) break;
        }
        if (_order.count > 0 && (_loopMode == loopOne || (_loopMode == loopAll && enqueuedAll))) {
            int loopIndex = _loopMode == loopOne ? index : _order[0].intValue;
            IndexedAudioSource *source = _indexedAudioSources[loopIndex];
            if (!source.playerItem2) {
                [source preparePlayerItem2];
                [self addItemObservers:source.playerItem2];
            }
            [items addObject:source.playerItem2];
        }
        __weak typeof(self) weakSelf = self;
        [_lukMusicEffects prepareItems:items completion:^{
            typeof(self) self = weakSelf;
            if (!self || epoch != self->_lukMusicQueueEpoch) return;
            // 设置 loop/shuffle 可合并最新队列；load/seek 的后续动作仍只执行一次。
            NSArray *callbacks = [self->_lukMusicQueueCompletions copy];
            [self->_lukMusicQueueCompletions removeAllObjects];
            self->_lukMusicQueuePending = NO;
            [self lukMusicCommitEnqueueFrom:index];
            for (void (^callback)(BOOL) in callbacks) callback(YES);
        }];
        return;
    }
#endif
    [self lukMusicCommitEnqueueFrom:index];
    if (completion) completion(YES);
}

'''


def patch_player(text: str) -> str:
    text = replace_once(text, '#include <TargetConditionals.h>',
                        '#include <TargetConditionals.h>\n#if TARGET_OS_IOS\n'
                        '#import "lukmusic/LukMusicJustAudioAdapter.h"\n#endif')
    text = replace_once(text, '    NSString *_playerId;', '''    NSString *_playerId;
#if TARGET_OS_IOS
    LukMusicJustAudioAdapter *_lukMusicEffects;
    uint64_t _lukMusicQueueEpoch;
    uint64_t _lukMusicSeekEpoch;
    BOOL _lukMusicQueuePending;
    NSMutableArray *_lukMusicQueueCompletions;
#endif''')
    text = replace_once(text, '    _playerId = idParam;', '''    _playerId = idParam;
#if TARGET_OS_IOS
    _lukMusicEffects = [LukMusicJustAudioAdapter adapterForMessenger:[registrar messenger] playerId:idParam];
#endif''')
    text = replace_once(text, '        _player = [[AVQueuePlayer alloc] initWithItems:@[]];', '''        _player = [[AVQueuePlayer alloc] initWithItems:@[]];
#if TARGET_OS_IOS
        __weak AudioPlayer *seekOwner = self;
        [_lukMusicEffects bindPlayer:_player intendedRate:^float {
            AudioPlayer *owner = seekOwner;
            if (!owner || !owner->_playing || owner->_processingState == completed) return 0;
            // 外层显式 seek 的最终回调会读取最新速度，包括接管了前一轮内部暂持的情况。
            if (CMTIME_IS_VALID(owner->_seekPos) ||
                (owner->_lukMusicQueuePending && owner->_processingState == loading)) return 0;
            return owner->_speed;
        }];
#endif''')
    text = replace_once(text, '- (void)removeItemObservers:(AVPlayerItem *)playerItem {',
                        '- (void)removeItemObservers:(AVPlayerItem *)playerItem {\n'
                        '#if TARGET_OS_IOS\n    [_lukMusicEffects retireItem:playerItem];\n#endif')
    text = replace_once(text, '- (void)enqueueFrom:(int)index {',
                        QUEUE_ADAPTER + '- (void)lukMusicCommitEnqueueFrom:(int)index {')
    rewind = '        [endedSource seek:kCMTimeZero];'
    if text.count(rewind) != 3:
        raise ValueError('just_audio 曲终回卷入口变化')
    text = text.replace(rewind, '''#if TARGET_OS_IOS
        if (endedSource.playerItem == endedPlayerItem) {
            LukMusicRewindEndedItem(endedPlayerItem, ^{ [endedSource seek:kCMTimeZero]; });
        }
#else
        [endedSource seek:kCMTimeZero];
#endif''')
    # 队列变更的方法回包保留原承诺：await 返回后真实队列已完成，不只更新Dart模型。
    for method in ('setLoopMode', 'setShuffleMode', 'setShuffleOrder',
                   'concatenatingInsertAll', 'concatenatingRemoveRange', 'concatenatingMove'):
        start = text.index(f'}} else if ([@"{method}" isEqualToString:call.method]) {{')
        end = text.index('} else', start + 2)
        branch = text[start:end]
        branch = replace_once(branch, 'result(@{});', '[self lukMusicAfterEnqueue:result];')
        text = text[:start] + branch + text[end:]
    text = replace_once(text, '    _playing = YES;\n    _player.rate = _speed;', '''    _playing = YES;
#if TARGET_OS_IOS
    if (!(_lukMusicQueuePending && _processingState == loading))
#endif
        [self lukMusicApplyPlaybackRate:_speed callerWillResume:CMTIME_IS_VALID(_seekPos)];''')
    text = replace_once(text, '    if (_playing && _player) {', '''    if (_playing && _player
#if TARGET_OS_IOS
        && !(_lukMusicQueuePending && _processingState == loading)
#endif
    ) {''')
    text = replace_once(text, '        _player.rate = speed;',
                        '        [self lukMusicApplyPlaybackRate:speed callerWillResume:CMTIME_IS_VALID(_seekPos)];')
    # 新 load 淘汰旧 prepare 与旧 seek 的 continuation；原 abortExistingConnection 负责回复旧 load。
    start = text.index('- (void)load:')
    end = text.index('\n- (void)updateOrder', start)
    load = text[start:end]
    load = replace_once(load, '        _player.rate = _speed;',
                        '        [self lukMusicApplyPlaybackRate:_speed callerWillResume:NO];')
    signature = load.splitlines()[0]
    load = replace_once(load, signature, signature + '''
    [self lukMusicCancelEnqueue];
#if TARGET_OS_IOS
    ++_lukMusicSeekEpoch;
    if ([_lukMusicEffects isRegistered]) _seekPos = kCMTimeInvalid;
#endif''')
    marker = '    [self enqueueFrom:_index];'
    offset = load.index(marker)
    tail = load[offset + len(marker):]
    if not tail.endswith('\n}\n'):
        raise ValueError('load 方法结束接缝变化')
    tail = tail[:-3]
    load = load[:offset] + '''    [self lukMusicEnqueueFrom:_index completion:^(BOOL enqueued) {
        if (!enqueued) return;''' + captured_ivars(tail) + '\n    }];\n}\n'
    text = text[:start] + load + text[end:]

    # concat 插入后的 attach 也必须在准备完成后发生，维持 initial clip 的顺序。
    start = text.index('- (void)concatenatingInsertAll:')
    end = text.index('\n// Untested', start)
    insert = text[start:end]
    offset = insert.index(marker)
    tail = insert[offset + len(marker):]
    if not tail.endswith('\n}\n'):
        raise ValueError('concat 方法结束接缝变化')
    insert = insert[:offset] + '''    [self lukMusicEnqueueFrom:_index completion:^(BOOL enqueued) {
        if (!enqueued) return;''' + captured_ivars(tail[:-3]) + '\n    }];\n}\n'
    text = text[:start] + insert + text[end:]

    # 跨 index seek 的后半段依赖新 currentItem，不能在异步准备时先行执行。
    start = text.index('- (void)seek:(CMTime)position index:')
    end = text.index('\n- (void)dispose:', start)
    seek = text[start:end]
    # 完成回调及无需第二次 seek 的跨曲恢复都可能遇到同一 item 尚未完成的 clip 起点定位。
    seek, restores = re.subn(r'(?m)^([ \t]*)(?:self->)?_player\.rate = ((?:self->)?_speed);$',
                             r'\1[self lukMusicApplyPlaybackRate:\2 callerWillResume:NO];', seek)
    if restores != 5:
        raise ValueError('just_audio 五处定位后的速度恢复接缝变化')
    signature = seek.splitlines()[0]
    seek = replace_once(seek, signature, signature + '''
#if TARGET_OS_IOS
    const uint64_t lukMusicSeekGeneration = [_lukMusicEffects isRegistered] ? ++_lukMusicSeekEpoch : 0;
#endif''')
    guard = '''
#if TARGET_OS_IOS
                    if (lukMusicSeekGeneration && lukMusicSeekGeneration != self->_lukMusicSeekEpoch) {
                        if (completionHandler) completionHandler(NO);
                        return;
                    }
#endif'''
    for actual_seek in ('[source seek:position completionHandler:^(BOOL finished) {',
                        '[_indexedAudioSources[_index] seek:position completionHandler:^(BOOL finished) {'):
        seek = replace_once(seek, actual_seek, actual_seek + guard)
    marker = '            [self enqueueFrom:index];'
    offset = seek.index(marker)
    tail_end = seek.index('        }\n    } else {\n        // Seek within an item', offset)
    tail = seek[offset + len(marker):tail_end]
    seek = seek[:offset] + '''            [self lukMusicCancelEnqueue];
            [self lukMusicEnqueueFrom:index completion:^(BOOL enqueued) {
                if (!enqueued) { if (completionHandler) completionHandler(NO); return; }''' + guard + captured_ivars(tail) + \
        '            }];\n' + seek[tail_end:]
    text = text[:start] + seek + text[end:]
    # 单独更新 nil current；不依赖 just_audio 原先仅处理非 nil 的分支。
    text = replace_once(text, '                       context:(void *)context {', '''                       context:(void *)context {
#if TARGET_OS_IOS
    if ([keyPath isEqualToString:@"currentItem"] && object == _player) {
        [_lukMusicEffects setCurrentItem:_player.currentItem];
    }
#endif''')
    text = replace_once(text, '- (void)dispose:(BOOL)calledFromDealloc {', '''- (void)dispose:(BOOL)calledFromDealloc {
    [self lukMusicCancelEnqueue];
#if TARGET_OS_IOS
    ++_lukMusicSeekEpoch;
    [_lukMusicEffects invalidate];
#endif''')
    return text


def patch(package: Path) -> None:
    package = package.resolve()
    if '.ik-packages' not in package.parts or package.name != 'just_audio':
        raise ValueError('只允许修改 .ik-packages 中名为 just_audio 的隔离副本')
    if not re.search(r'^version: 0\.9\.46\s*$', (package / 'pubspec.yaml').read_text(encoding='utf-8'), re.M):
        raise ValueError('只支持已验收的 just_audio 0.9.46')
    root = Path(__file__).resolve().parent
    for filename in ('LukMusicJustAudioAdapter.h', 'LukMusicJustAudioAdapter.mm',
                     'LukMusicIosEffectsSession.h', 'LukMusicIosEffectsSession.mm',
                     'LukMusicIosEffectsAcceptance.h'):
        if not (root / 'ios' / filename).is_file():
            raise ValueError(f'原生音效源文件缺失：{filename}')
    native = package / 'darwin/just_audio/Sources/just_audio'
    player = native / 'AudioPlayer.m'
    text = player.read_text(encoding='utf-8')
    if 'lukMusicCommitEnqueueFrom' in text:
        raise ValueError('隔离副本已注入，必须从固定缓存重新复制后构建')
    changes = {player: patch_player(text)}
    plugin = native / 'JustAudioPlugin.m'
    text = plugin.read_text(encoding='utf-8')
    text = replace_once(text, '#include <TargetConditionals.h>',
                        '#include <TargetConditionals.h>\n#if TARGET_OS_IOS\n'
                        '#import "lukmusic/LukMusicJustAudioAdapter.h"\n#endif')
    text = replace_once(text, '    NSObject<FlutterPluginRegistrar>* _registrar;', '''    NSObject<FlutterPluginRegistrar>* _registrar;
#if TARGET_OS_IOS
    LukMusicJustAudioRegistry *_lukMusicRegistry;
#endif''')
    text = replace_once(text, '    _players = [[NSMutableDictionary alloc] init];', '''    _players = [[NSMutableDictionary alloc] init];
#if TARGET_OS_IOS
    _lukMusicRegistry = [[LukMusicJustAudioRegistry alloc] initWithMessenger:[registrar messenger]];
#endif''')
    text = replace_once(text, '- (void)dealloc {', '''- (void)dealloc {
#if TARGET_OS_IOS
    [_lukMusicRegistry dispose];
#endif''')
    changes[plugin] = text
    for filename, seeks in {
        'UriAudioSource.m': [('_playerItem', 'position', 'completionHandler')],
        'ClippingAudioSource.m': [('_audioSource.playerItem', 'absPosition', 'completionHandler'), ('item', '_start', 'nil')],
    }.items():
        path = native / filename
        text = path.read_text(encoding='utf-8')
        text = replace_once(text, '#import <AVFoundation/AVFoundation.h>',
                            '#import <AVFoundation/AVFoundation.h>\n#include <TargetConditionals.h>\n'
                            '#if TARGET_OS_IOS\n#import "lukmusic/LukMusicJustAudioAdapter.h"\n#endif')
        for item, time, callback in seeks:
            before = f'[{item} seekToTime:{time} toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero completionHandler:{callback}];'
            text = replace_once(text, before,
                                f'\n#if TARGET_OS_IOS\n        LukMusicSeekItem({item}, {time}, {callback});\n'
                                f'#else\n        {before}\n#endif')
        changes[path] = text
    dart = package / 'lib/just_audio.dart'
    text = dart.read_text(encoding='utf-8')
    changes[dart] = replace_once(text, 'class AudioPlayer {', '''class AudioPlayer {
  /// 隔离 iOS 音效插件的显式归属，普通 just_audio 保持原状。
  String get lukMusicPlayerId => _id;''')
    podspec = package / 'darwin/just_audio.podspec'
    text = podspec.read_text(encoding='utf-8')
    changes[podspec] = replace_once(text, "  s.ios.dependency 'Flutter'", '''  s.ios.source_files = 'just_audio/Sources/just_audio/lukmusic/**/*.{mm,c,cpp}'
  s.ios.frameworks = 'AVFoundation', 'MediaToolbox', 'Accelerate'
  s.ios.libraries = 'c++'
  s.ios.pod_target_xcconfig = { 'CLANG_CXX_LANGUAGE_STANDARD' => 'c++17', 'CLANG_CXX_LIBRARY' => 'libc++', 'GCC_PREPROCESSOR_DEFINITIONS' => '$(inherited) FFTCONVOLVER_DONT_USE_SSE=1' }
  s.ios.dependency 'Flutter' ''').replace("  s.ios.dependency 'Flutter' \n", "  s.ios.dependency 'Flutter'\n")
    # 所有接缝检查成功后才写入，避免半修改影响之后的诊断。
    for path, content in changes.items():
        path.write_text(content, encoding='utf-8')
    output = native / 'lukmusic'
    output.mkdir(parents=True, exist_ok=True)
    for filename in ('LukMusicJustAudioAdapter.h', 'LukMusicJustAudioAdapter.mm',
                     'LukMusicIosEffectsSession.h', 'LukMusicIosEffectsSession.mm',
                     'LukMusicIosEffectsAcceptance.h'):
        shutil.copy2(root / 'ios' / filename, output / filename)
    spatial = output / 'ik_spatial'
    spatial.mkdir(exist_ok=True)
    for filename in ('ik_spatial.c', 'ik_spatial.h', 'ik_hrtf_data.h'):
        shutil.copy2(root / filename, spatial / filename)
    impulse = output / 'ik_impulse'
    impulse.mkdir(exist_ok=True)
    for filename in ('ik_impulse.cpp', 'ik_impulse.h', 'ik_impulse_import.cpp',
                     'ik_impulse_import.h', 'ik_clear_data.h', 'ik_preset_data.h'):
        shutil.copy2(root.parent / 'ik_impulse' / filename, impulse / filename)
    shutil.copytree(root.parent / 'ik_impulse/fftconvolver', impulse / 'fftconvolver', dirs_exist_ok=True)
    shutil.copy2(root / 'data/MIT-KEMAR-LICENSE', package / 'MIT-KEMAR-LICENSE')
    shutil.copy2(root.parent / 'ik_impulse/NOTICE.md', package / 'Clear-impulse-NOTICE.md')
    shutil.copy2(root.parent / 'ik_impulse/fftconvolver/COPYING.txt', package / 'FFTConvolver-LICENSE')
    # 此补丁通过 podspec 编译，避免 Flutter 默认 SPM 绕过平台限定和 C++ 参数。
    manifest = package / 'darwin/just_audio/Package.swift'
    if manifest.exists():
        manifest.unlink()
    print('已注入固定 just_audio 0.9.46 iOS 音效桥接；真实音频门通过前不启用产品开关。')
    for path in changes:
        print(path.relative_to(package), hashlib.sha256(path.read_bytes()).hexdigest())


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--package-dir', type=Path, required=True)
    patch(parser.parse_args().package_dir)
