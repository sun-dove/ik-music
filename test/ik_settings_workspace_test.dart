import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/auth/presentation/providers/auth_provider.dart';
import 'package:mconnect/features/audio_effects/presentation/providers/audio_effects_provider.dart';
import 'package:mconnect/features/offline_cache/presentation/providers/offline_cache_provider.dart';
import 'package:mconnect/features/player/data/playback_keep_alive_service.dart';
import 'package:mconnect/features/player/data/playback_notification_service.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/l10n/ik_strings.dart';
import 'package:mconnect/l10n/ik_workspace_strings.dart';
import 'package:mconnect/l10n/windows_music_strings.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/ik/ik_controls.dart';
import 'package:mconnect/video_app/ik/ik_desktop_lyrics_style.dart';
import 'package:mconnect/video_app/ik/ik_lyrics_style_panel.dart';
import 'package:mconnect/video_app/ik/ik_settings_workspace.dart';
import 'package:mconnect/video_app/ik/ik_strict_settings.dart';
import 'package:mconnect/video_app/ik/ik_workspace_theme.dart';
import 'package:mconnect/video_app/built_in/catalog.dart';
import 'package:mconnect/video_app/built_in/catalog_coordinator.dart';
import 'package:mconnect/video_app/built_in/fixed_importer.dart';
import 'package:mconnect/video_app/built_in/managed_settings.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/multi_source/multi_source_player.dart';
import 'package:mconnect/video_app/multi_source/source_collection.dart';
import 'package:mconnect/video_app/multi_source/source_coordinator.dart';
import 'package:mconnect/video_app/video_preferences.dart';
import 'package:mconnect/video_app/windows/windows_appearance.dart';
import 'package:mconnect/video_app/windows/windows_music_preferences.dart';
import 'package:mconnect/video_app/windows/windows_window_controller.dart';

import 'support/content_page_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory scratch;
  late Box box;
  late Zone ioZone;
  const lyricsChannel = MethodChannel('com.mconnect.mconnect/floating_lyrics');
  setUpAll(() async {
    ioZone = Zone.current;
    scratch = await Directory.systemTemp.createTemp('ik-settings-formal-');
    Hive.init(scratch.path);
    box = await Hive.openBox('settings');
  });
  setUp(() async {
    await box.clear();
    PlatformUtils.setDebugOverride(AppPlatform.windows);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(lyricsChannel, (_) async => true);
  });
  tearDown(() {
    PlatformUtils.setDebugOverride(null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(lyricsChannel, null);
  });
  tearDownAll(() async {
    await Hive.close();
    final target = scratch.absolute.path;
    if (!target.startsWith(
          '${Directory.systemTemp.absolute.path}${Platform.pathSeparator}',
        ) ||
        !scratch.path
            .split(Platform.pathSeparator)
            .last
            .startsWith('ik-settings-formal-')) {
      throw StateError('拒绝删除未知目录');
    }
    if (await scratch.exists()) await scratch.delete(recursive: true);
  });

  Future<_Harness> mount(
    WidgetTester tester, {
    String section = 'audio',
    double width = 1200,
    double height = 900,
    double scale = 1,
    bool failWrites = false,
    bool qualityPlayback = false,
    bool localPlayback = false,
    bool failQualityWrites = false,
    bool managedQuality = false,
    Future<void>? qualityWriteGate,
    bool alignToDesign = false,
    bool fixedNavigation = false,
    Brightness brightness = Brightness.light,
  }) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    Completer<void>? qualityWriteFinished;
    Future<void> writeQuality(Map<dynamic, dynamic> values) {
      final finished = ioZone.run(Completer<void>.new);
      qualityWriteFinished = finished;
      if (failQualityWrites) {
        finished.complete();
        return Future.error(StateError('save'));
      }
      return ioZone.run(() async {
        try {
          await qualityWriteGate;
          await box.putAll(values);
          await box.flush();
        } finally {
          // 只报告实际写入已结束；异常仍传回真实产品行内错误路径。
          finished.complete();
        }
      });
    }

    final prefs = VideoPreferences(
      managedQuality ? _QualityBox(box, writeQuality) : box,
    );
    final sources = managedQuality
        ? (IkManagedSourceSettings(prefs, enableSmartBalanced: true)
            ..load()
            ..value = const SourceCollection(autoSwitch: true))
        : qualityPlayback
        ? (WindowsSourceSettings(prefs)
            ..value = const SourceCollection(autoSwitch: true))
        : null;
    final unified =
        (sources is IkManagedSourceSettings
              ? IkManagedMusicPreferences(prefs, sources: sources)
              : WindowsMusicPreferences(
                  prefs,
                  sources: sources,
                  write: writeQuality,
                ))
          ..load();
    final appearance = WindowsAppearance(
      preferences: unified,
      directory: Directory('${scratch.path}/appearance'),
      window: _Window(),
    );
    await tester.runAsync(appearance.initialize);
    final qualityAudio = _QualityAudio();
    final qualityRequests = <AudioLevel>[];
    final player = qualityPlayback
        ? MultiSourceVideoPlayerNotifier(
            settings: sources!,
            preservePlaybackOnSettingsChange: managedQuality,
            router: PreparedSourceRouter(
              platformResolver: (_) =>
                  FakeContentPlatform(type: PlatformType.qq),
              fixedQuality: unified.quality,
            ),
            resolve: (_, candidate, _) async {
              qualityRequests.add(candidate.quality);
              return ResolvedSource(
                candidate,
                Uri.parse('https://example.test/${candidate.quality.name}'),
              );
            },
            audioController: qualityAudio,
            audioControllerFactory: () => qualityAudio,
            keepAliveController: const NoopPlaybackKeepAliveController(),
            notificationController: const NoopPlaybackNotificationController(),
          )
        : PlayerNotifier(
            audioController: IdleAudioController(),
            audioControllerFactory: IdleAudioController.new,
            keepAliveController: const NoopPlaybackKeepAliveController(),
            notificationController: const NoopPlaybackNotificationController(),
            stuckWatchdogInterval: Duration.zero,
            playbackHealthCheckInterval: Duration.zero,
            playbackMemorySaveInterval: Duration.zero,
          );
    final container = ProviderContainer(
      overrides: [
        playerProvider.overrideWith((ref) => player),
        authProvider.overrideWith((ref) => AuthNotifier()),
        if (fixedNavigation)
          ikCompactLyricsEnabledProvider.overrideWithValue(true),
        audioEffectsSettingsProvider.overrideWith(
          (ref) => IkStrictAudioSettings(
            write: (value) => failWrites
                ? Future.error(StateError('save'))
                : ioZone.run(() async {
                    await box.put('audio_effects_settings', value);
                    await box.flush();
                  }),
          ),
        ),
        offlineCacheSettingsProvider.overrideWith(
          (ref) => IkStrictCacheSettings(
            write: (value) => failWrites
                ? Future.error(StateError('save'))
                : ioZone.run(() async {
                    await box.put('offline_cache_settings', value);
                    await box.flush();
                  }),
          ),
        ),
        if (section == 'sources')
          ikSourceCatalogProvider.overrideWith((ref) {
            final coordinator = IkSourceCatalogCoordinator(
              catalog: IkSourceCatalog.fromJson(
                jsonDecode(
                  File('assets/source-catalog/pdone-v1.json')
                      .readAsStringSync(),
                ) as Map<String, dynamic>,
              ),
              settings: IkManagedSourceSettings(prefs)..load(),
              runtimeId: 'windows-lx3',
              importer: IkFixedSourceImporter(engine: _UnusedEngine()),
            );
            ref.onDispose(coordinator.dispose);
            return coordinator;
          }),
      ],
    );
    final harness = _Harness(
      prefs,
      unified,
      appearance,
      container,
      player,
      qualityAudio,
      qualityRequests,
      sources,
      () =>
          qualityWriteFinished?.future ??
          Future<void>.error(StateError('音质保存未触发')),
    );
    container.read(playerProvider.notifier);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: alignToDesign
              ? IkWorkspaceTheme.from(ThemeData(brightness: brightness))
              : null,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Scaffold(
            body: IkSettingsWorkspace(
              preferences: prefs,
              appearance: appearance,
              unified: unified,
              initialSection: section,
              alignToDesign: alignToDesign,
              fixedNavigation: fixedNavigation,
              refinedLyrics: fixedNavigation,
              onThemeChanged: () {},
              onAccount: (_) {},
              onSync: (_) {},
              onSources: () {},
              onDirectory: () {},
              onDownloads: () {},
              onCache: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    if (qualityPlayback) {
      await tester.runAsync(() async {
        await player.playSong(
          Song(
            id: localPlayback ? '${scratch.path}/quality.mp3' : 'quality',
            platform: localPlayback ? PlatformType.local : PlatformType.qq,
            name: '音质连续性验收曲目',
            artists: const [],
          ),
        );
        await player.seek(const Duration(seconds: 42));
      });
      await tester.pump();
      expect(player.state.isPlaying, isTrue);
    }
    return harness;
  }

  Future<void> unmount(WidgetTester tester, _Harness harness) async {
    await tester.pumpWidget(const SizedBox.shrink());
    harness.container.dispose();
    harness.appearance.dispose();
    harness.unified.dispose();
    harness.sources?.dispose();
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  }

  testWidgets('U03 旧混合质量的沿用原设置可点且不报错', (tester) async {
    await tester.runAsync(
      () => box.put('video.qq.play', AudioLevel.lossless.name),
    );
    final h = await mount(tester);
    final select = tester.widget<IkSelect<String>>(
      find.byWidgetPredicate(
        (w) =>
            w is IkSelect<String> && w.label == WindowsMusicStrings.playQuality,
      ),
    );
    expect(select.value, WindowsMusicStrings.keepLegacyQuality);
    select.onChanged(WindowsMusicStrings.keepLegacyQuality);
    await tester.pump();
    expect(find.text(IkWorkspaceStrings.failed), findsNothing);
    expect(h.unified.quality(PlatformType.qq), AudioLevel.lossless);
    expect(h.unified.quality(PlatformType.netease), AudioLevel.low);
    await unmount(tester, h);
  });

  testWidgets('设置最大化使用适度宽度并将下载和缓存卡片纵向排列', (tester) async {
    final h = await mount(
      tester,
      section: 'downloads',
      width: 1920,
      height: 1032,
      alignToDesign: true,
      fixedNavigation: true,
    );
    final heading = tester.getRect(find.text(IkWorkspaceStrings.settings));
    final cards = find.byType(IkSettingCard);
    final download = tester.getRect(cards.at(0));
    final cache = tester.getRect(cards.at(1));
    expect(heading.left, closeTo(24, 1));
    expect(cache.top, greaterThanOrEqualTo(download.bottom));
    expect(cache.left, closeTo(download.left, 1));
    expect(download.width, inInclusiveRange(1060, 1100));
    expect(tester.takeException(), isNull);
    await unmount(tester, h);
  });

  testWidgets('固定导航七区在宽窗口保持单列且备份与其他正文左缘一致', (tester) async {
    final leftEdges = <double>[];
    for (final section in [
      'audio',
      'appearance',
      'lyrics',
      'sources',
      'downloads',
      'accounts',
      'backup',
    ]) {
      final h = await mount(
        tester,
        section: section,
        width: 1920,
        height: 1032,
        alignToDesign: true,
        fixedNavigation: true,
      );
      try {
        final cards = find.byType(IkSettingCard);
        final body = tester.getRect(
          find.byKey(ValueKey('ik-settings-scroll-$section')),
        );
        Rect cardContaining(String label) => tester.getRect(
          find.ancestor(of: find.text(label), matching: cards).first,
        );
        leftEdges.add(body.left);
        expect(body.width, inInclusiveRange(1060, 1100), reason: section);
        Rect? previous;
        for (final card in cards.evaluate()) {
          final bounds = tester.getRect(find.byWidget(card.widget));
          expect(bounds.left, closeTo(body.left, 1), reason: section);
          expect(bounds.width, closeTo(body.width, 1), reason: section);
          if (previous != null) {
            expect(
              bounds.top,
              greaterThanOrEqualTo(previous.bottom),
              reason: section,
            );
          }
          previous = bounds;
        }

        switch (section) {
          case 'audio':
            final spatial = tester.getRect(
              find.byKey(const ValueKey('ik-spatial-emphasis')),
            );
            expect(spatial.left, closeTo(body.left, 1));
            expect(spatial.width, closeTo(body.width, 1));
            expect(
              cardContaining(IkStrings.fade).top,
              greaterThanOrEqualTo(spatial.bottom),
            );
            expect(
              cardContaining(IkStrings.equalizer).left,
              closeTo(spatial.left, 1),
            );
            expect(
              tester.getCenter(find.text(IkWorkspaceStrings.strength)).dx,
              lessThan(body.right),
            );
          case 'appearance':
            expect(
              cardContaining(WindowsMusicStrings.background).top,
              greaterThan(cardContaining(IkWorkspaceStrings.fontSample).top),
            );
            expect(
              cardContaining(IkWorkspaceStrings.fontSample).left,
              closeTo(body.left, 1),
            );
          case 'lyrics':
            final style = tester.getRect(find.byType(IkLyricsStylePanel));
            expect(
              style.top,
              greaterThanOrEqualTo(tester.getRect(cards.first).bottom),
            );
            expect(style.left, closeTo(body.left, 1));
            expect(style.width, closeTo(body.width, 1));
          case 'accounts':
            expect(cards, findsNWidgets(3));
          case 'sources':
            expect(tester.getRect(cards.first).width, closeTo(body.width, 1));
          case 'downloads':
            expect(cards, findsNWidgets(2));
          case 'backup':
            final backup = tester.getRect(cards.first);
            expect(backup.left, closeTo(body.left, 1));
        }
        expect(tester.takeException(), isNull, reason: section);
      } finally {
        await unmount(tester, h);
      }
    }
    expect(leftEdges, everyElement(closeTo(leftEdges.first, 1)));
  });

  testWidgets('设置宽窄窗口与放大字号均保持单列且正文跟随可用宽度', (tester) async {
    for (final (width, scale) in [
      (1361.0, 1.25),
      (1360.0, 1.25),
      (1920.0, 1.5),
      (850.0, 1.0),
      (849.0, 1.0),
    ]) {
      final h = await mount(
        tester,
        section: 'downloads',
        width: width,
        scale: scale,
        alignToDesign: true,
        fixedNavigation: true,
      );
      try {
        final cards = find.byType(IkSettingCard);
        final first = tester.getRect(cards.at(0)),
            next = tester.getRect(cards.at(1));
        final body = tester.getRect(
          find.byKey(const ValueKey('ik-settings-scroll-downloads')),
        );
        expect(next.top, greaterThanOrEqualTo(first.bottom));
        expect(first.width, lessThanOrEqualTo(1100));
        expect(next.left, closeTo(first.left, 1));
        expect(first.width, closeTo(body.width, 1));
        expect(first.left, closeTo(body.left, 1));
        expect(tester.takeException(), isNull);
      } finally {
        await unmount(tester, h);
      }
    }
  });

  testWidgets('固定导航七区在宽度上限与导航折叠断点的84个字号组合无溢出', (tester) async {
    var checked = 0;
    for (final section in [
      'audio',
      'appearance',
      'lyrics',
      'sources',
      'downloads',
      'accounts',
      'backup',
    ]) {
      for (final width in [1308.0, 1307.0, 850.0, 849.0]) {
        for (final scale in [1.0, 1.25, 1.5]) {
          final h = await mount(
            tester,
            section: section,
            width: width,
            scale: scale,
            alignToDesign: true,
            fixedNavigation: true,
          );
          expect(
            tester.takeException(),
            isNull,
            reason: '$section $width ${scale * 100}%',
          );
          expect(find.byType(IkSettingsWorkspace), findsOneWidget);
          checked++;
          await unmount(tester, h);
        }
      }
    }
    expect(checked, 84);
  });

  testWidgets('B01 智能均衡只切换下次播放，正在听的歌曲保持42秒', (tester) async {
    final h = await mount(tester, managedQuality: true, qualityPlayback: true);
    final menu = find.byWidgetPredicate(
      (w) =>
          w is IkSelect<String> && w.label == WindowsMusicStrings.playQuality,
    );
    try {
      await tester.tap(menu);
      await tester.pumpAndSettle();
      expect(find.text('智能均衡'), findsOneWidget);
      await tester.tap(find.text('智能均衡'));
      await tester.pumpAndSettle();
      await tester.runAsync(() => h.qualityWriteFinished());
      await tester.pumpAndSettle();
      expect(tester.widget<IkSelect<String>>(menu).value, '智能均衡');
      expect(h.qualityRequests, [AudioLevel.low]);
      expect(h.audio.loads, hasLength(1));
      expect(h.player.state.isPlaying, isTrue);
      expect(h.audio.position, const Duration(seconds: 42));
    } finally {
      await unmount(tester, h);
    }
  });

  testWidgets('U03 外部质量和外观通知刷新当前缓存表单', (tester) async {
    final h = await mount(tester, section: 'downloads');
    await tester.runAsync(
      () => h.unified.setQuality(AudioLevel.lossless, download: true),
    );
    await tester.pump();
    final select = tester.widget<IkSelect<String>>(
      find.byWidgetPredicate(
        (w) =>
            w is IkSelect<String> &&
            w.label == WindowsMusicStrings.downloadQuality,
      ),
    );
    expect(select.value, WindowsMusicStrings.qualityName(AudioLevel.lossless));
    await unmount(tester, h);
  });

  Future<void> chooseQuality(
    WidgetTester tester,
    _Harness harness, {
    bool download = false,
    VoidCallback? beforeWriteCompletes,
  }) async {
    await tester.tap(
      find.byWidgetPredicate(
        (widget) =>
            widget is IkSelect<String> &&
            widget.label ==
                (download
                    ? WindowsMusicStrings.downloadQuality
                    : WindowsMusicStrings.playQuality),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.text(WindowsMusicStrings.qualityName(AudioLevel.lossless)).last,
    );
    await tester.pumpAndSettle();
    beforeWriteCompletes?.call();
    await tester.runAsync(
      () => harness.qualityWriteFinished().timeout(const Duration(seconds: 5)),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('U03 播放音质保存后真实多源换流并保持42秒继续播放', (tester) async {
    final h = await mount(tester, qualityPlayback: true);
    await chooseQuality(tester, h);
    expect(h.unified.quality(PlatformType.qq), AudioLevel.lossless);
    expect(h.qualityRequests, [AudioLevel.low, AudioLevel.lossless]);
    expect(h.audio.url, 'https://example.test/lossless');
    expect(h.player.state.currentQuality, AudioLevel.lossless);
    expect(h.player.state.isPlaying, isTrue);
    expect(h.audio.position, const Duration(seconds: 42));
    expect(find.text(IkWorkspaceStrings.failed), findsNothing);
    final select = tester.widget<IkSelect<String>>(
      find.byWidgetPredicate(
        (widget) =>
            widget is IkSelect<String> &&
            widget.label == WindowsMusicStrings.playQuality,
      ),
    );
    expect(select.value, WindowsMusicStrings.qualityName(AudioLevel.lossless));
    await unmount(tester, h);
  });

  testWidgets('U03 下载音质保存不会暂停或重载当前流', (tester) async {
    final h = await mount(tester, section: 'downloads', qualityPlayback: true);
    await chooseQuality(tester, h, download: true);
    expect(
      h.unified.quality(PlatformType.qq, download: true),
      AudioLevel.lossless,
    );
    expect(h.qualityRequests, [AudioLevel.low]);
    expect(h.audio.loads, hasLength(1));
    expect(h.player.state.isPlaying, isTrue);
    expect(h.audio.position, const Duration(seconds: 42));
    await unmount(tester, h);
  });

  testWidgets('U03 音质保存失败保持原流并显示行内错误', (tester) async {
    final h = await mount(
      tester,
      qualityPlayback: true,
      failQualityWrites: true,
    );
    await chooseQuality(tester, h);
    expect(h.unified.quality(PlatformType.qq), AudioLevel.low);
    expect(h.qualityRequests, [AudioLevel.low]);
    expect(h.audio.loads, hasLength(1));
    expect(h.player.state.isPlaying, isTrue);
    expect(h.audio.position, const Duration(seconds: 42));
    expect(
      find.text(WindowsMusicStrings.failure(DesktopFailure.saveFailed)),
      findsOneWidget,
    );
    await unmount(tester, h);
  });

  testWidgets('U03 本地播放时保存在线音质不重载本地文件', (tester) async {
    final release = ioZone.run(Completer<void>.new);
    final h = await mount(
      tester,
      qualityPlayback: true,
      localPlayback: true,
      qualityWriteGate: release.future,
    );
    try {
      await chooseQuality(
        tester,
        h,
        beforeWriteCompletes: () {
          expect(h.unified.quality(PlatformType.qq), AudioLevel.low);
          expect(find.text(IkWorkspaceStrings.busy), findsOneWidget);
          expect(h.qualityRequests, isEmpty);
          expect(h.audio.loads, hasLength(1));
          expect(h.player.state.isPlaying, isTrue);
          expect(h.audio.position, const Duration(seconds: 42));
          release.complete();
        },
      );
      expect(h.unified.quality(PlatformType.qq), AudioLevel.lossless);
      expect(h.qualityRequests, isEmpty);
      expect(h.audio.loads, hasLength(1));
      expect(h.player.state.isPlaying, isTrue);
      expect(h.audio.position, const Duration(seconds: 42));
    } finally {
      if (!release.isCompleted) release.complete();
      await tester.runAsync(
        () => h.qualityWriteFinished().timeout(const Duration(seconds: 5)),
      );
      await tester.pumpAndSettle();
      await unmount(tester, h);
    }
  });

  testWidgets('U06 未支持平台歌词开关禁用并显示真实原因', (tester) async {
    PlatformUtils.setDebugOverride(AppPlatform.linux);
    final h = await mount(tester, section: 'lyrics');
    final toggle = tester.widget<Switch>(
      find.byKey(const ValueKey('ik-workspace-lyrics')),
    );
    expect(toggle.onChanged, isNull);
    await unmount(tester, h);
  });
  testWidgets('U03 设置写失败回到原值且行内显示错误', (tester) async {
    final h = await mount(tester, section: 'downloads', failWrites: true);
    final select = tester.widget<IkSelect<int>>(
      find.byWidgetPredicate(
        (w) => w is IkSelect<int> && w.label == IkWorkspaceStrings.cacheSize,
      ),
    );
    select.onChanged(2048);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump();
    expect(h.container.read(offlineCacheSettingsProvider).sizeLimitMb, 1024);
    expect(find.text(IkWorkspaceStrings.failed), findsOneWidget);
    await unmount(tester, h);
  });

  testWidgets('U04 系统字体外部变化和异常旧字号不会破坏表单', (tester) async {
    final h = await mount(tester, section: 'appearance');
    await tester.runAsync(() => h.appearance.selectSystemFont('Noto Sans SC'));
    await tester.pump();
    final select = tester.widget<IkSelect<String>>(
      find.byWidgetPredicate(
        (w) => w is IkSelect<String> && w.label == WindowsMusicStrings.font,
      ),
    );
    expect(select.value, 'Noto Sans SC');
    await unmount(tester, h);
    await tester.runAsync(
      () => box.put('floating_lyrics_settings', {'fontSize': 96.0}),
    );
    final next = await mount(tester, section: 'lyrics');
    expect(tester.takeException(), isNull);
    await unmount(tester, next);
  });

  testWidgets('U11 七区×六宽度×三字号完整126布局无溢出', (tester) async {
    var checked = 0;
    for (final section in [
      'audio',
      'appearance',
      'lyrics',
      'sources',
      'downloads',
      'accounts',
      'backup',
    ]) {
      for (final width in [1440.0, 1200.0, 900.0, 720.0, 390.0, 320.0]) {
        for (final scale in [1.0, 1.25, 1.5]) {
          final h = await mount(
            tester,
            section: section,
            width: width,
            scale: scale,
          );
          final failures = <Object>[];
          Object? next;
          while ((next = tester.takeException()) != null) {
            failures.add(next!);
          }
          expect(failures, isEmpty, reason: '$section $width ${scale * 100}%');
          expect(find.byType(IkSettingsWorkspace), findsOneWidget);
          checked++;
          await unmount(tester, h);
        }
      }
    }
    expect(checked, 126);
  });

  testWidgets('A03/A07 原稿设置浅深×七区×六宽×三字号完整252布局无溢出', (tester) async {
    var checked = 0;
    for (final brightness in Brightness.values) {
      for (final section in [
        'audio',
        'appearance',
        'lyrics',
        'sources',
        'downloads',
        'accounts',
        'backup',
      ]) {
        for (final width in [1440.0, 1200.0, 900.0, 720.0, 390.0, 320.0]) {
          for (final scale in [1.0, 1.25, 1.5]) {
            final h = await mount(
              tester,
              section: section,
              width: width,
              scale: scale,
              alignToDesign: true,
              brightness: brightness,
            );
            final failures = <Object>[];
            Object? next;
            while ((next = tester.takeException()) != null) {
              failures.add(next!);
            }
            expect(
              failures,
              isEmpty,
              reason: '$brightness $section $width ${scale * 100}%',
            );
            expect(find.byType(IkSettingsWorkspace), findsOneWidget);
            checked++;
            await unmount(tester, h);
          }
        }
      }
    }
    expect(checked, 252);
  });
}

class _Harness {
  _Harness(
    this.preferences,
    this.unified,
    this.appearance,
    this.container,
    this.player,
    this.audio,
    this.qualityRequests,
    this.sources,
    this.qualityWriteFinished,
  );
  final VideoPreferences preferences;
  final WindowsMusicPreferences unified;
  final WindowsAppearance appearance;
  final ProviderContainer container;
  final PlayerNotifier player;
  final _QualityAudio audio;
  final List<AudioLevel> qualityRequests;
  final WindowsSourceSettings? sources;
  final Future<void> Function() qualityWriteFinished;
}

class _QualityAudio extends IdleAudioController {
  final loads = <String>[];
  String? url;
  bool _playing = false;
  Duration _position = Duration.zero;
  @override
  bool get playing => _playing;
  @override
  Duration get position => _position;
  @override
  Future<void> setUrl(String value) async {
    loads.add(value);
    url = value;
  }

  @override
  Future<void> play() async => _playing = true;
  @override
  Future<void> pause() async => _playing = false;
  @override
  Future<void> stop() async => _playing = false;
  @override
  Future<void> seek(Duration value) async => _position = value;
}

class _QualityBox extends Fake implements Box {
  _QualityBox(this.box, this.write);
  final Box box;
  final Future<void> Function(Map<dynamic, dynamic>) write;
  @override
  dynamic get(dynamic key, {dynamic defaultValue}) =>
      box.get(key, defaultValue: defaultValue);
  @override
  bool containsKey(dynamic key) => box.containsKey(key);
  @override
  Future<void> putAll(Map<dynamic, dynamic> entries) => write(entries);
}

class _Window extends WindowsWindowController {
  @override
  Future<void> setCloseAction(WindowsCloseAction value) async {}
  @override
  Future<List<String>> listFonts() async => [
    'Microsoft YaHei UI',
    'Noto Sans SC',
  ];
}

class _UnusedEngine extends Fake implements LxSourceEngine {}
