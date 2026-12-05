import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart' show ProcessingState;
import 'package:mconnect/video_app/multi_source/balanced_source_planner.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/player/data/media_kit_windows_audio_controller.dart';
import 'package:mconnect/features/player/data/playback_keep_alive_service.dart';
import 'package:mconnect/features/player/data/playback_notification_service.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/platform/qq/qq_platform.dart';
import 'package:mconnect/video_app/ik/ik_user_gain.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/multi_source/source_collection.dart';
import 'package:mconnect/video_app/multi_source/source_coordinator.dart';
import 'package:mconnect/video_app/multi_source/multi_source_player.dart';
import 'package:mconnect/video_app/video_preferences.dart';

const song = Song(
  id: 'mid',
  platform: PlatformType.qq,
  name: '测试歌曲',
  artists: [],
);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final scenario in [
    '慢回执后两个正位置',
    '回执未到但位置持续推进',
    '只有播放标志和正时长',
    '单次拖动和重复位置',
    '审阅：拖动在途的旧位置',
    '审阅：离线媒体的原生状态',
    '审阅：首轮期满后的稳定续播',
    '原生显式错误',
    '暂停后迟到回执',
    '暂停后迟到错误',
    '剩余预算不足一秒',
    'Windows 旧调用',
    'Android 不启用',
  ]) {
    test('Windows 慢回执确认：$scenario', () async {
      PlatformUtils.setDebugOverride(
        scenario == 'Android 不启用' ? AppPlatform.android : AppPlatform.windows,
      );
      addTearDown(() => PlatformUtils.setDebugOverride(null));
      final audio = _AckNative();
      var rebuilds = 0;
      var offline = false;
      final sources = <String>[];
      final player = MultiSourceVideoPlayerNotifier(
        settings: SourceSettings(VideoPreferences(_Box()))
          ..value = const SourceCollection(autoSwitch: true),
        router: PreparedSourceRouter(
          platformResolver: (_) => QqPlatform(),
          fixedQuality: (_) => AudioLevel.low,
        ),
        quickSourceRecovery: true,
        preservePlaybackOnSettingsChange: true,
        quickLoadTimeout: const Duration(seconds: 2),
        quickBudget: scenario == '剩余预算不足一秒'
            ? const Duration(milliseconds: 450)
            : const Duration(seconds: 8),
        resolve: (_, candidate, _) async {
          sources.add(candidate.key);
          return ResolvedSource(candidate, Uri.https('example.org', '/public'));
        },
        audioController: audio,
        isOfflineModeEnabled: () => offline,
        offlineFilePathResolver: (_) async => Directory.systemTemp.uri
            .resolve('ordinary-fixture.mp3')
            .toFilePath(),
        audioControllerFactory: () {
          rebuilds++;
          return _AckNative();
        },
        notificationController: const NoopPlaybackNotificationController(),
        keepAliveController: const NoopPlaybackKeepAliveController(),
      );
      if (scenario != 'Windows 旧调用') {
        player.router.enableWindowsProgressConfirmedPlay();
      }
      try {
        await player.playSong(song);
        expect(audio.started, isTrue);
        if (scenario == '审阅：离线媒体的原生状态' || scenario == '审阅：首轮期满后的稳定续播') {
          audio.ack.complete();
          await Future<void>.delayed(Duration.zero);
          if (scenario == '审阅：离线媒体的原生状态') {
            offline = true;
            await player.playSong(
              const Song(
                id: 'cached',
                platform: PlatformType.qq,
                name: '缓存',
                artists: [],
              ),
            );
            expect(player.router.guarded, isFalse);
            await Future<void>.delayed(Duration.zero);
            await player.pause();
            expect(player.state.isPlaying, isFalse);
            audio.emitPlaying(true);
            await Future<void>.delayed(Duration.zero);
          } else {
            await player.pause();
            player.router.timeLeft = () => Duration.zero;
            await player.togglePlay();
            await Future<void>.delayed(const Duration(milliseconds: 30));
            expect(audio.playCount, 2);
          }
          expect(player.state.isPlaying, isTrue);
          expect(player.state.error, isNull);
          expect(sources, hasLength(1));
          return;
        }
        if (scenario == '原生显式错误') {
          audio.ack.completeError(StateError('原生命令拒绝'));
          await Future<void>.delayed(const Duration(milliseconds: 30));
          expect(player.state.error, isNotNull);
          return;
        }
        if (scenario == '剩余预算不足一秒') {
          await Future<void>.delayed(const Duration(milliseconds: 600));
          expect(player.state.error, isNotNull);
          return;
        }
        if (scenario.startsWith('暂停后')) {
          await player.pause();
          if (scenario.endsWith('错误')) {
            audio.ack.completeError(TimeoutException('迟到'));
          } else {
            audio.ack.complete();
          }
          await Future<void>.delayed(const Duration(milliseconds: 80));
          expect(player.state.isPlaying, isFalse);
          expect(player.state.error, isNull);
          expect(rebuilds, 0);
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 1150));
        if (scenario == 'Windows 旧调用' || scenario == 'Android 不启用') {
          expect(player.state.error, isNotNull);
          return;
        }
        expect(player.state.error, isNull, reason: '不能用一秒回执否定仍可起播的本次请求');
        if (scenario != '回执未到但位置持续推进') audio.ack.complete();
        await Future<void>.delayed(Duration.zero);
        if (scenario == '慢回执后两个正位置' || scenario == '回执未到但位置持续推进') {
          audio.tick(const Duration(milliseconds: 300));
          await Future<void>.delayed(Duration.zero);
          audio.tick(const Duration(milliseconds: 1240));
          await Future<void>.delayed(const Duration(milliseconds: 1050));
          expect(player.state.error, isNull);
          expect(player.state.isPlaying, isTrue);
          expect(player.state.position.inMilliseconds, 1240);
          expect(rebuilds, 0);
          expect(sources, hasLength(1));
        } else {
          if (scenario == '单次拖动和重复位置') {
            audio.tick(const Duration(milliseconds: 120));
            await Future<void>.delayed(Duration.zero);
            await player.seek(const Duration(seconds: 42));
            audio.tick(const Duration(seconds: 42));
          }
          if (scenario == '审阅：拖动在途的旧位置') {
            audio.tick(const Duration(milliseconds: 100));
            await Future<void>.delayed(Duration.zero);
            audio.seekAck = Completer<void>();
            final seek = player.seek(const Duration(seconds: 42));
            await Future<void>.delayed(Duration.zero);
            audio.tick(const Duration(milliseconds: 200));
            await Future<void>.delayed(Duration.zero);
            audio.seekAck!.complete();
            await seek;
            audio.tick(const Duration(seconds: 42));
          }
          await Future<void>.delayed(const Duration(milliseconds: 1050));
          expect(player.state.error, isNotNull);
          expect(player.state.isPlaying, isFalse);
        }
      } finally {
        player.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });
  }
  for (final scenario in [
    '超时触发',
    '官方拒绝后续试',
    '立即拒绝仍走备用',
    '备用本身成功',
    '原设置未启用',
    '关闭自动切换',
    '固定音质',
    '官方优先',
  ]) {
    test('官方标准保底：$scenario', () async {
      final settings = _quickSourceSettings();
      settings.value = settings.value
          .upsert(
            LxSourceConfig(
              name: 'B',
              version: '1',
              origin: Uri.parse('https://example.com/B.js'),
              script: 'fixture',
              sha256: 'B',
              sources: const {
                'tx': ['flac', '320k', '128k'],
              },
              enabled: true,
            ),
          )
          .copyWith(
            autoSwitch: scenario != '关闭自动切换',
            sourceFirst: scenario != '官方优先',
            highestQuality: false,
          );
      final audio = _ProgressAudio();
      final calls = <String>[];
      SourcePlaybackView? latest;
      final player = MultiSourceVideoPlayerNotifier(
        settings: settings,
        smartBalancedEnabled: () => scenario != '固定音质',
        balancedPlanner: BalancedSourcePlanner(rotateColdSources: true),
        router: PreparedSourceRouter(
          platformResolver: (_) => QqPlatform(),
          fixedQuality: (_) => AudioLevel.high,
        ),
        quickSourceRecovery: true,
        onProgress: (view) => latest = view,
        resolve: (_, candidate, _) async {
          calls.add(
            '${candidate.official ? '官方' : candidate.name}:${candidate.quality.name}',
          );
          if (!candidate.official &&
              calls.length == 1 &&
              scenario != '备用本身成功') {
            if (scenario == '立即拒绝仍走备用') {
              throw const SourceFailure('quality', '该档不可用');
            }
            throw TimeoutException('备用解析超时');
          }
          if (scenario == '官方拒绝后续试' && candidate.official) {
            throw const SourceFailure('unavailable', '官方标准不可用');
          }
          return ResolvedSource(candidate, Uri.parse('https://example.com/ok'));
        },
        audioController: audio,
        audioControllerFactory: () => audio,
        notificationController: const NoopPlaybackNotificationController(),
        keepAliveController: const NoopPlaybackKeepAliveController(),
      );
      if (scenario != '原设置未启用') player.enableOfficialStandardOnTimeout();
      addTearDown(player.dispose);
      await player.playSong(song);
      expect(calls, switch (scenario) {
        '超时触发' => ['A:lossless', '官方:low'],
        '官方拒绝后续试' => ['A:lossless', '官方:low', 'B:high'],
        '备用本身成功' => ['A:lossless'],
        '关闭自动切换' => ['A:lossless', 'A:high'],
        '固定音质' => ['A:high', 'B:high'],
        '官方优先' => ['官方:lossless'],
        _ => ['A:lossless', 'B:high'],
      });
      expect(player.state.error, isNull);
      expect(audio.playCalls, 1);
      if (scenario == '官方拒绝后续试') {
        expect(latest?.details, contains('QQ音乐 · 标准：官方标准不可用'));
        expect(latest?.busy, isFalse);
        expect(latest?.canContinue, isFalse);
      }
      for (final value in [1, 2]) {
        audio.tick(Duration(seconds: value));
        await Future<void>.delayed(Duration.zero);
        expect(player.state.position, Duration(seconds: value));
      }
    });
  }
  for (final playable in [
    AudioLevel.lossless,
    AudioLevel.high,
    AudioLevel.low,
  ]) {
    test('智能均衡首听：尽早试到${playable.name}，真实起播后不再追高', () async {
      final audio = _ProgressAudio();
      final calls = <String>[];
      final player = MultiSourceVideoPlayerNotifier(
        settings: _quickSourceSettings(),
        smartBalancedEnabled: () => true,
        balancedPlanner: BalancedSourcePlanner(),
        router: PreparedSourceRouter(
          platformResolver: (_) => QqPlatform(),
          fixedQuality: (_) => AudioLevel.low,
        ),
        quickSourceRecovery: true,
        resolve: (_, candidate, _) async {
          calls.add('${candidate.name}:${candidate.quality.name}');
          if (candidate.official || candidate.quality != playable) {
            throw const SourceFailure('unavailable', '此档不可用');
          }
          return ResolvedSource(candidate, Uri.parse('https://example.com/ok'));
        },
        audioController: audio,
        audioControllerFactory: () => audio,
        notificationController: const NoopPlaybackNotificationController(),
        keepAliveController: const NoopPlaybackKeepAliveController(),
      );
      addTearDown(player.dispose);
      await player.playSong(song);
      audio.tick(const Duration(milliseconds: 240));
      await Future<void>.delayed(Duration.zero);
      expect(player.state.position, const Duration(milliseconds: 240));
      expect(calls, [
        'A:lossless',
        if (playable != AudioLevel.lossless) 'A:high',
        if (playable == AudioLevel.low) 'A:low',
      ]);
      expect(audio.playCalls, 1);
      calls.clear();
      await player.playSong(song);
      expect(calls, ['A:${playable.name}']);
    });
  }
  test('智能均衡不将仅加载、拖动、暂停后的进度或取消的旧媒体记为命中', () async {
    final audio = _ProgressAudio();
    final requests = <AudioLevel>[];
    final player = MultiSourceVideoPlayerNotifier(
      settings: _quickSourceSettings(),
      balancedPlanner: BalancedSourcePlanner(),
      smartBalancedEnabled: () => true,
      preservePlaybackOnSettingsChange: true,
      quickSourceRecovery: true,
      router: PreparedSourceRouter(
        platformResolver: (_) => QqPlatform(),
        fixedQuality: (_) => AudioLevel.low,
      ),
      resolve: (_, candidate, _) async {
        requests.add(candidate.quality);
        if (candidate.quality != AudioLevel.low) {
          throw const SourceFailure('unavailable', '不可用');
        }
        return ResolvedSource(candidate, Uri.parse('https://example.com/ok'));
      },
      audioController: audio,
      audioControllerFactory: () => audio,
      notificationController: const NoopPlaybackNotificationController(),
      keepAliveController: const NoopPlaybackKeepAliveController(),
    );
    addTearDown(player.dispose);
    for (final action in ['load', 'seek', 'pause', 'cancel']) {
      requests.clear();
      await player.playSong(song);
      expect(requests.first, AudioLevel.lossless, reason: action);
      switch (action) {
        case 'seek':
          await player.seek(const Duration(seconds: 37));
        case 'pause':
          await player.pause();
          audio.tick(const Duration(seconds: 40));
        case 'cancel':
          player.cancelSourceAttempts();
          audio.tick(const Duration(seconds: 45));
      }
      await Future<void>.delayed(Duration.zero);
    }
    requests.clear();
    await player.playSong(song);
    expect(requests.first, AudioLevel.lossless);
  });
  test('实际播放器在A地址加载失败后播放B，不重新请求标准档', () async {
    final settings = SourceSettings(VideoPreferences(_Box()));
    var collection = const SourceCollection(
      autoSwitch: true,
      sourceFirst: true,
      highestQuality: true,
    );
    for (final name in ['A', 'B']) {
      collection = collection.upsert(
        LxSourceConfig(
          name: name,
          version: '1',
          origin: Uri.parse('https://example.com/$name.js'),
          script: 'fixture',
          sha256: name,
          sources: const {
            'tx': ['flac', '128k'],
          },
          enabled: true,
        ),
      );
    }
    settings.value = collection;
    final calls = <String>[];
    final audio = _Audio();
    final router = PreparedSourceRouter(
      platformResolver: (_) => QqPlatform(),
      fixedQuality: (_) => AudioLevel.low,
    );
    final player = MultiSourceVideoPlayerNotifier(
      settings: settings,
      router: router,
      resolve: (_, c, token) async {
        calls.add('${c.name}:${c.quality.name}');
        if (c.official) throw const SourceFailure('unavailable', '官方不可用');
        return ResolvedSource(c, Uri.parse('https://example.com/${c.name}'));
      },
      audioController: audio,
      audioControllerFactory: () => audio,
      notificationController: const NoopPlaybackNotificationController(),
      keepAliveController: const NoopPlaybackKeepAliveController(),
    );
    addTearDown(player.dispose);
    await player.playSong(song);
    expect(player.state.isPlaying, isTrue);
    expect(player.state.currentSong, song);
    expect(player.state.currentQuality, AudioLevel.lossless);
    expect(audio.url, 'https://example.com/B');
    expect(audio.loads.where((url) => url.endsWith('/A')), hasLength(1));
    expect(calls, ['QQ音乐:hires', 'A:lossless', 'B:lossless']);
  });
  for (final failure in ['timeout', 'network', 'serverError']) {
    test('快速播放中A高音质$failure后仍按原顺序播放A标准音质', () async {
      final settings = _quickSourceSettings();
      final audio = _Audio();
      final calls = <String>[];
      final player = MultiSourceVideoPlayerNotifier(
        settings: settings,
        router: PreparedSourceRouter(
          platformResolver: (_) => QqPlatform(),
          fixedQuality: (_) => AudioLevel.low,
        ),
        quickSourceRecovery: true,
        quickResolveTimeout: const Duration(milliseconds: 100),
        quickLoadTimeout: const Duration(milliseconds: 100),
        quickBudget: const Duration(seconds: 2),
        resolve: (_, candidate, _) async {
          calls.add('${candidate.name}:${candidate.quality.name}');
          if (candidate.official) {
            throw const SourceFailure('unavailable', '官方不可用');
          }
          if (candidate.quality != AudioLevel.low) {
            if (failure == 'timeout') throw TimeoutException('高音质暂时超时');
            throw SourceFailure(failure, '高音质暂时不可用');
          }
          return ResolvedSource(
            candidate,
            Uri.parse('https://example.com/A-low'),
          );
        },
        audioController: audio,
        audioControllerFactory: () => audio,
        notificationController: const NoopPlaybackNotificationController(),
        keepAliveController: const NoopPlaybackKeepAliveController(),
      );
      addTearDown(player.dispose);
      await player.playSong(song);
      expect(player.state.isPlaying, isTrue);
      expect(player.state.error, isNull);
      expect(player.state.currentQuality, AudioLevel.low);
      expect(audio.url, 'https://example.com/A-low');
      expect(audio.loads, ['https://example.com/A-low']);
      expect(calls, [
        'QQ音乐:hires',
        'A:lossless',
        'QQ音乐:lossless',
        'A:high',
        'QQ音乐:high',
        'A:low',
      ]);
    });
  }
  for (final failure in ['dns', 'script']) {
    test('快速播放中明确$failure源级失败仍跳过同源其余音质', () async {
      final settings = _quickSourceSettings();
      final audio = _Audio();
      final calls = <String>[];
      final player = MultiSourceVideoPlayerNotifier(
        settings: settings,
        router: PreparedSourceRouter(
          platformResolver: (_) => QqPlatform(),
          fixedQuality: (_) => AudioLevel.low,
        ),
        quickSourceRecovery: true,
        quickResolveTimeout: const Duration(milliseconds: 100),
        quickLoadTimeout: const Duration(milliseconds: 100),
        quickBudget: const Duration(seconds: 2),
        resolve: (_, candidate, _) async {
          calls.add('${candidate.name}:${candidate.quality.name}');
          if (!candidate.official) {
            throw SourceFailure(failure, '整源不可用', sourceWide: true);
          }
          if (candidate.quality != AudioLevel.low) {
            throw const SourceFailure('unavailable', '官方高音质不可用');
          }
          return ResolvedSource(
            candidate,
            Uri.parse('https://example.com/official-low'),
          );
        },
        audioController: audio,
        audioControllerFactory: () => audio,
        notificationController: const NoopPlaybackNotificationController(),
        keepAliveController: const NoopPlaybackKeepAliveController(),
      );
      addTearDown(player.dispose);
      await player.playSong(song);
      expect(player.state.isPlaying, isTrue);
      expect(player.state.error, isNull);
      expect(audio.url, 'https://example.com/official-low');
      expect(calls, [
        'QQ音乐:hires',
        'A:lossless',
        'QQ音乐:lossless',
        'QQ音乐:high',
        'QQ音乐:low',
      ]);
    });
  }
  test('快速播放加载时暂停后旧结果不能出声', () async {
    final settings = SourceSettings(VideoPreferences(_Box()));
    final audio = _Audio()..pending = Completer<void>();
    final player = MultiSourceVideoPlayerNotifier(
      settings: settings,
      router: PreparedSourceRouter(
        platformResolver: (_) => QqPlatform(),
        fixedQuality: (_) => AudioLevel.low,
      ),
      quickSourceRecovery: true,
      quickResolveTimeout: const Duration(milliseconds: 100),
      quickLoadTimeout: const Duration(milliseconds: 100),
      quickBudget: const Duration(seconds: 2),
      resolve: (_, candidate, _) async =>
          ResolvedSource(candidate, Uri.parse('https://example.com/pending')),
      audioController: audio,
      audioControllerFactory: () => audio,
      notificationController: const NoopPlaybackNotificationController(),
      keepAliveController: const NoopPlaybackKeepAliveController(),
    );
    addTearDown(player.dispose);
    final loading = player.playSong(song);
    while (audio.loads.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    await player.pause();
    audio.pending!.complete();
    await loading;
    expect(audio.playCalls, 0);
    expect(player.state.isPlaying, isFalse);
    expect(player.state.isTransitioning, isFalse);
    expect(player.state.error, isNull);
  });
  test('Android快速播放的长play Future超过一秒仍继续且可暂停', () async {
    PlatformUtils.setDebugOverride(AppPlatform.android);
    addTearDown(() => PlatformUtils.setDebugOverride(null));
    final settings = SourceSettings(VideoPreferences(_Box()));
    final audio = _LongPlayAudio();
    var resolutions = 0;
    final player = MultiSourceVideoPlayerNotifier(
      settings: settings,
      router: PreparedSourceRouter(
        platformResolver: (_) => QqPlatform(),
        fixedQuality: (_) => AudioLevel.low,
      ),
      quickSourceRecovery: true,
      quickResolveTimeout: const Duration(milliseconds: 100),
      quickLoadTimeout: const Duration(milliseconds: 100),
      quickBudget: const Duration(seconds: 2),
      resolve: (_, candidate, _) async {
        resolutions++;
        return ResolvedSource(candidate, Uri.parse('https://example.com/long'));
      },
      audioController: audio,
      audioControllerFactory: () => audio,
      notificationController: const NoopPlaybackNotificationController(),
      keepAliveController: const NoopPlaybackKeepAliveController(),
    );
    addTearDown(player.dispose);
    await player.playSong(song);
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    expect(audio.playPending, isTrue);
    expect(audio.playing, isTrue);
    expect(player.state.isPlaying, isTrue);
    expect(player.state.error, isNull);
    expect(resolutions, 1);
    await player.pause();
    expect(audio.playPending, isFalse);
    expect(audio.playing, isFalse);
    expect(player.state.isPlaying, isFalse);
    expect(player.state.error, isNull);
  });
  for (final scenario in [
    '播放页和系统通知',
    '连续点按和延迟音量',
    '仍在加载时取消',
    '暂停后修改音源设置',
    '暂停后音轨失效',
    '暂停后切歌和切音质',
    '离线缓存',
    '旧调用',
  ]) {
    test('安卓原位续播：$scenario', () async {
      PlatformUtils.setDebugOverride(AppPlatform.android);
      addTearDown(() => PlatformUtils.setDebugOverride(null));
      final settings = SourceSettings(VideoPreferences(_WritableBox()))
        ..value = const SourceCollection(autoSwitch: true);
      final audio = _ResumeAudio();
      final notifications = _TransportNotifications();
      final gain = IkUserGainController();
      final calls = <String>[];
      final views = <SourcePlaybackView>[];
      final player = MultiSourceVideoPlayerNotifier(
        settings: settings,
        router: PreparedSourceRouter(
          platformResolver: (_) => QqPlatform(),
          fixedQuality: (_) => AudioLevel.low,
        ),
        quickSourceRecovery: true,
        resolve: (song, candidate, _) async {
          calls.add('${song.id}/${candidate.quality.name}');
          return ResolvedSource(
            candidate,
            Uri.https('fixture.invalid', '/${song.id}/${calls.length}'),
          );
        },
        onProgress: views.add,
        audioController: audio,
        audioControllerFactory: () => audio,
        userGain: gain,
        notificationController: notifications,
        keepAliveController: const NoopPlaybackKeepAliveController(),
        isOfflineModeEnabled: () => scenario == '离线缓存',
        offlineFilePathResolver: (_) async =>
            Directory.systemTemp.uri.resolve('track.mp3').toFilePath(),
      );
      if (scenario != '旧调用') player.enableAndroidStableMediaResume();
      addTearDown(gain.dispose);
      addTearDown(player.dispose);
      final positions = <Duration>[];
      final transitions = <bool>[];
      addTearDown(
        player.addListener((state) {
          positions.add(state.position);
          transitions.add(state.isTransitioning);
        }, fireImmediately: false),
      );
      if (scenario == '仍在加载时取消') {
        audio.pending = Completer<void>();
        final loading = player.playSong(song);
        while (audio.loads.isEmpty) {
          await Future<void>.delayed(Duration.zero);
        }
        final pausing = player.pause();
        await Future<void>.delayed(Duration.zero);
        audio.pending!.complete();
        await pausing;
        await loading;
        expect(audio.playCalls, 0);
        expect(player.state.isPlaying, isFalse);
        final interruptedLoads = audio.loads.length;
        await player.togglePlay();
        await Future<void>.delayed(Duration.zero);
        expect(
          [calls.length, audio.loads.length, audio.playCalls],
          [2, interruptedLoads + 1, 1],
        );
        expect(audio.url, endsWith('/mid/2'));
        return;
      }
      await player.playSong(song);
      await Future<void>.delayed(Duration.zero);
      const at = Duration(seconds: 42);
      audio.tick(at);
      await Future<void>.delayed(Duration.zero);
      expect(player.state.position, at);
      if (scenario == '连续点按和延迟音量') {
        await Future.wait([player.togglePlay(), player.togglePlay()]);
        await Future<void>.delayed(Duration.zero);
        expect(audio.playing, isTrue);
        expect([calls.length, audio.loads.length, audio.playCalls], [1, 1, 2]);
      }
      await player.togglePlay();
      await Future<void>.delayed(Duration.zero);
      expect(player.state.isPlaying, isFalse);
      expect(audio.playing, isFalse);
      views.clear();
      positions.clear();
      transitions.clear();
      switch (scenario) {
        case '播放页和系统通知':
        case '离线缓存':
          await player.togglePlay();
          await Future<void>.delayed(Duration.zero);
          expect(player.state.isPlaying, isTrue);
          await notifications.actions.pause();
          await notifications.actions.play();
          await Future<void>.delayed(Duration.zero);
          expect([audio.loads.length, audio.playCalls], [1, 3]);
          expect(calls.length, scenario == '离线缓存' ? 0 : 1);
          expect(audio.seeks, isEmpty);
          expect(views.any((v) => v.busy), isFalse);
          expect(transitions, isNot(contains(true)));
          expect(positions, isNot(contains(Duration.zero)));
          expect(player.state.position, at);
          audio.tick(const Duration(seconds: 43));
          await Future<void>.delayed(Duration.zero);
          expect(player.state.position.inSeconds, 43);
        case '连续点按和延迟音量':
          audio.volumeGate = Completer<void>();
          await player.togglePlay();
          await notifications.actions.pause();
          audio.volumeGate!.complete();
          await Future<void>.delayed(Duration.zero);
          expect(audio.playing, isFalse);
          expect(player.state.isPlaying, isFalse);
          expect(
            [calls.length, audio.loads.length, audio.playCalls],
            [1, 1, 2],
          );
        case '暂停后修改音源设置':
          await settings.save(settings.value.copyWith(sourceFirst: true));
          await player.togglePlay();
          await Future<void>.delayed(Duration.zero);
          expect([calls.length, audio.loads.length], [2, 2]);
          expect(audio.url, endsWith('/mid/2'));
          expect(player.state.position, at);
        case '暂停后音轨失效':
          audio.events.addError(StateError('已暂停的媒体不可用'));
          await Future<void>.delayed(Duration.zero);
          expect(audio.playing, isFalse);
          expect(calls, hasLength(1));
          await player.togglePlay();
          await Future<void>.delayed(Duration.zero);
          expect(
            [calls.length, audio.loads.length, audio.playCalls],
            [2, 2, 2],
          );
          expect(audio.url, endsWith('/mid/2'));
          expect(player.state.position, at);
          expect(player.state.error, isNull);
        case '暂停后切歌和切音质':
          const other = Song(
            id: 'other',
            name: '下一首',
            platform: PlatformType.qq,
            artists: [],
          );
          await player.playSong(other);
          await Future<void>.delayed(Duration.zero);
          await player.switchQuality(AudioLevel.lossless);
          await Future<void>.delayed(Duration.zero);
          expect(calls, ['mid/low', 'other/low', 'other/lossless']);
          expect(audio.url, endsWith('/other/3'));
          expect(player.state.currentSong, other);
        case '旧调用':
          await player.togglePlay();
          expect([calls.length, audio.loads.length], [2, 2]);
      }
    });
  }
  test('切歌后旧解析结果不能覆盖新歌曲', () async {
    final settings = SourceSettings(VideoPreferences(_Box()));
    settings.value = const SourceCollection(highestQuality: true);
    final pending = Completer<ResolvedSource>();
    final audio = _Audio();
    final player = MultiSourceVideoPlayerNotifier(
      settings: settings,
      router: PreparedSourceRouter(
        platformResolver: (_) => QqPlatform(),
        fixedQuality: (_) => AudioLevel.low,
      ),
      resolve: (s, c, _) => s.id == 'mid'
          ? pending.future
          : Future.value(ResolvedSource(c, Uri.parse('https://example.com/B'))),
      audioController: audio,
      audioControllerFactory: () => audio,
      notificationController: const NoopPlaybackNotificationController(),
      keepAliveController: const NoopPlaybackKeepAliveController(),
    );
    addTearDown(player.dispose);
    final a = player.playSong(song);
    await Future<void>.delayed(Duration.zero);
    const other = Song(
      id: 'other',
      platform: PlatformType.qq,
      name: '新歌',
      artists: [],
    );
    await player.playSong(other);
    pending.complete(
      ResolvedSource(
        const SourceCandidate(id: 'old', name: 'old', quality: AudioLevel.low),
        Uri.parse('https://example.com/old'),
      ),
    );
    await a;
    expect(player.state.currentSong, other);
    expect(audio.url, 'https://example.com/B');
  });
  test('暂停使正在装载的旧音频失效，完成后不能出声', () async {
    final settings = SourceSettings(VideoPreferences(_Box()))
      ..value = const SourceCollection(highestQuality: true);
    final audio = _Audio()..pending = Completer<void>();
    final player = MultiSourceVideoPlayerNotifier(
      settings: settings,
      router: PreparedSourceRouter(
        platformResolver: (_) => QqPlatform(),
        fixedQuality: (_) => AudioLevel.low,
      ),
      resolve: (s, c, _) async =>
          ResolvedSource(c, Uri.parse('https://example.com/B')),
      audioController: audio,
      audioControllerFactory: () => audio,
      notificationController: const NoopPlaybackNotificationController(),
      keepAliveController: const NoopPlaybackKeepAliveController(),
    );
    addTearDown(player.dispose);
    final work = player.playSong(song);
    while (audio.loads.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    await player.togglePlay();
    audio.pending!.complete();
    await work;
    expect(audio.playCalls, 0);
    expect(player.state.isPlaying, isFalse);
    expect(player.state.error, isNull);
  });
  test('播放中错误继续下一源并恢复进度，暂停不触发换源', () async {
    final settings = SourceSettings(VideoPreferences(_Box()));
    var collection = const SourceCollection(
      autoSwitch: true,
      sourceFirst: true,
    );
    for (final name in ['B', 'C']) {
      collection = collection.upsert(
        LxSourceConfig(
          name: name,
          version: '1',
          origin: Uri.parse('https://example.com/$name.js'),
          script: 'fixture',
          sha256: name,
          sources: const {
            'tx': ['128k'],
          },
          enabled: true,
        ),
      );
    }
    settings.value = collection;
    final audio = _Audio();
    final calls = <String>[];
    final player = MultiSourceVideoPlayerNotifier(
      settings: settings,
      router: PreparedSourceRouter(
        platformResolver: (_) => QqPlatform(),
        fixedQuality: (_) => AudioLevel.low,
      ),
      resolve: (s, c, _) async {
        calls.add(c.name);
        return ResolvedSource(c, Uri.parse('https://example.com/${c.name}'));
      },
      audioController: audio,
      audioControllerFactory: () => audio,
      notificationController: const NoopPlaybackNotificationController(),
      keepAliveController: const NoopPlaybackKeepAliveController(),
    );
    addTearDown(player.dispose);
    await player.playSong(song);
    await player.seek(const Duration(seconds: 42));
    audio.events.addError(StateError('媒体断开'));
    for (var i = 0; i < 30 && audio.url != 'https://example.com/C'; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    await Future<void>.delayed(Duration.zero);
    expect(audio.url, 'https://example.com/C');
    expect(player.state.currentSong, song);
    expect(audio.seekPosition, const Duration(seconds: 42));
    expect(calls, ['B', 'C']);
    await player.togglePlay();
    audio.events.addError(StateError('暂停后的旧错误'));
    await Future<void>.delayed(Duration.zero);
    expect(calls, ['B', 'C']);
    expect(player.state.isPlaying, isFalse);
    expect(player.state.error, isNull);
  });
  test('离线本地命中不向任何音源请求，固定质量切换重新取流', () async {
    final settings = SourceSettings(VideoPreferences(_Box()))
      ..value = const SourceCollection(autoSwitch: true);
    final audio = _Audio();
    final qualities = <AudioLevel>[];
    var offline = true;
    final player = MultiSourceVideoPlayerNotifier(
      settings: settings,
      router: PreparedSourceRouter(
        platformResolver: (_) => QqPlatform(),
        fixedQuality: (_) => AudioLevel.low,
      ),
      resolve: (s, c, _) async {
        qualities.add(c.quality);
        return ResolvedSource(
          c,
          Uri.parse('https://example.com/${c.quality.name}'),
        );
      },
      isOfflineModeEnabled: () => offline,
      offlineFilePathResolver: (_) async =>
          Directory.systemTemp.uri.resolve('song.mp3').toFilePath(),
      audioController: audio,
      audioControllerFactory: () => audio,
      notificationController: const NoopPlaybackNotificationController(),
      keepAliveController: const NoopPlaybackKeepAliveController(),
    );
    addTearDown(player.dispose);
    await player.playSong(song);
    expect(qualities, isEmpty);
    expect(audio.url, startsWith('file:'));
    offline = false;
    await player.playSong(song);
    await player.switchQuality(AudioLevel.lossless);
    expect(qualities, [AudioLevel.low, AudioLevel.lossless]);
    expect(player.state.currentQuality, AudioLevel.lossless);
  });
}

SourceSettings _quickSourceSettings() =>
    SourceSettings(VideoPreferences(_Box()))
      ..value =
          const SourceCollection(
            autoSwitch: true,
            sourceFirst: true,
            highestQuality: true,
          ).upsert(
            LxSourceConfig(
              name: 'A',
              version: '1',
              origin: Uri.parse('https://example.com/A.js'),
              script: 'fixture',
              sha256: 'A',
              sources: const {
                'tx': ['flac', '320k', '128k'],
              },
              enabled: true,
            ),
          );

class _AckNative extends MediaKitWindowsAudioController {
  final ack = Completer<void>();
  Completer<void>? seekAck;
  final positions = StreamController<Duration>.broadcast();
  final durations = StreamController<Duration?>.broadcast();
  final events = StreamController<AudioPlaybackState>.broadcast();
  bool started = false;
  int playCount = 0;
  bool active = false;
  Duration point = Duration.zero;
  @override
  bool get playing => active;
  @override
  Duration get position => point;
  @override
  Stream<Duration> get positionStream => positions.stream;
  @override
  Stream<Duration?> get durationStream => durations.stream;
  @override
  Stream<AudioPlaybackState> get playerStateStream => events.stream;
  void tick(Duration value) {
    point = value;
    positions.add(value);
  }

  @override
  Future<void> seek(Duration value) async {
    await seekAck?.future;
    tick(value);
  }

  void emitPlaying(bool value) {
    active = value;
    events.add(
      AudioPlaybackState(
        playing: value,
        processingState: ProcessingState.ready,
      ),
    );
  }

  @override
  Future<void> setUrl(String url) async =>
      durations.add(const Duration(seconds: 82));
  @override
  Future<void> setVolume(double value) async {}
  @override
  Future<void> play() async {
    started = true;
    playCount++;
    active = true;
    await ack.future;
    events.add(
      const AudioPlaybackState(
        playing: true,
        processingState: ProcessingState.ready,
      ),
    );
  }

  @override
  Future<void> pause() async {
    active = false;
    events.add(
      const AudioPlaybackState(
        playing: false,
        processingState: ProcessingState.ready,
      ),
    );
  }

  @override
  Future<void> stop() async => active = false;
  @override
  Future<void> dispose() async {}
}

class _Box extends Fake implements Box {
  @override
  dynamic get(dynamic key, {dynamic defaultValue}) => defaultValue;
}

class _WritableBox extends _Box {
  @override
  Future<void> putAll(Map<dynamic, dynamic> entries) async {}
}

class _TransportNotifications extends NoopPlaybackNotificationController {
  late PlaybackNotificationActions actions;
  @override
  void attach(PlaybackNotificationActions actions) => this.actions = actions;
}

class _ResumeAudio extends _ProgressAudio {
  final seeks = <Duration>[];
  Completer<void>? volumeGate;

  @override
  Future<void> seek(Duration value) async {
    seeks.add(value);
    await super.seek(value);
  }

  @override
  Future<void> setVolume(double volume) async => await volumeGate?.future;

  @override
  Future<void> play() async {
    await super.play();
    events.add(
      const AudioPlaybackState(
        playing: true,
        processingState: ProcessingState.ready,
      ),
    );
  }

  @override
  Future<void> pause() async {
    await super.pause();
    events.add(
      const AudioPlaybackState(
        playing: false,
        processingState: ProcessingState.ready,
      ),
    );
  }
}

class _Audio implements PlayerAudioController {
  String? url;
  final loads = <String>[];
  Completer<void>? pending;
  int playCalls = 0;
  final events = StreamController<AudioPlaybackState>.broadcast();
  Duration seekPosition = Duration.zero;
  bool _playing = false;
  @override
  bool get playing => _playing;
  @override
  Duration get position => seekPosition;
  @override
  double get volume => 1;
  @override
  Stream<Duration> get positionStream => const Stream.empty();
  @override
  Stream<Duration?> get durationStream => const Stream.empty();
  @override
  Stream<AudioPlaybackState> get playerStateStream => events.stream;
  @override
  Future<void> stop() async {
    _playing = false;
  }

  @override
  Future<void> setUrl(String value) async {
    loads.add(value);
    await pending?.future;
    if (value.endsWith('/A')) throw StateError('音频404');
    url = value;
  }

  @override
  Future<void> play() async {
    playCalls++;
    _playing = true;
  }

  @override
  Future<void> pause() async {
    _playing = false;
  }

  @override
  Future<void> seek(Duration position) async {
    seekPosition = position;
  }

  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> applyEqualizer({
    required bool enabled,
    required List<double> bandGains,
  }) async {}
  @override
  Future<void> dispose() async {}
}

class _LongPlayAudio extends _Audio {
  Completer<void>? _playCompletion;
  bool get playPending => _playCompletion?.isCompleted == false;
  @override
  Future<void> play() async {
    await super.play();
    final completion = Completer<void>();
    _playCompletion = completion;
    await completion.future;
  }

  void _finishPlay() {
    if (playPending) _playCompletion!.complete();
  }

  @override
  Future<void> pause() async {
    await super.pause();
    _finishPlay();
  }

  @override
  Future<void> stop() async {
    await super.stop();
    _finishPlay();
  }

  @override
  Future<void> dispose() async {
    _finishPlay();
    await super.dispose();
  }
}

class _ProgressAudio extends _Audio {
  final positions = StreamController<Duration>.broadcast();
  @override
  Stream<Duration> get positionStream => positions.stream;
  void tick(Duration value) {
    seekPosition = value;
    positions.add(value);
  }

  @override
  Future<void> seek(Duration position) async => tick(position);
}
