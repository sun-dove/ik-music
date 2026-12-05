import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:mconnect/core/database/app_database.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/floating_lyrics/presentation/providers/floating_lyrics_provider.dart';
import 'package:mconnect/features/library/presentation/providers/likes_provider.dart';
import 'package:mconnect/features/player/data/playback_keep_alive_service.dart';
import 'package:mconnect/features/player/data/playback_notification_service.dart';
import 'package:mconnect/features/player/presentation/providers/lyrics_offset_provider.dart';
import 'package:mconnect/features/player/presentation/providers/lyrics_provider.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/lyrics/models/lyrics_line.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/ik/ik_lyrics_action.dart';
import 'package:mconnect/video_app/ik/ik_lyrics_frame.dart';
import 'package:mconnect/video_app/ik/ik_playback_bar.dart';
import 'package:mconnect/video_app/ik/ik_playback_clock.dart';
import 'package:mconnect/video_app/ik/ik_theme.dart';
import 'package:mconnect/video_app/ik/ik_workspace.dart';
import 'package:mconnect/video_app/ui/video_theme.dart';

import 'support/content_page_fakes.dart' show IdleAudioController;

const _song = Song(
  id: 'lyrics-surface-lifecycle',
  platform: PlatformType.qq,
  name: '歌词显示生命周期',
  artists: [],
);
const _document = LyricsDocument(
  format: LyricsFormat.lrc,
  lines: [
    LyricsLine(timestamp: Duration.zero, text: '隐藏前的歌词'),
    LyricsLine(timestamp: Duration(seconds: 10), text: '返回后的当前歌词'),
    LyricsLine(timestamp: Duration(seconds: 20), text: '后续歌词'),
  ],
);
const _barKey = ValueKey('lifecycle-shared-bar');

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 1));
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.mconnect.mconnect/floating_lyrics');
  late Directory scratch;
  late AppDatabase database;

  setUpAll(() async {
    scratch = await Directory.systemTemp.createTemp('ik-lyrics-lifecycle-');
    Hive.init(scratch.path);
    await Hive.openBox('settings');
    database = AppDatabase.forTesting(NativeDatabase.memory());
    await database.customSelect('SELECT 1').get();
  });
  setUp(() {
    PlatformUtils.setDebugOverride(AppPlatform.windows);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => true);
  });
  tearDown(() {
    PlatformUtils.setDebugOverride(null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });
  tearDownAll(() async {
    await database.close();
    await Hive.close();
    final target = scratch.absolute.path;
    if (!target.startsWith(
          '${Directory.systemTemp.absolute.path}${Platform.pathSeparator}',
        ) ||
        !scratch.uri.pathSegments
            .where((part) => part.isNotEmpty)
            .last
            .startsWith('ik-lyrics-lifecycle-')) {
      throw StateError('拒绝删除非歌词生命周期门创建的临时目录');
    }
    if (await scratch.exists()) await scratch.delete(recursive: true);
  });

  Future<
    ({
      ProviderContainer container,
      _SurfaceClock clock,
      _SurfacePlayer player,
      ValueNotifier<bool> fullPage,
      ValueNotifier<bool> tickers,
      GlobalKey<NavigatorState> navigator,
      Future<void> Function() close,
    })
  >
  mount(
    WidgetTester tester, {
    bool inlineLyrics = true,
    bool legacy = false,
  }) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    final clock = _SurfaceClock();
    final player = _SurfacePlayer();
    final likes = LikesNotifier(database.likesDao, database.songsDao);
    await tester.runAsync(likes.loadAllLikes);
    final fullPage = ValueNotifier(false);
    final tickers = ValueNotifier(true);
    final navigator = GlobalKey<NavigatorState>();
    final container = ProviderContainer(
      overrides: [
        playerProvider.overrideWith((ref) => player),
        likesProvider.overrideWith((ref) => likes),
        floatingLyricsProvider.overrideWith(
          (ref) => IkStrictFloatingLyricsNotifier(save: (_) async {}),
        ),
        lyricsProvider.overrideWith((ref) async => _document),
        lyricsOffsetProvider.overrideWith((ref) => LyricsOffsetNotifier()),
        ikPlaybackClockProvider.overrideWithValue(clock),
      ],
    );
    var closed = false;
    Future<void> close() async {
      if (closed) return;
      closed = true;
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await clock.close();
      fullPage.dispose();
      tickers.dispose();
      await tester.pump();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    }

    addTearDown(close);
    final bar = legacy
        ? IkPlaybackBar.adaptiveAuxiliary(
            key: _barKey,
            onOpen: () {},
            onAudio: () {},
            inlineLyrics: inlineLyrics,
          )
        : IkPlaybackBar.seekPreview(
            key: _barKey,
            onOpen: () {},
            onAudio: () {},
            inlineLyrics: inlineLyrics,
          );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          navigatorKey: navigator,
          theme: IkTheme.from(VideoTheme.light),
          builder: (context, child) => ValueListenableBuilder<bool>(
            valueListenable: tickers,
            child: child,
            builder: (context, enabled, body) =>
                TickerMode(enabled: enabled, child: body!),
          ),
          home: ValueListenableBuilder<bool>(
            valueListenable: fullPage,
            builder: (context, hidden, _) => IkDesktopWorkspace(
              index: 0,
              alignToDesign: true,
              onSelect: (_) {},
              onAccount: () {},
              pages: const [
                SizedBox(),
                SizedBox(),
                SizedBox(),
                SizedBox(),
                SizedBox(),
              ],
              routeBody: const SizedBox.expand(),
              showRouteBody: hidden,
              fullPage: hidden,
              suspendHiddenPlaybackBar: !legacy,
              playbackBar: bar,
            ),
          ),
        ),
      ),
    );
    await _flush(tester);
    return (
      container: container,
      clock: clock,
      player: player,
      fullPage: fullPage,
      tickers: tickers,
      navigator: navigator,
      close: close,
    );
  }

  void unchanged(_SurfacePlayer player, PlayerState before) {
    expect(player.state, same(before));
    expect(player.seeks, isEmpty);
  }

  for (final inlineLyrics in [false, true]) {
    testWidgets('T06 完全隐藏共享底栏释放精细订阅并恢复 inline=$inlineLyrics', (tester) async {
      final app = await mount(tester, inlineLyrics: inlineLyrics);
      final before = app.player.state;
      final barElement = tester.element(find.byKey(_barKey));
      expect(app.clock.hasListener, isTrue);
      expect(app.clock.listenCount, 1);
      if (inlineLyrics) {
        expect(find.text(_document.lines.first.text), findsOneWidget);
      }

      app.fullPage.value = true;
      await _flush(tester);
      expect(find.byKey(_barKey), findsNothing);
      expect(
        tester.element(find.byKey(_barKey, skipOffstage: false)),
        same(barElement),
      );
      expect(
        app.clock.hasListener,
        isFalse,
        reason: 'Offstage主栏不可见，且本门routeBody与桌面歌词均无clock消费者。',
      );
      expect(app.clock.cancelCount, 1);
      app.clock.emit(const Duration(seconds: 11));
      await _flush(tester);
      expect(app.clock.hasListener, isFalse);
      unchanged(app.player, before);

      app.fullPage.value = false;
      await _flush(tester);
      expect(tester.element(find.byKey(_barKey)), same(barElement));
      expect(app.clock.hasListener, isTrue);
      expect(app.clock.listenCount, 2);
      if (inlineLyrics) {
        expect(find.text(_document.lines[1].text), findsOneWidget);
        expect(find.text(_document.lines.first.text), findsNothing);
      }
      unchanged(app.player, before);
      await app.close();
      expect(app.clock.hasListener, isFalse);
      expect(app.clock.cancelCount, 2);
      expect(tester.takeException(), isNull);
    });

    testWidgets('T06 TickerMode关闭停止精细订阅而恢复不改播放器 inline=$inlineLyrics', (
      tester,
    ) async {
      final app = await mount(tester, inlineLyrics: inlineLyrics);
      final before = app.player.state;
      expect(app.clock.hasListener, isTrue);
      app.tickers.value = false;
      await _flush(tester);
      expect(app.clock.hasListener, isFalse);
      expect(app.clock.cancelCount, 1);
      app.clock.emit(const Duration(seconds: 11));
      await _flush(tester);
      expect(app.clock.hasListener, isFalse);
      app.tickers.value = true;
      await _flush(tester);
      expect(app.clock.hasListener, isTrue);
      expect(app.clock.listenCount, 2);
      if (inlineLyrics) {
        expect(find.text(_document.lines[1].text), findsOneWidget);
      }
      unchanged(app.player, before);
      await app.close();
      expect(app.clock.hasListener, isFalse);
      expect(app.clock.cancelCount, 2);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('T06 不透明路由完整盖住主栏后释放并在返回采用最新快照', (tester) async {
    final app = await mount(tester);
    final before = app.player.state;
    final barElement = tester.element(find.byKey(_barKey));
    expect(app.clock.hasListener, isTrue);
    unawaited(
      app.navigator.currentState!.push<void>(
        PageRouteBuilder<void>(
          opaque: true,
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (context, animation, secondaryAnimation) =>
              const Scaffold(body: Center(child: Text('不透明独立内容'))),
        ),
      ),
    );
    await _flush(tester);
    expect(find.byKey(_barKey), findsNothing);
    expect(app.clock.hasListener, isFalse);
    app.clock.emit(const Duration(seconds: 11));
    await _flush(tester);
    expect(app.clock.hasListener, isFalse);
    app.navigator.currentState!.pop();
    await _flush(tester);
    expect(tester.element(find.byKey(_barKey)), same(barElement));
    expect(app.clock.hasListener, isTrue);
    expect(find.text(_document.lines[1].text), findsOneWidget);
    expect(find.text(_document.lines.first.text), findsNothing);
    unchanged(app.player, before);
    await app.close();
    expect(app.clock.hasListener, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('T06 隐藏主栏不得停止其他可见歌词消费者且最后关闭释放', (tester) async {
    final app = await mount(tester);
    final before = app.player.state;
    final otherConsumer = app.container.listen(
      ikLyricsFrameProvider,
      (_, _) {},
    );
    addTearDown(otherConsumer.close);
    app.fullPage.value = true;
    await _flush(tester);
    expect(find.byKey(_barKey), findsNothing);
    expect(app.clock.hasListener, isTrue);
    app.clock.emit(const Duration(seconds: 11));
    await _flush(tester);
    expect(app.container.read(ikLyricsFrameProvider).index, 1);
    otherConsumer.close();
    await _flush(tester);
    expect(
      app.clock.hasListener,
      isFalse,
      reason: '最后可见消费者关闭后，不应被Offstage共享主栏继续保活。',
    );
    unchanged(app.player, before);
    await app.close();
    expect(tester.takeException(), isNull);
  });

  testWidgets('T06 旧底栏构造可见隐藏恢复销毁均不订阅新clock', (tester) async {
    final app = await mount(tester, legacy: true);
    final before = app.player.state;
    expect(find.text(_document.lines.first.text), findsOneWidget);
    expect(app.clock.hasListener, isFalse);
    app.fullPage.value = true;
    await _flush(tester);
    app.clock.emit(const Duration(seconds: 11));
    app.fullPage.value = false;
    await _flush(tester);
    expect(find.text(_document.lines.first.text), findsOneWidget);
    expect(find.text(_document.lines[1].text), findsNothing);
    expect(app.clock.listenCount, 0);
    expect(app.clock.cancelCount, 0);
    unchanged(app.player, before);
    await app.close();
    expect(app.clock.hasListener, isFalse);
    expect(tester.takeException(), isNull);
  });
}

class _SurfaceClock implements IkPlaybackClockSource {
  _SurfaceClock() {
    _events = StreamController<IkPlaybackClockSnapshot>.broadcast(
      sync: true,
      onListen: () => listenCount++,
      onCancel: () => cancelCount++,
    );
  }

  late final StreamController<IkPlaybackClockSnapshot> _events;
  int listenCount = 0;
  int cancelCount = 0;
  bool get hasListener => _events.hasListener;

  @override
  Duration get elapsed => Duration.zero;

  @override
  IkPlaybackClockSnapshot snapshot = const IkPlaybackClockSnapshot(
    songKey: 'qq:lyrics-surface-lifecycle',
    mediaGeneration: 1,
    position: Duration(seconds: 9),
    status: IkPlaybackClockStatus.paused,
    paused: true,
  );

  @override
  Stream<IkPlaybackClockSnapshot> get snapshots => _events.stream;

  void emit(Duration position) {
    snapshot = IkPlaybackClockSnapshot(
      songKey: snapshot.songKey,
      mediaGeneration: snapshot.mediaGeneration,
      sequence: snapshot.sequence + 1,
      position: position,
      status: IkPlaybackClockStatus.paused,
      paused: true,
    );
    _events.add(snapshot);
  }

  Future<void> close() => _events.close();
}

class _SurfacePlayer extends PlayerNotifier {
  _SurfacePlayer()
    : super(
        audioController: IdleAudioController(),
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
      position: Duration(seconds: 9),
      duration: Duration(seconds: 30),
    );
  }

  final seeks = <Duration>[];

  @override
  Future<void> seek(Duration position) async => seeks.add(position);
}
