import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/floating_lyrics/data/floating_lyrics_models.dart';
import 'package:mconnect/features/floating_lyrics/data/floating_lyrics_service.dart';
import 'package:mconnect/features/floating_lyrics/presentation/providers/floating_lyrics_provider.dart';
import 'package:mconnect/features/player/data/playback_keep_alive_service.dart';
import 'package:mconnect/features/player/data/playback_notification_service.dart';
import 'package:mconnect/features/player/data/ik_playback_clock_backend.dart';
import 'package:mconnect/features/player/presentation/providers/lyrics_offset_provider.dart';
import 'package:mconnect/features/player/presentation/providers/lyrics_provider.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/lyrics/models/lyrics_line.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/ik/ik_desktop_lyrics_style.dart';
import 'package:mconnect/video_app/ik/ik_estimated_word_preview.dart';
import 'package:mconnect/video_app/ik/ik_floating_lyrics.dart';
import 'package:mconnect/video_app/ik/ik_lyrics_action.dart';
import 'package:mconnect/video_app/ik/ik_lyrics_frame.dart';
import 'package:mconnect/video_app/ik/ik_lyrics_render_mode.dart';
import 'package:mconnect/video_app/ik/ik_playback_clock.dart';
import 'package:mconnect/video_app/ik/ik_precise_floating_lyrics.dart';
import 'package:mconnect/video_app/ik/ik_overlay_highlight.dart';
import 'package:mconnect/video_app/ik/ik_windows_preview.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_preview.dart';

import 'support/content_page_fakes.dart' show IdleAudioController;

const _channel = MethodChannel('com.mconnect.mconnect/floating_lyrics');
const _song = Song(
  id: 'precise-floating',
  platform: PlatformType.qq,
  name: '桌面歌词亚秒验收',
  artists: [],
  duration: Duration(seconds: 30),
);
const _document = LyricsDocument(
  format: LyricsFormat.lrc,
  lines: [
    LyricsLine(timestamp: Duration.zero, text: '旧句'),
    LyricsLine(timestamp: Duration(milliseconds: 10200), text: '亚秒新句'),
    LyricsLine(timestamp: Duration(seconds: 20), text: '末句'),
  ],
);

Future<void> _native(String method, [Object? arguments]) {
  const codec = StandardMethodCodec();
  return TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        _channel.name,
        codec.encodeMethodCall(MethodCall(method, arguments)),
        (_) {},
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory scratch;

  setUpAll(() async {
    scratch = await Directory.systemTemp.createTemp('ik-precise-floating-');
    Hive.init(scratch.path);
    await Hive.openBox('settings');
  });
  tearDownAll(() async {
    await Hive.close();
    final root = Directory.systemTemp.absolute.path;
    final path = scratch.absolute.path;
    if (!path.startsWith('$root${Platform.pathSeparator}') ||
        !scratch.uri.pathSegments
            .where((entry) => entry.isNotEmpty)
            .last
            .startsWith('ik-precise-floating-')) {
      throw StateError('拒绝清理未知临时目录');
    }
    if (await scratch.exists()) await scratch.delete(recursive: true);
  });
  setUp(() async {
    await Hive.box('settings').clear();
    PlatformUtils.setDebugOverride(AppPlatform.windows);
  });
  tearDown(() {
    PlatformUtils.setDebugOverride(null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  Future<
    ({
      ProviderContainer container,
      _Audio audio,
      _Player player,
      List<MethodCall> calls,
      IkPlaybackClockController clock,
      _Backend backend,
      _Settings settings,
    })
  >
  mount({
    LyricsDocument document = _document,
    Future<bool> Function(MethodCall)? onCall,
    bool startSync = true,
    bool android = false,
    bool restoredPaused = false,
  }) async {
    PlatformUtils.setDebugOverride(
      android ? AppPlatform.android : AppPlatform.windows,
    );
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          calls.add(call);
          return onCall == null ? true : onCall(call);
        });
    final backend = _Backend();
    final clock = IkPlaybackClockController(
      monotonicNow: () => Duration.zero,
      sampleInterval: Duration.zero,
    );
    final audio = _Audio(backend, clock);
    final player = _Player(audio);
    if (restoredPaused) {
      player.state = player.state.copyWith(
        isPlaying: false,
        position: const Duration(seconds: 12),
      );
    }
    final settings = _Settings();
    final container = ProviderContainer(
      overrides: [
        playerProvider.overrideWith((ref) => player),
        floatingLyricsProvider.overrideWith((ref) => settings),
        lyricsProvider.overrideWith((ref) async => document),
        lyricsOffsetStoreProvider.overrideWithValue(_Offsets()),
        ikCompactLyricsEnabledProvider.overrideWithValue(true),
        ikPlaybackClockProvider.overrideWithValue(android ? null : clock),
        ikAndroidLyricClockProvider.overrideWithValue(android ? clock : null),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await audio.dispose();
      await clock.dispose();
      await pumpEventQueue();
    });
    await container.read(lyricsProvider.future);
    final binding = clock.attach(backend);
    if (!restoredPaused) {
      binding.loaded(
        binding.beginMedia(
          songKey: 'qq:precise-floating',
          url: 'memory:lyrics',
          isCurrent: () => true,
        ),
      );
    }
    if (startSync) {
      if (android) {
        container.read(ikFloatingSyncProvider);
      } else {
        container.read(ikPreciseFloatingSyncProvider);
      }
      await container.read(floatingLyricsProvider.notifier).setEnabled(true);
    }
    await pumpEventQueue();
    return (
      container: container,
      audio: audio,
      player: player,
      calls: calls,
      clock: clock,
      backend: backend,
      settings: settings,
    );
  }

  Map<Object?, Object?> latest(List<MethodCall> calls) =>
      calls
              .lastWhere(
                (call) => call.method == 'update' || call.method == 'show',
              )
              .arguments!
          as Map<Object?, Object?>;

  test('Android 冷启动暂停首次打开浮窗直接显示已保存进度歌词', () async {
    final app = await mount(
      android: true,
      restoredPaused: true,
      startSync: false,
    );
    await app.container.read(ikLyricsActionProvider.notifier).setEnabled(true);
    await pumpEventQueue();
    final request = latest(app.calls);
    expect(request['text'], '亚秒新句');
    expect(request['isPlaying'], isFalse);
    expect(request['highlightRate'], 0);
    expect(request['highlightTimeline'], hasLength(2));
    expect(app.player.controls, isEmpty);
    expect(app.player.state.position, const Duration(seconds: 12));
  }, skip: !ikAndroidPagePreview);

  for (final android in [false, true]) {
    final platform = android ? 'Android' : 'Windows';
    final enabled =
        ikWordLyricsPreview &&
        (android ? ikAndroidPagePreview : ikWindowsPagePreview);

    test('$platform 浮窗普通歌词三模式即时切换并冻结暂停和缓冲', () async {
      final app = await mount(android: android);
      await app.audio.emit(const Duration(milliseconds: 500));
      await pumpEventQueue();
      var request = latest(app.calls);
      var timeline = (request['highlightTimeline']! as List).cast<double>();
      expect(timeline[1], inExclusiveRange(0, 1));
      expect(timeline.last, greaterThan(timeline[1]));
      expect(timeline[timeline.length - 2], lessThanOrEqualTo(250));
      if (!android) {
        expect(
          (request['windowsPresentation']! as Map)['currentLineColorExplicit'],
          isFalse,
        );
      }
      final originalKey = request['lineKey'];
      final beforeToggle = app.calls.length;
      await app.container
          .read(ikLyricsRenderModeProvider.notifier)
          .setMode(IkLyricsRenderMode.timed);
      await pumpEventQueue();
      request = latest(app.calls);
      expect(app.calls.length, greaterThan(beforeToggle));
      expect(request['lineKey'], originalKey);
      expect(request['highlightTimeline'], [0, 1]);
      expect(request['highlightRate'], 0);
      if (!android) {
        expect(
          (request['windowsPresentation']! as Map)['currentLineColorExplicit'],
          isTrue,
        );
      }
      await app.container
          .read(ikLyricsRenderModeProvider.notifier)
          .setMode(IkLyricsRenderMode.line);
      await pumpEventQueue();
      expect(latest(app.calls)['highlightTimeline'], [0, 1]);

      await app.container
          .read(ikLyricsRenderModeProvider.notifier)
          .setMode(IkLyricsRenderMode.estimated);
      await pumpEventQueue();
      timeline = (latest(app.calls)['highlightTimeline']! as List)
          .cast<double>();
      expect(timeline[1], inExclusiveRange(0, 1));
      app.backend.paused = true;
      app.player.setPlaying(false);
      await app.clock.sampleNow();
      await pumpEventQueue();
      request = latest(app.calls);
      expect(request['highlightTimeline'], hasLength(2));
      expect(request['highlightRate'], 0);
      expect(request['isPlaying'], isFalse);

      app.backend.paused = false;
      app.backend.buffering = true;
      app.player.setPlaying(true);
      await app.clock.sampleNow();
      await pumpEventQueue();
      request = latest(app.calls);
      expect(request['highlightTimeline'], hasLength(2));
      expect(request['highlightRate'], 0);
      expect(request['isPlaying'], isTrue);
    }, skip: !enabled);

    test('$platform 浮窗整句模式关闭原词扫色按时间与估算均保留原词停顿', () async {
      const timedDocument = LyricsDocument(
        format: LyricsFormat.yrc,
        lines: [
          LyricsLine(
            timestamp: Duration.zero,
            text: '你😀我',
            words: [
              WordTiming(
                word: '你',
                start: Duration.zero,
                duration: Duration(milliseconds: 300),
              ),
              WordTiming(
                word: '😀',
                start: Duration(seconds: 1),
                duration: Duration(milliseconds: 300),
              ),
              WordTiming(
                word: '我',
                start: Duration(seconds: 2),
                duration: Duration(milliseconds: 300),
              ),
            ],
          ),
          LyricsLine(timestamp: Duration(seconds: 5), text: '下一句'),
        ],
      );
      final app = await mount(android: android, document: timedDocument);
      await app.audio.emit(const Duration(milliseconds: 400));
      await pumpEventQueue();
      final before = latest(app.calls)['highlightTimeline'];
      final points = (before! as List).cast<double>();
      expect(points[1], greaterThan(0));
      expect(points.last, points[1], reason: '原词间停顿保留');
      await app.container
          .read(ikLyricsRenderModeProvider.notifier)
          .setMode(IkLyricsRenderMode.line);
      await pumpEventQueue();
      var request = latest(app.calls);
      expect(request['highlightTimeline'], [0, 1]);
      expect(request['highlightProgress'], 1);
      expect(request['highlightRate'], 0);
      if (!android) {
        expect(
          (request['windowsPresentation']! as Map)['currentLineColorExplicit'],
          isTrue,
        );
      }
      await app.audio.emit(const Duration(milliseconds: 500));
      await pumpEventQueue();
      expect(latest(app.calls)['highlightTimeline'], [0, 1]);
      await app.container
          .read(ikLyricsRenderModeProvider.notifier)
          .setMode(IkLyricsRenderMode.timed);
      await pumpEventQueue();
      expect(latest(app.calls)['highlightTimeline'], before);
      await app.container
          .read(ikLyricsRenderModeProvider.notifier)
          .setMode(IkLyricsRenderMode.estimated);
      await pumpEventQueue();
      expect(latest(app.calls)['highlightTimeline'], before);
      expect(
        app.container.read(ikLyricsFrameProvider).document,
        same(timedDocument),
      );

      app.backend.paused = true;
      app.player.setPlaying(false);
      await app.clock.sampleNow();
      await app.container
          .read(ikLyricsRenderModeProvider.notifier)
          .setMode(IkLyricsRenderMode.line);
      await pumpEventQueue();
      expect(latest(app.calls)['highlightTimeline'], [0, 1]);
      await app.container
          .read(ikLyricsRenderModeProvider.notifier)
          .setMode(IkLyricsRenderMode.timed);
      await pumpEventQueue();
      request = latest(app.calls);
      expect(request['highlightTimeline'], [0, points[1]]);
      expect(request['highlightRate'], 0);
      expect(request['isPlaying'], isFalse);
    }, skip: !enabled);

    test('$platform 后台没有Flutter帧时三模式按媒体采样更新协议', () async {
      final app = await mount(android: android);
      await app.audio.emit(const Duration(milliseconds: 400));
      await pumpEventQueue();
      final first =
          (latest(app.calls)['highlightTimeline']! as List)[1] as double;
      app.backend.position = const Duration(milliseconds: 600);
      await app.clock.sampleNow();
      await pumpEventQueue();
      final next =
          (latest(app.calls)['highlightTimeline']! as List)[1] as double;
      expect(next, greaterThan(first));
      expect(app.player.state.position, const Duration(milliseconds: 400));

      for (final mode in [IkLyricsRenderMode.line, IkLyricsRenderMode.timed]) {
        await app.container
            .read(ikLyricsRenderModeProvider.notifier)
            .setMode(mode);
        await pumpEventQueue();
        expect(latest(app.calls)['highlightTimeline'], [0, 1]);
        app.backend.position += const Duration(milliseconds: 100);
        await app.clock.sampleNow();
        await pumpEventQueue();
        expect(latest(app.calls)['highlightTimeline'], [0, 1]);
      }
      await app.container
          .read(ikLyricsRenderModeProvider.notifier)
          .setMode(IkLyricsRenderMode.estimated);
      await pumpEventQueue();
      final restored =
          (latest(app.calls)['highlightTimeline']! as List)[1] as double;
      expect(restored, greaterThan(next));
      expect(restored, lessThan(1));
    }, skip: !enabled);

    test('$platform 无时间纯文本保持整行显示', () async {
      const untimed = LyricsDocument(
        format: LyricsFormat.unknown,
        lines: [LyricsLine(timestamp: Duration.zero, text: '没有时间的完整正文')],
      );
      final app = await mount(android: android, document: untimed);
      await app.audio.emit(const Duration(milliseconds: 500));
      await pumpEventQueue();
      final request = latest(app.calls);
      if (android) {
        expect(request['highlightTimeline'], [0, 1]);
      } else {
        expect(
          (request['windowsPresentation']! as Map)['currentLineColorExplicit'],
          isTrue,
        );
      }
    }, skip: !enabled);
  }

  test('浮窗估算缓存复用当前行并在时间边界改变时更新', () {
    final cache = IkOverlayWordTimingCache();
    final line = _document.lines.first;
    final estimated = cache.estimate(
      line,
      nextTimestamp: const Duration(seconds: 10),
      trackDuration: const Duration(seconds: 30),
    );
    expect(
      cache.estimate(
        line,
        nextTimestamp: const Duration(seconds: 10),
        trackDuration: const Duration(seconds: 30),
      ),
      same(estimated),
    );
    expect(
      cache.estimate(
        line,
        nextTimestamp: const Duration(seconds: 2),
        trackDuration: const Duration(seconds: 30),
      ),
      isNot(same(estimated)),
    );
  });

  test('安卓浮窗估算色彩在完整字素内平滑并保留边界', () {
    final cache = IkOverlayWordTimingCache();
    const line = LyricsLine(timestamp: Duration.zero, text: '你😀e\u0301');
    cache.estimate(line, nextTimestamp: const Duration(seconds: 3));
    final length = line.text.length;
    expect(cache.smoothFraction(0), 0);
    expect(cache.smoothFraction(1), 1);
    expect(cache.smoothFraction(1 / length), 1 / length);
    expect(cache.smoothFraction(3 / length), 3 / length);
    expect(cache.smoothFraction(1.5 / length), closeTo(1.3125 / length, 1e-9));
    expect(cache.smoothFraction(2 / length), 2 / length);
    expect(cache.smoothFraction(3.5 / length), closeTo(3.3125 / length, 1e-9));
  });

  test('浮窗估算时间线按同一校准和倍速推进并在过期或换会话时冻结', () {
    const document = LyricsDocument(
      format: LyricsFormat.lrc,
      lines: [
        LyricsLine(timestamp: Duration(seconds: 1), text: '你好😀世界'),
        LyricsLine(timestamp: Duration(seconds: 4), text: '下一句'),
      ],
    );
    final line = ikEstimatedWordTimingLine(
      document.lines.first,
      nextTimestamp: document.lines.last.timestamp,
      trackDuration: const Duration(seconds: 10),
    );
    const frame = IkLyricsFrame(
      position: Duration(milliseconds: 1300),
      offset: Duration(milliseconds: 100),
      index: 0,
      lineKey: 'line-1',
      document: document,
      motionEnabled: true,
      speed: 2,
      ready: true,
      sessionKey: ('qq:timeline', 1, 0),
    );
    final clock = _TimelineClock();
    final points = ikOverlayHighlightTimeline(frame, clock, timingLine: line);
    expect(points.length, greaterThan(2));
    expect(points[1], inExclusiveRange(0, 1));
    expect(points.last, greaterThan(points[1]));
    expect(points[points.length - 2], 250);

    clock.elapsed = const Duration(milliseconds: 300);
    final expired = ikOverlayHighlightTimeline(frame, clock, timingLine: line);
    expect(expired, hasLength(2));
    expect(expired[1], points.last);

    clock.snapshot = const IkPlaybackClockSnapshot(
      songKey: 'qq:next-session',
      mediaGeneration: 2,
      position: Duration(seconds: 9),
      speed: 1,
      paused: false,
      buffering: false,
      status: IkPlaybackClockStatus.sampled,
    );
    final changed = ikOverlayHighlightTimeline(frame, clock, timingLine: line);
    expect(changed, hasLength(2));
    expect(changed[1], points[1]);
  });

  test('T07 BRIDGE 已到10200毫秒样本下一提交送原生新句且旧全局仍节流', () async {
    final app = await mount();
    final samples = <Map<String, Object?>>[];
    for (final milliseconds in [10000, 10200, 10900, 11000]) {
      await app.audio.emit(Duration(milliseconds: milliseconds));
      await pumpEventQueue();
      samples.add({
        'controllerMs': milliseconds,
        'legacyStateMs': app.player.state.position.inMilliseconds,
        'nativeText': latest(app.calls)['text'],
      });
    }
    debugPrintSynchronously('IK_PRECISE_FLOATING_SAMPLES $samples');
    expect(samples.map((sample) => sample['legacyStateMs']), [
      10000,
      10000,
      10000,
      11000,
    ]);
    expect(samples.first['nativeText'], '旧句');
    expect(samples.last['nativeText'], '亚秒新句');
    expect(samples.map((sample) => sample['nativeText']), [
      '旧句',
      '亚秒新句',
      '亚秒新句',
      '亚秒新句',
    ]);
  });

  test('T07 BRIDGE 相同文字不同时间戳必须下发不同lineKey', () async {
    const document = LyricsDocument(
      format: LyricsFormat.lrc,
      lines: [
        LyricsLine(timestamp: Duration(seconds: 10), text: '相同歌词'),
        LyricsLine(timestamp: Duration(seconds: 11), text: '相同歌词'),
        LyricsLine(timestamp: Duration(seconds: 12), text: '相同歌词'),
      ],
    );
    final app = await mount(document: document);
    final keys = <Object?>[];
    for (final seconds in [10, 11]) {
      await app.audio.emit(Duration(seconds: seconds));
      await pumpEventQueue();
      final payload = latest(app.calls);
      expect(payload['text'], '相同歌词');
      keys.add(
        (payload['windowsPresentation']! as Map<Object?, Object?>)['lineKey'],
      );
    }
    expect(
      keys,
      everyElement(
        isA<String>().having((value) => value.isNotEmpty, '有身份', isTrue),
      ),
    );
    expect(keys.first, isNot(keys.last));
  });

  test('T07 BRIDGE 原生关闭期间迟到位置不复活且重新开启必须显式show', () async {
    final app = await mount();
    await app.audio.emit(const Duration(seconds: 10));
    await pumpEventQueue();
    await _native('closedByUser');
    await pumpEventQueue();
    final closedAt = app.calls.length;
    await app.audio.emit(const Duration(seconds: 11));
    await pumpEventQueue();
    expect(app.container.read(floatingLyricsProvider).enabled, isFalse);
    expect(
      app.calls
          .skip(closedAt)
          .where((call) => call.method == 'update' || call.method == 'show'),
      isEmpty,
    );
    await app.container.read(floatingLyricsProvider.notifier).setEnabled(true);
    await pumpEventQueue();
    final reopened = app.calls
        .skip(closedAt)
        .where((call) => call.method == 'update' || call.method == 'show');
    expect(reopened, isNotEmpty);
    expect(
      reopened.first.method,
      'show',
      reason: '新原生模式hide有关闭闩锁，update不得假装重新打开。',
    );
  });

  test('T07 BRIDGE 暂停和缓冲冻结运动但保留真实播放按钮', () async {
    final app = await mount();
    await app.audio.emit(const Duration(milliseconds: 10200));
    await pumpEventQueue();
    app.backend.buffering = true;
    await app.clock.sampleNow();
    await pumpEventQueue();
    var payload = latest(app.calls);
    expect(payload['isPlaying'], isTrue);
    expect((payload['windowsPresentation']! as Map)['motionEnabled'], isFalse);
    expect(payload['highlightRate'], 0);
    app.backend.buffering = false;
    app.backend.paused = true;
    app.player.setPlaying(false);
    await app.clock.sampleNow();
    await pumpEventQueue();
    payload = latest(app.calls);
    expect(payload['isPlaying'], isFalse);
    expect((payload['windowsPresentation']! as Map)['motionEnabled'], isFalse);
    expect(payload['highlightRate'], 0);
  });

  test('T07 BRIDGE 原生设置尺寸位置锁定样式与三种控制回传完整', () async {
    final app = await mount();
    await _native('windowResized', {'width': 500, 'height': 140});
    await _native('lockChanged', true);
    await _native('positionChanged', 208.0);
    await _native('styleChanged', {
      'highlightColor': 0xff10987b,
      'fontSize': 36.0,
    });
    for (final action in ['previous', 'playPause', 'next']) {
      await _native('controlRequested', {'action': action});
    }
    await pumpEventQueue();
    final settings = app.container.read(floatingLyricsProvider);
    expect(settings.width, 500);
    expect(settings.height, 140);
    expect(settings.positionY, 208);
    expect(settings.isLocked, isTrue);
    expect(settings.highlightColor.toARGB32(), 0xff10987b);
    expect(settings.fontSize, 36);
    expect(app.player.controls, ['previous', 'playPause', 'next']);
    final request = latest(app.calls);
    expect(request['width'], 500);
    expect(request['height'], 140);
    expect(request['isLocked'], isTrue);
    expect((request['windowsPresentation']! as Map)['fontSize'], 36);
  });

  test('T07 BRIDGE 同行样式变更保留身份偏移暂停即时换句', () async {
    final app = await mount();
    await app.audio.emit(const Duration(seconds: 10));
    await pumpEventQueue();
    final firstKey =
        (latest(app.calls)['windowsPresentation']! as Map)['lineKey'];
    await app.container
        .read(ikDesktopLyricsStyleProvider.notifier)
        .setFontSize(39);
    await pumpEventQueue();
    final updated = latest(app.calls)['windowsPresentation']! as Map;
    expect(updated['lineKey'], firstKey);
    expect(updated['fontSize'], 39);
    app.player.setPlaying(false);
    app.backend.paused = true;
    await app.clock.sampleNow();
    await app.container
        .read(lyricsOffsetProvider.notifier)
        .setOffset(const Duration(milliseconds: 500));
    await pumpEventQueue();
    expect(latest(app.calls)['text'], '亚秒新句');
    expect(
      app.container.read(ikLyricsFrameProvider).position,
      const Duration(milliseconds: 10500),
    );
    expect(app.player.state.position, const Duration(seconds: 10));
  });

  test('T07 BRIDGE 原生失败不报成功且停止自动重试显式sync可恢复', () async {
    var deliver = true;
    final app = await mount(
      onCall: (call) async => call.method == 'update' ? deliver : true,
    );
    deliver = false;
    await app.audio.emit(const Duration(milliseconds: 10200));
    await pumpEventQueue();
    expect(app.container.read(ikFloatingFailureProvider), isTrue);
    final failedAt = app.calls.length;
    await app.audio.emit(const Duration(milliseconds: 10900));
    await pumpEventQueue();
    expect(
      app.calls.skip(failedAt).where((call) => call.method == 'update'),
      isEmpty,
    );
    deliver = true;
    await app.container.read(ikPreciseFloatingSyncProvider).sync();
    await pumpEventQueue();
    expect(app.container.read(ikFloatingFailureProvider), isFalse);
    expect(latest(app.calls)['text'], '亚秒新句');
  });

  test('T07 BRIDGE 权限迟到期间关闭不发送show或update', () async {
    Completer<bool>? permission;
    Completer<void>? permissionRequested;
    final app = await mount(
      onCall: (call) async {
        if (call.method == 'canDrawOverlays' && permission != null) {
          if (!permissionRequested!.isCompleted) {
            permissionRequested.complete();
          }
          return permission.future;
        }
        return true;
      },
    );
    permission = Completer<bool>();
    permissionRequested = Completer<void>();
    await app.audio.emit(const Duration(milliseconds: 10200));
    await permissionRequested.future;
    await _native('closedByUser');
    await pumpEventQueue();
    final closedAt = app.calls.length;
    permission.complete(true);
    await pumpEventQueue();
    expect(
      app.calls
          .skip(closedAt)
          .where((call) => call.method == 'show' || call.method == 'update'),
      isEmpty,
    );
    expect(app.container.read(floatingLyricsProvider).enabled, isFalse);
  });

  test('T07 BRIDGE show回执未到时hide串行收尾且旧更新失效', () async {
    final app = await mount();
    final waiting = Completer<bool>();
    final requested = Completer<void>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          app.calls.add(call);
          if (call.method == 'show') {
            requested.complete();
            return waiting.future;
          }
          return true;
        });
    final service = app.container.read(ikPreciseFloatingLyricsServiceProvider);
    final settings = app.container.read(floatingLyricsProvider);
    const payload = FloatingLyricsPayload(
      text: '等待显示',
      isPlaying: true,
      hasSong: true,
    );
    final showing = service.show(payload, settings);
    await requested.future;
    final marker = app.calls.length;
    final hidden = service.hide();
    final updated = service.update(payload, settings);
    waiting.complete(true);
    expect(await showing, isFalse);
    expect(await hidden, isTrue);
    expect(await updated, isFalse);
    expect(app.calls.skip(marker).map((call) => call.method), ['hide']);
    expect(service.isShown, isFalse);
  });

  test('T07 BRIDGE 旧服务销毁迟到hide不能关闭新服务已显示窗口', () async {
    final waiting = Completer<bool>();
    final requested = Completer<void>();
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          calls.add(call.method);
          if (call.method == 'update') {
            requested.complete();
            return waiting.future;
          }
          return true;
        });
    final previous = IkPreciseFloatingLyricsService(
      FloatingLyricsService.instance,
    );
    final current = IkPreciseFloatingLyricsService(
      FloatingLyricsService.instance,
    );
    addTearDown(() async {
      previous.dispose();
      current.dispose();
      await pumpEventQueue();
    });
    const payload = FloatingLyricsPayload(
      text: '服务代次',
      isPlaying: true,
      hasSong: true,
    );
    const settings = FloatingLyricsSettings(enabled: true);
    expect(await previous.show(payload, settings), isTrue);
    final updating = previous.update(payload, settings);
    await requested.future;
    previous.dispose();
    expect(await current.show(payload, settings), isTrue);
    final marker = calls.length;
    waiting.complete(true);
    expect(await updating, isFalse);
    await pumpEventQueue();
    expect(
      calls.skip(marker),
      isNot(contains('hide')),
      reason: '同一原生通道已经属于新服务，旧实例的异步清理不能关掉新窗口。',
    );
    expect(current.isShown, isTrue);
  });

  test('T07 BRIDGE 减少动画子作用域与开关动作共用同一精细服务', () async {
    final app = await mount(startSync: false);
    final parentService = app.container.read(
      ikPreciseFloatingLyricsServiceProvider,
    );
    final child = ProviderContainer(
      parent: app.container,
      overrides: [ikPreciseLyricsReduceMotionProvider.overrideWithValue(true)],
    );
    addTearDown(child.dispose);
    child.read(ikPreciseFloatingSyncProvider);
    await pumpEventQueue();
    await child.read(ikLyricsActionProvider.notifier).setEnabled(true);
    await pumpEventQueue();
    final request = latest(app.calls);
    expect(
      (request['windowsPresentation']! as Map)['reduceMotion'],
      isTrue,
      reason: '运行时子作用域的减少动画必须到达动作与同步共用的原生请求。',
    );
    final childService = child.read(ikPreciseFloatingLyricsServiceProvider);
    expect(childService, isNot(same(parentService)));
    expect(childService.isShown, isTrue);
    expect(parentService.isShown, isFalse);
    expect(app.calls.where((call) => call.method == 'show'), hasLength(1));
  });
}

class _Settings extends FloatingLyricsNotifier {
  _Settings() {
    state = const FloatingLyricsSettings();
  }
  @override
  Future<void> setEnabled(bool enabled) async =>
      state = state.copyWith(enabled: enabled);
  @override
  Future<void> setLocked(bool locked) async =>
      state = state.copyWith(isLocked: locked);
  @override
  Future<void> setWindowSize({
    required double width,
    required double height,
  }) async => state = state.copyWith(width: width, height: height);
  @override
  Future<void> setPositionY(double position) async =>
      state = state.copyWith(positionY: position);
  @override
  Future<void> setFontSize(double value) async =>
      state = state.copyWith(fontSize: value);
  @override
  Future<void> setHighlightColor(Color value) async =>
      state = state.copyWith(highlightColor: value);
}

class _Offsets implements LyricsOffsetStore {
  @override
  Future<Duration> load(String songKey) async => Duration.zero;
  @override
  Future<void> save(String songKey, Duration offset) async {}
}

class _Audio extends IdleAudioController {
  _Audio(this.backend, this.clock);
  final _Backend backend;
  final IkPlaybackClockController clock;
  final _positions = StreamController<Duration>.broadcast(sync: true);
  Duration _position = Duration.zero;
  Future<void>? _closing;
  @override
  bool get playing => true;
  @override
  Duration get position => _position;
  @override
  Stream<Duration> get positionStream => _positions.stream;
  Future<void> emit(Duration position) async {
    _position = position;
    backend.position = position;
    _positions.add(position);
    await clock.sampleNow();
  }

  @override
  Future<void> dispose() => _closing ??= _positions.close();
}

class _Player extends PlayerNotifier {
  _Player(_Audio audio)
    : super(
        audioController: audio,
        audioControllerFactory: IdleAudioController.new,
        keepAliveController: const NoopPlaybackKeepAliveController(),
        notificationController: const NoopPlaybackNotificationController(),
        stuckWatchdogInterval: Duration.zero,
        playbackHealthCheckInterval: Duration.zero,
        playbackMemorySaveInterval: Duration.zero,
      ) {
    state = const PlayerState(
      currentSong: _song,
      playlist: [_song],
      duration: Duration(seconds: 30),
      isPlaying: true,
    );
  }
  final controls = <String>[];
  void setPlaying(bool value) => state = state.copyWith(isPlaying: value);
  @override
  Future<void> togglePlay() async => controls.add('playPause');
  @override
  Future<void> skipToPrevious() async => controls.add('previous');
  @override
  Future<void> skipToNext() async => controls.add('next');
  @override
  Future<void> previousQueueEntry() async => controls.add('previous');
  @override
  Future<void> nextQueueEntry() async => controls.add('next');
}

class _Backend implements IkPlaybackClockBackend {
  late final identity = IkPlaybackClockIdentity(owner: this, entryId: '1');
  Duration position = Duration.zero;
  bool paused = false;
  bool buffering = false;
  @override
  Future<IkPlaybackClockIdentity?> readPlaybackClockIdentity(
    String expectedUrl,
  ) async => identity;
  @override
  Future<IkPlaybackClockReading?> readPlaybackClock(
    IkPlaybackClockIdentity expected,
  ) async => IkPlaybackClockReading(
    identity: identity,
    position: position,
    duration: const Duration(seconds: 30),
    speed: 1,
    paused: paused,
    buffering: buffering,
    seeking: false,
    completed: false,
    idle: false,
    coreIdle: false,
  );
}

class _TimelineClock implements IkPlaybackClockSource {
  @override
  Duration elapsed = Duration.zero;

  @override
  IkPlaybackClockSnapshot snapshot = const IkPlaybackClockSnapshot(
    songKey: 'qq:timeline',
    mediaGeneration: 1,
    position: Duration(milliseconds: 1200),
    speed: 2,
    paused: false,
    buffering: false,
    status: IkPlaybackClockStatus.sampled,
  );

  @override
  Stream<IkPlaybackClockSnapshot> get snapshots => const Stream.empty();
}
