import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:mconnect/core/database/app_database.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/auth/presentation/providers/auth_provider.dart';
import 'package:mconnect/features/download/presentation/providers/download_provider.dart';
import 'package:mconnect/features/floating_lyrics/presentation/providers/floating_lyrics_provider.dart';
import 'package:mconnect/features/library/data/my_playlists_repository.dart';
import 'package:mconnect/features/library/presentation/providers/my_playlists_provider.dart';
import 'package:mconnect/features/local_music/presentation/providers/local_music_provider.dart';
import 'package:mconnect/features/player/data/playback_keep_alive_service.dart';
import 'package:mconnect/features/player/data/playback_notification_service.dart';
import 'package:mconnect/features/player/presentation/providers/lyrics_provider.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/l10n/ik_contextual_error_strings.dart';
import 'package:mconnect/l10n/ik_playback_notice_strings.dart';
import 'package:mconnect/l10n/ik_strings.dart';
import 'package:mconnect/models/artist.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/playlist.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/platform/base/platform_registry.dart';
import 'package:mconnect/video_app/custom_source/custom_source_storage.dart';
import 'package:mconnect/video_app/data/video_kugou_catalog.dart';
import 'package:mconnect/video_app/ik/ik_lyrics_action.dart';
import 'package:mconnect/video_app/ik/ik_playback_bar.dart';
import 'package:mconnect/video_app/ik/ik_playback_notice.dart';
import 'package:mconnect/video_app/ik/ik_workspace.dart';
import 'package:mconnect/video_app/multi_source/multi_source_player.dart';
import 'package:mconnect/video_app/multi_source/source_collection.dart';
import 'package:mconnect/video_app/video_app.dart';
import 'package:mconnect/video_app/video_preferences.dart';
import 'package:mconnect/video_app/windows/windows_music_preferences.dart';
import 'package:mconnect/video_app/windows/windows_player_page.dart';

import 'support/content_page_fakes.dart';

const _track = Song(
  id: 'viewport-original-song',
  name: '非全屏底栏详情可达验收歌曲',
  platform: PlatformType.qq,
  artists: [Artist(id: 'viewport-artist', name: '公开人工歌手')],
  duration: Duration(minutes: 4, seconds: 6),
);

const _replacement = Song(
  id: 'viewport-replacement-song',
  name: '切歌后不得重现上一首详情',
  platform: PlatformType.qq,
  artists: [Artist(id: 'viewport-artist', name: '公开人工歌手')],
  duration: Duration(minutes: 3),
);

const _reason = '首轮尝试结束，还有32项候选未尝试；没有取得完整可播放媒体。';
final _attemptRows = List.generate(61, (index) {
  final ordinal = (index + 1).toString().padLeft(2, '0');
  final quality = ['Hi-Res', '无损', '高品质', '标准'][index % 4];
  final outcome = index >= 29
      ? '尚未尝试，保留原候选等待继续'
      : index % 3 == 0
      ? '媒体时长不足，已拒绝作为完整播放'
      : index % 3 == 1
      ? '音源取流失败，没有取得可播放地址'
      : '取流超时，已撤销本次请求';
  return '候选$ordinal · 公开人工音源$ordinal · $quality：$outcome';
});
final _attempts = _attemptRows.join('\n');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const lyricsChannel = MethodChannel('com.mconnect.mconnect/floating_lyrics');
  const desktopChannel = MethodChannel('sun-dove.yueyin/ik-desktop');
  late Directory scratch;
  late AppDatabase database;
  late Box<dynamic> settings;

  setUpAll(() async {
    final captureDirectory =
        Platform.environment['IK_NOTICE_VIEWPORT_CAPTURE_DIR'];
    final captureFont = Platform.environment['IK_CAPTURE_UI_FONT'];
    if (captureDirectory != null && captureFont != null) {
      final data = ByteData.sublistView(await File(captureFont).readAsBytes());
      for (final family in [
        'sans-serif',
        'Roboto',
        'Microsoft YaHei UI',
        'Ahem',
      ]) {
        await (FontLoader(family)..addFont(Future.value(data))).load();
      }
      await (FontLoader(
        'MaterialIcons',
      )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
    }
    scratch = await Directory.systemTemp.createTemp('ik-notice-viewport-');
    Hive.init(scratch.path);
    settings = await Hive.openBox<dynamic>('settings');
    for (final name in ['local_music', 'listening_stats', 'smart_playlists']) {
      await Hive.openBox<dynamic>(name);
    }
    database = AppDatabase.forTesting(NativeDatabase.memory());
    initializeApplicationDatabase(database);
    await database.customSelect('SELECT 1').get();
  });

  setUp(() async {
    PlatformUtils.setDebugOverride(AppPlatform.windows);
    await settings.clear();
    await settings.put('video.cacheInitialized', true);
    for (final platform in PlatformType.musicServices) {
      PlatformRegistry.register(FakeContentPlatform(type: platform));
    }
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(lyricsChannel, (_) async => true);
    messenger.setMockMethodCallHandler(desktopChannel, (_) async => false);
  });

  tearDown(() {
    PlatformUtils.setDebugOverride(null);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(lyricsChannel, null);
    messenger.setMockMethodCallHandler(desktopChannel, null);
  });

  tearDownAll(() async {
    await Hive.close();
    await database.close();
    final target = scratch.absolute.path;
    final parent = Directory.systemTemp.absolute.path;
    if (!target.startsWith('$parent${Platform.pathSeparator}') ||
        !scratch.uri.pathSegments
            .where((part) => part.isNotEmpty)
            .last
            .startsWith('ik-notice-viewport-')) {
      throw StateError('拒绝删除非本门创建的目录：$target');
    }
    if (await scratch.exists()) await scratch.delete(recursive: true);
  });

  Future<_Harness> mount(
    WidgetTester tester, {
    Size size = const Size(1480, 868),
    double scale = 1,
    bool panelOnly = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final preferences = VideoPreferences(settings);
    final sources = SourceSettings(preferences)..load();
    final unified = WindowsMusicPreferences(preferences)..load();
    final player = _NoticePlayer(sources)..showFailure();
    final container = ProviderContainer(
      overrides: [
        authProvider.overrideWith((ref) => _Auth()),
        playerProvider.overrideWith((ref) => player),
        lyricsProvider.overrideWith((ref) async => null),
        localMusicProvider.overrideWith((ref) => _LocalMusic()),
        myPlaylistsProvider.overrideWith(
          (ref) => MyPlaylistsNotifier(repository: const _Playlists()),
        ),
        downloadProvider.overrideWith(
          (ref) => DownloadNotifier(initialState: const DownloadState()),
        ),
        floatingLyricsProvider.overrideWith(
          (ref) => IkStrictFloatingLyricsNotifier(save: (_) async {}),
        ),
      ],
    );
    container
        .read(sourcePlaybackViewProvider.notifier)
        .state = SourcePlaybackView(
      message: IkPlaybackNoticeStrings.pending,
      details: _attempts,
      canContinue: true,
    );
    var closed = false;
    Future<void> close() async {
      if (closed) return;
      closed = true;
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      sources.dispose();
      unified.dispose();
      await _drain(tester);
    }

    addTearDown(close);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: RepaintBoundary(
          key: const ValueKey('ik-notice-viewport-capture'),
          child: panelOnly
              ? MaterialApp(
                  home: Scaffold(
                    body: Column(
                      children: [
                        const Expanded(child: SizedBox()),
                        Overlay.wrap(
                          clipBehavior: Clip.none,
                          child: IkPlaybackBar.adaptiveAuxiliary(
                            onOpen: () {},
                            onAudio: () {},
                            contextualErrors: true,
                            inlineLyrics: true,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : VideoMusicApp(
                  preferences: preferences,
                  customSourceCredentials: MemoryCustomSourceCredentialStore(),
                  catalog: _Catalog(),
                  sourceSettings: sources,
                  unifiedPreferences: unified,
                  expandedPlatforms: true,
                  redesign: true,
                  workspace: true,
                  alignToDesign: true,
                  pageInteractionRefinements: true,
                  workspacePageRefinements: true,
                  quickExperienceRefinements: true,
                ),
        ),
      ),
    );
    await _drain(tester);
    expect(
      find.byType(VideoMusicApp),
      panelOnly ? findsNothing : findsOneWidget,
    );
    expect(
      find.byType(IkDesktopWorkspace),
      panelOnly ? findsNothing : findsOneWidget,
    );
    expect(find.byType(IkPlaybackBar).hitTestable(), findsOneWidget);
    final anchorContext = tester.element(_detailsButton());
    final localOverlay = Overlay.of(anchorContext);
    final localBox = localOverlay.context.findRenderObject()! as RenderBox;
    expect(localBox.size.height, lessThan(size.height / 2));
    expect(tester.takeException(), isNull);
    return _Harness(container, player, close);
  }

  for (final (size, scale, panelOnly) in [
    for (final size in const [
      Size(1480, 868),
      Size(1312, 768),
      Size(960, 768),
      Size(720, 768),
    ])
      for (final scale in [1.0, 1.25, 1.5]) (size, scale, false),
    (const Size(960, 640), 1.5, true),
    for (final scale in [1.0, 1.25, 1.5]) (const Size(720, 560), scale, true),
  ]) {
    testWidgets(
      'P01/P04 ${panelOnly ? '底栏局部Overlay专项' : '真新版根'}${size.width.toInt()}×${size.height.toInt()}/$scale完整61候选向上展开且逐项可达',
      (tester) async {
        final harness = await mount(
          tester,
          size: size,
          scale: scale,
          panelOnly: panelOnly,
        );
        final capture =
            !panelOnly &&
            ((size == const Size(1480, 868) && scale == 1) ||
                (size == const Size(960, 768) && scale == 1.5));
        final captureName =
            '${size.width.toInt()}x${size.height.toInt()}-$scale';
        await _open(tester);
        _expectPanelWithinViewport(tester, size);
        if (capture) await _capture(tester, '$captureName-opened');
        expect(_closeButton().hitTestable(), findsOneWidget);
        await tester.tap(_closeButton());
        await _drain(tester);
        _expectNoPanel();
        expect(harness.player.continued, 0);
        await _open(tester);
        _expectPanelWithinViewport(tester, size);
        await _readEveryAttempt(tester);
        final action = find.descendant(
          of: _panel(),
          matching: find.widgetWithText(
            TextButton,
            IkPlaybackNoticeStrings.continueTrying,
          ),
        );
        await _scrollToEnd(tester);
        expect(action.hitTestable(), findsOneWidget);
        if (capture) await _capture(tester, '$captureName-scrolled');
        await tester.tap(action);
        await _drain(tester);
        expect(harness.player.continued, 1);
        expect(harness.player.restarted, isEmpty);
        expect(
          harness.container.read(playerProvider).currentSong,
          same(_track),
        );
        expect(harness.container.read(playerProvider).error, isNull);
        _expectNoPanel();
        expect(tester.takeException(), isNull);
        await harness.close();
      },
    );
  }

  testWidgets('自动找源 Windows 工作区与真实全屏只显示准备或终态，允许取消重试切歌', (tester) async {
    final harness = await mount(tester);
    final source = harness.container.read(sourcePlaybackViewProvider.notifier);
    const pending = SourcePlaybackView(
      automatic: true,
      busy: true,
      message: '正在准备播放…',
      details: '内部候选列表',
      sourceName: '正在探测的候选',
    );
    const success = SourcePlaybackView(
      automatic: true,
      sourceName: '已播实际音源',
      format: 'flac',
      bitrate: 960000,
      details: '内部候选列表',
    );
    void expectQuiet() {
      expect(find.textContaining('候选'), findsNothing);
      expect(find.textContaining('继续尝试'), findsNothing);
      expect(find.text(IkPlaybackNoticeStrings.attempts), findsNothing);
      expect(_detailsButton(), findsNothing);
    }

    source.state = pending;
    await _drain(tester);
    expect(find.text('正在准备播放…'), findsOneWidget);
    expectQuiet();
    expect(
      find.descendant(
        of: find.byTooltip('取消').hitTestable(),
        matching: find.byType(CircularProgressIndicator),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byTooltip('取消').hitTestable(),
        matching: find.byIcon(Icons.close_rounded),
      ),
      findsNothing,
    );
    expect(
      tester
          .widget<CircularProgressIndicator>(
            find.descendant(
              of: find.byTooltip('取消').hitTestable(),
              matching: find.byType(CircularProgressIndicator),
            ),
          )
          .color,
      Theme.of(tester.element(find.byTooltip('取消').hitTestable()))
          .colorScheme
          .onPrimary,
    );
    await tester.tap(find.byTooltip('取消').hitTestable());
    expect(harness.player.pauses, 1);
    await tester.tap(find.byTooltip('下一首').hitTestable());
    expect(harness.player.skips, 1);
    final router = GoRouter.of(tester.element(find.byType(IkDesktopWorkspace)));
    unawaited(router.push<void>('/player'));
    await _drain(tester);
    expect(find.byType(WindowsPlayerPage).hitTestable(), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ik-player-source-expand')));
    await _drain(tester);
    expectQuiet();
    expect(find.byTooltip('取消').hitTestable(), findsOneWidget);
    expect(
      find.descendant(
        of: find.byTooltip('取消').hitTestable(),
        matching: find.byType(CircularProgressIndicator),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byTooltip('取消').hitTestable(),
        matching: find.byIcon(Icons.close_rounded),
      ),
      findsNothing,
    );
    expect(
      tester
          .widget<CircularProgressIndicator>(
            find.descendant(
              of: find.byTooltip('取消').hitTestable(),
              matching: find.byType(CircularProgressIndicator),
            ),
          )
          .color,
      Theme.of(tester.element(find.byTooltip('取消').hitTestable()))
          .colorScheme
          .onPrimary,
    );
    for (final remaining in [true, false]) {
      harness.player.showFailure();
      final reason = remaining ? '连接超时' : '这首歌暂时无法播放';
      source.state = SourcePlaybackView(
        automatic: true,
        canContinue: remaining,
        message: reason,
        details: '内部候选列表',
        sourceName: '正在探测的候选',
      );
      await _drain(tester);
      expectQuiet();
      expect(find.text(reason), findsWidgets);
      await tester.tap(find.widgetWithText(TextButton, '重试').hitTestable());
      expect(harness.player.continued, 1);
      expect(harness.player.restarted, remaining ? isEmpty : [_track]);
    }
    harness.player.showPlaying();
    source.state = success;
    await _drain(tester);
    expectQuiet();
    expect(find.text('已播实际音源'), findsOneWidget);
    expect(find.textContaining('960 kbps'), findsWidgets);
    router.pop();
    harness.player.showFailure(
      reason: IkContextualErrorStrings.playerResetReason,
    );
    source.state = const SourcePlaybackView(automatic: true, canContinue: true);
    await _drain(tester);
    expectQuiet();
    expect(
      find.text(IkContextualErrorStrings.playbackRecoveryIncomplete),
      findsOneWidget,
    );
    await tester.tap(
      find.widgetWithText(TextButton, IkContextualErrorStrings.replay),
    );
    expect(harness.player.continued, 1);
    expect(harness.player.restarted, [_track, _track]);
    expect(tester.takeException(), isNull);
    await harness.close();
  });

  testWidgets('P02 已开详情进入真实player再返回不残留或自行重开', (tester) async {
    final harness = await mount(tester);
    await _open(tester);
    final router = GoRouter.of(tester.element(find.byType(IkDesktopWorkspace)));
    unawaited(router.push<void>('/player'));
    await _drain(tester);
    expect(find.byType(WindowsPlayerPage).hitTestable(), findsOneWidget);
    _expectNoPanel();
    expect(harness.container.read(playerProvider).currentSong, same(_track));
    expect(harness.container.read(playerProvider).error, _reason);
    router.pop();
    await _drain(tester);
    expect(find.byType(WindowsPlayerPage), findsNothing);
    _expectNoPanel();
    await _open(tester);
    _expectPanelWithinViewport(tester, const Size(1480, 868));
    expect(harness.player.continued, 0);
    expect(harness.player.restarted, isEmpty);
    await tester.tap(_closeButton());
    await _drain(tester);
    expect(tester.takeException(), isNull);
    await harness.close();
  });

  for (final change in ['清除错误', '切换歌曲']) {
    testWidgets('P03 $change销毁已开详情，恢复失败不自动重开', (tester) async {
      final harness = await mount(tester);
      await _open(tester);
      if (change == '清除错误') {
        harness.player.clearFailure();
      } else {
        harness.player.showFailure(song: _replacement);
      }
      await _drain(tester);
      _expectNoPanel();
      harness.player.showFailure();
      await _drain(tester);
      _expectNoPanel();
      await _open(tester);
      _expectPanelWithinViewport(tester, const Size(1480, 868));
      expect(harness.container.read(playerProvider).currentSong, same(_track));
      expect(harness.player.continued, 0);
      await tester.tap(_closeButton());
      await _drain(tester);
      expect(tester.takeException(), isNull);
      await harness.close();
    });
  }

  testWidgets('P03 最大化还原与缩窄关闭旧详情，重开按新视口定位', (tester) async {
    final harness = await mount(tester);
    for (final nextSize in const [
      Size(1920, 1080),
      Size(1480, 868),
      Size(960, 640),
    ]) {
      await _open(tester);
      tester.view.physicalSize = nextSize;
      await _drain(tester);
      _expectNoPanel();
      await _open(tester);
      _expectPanelWithinViewport(tester, nextSize);
      await tester.tap(_closeButton());
      await _drain(tester);
    }
    expect(tester.takeException(), isNull);
    await harness.close();
  });

  testWidgets('P03 Escape关闭后焦点回到详情，关闭按钮同样恢复焦点', (tester) async {
    final harness = await mount(tester);
    await _open(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _drain(tester);
    _expectNoPanel();
    expect(
      tester.widget<TextButton>(_detailsButton()).focusNode!.hasFocus,
      isTrue,
    );
    await _open(tester);
    await tester.tap(_closeButton());
    await _drain(tester);
    _expectNoPanel();
    expect(
      tester.widget<TextButton>(_detailsButton()).focusNode!.hasFocus,
      isTrue,
    );
    expect(tester.takeException(), isNull);
    await harness.close();
  });

  testWidgets('P05 旧构造仍使用最近Overlay且原action只调用一次', (tester) async {
    var actions = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: IkPlaybackNotice(
              title: IkPlaybackNoticeStrings.failed,
              reason: _reason,
              details: _attempts,
              actionLabel: '旧入口动作',
              onAction: () => actions++,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(
      tester.widget<MenuAnchor>(find.byType(MenuAnchor)).useRootOverlay,
      isFalse,
    );
    await tester.tap(find.widgetWithText(TextButton, '旧入口动作'));
    expect(actions, 1);
    _expectNoPanel();
    expect(tester.takeException(), isNull);
  });
}

Finder _detailsButton() => find.descendant(
  of: find.byType(IkPlaybackBar),
  matching: find.widgetWithText(TextButton, IkPlaybackNoticeStrings.details),
);

Finder _panel() => find.ancestor(
  of: find.text(IkPlaybackNoticeStrings.detailsTitle),
  matching: find.byWidgetPredicate(
    (widget) => widget is Material && widget.elevation == 8,
  ),
);

Finder _closeButton() =>
    find.descendant(of: _panel(), matching: find.byTooltip(IkStrings.close));

Finder _detailsScroll() => find.ancestor(
  of: find.text(_attempts),
  matching: find.byWidgetPredicate(
    (widget) => widget is SingleChildScrollView && widget.primary == false,
  ),
);

Future<void> _drain(WidgetTester tester) async {
  for (var turn = 0; turn < 3; turn++) {
    await tester.pump(const Duration(milliseconds: 250));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
  }
  await tester.pump(const Duration(milliseconds: 250));
}

Future<void> _capture(WidgetTester tester, String name) async {
  final directory = Platform.environment['IK_NOTICE_VIEWPORT_CAPTURE_DIR'];
  if (directory == null) return;
  await tester.pump();
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('ik-notice-viewport-capture')),
  );
  final previousShadows = debugDisableShadows;
  final defaultFontSpans = <RenderParagraph, InlineSpan>{};
  void replaceCaptureDefaultFont(RenderObject object) {
    if (object is RenderParagraph && object.text.style?.fontFamily == null) {
      final original = object.text;
      defaultFontSpans[object] = original;
      object.text = TextSpan(
        style: (original.style ?? const TextStyle()).copyWith(
          fontFamily: 'Microsoft YaHei UI',
        ),
        children: [original],
      );
    }
    object.visitChildren(replaceCaptureDefaultFont);
  }

  void repaintPhysicalShapes(RenderObject object) {
    if (object is RenderPhysicalShape || object is RenderPhysicalModel) {
      object.markNeedsPaint();
    }
    object.visitChildren(repaintPhysicalShapes);
  }

  try {
    if (Platform.environment.containsKey('IK_CAPTURE_UI_FONT')) {
      replaceCaptureDefaultFont(boundary);
      debugPrint(
        'IK_NOTICE_CAPTURE_FONT $name：仅截图将 '
        '${defaultFontSpans.length}处缺省字体临时替换为微软雅黑；'
        '常规断言不使用此替代。',
      );
    }
    debugDisableShadows = false;
    repaintPhysicalShapes(boundary);
    await tester.pump();
    expect(boundary.debugNeedsPaint, isFalse);
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final folder = Directory(directory);
        await folder.create(recursive: true);
        await File('${folder.path}/详情可达-$name.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
      } finally {
        image.dispose();
      }
    });
  } finally {
    for (final entry in defaultFontSpans.entries) {
      entry.key.text = entry.value;
    }
    debugDisableShadows = previousShadows;
    repaintPhysicalShapes(boundary);
    await tester.pump();
  }
}

Future<void> _open(WidgetTester tester) async {
  expect(_detailsButton().hitTestable(), findsOneWidget);
  await tester.tap(_detailsButton());
  await _drain(tester);
  expect(find.text(IkPlaybackNoticeStrings.detailsTitle), findsOneWidget);
  expect(_panel(), findsOneWidget);
}

void _expectNoPanel() {
  expect(
    find.text(IkPlaybackNoticeStrings.detailsTitle, skipOffstage: false),
    findsNothing,
  );
  expect(find.text(_attempts, skipOffstage: false), findsNothing);
}

void _expectPanelWithinViewport(WidgetTester tester, Size size) {
  final bounds = tester.getRect(_panel());
  final anchor = tester.getRect(_detailsButton());
  expect(bounds.left, greaterThanOrEqualTo(0), reason: '详情左边不得超出窗口');
  expect(bounds.top, greaterThanOrEqualTo(0), reason: '详情上边不得超出窗口');
  expect(bounds.right, lessThanOrEqualTo(size.width), reason: '详情右边不得超出窗口');
  expect(bounds.bottom, lessThanOrEqualTo(size.height), reason: '详情底边不得超出窗口');
  expect(
    bounds.bottom,
    lessThanOrEqualTo(anchor.top + 1),
    reason: '底栏详情必须向上展开',
  );
  expect(
    bounds.height,
    greaterThanOrEqualTo(math.min(280.0, size.height * .45)),
    reason: '长明细不能被底栏局部Overlay压成一条细缝',
  );
  expect(_closeButton().hitTestable(), findsOneWidget);
  expect(tester.takeException(), isNull);
}

Rect _rowRect(WidgetTester tester, int index) {
  final finder = find.text(_attempts);
  final paragraph = tester.renderObject<RenderParagraph>(finder);
  final start = _attempts.indexOf(_attemptRows[index]);
  final boxes = paragraph.getBoxesForSelection(
    TextSelection(
      baseOffset: start,
      extentOffset: start + _attemptRows[index].length,
    ),
  );
  expect(boxes, isNotEmpty, reason: '候选${index + 1}必须有完整字形');
  final offset = paragraph.localToGlobal(Offset.zero);
  return boxes
      .map((box) => box.toRect().shift(offset))
      .reduce((first, second) => first.expandToInclude(second));
}

Future<void> _wheel(WidgetTester tester, double delta) async {
  final viewport = tester
      .getRect(_detailsScroll())
      .intersect(tester.getRect(_panel()));
  await tester.sendEventToBinding(
    PointerScrollEvent(
      kind: PointerDeviceKind.mouse,
      position: viewport.center,
      scrollDelta: Offset(0, delta),
    ),
  );
  await tester.pump(const Duration(milliseconds: 80));
}

Future<void> _readEveryAttempt(WidgetTester tester) async {
  final text = tester.widget<Text>(find.text(_attempts));
  expect(text.data!.split('\n'), _attemptRows);
  expect(_attemptRows, hasLength(61));
  expect(text.maxLines, isNull);
  expect(text.overflow, isNot(TextOverflow.ellipsis));
  final visited = <int>[];
  for (var index = 0; index < _attemptRows.length; index++) {
    final viewport = tester
        .getRect(_detailsScroll())
        .intersect(tester.getRect(_panel()));
    final before = _rowRect(tester, index);
    if (before.bottom > viewport.bottom - 6) {
      await _wheel(tester, before.bottom - viewport.bottom + 12);
    }
    final visible = _rowRect(tester, index);
    expect(
      visible.top,
      greaterThanOrEqualTo(viewport.top),
      reason: '候选${index + 1}首行可见',
    );
    expect(
      visible.bottom,
      lessThanOrEqualTo(viewport.bottom),
      reason: '候选${index + 1}末行可见',
    );
    expect(
      visible.left,
      greaterThanOrEqualTo(viewport.left),
      reason: '候选${index + 1}左侧完整',
    );
    expect(
      visible.right,
      lessThanOrEqualTo(viewport.right),
      reason: '候选${index + 1}右侧完整',
    );
    visited.add(index + 1);
  }
  expect(visited, List.generate(61, (index) => index + 1));
  final scroll = tester.state<ScrollableState>(
    find.descendant(of: _detailsScroll(), matching: find.byType(Scrollable)),
  );
  expect(scroll.position.pixels, greaterThan(0));
}

Future<void> _scrollToEnd(WidgetTester tester) async {
  final scroll = tester.state<ScrollableState>(
    find.descendant(of: _detailsScroll(), matching: find.byType(Scrollable)),
  );
  await _wheel(tester, scroll.position.maxScrollExtent + 80);
  expect(scroll.position.pixels, closeTo(scroll.position.maxScrollExtent, 1));
}

class _Harness {
  const _Harness(this.container, this.player, this.close);
  final ProviderContainer container;
  final _NoticePlayer player;
  final Future<void> Function() close;
}

class _NoticePlayer extends MultiSourceVideoPlayerNotifier {
  _NoticePlayer(SourceSettings sources)
    : super(
        settings: sources,
        router: PreparedSourceRouter(
          platformResolver: PlatformRegistry.get,
          fixedQuality: (_) => AudioLevel.low,
        ),
        resolve: (_, _, _) => throw StateError('视口门禁止真实音源请求'),
        audioController: IdleAudioController(),
        audioControllerFactory: IdleAudioController.new,
        keepAliveController: const NoopPlaybackKeepAliveController(),
        notificationController: const NoopPlaybackNotificationController(),
      );

  int continued = 0;
  int pauses = 0, skips = 0;
  final restarted = <Song>[];

  void showPlaying() => state = state.copyWith(
    isPlaying: true,
    isTransitioning: false,
    error: () => null,
  );
  @override
  Future<void> pause() async => pauses++;
  @override
  Future<void> skipToNext() async => skips++;

  void showFailure({Song song = _track, String reason = _reason}) {
    state = PlayerState(
      currentSong: song,
      duration: song.duration,
      playlist: [song],
      error: reason,
    );
  }

  void clearFailure() => state = state.copyWith(error: () => null);

  @override
  Future<void> continueSources() async {
    continued++;
    state = state.copyWith(error: () => null, isTransitioning: true);
  }

  @override
  Future<void> playSong(Song song) async => restarted.add(song);
}

class _Auth extends AuthNotifier {
  @override
  Future<void> init() async {}
}

class _Catalog extends ExpandedVideoCatalog {
  @override
  Future<List<String>> hotSearch() async => [];
}

class _LocalMusic extends LocalMusicNotifier {
  @override
  Future<void> initialize() async {}
}

class _Playlists extends MyPlaylistsRepository {
  const _Playlists();
  @override
  Future<List<Playlist>> getPlaylists() async => [];
}
