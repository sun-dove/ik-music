import 'dart:convert';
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
import 'package:mconnect/features/player/presentation/providers/lyrics_provider.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/l10n/ik_playback_notice_strings.dart';
import 'package:mconnect/l10n/ik_runtime_strings.dart';
import 'package:mconnect/l10n/ik_strings.dart';
import 'package:mconnect/l10n/ik_workspace_strings.dart';
import 'package:mconnect/l10n/video_strings.dart';
import 'package:mconnect/lyrics/models/lyrics_line.dart';
import 'package:mconnect/models/artist.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/ik/ik_lyrics_action.dart';
import 'package:mconnect/video_app/ik/ik_playback_bar.dart';
import 'package:mconnect/video_app/ik/ik_theme.dart';
import 'package:mconnect/video_app/ik/ik_user_gain.dart';
import 'package:mconnect/video_app/multi_source/multi_source_player.dart';
import 'package:mconnect/video_app/multi_source/source_collection.dart';
import 'package:mconnect/video_app/ui/video_theme.dart';
import 'package:mconnect/video_app/video_preferences.dart';

import 'support/content_page_fakes.dart';

const _track = Song(
  id: 'adaptive-auxiliary-song',
  name: '这是自适应底栏验收用的很长曲目名称',
  platform: PlatformType.qq,
  artists: [Artist(id: 'adaptive-artist', name: '验收歌手')],
);

const _document = LyricsDocument(
  format: LyricsFormat.lrc,
  lines: [
    LyricsLine(timestamp: Duration.zero, text: '第一句歌词'),
    LyricsLine(
      timestamp: Duration(seconds: 4),
      text: '这一句歌词很长很长但不能挤走歌曲收藏播放键或者任何右侧工具',
    ),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.mconnect.mconnect/floating_lyrics');
  late Directory scratch;
  late AppDatabase database;

  final controls = find.byKey(const ValueKey('ik-bar-centered-controls'));
  final lyrics = find.byKey(const ValueKey('ik-bar-current-lyrics'));
  final notice = find.byKey(const ValueKey('ik-playback-compact-status'));
  final heart = find.byTooltip(VideoStrings.like);
  final play = find.byTooltip(VideoStrings.play);
  final seek = find.byKey(const ValueKey('ik-bar-seek'));
  final volume = find.byKey(const ValueKey('ik-bar-volume'));
  final queue = find.byKey(const ValueKey('ik-bar-queue'));
  final audio = find.byTooltip(IkWorkspaceStrings.audio);
  final desktopLyrics = find.byKey(const ValueKey('ik-bar-lyrics'));
  final song = find.ancestor(
    of: find.text(_track.name),
    matching: find.byType(InkWell),
  );

  setUpAll(() async {
    scratch = await Directory.systemTemp.createTemp('ik-adaptive-auxiliary-');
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
        !scratch.path
            .split(Platform.pathSeparator)
            .last
            .startsWith('ik-adaptive-auxiliary-')) {
      throw StateError('拒绝删除未知目录');
    }
    if (await scratch.exists()) await scratch.delete(recursive: true);
  });

  Future<
    ({
      ProviderContainer container,
      _AdaptiveBarPlayer? player,
      Future<void> Function() close,
    })
  >
  mount(
    WidgetTester tester, {
    double width = 1480,
    double scale = 1,
    bool failed = false,
    bool inlineLyrics = true,
    bool legacy = false,
    PlayerNotifier? playerNotifier,
    VoidCallback? onOpen,
    VoidCallback? onAudio,
  }) async {
    tester.view.physicalSize = Size(width, 640);
    tester.view.devicePixelRatio = 1;
    final player = playerNotifier == null
        ? _AdaptiveBarPlayer(failed: failed)
        : null;
    final likes = LikesNotifier(database.likesDao, database.songsDao);
    await tester.runAsync(likes.loadAllLikes);
    final container = ProviderContainer(
      overrides: [
        playerProvider.overrideWith((ref) => playerNotifier ?? player!),
        lyricsProvider.overrideWith((ref) async => _document),
        likesProvider.overrideWith((ref) => likes),
        floatingLyricsProvider.overrideWith(
          (ref) => IkStrictFloatingLyricsNotifier(save: (_) async {}),
        ),
      ],
    );
    final playbackBar = legacy
        ? IkPlaybackBar.anchoredSong(
            onOpen: onOpen ?? () {},
            onAudio: onAudio ?? () {},
            inlineLyrics: inlineLyrics,
            contextualErrors: true,
          )
        : IkPlaybackBar.adaptiveAuxiliary(
            onOpen: onOpen ?? () {},
            onAudio: onAudio ?? () {},
            inlineLyrics: inlineLyrics,
            contextualErrors: true,
          );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: IkTheme.from(VideoTheme.light),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Scaffold(
            body: Align(alignment: Alignment.bottomCenter, child: playbackBar),
          ),
        ),
      ),
    );
    await tester.pump();
    var closed = false;
    Future<void> close() async {
      if (closed) return;
      closed = true;
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await tester.pump();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    }

    addTearDown(close);
    return (container: container, player: player, close: close);
  }

  void geometry(
    WidgetTester tester, {
    required String scene,
    required double width,
    required double scale,
    required Finder auxiliary,
  }) {
    List<double> bounds(Finder finder) {
      final rectangle = tester.getRect(finder);
      return [
        rectangle.left,
        rectangle.top,
        rectangle.width,
        rectangle.height,
      ].map((value) => double.parse(value.toStringAsFixed(3))).toList();
    }

    debugPrint(
      '自适应几何 ${jsonEncode({'场景': scene, '窗口宽': width, '字号': scale, '歌曲': bounds(song), '收藏': bounds(heart), '辅助': bounds(auxiliary), '播放控制': bounds(controls), '进度': bounds(seek), '音量': bounds(volume), '队列': bounds(queue)})}',
    );
  }

  void expectOperableLayout(WidgetTester tester, double width) {
    final center = tester.getRect(controls);
    expect(center.center.dx, closeTo(width / 2, 1));
    expect(tester.getCenter(play).dx, closeTo(width / 2, 1));
    expect(center.width, lessThanOrEqualTo(680));
    expect(tester.getRect(song).left, inInclusiveRange(0, 21));
    expect(
      tester.getRect(heart).left - tester.getRect(song).right,
      inInclusiveRange(0, 12),
    );
    for (final target in [
      song,
      heart,
      play,
      seek,
      volume,
      audio,
      queue,
      desktopLyrics,
    ]) {
      expect(target.hitTestable(), findsOneWidget);
      final rectangle = tester.getRect(target);
      expect(rectangle.left, greaterThanOrEqualTo(0));
      expect(rectangle.right, lessThanOrEqualTo(width));
      expect(rectangle.top, greaterThanOrEqualTo(0));
      expect(rectangle.bottom, lessThanOrEqualTo(640));
    }
    expect(tester.takeException(), isNull);
  }

  for (final width in [1920.0, 1480.0, 1440.0, 1312.0, 1200.0]) {
    for (final failed in [false, true]) {
      testWidgets('A01 $width 普通字号${failed ? '失败摘要' : '歌词'}优先在歌曲旁边', (
        tester,
      ) async {
        await mount(tester, width: width, failed: failed);
        final auxiliary = failed ? notice : lyrics;
        geometry(
          tester,
          scene: failed ? '失败' : '歌词',
          width: width,
          scale: 1,
          auxiliary: auxiliary,
        );
        expectOperableLayout(tester, width);
        final auxiliaryRect = tester.getRect(auxiliary);
        if (width != 1200 || !failed) {
          expect(
            auxiliaryRect.center.dy,
            closeTo(tester.getCenter(song).dy, 1),
          );
          expect(
            auxiliaryRect.left - tester.getRect(heart).right,
            greaterThanOrEqualTo(11),
          );
        } else {
          expect(tester.getSize(controls).width, greaterThanOrEqualTo(280));
        }
        expect(auxiliaryRect.overlaps(tester.getRect(controls)), isFalse);
        if (width == 1920) {
          expect(tester.getSize(controls).width, 680);
        } else {
          expect(tester.getSize(controls).width, lessThan(680));
        }
      });
    }
  }

  for (final (width, scale) in <(double, double)>[
    (1024, 1),
    (960, 1),
    (800, 1),
    (720, 1),
    (390, 1),
    (320, 1),
    (1440, 1.5),
    (1312, 1.5),
    (1024, 1.5),
    (800, 1.5),
    (720, 1.5),
    (390, 1.5),
    (320, 1.5),
  ]) {
    for (final failed in [false, true]) {
      testWidgets('A02 $width / $scale ${failed ? '失败' : '歌词'}窄窗大字不遮挡操作', (
        tester,
      ) async {
        await mount(tester, width: width, scale: scale, failed: failed);
        final auxiliary = failed ? notice : lyrics;
        geometry(
          tester,
          scene: failed ? '窄窗失败' : '窄窗歌词',
          width: width,
          scale: scale,
          auxiliary: auxiliary,
        );
        expectOperableLayout(tester, width);
        final auxiliaryRect = tester.getRect(auxiliary);
        final songRect = tester.getRect(song);
        final isInline =
            (auxiliaryRect.center.dy - songRect.center.dy).abs() < 1;
        if (isInline) {
          expect(auxiliaryRect.left, greaterThan(tester.getRect(heart).right));
        } else {
          expect(auxiliaryRect.top, greaterThanOrEqualTo(songRect.bottom));
        }
        expect(auxiliaryRect.overlaps(tester.getRect(controls)), isFalse);
        expect(auxiliaryRect.right, lessThanOrEqualTo(width));
        if (failed) {
          expect(
            find
                .widgetWithText(TextButton, IkRuntimeStrings.retry)
                .hitTestable(),
            findsOneWidget,
          );
          expect(
            find
                .widgetWithText(TextButton, IkPlaybackNoticeStrings.details)
                .hitTestable(),
            findsOneWidget,
          );
        }
      });
    }
  }

  testWidgets('A03 同会话缩放往返不替换播放器，歌词换句不移动控制', (tester) async {
    var detailOpens = 0;
    final mounted = await mount(tester, onOpen: () => detailOpens++);
    final initialPlayer = mounted.container.read(playerProvider.notifier);
    for (final width in [1480.0, 1024.0, 800.0, 390.0, 1920.0, 1480.0]) {
      tester.view.physicalSize = Size(width, 640);
      await tester.pump();
      expectOperableLayout(tester, width);
      expect(
        mounted.container.read(playerProvider.notifier),
        same(initialPlayer),
      );
    }
    final areas = [song, heart, lyrics, controls, volume, queue];
    final before = areas.map(tester.getRect).toList();
    expect(find.text('第一句歌词'), findsOneWidget);
    mounted.player!.publish(
      const PlayerState(
        currentSong: _track,
        duration: Duration(minutes: 3),
        position: Duration(seconds: 5),
      ),
    );
    await tester.pump();
    expect(find.text(_document.lines.last.text), findsOneWidget);
    expect(areas.map(tester.getRect).toList(), before);
    await tester.tap(lyrics);
    await tester.tap(song);
    expect(detailOpens, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('A04 缩短进度后仍能定位、音量、播放、音效和队列', (tester) async {
    var audioOpens = 0;
    final mounted = await mount(tester, onAudio: () => audioOpens++);
    expect(tester.getSize(controls).width, lessThan(680));
    await tester.tap(seek);
    expect(mounted.player!.seeks, isNotEmpty);
    expect(mounted.player!.seeks.last, greaterThan(Duration.zero));
    await tester.tap(volume);
    await tester.pump();
    expect(mounted.container.read(ikUserGainProvider).gain, lessThan(1));
    await tester.tap(play);
    expect(mounted.player!.toggles, 1);
    await tester.tap(audio);
    expect(audioOpens, 1);
    await tester.tap(queue);
    await tester.pumpAndSettle();
    expect(find.text(IkStrings.emptyQueue).hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip(IkStrings.close));
    await tester.pumpAndSettle();
    expect(find.text(IkStrings.emptyQueue), findsNothing);
    expectOperableLayout(tester, 1480);
  });

  testWidgets('A05 失败摘要同行，详情可开关并重试原歌曲', (tester) async {
    final mounted = await mount(tester, failed: true);
    final details = find.widgetWithText(
      TextButton,
      IkPlaybackNoticeStrings.details,
    );
    expect(lyrics, findsNothing);
    expect(tester.getCenter(notice).dy, closeTo(tester.getCenter(song).dy, 1));
    await tester.tap(details);
    await tester.pumpAndSettle();
    expect(find.text(_AdaptiveBarPlayer.failure).hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip(IkStrings.close));
    await tester.pumpAndSettle();
    expect(find.text(_AdaptiveBarPlayer.failure), findsNothing);
    await tester.tap(find.widgetWithText(TextButton, IkRuntimeStrings.retry));
    expect(mounted.player!.retried, [same(_track)]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('A06 不启用辅助歌词时不预留空槽', (tester) async {
    await mount(tester, inlineLyrics: false);
    expect(lyrics, findsNothing);
    expect(notice, findsNothing);
    expect(tester.getSize(controls).width, 680);
    expectOperableLayout(tester, 1480);
  });

  testWidgets('A07 旧anchoredSong调用保留原中心预算和辅助换行', (tester) async {
    await mount(tester, legacy: true);
    expect(tester.getSize(controls).width, 680);
    expect(
      tester.getRect(lyrics).top,
      greaterThanOrEqualTo(tester.getRect(song).bottom),
    );
    expectOperableLayout(tester, 1480);
  });

  testWidgets('A08 当前曲目清空再切短标题时不遗留辅助预算', (tester) async {
    final mounted = await mount(tester);
    final playButton = find.widgetWithIcon(
      IconButton,
      Icons.play_arrow_rounded,
    );
    expect(tester.getSize(controls).width, lessThan(680));
    mounted.player!.publish(const PlayerState());
    await tester.pump();
    expect(find.text(IkWorkspaceStrings.noTrack), findsOneWidget);
    expect(lyrics, findsNothing);
    expect(notice, findsNothing);
    expect(heart, findsNothing);
    expect(tester.getSize(controls).width, 680);
    expect(tester.widget<IconButton>(playButton).onPressed, isNull);
    expect(tester.widget<Slider>(seek).onChanged, isNull);
    expect(tester.getCenter(controls).dx, closeTo(740, 1));
    expect(tester.takeException(), isNull);

    const shortTrack = Song(
      id: 'adaptive-short-song',
      name: '歌',
      platform: PlatformType.qq,
      artists: [],
    );
    mounted.player!.publish(
      const PlayerState(
        currentSong: shortTrack,
        duration: Duration(minutes: 3),
      ),
    );
    await tester.pump();
    final shortSong = find.ancestor(
      of: find.text(shortTrack.name),
      matching: find.byType(InkWell),
    );
    expect(tester.getSize(controls).width, 680);
    expect(
      tester.getCenter(lyrics).dy,
      closeTo(tester.getCenter(shortSong).dy, 1),
    );
    expect(
      tester.getRect(lyrics).left,
      greaterThan(tester.getRect(heart).right),
    );
    expect(tester.widget<IconButton>(playButton).onPressed, isNotNull);
    expect(tester.widget<Slider>(seek).onChanged, isNotNull);
    expect(tester.takeException(), isNull);
  });

  for (final width in [1480.0, 1312.0]) {
    testWidgets('A09 $width 多源待继续摘要同行且调用原继续入口', (tester) async {
      final sources = SourceSettings(VideoPreferences(Hive.box('settings')));
      addTearDown(sources.dispose);
      final player = _ContinueBarPlayer(sources);
      final mounted = await mount(tester, width: width, playerNotifier: player);
      try {
        mounted.container
            .read(sourcePlaybackViewProvider.notifier)
            .state = const SourcePlaybackView(
          message: IkPlaybackNoticeStrings.pending,
          details: _ContinueBarPlayer.attempts,
          canContinue: true,
        );
        await tester.pump();
        geometry(
          tester,
          scene: '多源待继续',
          width: width,
          scale: 1,
          auxiliary: notice,
        );
        expectOperableLayout(tester, width);
        final continuation = find.widgetWithText(
          TextButton,
          IkPlaybackNoticeStrings.continueTrying,
        );
        final details = find.widgetWithText(
          TextButton,
          IkPlaybackNoticeStrings.details,
        );
        expect(find.text(IkPlaybackNoticeStrings.pending), findsOneWidget);
        expect(
          find.widgetWithText(TextButton, IkRuntimeStrings.retry),
          findsNothing,
        );
        expect(lyrics, findsNothing);
        final bounds = tester.getRect(notice);
        expect(bounds.center.dy, closeTo(tester.getCenter(song).dy, 1));
        expect(
          bounds.left,
          greaterThanOrEqualTo(tester.getRect(heart).right + 11),
        );
        expect(
          bounds.right,
          lessThanOrEqualTo(tester.getRect(controls).left - 12),
        );
        expect(continuation.hitTestable(), findsOneWidget);
        expect(details.hitTestable(), findsOneWidget);
        await tester.tap(details);
        await tester.pumpAndSettle();
        expect(
          find.text(_ContinueBarPlayer.failure).hitTestable(),
          findsOneWidget,
        );
        expect(
          find.text(_ContinueBarPlayer.attempts).hitTestable(),
          findsOneWidget,
        );
        await tester.tap(find.byTooltip(IkStrings.close));
        await tester.pumpAndSettle();
        await tester.tap(continuation);
        await tester.pump();
        expect(player.continued, 1);
        expect(player.restarted, isEmpty);
        expect(
          mounted.container.read(playerProvider).currentSong,
          same(_track),
        );
        expect(mounted.container.read(playerProvider).isTransitioning, isTrue);
        expect(mounted.container.read(playerProvider).error, isNull);
        expect(notice, findsNothing);
        expect(find.text(IkPlaybackNoticeStrings.pending), findsNothing);
        expect(continuation, findsNothing);
        expect(tester.widget<Slider>(seek).onChanged, isNull);
        expect(tester.takeException(), isNull);
      } finally {
        await mounted.close();
      }
    });
  }
}

class _AdaptiveBarPlayer extends PlayerNotifier {
  _AdaptiveBarPlayer({bool failed = false})
    : super(
        audioController: IdleAudioController(),
        audioControllerFactory: IdleAudioController.new,
        keepAliveController: const NoopPlaybackKeepAliveController(),
        notificationController: const NoopPlaybackNotificationController(),
        stuckWatchdogInterval: Duration.zero,
        playbackHealthCheckInterval: Duration.zero,
        playbackMemorySaveInterval: Duration.zero,
      ) {
    state = PlayerState(
      currentSong: _track,
      duration: const Duration(minutes: 3),
      error: failed ? failure : null,
    );
  }

  static const failure = '音源没有返回可播放的地址';
  final seeks = <Duration>[];
  final retried = <Song>[];
  int toggles = 0;

  void publish(PlayerState next) => state = next;

  @override
  Future<void> playSong(Song song) async => retried.add(song);

  @override
  Future<void> togglePlay() async => toggles++;

  @override
  Future<void> seek(Duration position) async => seeks.add(position);
}

class _ContinueBarPlayer extends MultiSourceVideoPlayerNotifier {
  _ContinueBarPlayer(SourceSettings sources)
    : super(
        settings: sources,
        router: PreparedSourceRouter(
          platformResolver: (type) => FakeContentPlatform(type: type),
          fixedQuality: (_) => AudioLevel.low,
        ),
        resolve: (_, candidate, _) => throw StateError('布局验收不访问音源'),
        audioController: IdleAudioController(),
        audioControllerFactory: IdleAudioController.new,
        keepAliveController: const NoopPlaybackKeepAliveController(),
        notificationController: const NoopPlaybackNotificationController(),
      ) {
    state = const PlayerState(
      currentSong: _track,
      duration: Duration(minutes: 3),
      error: failure,
    );
  }

  static const failure = '首轮尝试结束，还有候选音源尚未尝试';
  static const attempts = '已尝试 5 项，剩余 57 项';
  int continued = 0;
  final restarted = <Song>[];

  @override
  Future<void> continueSources() async {
    continued++;
    state = state.copyWith(error: () => null, isTransitioning: true);
  }

  @override
  Future<void> playSong(Song song) async => restarted.add(song);
}
