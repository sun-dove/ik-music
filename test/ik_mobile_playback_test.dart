import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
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
import 'package:mconnect/features/player/presentation/providers/lyrics_offset_provider.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/lyrics/models/lyrics_line.dart';
import 'package:mconnect/models/artist.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/platform/base/platform_registry.dart';
import 'package:mconnect/l10n/ik_contextual_error_strings.dart';
import 'package:mconnect/l10n/ik_playback_notice_strings.dart';
import 'package:mconnect/video_app/ik/ik_lyrics_action.dart';
import 'package:mconnect/video_app/ik/ik_player_lyrics_style.dart';
import 'package:mconnect/video_app/ik/ik_lyrics_style_panel.dart';
import 'package:mconnect/video_app/ik/ik_playback_clock.dart';
import 'package:mconnect/video_app/ik/ik_single_font_preview.dart';
import 'package:mconnect/video_app/ik/ik_timed_lyric_text.dart';
import 'package:mconnect/video_app/ik/ik_user_gain.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_playback.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_preview.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_scope.dart';
import 'package:mconnect/video_app/ik/ik_workspace_theme.dart';
import 'package:mconnect/video_app/multi_source/multi_source_player.dart';
import 'package:mconnect/video_app/multi_source/source_collection.dart';
import 'package:mconnect/video_app/ui/video_theme.dart';
import 'package:mconnect/video_app/video_preferences.dart';

import 'support/content_page_fakes.dart';

const _song = Song(
  id: 'mobile-playback-song',
  name: '手机播放验收歌曲与很长的现场录音标题',
  platform: PlatformType.qq,
  artists: [Artist(id: 'mobile-artist', name: '手机验收歌手与合作演唱者')],
  duration: Duration(minutes: 4),
);

const _layouts = [
  (size: Size(320, 568), scale: 1.0),
  (size: Size(320, 640), scale: 1.5),
  (size: Size(360, 800), scale: 1.0),
  (size: Size(393, 852), scale: 1.3),
  (size: Size(430, 932), scale: 2.0),
  (size: Size(640, 360), scale: 1.3),
  (size: Size(800, 360), scale: 1.0),
  (size: Size(320, 360), scale: 1.5),
  (size: Size(719, 900), scale: 1.0),
  (size: Size(720, 900), scale: 1.0),
  (size: Size(721, 900), scale: 1.0),
];

Widget _mini() => IkMobileMiniPlayer(onOpen: () {});

Widget _player() => IkMobilePlayerPage(onAudio: () {});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory scratch;
  late AppDatabase database;

  setUpAll(() async {
    scratch = await Directory.systemTemp.createTemp('ik-mobile-playback-');
    Hive.init(scratch.path);
    await Hive.openBox<dynamic>('settings');
    database = AppDatabase.forTesting(NativeDatabase.memory());
    await database.customSelect('SELECT 1').get();
  });

  setUp(() => PlatformUtils.setDebugOverride(AppPlatform.android));
  tearDown(() => PlatformUtils.setDebugOverride(null));

  tearDownAll(() async {
    await database.close();
    await Hive.close();
    final target = scratch.absolute.path;
    final parent = Directory.systemTemp.absolute.path;
    if (!target.startsWith('$parent${Platform.pathSeparator}') ||
        !scratch.uri.pathSegments
            .where((part) => part.isNotEmpty)
            .last
            .startsWith('ik-mobile-playback-')) {
      throw StateError('拒绝删除非本门创建的临时目录');
    }
    if (await scratch.exists()) await scratch.delete(recursive: true);
  });

  Future<({ProviderContainer container, _MobilePlayer player})> mount(
    WidgetTester tester,
    Widget child, {
    Size size = const Size(360, 800),
    double scale = 1,
    PlayerState? state,
    LyricsDocument? lyrics,
    Future<LyricsDocument?> Function()? loadLyrics,
    PlayerNotifier? alternatePlayer,
    bool vinyl = false,
    bool refinedPages = false,
    IkPlaybackClockSource? lyricsClock,
    SourcePlaybackView source = const SourcePlaybackView(),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    final player = _MobilePlayer()
      ..publish(
        state ??
            const PlayerState(
              currentSong: _song,
              playlist: [_song],
              currentIndex: 0,
              duration: Duration(minutes: 4),
              position: Duration(seconds: 43),
              isPlaying: true,
            ),
      );
    final likes = LikesNotifier(database.likesDao, database.songsDao);
    await tester.runAsync(likes.loadAllLikes);
    final container = ProviderContainer(
      overrides: [
        if (vinyl) ikMobileVinylPlayerProvider.overrideWithValue(true),
        if (lyricsClock != null)
          ikAndroidLyricClockProvider.overrideWithValue(lyricsClock),
        playerProvider.overrideWith((ref) => alternatePlayer ?? player),
        lyricsProvider.overrideWith(
          (ref) async => loadLyrics != null
              ? loadLyrics()
              : lyrics ?? const LyricsDocument(),
        ),
        sourcePlaybackViewProvider.overrideWith((ref) => source),
        lyricsOffsetStoreProvider.overrideWithValue(_MobileLyricsOffsetStore()),
        likesProvider.overrideWith((ref) => likes),
        floatingLyricsProvider.overrideWith(
          (ref) => IkStrictFloatingLyricsNotifier(save: (_) async {}),
        ),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: IkWorkspaceTheme.aligned(VideoTheme.light),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: refinedPages
                ? IkMobileScope.configured(
                    onRecent: () {},
                    compactDetails: true,
                    refinedPages: true,
                    child: child!,
                  )
                : child!,
          ),
          home: child,
        ),
      ),
    );
    await tester.pump();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      if (alternatePlayer != null) player.dispose();
      await tester.pump();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    return (container: container, player: player);
  }

  for (final layout in const [
    (size: Size(320, 640), scale: 1.5),
    (size: Size(393, 852), scale: 1.0),
  ]) {
    testWidgets('新版手机队列全部20首单击选中双击播放 ${layout.size}/${layout.scale}', (
      tester,
    ) async {
      final songs = List.generate(
        20,
        (index) => Song(
          id: 'refined-queue-$index',
          platform: PlatformType.qq,
          name: '新版队列第${index + 1}首',
          artists: const [Artist(id: 'queue-artist', name: '队列歌手')],
        ),
      );
      Song? moreSong;
      final app = await mount(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showIkMobileQueue(
                context,
                onSongMore: (song) => moreSong = song,
              ),
              child: const Text('打开新版队列'),
            ),
          ),
        ),
        size: layout.size,
        scale: layout.scale,
        refinedPages: true,
        state: PlayerState(
          currentSong: songs.first,
          playlist: songs,
          currentIndex: 0,
        ),
      );
      await tester.tap(find.text('打开新版队列'));
      await tester.pumpAndSettle();
      final scrollable = find.descendant(
        of: find.byKey(const ValueKey('ik-mobile-queue-scroll')),
        matching: find.byType(Scrollable),
      );
      for (var index = 0; index < songs.length; index++) {
        final row = find.byKey(ValueKey('ik-mobile-queue-row-$index'));
        await tester.scrollUntilVisible(row, 80, scrollable: scrollable);
        await tester.ensureVisible(find.text(songs[index].name));
        await tester.tap(find.text(songs[index].name));
        await tester.pump(const Duration(milliseconds: 400));
        expect(app.player.queueCalls, hasLength(index));
        await tester.tap(find.text(songs[index].name));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(find.text(songs[index].name));
        await tester.pumpAndSettle();
        expect(app.player.queueCalls.last, index);
        expect(app.player.lastQueue, same(songs));
        expect(
          find.byKey(const ValueKey('ik-mobile-queue-sheet')),
          findsOneWidget,
        );
      }
      expect(app.player.queueCalls, List.generate(20, (index) => index));
      await tester.tap(find.byKey(const ValueKey('ik-mobile-queue-more-19')));
      await tester.pumpAndSettle();
      expect(moreSong, songs.last);
      expect(app.player.queueCalls, hasLength(20));
      expect(find.byKey(const ValueKey('ik-mobile-queue-sheet')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final layout in const [
    (size: Size(640, 360), scale: 1.3),
    (size: Size(800, 360), scale: 1.0),
    (size: Size(320, 360), scale: 1.5),
  ]) {
    final label = '${layout.size.width}×${layout.size.height}/${layout.scale}';
    testWidgets('MOBILE SHORT 短高首屏曲名歌手完整可见且播放歌词可达 $label', (tester) async {
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
      tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      final app = await mount(
        tester,
        _player(),
        size: layout.size,
        scale: layout.scale,
        lyrics: const LyricsDocument(
          format: LyricsFormat.lrc,
          lines: [LyricsLine(timestamp: Duration.zero, text: '短高屏当前歌词')],
        ),
      );
      final content = find.byKey(const ValueKey('ik-mobile-player-content'));
      final viewport = tester.getRect(content);
      final title = find.text(_song.name);
      final artist = find.text(_song.artistNames);
      for (final text in [title, artist]) {
        expect(text.hitTestable(), findsOneWidget, reason: '首屏不滚动即可读到曲目信息');
        final rectangle = tester.getRect(text);
        expect(rectangle.left, greaterThanOrEqualTo(viewport.left));
        expect(rectangle.right, lessThanOrEqualTo(viewport.right));
        expect(rectangle.top, greaterThanOrEqualTo(viewport.top));
        expect(
          rectangle.bottom,
          lessThanOrEqualTo(viewport.bottom),
          reason: '曲名与歌手的完整文字行不能被正文可视区裁切',
        );
      }
      expect(tester.getRect(title).overlaps(tester.getRect(artist)), isFalse);
      final safeBounds = Rect.fromLTRB(
        0,
        24,
        layout.size.width,
        layout.size.height - 24,
      );
      void expectControl(String name) {
        final control = find.byKey(ValueKey('ik-mobile-player-$name'));
        expect(control.hitTestable(), findsOneWidget);
        final rectangle = tester.getRect(control);
        expect(rectangle.width, greaterThanOrEqualTo(48));
        expect(rectangle.height, greaterThanOrEqualTo(48));
        expect(rectangle.left, greaterThanOrEqualTo(safeBounds.left));
        expect(rectangle.right, lessThanOrEqualTo(safeBounds.right));
        expect(rectangle.top, greaterThanOrEqualTo(safeBounds.top));
        expect(rectangle.bottom, lessThanOrEqualTo(safeBounds.bottom));
      }

      for (final name in ['mode', 'previous', 'toggle', 'next', 'queue']) {
        expectControl(name);
      }
      final showLyrics = find.byKey(
        const ValueKey('ik-mobile-player-show-lyrics'),
      );
      await Scrollable.ensureVisible(tester.element(showLyrics), alignment: .5);
      await tester.pump();
      expectControl('show-lyrics');
      final lyricsButton = tester.getRect(showLyrics);
      expect(lyricsButton.top, greaterThanOrEqualTo(viewport.top));
      expect(lyricsButton.bottom, lessThanOrEqualTo(viewport.bottom));
      await tester.tap(showLyrics);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.text('短高屏当前歌词').hitTestable(), findsOneWidget);
      expectControl('show-cover');
      for (final name in ['mode', 'previous', 'toggle', 'next', 'queue']) {
        expectControl(name);
      }
      expect(app.container.read(playerProvider).position.inSeconds, 43);
      expect(app.player.plays, isEmpty);
      expect(app.player.seeks, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  for (final layout in _layouts) {
    final label = '${layout.size.width}×${layout.size.height}/${layout.scale}';

    testWidgets('手机迷你播放器单行且无桌面滑杆 $label', (tester) async {
      await mount(
        tester,
        Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              key: const ValueKey('mobile-mini-under-test'),
              child: _mini(),
            ),
          ),
        ),
        size: layout.size,
        scale: layout.scale,
      );
      final bounds = tester.getRect(
        find.byKey(const ValueKey('mobile-mini-under-test')),
      );
      expect(
        bounds.height,
        lessThanOrEqualTo(72 + 40 * (layout.scale - 1)),
        reason: '手机常驻播放不能继续使用桌面多行控制台',
      );
      expect(find.byType(Slider), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('手机完整播放只保留一处拖动进度 $label', (tester) async {
      final app = await mount(
        tester,
        _player(),
        size: layout.size,
        scale: layout.scale,
      );
      expect(
        find.byType(Slider),
        findsOneWidget,
        reason: '不叠桌面音量、歌词字号滑杆或第二套播放栏',
      );
      expect(app.player.plays, isEmpty);
      expect(app.player.seeks, isEmpty);
      expect(app.container.read(playerProvider).position.inSeconds, 43);
      for (final name in ['mode', 'previous', 'toggle', 'next', 'queue']) {
        final control = find.byKey(ValueKey('ik-mobile-player-$name'));
        final rectangle = tester.getRect(control);
        expect(rectangle.width, greaterThanOrEqualTo(48));
        expect(rectangle.height, greaterThanOrEqualTo(48));
        expect((Offset.zero & layout.size).contains(rectangle.center), isTrue);
        expect(control.hitTestable(), findsOneWidget);
      }
      await tester.tap(find.byKey(const ValueKey('ik-mobile-player-toggle')));
      await tester.tap(find.byKey(const ValueKey('ik-mobile-player-next')));
      await tester.tap(find.byKey(const ValueKey('ik-mobile-player-previous')));
      expect(app.player.toggles, 1);
      expect(app.player.nextCalls, ikAndroidPagePreview ? 0 : 1);
      expect(app.player.previousCalls, ikAndroidPagePreview ? 0 : 1);
      expect(app.player.queueNextCalls, ikAndroidPagePreview ? 1 : 0);
      expect(app.player.queuePreviousCalls, ikAndroidPagePreview ? 1 : 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('手机队列贴底且保留同一播放器 $label', (tester) async {
      final app = await mount(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showIkMobileQueue(context),
              child: const Text('打开队列'),
            ),
          ),
        ),
        size: layout.size,
        scale: layout.scale,
      );
      await tester.tap(find.text('打开队列'));
      await tester.pumpAndSettle();
      final panel = find.byKey(const ValueKey('ik-mobile-queue-sheet'));
      expect(
        tester.getRect(panel).bottom,
        closeTo(layout.size.height, 1),
        reason: '手机队列是底部面板，不是桌面侧边悬浮窗',
      );
      expect(app.player.plays, isEmpty);
      expect(app.container.read(playerProvider.notifier), same(app.player));
      expect(tester.takeException(), isNull);
    });

    testWidgets('手机队列全部20首可达且精确调用旧队列动作 $label', (tester) async {
      final songs = List.generate(
        20,
        (index) => Song(
          id: 'mobile-queue-$index',
          platform: PlatformType.qq,
          name: '队列第${index + 1}首长标题验收歌曲',
          artists: const [Artist(id: 'queue-artist', name: '队列验收歌手')],
        ),
      );
      final app = await mount(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showIkMobileQueue(context),
              child: const Text('打开完整队列'),
            ),
          ),
        ),
        size: layout.size,
        scale: layout.scale,
        state: PlayerState(
          currentSong: songs.first,
          playlist: songs,
          currentIndex: 0,
        ),
      );
      await tester.tap(find.text('打开完整队列'));
      await tester.pumpAndSettle();
      final scrollable = find.descendant(
        of: find.byKey(const ValueKey('ik-mobile-queue-scroll')),
        matching: find.byType(Scrollable),
      );
      for (var index = 0; index < songs.length; index++) {
        final row = find.byKey(ValueKey('ik-mobile-queue-row-$index'));
        await tester.scrollUntilVisible(row, 80, scrollable: scrollable);
        await tester.tap(row);
        await tester.pump();
        expect(app.player.queueCalls.last, index);
        expect(app.player.lastQueue, same(songs));
        expect(row.hitTestable(), findsOneWidget);
      }
      expect(app.player.queueCalls, List.generate(20, (index) => index));
      expect(tester.takeException(), isNull);
    });

    testWidgets('手机失败详情全部61候选可达并拒绝旧曲重试 $label', (tester) async {
      final details = List.generate(
        61,
        (index) => '候选${index + 1} · 完整人工音源与音质尝试记录',
      ).join('\n');
      final app = await mount(
        tester,
        Scaffold(
          body: Align(alignment: Alignment.bottomCenter, child: _mini()),
        ),
        size: layout.size,
        scale: layout.scale,
        state: const PlayerState(currentSong: _song, error: '人工音源均未取得完整媒体'),
        source: SourcePlaybackView(details: details),
      );
      await tester.tap(find.byKey(const ValueKey('ik-mobile-mini-details')));
      await tester.pumpAndSettle();
      final panel = find.byKey(const ValueKey('ik-mobile-playback-details'));
      expect(tester.getRect(panel).bottom, closeTo(layout.size.height, 1));
      final scrollable = find.descendant(
        of: find.byKey(const ValueKey('ik-mobile-playback-details-scroll')),
        matching: find.byType(Scrollable),
      );
      for (var index = 0; index < 61; index++) {
        final record = find.byKey(ValueKey('ik-mobile-attempt-$index'));
        await tester.scrollUntilVisible(record, 80, scrollable: scrollable);
        await Scrollable.ensureVisible(tester.element(record), alignment: .5);
        await tester.pump();
        expect(record.hitTestable(), findsOneWidget);
      }
      app.player.publish(
        const PlayerState(
          currentSong: Song(
            id: 'replacement',
            platform: PlatformType.qq,
            name: '下一首',
            artists: [],
          ),
          error: '下一首的错误',
        ),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('ik-mobile-playback-retry')),
        findsNothing,
      );
      expect(find.text('歌曲已切换，请关闭后查看当前歌曲'), findsOneWidget);
      expect(app.player.plays, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('无当前曲不占据不可用的手机迷你播放器', (tester) async {
    await mount(
      tester,
      Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: SizedBox(
            key: const ValueKey('mobile-empty-under-test'),
            child: _mini(),
          ),
        ),
      ),
      state: const PlayerState(),
    );
    expect(
      tester
          .getSize(find.byKey(const ValueKey('mobile-empty-under-test')))
          .height,
      0,
    );
    expect(find.byType(Slider), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('手机更多保留应用增益静音与三个设置入口', (tester) async {
    var audio = 0, lyrics = 0, timer = 0;
    final app = await mount(
      tester,
      IkMobilePlayerPage(
        onAudio: () => audio++,
        onLyricsSettings: () => lyrics++,
        onSleepTimer: () => timer++,
      ),
    );
    Future<void> openMore() async {
      await tester.tap(find.byKey(const ValueKey('ik-mobile-player-more')));
      await tester.pumpAndSettle();
    }

    await openMore();
    final volume = tester.widget<Slider>(
      find.byKey(const ValueKey('ik-mobile-player-volume')),
    );
    volume.onChanged!(.42);
    await tester.pump();
    expect(app.container.read(ikUserGainProvider).gain, .42);
    await tester.tap(find.byKey(const ValueKey('ik-mobile-player-mute')));
    await tester.pump();
    expect(app.container.read(ikUserGainProvider).gain, 0);
    await tester.tap(find.byKey(const ValueKey('ik-mobile-player-mute')));
    await tester.pump();
    expect(app.container.read(ikUserGainProvider).gain, .42);
    await tester.tap(find.text('音质与音效'));
    await tester.pumpAndSettle();
    await openMore();
    await tester.tap(find.text('睡眠定时'));
    await tester.pumpAndSettle();
    await openMore();
    await tester.tap(find.text('悬浮歌词'));
    await tester.pumpAndSettle();
    expect((audio, lyrics, timer), (1, 1, 1));
    expect(app.player.plays, isEmpty);
    expect(app.container.read(playerProvider).position.inSeconds, 43);
    expect(tester.takeException(), isNull);
  });

  for (final mini in [false, true]) {
    testWidgets('自动找源手机${mini ? '迷你栏' : '播放页'}可取消且不显示尝试细节', (tester) async {
      final settings = SourceSettings(VideoPreferences(Hive.box('settings')))
        ..load();
      final player = _SourceMobilePlayer(settings)
        ..publish(const PlayerState(currentSong: _song, error: '旧候选的失败记录'));
      final app = await mount(
        tester,
        mini
            ? Scaffold(body: _mini())
            : IkMobileScope.configured(
                onRecent: () {},
                compactDetails: true,
                child: _player(),
              ),
        vinyl: !mini,
        alternatePlayer: player,
        source: const SourcePlaybackView(
          automatic: true,
          busy: true,
          message: '正在准备播放…',
          details: '内部候选列表',
          sourceName: '未播候选',
        ),
      );
      final cancel = find.byTooltip('取消');
      expect(cancel.hitTestable(), findsOneWidget);
      expect(
        find.descendant(
          of: cancel,
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: cancel, matching: find.byIcon(Icons.close_rounded)),
        findsNothing,
      );
      if (!mini) {
        expect(
          tester
              .widget<CircularProgressIndicator>(
                find.descendant(
                  of: cancel,
                  matching: find.byType(CircularProgressIndicator),
                ),
              )
              .color,
          Theme.of(tester.element(cancel)).colorScheme.onPrimary,
        );
      }
      expect(find.text('正在准备播放…'), findsWidgets);
      expect(find.textContaining('候选'), findsNothing);
      await tester.tap(cancel);
      expect(player.pauses, 1);
      if (!mini) {
        expect(
          find.byKey(const ValueKey('ik-mobile-vinyl-body')),
          findsOneWidget,
        );
      }
      await tester.tap(find.byTooltip('下一首'));
      expect(player.skips, ikAndroidPagePreview ? 0 : 1);
      expect(player.queueSkips, ikAndroidPagePreview ? 1 : 0);
      final source = app.container.read(sourcePlaybackViewProvider.notifier);
      for (final remaining in [true, false]) {
        final reason = remaining ? '连接超时' : '这首歌暂时无法播放';
        player.publish(
          const PlayerState(currentSong: _song, error: '不应显示的旧候选错误'),
        );
        source.state = SourcePlaybackView(
          automatic: true,
          message: reason,
          details: '内部候选列表',
          sourceName: '未播候选',
          canContinue: remaining,
        );
        await tester.pump();
        final entry = find.byKey(
          ValueKey(
            mini ? 'ik-mobile-mini-details' : 'ik-mobile-player-details',
          ),
        );
        await tester.tap(entry);
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 400));
        final sheet = find.byKey(const ValueKey('ik-mobile-playback-details'));
        expect(
          find.descendant(of: sheet, matching: find.text(reason)),
          findsOneWidget,
        );
        expect(find.textContaining('候选'), findsNothing);
        expect(find.text('继续尝试'), findsNothing);
        await tester.tap(find.widgetWithText(FilledButton, '重试'));
        await tester.pump();
        expect(player.continued, 1);
        expect(player.restarted, remaining ? isEmpty : [_song]);
        await tester.tap(
          find.byKey(const ValueKey('ik-mobile-playback-details-close')),
        );
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 400));
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      app.container.dispose();
      settings.dispose();
      await tester.pump();
    });
  }

  for (final reset in [false, true]) {
    testWidgets('手机失败详情继续或播放器重置重播 reset=$reset', (tester) async {
      final settings = SourceSettings(VideoPreferences(Hive.box('settings')))
        ..load();
      final player = _SourceMobilePlayer(settings)
        ..publish(
          PlayerState(
            currentSong: _song,
            error: reset
                ? IkContextualErrorStrings.playerResetReason
                : '尚有候选未尝试',
          ),
        );
      final app = await mount(
        tester,
        Scaffold(body: _mini()),
        alternatePlayer: player,
        source: const SourcePlaybackView(canContinue: true),
      );
      await tester.tap(find.byKey(const ValueKey('ik-mobile-mini-details')));
      await tester.pumpAndSettle();
      expect(
        find.text(
          reset
              ? IkContextualErrorStrings.replay
              : IkPlaybackNoticeStrings.continueTrying,
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('ik-mobile-playback-retry')));
      await tester.pump();
      expect(player.continued, reset ? 0 : 1);
      expect(player.restarted, reset ? [_song] : isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      app.container.dispose();
      await tester.pump();
    });
  }

  testWidgets('安卓冷启动暂停留声机与完整歌词使用保存进度', (tester) async {
    final app = await mount(
      tester,
      _player(),
      refinedPages: true,
      vinyl: true,
      lyricsClock: const _RestoredPausedClock(),
      state: const PlayerState(
        currentSong: _song,
        playlist: [_song],
        currentIndex: 0,
        duration: Duration(minutes: 4),
        position: Duration(seconds: 22),
      ),
      lyrics: const LyricsDocument(
        format: LyricsFormat.lrc,
        lines: [
          LyricsLine(timestamp: Duration.zero, text: '起始歌词'),
          LyricsLine(timestamp: Duration(seconds: 10), text: '第二句歌词'),
          LyricsLine(timestamp: Duration(seconds: 20), text: '暂停恢复的当前歌词'),
          LyricsLine(timestamp: Duration(seconds: 30), text: '后续歌词'),
        ],
      ),
    );
    await tester.pump();
    final current = find.byWidgetPredicate(
      (widget) => widget is IkTimedLyricText && widget.line.text == '暂停恢复的当前歌词',
    );
    expect(current, findsOneWidget);
    expect(
      tester.widget<IkTimedLyricText>(current).position,
      const Duration(seconds: 22),
    );
    await tester.tap(
      find.byKey(const ValueKey('ik-mobile-player-show-lyrics')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final fullLine = tester.widget<IkTimedLyricText>(current);
    expect(fullLine.active, isTrue);
    expect(fullLine.position, const Duration(seconds: 22));
    expect(fullLine.playing, isFalse);
    expect(app.player.plays, isEmpty);
    expect(app.player.seeks, isEmpty);
    expect(app.player.toggles, 0);
    expect(tester.takeException(), isNull);
  });

  if (ikSingleFontPreview && ikAndroidPagePreview) {
    for (final layout in const [
      (size: Size(320, 568), scale: 1.0),
      (size: Size(360, 800), scale: 1.5),
      (size: Size(430, 932), scale: 2.0),
    ]) {
      testWidgets('单字体安卓实际留声机及完整歌词 ${layout.size}/${layout.scale}', (
        tester,
      ) async {
        final preferences = IkPlayerLyricsPreferences(Hive.box('settings'));
        addTearDown(preferences.dispose);
        await tester.runAsync(
          () => preferences.save(
            const IkPlayerLyricsStyle(
              fontFamily: '简体宋体',
              fontSize: 26,
              currentLineColor: Color(0xff16ccaa),
            ),
          ),
        );
        await mount(
          tester,
          IkMobileScope.configured(
            onRecent: () {},
            compactDetails: true,
            refinedPages: true,
            child: IkMobilePlayerPage(
              onAudio: () {},
              lyricsPreferences: preferences,
            ),
          ),
          size: layout.size,
          scale: layout.scale,
          vinyl: true,
          lyrics: const LyricsDocument(
            format: LyricsFormat.lrc,
            lines: [
              LyricsLine(timestamp: Duration.zero, text: '单字体播放歌词'),
              LyricsLine(timestamp: Duration(minutes: 1), text: '下一句歌词'),
            ],
          ),
        );
        await tester.pump();
        final line = find.byWidgetPredicate(
          (widget) =>
              widget is IkTimedLyricText && widget.line.text == '单字体播放歌词',
        );
        expect(line, findsOneWidget);
        expect(
          tester.widget<IkTimedLyricText>(line).style.fontFamily,
          ikSingleFontFamily,
        );
        final show = find.byKey(const ValueKey('ik-mobile-player-show-lyrics'));
        await tester.ensureVisible(show);
        await tester.tap(show);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(line, findsOneWidget);
        expect(
          tester.widget<IkTimedLyricText>(line).style.fontFamily,
          ikSingleFontFamily,
        );
        expect(preferences.value.fontFamily, '简体宋体');
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('手机歌词样式保留既有偏好与翻译入口', (tester) async {
    final preferences = IkPlayerLyricsPreferences(Hive.box('settings'));
    await tester.runAsync(
      () => preferences.save(
        const IkPlayerLyricsStyle(
          fontFamily: ikSingleFontPreview ? '简体宋体' : null,
          fontSize: 31,
          backgroundColor: Color(0xff102030),
          currentLineColor: Color(0xff16ccaa),
          otherLineColor: Color(0xffaabbcc),
          shadowOpacity: .2,
        ),
      ),
    );
    addTearDown(preferences.dispose);
    final app = await mount(
      tester,
      IkMobilePlayerPage(
        onAudio: () {},
        lyricsPreferences: preferences,
        systemFonts: const ['sans-serif'],
      ),
      lyrics: const LyricsDocument(
        format: LyricsFormat.lrc,
        lines: [
          LyricsLine(
            timestamp: Duration.zero,
            text: '原有样式的当前歌词',
            translation: 'Existing lyric style',
          ),
          LyricsLine(timestamp: Duration(minutes: 1), text: '后续歌词'),
        ],
      ),
    );
    await tester.tap(find.byKey(const ValueKey('ik-mobile-player-more')));
    await tester.pumpAndSettle();
    expect(
      find.text('歌词样式'),
      findsOneWidget,
      reason: '新手机页不能丢掉原IK播放器字号、字体、颜色和阴影能力',
    );
    await tester.ensureVisible(find.text('歌词样式'));
    await tester.tap(find.text('歌词样式'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('ik-mobile-lyrics-style-sheet')),
      findsOneWidget,
    );
    expect(find.text('显示翻译'), findsOneWidget);
    expect(preferences.value.fontSize, 31);
    final panel = tester.widget<IkLyricsStylePanel>(
      find.byType(IkLyricsStylePanel),
    );
    expect(panel.fontSize, 31);
    if (ikSingleFontPreview) {
      expect(panel.fontFamily, ikSingleFontFamily);
      expect(find.byKey(const ValueKey('ik-mobile-lyrics-font')), findsNothing);
      expect(find.text('导入字体'), findsNothing);
    }
    expect(panel.currentLineColor, const Color(0xff16ccaa));
    await tester.runAsync(() async {
      panel.onFontSize(34);
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await tester.pump();
    expect(preferences.value.fontSize, 34);
    expect(
      (Hive.box('settings').get(IkPlayerLyricsPreferences.key)
          as Map)['fontSize'],
      34,
    );
    await tester.tap(
      find.byKey(const ValueKey('ik-mobile-lyrics-translation')),
    );
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey('ik-mobile-lyrics-style-close')),
    );
    await tester.pumpAndSettle();
    final show = find.byKey(const ValueKey('ik-mobile-player-show-lyrics'));
    await tester.ensureVisible(show);
    await tester.tap(show);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final lyric = tester.widget<Text>(
      find.byKey(const ValueKey('ik-mobile-lyric-text-0')),
    );
    expect(lyric.style?.fontSize, 34);
    if (ikSingleFontPreview) {
      expect(lyric.style?.fontFamily, ikSingleFontFamily);
    }
    expect(lyric.style?.color, const Color(0xff16ccaa));
    expect(
      lyric.style?.shadows?.single.color,
      Colors.black.withValues(alpha: .2),
    );
    expect(
      tester
          .widget<ColoredBox>(
            find.byKey(const ValueKey('ik-mobile-lyrics-surface')),
          )
          .color,
      const Color(0xff102030),
    );
    expect(find.text('Existing lyric style'), findsNothing);
    expect(app.player.plays, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('手机歌词保留跟随契约且浏览不触发seek', (tester) async {
    final lyrics = LyricsDocument(
      format: LyricsFormat.lrc,
      lines: List.generate(
        30,
        (index) => LyricsLine(
          timestamp: Duration(seconds: index * 10),
          text: '第$index句人工双语长歌词，保持自然换行和滚动',
          translation: 'Long translated lyric line $index for mobile scrolling',
        ),
      ),
    );
    final app = await mount(tester, _player(), lyrics: lyrics);
    await tester.ensureVisible(
      find.byKey(const ValueKey('ik-mobile-player-show-lyrics')),
    );
    await tester.tap(
      find.byKey(const ValueKey('ik-mobile-player-show-lyrics')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.drag(
      find.byKey(const ValueKey('ik-mobile-lyrics-qq:mobile-playback-song')),
      const Offset(0, -180),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.byKey(const ValueKey('ik-mobile-lyrics-follow')),
      findsOneWidget,
    );
    expect(app.player.seeks, isEmpty);
    expect(app.player.plays, isEmpty);
    await tester.pump(const Duration(milliseconds: 2900));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('ik-mobile-lyrics-follow')), findsNothing);
    final current = find.byKey(const ValueKey('ik-mobile-lyric-text-4'));
    final bounds = tester.getRect(
      find.byKey(const ValueKey('ik-mobile-lyrics-scroll')),
    );
    expect(bounds.contains(tester.getCenter(current)), isTrue);
    await tester.tap(find.byKey(const ValueKey('ik-mobile-player-show-cover')));
    await tester.pump();
    expect(app.container.read(playerProvider).position.inSeconds, 43);
    expect(tester.takeException(), isNull);
  });

  testWidgets('歌词样式手机48触控接缝不改变旧28色格', (tester) async {
    Widget panel(bool mobile) =>
        (mobile ? IkLyricsStylePanel.mobile : IkLyricsStylePanel.new)(
          title: '样式兼容门',
          systemFonts: const [],
          fontFamily: null,
          fontSize: 22,
          backgroundColor: Colors.white,
          currentLineColor: const Color(0xff168579),
          otherLineColor: Colors.grey,
          shadowOpacity: 0,
          onFontFamily: (_) {},
          onFontSize: (_) {},
          onBackgroundColor: (_) {},
          onCurrentLineColor: (_) {},
          onOtherLineColor: (_) {},
          onShadowOpacity: (_) {},
        );
    for (final mobile in [false, true]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: SingleChildScrollView(child: panel(mobile))),
        ),
      );
      final cells = find.byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            (widget.properties.label?.contains('#') ?? false),
      );
      expect(cells, findsWidgets);
      for (final cell in cells.evaluate()) {
        final size = tester.getSize(
          find.byElementPredicate((element) => identical(element, cell)),
        );
        expect(size, Size.square(mobile ? 48 : 28));
      }
      expect(tester.takeException(), isNull);
    }
  });
}

class _RestoredPausedClock implements IkPlaybackClockSource {
  const _RestoredPausedClock();

  @override
  Duration get elapsed => Duration.zero;

  @override
  IkPlaybackClockSnapshot get snapshot => const IkPlaybackClockSnapshot();

  @override
  Stream<IkPlaybackClockSnapshot> get snapshots => const Stream.empty();
}

class _MobilePlayer extends PlayerNotifier {
  _MobilePlayer()
    : super(
        audioController: IdleAudioController(),
        audioControllerFactory: IdleAudioController.new,
        keepAliveController: const NoopPlaybackKeepAliveController(),
        notificationController: const NoopPlaybackNotificationController(),
        stuckWatchdogInterval: Duration.zero,
        playbackHealthCheckInterval: Duration.zero,
        playbackMemorySaveInterval: Duration.zero,
      );

  final plays = <Song>[];
  final seeks = <Duration>[];
  final queueCalls = <int>[];
  List<Song>? lastQueue;
  int toggles = 0, nextCalls = 0, previousCalls = 0;
  int queueNextCalls = 0, queuePreviousCalls = 0;

  void publish(PlayerState next) => state = next;

  @override
  Future<void> playSong(Song song) async => plays.add(song);

  @override
  Future<void> seek(Duration position) async => seeks.add(position);

  @override
  Future<void> togglePlay() async => toggles++;

  @override
  Future<void> skipToNext() async => nextCalls++;

  @override
  Future<void> skipToPrevious() async => previousCalls++;

  @override
  Future<void> nextQueueEntry() async => queueNextCalls++;

  @override
  Future<void> previousQueueEntry() async => queuePreviousCalls++;

  @override
  Future<void> playPlaylist(List<Song> songs, {int startIndex = 0}) async {
    lastQueue = songs;
    queueCalls.add(startIndex);
  }
}

class _SourceMobilePlayer extends MultiSourceVideoPlayerNotifier {
  _SourceMobilePlayer(SourceSettings settings)
    : super(
        settings: settings,
        router: PreparedSourceRouter(
          platformResolver: PlatformRegistry.get,
          fixedQuality: (_) => AudioLevel.low,
        ),
        resolve: (_, _, _) => throw StateError('手机界面门禁止网络音源请求'),
        audioController: IdleAudioController(),
        audioControllerFactory: IdleAudioController.new,
        keepAliveController: const NoopPlaybackKeepAliveController(),
        notificationController: const NoopPlaybackNotificationController(),
      );
  int continued = 0;
  int pauses = 0, skips = 0, queueSkips = 0;
  @override
  Future<void> pause() async => pauses++;
  @override
  Future<void> skipToNext() async => skips++;
  @override
  Future<void> nextQueueEntry() async => queueSkips++;
  final restarted = <Song>[];
  void publish(PlayerState value) => state = value;
  @override
  Future<void> continueSources() async {
    continued++;
    state = state.copyWith(isTransitioning: true, error: () => null);
  }

  @override
  Future<void> playSong(Song song) async => restarted.add(song);
}

class _MobileLyricsOffsetStore implements LyricsOffsetStore {
  @override
  Future<Duration> load(String songKey) async => Duration.zero;

  @override
  Future<void> save(String songKey, Duration offset) async {}
}
