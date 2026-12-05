import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:mconnect/core/database/app_database.dart';
import 'package:mconnect/core/network/api_exception.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/core/share/share_links.dart';
import 'package:mconnect/core/widgets/song_actions_sheet.dart';
import 'package:mconnect/features/album/presentation/pages/album_page.dart';
import 'package:mconnect/features/artist/presentation/pages/artist_page.dart';
import 'package:mconnect/features/auth/presentation/pages/login_page.dart';
import 'package:mconnect/features/auth/presentation/providers/auth_provider.dart';
import 'package:mconnect/features/backup/presentation/pages/backup_page.dart';
import 'package:mconnect/features/discovery/presentation/pages/recommendations_page.dart';
import 'package:mconnect/features/download/presentation/providers/download_provider.dart';
import 'package:mconnect/features/download/data/download_directory_service.dart';
import 'package:mconnect/features/download/data/repositories/download_manager.dart';
import 'package:mconnect/features/download/domain/entities/download_task.dart';
import 'package:mconnect/features/download/domain/entities/download_failure.dart';
import 'package:mconnect/features/library/presentation/providers/likes_provider.dart';
import 'package:mconnect/features/library/presentation/providers/history_provider.dart';
import 'package:mconnect/features/download/presentation/providers/download_quality_provider.dart';
import 'package:mconnect/features/download/presentation/screens/download_page.dart';
import 'package:mconnect/features/library/presentation/pages/history_page.dart';
import 'package:mconnect/features/library/presentation/pages/likes_page.dart';
import 'package:mconnect/features/library/presentation/pages/platform_playlists_page.dart';
import 'package:mconnect/features/library/presentation/pages/playlist_detail_page.dart';
import 'package:mconnect/features/library/data/my_playlists_repository.dart';
import 'package:mconnect/features/library/presentation/providers/my_playlists_provider.dart';
import 'package:mconnect/features/local_music/presentation/pages/local_music_page.dart';
import 'package:mconnect/features/local_music/presentation/providers/local_music_provider.dart';
import 'package:mconnect/features/local_music/data/local_lyrics_store.dart';
import 'package:mconnect/features/local_music/data/local_scan_root_store.dart';
import 'package:mconnect/features/local_music/data/local_track_store.dart';
import 'package:mconnect/features/local_music/data/online_library_snapshot.dart';
import 'package:mconnect/features/local_music/data/track_ratings_store.dart';
import 'package:mconnect/features/new_songs/presentation/pages/new_songs_page.dart';
import 'package:mconnect/features/player/data/playback_keep_alive_service.dart';
import 'package:mconnect/features/player/data/playback_notification_service.dart';
import 'package:mconnect/features/player/presentation/pages/queue_page.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/features/settings/presentation/pages/settings_page.dart';
import 'package:mconnect/features/smart_playlists/presentation/pages/smart_playlist_editor_page.dart';
import 'package:mconnect/features/smart_playlists/presentation/pages/smart_playlists_page.dart';
import 'package:mconnect/features/stats/presentation/pages/listening_stats_page.dart';
import 'package:mconnect/features/toplist/presentation/pages/toplists_page.dart';
import 'package:mconnect/l10n/expanded_strings.dart';
import 'package:mconnect/l10n/ik_strings.dart';
import 'package:mconnect/l10n/ik_recent_strings.dart';
import 'package:mconnect/l10n/ik_workspace_strings.dart';
import 'package:mconnect/l10n/video_strings.dart';
import 'package:mconnect/l10n/windows_music_strings.dart';
import 'package:mconnect/models/album.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/artist.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/playlist.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/models/toplist.dart';
import 'package:mconnect/models/user.dart';
import 'package:mconnect/platform/base/music_platform.dart';
import 'package:mconnect/platform/base/platform_registry.dart';
import 'package:mconnect/video_app/data/video_catalog.dart';
import 'package:mconnect/video_app/data/video_kugou_catalog.dart';
import 'package:mconnect/video_app/data/ik_public_recommendations.dart';
import 'package:mconnect/video_app/ik/ik_audio_page.dart';
import 'package:mconnect/video_app/ik/ik_backup_page.dart';
import 'package:mconnect/video_app/ik/ik_catalog_pages.dart';
import 'package:mconnect/video_app/ik/ik_home_page.dart';
import 'package:mconnect/video_app/ik/ik_shell.dart';
import 'package:mconnect/video_app/ik/ik_workspace.dart';
import 'package:mconnect/video_app/ik/ik_workspace_navigation.dart';
import 'package:mconnect/video_app/ik/ik_windows_preview.dart';
import 'package:mconnect/video_app/ik/ik_personal_daily_page.dart';
import 'package:mconnect/video_app/ik/ik_recent_page.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_preview.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_scope.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_shell.dart';
import 'package:mconnect/features/offline_cache/presentation/pages/offline_cache_page.dart';
import 'package:mconnect/features/library/presentation/pages/import_playlist_page.dart';
import 'package:mconnect/video_app/ui/source_manager_page.dart';
import 'package:mconnect/video_app/ui/custom_source_page.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/built_in/catalog.dart';
import 'package:mconnect/video_app/built_in/catalog_coordinator.dart';
import 'package:mconnect/video_app/built_in/fixed_importer.dart';
import 'package:mconnect/video_app/built_in/local_lx_source_bridge.dart';
import 'package:mconnect/video_app/built_in/managed_settings.dart';
import 'package:mconnect/video_app/built_in/source_updater.dart';
import 'package:mconnect/video_app/custom_source/custom_source_storage.dart';
import 'package:mconnect/video_app/custom_source/custom_source_models.dart';
import 'package:mconnect/video_app/ik/ik_settings_workspace.dart';
import 'package:mconnect/video_app/ik/ik_playback_bar.dart';
import 'package:mconnect/video_app/ik/ik_controls.dart';
import 'package:mconnect/video_app/ik/ik_song_table.dart';
import 'package:mconnect/video_app/ik/ik_search_workspace.dart';
import 'package:mconnect/video_app/ik/ik_library_workspace.dart';
import 'package:mconnect/video_app/ik/ik_downloads_workspace.dart';
import 'package:mconnect/video_app/multi_source/multi_source_player.dart';
import 'package:mconnect/video_app/multi_source/source_collection.dart';
import 'package:mconnect/video_app/playback/video_platforms.dart';
import 'package:mconnect/video_app/playback/video_stream_state.dart';
import 'package:mconnect/video_app/ui/video_shell.dart';
import 'package:mconnect/video_app/video_app.dart';
import 'package:mconnect/video_app/video_preferences.dart';
import 'package:mconnect/video_app/windows/windows_appearance.dart';
import 'package:mconnect/video_app/windows/windows_my_page.dart';
import 'package:mconnect/video_app/windows/windows_music_preferences.dart';
import 'package:mconnect/video_app/windows/windows_player_page.dart';
import 'package:mconnect/video_app/windows/windows_window_controller.dart';

import 'support/content_page_fakes.dart';
import 'download_fakes.dart' show MemoryDownloadDirectoryStore;

// 正式装配门：真实 VideoMusicApp + Router + 内容/个人数据 providers。
// 仅音频设备、网络目录和账号认证替换为可控边界，数据库使用真实内存 SQLite。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory scratch;
  late AppDatabase db;
  late Box<dynamic> settings;
  late Zone ioZone;

  setUpAll(() async {
    // 本机审阅截图加载实际字体，不复制字体进发行包。
    final captureFont = Platform.environment['IK_CAPTURE_UI_FONT'];
    if (captureFont != null) {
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
    ioZone = Zone.current;
    scratch = await Directory.systemTemp.createTemp('ik-app-integration-');
    Hive.init(scratch.path);
    settings = await Hive.openBox<dynamic>('settings');
    for (final box in [
      'local_music',
      'listening_stats',
      'smart_playlists',
      'search_history',
    ]) {
      await Hive.openBox<dynamic>(box);
    }
    db = AppDatabase.forTesting(NativeDatabase.memory());
    initializeApplicationDatabase(db);
    await db.customSelect('SELECT 1').get();
  });

  setUp(() async {
    PlatformUtils.setDebugOverride(AppPlatform.linux);
    await settings.clear();
    await settings.put('video.cacheInitialized', true);
    await MyPlaylistsRepository(storageDirectory: scratch)
        .restoreStorageSnapshot(null);
    for (final platform in PlatformType.musicServices) {
      PlatformRegistry.register(_Content(platform));
    }
  });

  tearDown(() {
    PlatformUtils.setDebugOverride(null);
  });

  tearDownAll(() async {
    await Hive.close();
    await db.close();
    final target = scratch.absolute.path;
    final parent = Directory.systemTemp.absolute.path;
    if (!target.startsWith('$parent${Platform.pathSeparator}') ||
        !scratch.uri.pathSegments
            .where((part) => part.isNotEmpty)
            .last
            .startsWith('ik-app-integration-')) {
      throw StateError('拒绝清理非本门创建的目录：$target');
    }
    if (await scratch.exists()) await scratch.delete(recursive: true);
  });

  Future<_Harness> mount(
    WidgetTester tester, {
    double width = 1200,
    double height = 900,
    bool mobileExperience = false,
    bool desktopAppearance = false,
    bool workspace = false,
    bool alignToDesign = false,
    bool pageInteractionRefinements = false,
    bool workspacePageRefinements = false,
    bool organizedPreview = false,
    bool mobileKeyboardLayout = false,
    bool dismissSourceMenuOnBack = false,
    bool withSourceManager = false,
    bool withLocalImportFailures = false,
    bool failFirstSourceSave = false,
    Future<void>? sourceSaveGate,
    DownloadState? downloads,
    double textScale = 1,
    PlayerAudioController? audioController,
    PlayerNotifier? playerNotifier,
    HistoryNotifier? historyNotifier,
    List<String> hotTerms = const [],
    bool hotFailure = false,
    LocalMusicNotifier? localNotifier,
    DownloadManager? downloadManager,
  }) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final catalog = _Catalog(hotTerms: hotTerms, hotFailure: hotFailure);
    final auth = _Auth();
    final preferences = _IoVideoPreferences(settings, ioZone);
    final sourceSettings = withSourceManager
        ? ((failFirstSourceSave
                ? _MobileRetrySourceSettings(preferences, ioZone)
                : sourceSaveGate == null
                ? IkManagedSourceSettings(
                    preferences,
                    enableSmartBalanced: organizedPreview,
                  )
                : _DeferredSourceSettings(preferences, ioZone, sourceSaveGate))
            ..load())
        : null;
    final unified =
        (organizedPreview && sourceSettings != null
              ? IkManagedMusicPreferences(preferences, sources: sourceSettings)
              : WindowsMusicPreferences(
                  preferences,
                  write: (values) => ioZone.run(() async {
                    // Hive 的写锁 Future 不能跨已结束的 FakeAsync zone 传给下一条门。
                    // 使用既有写入边界进入真实 IO，仍验证真实 Hive 持久化与发布顺序。
                    await settings.putAll(values);
                    await settings.flush();
                  }),
                ))
          ..load();
    final window = desktopAppearance ? _Window() : null;
    final appearance = window == null
        ? null
        : WindowsAppearance(
            preferences: unified,
            directory: Directory('${scratch.path}/appearance'),
            window: window,
          );
    if (appearance != null) {
      await tester.runAsync(() async {
        await unified.update(
          unified.value.copyWith(closeAction: WindowsCloseAction.exit),
        );
        await appearance.initialize();
      });
    }
    final player =
        playerNotifier ??
        PlayerNotifier(
          audioController: audioController ?? IdleAudioController(),
          audioControllerFactory: IdleAudioController.new,
          keepAliveController: const NoopPlaybackKeepAliveController(),
          notificationController: const NoopPlaybackNotificationController(),
          stuckWatchdogInterval: Duration.zero,
          playbackHealthCheckInterval: Duration.zero,
          playbackMemorySaveInterval: Duration.zero,
        );
    if (localNotifier != null) await localNotifier.initialize();
    IkLocalLxSourceBridge? localBridge;
    if (withLocalImportFailures) {
      localBridge = await tester.runAsync(() async {
        final folder = await scratch.createTemp('local-import-');
        final rows = [
          for (var i = 1; i <= 8; i++)
            {
              'name': '示例音源 $i',
              'version': '1.0',
              'sha256': '$i' * 64,
              'relativeFile': 'scripts/${'$i' * 64}.js',
              'byteLength': 1,
              'selected': false,
            },
        ];
        await File('${folder.path}/manifest.json').writeAsString(
          jsonEncode({
            'schemaVersion': 1,
            'preferSelected': false,
            'sourceFirstWhenSelected': false,
            'sources': rows,
          }),
        );
        await settings.put(
          IkLocalLxSourceBridge.receiptKey,
          jsonEncode({
            'schemaVersion': 1,
            'sources': {
              for (var i = 1; i <= 8; i++)
                '$i' * 64: i <= 3
                    ? {
                        'state': 'failed',
                        'errorCode': ['timeout', 'network', 'platform'][i - 1],
                      }
                    : {
                        'state': 'complete',
                        'scriptSha256': '$i' * 64,
                        'entryId': sourceSettings!.value.entries[i - 4].id,
                      },
            },
          }),
        );
        final bridge = IkLocalLxSourceBridge(
          settings: sourceSettings!,
          engine: _UnusedSourceEngine(),
          directory: folder,
          runtimeId: 'windows-lx3',
        );
        await bridge.importOnce();
        expect(bridge.results.where((item) => item.retryable), hasLength(3));
        return bridge;
      });
    }
    final container = ProviderContainer(
      overrides: [
        authProvider.overrideWith((ref) => auth),
        if (mobileExperience)
          ikPublicRecommendationsProvider.overrideWithValue(
            _MobilePublicRecommendations(),
          ),
        if (sourceSettings != null)
          ikSourceCatalogProvider.overrideWith((ref) {
            final catalog = IkSourceCatalogCoordinator(
              catalog: IkSourceCatalog.fromJson(
                jsonDecode(
                  File('assets/source-catalog/pdone-v1.json')
                      .readAsStringSync(),
                ) as Map<String, dynamic>,
              ),
              settings: sourceSettings,
              runtimeId: 'windows-lx3',
              importer: IkFixedSourceImporter(engine: _UnusedSourceEngine()),
            );
            ref.onDispose(catalog.dispose);
            return catalog;
          }),
        if (localBridge != null) ...[
          ikLocalLxSourceBridgeProvider.overrideWithValue(localBridge),
          ikSourceUpdaterProvider.overrideWith((ref) {
            final updater = IkSourceUpdater(
              coordinator: ref.read(ikSourceCatalogProvider)!,
              engine: _UnusedSourceEngine(),
              isResolving: () => false,
            );
            ref.onDispose(updater.dispose);
            return updater;
          }),
        ],
        playerProvider.overrideWith((ref) => player),
        if (historyNotifier != null)
          historyProvider.overrideWith((ref) => historyNotifier),
        if (localNotifier != null)
          localMusicProvider.overrideWith((ref) => localNotifier),
        myPlaylistsProvider.overrideWith(
          (ref) => MyPlaylistsNotifier(
            repository: _IoPlaylistsRepository(ioZone, scratch),
          ),
        ),
        downloadProvider.overrideWith(
          (ref) => DownloadNotifier(
            initialState: downloads ?? const DownloadState(),
            manager: downloadManager,
          ),
        ),
        downloadQualityProvider.overrideWithValue(
          (platform) => unified.quality(platform, download: true),
        ),
      ],
    );
    final harness = _Harness(
      container,
      auth,
      catalog,
      unified,
      appearance: appearance,
      window: window,
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      localBridge?.dispose();
      appearance?.dispose();
      unified.dispose();
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      });
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: RepaintBoundary(
          key: const ValueKey('ik-ui-capture'),
          child: (mobileExperience ? VideoMusicApp.mobile : VideoMusicApp.new)(
            redesign: true,
            workspace: workspace,
            alignToDesign: alignToDesign,
            pageInteractionRefinements: pageInteractionRefinements,
            workspacePageRefinements: workspacePageRefinements,
            quickExperienceRefinements: organizedPreview,
            mobileKeyboardLayout: mobileKeyboardLayout,
            dismissSourceMenuOnBack: dismissSourceMenuOnBack,
            sourceSettings: sourceSettings,
            sourceEngine: withSourceManager ? _UnusedSourceEngine() : null,
            customSourceCredentials: MemoryCustomSourceCredentialStore(),
            expandedPlatforms: true,
            preferences: preferences,
            unifiedPreferences: unified,
            windowsAppearance: appearance,
            catalog: catalog,
          ),
        ),
      ),
    );
    await drain(tester);
    return harness;
  }

  Future<void> selectTab(WidgetTester tester, String label) async {
    final navigation = find.byWidgetPredicate(
      (widget) => widget is NavigationRail || widget is NavigationBar,
    );
    await tester.tap(
      find.descendant(of: navigation, matching: find.text(label)),
    );
    await drain(tester);
  }

  Future<void> tapText(WidgetTester tester, Finder owner, String text) async {
    final target = find.descendant(of: owner, matching: find.text(text));
    final scrollables = find.descendant(
      of: owner,
      matching: find.byType(Scrollable),
    );
    if (scrollables.evaluate().isNotEmpty) {
      final scrolling = tester.state<ScrollableState>(scrollables.first);
      for (
        var attempt = 0;
        target.evaluate().isEmpty && attempt < 20;
        attempt++
      ) {
        scrolling.position.jumpTo(
          (scrolling.position.pixels + 180).clamp(
            scrolling.position.minScrollExtent,
            scrolling.position.maxScrollExtent,
          ),
        );
        await tester.pump();
      }
    }
    expect(target, findsWidgets, reason: '必须存在可点击入口：$text');
    await Scrollable.ensureVisible(tester.element(target.first), alignment: .5);
    await tester.pump();
    await tester.tap(target.first);
    await drain(tester);
  }

  Future<void> back(WidgetTester tester) async {
    final playerBack = find
        .descendant(
          of: find.byType(WindowsPlayerPage),
          matching: find.text(WindowsMusicStrings.back),
        )
        .hitTestable();
    await tester.tap(
      playerBack.evaluate().isNotEmpty
          ? playerBack
          : find.byType(BackButton).hitTestable().last,
    );
    await drain(tester);
  }

  Future<_Harness> mountMobile(
    WidgetTester tester, {
    Size size = const Size(360, 800),
    double textScale = 1,
    bool withSourceManager = false,
    bool failFirstSourceSave = false,
    PlayerNotifier? playerNotifier,
    HistoryNotifier? historyNotifier,
  }) async {
    PlatformUtils.setDebugOverride(AppPlatform.android);
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    return mount(
      tester,
      width: size.width,
      height: size.height,
      mobileExperience: true,
      textScale: textScale,
      workspace: true,
      alignToDesign: true,
      pageInteractionRefinements: true,
      workspacePageRefinements: true,
      organizedPreview: true,
      mobileKeyboardLayout: true,
      dismissSourceMenuOnBack: true,
      withSourceManager: withSourceManager,
      failFirstSourceSave: failFirstSourceSave,
      playerNotifier: playerNotifier,
      historyNotifier: historyNotifier,
    );
  }

  Finder mobileKey(String value) => find.byKey(ValueKey(value));

  Future<void> mobileReveal(
    WidgetTester tester,
    Finder target,
    Finder owner, {
    double alignment = 0,
  }) async {
    final scrollable = find
        .descendant(of: owner, matching: find.byType(Scrollable))
        .first;
    expect(scrollable, findsOneWidget, reason: '手机页面必须能滚动到完整内容');
    if (target.evaluate().isEmpty) {
      final state = tester.state<ScrollableState>(scrollable);
      state.position.jumpTo(state.position.minScrollExtent);
      await tester.pump();
      await tester.scrollUntilVisible(
        target,
        120,
        scrollable: scrollable,
        maxScrolls: 160,
      );
    }
    expect(target, findsOneWidget);
    await Scrollable.ensureVisible(
      tester.element(target),
      alignment: alignment,
    );
    await tester.pump();
    expect(target.hitTestable(), findsOneWidget, reason: '完整条目必须可滚动并触摸');
  }

  Future<void> mobileTap(WidgetTester tester, String value) async {
    final target = mobileKey(value);
    final settingsMenu = mobileKey('ik-mobile-settings-page');
    if (value.startsWith('ik-mobile-settings-') &&
        settingsMenu.hitTestable().evaluate().isNotEmpty) {
      await mobileReveal(tester, target, settingsMenu);
    }
    expect(target, findsOneWidget, reason: '手机入口必须真实存在：$value');
    await tester.ensureVisible(target);
    await tester.pump();
    expect(target.hitTestable(), findsOneWidget, reason: '手机入口可触摸：$value');
    await tester.tap(target);
    await drain(tester);
  }

  Future<void> mobileBack(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await drain(tester);
  }

  void expectMobileTouchTarget(WidgetTester tester, String value) {
    final target = mobileKey(value);
    expect(target.hitTestable(), findsOneWidget, reason: value);
    final size = tester.getSize(target);
    expect(size.width, greaterThanOrEqualTo(48), reason: '$value触摸宽度');
    expect(size.height, greaterThanOrEqualTo(48), reason: '$value触摸高度');
  }

  void expectMobileRect(
    WidgetTester tester,
    Finder target,
    Size viewport, {
    double bottomInset = 24,
    bool interactive = true,
  }) {
    expect(interactive ? target.hitTestable() : target, findsOneWidget);
    final rect = tester.getRect(target);
    expect(rect.left, greaterThanOrEqualTo(0));
    expect(rect.right, lessThanOrEqualTo(viewport.width));
    expect(rect.top, greaterThanOrEqualTo(24));
    expect(rect.bottom, lessThanOrEqualTo(viewport.height - bottomInset));
    expect(rect.height, greaterThan(0));
  }

  void expectMobileScrollableCard(
    WidgetTester tester,
    Finder card,
    Finder viewport,
  ) {
    final rect = tester.getRect(card);
    final visible = rect.intersect(tester.getRect(viewport));
    expect(visible.width, greaterThanOrEqualTo(48));
    expect(visible.height, greaterThanOrEqualTo(48));
    final center = visible.center;
    final alignment = Alignment(
      (center.dx - rect.left) / rect.width * 2 - 1,
      (center.dy - rect.top) / rect.height * 2 - 1,
    );
    expect(card.hitTestable(at: alignment), findsOneWidget);
  }

  const mobileLayouts = [
    (size: Size(320, 568), scale: 1.0, label: '320×568/1.0'),
    (size: Size(320, 640), scale: 1.5, label: '320×640/1.5'),
    (size: Size(360, 800), scale: 1.0, label: '360×800/1.0'),
    (size: Size(393, 852), scale: 1.3, label: '393×852/1.3'),
    (size: Size(430, 932), scale: 2.0, label: '430×932/2.0'),
    (size: Size(640, 360), scale: 1.3, label: '640×360/1.3'),
    (size: Size(800, 360), scale: 1.0, label: '800×360/1.0'),
    (size: Size(320, 360), scale: 1.5, label: '320×360/1.5'),
    (size: Size(719, 900), scale: 1.0, label: '719×900/1.0'),
    (size: Size(720, 900), scale: 1.0, label: '720×900/1.0'),
    (size: Size(721, 900), scale: 1.0, label: '721×900/1.0'),
  ];

  for (final layout in mobileLayouts) {
    testWidgets('MOBILE X02 手机真实入口三导航与空底栏 ${layout.label}', (tester) async {
      final app = await mountMobile(
        tester,
        size: layout.size,
        textScale: layout.scale,
      );
      expect(mobileKey('ik-mobile-shell'), findsOneWidget);
      expect(find.byType(IkDesktopWorkspace), findsNothing);
      expect(find.byType(NavigationRail), findsNothing);
      expect(find.byType(IkPlaybackBar), findsNothing);
      expect(mobileKey('ik-mobile-mini-player'), findsNothing);
      expect(find.text(VideoStrings.chooseSong), findsNothing);
      expect(app.container.read(playerProvider).currentSong, isNull);
      final navigation = mobileKey('ik-mobile-navigation');
      expect(navigation, findsOneWidget);
      final navigationRect = tester.getRect(navigation);
      expect(navigationRect.left, greaterThanOrEqualTo(0));
      expect(navigationRect.right, lessThanOrEqualTo(layout.size.width));
      expect(navigationRect.bottom, lessThanOrEqualTo(layout.size.height - 24));
      expect(
        navigationRect.bottom,
        greaterThanOrEqualTo(layout.size.height - 25),
      );
      for (final destination in [
        (0, IkWorkspaceStrings.discovery),
        (1, VideoStrings.search),
        (2, IkWorkspaceStrings.library),
      ]) {
        final key = 'ik-mobile-nav-${destination.$1}';
        expectMobileTouchTarget(tester, key);
        expect(
          find.descendant(
            of: mobileKey(key),
            matching: find.text(destination.$2),
          ),
          findsOneWidget,
        );
      }
      expect(mobileKey('ik-mobile-nav-3'), findsNothing);
      expect(
        find.descendant(of: navigation, matching: find.text(IkStrings.history)),
        findsNothing,
      );
      expect(mobileKey('ik-workspace-search'), findsNothing);
      await mobileTap(tester, 'ik-mobile-nav-1');
      expect(mobileKey('ik-mobile-search-field').hitTestable(), findsOneWidget);
      await mobileTap(tester, 'ik-mobile-nav-2');
      expect(mobileKey('ik-mobile-recent-entry').hitTestable(), findsOneWidget);
      await mobileTap(tester, 'ik-mobile-nav-0');
      expect(mobileKey('ik-mobile-shell'), findsOneWidget);
      expect(app.container.read(playerProvider).currentSong, isNull);
      expect(tester.takeException(), isNull, reason: layout.label);
    });
  }

  testWidgets('MOBILE M05 设置独立全高与七个原分区均可进入返回', (tester) async {
    final player = _MobilePlayer();
    final app = await mountMobile(
      tester,
      withSourceManager: true,
      playerNotifier: player,
    );
    player.showQueue([_song(PlatformType.qq)]);
    await drain(tester);
    await mobileTap(tester, 'ik-mobile-settings');
    final menu = mobileKey('ik-mobile-settings-page');
    expect(menu.hitTestable(), findsOneWidget);
    expect(find.byType(IkDesktopWorkspace), findsNothing);
    expect(mobileKey('ik-mobile-navigation').hitTestable(), findsNothing);
    expect(mobileKey('ik-mobile-mini-player').hitTestable(), findsNothing);
    final menuRect = tester.getRect(menu);
    expect(menuRect.top, 80);
    expect(menuRect.bottom, 776);
    expect(menuRect.height, 696);
    final previous = app.container.read(playerProvider);
    for (final section in [
      'audio',
      'appearance',
      'lyrics',
      'sources',
      'downloads',
      'accounts',
      'backup',
    ]) {
      await mobileTap(tester, 'ik-mobile-settings-$section');
      final content = mobileKey(
        section == 'sources'
            ? 'ik-mobile-source-page'
            : 'ik-mobile-settings-section-$section',
      );
      expect(
        content.hitTestable(),
        findsOneWidget,
        reason: '原设置分区不能消失：$section',
      );
      expect(mobileKey('ik-mobile-navigation').hitTestable(), findsNothing);
      expect(mobileKey('ik-mobile-mini-player').hitTestable(), findsNothing);
      expect(app.container.read(playerProvider.notifier), same(player));
      expect(
        app.container.read(playerProvider).currentSong,
        previous.currentSong,
      );
      expect(app.container.read(playerProvider).position, previous.position);
      await mobileBack(tester);
      expect(menu.hitTestable(), findsOneWidget, reason: '$section返回设置列表');
      expect(tester.takeException(), isNull, reason: section);
    }
    await mobileBack(tester);
    expect(mobileKey('ik-mobile-navigation').hitTestable(), findsOneWidget);
    expect(mobileKey('ik-mobile-mini-player').hitTestable(), findsOneWidget);
    expect(app.container.read(playerProvider.notifier), same(player));
  });

  testWidgets('MOBILE M06 音源独立单标题且不叠全局搜索导航播放器', (tester) async {
    final collection = SourceCollection(
      entries: [
        for (var index = 1; index <= 20; index++)
          SourceEntry(
            'mobile-source-$index',
            LxSourceConfig(
              name: '手机正式来源 $index',
              version: '1.0',
              origin: Uri.https('example.org', '/mobile-source-$index.js'),
              sha256: 'mobile-source-$index',
              script: 'fixture',
              enabled: true,
              sources: {
                'tx': ['128k'],
              },
            ),
          ),
      ],
    );
    await tester.runAsync(
      () => settings.put(SourceSettings.key, jsonEncode(collection.toJson())),
    );
    final app = await mountMobile(tester, withSourceManager: true);
    await mobileTap(tester, 'ik-mobile-settings');
    await mobileTap(tester, 'ik-mobile-settings-sources');
    final source = mobileKey('ik-mobile-source-page');
    expect(source.hitTestable(), findsOneWidget);
    expect(find.text('音源管理').hitTestable(), findsOneWidget);
    expect(mobileKey('ik-workspace-search'), findsNothing);
    expect(mobileKey('ik-mobile-search-field'), findsNothing);
    expect(mobileKey('ik-mobile-navigation').hitTestable(), findsNothing);
    expect(mobileKey('ik-mobile-mini-player').hitTestable(), findsNothing);
    expect(find.byType(IkDesktopWorkspace), findsNothing);
    expect(mobileKey('manager-search').hitTestable(), findsOneWidget);
    expect(
      mobileKey('manager-enabled-mobile-source-1').hitTestable(),
      findsOneWidget,
    );
    expect(
      app.container.read(ikSourceCatalogProvider)!.settings.value.entries,
      hasLength(20),
    );
    await mobileBack(tester);
    expect(mobileKey('ik-mobile-settings-page').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('MOBILE M03 M04 音乐库首屏最近快捷与历史更多触摸入口', (tester) async {
    final history = ioZone.run(
      () => HistoryNotifier(HistoryDao(db), db.songsDao),
    );
    final app = await mountMobile(tester, historyNotifier: history);
    final song = _song(PlatformType.qq, name: '手机最近正式曲目');
    await tester.runAsync(
      () => ioZone.run(() async {
        await history.loadAllHistory();
        await history.recordListen(song);
      }),
    );
    await mobileTap(tester, 'ik-mobile-nav-2');
    expectMobileTouchTarget(tester, 'ik-mobile-recent-entry');
    await mobileTap(tester, 'ik-mobile-recent-entry');
    expect(mobileKey('ik-mobile-recent').hitTestable(), findsOneWidget);
    expect(find.text(song.name).hitTestable(), findsOneWidget);
    expect(find.text(song.artistNames).hitTestable(), findsOneWidget);
    final moreKey = 'ik-mobile-song-more-${song.platform.name}-${song.id}';
    expectMobileTouchTarget(tester, moreKey);
    await mobileTap(tester, moreKey);
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.text(IkRecentStrings.remove), findsOneWidget);
    expect(app.container.read(playerProvider).currentSong, isNull);
    await mobileBack(tester);
    expect(mobileKey('ik-mobile-recent').hitTestable(), findsOneWidget);
    await mobileBack(tester);
    expect(mobileKey('ik-mobile-recent-entry').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('MOBILE IMPORT 音乐库显式导入返回保留页面与播放会话', (tester) async {
    final player = _MobilePlayer();
    final app = await mountMobile(tester, playerNotifier: player);
    player.showQueue([_song(PlatformType.qq), _song(PlatformType.netease)]);
    await drain(tester);
    await mobileTap(tester, 'ik-mobile-nav-2');
    final library = find.byType(IkLibraryWorkspace);
    final libraryState = tester.state(library);
    final before = app.container.read(playerProvider);
    expect(
      find.descendant(
        of: library,
        matching: mobileKey('ik-mobile-import-playlist'),
      ),
      findsOneWidget,
      reason: '音乐库首屏必须保留既有导入歌单入口',
    );
    expectMobileTouchTarget(tester, 'ik-mobile-import-playlist');
    expectMobileRect(
      tester,
      mobileKey('ik-mobile-import-playlist'),
      const Size(360, 800),
    );
    await mobileTap(tester, 'ik-mobile-import-playlist');
    expect(find.byType(ImportPlaylistPage).hitTestable(), findsOneWidget);
    expect(mobileKey('ik-mobile-navigation').hitTestable(), findsNothing);
    expect(mobileKey('ik-mobile-mini-player').hitTestable(), findsNothing);
    await mobileBack(tester);
    expect(mobileKey('ik-mobile-library').hitTestable(), findsOneWidget);
    expect(tester.state(library), same(libraryState));
    expectMobileTouchTarget(tester, 'ik-mobile-import-playlist');
    expect(mobileKey('ik-mobile-navigation').hitTestable(), findsOneWidget);
    expect(mobileKey('ik-mobile-mini-player').hitTestable(), findsOneWidget);
    expect(app.container.read(playerProvider.notifier), same(player));
    expect(app.container.read(playerProvider).currentSong, before.currentSong);
    expect(app.container.read(playerProvider).position, before.position);
    expect(app.container.read(playerProvider).playlist, before.playlist);
    expect(player.requested, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('MOBILE M07 M09 手机播放器和底部队列共享原播放实例', (tester) async {
    final player = _MobilePlayer();
    final app = await mountMobile(tester, playerNotifier: player);
    final songs = [_song(PlatformType.qq), _song(PlatformType.netease)];
    player.showQueue(songs);
    await drain(tester);
    final before = app.container.read(playerProvider);
    expect(mobileKey('ik-mobile-mini-player').hitTestable(), findsOneWidget);
    await mobileTap(tester, 'ik-mobile-mini-queue');
    final queue = mobileKey('ik-mobile-queue-sheet');
    expect(queue.hitTestable(), findsOneWidget);
    expect(find.byType(BottomSheet), findsOneWidget);
    final queueRect = tester.getRect(queue);
    expect(queueRect.left, greaterThanOrEqualTo(0));
    expect(queueRect.right, lessThanOrEqualTo(360));
    expect(queueRect.bottom, greaterThanOrEqualTo(776));
    expect(queueRect.bottom, lessThanOrEqualTo(800));
    for (final song in songs) {
      expect(
        find.descendant(of: queue, matching: find.text(song.name)),
        findsOneWidget,
      );
    }
    await mobileBack(tester);
    expect(queue, findsNothing);
    await mobileTap(tester, 'ik-mobile-mini-open');
    expect(mobileKey('ik-mobile-player-page').hitTestable(), findsOneWidget);
    expect(find.byType(WindowsPlayerPage), findsNothing);
    expect(find.byType(IkDesktopWorkspace), findsNothing);
    expect(find.byType(IkPlaybackBar), findsNothing);
    expect(mobileKey('ik-mobile-navigation').hitTestable(), findsNothing);
    expect(mobileKey('ik-mobile-mini-player').hitTestable(), findsNothing);
    expect(app.container.read(playerProvider.notifier), same(player));
    expect(app.container.read(playerProvider).position, before.position);
    expect(app.container.read(playerProvider).playlist, before.playlist);
    await mobileBack(tester);
    expect(mobileKey('ik-mobile-mini-player').hitTestable(), findsOneWidget);
    expect(app.container.read(playerProvider).currentSong, before.currentSong);
    expect(app.container.read(playerProvider).position, before.position);
    expect(player.requested, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('MOBILE M02 X03 720宽输入法不遮搜索且切区保留查询', (tester) async {
    final app = await mountMobile(tester, size: const Size(720, 900));
    await mobileTap(tester, 'ik-mobile-nav-1');
    final input = mobileKey('ik-mobile-search-field');
    expect(input.hitTestable(), findsOneWidget);
    final controller = tester.widget<TextField>(input).controller;
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    addTearDown(tester.view.resetViewInsets);
    await tester.enterText(input, '手机输入法验收');
    await drain(tester);
    expect(input.hitTestable(), findsOneWidget);
    expect(tester.getRect(input).bottom, lessThanOrEqualTo(580));
    expect(mobileKey('ik-mobile-navigation').hitTestable(), findsNothing);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    tester.view.viewInsets = FakeViewPadding.zero;
    await drain(tester);
    expect(app.catalog.searches.map((request) => request.$2).toSet(), {
      '手机输入法验收',
    });
    await mobileTap(tester, 'ik-mobile-nav-2');
    await mobileTap(tester, 'ik-mobile-nav-1');
    expect(tester.widget<TextField>(input).controller, same(controller));
    expect(tester.widget<TextField>(input).controller!.text, '手机输入法验收');
    expect(find.byType(IkDesktopWorkspace), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('MOBILE M02 M09 搜索歌曲显式更多为触屏底部面板且不误播放', (tester) async {
    final app = await mountMobile(tester);
    await mobileTap(tester, 'ik-mobile-nav-1');
    await tester.enterText(mobileKey('ik-mobile-search-field'), '手机更多验收');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await drain(tester);
    final song = _song(PlatformType.qq, name: '搜索歌曲qq');
    final moreKey = 'ik-mobile-song-more-${song.platform.name}-${song.id}';
    expectMobileTouchTarget(tester, moreKey);
    await mobileTap(tester, moreKey);
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.text('下一首播放'), findsOneWidget);
    expect(find.text('添加到歌单'), findsOneWidget);
    expect(app.container.read(playerProvider).currentSong, isNull);
    await mobileBack(tester);
    expect(find.byType(BottomSheet), findsNothing);
    expect(mobileKey('ik-mobile-search-field').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final platform in [AppPlatform.android, AppPlatform.windows]) {
    testWidgets('MOBILE X07 旧构造保持原工作区 ${platform.name}', (tester) async {
      PlatformUtils.setDebugOverride(platform);
      await mount(
        tester,
        workspace: true,
        alignToDesign: true,
        pageInteractionRefinements: true,
        workspacePageRefinements: true,
        organizedPreview: true,
      );
      expect(find.byType(IkDesktopWorkspace), findsOneWidget);
      expect(mobileKey('ik-mobile-shell'), findsNothing);
      expect(mobileKey('ik-mobile-navigation'), findsNothing);
      expect(mobileKey('ik-mobile-player-page'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('MOBILE FLOW A 音源脏态系统返回与保存失败重试真实Hive', (tester) async {
    final collection = SourceCollection(
      autoSwitch: true,
      entries: [
        SourceEntry(
          'mobile-flow-source',
          LxSourceConfig(
            name: '手机草稿正式来源',
            version: '1.0',
            origin: Uri.https('example.org', '/mobile-flow-source.js'),
            sha256: 'mobile-flow-source',
            script: 'fixture',
            enabled: true,
            sources: {
              'tx': ['128k'],
            },
          ),
        ),
      ],
    );
    await tester.runAsync(
      () => settings.put(SourceSettings.key, jsonEncode(collection.toJson())),
    );
    final app = await mountMobile(
      tester,
      withSourceManager: true,
      failFirstSourceSave: true,
    );
    final sourceSettings =
        app.container.read(ikSourceCatalogProvider)!.settings
            as _MobileRetrySourceSettings;
    final storedBefore = settings.get(SourceSettings.key);
    await mobileTap(tester, 'ik-mobile-settings');
    await mobileTap(tester, 'ik-mobile-settings-sources');
    final page = mobileKey('ik-mobile-source-page');
    final sourceScroll = mobileKey('manager-scroll');
    final toggle = mobileKey('manager-enabled-mobile-flow-source');
    await mobileReveal(tester, toggle, sourceScroll);
    await tester.tap(toggle);
    await drain(tester);
    expect(tester.widget<Switch>(toggle).value, isFalse);
    expect(sourceSettings.value.entries.single.config.enabled, isTrue);
    expect(settings.get(SourceSettings.key), storedBefore);
    await mobileBack(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(
      find.text(ExpandedStrings.keepEditing).hitTestable(),
      findsOneWidget,
    );
    await tester.tap(find.text(ExpandedStrings.keepEditing));
    await drain(tester);
    expect(page.hitTestable(), findsOneWidget);
    await mobileReveal(tester, toggle, sourceScroll);
    expect(tester.widget<Switch>(toggle).value, isFalse);
    final save = mobileKey('manager-save');
    expect(save.hitTestable(), findsOneWidget);
    await tester.runAsync(() => tester.tap(save));
    await drain(tester);
    expect(sourceSettings.saveCalls, 1);
    expect(find.text(ExpandedStrings.saveFailed).hitTestable(), findsOneWidget);
    expect(page.hitTestable(), findsOneWidget);
    expect(save.hitTestable(), findsOneWidget);
    expect(sourceSettings.value.entries.single.config.enabled, isTrue);
    expect(settings.get(SourceSettings.key), storedBefore);
    await mobileReveal(tester, toggle, sourceScroll);
    expect(tester.widget<Switch>(toggle).value, isFalse);
    await tester.runAsync(() => tester.tap(save));
    await drain(tester);
    expect(sourceSettings.saveCalls, 2);
    expect(sourceSettings.value.entries.single.config.enabled, isFalse);
    final stored = SourceCollection.fromJson(
      jsonDecode(settings.get(SourceSettings.key) as String)
          as Map<String, dynamic>,
    );
    expect(stored.entries.single.id, collection.entries.single.id);
    expect(stored.entries.single.config.enabled, isFalse);
    expect(stored.autoSwitch, isTrue);
    expect(save, findsNothing);
    await mobileBack(tester);
    expect(page, findsNothing);
    expect(mobileKey('ik-mobile-settings-page').hitTestable(), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(sourceSettings.saveCalls, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('MOBILE FLOW B 搜索进入设置系统返回保持主区查询与播放会话', (tester) async {
    final player = _MobilePlayer();
    final app = await mountMobile(tester, playerNotifier: player);
    await mobileTap(tester, 'ik-mobile-nav-1');
    final input = mobileKey('ik-mobile-search-field');
    await tester.enterText(input, '设置返回保留查询');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    FocusManager.instance.primaryFocus?.unfocus();
    await drain(tester);
    final queryController = tester.widget<TextField>(input).controller;
    final searches = List.of(app.catalog.searches);
    final song = _song(PlatformType.qq, name: '设置返回会话曲目');
    player.showQueue([song]);
    await drain(tester);
    final before = app.container.read(playerProvider);
    await mobileTap(tester, 'ik-mobile-settings');
    expect(mobileKey('ik-mobile-settings-page').hitTestable(), findsOneWidget);
    expect(mobileKey('ik-mobile-mini-player').hitTestable(), findsNothing);
    await mobileBack(tester);
    expect(mobileKey('ik-mobile-search').hitTestable(), findsOneWidget);
    expect(input.hitTestable(), findsOneWidget);
    expect(tester.widget<TextField>(input).controller, same(queryController));
    expect(tester.widget<TextField>(input).controller!.text, '设置返回保留查询');
    expect(app.catalog.searches, searches);
    expect(app.container.read(playerProvider.notifier), same(player));
    expect(app.container.read(playerProvider).currentSong, before.currentSong);
    expect(
      app.container.read(playerProvider).position,
      const Duration(seconds: 45),
    );
    expect(app.container.read(playerProvider).playlist, before.playlist);
    expect(player.requested, isEmpty);
    expect(mobileKey('ik-mobile-mini-player').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final layout in mobileLayouts) {
    testWidgets('MOBILE MATRIX M01-M09 九场景完整几何 ${layout.label}', (
      tester,
    ) async {
      final player = _MobilePlayer();
      final history = ioZone.run(
        () => HistoryNotifier(HistoryDao(db), db.songsDao),
      );
      final collection = SourceCollection(
        entries: [
          for (var index = 1; index <= 20; index++)
            SourceEntry(
              'mobile-matrix-$index',
              LxSourceConfig(
                name: '完整手机来源 $index',
                version: '1.0',
                origin: Uri.https('example.org', '/mobile-matrix-$index.js'),
                sha256: 'mobile-matrix-$index',
                script: 'fixture',
                enabled: true,
                sources: {
                  'tx': ['128k'],
                },
              ),
            ),
        ],
      );
      await tester.runAsync(
        () => settings.put(SourceSettings.key, jsonEncode(collection.toJson())),
      );
      final app = await mountMobile(
        tester,
        size: layout.size,
        textScale: layout.scale,
        withSourceManager: true,
        playerNotifier: player,
        historyNotifier: history,
      );
      final scenes = <String>[];
      const expectedScenes = [
        'M01',
        'M02',
        'M03',
        'M04',
        'M05',
        'M06',
        'M07',
        'M08',
        'M09',
      ];
      void completed(String scene) {
        expect(
          tester.takeException(),
          isNull,
          reason: '${layout.label} $scene',
        );
        scenes.add(scene);
        debugPrint('MOBILE_MATRIX ${layout.label} $scene completed');
      }

      Future<void> captureMobile(String scene) async {
        if (layout.label != '360×800/1.0' &&
            layout.label != '430×932/2.0' &&
            layout.label != '640×360/1.3') {
          return;
        }
        await captureIkUi(
          tester,
          '手机正式组件非实机-${layout.label.replaceAll('/', '-')}-$scene',
        );
      }

      try {
        expect(mobileKey('ik-mobile-shell'), findsOneWidget);
        expect(find.byType(IkDesktopWorkspace), findsNothing);
        expectMobileRect(tester, mobileKey('ik-mobile-discovery'), layout.size);
        await captureMobile('M01-发现首屏');
        for (var index = 1; index <= 4; index++) {
          final card = mobileKey('ik-catalog-netease-mobile-catalog-$index');
          final title = find.descendant(
            of: card,
            matching: find.text('手机确定性歌单 $index'),
          );
          final discovery = mobileKey('ik-mobile-discovery');
          await mobileReveal(tester, title, discovery, alignment: .5);
          expectMobileRect(tester, title, layout.size);
          expectMobileScrollableCard(tester, card, discovery);
          final count = find
              .descendant(of: card, matching: find.byType(Text))
              .last;
          await mobileReveal(tester, count, discovery, alignment: .5);
          expectMobileRect(tester, count, layout.size);
          expectMobileScrollableCard(tester, card, discovery);
        }
        completed('M01');

        await mobileTap(tester, 'ik-mobile-nav-1');
        final searchInput = mobileKey('ik-mobile-search-field');
        expectMobileRect(tester, searchInput, layout.size);
        await tester.enterText(searchInput, '矩阵手机歌曲');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        FocusManager.instance.primaryFocus?.unfocus();
        await drain(tester);
        final searchMore = mobileKey('ik-mobile-song-more-qq-fixture-qq');
        await mobileReveal(tester, searchMore, mobileKey('ik-mobile-search'));
        expectMobileRect(tester, searchMore, layout.size);
        expectMobileTouchTarget(tester, 'ik-mobile-song-more-qq-fixture-qq');
        expect(app.catalog.searches.map((request) => request.$2).toSet(), {
          '矩阵手机歌曲',
        });
        await captureMobile('M02-搜索结果与更多');
        completed('M02');

        await mobileTap(tester, 'ik-mobile-nav-2');
        expectMobileRect(
          tester,
          mobileKey('ik-mobile-library'),
          layout.size,
          interactive: false,
        );
        expectMobileRect(
          tester,
          mobileKey('ik-mobile-recent-entry'),
          layout.size,
        );
        expectMobileTouchTarget(tester, 'ik-mobile-recent-entry');
        expect(
          app.container.read(authProvider).userFor(PlatformType.qq),
          isNull,
        );
        await captureMobile('M03-音乐库最近快捷');
        completed('M03');

        final recentSong = _song(PlatformType.qq, name: '矩阵最近完整曲目');
        await tester.runAsync(
          () => ioZone.run(() async {
            await history.clearHistory();
            await history.recordListen(recentSong);
          }),
        );
        await mobileTap(tester, 'ik-mobile-recent-entry');
        final recent = mobileKey('ik-mobile-recent');
        expectMobileRect(tester, recent, layout.size);
        final recentMore = mobileKey('ik-mobile-song-more-qq-fixture-qq');
        await mobileReveal(tester, recentMore, recent);
        expectMobileRect(tester, recentMore, layout.size);
        expectMobileTouchTarget(tester, 'ik-mobile-song-more-qq-fixture-qq');
        expect(find.text(recentSong.name), findsOneWidget);
        expect(mobileKey('ik-mobile-navigation').hitTestable(), findsNothing);
        await captureMobile('M04-最近歌曲');
        await mobileBack(tester);
        completed('M04');

        await mobileTap(tester, 'ik-mobile-settings');
        final menu = mobileKey('ik-mobile-settings-page');
        expectMobileRect(tester, menu, layout.size);
        expect(mobileKey('ik-mobile-navigation').hitTestable(), findsNothing);
        await captureMobile('M05-设置首屏');
        for (final section in [
          'audio',
          'appearance',
          'lyrics',
          'sources',
          'downloads',
          'accounts',
          'backup',
        ]) {
          final entry = mobileKey('ik-mobile-settings-$section');
          await mobileReveal(tester, entry, menu);
          expectMobileRect(tester, entry, layout.size);
          expectMobileTouchTarget(tester, 'ik-mobile-settings-$section');
        }
        completed('M05');

        await mobileTap(tester, 'ik-mobile-settings-sources');
        expect(
          mobileKey('ik-mobile-source-page').hitTestable(),
          findsOneWidget,
        );
        expect(find.text('音源管理').hitTestable(), findsOneWidget);
        expect(mobileKey('ik-mobile-navigation').hitTestable(), findsNothing);
        final sourceScroll = mobileKey('manager-scroll');
        expectMobileRect(tester, sourceScroll, layout.size);
        await captureMobile('M06-音源首屏');
        for (var index = 1; index <= 20; index++) {
          final toggle = mobileKey('manager-enabled-mobile-matrix-$index');
          await mobileReveal(tester, toggle, sourceScroll);
          expectMobileRect(tester, toggle, layout.size);
          expect(tester.widget<Switch>(toggle).value, isTrue);
        }
        await captureMobile('M06-完整第20音源');
        expect(
          app.container
              .read(ikSourceCatalogProvider)!
              .settings
              .value
              .entries
              .map((entry) => entry.id),
          collection.entries.map((entry) => entry.id),
        );
        await mobileBack(tester);
        await mobileBack(tester);
        completed('M06');

        final queueSongs = [
          for (var index = 0; index < 24; index++)
            Song(
              id: 'mobile-queue-$index',
              platform: PlatformType.qq,
              name: '完整队列第${index + 1}首手机曲目',
              artists: const [
                Artist(id: 'mobile-matrix-artist', name: '手机长名称歌手与合作歌手'),
              ],
              duration: const Duration(seconds: 200),
            ),
        ];
        player.showQueue(queueSongs);
        await drain(tester);
        final before = app.container.read(playerProvider);
        expectMobileRect(
          tester,
          mobileKey('ik-mobile-mini-player'),
          layout.size,
        );
        await captureMobile('M07-单行迷你播放器');
        await mobileTap(tester, 'ik-mobile-mini-open');
        expect(
          mobileKey('ik-mobile-player-page').hitTestable(),
          findsOneWidget,
        );
        expect(find.byType(WindowsPlayerPage), findsNothing);
        for (final key in [
          'ik-mobile-player-close',
          'ik-mobile-player-toggle',
          'ik-mobile-player-queue',
        ]) {
          expectMobileRect(tester, mobileKey(key), layout.size);
          expectMobileTouchTarget(tester, key);
        }
        expectMobileRect(
          tester,
          mobileKey('ik-mobile-player-seek'),
          layout.size,
        );
        await captureMobile('M07-手机播放首屏');
        await mobileReveal(
          tester,
          mobileKey('ik-mobile-player-show-lyrics'),
          mobileKey('ik-mobile-player-content'),
        );
        await mobileTap(tester, 'ik-mobile-player-show-lyrics');
        expectMobileRect(
          tester,
          mobileKey('ik-mobile-player-show-cover'),
          layout.size,
        );
        expectMobileRect(
          tester,
          mobileKey('ik-mobile-player-toggle'),
          layout.size,
        );
        await captureMobile('M07-歌词与控制');
        await mobileTap(tester, 'ik-mobile-player-show-cover');
        await mobileTap(tester, 'ik-mobile-player-close');
        expect(app.container.read(playerProvider.notifier), same(player));
        expect(app.container.read(playerProvider).position, before.position);
        completed('M07');

        final attemptLines = [
          for (var index = 0; index < 61; index++)
            '候选${index + 1}：已有来源未返回完整可播放地址',
        ];
        app.container
            .read(sourcePlaybackViewProvider.notifier)
            .state = SourcePlaybackView(
          message: '暂时无法播放',
          details: attemptLines.join('\n'),
          sourceName: '验收来源',
        );
        player.setNotice('当前启用且兼容的候选未能播放，保留真实失败详情');
        await drain(tester);
        expectMobileRect(
          tester,
          mobileKey('ik-mobile-mini-details'),
          layout.size,
        );
        await mobileTap(tester, 'ik-mobile-mini-details');
        final details = mobileKey('ik-mobile-playback-details');
        expectMobileRect(tester, details, layout.size, bottomInset: 0);
        expectMobileRect(
          tester,
          mobileKey('ik-mobile-playback-details-close'),
          layout.size,
        );
        await captureMobile('M08-失败详情首屏');
        final detailScroll = mobileKey('ik-mobile-playback-details-scroll');
        for (var index = 0; index < attemptLines.length; index++) {
          final attempt = mobileKey('ik-mobile-attempt-$index');
          await mobileReveal(tester, attempt, detailScroll);
          expectMobileRect(tester, attempt, layout.size);
          expect(tester.widget<Text>(attempt).data, attemptLines[index]);
        }
        await captureMobile('M08-完整第61候选');
        await mobileTap(tester, 'ik-mobile-playback-details-close');
        expect(details, findsNothing);
        expect(player.requested, isEmpty);
        player.showQueue(queueSongs);
        app.container.read(sourcePlaybackViewProvider.notifier).state =
            const SourcePlaybackView();
        await drain(tester);
        completed('M08');

        await mobileTap(tester, 'ik-mobile-mini-queue');
        final queue = mobileKey('ik-mobile-queue-sheet');
        expectMobileRect(tester, queue, layout.size, bottomInset: 0);
        expectMobileRect(
          tester,
          mobileKey('ik-mobile-queue-close'),
          layout.size,
        );
        await captureMobile('M09-队列首屏');
        final queueScroll = mobileKey('ik-mobile-queue-scroll');
        for (var index = 0; index < queueSongs.length; index++) {
          final row = mobileKey('ik-mobile-queue-row-$index');
          await mobileReveal(tester, row, queueScroll);
          final more = mobileKey('ik-mobile-queue-more-$index');
          expectMobileRect(tester, more, layout.size);
          expectMobileTouchTarget(tester, 'ik-mobile-queue-more-$index');
          expect(
            find.descendant(
              of: row,
              matching: find.text(queueSongs[index].name),
            ),
            findsOneWidget,
          );
        }
        await captureMobile('M09-完整第24队列');
        await mobileTap(tester, 'ik-mobile-queue-close');
        expect(queue, findsNothing);
        expect(app.container.read(playerProvider.notifier), same(player));
        expect(app.container.read(playerProvider).playlist, queueSongs);
        expect(app.container.read(playerProvider).position, before.position);
        expect(player.requested, isEmpty);
        completed('M09');
        expect(scenes, expectedScenes);
      } finally {
        debugPrint(
          'MOBILE_MATRIX ${layout.label} completed=${scenes.join(',')} pending=${expectedScenes.where((scene) => !scenes.contains(scene)).join(',')}',
        );
      }
    });
  }

  testWidgets('K02/K05 完整独立入口点击四导航、推荐、榜单详情和新歌', (tester) async {
    await mount(tester);
    expect(find.byType(IkShell), findsOneWidget);
    await selectTab(tester, VideoStrings.search);
    expect(find.byType(IkSearchPage).hitTestable(), findsOneWidget);
    await selectTab(tester, IkStrings.library);
    expect(find.byType(IkLibraryPage).hitTestable(), findsOneWidget);
    await selectTab(tester, VideoStrings.my);
    expect(find.byType(WindowsMyPage).hitTestable(), findsOneWidget);
    await selectTab(tester, IkStrings.home);

    await tapText(tester, find.byType(IkHomePage), IkStrings.recommendations);
    expect(find.byType(RecommendationsPage), findsOneWidget);
    expect(find.byType(VideoMiniPlayer).hitTestable(), findsOneWidget);
    await back(tester);
    await tapText(tester, find.byType(IkHomePage), IkStrings.toplists);
    expect(find.byType(ToplistsPage), findsOneWidget);
    await tapText(tester, find.byType(ToplistsPage), '验收热歌榜');
    expect(find.byType(ToplistDetailPage), findsOneWidget);
    expect(find.text('内容歌曲qq'), findsWidgets);
    await back(tester);
    await back(tester);
    await tapText(tester, find.byType(IkHomePage), IkStrings.newSongs);
    expect(find.byType(NewSongsPage), findsOneWidget);
    expect(find.text('内容歌曲qq'), findsWidgets);
    await back(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('A01/A04 原稿对齐真实共用搜索、来源和专辑歌手路由', (tester) async {
    final app = await mount(tester, workspace: true, alignToDesign: true);
    final shell = find.byType(IkDesktopWorkspace);
    final shellWidget = tester.widget<IkDesktopWorkspace>(shell);
    expect(shellWidget.alignToDesign, isTrue);
    expect(shellWidget.onSearch, isNotNull);
    shellWidget.onSearch!('对齐验收');
    await drain(tester);
    expect(app.catalog.searches.map((c) => c.$2).toSet(), {'对齐验收'});
    expect(find.byType(IkSearchWorkspace).hitTestable(), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(IkSearchWorkspace),
        matching: find.byType(TextField),
      ),
      findsNothing,
    );
    await tester.tap(find.text('搜索歌曲qq').first);
    await drain(tester);
    final player = tester.widget<WindowsPlayerPage>(
      find.byType(WindowsPlayerPage),
    );
    expect(player.alignToDesign, isTrue);
    expect(player.onArtist, isNotNull);
    expect(player.onAlbum, isNotNull);
    player.onAlbum!();
    await drain(tester);
    expect(find.byType(AlbumPage).hitTestable(), findsOneWidget);
    await back(tester);
    tester
        .widget<WindowsPlayerPage>(find.byType(WindowsPlayerPage))
        .onArtist!();
    await drain(tester);
    expect(find.byType(ArtistPage).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('E00 页面修订真实装配与原默认兼容', (tester) async {
    for (final enabled in [false, true]) {
      final app = await mount(
        tester,
        workspace: true,
        alignToDesign: true,
        pageInteractionRefinements: enabled,
      );
      await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-1')));
      await drain(tester);
      expect(
        find.text('查看全部推荐').hitTestable(),
        enabled ? findsNothing : findsOneWidget,
      );
      expect(
        find.text('播放全部').hitTestable(),
        enabled ? findsOneWidget : findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-2')));
      await drain(tester);
      if (enabled) {
        final likes = find.text('喜欢的音乐').hitTestable();
        final before = tester.getTopLeft(likes).dy;
        await tester.tap(
          find.byKey(const ValueKey('ik-library-category-playlists')),
        );
        await drain(tester);
        expect(tester.getTopLeft(likes).dy, moreOrLessEquals(before));
      }
      await app.container
          .read(playerProvider.notifier)
          .playSong(_song(PlatformType.qq));
      await drain(tester);
      final router = GoRouter.of(
        tester.element(find.byType(IkDesktopWorkspace)),
      );
      unawaited(router.push<void>('/player'));
      await drain(tester);
      final playerPage = tester.widget<WindowsPlayerPage>(
        find.byType(WindowsPlayerPage),
      );
      expect(
        playerPage.lyricsAutoResumeDelay,
        enabled ? const Duration(seconds: 3) : null,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await drain(tester);
    }
  });

  testWidgets('E12 新页面真实装配先留主框架且播放器独立，原默认保持', (tester) async {
    for (final enabled in [false, true]) {
      final app = await mount(
        tester,
        workspace: true,
        alignToDesign: true,
        pageInteractionRefinements: true,
        workspacePageRefinements: enabled,
        hotTerms: const ['验收热词'],
      );
      final workspace = find.byType(IkDesktopWorkspace);
      final router = GoRouter.of(tester.element(workspace));
      expect(
        tester
            .widget<IkHomePage>(find.byType(IkHomePage))
            .recommendationsInDiscovery,
        enabled,
      );
      await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-1')));
      await drain(tester);
      expect(
        tester
            .widget<IkSearchWorkspace>(find.byType(IkSearchWorkspace))
            .recommendationsInDiscovery,
        enabled,
      );
      final search = find.byKey(const ValueKey('ik-workspace-search'));
      await tester.enterText(search, '验收热词');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await drain(tester);
      final before = tester
          .widget<EditableText>(
            find.descendant(of: search, matching: find.byType(EditableText)),
          )
          .controller
          .text;
      unawaited(router.push<void>('/downloads'));
      await drain(tester);
      expect(
        find.text('IK Music').hitTestable(),
        enabled ? findsOneWidget : findsNothing,
      );
      expect(find.byType(IkPlaybackBar).hitTestable(), findsOneWidget);
      await app.container
          .read(playerProvider.notifier)
          .playSong(_song(PlatformType.qq));
      await drain(tester);
      unawaited(router.push<void>('/player'));
      await drain(tester);
      expect(
        tester
            .widget<WindowsPlayerPage>(find.byType(WindowsPlayerPage))
            .compactLayout,
        enabled,
      );
      expect(find.text('IK Music').hitTestable(), findsNothing);
      expect(search.hitTestable(), findsNothing);
      expect(find.byType(IkPlaybackBar).hitTestable(), findsOneWidget);
      router.pop();
      await drain(tester);
      router.pop();
      await drain(tester);
      expect(
        tester
            .widget<EditableText>(
              find.descendant(of: search, matching: find.byType(EditableText)),
            )
            .controller
            .text,
        before,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await drain(tester);
    }
  });

  testWidgets('E13 全部32真实路由与错误页内嵌，播放器独立返回', (tester) async {
    final app = await mount(
      tester,
      workspace: true,
      alignToDesign: true,
      workspacePageRefinements: true,
      pageInteractionRefinements: true,
    );
    final router = GoRouter.of(tester.element(find.byType(IkDesktopWorkspace)));
    await app.container
        .read(playerProvider.notifier)
        .playSong(_song(PlatformType.qq));
    await drain(tester);
    final paths = <String, Type>{
      '/queue': QueuePage,
      '/recommendations': RecommendationsPage,
      '/daily': IkPersonalDailyPage,
      '/toplists': ToplistsPage,
      '/new-songs': NewSongsPage,
      '/history': HistoryPage,
      '/local-music': LocalMusicPage,
      '/likes': LikesPage,
      '/platform-playlists': PlatformPlaylistsPage,
      '/import-playlist': ImportPlaylistPage,
      '/downloads': IkDownloadsWorkspace,
      '/offline-cache': OfflineCachePage,
      '/listening-stats': ListeningStatsPage,
      '/smart-playlists': SmartPlaylistsPage,
      '/smart-playlists/editor': SmartPlaylistEditorPage,
      '/backup': IkBackupPage,
      '/settings/audio': IkSettingsWorkspace,
      '/settings/floating-lyrics': IkSettingsWorkspace,
      '/settings': IkSettingsWorkspace,
      for (final section in [
        'appearance',
        'lyrics',
        'sources',
        'downloads',
        'accounts',
        'backup',
      ])
        '/settings/$section': IkSettingsWorkspace,
      '/login/qq': LoginPage,
      '/album/qq/album-a': AlbumPage,
      '/artist/qq/artist-a': ArtistPage,
      '/toplist/qq/chart-a': ToplistDetailPage,
      '/playlist/qq/playlist-a': PlaylistDetailPage,
      '/player': WindowsPlayerPage,
    };
    expect(paths.length, 31);
    for (final entry in paths.entries) {
      unawaited(router.push<void>(entry.key));
      await drain(tester);
      expect(
        find.byType(entry.value).hitTestable(),
        findsOneWidget,
        reason: entry.key,
      );
      if (entry.value == ImportPlaylistPage) {
        expect(
          tester
              .widget<ImportPlaylistPage>(find.byType(entry.value))
              .protectWorkspaceDraft,
          isTrue,
        );
      }
      if (entry.value == SmartPlaylistEditorPage) {
        expect(
          tester
              .widget<SmartPlaylistEditorPage>(find.byType(entry.value))
              .protectWorkspaceDraft,
          isTrue,
        );
      }
      expect(
        find.text('IK Music').hitTestable(),
        entry.key == '/player' ? findsNothing : findsOneWidget,
        reason: entry.key,
      );
      expect(
        find.byType(IkPlaybackBar).hitTestable(),
        findsOneWidget,
        reason: entry.key,
      );
      expect(tester.takeException(), isNull, reason: entry.key);
      router.pop();
      await drain(tester);
      expect(
        find.byType(IkHomePage).hitTestable(),
        findsOneWidget,
        reason: entry.key,
      );
    }
    for (final path in [
      '/album/invalid/id',
      '/login/local',
      '/daily?platform=local',
      '/unknown/page',
    ]) {
      router.go(path);
      await drain(tester);
      expect(
        find.text('这个页面暂时无法打开').hitTestable(),
        findsOneWidget,
        reason: path,
      );
      expect(find.text('IK Music').hitTestable(), findsOneWidget, reason: path);
      await tester.tap(find.text('回到首页'));
      await drain(tester);
      expect(find.byType(IkHomePage).hitTestable(), findsOneWidget);
    }
  });

  for (final (width, scale) in [
    (800.0, 1.0),
    (1024.0, 1.0),
    (1024.0, 1.5),
    (1280.0, 1.0),
    (1312.0, 1.0),
    (1440.0, 1.0),
    (1600.0, 1.0),
    (1920.0, 1.0),
  ]) {
    testWidgets('Windows 底栏短歌名往返 $width / $scale', (tester) async {
      PlatformUtils.setDebugOverride(AppPlatform.windows);
      final player = _NoticePlayer();
      await mount(
        tester,
        width: width,
        textScale: scale,
        workspace: true,
        alignToDesign: true,
        workspacePageRefinements: true,
        organizedPreview: true,
        playerNotifier: player,
      );
      tester.view.physicalSize = Size(width, 768);
      final song = _song(PlatformType.qq, name: '他不懂');
      player.showTrack(song);
      await drain(tester);

      final bar = find.byType(IkPlaybackBar);
      Finder inBar(Finder target) => find.descendant(of: bar, matching: target);
      final cover = inBar(find.byType(VideoCover));
      final heart = inBar(find.byTooltip(VideoStrings.like));
      final inline = inBar(find.byKey(ValueKey('ik-bar-lyrics-qq-${song.id}')));
      final play = inBar(find.byTooltip(VideoStrings.play));
      final queue = inBar(find.byKey(const ValueKey('ik-bar-queue')));
      final seek = inBar(find.byKey(const ValueKey('ik-bar-seek')));
      final root = tester.getRect(find.byKey(const ValueKey('ik-ui-capture')));

      double checkBar() {
        final songTarget = inBar(
          find.ancestor(of: cover, matching: find.byType(InkWell)),
        );
        expect(heart.hitTestable(), findsOneWidget);
        expect(play.hitTestable(), findsOneWidget);
        expect(seek.hitTestable(), findsOneWidget);
        expect(queue.hitTestable(), findsOneWidget);
        expect(tester.getCenter(play).dx, closeTo(root.center.dx, 1));
        expect(
          tester.getRect(heart).left - tester.getRect(songTarget).right,
          inInclusiveRange(0, 12),
        );
        expect(tester.takeException(), isNull);
        return tester.getRect(cover).left - root.left;
      }

      expect(inline, findsOneWidget);
      final workspace = checkBar();
      final queueX = tester.getCenter(queue).dx;
      await tester.tap(cover);
      await drain(tester);
      expect(find.byType(WindowsPlayerPage), findsOneWidget);
      expect(inline, findsNothing);
      final detail = checkBar();
      expect(tester.getCenter(queue).dx, closeTo(queueX, 1));
      if (width == 1312) await captureIkUi(tester, '短歌名详情底栏');
      player.setNotice('当前音源未返回可播放地址');
      await drain(tester);
      expect(inBar(find.text('详情')).hitTestable(), findsOneWidget);
      final failed = checkBar();
      await back(tester);
      player.showTrack(song);
      await drain(tester);
      expect(find.byType(WindowsPlayerPage), findsNothing);
      expect(inline, findsOneWidget);
      final restored = checkBar();
      final positions = [workspace, detail, failed, restored];
      expect(
        positions,
        everyElement(inInclusiveRange(12, 25)),
        reason: '工作区、详情、失败提示、返回的实际封面左距：$positions',
      );
      expect(positions, everyElement(closeTo(workspace, 1)));
    });
  }

  for (final (width, scale, expectedLeft) in [
    (1312.0, 1.0, 24.0),
    (960.0, 1.5, 24.0),
    (1920.0, 1.0, 16.0),
  ]) {
    testWidgets('Windows 设置长歌名失败底栏 $width / $scale', (tester) async {
      PlatformUtils.setDebugOverride(AppPlatform.windows);
      final player = _NoticePlayer();
      await mount(
        tester,
        width: width,
        textScale: scale,
        workspace: true,
        alignToDesign: true,
        workspacePageRefinements: true,
        organizedPreview: true,
        withSourceManager: true,
        playerNotifier: player,
      );
      tester.view.physicalSize = Size(width, 768);
      await drain(tester);
      await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-4')));
      await drain(tester);
      await tester.tap(find.byKey(const ValueKey('ik-settings-sources')));
      await drain(tester);
      final manager = find.byType(SourceManagerPage);
      expect(manager, findsOneWidget);
      final addSource = find.byKey(const ValueKey('manager-tab-add'));
      expect(addSource.hitTestable(), findsOneWidget);
      final settingsState = tester.state(find.byType(IkSettingsWorkspace));
      final song = _song(PlatformType.qq, name: '给远方的你写一首特别长的歌（现场完整版）');
      const reason = '当前音源没有返回可播放地址';
      player.showTrack(song);
      player.setNotice(reason);
      await drain(tester);

      final bar = find.byType(IkPlaybackBar);
      Finder inBar(Finder target) => find.descendant(of: bar, matching: target);
      final cover = inBar(find.byType(VideoCover));
      final details = inBar(find.widgetWithText(TextButton, '详情'));
      final root = tester.getRect(find.byKey(const ValueKey('ik-ui-capture')));
      final offsets = <String, double>{};
      void inspect(String stage) {
        final title = inBar(find.text(song.name));
        final songBox = inBar(
          find.ancestor(of: cover, matching: find.byType(InkWell)),
        );
        final heart = inBar(find.byTooltip(VideoStrings.like));
        final play = inBar(find.byTooltip(VideoStrings.play));
        final queue = inBar(find.byKey(const ValueKey('ik-bar-queue')));
        final seek = inBar(find.byKey(const ValueKey('ik-bar-seek')));
        expect(tester.widget<Text>(title).overflow, TextOverflow.ellipsis);
        for (final target in [cover, heart, details, play, seek, queue]) {
          expect(target.hitTestable(), findsOneWidget, reason: stage);
        }
        expect(inBar(find.text('暂时无法播放')), findsOneWidget);
        expect(tester.getCenter(play).dx, closeTo(root.center.dx, 1));
        expect(
          tester.getRect(heart).left - tester.getRect(songBox).right,
          inInclusiveRange(0, 12),
        );
        expect(tester.takeException(), isNull, reason: stage);
        offsets[stage] = tester.getRect(cover).left - root.left;
      }

      inspect('设置');
      if (width == 1312 || scale > 1) {
        await captureIkUi(tester, '设置长歌名失败-${width.toInt()}');
      }
      await tester.tap(details);
      await drain(tester);
      expect(find.text(reason).hitTestable(), findsOneWidget);
      offsets['原因浮层'] = tester.getRect(cover).left - root.left;
      await tester.tap(find.byTooltip(IkStrings.close));
      await drain(tester);
      expect(find.text(reason), findsNothing);
      inspect('关闭原因');
      await tester.tap(cover);
      await drain(tester);
      expect(find.byType(WindowsPlayerPage), findsOneWidget);
      inspect('独立详情');
      await back(tester);
      expect(manager, findsOneWidget);
      expect(addSource.hitTestable(), findsOneWidget);
      expect(
        tester.state(find.byType(IkSettingsWorkspace)),
        same(settingsState),
      );
      inspect('回到设置');
      expect(player.requested, isEmpty);
      if (Platform.environment.containsKey('IK_CAPTURE_UI_DIR')) {
        debugPrint('IK_BAR_GEOMETRY $width/$scale: $offsets');
      }
      expect(
        offsets.values,
        everyElement(closeTo(expectedLeft, 1)),
        reason: '$width / $scale 的实际封面左距：$offsets',
      );
    });
  }

  for (final width in [1480.0, 1312.0]) {
    testWidgets('Windows 自适应辅助区真实根与详情往返 $width', (tester) async {
      PlatformUtils.setDebugOverride(AppPlatform.windows);
      final player = _NoticePlayer();
      await mount(
        tester,
        width: width,
        workspace: true,
        alignToDesign: true,
        workspacePageRefinements: true,
        organizedPreview: true,
        playerNotifier: player,
      );
      tester.view.physicalSize = Size(width, 768);
      final song = _song(PlatformType.qq, name: '给远方的你写一首特别长的歌（现场完整版）');
      player.showTrack(song);
      await drain(tester);

      final bar = find.byType(IkPlaybackBar);
      Finder inBar(Finder target) => find.descendant(of: bar, matching: target);
      final cover = inBar(find.byType(VideoCover));
      final heart = inBar(find.byTooltip(VideoStrings.like));
      final play = inBar(find.byTooltip(VideoStrings.play));
      final seek = inBar(find.byKey(const ValueKey('ik-bar-seek')));
      final center = inBar(
        find.byKey(const ValueKey('ik-bar-centered-controls')),
      );
      final volume = inBar(find.byKey(const ValueKey('ik-bar-volume')));
      final desktopLyrics = inBar(find.byKey(const ValueKey('ik-bar-lyrics')));
      final audio = inBar(find.widgetWithIcon(IconButton, Icons.tune_rounded));
      final queue = inBar(find.byKey(const ValueKey('ik-bar-queue')));
      final inline = inBar(find.byKey(const ValueKey('ik-bar-current-lyrics')));
      final notice = inBar(
        find.byKey(const ValueKey('ik-playback-compact-status')),
      );
      final details = inBar(find.widgetWithText(TextButton, '详情'));
      final retry = inBar(find.widgetWithText(TextButton, '重试'));
      final root = tester.getRect(find.byKey(const ValueKey('ik-ui-capture')));
      final offsets = <double>[];

      void inspect(String stage, {Finder? supplement}) {
        expect(bar.hitTestable(), findsOneWidget, reason: stage);
        for (final target in [
          cover,
          heart,
          play,
          seek,
          volume,
          desktopLyrics,
          audio,
          queue,
        ]) {
          expect(target.hitTestable(), findsOneWidget, reason: stage);
          final bounds = tester.getRect(target);
          expect(bounds.left, greaterThanOrEqualTo(root.left), reason: stage);
          expect(bounds.right, lessThanOrEqualTo(root.right), reason: stage);
        }
        expect(tester.widget<Slider>(seek).onChanged, isNotNull);
        expect(tester.widget<Slider>(volume).onChanged, isNotNull);
        expect(tester.widget<TextButton>(desktopLyrics).onPressed, isNotNull);
        expect(tester.widget<IconButton>(audio).onPressed, isNotNull);
        expect(tester.widget<IconButton>(queue).onPressed, isNotNull);
        expect(tester.getCenter(play).dx, closeTo(root.center.dx, 1));
        expect(tester.getCenter(center).dx, closeTo(root.center.dx, 1));
        final centerBounds = tester.getRect(center);
        expect(centerBounds.width, inInclusiveRange(280, 680));
        expect(tester.getRect(volume).left, greaterThan(centerBounds.right));
        final songBox = inBar(
          find.ancestor(of: cover, matching: find.byType(InkWell)),
        );
        expect(
          tester.getRect(heart).left - tester.getRect(songBox).right,
          inInclusiveRange(0, 12),
          reason: stage,
        );
        if (supplement != null) {
          expect(supplement, findsOneWidget, reason: stage);
          if (identical(supplement, notice)) {
            expect(details.hitTestable(), findsOneWidget, reason: stage);
            expect(retry.hitTestable(), findsOneWidget, reason: stage);
          } else {
            expect(supplement.hitTestable(), findsOneWidget, reason: stage);
          }
          final bounds = tester.getRect(supplement);
          final heartBounds = tester.getRect(heart);
          expect(
            bounds.left,
            greaterThanOrEqualTo(heartBounds.right + 11),
            reason: '$stage：辅助区必须在喜欢按钮右侧，不提前换到歌曲下方',
          );
          expect(bounds.center.dy, closeTo(heartBounds.center.dy, 1));
          expect(bounds.right, lessThanOrEqualTo(centerBounds.left - 12));
        }
        offsets.add(tester.getRect(cover).left - root.left);
        expect(tester.takeException(), isNull, reason: stage);
      }

      expect(inBar(find.text('验收歌词')), findsOneWidget);
      inspect('工作区歌词', supplement: inline);
      await captureIkUi(tester, '响应式底栏歌词-${width.toInt()}');
      final lyricsCenter = tester.getRect(center);
      final lyricsHeart = tester.getRect(heart);
      final lyricsQueue = tester.getRect(queue);
      await player.seek(const Duration(seconds: 12));
      await drain(tester);
      expect(inBar(find.text('下一句')), findsOneWidget);
      inspect('歌词换句', supplement: inline);
      expect(tester.getRect(center), lyricsCenter);
      expect(tester.getRect(heart), lyricsHeart);
      expect(tester.getRect(queue), lyricsQueue);
      await tester.tap(volume);
      await drain(tester);
      expect(tester.widget<Slider>(volume).value, inExclusiveRange(0, .75));
      await tester.tap(queue);
      await drain(tester);
      expect(find.text(IkStrings.emptyQueue).hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip(IkStrings.close).hitTestable());
      await drain(tester);
      inspect('关闭队列', supplement: inline);

      await tester.tap(cover);
      await drain(tester);
      expect(find.byType(WindowsPlayerPage), findsOneWidget);
      expect(inline, findsNothing);
      expect(notice, findsNothing);
      inspect('详情无辅助区');
      expect(
        tester.getSize(center).width,
        closeTo((width - 720).clamp(0.0, 680.0).toDouble(), 1),
      );
      expect(tester.getSize(center).width, greaterThan(lyricsCenter.width));
      await captureIkUi(tester, '响应式详情无歌词-${width.toInt()}');
      await back(tester);
      expect(find.byType(WindowsPlayerPage), findsNothing);
      inspect('返回工作区', supplement: inline);
      expect(tester.getRect(center), lyricsCenter);

      const failure = '当前音源没有返回可播放地址';
      player.setNotice(failure);
      await drain(tester);
      expect(inline, findsNothing);
      inspect('工作区静态失败', supplement: notice);
      expect(details.hitTestable(), findsOneWidget);
      expect(retry.hitTestable(), findsOneWidget);
      expect(tester.widget<TextButton>(retry).onPressed, isNotNull);
      await captureIkUi(tester, '响应式底栏失败-${width.toInt()}');
      await tester.tap(details);
      await drain(tester);
      expect(find.text(failure).hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip(IkStrings.close).hitTestable());
      await drain(tester);
      expect(find.text(failure), findsNothing);
      inspect('关闭失败原因', supplement: notice);
      await tester.tap(cover);
      await drain(tester);
      expect(find.byType(WindowsPlayerPage), findsOneWidget);
      inspect('详情静态失败', supplement: notice);
      await back(tester);
      inspect('返回失败工作区', supplement: notice);
      player.showTrack(song);
      await drain(tester);
      expect(notice, findsNothing);
      inspect('恢复歌词', supplement: inline);
      expect(tester.getRect(center), lyricsCenter);
      expect(offsets, everyElement(inInclusiveRange(12, 25)));
      expect(offsets, everyElement(closeTo(offsets.first, 1)));
      expect(player.requested, isEmpty);
    });
  }

  testWidgets('Windows 正式入口：底栏靠边，音源分区与播放设置共用当前音质', (tester) async {
    PlatformUtils.setDebugOverride(AppPlatform.windows);
    var collection = const SourceCollection(
      autoSwitch: true,
      sourceFirst: true,
    );
    for (final name in ['本机音源', '在线音源', '备用音源']) {
      collection = collection.upsert(
        LxSourceConfig(
          name: name,
          version: '1.0',
          origin: Uri.https('example.org', '/$name.js'),
          sha256: name,
          script: 'fixture',
          enabled: true,
          sources: const {
            'tx': ['320k'],
            'kg': ['128k'],
          },
        ),
      );
    }
    await tester.runAsync(
      () => settings.putAll({
        IkManagedSourceSettings.smartBalancedKey: true,
        SourceSettings.key: jsonEncode(collection.toJson()),
      }),
    );
    final app = await mount(
      tester,
      width: 1920,
      workspace: true,
      alignToDesign: true,
      workspacePageRefinements: true,
      withSourceManager: true,
      organizedPreview: true,
    );
    await app.container
        .read(playerProvider.notifier)
        .playSong(_song(PlatformType.qq, name: '起风了'));
    await drain(tester);
    expect(
      tester.widget<IkPlaybackBar>(find.byType(IkPlaybackBar)).windowEdges,
      isTrue,
    );
    expect(tester.takeException(), isNull, reason: '根工作区');
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-4')));
    await drain(tester);
    await tester.tap(find.byKey(const ValueKey('ik-settings-sources')));
    await drain(tester);
    final manager = find.byType(SourceManagerPage);
    expect(tester.widget<SourceManagerPage>(manager).organizedLayout, isTrue);
    expect(tester.widget<SourceManagerPage>(manager).modernWorkspace, isTrue);
    await captureIkUi(tester, '现代音源根入口');
    expect(tester.takeException(), isNull, reason: '已添加音源');
    expect(
      find.descendant(of: manager, matching: find.text('智能均衡')).hitTestable(),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('manager-import-link')), findsNothing);
    expect(find.text('本机音源').hitTestable(), findsOneWidget);
    await captureIkUi(tester, '智能均衡-全屏音源页');
    await tester.tap(find.byKey(const ValueKey('manager-tab-add')));
    await drain(tester);
    expect(
      find.byKey(const ValueKey('manager-import-link')).hitTestable(),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull, reason: '添加音源和内置目录');
    await tester.tap(find.byKey(const ValueKey('ik-settings-audio')));
    await drain(tester);
    expect(find.text('智能均衡').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Windows短高来源首屏 960×768／150% 二十来源逐项可达', (tester) async {
    PlatformUtils.setDebugOverride(AppPlatform.windows);
    var collection = const SourceCollection(
      autoSwitch: true,
      sourceFirst: true,
    );
    for (var index = 1; index <= 20; index++) {
      collection = collection.upsert(
        LxSourceConfig(
          name: '短高来源 ${index.toString().padLeft(2, '0')}',
          version: '1.0',
          origin: Uri.https('example.org', '/compact-source-$index.js'),
          sha256: 'compact-$index',
          script: 'fixture',
          enabled: index != 20,
          sources: const {
            'tx': ['320k'],
            'kg': ['128k'],
          },
        ),
      );
    }
    await tester.runAsync(
      () => settings.putAll({
        IkManagedSourceSettings.smartBalancedKey: true,
        SourceSettings.key: jsonEncode(collection.toJson()),
      }),
    );
    final player = _NoticePlayer();
    final app = await mount(
      tester,
      width: 960,
      textScale: 1.5,
      workspace: true,
      alignToDesign: true,
      workspacePageRefinements: true,
      organizedPreview: true,
      withSourceManager: true,
      withLocalImportFailures: true,
      playerNotifier: player,
    );
    tester.view.physicalSize = const Size(960, 768);
    player.showTrack(_song(PlatformType.qq, name: '短高窗口里仍要看清来源与歌曲的完整操作'));
    player.setNotice('当前音源没有返回可播放地址');
    await drain(tester);
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-4')));
    await drain(tester);
    await tester.tap(find.byKey(const ValueKey('ik-settings-sources')));
    await drain(tester);
    Finder key(String value) => find.byKey(ValueKey(value));
    final firstSwitch = key('manager-enabled-${collection.entries.first.id}');
    expect(
      tester
          .widget<SourceManagerPage>(find.byType(SourceManagerPage))
          .modernWorkspace,
      isTrue,
    );
    expect(
      firstSwitch.hitTestable(),
      findsOneWidget,
      reason: '首条来源开关必须在真实根首屏完整可点，不能先滚动寻找',
    );
    expect(key('manager-tab-add').hitTestable(), findsOneWidget);
    await captureIkUi(tester, '短高来源首屏-20项-960');
    await tester.tap(firstSwitch);
    await drain(tester);
    expect(tester.widget<Switch>(firstSwitch).value, isFalse);
    expect(key('manager-save').hitTestable(), findsOneWidget);
    for (final entry in collection.entries) {
      final toggle = key('manager-enabled-${entry.id}');
      for (
        var attempt = 0;
        toggle.hitTestable().evaluate().isEmpty && attempt < 50;
        attempt++
      ) {
        await tester.drag(key('manager-scroll'), const Offset(0, -100));
        await tester.pump(const Duration(milliseconds: 300));
      }
      expect(
        toggle.hitTestable(),
        findsOneWidget,
        reason: '${entry.config.name} 必须逐项可达',
      );
      expect(key('manager-tab-add').hitTestable(), findsOneWidget);
      expect(key('manager-save').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
    await captureIkUi(tester, '短高来源末项-20项-960');
    await tester.runAsync(() => tester.tap(key('manager-save')));
    await drain(tester);
    expect(
      app.container.read(ikSourceUpdaterProvider)!.workspaceDraft.enabled,
      hasLength(18),
    );
    expect(tester.widget<FilledButton>(key('manager-save')).onPressed, isNull);
    final bar = find.byType(IkPlaybackBar);
    final cover = find.descendant(of: bar, matching: find.byType(VideoCover));
    expect(tester.getRect(cover).left, closeTo(24, 1));
    expect(find.text('暂时无法播放'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final layout in [(1920.0, 1.0), (960.0, 1.5)]) {
    testWidgets('Windows 三项本机失败的添加与详情往返 ${layout.$1}', (tester) async {
      PlatformUtils.setDebugOverride(AppPlatform.windows);
      var collection = const SourceCollection(
        autoSwitch: true,
        sourceFirst: true,
      );
      const sourceNames = ['晴空', '夏日', '暮光', '清泉', '月光'];
      for (var i = 1; i <= 20; i++) {
        collection = collection.upsert(
          LxSourceConfig(
            name: '${sourceNames[(i - 1) % sourceNames.length]} $i',
            version: '1.$i',
            origin: Uri.https('example.org', '/music-$i.js'),
            sha256: 'fixture-$i',
            script: 'fixture',
            enabled: i != 20,
            sources: const {
              'tx': ['320k'],
              'wy': ['128k'],
              'kg': ['320k'],
            },
          ),
        );
      }
      await tester.runAsync(
        () => settings.putAll({
          IkManagedSourceSettings.smartBalancedKey: true,
          SourceSettings.key: jsonEncode(
            collection.prefer(collection.entries[2].id).toJson(),
          ),
        }),
      );
      final app = await mount(
        tester,
        width: layout.$1,
        textScale: layout.$2,
        workspace: true,
        alignToDesign: true,
        workspacePageRefinements: true,
        withSourceManager: true,
        organizedPreview: true,
        withLocalImportFailures: true,
      );
      final local = app.container.read(ikLocalLxSourceBridgeProvider)!;
      final catalog = app.container.read(ikSourceCatalogProvider)!;
      if (layout.$2 == 1) {
        tester.view.physicalSize = Size(layout.$1, 1032);
        await drain(tester);
      }
      Finder key(String name) => find.byKey(ValueKey(name));
      Future<void> check(String step) async {
        await drain(tester);
        expect(tester.takeException(), isNull, reason: step);
        expect(find.byType(ErrorWidget), findsNothing, reason: step);
      }

      Future<void> tap(Finder item, String step) async {
        await tester.ensureVisible(item);
        await tester.tap(item);
        await check(step);
      }

      await tap(key('ik-workspace-nav-4'), '打开设置');
      await tap(key('ik-settings-sources'), '打开已添加音源');
      if (layout.$2 == 1) await captureIkUi(tester, '音源列表-20个来源');
      await tap(key('manager-notice-details'), '查看三项失败详情');
      expect(key('manager-import-link').hitTestable(), findsOneWidget);
      final localTitle = find.text('来自本机 LX 的音源');
      final catalogTitle = find.text('内置目录与版本资料');
      Future<void> showInAdd(Finder item, {required bool down}) async {
        for (
          var turn = 0;
          item.hitTestable().evaluate().isEmpty && turn < 30;
          turn++
        ) {
          await tester.drag(
            key('manager-scroll'),
            Offset(0, down ? -230 : 230),
          );
          await check('滚动添加页寻找 $item');
        }
        expect(item.hitTestable(), findsOneWidget);
      }

      // 既允许详情入口已展开，也核对手动展开的行为。
      if (find.text(local.results.first.status).evaluate().isEmpty) {
        await tap(localTitle, '展开本机导入面板');
      }
      for (final result in local.results.where((item) => item.retryable)) {
        expect(find.text(result.status), findsOneWidget);
      }
      expect(find.text('重试未导入的音源'), findsOneWidget);
      if (layout.$2 == 1) await captureIkUi(tester, '添加音源-三项失败');
      await showInAdd(catalogTitle, down: true);
      await tap(catalogTitle, '展开真实内置目录');
      final catalogItem = find.text(catalog.items.first.entry.displayName);
      await showInAdd(catalogItem, down: true);
      await tap(catalogItem, '打开第一项内置来源');
      expect(find.text(catalog.items.first.entry.licenseNote), findsWidgets);
      await tester.drag(key('manager-scroll'), const Offset(0, -420));
      await check('保存添加区滚动位置');
      await tap(key('manager-tab-updates'), '切到维护');
      await tap(key('manager-tab-add'), '直接重回添加');
      await tap(key('manager-tab-list'), '切回列表');
      await tap(key('manager-tab-add'), '相反顺序先访问添加');
      expect(find.byType(SourceManagerPage), findsOneWidget);
      // 子项的 bool 与父滚动的 double 必须各自恢复。
      await showInAdd(catalogTitle, down: false);
      expect(catalogItem, findsOneWidget);
      await tap(catalogTitle, '先收内置目录');
      await showInAdd(localTitle, down: false);
      expect(find.text(local.results.first.status), findsOneWidget);
      await tap(localTitle, '再收本机面板');
      await tap(key('manager-tab-list'), '回到列表仍可选择');
      await tap(key('manager-notice-details'), '详情再次可以打开');
    });
  }

  for (final layout in [
    (size: const Size(360, 800), scale: 1.0, label: '360×800-100字号'),
    (size: const Size(320, 740), scale: 1.3, label: '320×740-130字号'),
  ]) {
    testWidgets('安卓平台音源真实入口保持移动页与筛选保存返回契约 ${layout.label}', (tester) async {
      PlatformUtils.setDebugOverride(AppPlatform.android);
      final collection = SourceCollection(
        autoSwitch: true,
        sourceFirst: true,
        entries: [
          for (var index = 1; index <= 4; index++)
            SourceEntry(
              'android-source-$index',
              LxSourceConfig(
                name: '移动验收音源 $index',
                version: '1.0',
                origin: Uri.https('example.org', '/android-source-$index.js'),
                sha256: 'android-source-$index',
                script: 'fixture',
                enabled: true,
                sources: {
                  index.isOdd ? 'tx' : 'kg': ['128k'],
                },
              ),
            ),
        ],
      );
      await tester.runAsync(
        () => settings.putAll({
          IkManagedSourceSettings.smartBalancedKey: true,
          SourceSettings.key: jsonEncode(collection.toJson()),
        }),
      );
      final app = await mount(
        tester,
        width: layout.size.width,
        textScale: layout.scale,
        workspace: true,
        alignToDesign: true,
        pageInteractionRefinements: true,
        workspacePageRefinements: true,
        organizedPreview: true,
        mobileKeyboardLayout: true,
        dismissSourceMenuOnBack: true,
        withSourceManager: true,
      );
      tester.view.physicalSize = layout.size;
      await drain(tester);
      final root = tester.widget<VideoMusicApp>(find.byType(VideoMusicApp));
      expect(PlatformUtils.isAndroid, isTrue);
      expect(root.workspace, isTrue);
      expect(root.alignToDesign, isTrue);
      expect(root.pageInteractionRefinements, isTrue);
      expect(root.workspacePageRefinements, isTrue);
      expect(root.quickExperienceRefinements, isTrue);
      expect(root.mobileKeyboardLayout, isTrue);
      expect(root.dismissSourceMenuOnBack, isTrue);
      expect(tester.takeException(), isNull, reason: '真实Android平台根布局');
      await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-4')));
      await drain(tester);
      final sourcesSection = find.byKey(const ValueKey('ik-settings-sources'));
      await tester.ensureVisible(sourcesSection);
      await tester.tap(sourcesSection);
      await drain(tester);
      expect(tester.takeException(), isNull, reason: '真实设置音源分区');
      await tapText(tester, find.byType(IkSettingsWorkspace), '管理顺序、开关与自定义音源');
      final manager = find.byType(SourceManagerPage);
      expect(manager.hitTestable(), findsOneWidget);
      final managerWidget = tester.widget<SourceManagerPage>(manager);
      expect(managerWidget.modernWorkspace, isFalse);
      expect(managerWidget.organizedLayout, isFalse);
      expect(managerWidget.embedded, isFalse);
      expect(managerWidget.refinedLayout, isFalse);
      expect(managerWidget.modernPolicyMenu, isTrue);
      expect(managerWidget.runtimeId, 'android-lx3');
      expect(tester.takeException(), isNull, reason: '实际移动音源页，不替换为桌面分支');
      final search = find.byKey(const ValueKey('manager-search'));
      await tester.ensureVisible(search);
      await drain(tester);
      await captureIkUi(tester, '安卓平台接线非实机-音源管理-${layout.label}');
      await tester.enterText(search, '移动验收音源');
      FocusManager.instance.primaryFocus?.unfocus();
      await drain(tester);
      final platform = find.byKey(const ValueKey('manager-platform-kg'));
      await tester.ensureVisible(platform);
      await tester.tap(platform);
      await drain(tester);
      expect(tester.widget<ChoiceChip>(platform).selected, isTrue);
      expect(find.text(ExpandedStrings.filterCount(2)), findsOneWidget);
      expect(tester.widget<TextField>(search).controller!.text, '移动验收音源');
      expect(
        find.byKey(const ValueKey('manager-enabled-android-source-1')),
        findsNothing,
      );
      final toggle = find.byKey(
        const ValueKey('manager-enabled-android-source-2'),
      );
      final scroll = find
          .descendant(
            of: find.byKey(const ValueKey('manager-scroll')),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(toggle, 120, scrollable: scroll);
      await tester.ensureVisible(toggle);
      await drain(tester);
      expect(toggle.hitTestable(), findsOneWidget);
      await tester.tap(toggle);
      await drain(tester);
      expect(tester.widget<Switch>(toggle).value, isFalse);
      final sourceSettings = app.container
          .read(ikSourceCatalogProvider)!
          .settings;
      expect(sourceSettings.value.entries[1].config.enabled, isTrue);
      final returnButton = find.descendant(
        of: manager,
        matching: find.byType(BackButton),
      );
      await tester.tap(returnButton);
      await drain(tester);
      expect(
        find.text(ExpandedStrings.keepEditing).hitTestable(),
        findsOneWidget,
      );
      await tester.tap(find.text(ExpandedStrings.keepEditing));
      await drain(tester);
      expect(manager.hitTestable(), findsOneWidget);
      expect(tester.widget<Switch>(toggle).value, isFalse);
      final save = find.byKey(const ValueKey('manager-save'));
      expect(save.hitTestable(), findsOneWidget);
      await tester.runAsync(() => tester.tap(save));
      await drain(tester);
      expect(sourceSettings.value.entries[1].config.enabled, isFalse);
      final stored = SourceCollection.fromJson(
        jsonDecode(settings.get(SourceSettings.key) as String)
            as Map<String, dynamic>,
      );
      expect(
        stored.entries.map((entry) => entry.id),
        collection.entries.map((entry) => entry.id),
      );
      expect(stored.entries[1].config.enabled, isFalse);
      expect(stored.autoSwitch, collection.autoSwitch);
      expect(stored.sourceFirst, collection.sourceFirst);
      expect(find.text(ExpandedStrings.settingsSaved), findsOneWidget);
      expect(tester.takeException(), isNull, reason: '搜索、筛选、草稿与保存无溢出');
      await tester.tap(returnButton);
      await drain(tester);
      expect(find.byType(SourceManagerPage), findsNothing);
      expect(find.byType(IkSettingsWorkspace).hitTestable(), findsOneWidget);
      expect(find.text(ExpandedStrings.keepEditing), findsNothing);
      expect(tester.takeException(), isNull, reason: '已保存后返回原设置页');
    });
  }

  testWidgets('E14 真实音源正文、策略草稿、主导航与HTTP往返', (tester) async {
    final app = await mount(
      tester,
      workspace: true,
      alignToDesign: true,
      workspacePageRefinements: true,
      withSourceManager: true,
    );
    await app.container
        .read(playerProvider.notifier)
        .playSong(_song(PlatformType.qq));
    await drain(tester);
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-4')));
    await drain(tester);
    await tapText(tester, find.byType(IkSettingsWorkspace), '音源');
    final originalSettings = tester.state(find.byType(IkSettingsWorkspace));
    await tapText(tester, find.byType(IkSettingsWorkspace), '管理顺序、开关与自定义音源');
    await drain(tester);
    final manager = find.byType(SourceManagerPage);
    expect(manager.hitTestable(), findsOneWidget);
    expect(tester.widget<SourceManagerPage>(manager).modernPolicyMenu, isTrue);
    expect(find.text('IK Music').hitTestable(), findsOneWidget);
    expect(IkWorkspaceNavigation.maybeOf(tester.element(manager)), isNotNull);
    final router = GoRouter.of(tester.element(manager));
    unawaited(router.push<void>('/player'));
    await drain(tester);
    expect(
      find.text('IK Music').hitTestable(),
      findsNothing,
      reason: '命令式音源页进入播放器仍需独立呈现',
    );
    expect(find.byType(IkPlaybackBar).hitTestable(), findsOneWidget);
    router.pop();
    await drain(tester);
    expect(manager.hitTestable(), findsOneWidget);
    expect(
      tester.state(find.byType(IkSettingsWorkspace, skipOffstage: false)),
      same(originalSettings),
      reason: '音源进入独立播放器再返回必须保留设置State',
    );
    final auto = find.widgetWithText(SwitchListTile, '失败自动切换音源');
    await tester.ensureVisible(auto);
    await tester.tap(auto);
    await drain(tester);
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-1')));
    await drain(tester);
    expect(find.text('继续编辑'), findsOneWidget);
    await tester.tap(find.text('继续编辑'));
    await drain(tester);
    expect(manager.hitTestable(), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-1')));
    await drain(tester);
    await tester.tap(find.text('放弃更改'));
    await drain(tester);
    expect(find.byType(IkSearchWorkspace).hitTestable(), findsOneWidget);
    expect(find.byType(SourceManagerPage), findsNothing);
    expect(
      find.byType(SourceManagerPage, skipOffstage: false),
      findsNothing,
      reason: '已离开的音源页必须完成退场、销毁并注销草稿保护',
    );
    expect(
      tester.state(find.byType(IkSettingsWorkspace, skipOffstage: false)),
      same(originalSettings),
      reason: '音源放弃并切换主区必须保留设置State',
    );
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-4')));
    await drain(tester);
    final returnedWorkspace = tester.widget<IkDesktopWorkspace>(
      find.byType(IkDesktopWorkspace),
    );
    expect(
      returnedWorkspace.index,
      4,
      reason:
          '音源关闭后可再次切换设置；正文=${returnedWorkspace.showRouteBody}，'
          '全页=${returnedWorkspace.fullPage}，路径=${router.state.uri}',
    );
    expect(find.byType(IkSettingsWorkspace).hitTestable(), findsOneWidget);
    expect(
      tester.state(find.byType(IkSettingsWorkspace, skipOffstage: false)),
      same(originalSettings),
      reason: '再次进入设置时沿用原来的音源分区',
    );
    expect(
      find.byKey(const ValueKey('ik-catalog-progress'), skipOffstage: false),
      findsOneWidget,
      reason: '音源面板不能被切换主区重置',
    );
    await tapText(tester, find.byType(IkSettingsWorkspace), '管理顺序、开关与自定义音源');
    await drain(tester);
    await tester.tap(find.byIcon(Icons.settings_ethernet));
    await drain(tester);
    expect(find.byType(VideoCustomSourcePage).hitTestable(), findsOneWidget);
    expect(find.text('IK Music').hitTestable(), findsOneWidget);
    await back(tester);
    expect(find.byType(IkSettingsWorkspace).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('E17 真实根收藏错误、身份失效清除与重新连接', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final app = await mount(
      tester,
      workspace: true,
      alignToDesign: true,
      workspacePageRefinements: true,
    );
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-2')));
    await drain(tester);
    final library = find.byType(IkLibraryWorkspace);
    expect(tester.widget<IkLibraryWorkspace>(library).contextualErrors, isTrue);
    app.auth.replaceUser('e17-account');
    await drain(tester);
    expect(
      tester
          .widget<IkLibraryWorkspace>(library)
          .libraries[PlatformType.qq]!
          .songs
          .single
          .name,
      'e17-account的收藏',
    );
    app.catalog.syncResult = VideoLibrary(
      songs: [_song(PlatformType.qq, name: '错误时保留的收藏')],
      error: const VideoFailure(
        VideoFailureKind.network,
        '收藏接口暂时无法连接',
        canRetry: true,
      ),
    );
    tester.widget<IkLibraryWorkspace>(library).onSync(PlatformType.qq);
    await drain(tester);
    expect(find.text('QQ 音乐收藏同步失败'), findsOneWidget);
    expect(find.text('收藏接口暂时无法连接'), findsOneWidget);
    expect(find.text('错误时保留的收藏'), findsOneWidget);
    final syncCount = app.catalog.syncs.length;
    app.catalog.syncResult = const VideoLibrary(
      error: VideoFailure(VideoFailureKind.sessionExpired, '登录信息已失效'),
    );
    await tester.tap(find.text('重新同步'));
    await drain(tester);
    expect(app.catalog.syncs.length, syncCount + 1);
    expect(
      app.container.read(authProvider).isLoggedIn(PlatformType.qq),
      isFalse,
    );
    expect(
      tester.widget<IkLibraryWorkspace>(library).libraries,
      isNot(contains(PlatformType.qq)),
    );
    expect(find.text('错误时保留的收藏'), findsNothing);
    final notice = find.byKey(const ValueKey('ik-library-expired-qq'));
    expect(notice, findsOneWidget);
    await tester.tap(find.descendant(of: notice, matching: find.text('连接账号')));
    await drain(tester);
    expect(find.byType(IkSettingsWorkspace).hitTestable(), findsOneWidget);
    expect(find.text('QQ 音乐').hitTestable(), findsWidgets);
    app.catalog.syncResult = null;
    app.auth.replaceUser('e17-new-account');
    await drain(tester);
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-2')));
    await drain(tester);
    expect(notice, findsNothing);
    expect(find.text('e17-new-account的收藏'), findsOneWidget);
    expect(find.text('e17-account的收藏'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('酷狗收藏重试失败仍展示上次列表，确认同步为空后才清空', (tester) async {
    PlatformUtils.setDebugOverride(AppPlatform.windows);
    final app = await mount(
      tester,
      workspace: true,
      alignToDesign: true,
      organizedPreview: true,
      workspacePageRefinements: true,
    );
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-2')));
    await drain(tester);
    const platform = PlatformType.kugou;
    app.auth.replaceUser('酷狗测试', platform: platform);
    await drain(tester);
    expect(find.text('酷狗测试的收藏'), findsOneWidget);

    final library = find.byType(IkLibraryWorkspace);
    const failure = VideoFailure(
      VideoFailureKind.network,
      '读取酷狗收藏失败',
      canRetry: true,
    );
    Future<void> expectSyncFailure() async {
      if (!ikWindowsPagePreview) {
        expect(find.text(failure.message), findsNothing);
        await tester.tap(
          find.byKey(const ValueKey('ik-library-sync-status-kugou')),
        );
        await drain(tester);
      }
      expect(find.text(failure.message), findsOneWidget);
      expect(find.text(IkStrings.emptyLikes), findsNothing);
    }

    app.catalog.syncResult = const VideoLibrary(error: failure);
    tester.widget<IkLibraryWorkspace>(library).onSync(platform);
    await drain(tester);
    expect(find.text('酷狗测试的收藏'), findsOneWidget);
    await expectSyncFailure();

    app.catalog.syncResult = const VideoLibrary(
      songs: [Song(id: 'new', platform: platform, name: '这次读到的歌', artists: [])],
      error: failure,
    );
    await tester.tap(find.text('重新同步'));
    await drain(tester);
    expect(find.text('这次读到的歌'), findsOneWidget);
    expect(find.text('酷狗测试的收藏'), findsOneWidget);
    app.catalog.syncResult = const VideoLibrary(error: failure);
    app.auth.replaceUser('另一个酷狗账号', platform: platform);
    await drain(tester);
    expect(find.text('酷狗测试的收藏'), findsNothing);
    expect(find.text('这次读到的歌'), findsNothing);
    await expectSyncFailure();
    app.catalog.syncResult = const VideoLibrary(total: 0, complete: true);
    await tester.tap(find.text('重新同步'));
    await drain(tester);
    expect(find.text(failure.message), findsNothing);
    expect(find.text(IkStrings.emptyLikes), findsOneWidget);
  });

  testWidgets('E17 真实根与独立详情共用单错误条，重新播放当前歌曲一次', (tester) async {
    final player = _NoticePlayer();
    await mount(
      tester,
      workspace: true,
      alignToDesign: true,
      workspacePageRefinements: true,
      playerNotifier: player,
    );
    final song = _song(PlatformType.qq);
    await player.playSong(song);
    await drain(tester);
    player.setNotice('播放未能恢复，已重置播放器，请重试');
    await drain(tester);
    expect(find.text('播放恢复未完成'), findsOneWidget);
    final router = GoRouter.of(tester.element(find.byType(IkDesktopWorkspace)));
    unawaited(router.push<void>('/player'));
    await drain(tester);
    expect(find.text('IK Music').hitTestable(), findsNothing);
    expect(find.byType(IkPlaybackBar).hitTestable(), findsOneWidget);
    expect(find.text('播放恢复未完成').hitTestable(), findsOneWidget);
    expect(find.text('播放未能恢复，已重置播放器，请重试').hitTestable(), findsOneWidget);
    final plays = player.requested.length;
    await tester.tap(find.text('重新播放').hitTestable());
    await drain(tester);
    expect(player.requested.length, plays + 1);
    expect(player.requested.last, same(song));
    expect(find.text('播放恢复未完成'), findsNothing);
    player.setNotice('已跳到下一首');
    await drain(tester);
    expect(find.text('播放提示').hitTestable(), findsOneWidget);
    expect(find.text('重新播放'), findsNothing);
    expect(player.requested.length, plays + 1);
    await back(tester);
    expect(find.text('播放提示').hitTestable(), findsOneWidget);
    expect(find.byType(IkPlaybackBar).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('E18 真实HTTP编辑取消放弃与保存回读，离页销毁保护', (tester) async {
    await mount(
      tester,
      workspace: true,
      alignToDesign: true,
      workspacePageRefinements: true,
      withSourceManager: true,
    );
    Future<void> openHttp() async {
      await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-4')));
      await drain(tester);
      await tapText(tester, find.byType(IkSettingsWorkspace), '音源');
      await tapText(tester, find.byType(IkSettingsWorkspace), '管理顺序、开关与自定义音源');
      await tester.tap(find.byIcon(Icons.settings_ethernet));
      await drain(tester);
      expect(
        tester
            .widget<VideoCustomSourcePage>(find.byType(VideoCustomSourcePage))
            .protectWorkspaceDraft,
        isTrue,
      );
    }

    await openHttp();
    await tester.enterText(
      find.byKey(VideoCustomSourcePage.nameFieldKey),
      '未保存的输入',
    );
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-1')));
    await drain(tester);
    await tester.tap(find.text('继续编辑'));
    await drain(tester);
    expect(
      tester
          .widget<TextField>(find.byKey(VideoCustomSourcePage.nameFieldKey))
          .controller!
          .text,
      '未保存的输入',
    );
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-1')));
    await drain(tester);
    await tester.tap(find.text('放弃更改'));
    await drain(tester);
    expect(
      find.byType(VideoCustomSourcePage, skipOffstage: false),
      findsNothing,
    );
    final reread = VideoPreferences(settings);
    await reread.loadCustomSource();
    expect(reread.customSource, isNull);
    await openHttp();
    await tester.enterText(
      find.byKey(VideoCustomSourcePage.nameFieldKey),
      '验收HTTP源',
    );
    await tester.enterText(
      find.byKey(VideoCustomSourcePage.endpointFieldKey),
      'https://example.test/',
    );
    await tester.tap(find.byKey(VideoCustomSourcePage.qqSwitchKey));
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-1')));
    await drain(tester);
    await tester.tap(find.text('保存并返回'));
    await drain(tester);
    expect(find.byType(IkSearchWorkspace).hitTestable(), findsOneWidget);
    expect(
      find.byType(VideoCustomSourcePage, skipOffstage: false),
      findsNothing,
    );
    await reread.loadCustomSource();
    expect(reread.customSource?.name, '验收HTTP源');
    await openHttp();
    expect(
      tester
          .widget<TextField>(find.byKey(VideoCustomSourcePage.nameFieldKey))
          .controller!
          .text,
      '验收HTTP源',
    );
    await back(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(
      find.byType(VideoCustomSourcePage, skipOffstage: false),
      findsNothing,
    );
    expect(find.byType(IkSettingsWorkspace).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final route in ['/import-playlist', '/smart-playlists/editor']) {
    testWidgets('E19 真实声明式编辑路由$route离页完成并保留主导航', (tester) async {
      await mount(
        tester,
        workspace: true,
        alignToDesign: true,
        workspacePageRefinements: true,
      );
      final router = GoRouter.of(
        tester.element(find.byType(IkDesktopWorkspace)),
      );
      unawaited(router.push<void>(route));
      await drain(tester);
      final page = find.byType(
        route == '/import-playlist'
            ? ImportPlaylistPage
            : SmartPlaylistEditorPage,
      );
      await tester.enterText(
        find.descendant(of: page, matching: find.byType(TextField)).first,
        '新的编辑内容',
      );
      await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-1')));
      await drain(tester);
      await tester.tap(find.text('继续编辑'));
      await drain(tester);
      expect(page.hitTestable(), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-1')));
      await drain(tester);
      await tester.tap(find.text('放弃'));
      await drain(tester);
      expect(
        find.byType(
          route == '/import-playlist'
              ? ImportPlaylistPage
              : SmartPlaylistEditorPage,
          skipOffstage: false,
        ),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-4')));
      await drain(tester);
      expect(find.byType(IkSettingsWorkspace).hitTestable(), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final (searchLeave, openPlayer) in [
    (false, true),
    (true, true),
    (false, false),
  ]) {
    testWidgets('E22 真实音源保存晚返回 search=$searchLeave player=$openPlayer', (
      tester,
    ) async {
      final saveGate = Completer<void>();
      final app = await mount(
        tester,
        workspace: true,
        alignToDesign: true,
        pageInteractionRefinements: true,
        workspacePageRefinements: true,
        withSourceManager: true,
        sourceSaveGate: saveGate.future,
      );
      final sourceSettings =
          app.container.read(ikSourceCatalogProvider)!.settings
              as _DeferredSourceSettings;
      final song = _song(PlatformType.qq);
      await app.container.read(playerProvider.notifier).playSong(song);
      await drain(tester);
      await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-4')));
      await drain(tester);
      await tapText(tester, find.byType(IkSettingsWorkspace), '音源');
      await tapText(tester, find.byType(IkSettingsWorkspace), '管理顺序、开关与自定义音源');
      final manager = find.byType(SourceManagerPage);
      final originalManager = tester.state(manager);
      final originalAuto = sourceSettings.value.autoSwitch;
      final auto = find.widgetWithText(SwitchListTile, '失败自动切换音源');
      await tester.ensureVisible(auto);
      await tester.tap(auto);
      await drain(tester);
      if (searchLeave) {
        await tester.enterText(
          find.byKey(const ValueKey('ik-workspace-search')),
          '等待保存的搜索',
        );
        await tester.testTextInput.receiveAction(TextInputAction.search);
      } else {
        await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-1')));
      }
      await drain(tester);
      await tester.tap(find.text('保存并返回'));
      await drain(tester);
      expect(sourceSettings.saveCalls, 1);
      expect(sourceSettings.value.autoSwitch, originalAuto);
      expect(manager.hitTestable(), findsOneWidget);
      if (openPlayer) {
        await tester.tap(
          find.descendant(
            of: find.byType(IkPlaybackBar).hitTestable(),
            matching: find.text(song.name),
          ),
        );
        await drain(tester);
        expect(find.byType(WindowsPlayerPage).hitTestable(), findsOneWidget);
      }
      saveGate.complete();
      await drain(tester);
      expect(sourceSettings.saveCalls, 1);
      expect(sourceSettings.value.autoSwitch, !originalAuto);
      final stored = jsonDecode(
        settings.get(SourceSettings.key) as String,
      ) as Map<String, dynamic>;
      expect(SourceCollection.fromJson(stored).autoSwitch, !originalAuto);
      if (openPlayer) {
        expect(
          find.byType(WindowsPlayerPage).hitTestable(),
          findsOneWidget,
          reason: '旧离开请求等待保存时，新打开的播放器必须保持',
        );
        expect(find.text('IK Music').hitTestable(), findsNothing);
        expect(app.catalog.searches, isEmpty);
        await back(tester);
        expect(manager.hitTestable(), findsOneWidget);
        expect(tester.state(manager), same(originalManager));
        await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-1')));
        await drain(tester);
      }
      expect(find.byType(IkSearchWorkspace).hitTestable(), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(IkPlaybackBar).hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  // 最终真实根布局门：42个组合全部执行同一流程；截图只取四个代表组合。
  // 独立组件的错误枚举、草稿和键盘门在各自文件中，此处验证实际装配后的布局。
  for (final dark in [false, true]) {
    for (final width in [320.0, 390.0, 720.0, 900.0, 1200.0, 1440.0, 1920.0]) {
      for (final scale in [1.0, 1.25, 1.5]) {
        testWidgets('E21 真实根全布局$width/$scale/dark=$dark', (tester) async {
          await tester.runAsync(
            () => settings.put('video.theme', dark ? 'dark' : 'light'),
          );
          final player = _NoticePlayer();
          final app = await mount(
            tester,
            width: width,
            textScale: scale,
            desktopAppearance: true,
            workspace: true,
            alignToDesign: true,
            pageInteractionRefinements: true,
            workspacePageRefinements: true,
            withSourceManager: true,
            playerNotifier: player,
            hotTerms: const ['真实热词'],
          );
          final workspace = find.byType(IkDesktopWorkspace);
          final search = find.byKey(const ValueKey('ik-workspace-search'));
          final settingsNav = find.byKey(const ValueKey('ik-workspace-nav-4'));
          final router = GoRouter.of(tester.element(workspace));
          final capture =
              (width == 1920 && scale == 1) || (width == 390 && scale == 1.5);
          final variant = '${dark ? 'dark' : 'light'}-${width.toInt()}-$scale';

          Future<void> stage(String name, {bool fullPage = false}) async {
            final exception = tester.takeException();
            if (exception is FlutterError) {
              debugPrint(exception.toStringDeep());
            }
            expect(exception, isNull, reason: '$variant/$name');
            expect(
              tester.widget<IkDesktopWorkspace>(workspace).fullPage,
              fullPage,
              reason: '$variant/$name',
            );
            expect(
              find.byType(IkPlaybackBar).hitTestable(),
              findsOneWidget,
              reason: '$variant/$name必须只有一条可操作播放栏',
            );
            for (final chrome in [find.text('IK Music'), search, settingsNav]) {
              expect(
                chrome.hitTestable(),
                fullPage ? findsNothing : findsOneWidget,
                reason: '$variant/$name主框架显示状态',
              );
            }
            if (capture) await captureIkUi(tester, 'e21-$name-$variant');
          }

          Rect fullReasonTail(Finder finder, String value) {
            final text = tester.widget<Text>(finder);
            expect(text.data, value);
            expect(text.maxLines, isNull);
            expect(text.overflow, isNot(TextOverflow.ellipsis));
            final paragraph = tester.renderObject<RenderParagraph>(finder);
            final boxes = paragraph.getBoxesForSelection(
              TextSelection(
                baseOffset: value.length - 8,
                extentOffset: value.length,
              ),
            );
            expect(boxes, isNotEmpty);
            return boxes.last.toRect().shift(tester.getTopLeft(finder));
          }

          final longReason = List.filled(
            18,
            '平台返回了完整但较长的失败说明，需要保留原因供用户判断，不能据此删除收藏或宣称歌曲永久失效。',
          ).join('\n');

          Future<void> scrollPlaybackReason() async {
            final activeBar = find.byType(IkPlaybackBar).hitTestable();
            final scroll = find.descendant(
              of: activeBar,
              matching: find.byKey(
                const ValueKey('ik-playback-error-reason-scroll'),
              ),
            );
            final reason = find.descendant(
              of: activeBar,
              matching: find.byKey(const ValueKey('ik-playback-error-reason')),
            );
            expect(scroll.hitTestable(), findsOneWidget);
            final state = tester.state<ScrollableState>(
              find.descendant(of: scroll, matching: find.byType(Scrollable)),
            );
            expect(state.position.maxScrollExtent, greaterThan(0));
            await tester.drag(
              scroll,
              Offset(0, -state.position.maxScrollExtent - 96),
            );
            await drain(tester);
            final clip = tester.getRect(scroll);
            final tail = fullReasonTail(reason, longReason);
            expect(tail.top, greaterThanOrEqualTo(clip.top - 1));
            expect(tail.bottom, lessThanOrEqualTo(clip.bottom + 1));
            expect(find.text('播放提示').hitTestable(), findsOneWidget);
            expect(find.text('重新播放').hitTestable(), findsNothing);
          }

          final song = _song(PlatformType.qq);
          await player.playSong(song);
          await drain(tester);
          expect(find.byType(IkHomePage).hitTestable(), findsOneWidget);
          await stage('discovery');

          await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-1')));
          await drain(tester);
          expect(find.byType(IkSearchWorkspace).hitTestable(), findsOneWidget);
          expect(find.text('每日推荐').hitTestable(), findsNothing);
          await tester.enterText(search, '真实热词');
          await tester.testTextInput.receiveAction(TextInputAction.search);
          await drain(tester);
          expect(app.catalog.searches.map((call) => call.$2), contains('真实热词'));
          await stage('search');

          await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-2')));
          await drain(tester);
          final library = find.byType(IkLibraryWorkspace);
          expect(library.hitTestable(), findsOneWidget);
          await stage('library');
          app.auth.replaceUser('e21-account');
          await drain(tester);
          app.catalog.syncResult = VideoLibrary(
            songs: [_song(PlatformType.qq, name: '错误时保留的收藏')],
            error: VideoFailure(
              VideoFailureKind.network,
              longReason,
              canRetry: true,
            ),
          );
          tester.widget<IkLibraryWorkspace>(library).onSync(PlatformType.qq);
          await drain(tester);
          final issue = find.byKey(const ValueKey('ik-library-error-qq'));
          expect(issue, findsOneWidget);
          expect(find.text('QQ 音乐收藏同步失败'), findsOneWidget);
          final retry = find.descendant(
            of: issue,
            matching: find.widgetWithText(TextButton, '重新同步'),
          );
          await Scrollable.ensureVisible(tester.element(retry), alignment: 1);
          await drain(tester);
          expect(retry.hitTestable(), findsOneWidget);
          final libraryTail = fullReasonTail(
            find.descendant(of: issue, matching: find.text(longReason)),
            longReason,
          );
          final libraryViewport = tester.getRect(
            find.descendant(
              of: library,
              matching: find.byType(CustomScrollView),
            ),
          );
          expect(
            libraryTail.top,
            greaterThanOrEqualTo(libraryViewport.top - 1),
          );
          expect(
            libraryTail.bottom,
            lessThanOrEqualTo(libraryViewport.bottom + 1),
          );
          expect(
            tester
                .widget<IkLibraryWorkspace>(library)
                .libraries[PlatformType.qq]!
                .songs
                .single
                .name,
            '错误时保留的收藏',
          );
          await stage('library-error');

          await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-3')));
          await drain(tester);
          expect(find.byType(IkRecentPage).hitTestable(), findsOneWidget);
          await stage('recent');
          await tester.tap(settingsNav);
          await drain(tester);
          expect(
            find.byType(IkSettingsWorkspace).hitTestable(),
            findsOneWidget,
          );
          await stage('settings');

          await tester.tap(find.byTooltip(IkWorkspaceStrings.discovery));
          await drain(tester);
          unawaited(router.push<void>('/daily'));
          await drain(tester);
          expect(
            find.byType(IkPersonalDailyPage).hitTestable(),
            findsOneWidget,
          );
          await stage('daily');
          await back(tester);
          expect(find.byType(IkHomePage).hitTestable(), findsOneWidget);
          await stage('daily-return');

          player.setNotice('播放未能恢复，已重置播放器，请重试');
          await drain(tester);
          expect(find.text('播放恢复未完成').hitTestable(), findsOneWidget);
          await stage('root-recovery');
          unawaited(router.push<void>('/player'));
          await drain(tester);
          expect(
            tester
                .widget<WindowsPlayerPage>(find.byType(WindowsPlayerPage))
                .compactLayout,
            isTrue,
          );
          expect(find.text('播放恢复未完成').hitTestable(), findsOneWidget);
          await stage('player-recovery', fullPage: true);
          final plays = player.requested.length;
          await tester.tap(find.text('重新播放').hitTestable());
          await drain(tester);
          expect(player.requested.length, plays + 1);
          expect(player.requested.last, same(song));
          expect(find.text('播放恢复未完成').hitTestable(), findsNothing);
          player.setNotice(longReason);
          await drain(tester);
          await scrollPlaybackReason();
          await stage('player-long-reason', fullPage: true);
          final originalOnError = FlutterError.onError;
          try {
            FlutterError.onError = (details) {
              FlutterError.dumpErrorToConsole(details, forceReport: true);
              originalOnError!(details);
            };
            await back(tester);
          } finally {
            FlutterError.onError = originalOnError;
          }
          await scrollPlaybackReason();
          await stage('root-long-reason');
          player.setNotice('');
          await drain(tester);

          await tester.tap(settingsNav);
          await drain(tester);
          await tapText(tester, find.byType(IkSettingsWorkspace), '音源');
          await tapText(
            tester,
            find.byType(IkSettingsWorkspace),
            '管理顺序、开关与自定义音源',
          );
          final manager = find.byType(SourceManagerPage);
          expect(manager.hitTestable(), findsOneWidget);
          expect(
            tester.widget<SourceManagerPage>(manager).modernPolicyMenu,
            isTrue,
          );
          await stage('source');
          final trigger = find.byKey(const ValueKey('manager-policy-trigger'));
          await tester.ensureVisible(trigger);
          await tester.tap(trigger);
          await drain(tester);
          final options = find.byType(MenuItemButton).hitTestable();
          expect(options, findsNWidgets(2));
          for (final option in options.evaluate()) {
            final rect = tester.getRect(find.byWidget(option.widget));
            expect(rect.left, greaterThanOrEqualTo(-1));
            expect(rect.right, lessThanOrEqualTo(width + 1));
            expect(rect.top, greaterThanOrEqualTo(-1));
            expect(rect.bottom, lessThanOrEqualTo(901));
          }
          await stage('source-menu');
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await drain(tester);
          expect(find.byType(MenuItemButton).hitTestable(), findsNothing);
          await stage('source-menu-closed');

          await tester.tap(find.byIcon(Icons.settings_ethernet));
          await drain(tester);
          final http = find.byType(VideoCustomSourcePage);
          expect(http.hitTestable(), findsOneWidget);
          expect(
            tester.widget<VideoCustomSourcePage>(http).protectWorkspaceDraft,
            isTrue,
          );
          await stage('http');
          await back(tester);
          expect(find.byType(AlertDialog), findsNothing);
          expect(
            find.byType(VideoCustomSourcePage, skipOffstage: false),
            findsNothing,
          );
          expect(
            find.byType(IkSettingsWorkspace).hitTestable(),
            findsOneWidget,
          );
          await stage('http-clean-return');

          await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-1')));
          await drain(tester);
          expect(find.byType(IkSearchWorkspace).hitTestable(), findsOneWidget);
          expect(
            tester
                .widget<EditableText>(
                  find.descendant(
                    of: search,
                    matching: find.byType(EditableText),
                  ),
                )
                .controller
                .text,
            '真实热词',
            reason: '主区、日推、独立播放器、音源与HTTP往返均保留真实搜索输入',
          );
          await stage('search-return');
        });
      }
    }
  }

  testWidgets('A06 新下载路由与曲库入口共用新工作页和播放栏', (tester) async {
    await mount(tester, workspace: true, alignToDesign: true);
    final router = GoRouter.of(tester.element(find.byType(IkDesktopWorkspace)));
    unawaited(router.push<void>('/downloads'));
    await drain(tester);
    expect(find.byType(IkDownloadsWorkspace).hitTestable(), findsOneWidget);
    expect(find.byType(IkPlaybackBar).hitTestable(), findsOneWidget);
    expect(find.text(VideoStrings.downloadManagement), findsOneWidget);
    await back(tester);
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-2')));
    await drain(tester);
    await tester.tap(find.text(VideoStrings.download).hitTestable());
    await drain(tester);
    expect(find.byType(IkDownloadsWorkspace).hitTestable(), findsOneWidget);
    expect(find.byType(IkPlaybackBar).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('R01 音乐库五分类在同壳切换，后四分类不跳旧路由', (tester) async {
    await mount(tester, workspace: true, alignToDesign: true);
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-2')));
    await drain(tester);
    final library = find.byType(IkLibraryWorkspace);
    final router = GoRouter.of(tester.element(library));
    for (final entry in <(String, Type?, String)>[
      (IkStrings.playlists, PlatformPlaylistsPage, 'playlists'),
      (VideoStrings.localMusic, LocalMusicPage, 'local'),
      (VideoStrings.download, IkDownloadsWorkspace, 'downloads'),
      (IkStrings.smart, SmartPlaylistsPage, 'smart'),
      (IkWorkspaceStrings.likes, null, 'likes'),
    ]) {
      final tab = find
          .descendant(
            of: library,
            matching: find.byKey(ValueKey('ik-library-category-${entry.$3}')),
          )
          .hitTestable();
      expect(tab, findsOneWidget, reason: '五分类始终可见：${entry.$1}');
      await tester.tap(tab);
      await drain(tester);
      expect(
        router.routerDelegate.currentConfiguration.uri.path,
        '/',
        reason: '${entry.$1}应在音乐库同壳切换',
      );
      expect(find.byType(IkDesktopWorkspace).hitTestable(), findsOneWidget);
      expect(find.byType(IkPlaybackBar).hitTestable(), findsOneWidget);
      expect(
        find.descendant(
          of: library,
          matching: find.text(IkWorkspaceStrings.library),
        ),
        findsOneWidget,
      );
      if (entry.$2 != null) {
        expect(find.byType(entry.$2!), findsOneWidget);
      }
      expect(tab.hitTestable(), findsOneWidget, reason: '当前分类仍可点击：${entry.$1}');
      expect(tester.takeException(), isNull, reason: entry.$1);
    }
  });

  testWidgets('R05 搜索空态显示真实热词，点击使用原分来源搜索', (tester) async {
    final app = await mount(
      tester,
      workspace: true,
      alignToDesign: true,
      hotTerms: const ['真实热词一', '真实热词二'],
    );
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-1')));
    await drain(tester);
    final search = find.byType(IkSearchWorkspace);
    expect(
      find.descendant(of: search, matching: find.text('真实热词一')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: search, matching: find.text('真实热词二')),
      findsOneWidget,
    );
    await tester.tap(find.text('真实热词二'));
    await drain(tester);
    expect(app.catalog.searches.map((call) => call.$2).toSet(), {'真实热词二'});
    expect(find.text('真实热词一'), findsNothing);
    expect(find.text('搜索歌曲qq'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('R05 热词失败原因和重试可见，推荐与手动搜索仍可用', (tester) async {
    final app = await mount(
      tester,
      workspace: true,
      alignToDesign: true,
      hotFailure: true,
    );
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-1')));
    await drain(tester);
    final search = find.byType(IkSearchWorkspace);
    expect(
      find.descendant(of: search, matching: find.text('热搜暂时连接失败')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: search, matching: find.text(VideoStrings.retry)),
      findsWidgets,
    );
    expect(
      find.descendant(of: search, matching: find.textContaining('推荐精选')),
      findsWidgets,
    );
    app.catalog.hotFailure = false;
    app.catalog.hotTerms = ['重新取得的热词'];
    await tester.tap(
      find
          .descendant(of: search, matching: find.text(VideoStrings.retry))
          .first,
    );
    await drain(tester);
    expect(find.text('重新取得的热词'), findsOneWidget);
    expect(find.text('热搜暂时连接失败'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('R02 音乐库歌单和规则详情返回原分类，创建与筛选仍可用', (tester) async {
    final app = await mount(tester, workspace: true, alignToDesign: true);
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-2')));
    await drain(tester);
    await tester.tap(
      find.byKey(const ValueKey('ik-library-category-playlists')),
    );
    await drain(tester);
    expect(find.byType(IkDesktopWorkspace).hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('新建歌单').hitTestable());
    await drain(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      '同壳验收歌单',
    );
    await tester.tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('新建')),
    );
    await drain(tester);
    expect(app.container.read(myPlaylistsProvider).isSaving, isFalse);
    expect(app.container.read(myPlaylistsProvider).error, isNull);
    expect(find.text('同壳验收歌单'), findsOneWidget);
    await tester.tap(find.text('同壳验收歌单'));
    await drain(tester);
    expect(find.byType(PlaylistDetailPage).hitTestable(), findsOneWidget);
    await back(tester);
    expect(find.byType(PlatformPlaylistsPage).hitTestable(), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ik-library-category-smart')));
    await drain(tester);
    await tester.tap(find.byTooltip('新建规则').hitTestable());
    await drain(tester);
    expect(find.byType(SmartPlaylistEditorPage).hitTestable(), findsOneWidget);
    await back(tester);
    expect(find.byType(SmartPlaylistsPage), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ik-library-category-local')));
    await drain(tester);
    expect(
      find.byKey(const Key('local-music-search-field')).hitTestable(),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('local-music-merge-switch')).hitTestable(),
      findsOneWidget,
    );
    expect(
      app.container.read(myPlaylistsProvider).playlists.map((p) => p.name),
      contains('同壳验收歌单'),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('R08 已登录账号使用居中窗口，取消不变更账号', (tester) async {
    final app = await mount(tester, workspace: true, alignToDesign: true);
    app.auth.replaceUser('菜单验收账号');
    await drain(tester);
    // 通过实际设置组件的既有入口执行，避免直接调用私有账号方法。
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-4')));
    await drain(tester);
    await tester.tap(find.byKey(const ValueKey('ik-settings-accounts')));
    await drain(tester);
    final settingsPage = tester.widget<IkSettingsWorkspace>(
      find.byType(IkSettingsWorkspace),
    );
    settingsPage.onAccount(PlatformType.qq);
    await drain(tester);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.text('菜单验收账号'), findsWidgets);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await drain(tester);
    expect(
      app.container.read(authProvider).userFor(PlatformType.qq)?.id,
      '菜单验收账号',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('R02 本地分类沿用歌曲列与更多按钮，分组筛选和批量目标居中', (tester) async {
    final local = _localLibrary();
    final app = await mount(
      tester,
      workspace: true,
      alignToDesign: true,
      localNotifier: local,
    );
    final target = await tester.runAsync(
      () => app.container.read(myPlaylistsProvider.notifier).create('本地验收目标'),
    );
    expect(target, isNotNull);
    await drain(tester);
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-2')));
    await drain(tester);
    await tester.tap(find.byKey(const ValueKey('ik-library-category-local')));
    await drain(tester);
    final localPage = find.byType(LocalMusicPage);
    expect(
      find.descendant(of: localPage, matching: find.byType(IkSongTableRow)),
      findsWidgets,
    );
    expect(
      find.descendant(of: localPage, matching: find.byType(IkSongTableHeader)),
      findsOneWidget,
      reason: '本地歌曲与喜欢的音乐使用相同列标题',
    );
    final more = find
        .descendant(of: localPage, matching: find.byTooltip(IkStrings.more))
        .first;
    await tester.ensureVisible(more);
    await tester.tap(more);
    await drain(tester);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.byType(PopupMenuItem<SongAction>), findsWidgets);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await drain(tester);
    for (final view in [
      LocalLibraryView.albums,
      LocalLibraryView.artists,
      LocalLibraryView.folders,
    ]) {
      local.setView(view);
      await drain(tester);
      final group = find
          .descendant(of: localPage, matching: find.byType(ExpansionTile))
          .first;
      await tester.ensureVisible(group);
      await tester.tap(group);
      await drain(tester);
      final row = find.descendant(
        of: group,
        matching: find.byType(IkSongTableRow),
      );
      expect(row, findsOneWidget, reason: '${view.name}组内也沿用统一歌曲列');
      final groupMore = find.descendant(
        of: row,
        matching: find.byTooltip(IkStrings.more),
      );
      await tester.ensureVisible(groupMore);
      await tester.tap(groupMore);
      await drain(tester);
      expect(find.byType(BottomSheet), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await drain(tester);
    }
    local.setView(LocalLibraryView.songs);
    local.setKeyword('本地歌曲甲');
    await drain(tester);
    expect(local.state.visibleSongs.map((song) => song.name), ['本地歌曲甲']);
    local.clearQuery();
    await drain(tester);
    await tester.scrollUntilVisible(
      find.byKey(const Key('local-music-select-toggle')),
      -180,
      scrollable: find
          .descendant(of: localPage, matching: find.byType(Scrollable))
          .first,
    );
    await tester.tap(find.byKey(const Key('local-music-select-toggle')));
    await drain(tester);
    await tester.ensureVisible(find.byKey(const Key('local-music-select-all')));
    await tester.tap(find.byKey(const Key('local-music-select-all')));
    await drain(tester);
    await tester.tap(find.byKey(const Key('local-music-batch-add')));
    await drain(tester);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.byType(Dialog), findsOneWidget);
    await tester.tap(find.text('本地验收目标').hitTestable());
    await drain(tester);
    final saved = await tester.runAsync(
      () =>
          app.container.read(myPlaylistsProvider.notifier).getSongs(target!.id),
    );
    expect(
      saved!.map((song) => song.id).toSet(),
      local.state.songs.map((song) => song.id).toSet(),
    );
    expect(find.byType(Dialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('R07 歌单导出及二维码居中，取消保留当前库分类', (tester) async {
    final app = await mount(tester, workspace: true, alignToDesign: true);
    await tester.runAsync(
      () => app.container.read(myPlaylistsProvider.notifier).create('导出验收歌单'),
    );
    await drain(tester);
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-2')));
    await drain(tester);
    await tester.tap(
      find.byKey(const ValueKey('ik-library-category-playlists')),
    );
    await drain(tester);
    await tester.tap(find.byTooltip('歌单操作').hitTestable());
    await drain(tester);
    await tester.tap(find.text('导出歌单').hitTestable());
    await drain(tester);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.byType(Dialog), findsOneWidget);
    for (final label in [
      '分享链接',
      'M3U8 播放列表',
      '纯文本（歌名 - 歌手）',
      IkStrings.playlistJson,
      '二维码分享',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    await tester.tap(find.text('二维码分享'));
    await drain(tester);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.textContaining('扫码导入'), findsWidgets);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await drain(tester);
    expect(find.byType(PlatformPlaylistsPage), findsOneWidget);
    expect(
      find.byKey(const ValueKey('ik-library-category-playlists')).hitTestable(),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('R07 歌曲菜单打开后后台移除目标行，缩放与取消不访问失效锚点', (tester) async {
    final app = await mount(tester, workspace: true, alignToDesign: true);
    final likes = app.container.read(likesProvider.notifier);
    for (final existing in app.container.read(likesProvider).songs.toList()) {
      await tester.runAsync(() => likes.toggleLike(existing));
    }
    const song = Song(
      id: 'revision-menu-removed-anchor',
      platform: PlatformType.qq,
      name: '后台移除锚点验收歌曲',
      artists: [Artist(id: 'revision-anchor-artist', name: '验收歌手')],
    );
    expect(await tester.runAsync(() => likes.toggleLike(song)), isTrue);
    await drain(tester);
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-2')));
    await drain(tester);
    final library = find.byType(IkLibraryWorkspace);
    final row = find.descendant(
      of: library,
      matching: find.byWidgetPredicate(
        (widget) => widget is IkSongTableRow && widget.song == song,
      ),
    );
    expect(row, findsOneWidget);
    final more = find.descendant(
      of: row,
      matching: find.byTooltip(IkStrings.more),
    );
    await tester.ensureVisible(more);
    await tester.tap(more);
    await drain(tester);
    expect(find.byType(PopupMenuItem<String>), findsWidgets);
    expect(find.byType(BottomSheet), findsNothing);
    expect(tester.takeException(), isNull);
    final downloads = app.container.read(downloadProvider).tasks.toList();

    expect(await tester.runAsync(() => likes.toggleLike(song)), isFalse);
    await drain(tester);
    expect(row, findsNothing, reason: '真实通知器已移除歌曲行和更多按钮');
    tester.view.physicalSize = const Size(900, 900);
    await drain(tester);
    expect(tester.takeException(), isNull, reason: '窗口重排不读取失效按钮上下文');
    expect(find.byType(PopupMenuItem<String>), findsWidgets);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await drain(tester);
    expect(find.byType(PopupMenuItem<String>), findsNothing);
    expect(library.hitTestable(), findsOneWidget);
    expect(app.container.read(likesProvider).songs, isEmpty);
    expect(app.container.read(downloadProvider).tasks, downloads);
    expect(tester.takeException(), isNull);
  });

  testWidgets('R08 VIP下载音质居中，取消不重试，确认沿用统一保存与原重试', (tester) async {
    final song = _song(PlatformType.qq, name: 'VIP音质入口验收歌曲');
    final task = DownloadTask(
      id: DownloadTask.buildId(song, AudioLevel.high),
      song: song,
      quality: AudioLevel.high,
      status: DownloadStatus.failed,
      createdAt: DateTime(2026, 11, 22),
      error: '当前账号无此下载音质权限',
      failureKind: DownloadFailureKind.vip,
    );
    final app = await mount(
      tester,
      workspace: true,
      alignToDesign: true,
      desktopAppearance: true,
      downloads: DownloadState(tasks: [task]),
      downloadManager: DownloadManager(
        directoryService: _IoDownloadDirectoryService(ioZone, scratch),
      ),
    );
    final platform = _VipContent();
    PlatformRegistry.register(platform);
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-2')));
    await drain(tester);
    await tester.tap(
      find.byKey(const ValueKey('ik-library-category-downloads')),
    );
    await drain(tester);
    await tester.tap(find.byKey(const ValueKey('ik-downloads-group-failed')));
    await drain(tester);
    final resolve = find.byKey(ValueKey('ik-download-resolve-${task.id}'));
    await tester.ensureVisible(resolve);
    await tester.tap(resolve);
    await drain(tester);
    expect(find.byType(BottomSheet), findsNothing);
    final dialog = find.byType(Dialog);
    expect(dialog, findsOneWidget);
    final surface = find
        .descendant(
          of: dialog,
          matching: find.byWidgetPredicate(
            (widget) => widget is Material && widget.type == MaterialType.card,
          ),
        )
        .first;
    final rect = tester.getRect(surface);
    expect(rect.center.dx, closeTo(600, 1));
    expect(rect.center.dy, closeTo(450, 1));
    for (final level in [
      AudioLevel.low,
      AudioLevel.high,
      AudioLevel.lossless,
      AudioLevel.hires,
      AudioLevel.master,
    ]) {
      expect(
        find.descendant(
          of: dialog,
          matching: find.text(WindowsMusicPreferences.qualityName(level)),
        ),
        findsOneWidget,
      );
    }
    final before = app.unified.value;
    final storedBefore = settings.get(WindowsMusicPreferences.key);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await drain(tester);
    expect(app.unified.value, same(before));
    expect(settings.get(WindowsMusicPreferences.key), storedBefore);
    expect(app.container.read(downloadProvider).tasks, [task]);
    expect(platform.qualities, isEmpty);
    expect(find.byType(IkLibraryWorkspace).hitTestable(), findsOneWidget);

    await tester.tap(resolve);
    await drain(tester);
    await tester.tap(
      find.descendant(
        of: dialog,
        matching: find.text(
          WindowsMusicPreferences.qualityName(AudioLevel.lossless),
        ),
      ),
    );
    await drain(tester);
    expect(dialog, findsNothing);
    final reloaded = WindowsMusicPreferences(VideoPreferences(settings))
      ..load();
    for (final platform in PlatformType.musicServices) {
      expect(
        app.unified.quality(platform, download: true),
        AudioLevel.lossless,
      );
      expect(reloaded.quality(platform, download: true), AudioLevel.lossless);
    }
    reloaded.dispose();
    final tasks = app.container.read(downloadProvider).tasks;
    expect(tasks.any((value) => value.id == task.id), isFalse);
    final retried = tasks.singleWhere(
      (value) => value.id == DownloadTask.buildId(song, AudioLevel.lossless),
    );
    expect(retried.song, song);
    expect(retried.quality, AudioLevel.lossless);
    expect(retried.failureKind, DownloadFailureKind.vip);
    expect(platform.qualities, isNotEmpty);
    expect(platform.qualities, everyElement(AudioLevel.lossless));
    expect(tester.takeException(), isNull);
  });

  testWidgets('U01/U03/U06 新工作区实际装配、七区、音质持久化与按需队列', (tester) async {
    final harness = await mount(tester, workspace: true);
    expect(find.byType(IkDesktopWorkspace), findsOneWidget);
    expect(find.byType(IkPlaybackBar), findsOneWidget);
    expect(find.text(IkStrings.nextUp), findsNothing);
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-4')));
    await drain(tester);
    for (final section in [
      'audio',
      'appearance',
      'lyrics',
      'sources',
      'downloads',
      'accounts',
      'backup',
    ]) {
      await tester.tap(find.byKey(ValueKey('ik-settings-$section')));
      await drain(tester);
      expect(tester.takeException(), isNull, reason: section);
    }
    await tester.tap(find.byKey(const ValueKey('ik-settings-audio')));
    await drain(tester);
    final select = find
        .descendant(
          of: find.byType(IkSettingsWorkspace),
          matching: find.byType(IkSelect<String>),
        )
        .first;
    await tester.ensureVisible(select);
    await tester.tap(select);
    await drain(tester);
    await tester.tap(
      find.text(WindowsMusicPreferences.qualityName(AudioLevel.lossless)).last,
    );
    await drain(tester);
    expect(harness.unified.quality(PlatformType.qq), AudioLevel.lossless);
    final reloaded = WindowsMusicPreferences(VideoPreferences(settings))
      ..load();
    expect(reloaded.quality(PlatformType.kugou), AudioLevel.lossless);
    reloaded.dispose();
    await tester.tap(find.byKey(const ValueKey('ik-bar-queue')));
    await drain(tester);
    expect(find.text(IkStrings.nextUp), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await drain(tester);
    expect(find.text(IkStrings.nextUp), findsNothing);
    expect(tester.takeException(), isNull);
    await captureIkUi(tester, 'settings');
  });

  testWidgets('E02 根底栏音效从备份切到播放与音效并保留设置状态', (tester) async {
    const filePicker = MethodChannel('miguelruivo.flutter.plugins.filepicker');
    final messenger = tester.binding.defaultBinaryMessenger;
    final backupBytes = Uint8List.fromList(
      utf8.encode('{"manifest":{"version":1,"appVersion":"preview-fixture"}}'),
    );
    var selections = 0;
    messenger.setMockMethodCallHandler(filePicker, (call) async {
      expect(call.method, 'custom');
      selections++;
      return [
        {
          'name': 'preview.json',
          'size': backupBytes.length,
          'bytes': backupBytes,
        },
      ];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(filePicker, null));
    await mount(tester, workspace: true, alignToDesign: true);
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-4')));
    await drain(tester);
    final workspace = find.byType(IkSettingsWorkspace);
    final settingsState = tester.state(workspace);
    final route = ModalRoute.of(tester.element(workspace));
    expect(route, isNotNull);
    final backupTab = find.byKey(const ValueKey('ik-settings-backup'));
    final backupContent = find.text(IkWorkspaceStrings.backupExportHint);
    final preview = find.text(IkWorkspaceStrings.backupPreview);
    final audioContent = find.byKey(const ValueKey('ik-spatial-emphasis'));
    final bottomAudio = find.descendant(
      of: find.byType(IkPlaybackBar),
      matching: find.byTooltip(IkWorkspaceStrings.audio),
    );
    expect(audioContent.hitTestable(), findsOneWidget);
    for (var attempt = 0; attempt < 2; attempt++) {
      await tester.tap(backupTab);
      await drain(tester);
      expect(backupContent.hitTestable(), findsOneWidget);
      expect(audioContent, findsNothing);
      if (attempt == 0) {
        final selectBackup = find.widgetWithText(
          OutlinedButton,
          IkWorkspaceStrings.selectBackup,
        );
        await tester.ensureVisible(selectBackup);
        await tester.tap(selectBackup);
        await drain(tester);
      }
      expect(preview, findsOneWidget);
      expect(selections, 1);
      expect(bottomAudio.hitTestable(), findsOneWidget);
      await tester.tap(bottomAudio);
      await drain(tester);
      expect(audioContent.hitTestable(), findsOneWidget);
      expect(backupContent, findsNothing);
      expect(preview, findsNothing);
      expect(tester.state(workspace), same(settingsState));
      expect(ModalRoute.of(tester.element(workspace)), same(route));
      expect(tester.takeException(), isNull);
    }
    await tester.tap(backupTab);
    await drain(tester);
    expect(preview, findsOneWidget);
    expect(selections, 1);
  });

  testWidgets('E03 旧设置普通重建保留当前备份区', (tester) async {
    await mount(tester, workspace: true);
    final settingsNav = find.byKey(const ValueKey('ik-workspace-nav-4'));
    await tester.tap(settingsNav);
    await drain(tester);
    final workspace = find.byType(IkSettingsWorkspace);
    final settingsState = tester.state(workspace);
    await tester.tap(find.byKey(const ValueKey('ik-settings-backup')));
    await drain(tester);
    final backupContent = find.text(IkWorkspaceStrings.backupExportHint);
    expect(backupContent.hitTestable(), findsOneWidget);
    final before = tester.widget<IkSettingsWorkspace>(workspace);
    await tester.tap(settingsNav);
    await drain(tester);
    expect(tester.widget<IkSettingsWorkspace>(workspace), isNot(same(before)));
    expect(tester.state(workspace), same(settingsState));
    expect(backupContent.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('K02/K04 曲库真实入口可打开歌单、本地音乐、历史与下载管理', (tester) async {
    await mount(tester);
    await selectTab(tester, IkStrings.library);
    for (final entry in <(String, Type)>[
      (IkStrings.playlists, PlatformPlaylistsPage),
      (VideoStrings.localMusic, LocalMusicPage),
      (IkStrings.history, HistoryPage),
    ]) {
      await tapText(tester, find.byType(IkLibraryPage), entry.$1);
      expect(find.byType(entry.$2), findsOneWidget, reason: entry.$1);
      expect(
        find.byType(VideoMiniPlayer).hitTestable(),
        findsOneWidget,
        reason: '${entry.$1}保留播放器',
      );
      await back(tester);
    }
    await tapText(
      tester,
      find.byType(IkLibraryPage),
      VideoStrings.downloadManagement,
    );
    expect(find.text(VideoStrings.downloadManagement), findsOneWidget);
    await back(tester);
    final router = GoRouter.of(tester.element(find.byType(IkShell)));
    unawaited(router.push<void>('/downloads'));
    await drain(tester);
    expect(find.byType(DownloadPage), findsOneWidget);
    expect(find.byType(VideoMiniPlayer).hitTestable(), findsOneWidget);
    await back(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('U02/U05 新搜索下拉、锚定歌曲菜单、详情和完整播放器共用底栏', (tester) async {
    final app = await mount(tester, workspace: true);
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-1')));
    await drain(tester);
    await tester.enterText(
      find.descendant(
        of: find.byType(IkSearchWorkspace),
        matching: find.byType(TextField),
      ),
      '验收搜索',
    );
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await drain(tester);
    final tile = find.ancestor(
      of: find.text('搜索歌曲qq'),
      matching: find.byType(IkSongTile),
    );
    await tester.tap(
      find.descendant(of: tile, matching: find.byTooltip(IkStrings.more)),
    );
    await drain(tester);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.byType(PopupMenuItem<String>), findsWidgets);
    await tester.tap(find.text(IkStrings.album));
    await drain(tester);
    expect(find.byType(AlbumPage), findsOneWidget);
    expect(find.byType(IkPlaybackBar).hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('播放与音效').hitTestable());
    await drain(tester);
    expect(find.byType(IkSettingsWorkspace).hitTestable(), findsOneWidget);
    expect(find.byType(BackButton).hitTestable(), findsOneWidget);
    await back(tester);
    expect(find.byType(AlbumPage).hitTestable(), findsOneWidget);
    await back(tester);
    await tester.tap(find.text('搜索歌曲qq').first);
    await drain(tester);
    expect(app.container.read(playerProvider).currentSong?.name, '搜索歌曲qq');
    expect(find.byType(WindowsPlayerPage), findsOneWidget);
    expect(find.byType(IkPlaybackBar).hitTestable(), findsOneWidget);
    expect(
      tester
          .widget<WindowsPlayerPage>(find.byType(WindowsPlayerPage))
          .onDesktopLyrics,
      isNull,
    );
    await captureIkUi(tester, 'player');
    await back(tester);
    expect(find.byType(IkSearchWorkspace).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('K01/K06 非桌面统一下载音质应用全部来源，隐藏无能力的背景字体', (tester) async {
    final app = await mount(tester);
    await selectTab(tester, VideoStrings.my);
    expect(find.text(WindowsMusicStrings.background), findsNothing);
    expect(find.text(WindowsMusicStrings.font), findsNothing);
    await tapText(
      tester,
      find.byType(WindowsMyPage),
      WindowsMusicStrings.downloadQuality,
    );
    await tester.tap(
      find.text(WindowsMusicPreferences.qualityName(AudioLevel.lossless)).last,
    );
    await drain(tester);
    for (final platform in PlatformType.musicServices) {
      expect(
        app.unified.quality(platform, download: true),
        AudioLevel.lossless,
      );
      expect(
        app.container.read(downloadQualityProvider)!(platform),
        AudioLevel.lossless,
      );
    }
    final reloaded = WindowsMusicPreferences(VideoPreferences(settings))
      ..load();
    for (final platform in PlatformType.musicServices) {
      expect(reloaded.quality(platform, download: true), AudioLevel.lossless);
    }
    reloaded.dispose();
    expect(tester.takeException(), isNull);
  });

  testWidgets('K08 当前我的页更改关闭动作立即更新标签，不依赖离开路由', (tester) async {
    final app = await mount(tester, desktopAppearance: true);
    await selectTab(tester, VideoStrings.my);
    expect(
      tester.widget<WindowsMyPage>(find.byType(WindowsMyPage)).closeAction,
      WindowsCloseAction.exit,
    );
    await tapText(
      tester,
      find.byType(WindowsMyPage),
      WindowsMusicStrings.closeWindow,
    );
    await tester.tap(find.text(WindowsMusicStrings.minimize).last);
    await drain(tester);

    expect(app.window!.action, WindowsCloseAction.minimize);
    expect(app.unified.closeAction, WindowsCloseAction.minimize);
    expect(find.text(WindowsMusicStrings.applied), findsOneWidget);
    expect(
      tester.widget<WindowsMyPage>(find.byType(WindowsMyPage)).closeAction,
      WindowsCloseAction.minimize,
    );
    expect(
      find.text(
        '${WindowsMusicStrings.minimize}\n${WindowsMusicStrings.minimizeHint}',
      ),
      findsOneWidget,
    );
    await tester.runAsync(
      () => app.appearance!.setCloseAction(WindowsCloseAction.exit),
    );
    await drain(tester);
    expect(
      tester.widget<WindowsMyPage>(find.byType(WindowsMyPage)).closeAction,
      WindowsCloseAction.exit,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('K08 当前我的页字体变更与失效回退立即更新显示名和错误', (tester) async {
    final app = await mount(tester, desktopAppearance: true);
    final appearance = app.appearance!;
    await selectTab(tester, VideoStrings.my);
    await tester.runAsync(() => appearance.selectSystemFont('Noto Sans SC'));
    await drain(tester);
    expect(
      tester.widget<WindowsMyPage>(find.byType(WindowsMyPage)).fontLabel,
      'Noto Sans SC',
    );

    app.window!.fonts = ['Microsoft YaHei UI'];
    await appearance.refreshFonts();
    await drain(tester);
    var page = tester.widget<WindowsMyPage>(find.byType(WindowsMyPage));
    expect(page.fontLabel, WindowsMusicStrings.defaultFont);
    expect(
      page.errors,
      contains(WindowsMusicStrings.failure(DesktopFailure.fileMissing)),
    );
    await tapText(tester, find.byType(WindowsMyPage), WindowsMusicStrings.font);
    expect(
      find.text(WindowsMusicStrings.failure(DesktopFailure.fileMissing)),
      findsWidgets,
    );
    await tester.tap(find.text(WindowsMusicStrings.cancel));
    await drain(tester);

    await tester.runAsync(appearance.resetFont);
    await drain(tester);
    page = tester.widget<WindowsMyPage>(find.byType(WindowsMyPage));
    expect(page.fontLabel, WindowsMusicStrings.defaultFont);
    expect(page.errors, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('K08 当前我的页背景和原生控制错误恢复实时呈现', (tester) async {
    final app = await mount(tester, desktopAppearance: true);
    final appearance = app.appearance!;
    await selectTab(tester, VideoStrings.my);
    await tester.runAsync(() async {
      final draft = await appearance.prepareBackground(
        File('assets/platform-icons/qq-music.jpg'),
      );
      await appearance.applyBackground(draft);
      await precacheImage(
        FileImage(appearance.backgroundFile!),
        tester.element(find.byType(WindowsBackground)),
      );
    });
    await drain(tester);
    expect(
      tester.widget<WindowsMyPage>(find.byType(WindowsMyPage)).backgroundLabel,
      WindowsMusicStrings.savedBackground,
    );
    await tester.runAsync(appearance.resetBackground);
    await drain(tester);
    expect(
      tester.widget<WindowsMyPage>(find.byType(WindowsMyPage)).backgroundLabel,
      WindowsMusicStrings.defaultBackground,
    );

    app.window!.available = false;
    await expectLater(
      appearance.setCloseAction(WindowsCloseAction.minimize),
      throwsA(isA<DesktopConfigurationException>()),
    );
    await drain(tester);
    var page = tester.widget<WindowsMyPage>(find.byType(WindowsMyPage));
    expect(page.nativeAvailable, isFalse);
    expect(
      page.errors,
      contains(WindowsMusicStrings.failure(DesktopFailure.nativeUnavailable)),
    );
    final closeTile = find.ancestor(
      of: find.text(WindowsMusicStrings.closeWindow),
      matching: find.byType(ListTile),
    );
    await tapText(
      tester,
      find.byType(WindowsMyPage),
      WindowsMusicStrings.closeWindow,
    );
    expect(tester.widget<ListTile>(closeTile).onTap, isNull);
    expect(find.byType(BottomSheet), findsNothing);
    app.window!.available = true;
    await tester.runAsync(appearance.initialize);
    await drain(tester);
    page = tester.widget<WindowsMyPage>(find.byType(WindowsMyPage));
    expect(page.nativeAvailable, isTrue);
    expect(page.errors, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('K02/K06 我的实际打开音效、悬浮歌词、统计、智能编辑器和备份', (tester) async {
    await mount(tester);
    await selectTab(tester, VideoStrings.my);
    for (final entry in <(String, Type)>[
      (IkStrings.audio, IkAudioPage),
      (IkStrings.floating, SettingsFloatingLyricsPage),
      (IkStrings.stats, ListeningStatsPage),
      (IkStrings.smart, SmartPlaylistsPage),
      (IkStrings.backup, BackupPage),
    ]) {
      await tapText(tester, find.byType(WindowsMyPage), entry.$1);
      expect(find.byType(entry.$2), findsOneWidget, reason: entry.$1);
      expect(
        find.byType(VideoMiniPlayer).hitTestable(),
        findsOneWidget,
        reason: entry.$1,
      );
      if (entry.$2 == SmartPlaylistsPage) {
        await tester.tap(find.byTooltip('新建规则'));
        await drain(tester);
        expect(find.byType(SmartPlaylistEditorPage), findsOneWidget);
        await back(tester);
      }
      await back(tester);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('K02/K03 搜索真实更多菜单进入专辑和歌手，播放后迷你播放器与队列可返回', (tester) async {
    final app = await mount(tester);
    await selectTab(tester, VideoStrings.search);
    await tester.enterText(
      find.descendant(
        of: find.byType(IkSearchPage),
        matching: find.byType(TextField),
      ),
      '验收搜索',
    );
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await drain(tester);
    expect(app.catalog.searches.map((call) => call.$1).toSet(), {
      PlatformType.qq,
      PlatformType.netease,
      PlatformType.kugou,
    });
    final tile = find.ancestor(
      of: find.text('搜索歌曲qq'),
      matching: find.byType(IkSongTile),
    );
    await tester.tap(
      find.descendant(of: tile, matching: find.byTooltip(IkStrings.more)),
    );
    await drain(tester);
    await tester.tap(find.text(IkStrings.album));
    await drain(tester);
    expect(find.byType(AlbumPage), findsOneWidget);
    expect(find.text('验收专辑'), findsWidgets);
    await back(tester);
    await tester.tap(
      find.descendant(of: tile, matching: find.byTooltip(IkStrings.more)),
    );
    await drain(tester);
    await tester.tap(find.text('${IkStrings.artist} · 验收歌手'));
    await drain(tester);
    expect(find.byType(ArtistPage), findsOneWidget);
    expect(find.text('验收歌手'), findsWidgets);
    await back(tester);
    await tester.tap(find.text('搜索歌曲qq').first);
    await drain(tester);
    expect(app.container.read(playerProvider).currentSong?.name, '搜索歌曲qq');
    expect(find.byType(WindowsPlayerPage), findsOneWidget);
    final songId = app.container.read(playerProvider).currentSong!.id;
    app.container.read(videoStreamInfoProvider.notifier).state = {
      'qq:$songId': VideoStreamInfo(
        platform: PlatformType.qq,
        songId: songId,
        requestedQuality: AudioLevel.lossless,
        actualFormat: 'flac',
        actualBitrate: 990000,
      ),
    };
    app.container.read(sourcePlaybackViewProvider.notifier).state =
        const SourcePlaybackView(message: '正在尝试备用源');
    await drain(tester);
    var playback = tester.widget<WindowsPlayerPage>(
      find.byType(WindowsPlayerPage),
    );
    expect(playback.sourceDetails?.format, isNull);
    expect(playback.sourceDetails?.bitrate, isNull);
    expect(playback.qualityLabel, isNot(contains('音质见上方')));
    expect(playback.qualityLabel, isNot(contains('FLAC')));
    app.container
        .read(sourcePlaybackViewProvider.notifier)
        .state = const SourcePlaybackView(
      message: '备用播放',
      sourceName: '实际备用',
      format: 'mp3',
      bitrate: 128000,
    );
    await drain(tester);
    playback = tester.widget<WindowsPlayerPage>(find.byType(WindowsPlayerPage));
    expect(playback.sourceDetails?.sourceName, '实际备用');
    expect(playback.sourceDetails?.format, 'mp3');
    expect(playback.sourceDetails?.bitrate, 128000);
    app.container.read(sourcePlaybackViewProvider.notifier).state =
        const SourcePlaybackView(message: '已暂停');
    await drain(tester);
    playback = tester.widget<WindowsPlayerPage>(find.byType(WindowsPlayerPage));
    expect(playback.sourceDetails?.format, isNull);
    expect(playback.sourceDetails?.bitrate, isNull);
    await back(tester);
    final mini = find.byType(VideoMiniPlayer).hitTestable();
    await tester.tap(find.descendant(of: mini, matching: find.text('搜索歌曲qq')));
    await drain(tester);
    expect(find.byType(WindowsPlayerPage), findsOneWidget);
    await back(tester);
    await tester.tap(
      find.descendant(
        of: mini,
        matching: find.byTooltip(VideoStrings.playQueue),
      ),
    );
    await drain(tester);
    expect(find.byType(QueuePage), findsOneWidget);
    await back(tester);
    expect(find.text('搜索歌曲qq'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('K02 非法详情返回首页后播放器仍可打开，不依赖旧Home State', (tester) async {
    final app = await mount(tester);
    await app.container.read(playerProvider.notifier).playPlaylist([
      _song(PlatformType.qq),
    ]);
    await drain(tester);
    final router = GoRouter.of(tester.element(find.byType(IkShell)));
    router.go('/album/not-a-platform/missing');
    await drain(tester);
    expect(find.text(IkStrings.pageMissing), findsOneWidget);
    await tester.tap(find.text(IkStrings.backHome));
    await drain(tester);
    expect(find.byType(IkShell), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(VideoMiniPlayer),
        matching: find.text('内容歌曲qq'),
      ),
    );
    await drain(tester);
    expect(find.byType(WindowsPlayerPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('K04 路由登录成功自动同步；换账号不展示旧收藏；退出清空来源', (tester) async {
    final app = await mount(tester);
    final router = GoRouter.of(tester.element(find.byType(IkShell)));
    unawaited(router.push<void>('/login/qq'));
    await drain(tester);
    expect(find.byType(LoginPage), findsOneWidget);
    app.auth.loginAs('account-a');
    await drain(tester);
    expect(find.byType(LoginPage), findsNothing);
    await selectTab(tester, IkStrings.library);
    expect(app.catalog.syncs, contains((PlatformType.qq, 'account-a')));
    expect(find.text('account-a的收藏'), findsOneWidget);
    app.auth.replaceUser('account-b');
    await drain(tester);
    expect(find.text('account-a的收藏'), findsNothing);
    expect(find.text('account-b的收藏'), findsOneWidget);
    app.auth.replaceUser(null);
    await drain(tester);
    expect(find.text('account-b的收藏'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('K02/K06 带路径冷启动分享先挂载首页，再交链接入口打开同一播放器', (tester) async {
    // Android 接受 mconnect scheme；现有解析器同样接受带 path 的歌曲链接。
    final link = Uri.parse(
      ShareLinks.songLink(_song(PlatformType.qq, name: '冷启动分享歌曲')),
    ).replace(path: '/play').toString();
    tester.binding.platformDispatcher.defaultRouteNameTestValue = link;
    final initial = Completer<String?>();
    const messages = MethodChannel('com.llfbandit.app_links/messages');
    const events = MethodChannel('com.llfbandit.app_links/events');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(messages, (call) async {
      return call.method == 'getInitialLink' ? initial.future : null;
    });
    messenger.setMockMethodCallHandler(events, (_) async => null);
    addTearDown(() {
      if (!initial.isCompleted) initial.complete(null);
      tester.binding.platformDispatcher.clearDefaultRouteNameTestValue();
      messenger.setMockMethodCallHandler(messages, null);
      messenger.setMockMethodCallHandler(events, null);
    });
    final app = await mount(tester);
    expect(find.byType(IkShell), findsOneWidget);
    expect(find.text(IkStrings.pageMissing), findsNothing);
    initial.complete(link);
    await drain(tester);
    expect(app.container.read(playerProvider).currentSong?.name, '冷启动分享歌曲');
    expect(find.byType(WindowsPlayerPage), findsOneWidget);
    await back(tester);
    expect(find.byType(IkShell), findsOneWidget);
    expect(find.text('冷启动分享歌曲'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  for (final dark in [false, true]) {
    for (final width in [320.0, 390.0, 720.0, 900.0, 1200.0, 1440.0]) {
      for (final scale in [1.0, 1.25, 1.5]) {
        testWidgets(
          'R09 新音乐库和搜索全量布局 ${dark ? '深' : '浅'} ${width.toInt()}/$scale',
          (tester) async {
            await tester.runAsync(
              () => settings.put('video.theme', dark ? 'dark' : 'light'),
            );
            final local = _localLibrary();
            final app = await mount(
              tester,
              workspace: true,
              alignToDesign: true,
              width: width,
              textScale: scale,
              hotTerms: const ['热门曲目一', '热门歌手二', '热门专辑三'],
              localNotifier: local,
              downloads: DownloadState(
                tasks: [
                  for (final status in [
                    DownloadStatus.downloading,
                    DownloadStatus.completed,
                    DownloadStatus.failed,
                  ])
                    DownloadTask(
                      id: 'revision-${status.name}',
                      song: _song(PlatformType.qq, name: '布局验收${status.name}'),
                      quality: AudioLevel.high,
                      status: status,
                      createdAt: DateTime(2026, 11, 22),
                      progress: .4,
                      error: status == DownloadStatus.failed ? '来源连接失败' : null,
                      failureKind: status == DownloadStatus.failed
                          ? DownloadFailureKind.network
                          : null,
                    ),
                ],
              ),
            );
            await tester.runAsync(
              () => app.container
                  .read(myPlaylistsProvider.notifier)
                  .create('布局验收歌单'),
            );
            await drain(tester);
            final suffix = '${dark ? 'dark' : 'light'}-${width.toInt()}-$scale';
            Future<void> check(String scene) async {
              expect(tester.takeException(), isNull, reason: '$scene $suffix');
              expect(
                find.byType(Dialog).evaluate().isEmpty
                    ? find.byType(IkPlaybackBar).hitTestable()
                    : find.byType(IkPlaybackBar),
                findsOneWidget,
                reason: '底栏保留；模态窗口关闭后恢复操作：$scene $suffix',
              );
              await captureIkUi(tester, 'revision-$scene-$suffix');
            }

            await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-1')));
            await drain(tester);
            await check('search-empty');
            expect(find.text('热门曲目一').hitTestable(), findsOneWidget);
            await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-2')));
            await drain(tester);
            for (final category in [
              'likes',
              'playlists',
              'local',
              'downloads',
              'smart',
            ]) {
              final tab = find.byKey(ValueKey('ik-library-category-$category'));
              await tester.ensureVisible(tab);
              await tester.pump();
              expect(tab.hitTestable(), findsOneWidget);
              await tester.tap(tab);
              await drain(tester);
              await check('library-$category');
              if (category == 'downloads') {
                for (final group in ['completed', 'failed']) {
                  final downloadTab = find.byKey(
                    ValueKey('ik-downloads-group-$group'),
                  );
                  await tester.ensureVisible(downloadTab);
                  await tester.tap(downloadTab);
                  await drain(tester);
                  await check('downloads-$group');
                }
              }
              if (category == 'playlists') {
                await tester.tap(find.byTooltip('歌单操作').hitTestable());
                await drain(tester);
                await tester.tap(find.text('导出歌单').hitTestable());
                await drain(tester);
                expect(find.byType(BottomSheet), findsNothing);
                await check('export');
                await tester.ensureVisible(find.text('二维码分享'));
                await tester.tap(find.text('二维码分享'));
                await drain(tester);
                expect(find.byType(BottomSheet), findsNothing);
                await check('qr');
                await tester.sendKeyEvent(LogicalKeyboardKey.escape);
                await drain(tester);
              }
              if (category == 'local') {
                for (final view in [
                  LocalLibraryView.albums,
                  LocalLibraryView.artists,
                  LocalLibraryView.folders,
                ]) {
                  local.setView(view);
                  await drain(tester);
                  final group = switch (view) {
                    LocalLibraryView.albums => find.byKey(
                      Key('album-group-${local.state.albumGroups.first.id}'),
                    ),
                    LocalLibraryView.artists => find.byKey(
                      Key('artist-group-${local.state.artistGroups.first.id}'),
                    ),
                    LocalLibraryView.folders => find.byKey(
                      Key('folder-group-${local.state.folderGroups.first.id}'),
                    ),
                    LocalLibraryView.songs => throw StateError('分组门不能使用歌曲视图'),
                  };
                  await tester.scrollUntilVisible(
                    group,
                    180,
                    scrollable: find
                        .descendant(
                          of: find.byType(LocalMusicPage),
                          matching: find.byType(Scrollable),
                        )
                        .first,
                  );
                  final groupHeader = find
                      .descendant(of: group, matching: find.byType(ListTile))
                      .first;
                  await Scrollable.ensureVisible(
                    tester.element(groupHeader),
                    alignment: .2,
                  );
                  await tester.pump();
                  expect(groupHeader.hitTestable(), findsOneWidget);
                  await tester.tap(groupHeader);
                  await drain(tester);
                  expect(
                    find.descendant(
                      of: group,
                      matching: find.byType(IkSongTableRow),
                    ),
                    findsWidgets,
                    reason: '${view.name}必须实际展开歌曲，不能以未命中点击代替场景',
                  );
                  await check('local-${view.name}');
                }
                local.setView(LocalLibraryView.songs);
                await drain(tester);
                final localScroll = tester.state<ScrollableState>(
                  find
                      .descendant(
                        of: find.byType(LocalMusicPage),
                        matching: find.byType(Scrollable),
                      )
                      .first,
                );
                localScroll.position.jumpTo(
                  localScroll.position.minScrollExtent,
                );
                await tester.pump();
                await tester.ensureVisible(
                  find.byKey(const Key('local-music-select-toggle')),
                );
                await tester.tap(
                  find.byKey(const Key('local-music-select-toggle')),
                );
                await drain(tester);
                await tester.ensureVisible(
                  find.byKey(const Key('local-music-select-all')),
                );
                await tester.tap(
                  find.byKey(const Key('local-music-select-all')),
                );
                await drain(tester);
                await check('local-selection');
                await tester.ensureVisible(
                  find.byKey(const Key('local-music-batch-add')),
                );
                await tester.tap(
                  find.byKey(const Key('local-music-batch-add')),
                );
                await drain(tester);
                expect(find.byType(BottomSheet), findsNothing);
                await check('local-batch-target');
                await tester.sendKeyEvent(LogicalKeyboardKey.escape);
                await drain(tester);
                local.setSelectionMode(false);
                await drain(tester);
              }
            }
          },
        );
      }
    }
  }

  for (final width in [320.0, 390.0, 720.0, 900.0, 1200.0, 1440.0]) {
    testWidgets('U11 工作区五页与播放栏真实装配 ${width.toInt()} / 150%', (tester) async {
      final app = await mount(
        tester,
        workspace: true,
        width: width,
        textScale: 1.5,
      );
      for (var index = 0; index < 5; index++) {
        await tester.tap(find.byKey(ValueKey('ik-workspace-nav-$index')));
        await drain(tester);
        expect(
          tester.takeException(),
          isNull,
          reason: 'page=$index,width=$width',
        );
        if (width == 1200) await captureIkUi(tester, 'page-$index');
      }
      await app.container
          .read(playerProvider.notifier)
          .playSong(_song(PlatformType.qq));
      await drain(tester);
      final router = GoRouter.of(
        tester.element(find.byType(IkDesktopWorkspace)),
      );
      unawaited(router.push<void>('/player'));
      await drain(tester);
      expect(find.byType(WindowsPlayerPage), findsOneWidget);
      final page = tester.widget<WindowsPlayerPage>(
        find.byType(WindowsPlayerPage),
      );
      expect(page.onDesktopLyrics, isNull, reason: 'Linux 原生歌词不可用');
      expect(tester.takeException(), isNull, reason: 'player width=$width');
      if (width == 320) await captureIkUi(tester, 'player-narrow');
    });
  }

  for (final dark in [false, true]) {
    for (final width in [320.0, 390.0, 720.0, 900.0, 1200.0, 1440.0]) {
      for (final scale in [1.0, 1.25, 1.5]) {
        testWidgets('A07 对齐版实际装配 ${dark ? '深' : '浅'} ${width.toInt()}/$scale', (
          tester,
        ) async {
          await tester.runAsync(
            () => settings.put('video.theme', dark ? 'dark' : 'light'),
          );
          final app = await mount(
            tester,
            workspace: true,
            alignToDesign: true,
            width: width,
            textScale: scale,
            downloads: DownloadState(
              tasks: [
                for (final status in [
                  DownloadStatus.downloading,
                  DownloadStatus.completed,
                  DownloadStatus.failed,
                ])
                  DownloadTask(
                    id: 'capture-${status.name}',
                    song: _song(PlatformType.qq, name: '验收${status.name}歌曲'),
                    quality: AudioLevel.high,
                    status: status,
                    createdAt: DateTime(2026, 11, 21),
                    progress: .42,
                    downloadedBytes: 4200000,
                    totalBytes: 10000000,
                    filePath: status == DownloadStatus.completed
                        ? 'D:/音乐/验收歌曲.mp3'
                        : null,
                    error: status == DownloadStatus.failed
                        ? '该来源连接失败，请稍后重试'
                        : null,
                    failureKind: status == DownloadStatus.failed
                        ? DownloadFailureKind.network
                        : null,
                  ),
              ],
            ),
          );
          final suffix = '${dark ? 'dark' : 'light'}-${width.toInt()}-$scale';
          Future<void> check(String page) async {
            expect(tester.takeException(), isNull, reason: '$page $suffix');
            if ((width == 1200 && scale == 1) ||
                (width == 390 && scale == 1.5)) {
              await captureIkUi(tester, 'aligned-$page-$suffix');
            }
          }

          await check('home');
          await tester.enterText(
            find.byKey(const ValueKey('ik-workspace-search')),
            '验收搜索',
          );
          await tester.testTextInput.receiveAction(TextInputAction.search);
          await drain(tester);
          await check('search');
          await tester.runAsync(
            () => app.container
                .read(likesProvider.notifier)
                .toggleLike(_song(PlatformType.qq)),
          );
          await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-2')));
          await drain(tester);
          await check('library');
          await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-3')));
          await drain(tester);
          await check('recent');
          await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-4')));
          await drain(tester);
          await check('audio');
          await tester.tap(
            find.byKey(const ValueKey('ik-settings-appearance')),
          );
          await drain(tester);
          await check('appearance');
          final router = GoRouter.of(
            tester.element(find.byType(IkDesktopWorkspace)),
          );
          unawaited(router.push<void>('/downloads'));
          await drain(tester);
          await check('downloads');
          for (final group in ['completed', 'failed']) {
            final tab = find.byKey(ValueKey('ik-downloads-group-$group'));
            await tester.ensureVisible(tab);
            await tester.pump();
            await tester.tap(tab);
            await drain(tester);
            await check('downloads-$group');
          }
          await back(tester);
          await app.container
              .read(playerProvider.notifier)
              .playSong(_song(PlatformType.qq));
          await drain(tester);
          app.container
              .read(sourcePlaybackViewProvider.notifier)
              .state = const SourcePlaybackView(
            message: '当前音源已返回音频',
            details: '主来源已连接\n备用来源未请求\n实际格式与码率由响应确认',
            sourceName: '验收来源',
            format: 'mp3',
            bitrate: 320000,
          );
          unawaited(router.push<void>('/player'));
          await drain(tester);
          await check('player');
          final expand = find.byKey(const ValueKey('ik-player-source-expand'));
          await tester.ensureVisible(expand);
          await tester.pump();
          await tester.tap(expand);
          await drain(tester);
          expect(
            find.byKey(const ValueKey('ik-inline-source-status')),
            findsOneWidget,
          );
          expect(find.byType(AlertDialog), findsNothing);
          await check('player-source');
        });
      }
    }
  }

  testWidgets('统一歌曲入口 Windows 搜索右键与更多同菜单，发现新歌与歌单沿用', (tester) async {
    PlatformUtils.setDebugOverride(AppPlatform.windows);
    final app = await mount(
      tester,
      width: 1440,
      desktopAppearance: true,
      workspace: true,
      alignToDesign: true,
      workspacePageRefinements: true,
      organizedPreview: true,
    );
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-1')));
    await drain(tester);
    await tester.enterText(
      find.byKey(const ValueKey('ik-workspace-search')),
      '统一列表',
    );
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await drain(tester);
    final row = find.ancestor(
      of: find.text('搜索歌曲qq'),
      matching: find.byType(IkSongTableRow),
    );
    expect(row, findsOneWidget);
    expect(find.text('#'), findsNothing);
    final title = tester.getRect(find.text('搜索歌曲qq'));
    final artist = tester.getRect(
      find.descendant(of: row, matching: find.text('验收歌手')),
    );
    expect(artist.left, greaterThan(title.right));
    await captureIkUi(tester, '统一搜索列表');
    await tester.tap(
      find.text('搜索歌曲qq'),
      buttons: kSecondaryMouseButton,
      kind: PointerDeviceKind.mouse,
    );
    await drain(tester);
    expect(app.container.read(playerProvider).currentSong, isNull);
    for (final label in [
      '下一首播放',
      '添加到歌单',
      IkStrings.album,
      '${IkStrings.artist} · 验收歌手',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    await captureIkUi(tester, '统一搜索右键菜单');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await drain(tester);
    await tester.tap(
      find.descendant(of: row, matching: find.byTooltip(IkStrings.more)),
    );
    await drain(tester);
    expect(find.text('下一首播放'), findsOneWidget);
    await tester.tap(find.text(IkStrings.album));
    await drain(tester);
    expect(find.byType(AlbumPage), findsOneWidget);
    expect(find.byType(IkSongTableRow), findsWidgets);
    await back(tester);
    final router = GoRouter.of(tester.element(find.byType(IkDesktopWorkspace)));
    unawaited(router.push<void>('/new-songs'));
    await drain(tester);
    final newSongRow = find.byType(IkSongTableRow).first;
    await tester.ensureVisible(newSongRow);
    await captureIkUi(tester, '统一发现新歌');
    await tester.tap(
      newSongRow,
      buttons: kSecondaryMouseButton,
      kind: PointerDeviceKind.mouse,
    );
    await drain(tester);
    expect(find.text('下一首播放'), findsOneWidget);
    expect(app.container.read(playerProvider).currentSong, isNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await drain(tester);
    await back(tester);
    unawaited(router.push<void>('/playlist/qq/fixture-list?name=统一歌单'));
    await drain(tester);
    expect(find.byType(PlaylistDetailPage), findsOneWidget);
    final page = tester.widget<PlaylistDetailPage>(
      find.byType(PlaylistDetailPage),
    );
    expect(page.desktopTable, isTrue);
    expect(
      IkSongTableScope.isEnabled(
        tester.element(find.byType(PlaylistDetailPage)),
      ),
      isTrue,
    );
    expect(find.text('#'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('新版手机装配共享歌曲入口单击选中双击留在原页', (tester) async {
    if (!ikAndroidPagePreview) return;
    PlatformUtils.setDebugOverride(AppPlatform.android);
    final player = _InteractionPlayer();
    final history = ioZone.run(
      () => HistoryNotifier(HistoryDao(db), db.songsDao),
    );
    final app = await mount(
      tester,
      width: 390,
      height: 844,
      mobileExperience: true,
      workspace: true,
      alignToDesign: true,
      pageInteractionRefinements: true,
      workspacePageRefinements: true,
      organizedPreview: true,
      mobileKeyboardLayout: true,
      playerNotifier: player,
      historyNotifier: history,
      localNotifier: _localLibrary(),
    );
    final router = GoRouter.of(tester.element(find.byType(IkMobileShell)));
    final covered = <String>[];
    Future<void> checkEntry(String label, {Finder? target}) async {
      final row = target ?? find.byType(IkMobileSongRow).first;
      await tester.ensureVisible(row);
      await drain(tester);
      final widget = tester.widget<IkMobileSongRow>(row);
      final title = find.descendant(
        of: row,
        matching: find.text(widget.song.name),
      );
      final before = player.queues.length;
      final location = router.routeInformationProvider.value.uri;
      await tester.tap(title);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(player.queues, hasLength(before), reason: label);
      await tester.tap(title);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(title);
      await drain(tester);
      expect(player.queues, hasLength(before + 1), reason: label);
      expect(player.queues.last.songs[player.queues.last.index], widget.song);
      expect(
        router.routeInformationProvider.value.uri,
        location,
        reason: label,
      );
      expect(mobileKey('ik-mobile-player-page'), findsNothing, reason: label);
      expect(tester.takeException(), isNull, reason: label);
      covered.add(label);
    }

    await mobileTap(tester, 'ik-mobile-nav-1');
    await tester.enterText(mobileKey('ik-mobile-search-field'), '交互回归');
    await tester.runAsync(
      () => ioZone.run(
        () => tester.testTextInput.receiveAction(TextInputAction.search),
      ),
    );
    await drain(tester);
    await checkEntry('搜索');

    final likedSong = _song(PlatformType.qq, name: '手机收藏交互曲目');
    final recentSong = _song(PlatformType.netease, name: '手机历史交互曲目');
    await tester.runAsync(
      () => ioZone.run(() async {
        await app.container.read(likesProvider.notifier).loadAllLikes();
        if (!app.container.read(likesProvider).songs.contains(likedSong)) {
          await app.container
              .read(likesProvider.notifier)
              .toggleLike(likedSong);
        }
        await history.loadAllHistory();
        await history.recordListen(recentSong);
      }),
    );
    await drain(tester);
    await mobileTap(tester, 'ik-mobile-nav-2');
    await checkEntry('音乐库收藏');
    expect(
      tester
          .widget<IkLibraryWorkspace>(find.byType(IkLibraryWorkspace))
          .playlistArtwork,
      isTrue,
    );
    await mobileReveal(
      tester,
      mobileKey('ik-library-category-playlists'),
      mobileKey('ik-mobile-library'),
    );
    await mobileTap(tester, 'ik-library-category-playlists');
    expect(
      tester
          .widget<PlatformPlaylistsPage>(find.byType(PlatformPlaylistsPage))
          .playlistArtwork,
      isTrue,
    );
    await mobileTap(tester, 'ik-mobile-recent-entry');
    await checkEntry('最近播放');
    await mobileBack(tester);
    await mobileReveal(
      tester,
      mobileKey('ik-library-category-local'),
      mobileKey('ik-mobile-library'),
    );
    await mobileTap(tester, 'ik-library-category-local');
    await checkEntry('本地音乐');

    for (final route in [
      ('新歌', '/new-songs'),
      ('专辑', '/album/qq/album-a'),
      ('歌手', '/artist/qq/artist-a'),
      ('榜单', '/toplist/qq/26'),
    ]) {
      unawaited(router.push<void>(route.$2));
      await drain(tester);
      await checkEntry(route.$1);
      router.pop();
      await drain(tester);
    }
    await mobileTap(tester, 'ik-mobile-nav-0');
    final radio = mobileKey('ik-discovery-radio-interaction-radio');
    await tester.ensureVisible(radio);
    await tester.tap(radio);
    await drain(tester);
    await checkEntry('电台节目');
    expect(covered, [
      '搜索',
      '音乐库收藏',
      '最近播放',
      '本地音乐',
      '新歌',
      '专辑',
      '歌手',
      '榜单',
      '电台节目',
    ]);
  });

  testWidgets('统一歌曲入口 下载保持真实提交反馈', (tester) async {
    PlatformUtils.setDebugOverride(AppPlatform.windows);
    final waiting = _song(PlatformType.qq, name: '搜索歌曲qq');
    final paused = _song(PlatformType.netease, name: '搜索歌曲netease');
    final app = await mount(
      tester,
      width: 1440,
      workspace: true,
      alignToDesign: true,
      workspacePageRefinements: true,
      organizedPreview: true,
      downloads: DownloadState(
        tasks: [
          for (final entry in [
            (song: waiting, status: DownloadStatus.waiting),
            (song: paused, status: DownloadStatus.paused),
          ])
            DownloadTask(
              id: DownloadTask.buildId(entry.song, AudioLevel.medium),
              song: entry.song,
              quality: AudioLevel.medium,
              status: entry.status,
              createdAt: DateTime(2026, 11, 27),
            ),
        ],
      ),
    );
    await tester.runAsync(
      () => app.unified.setQuality(AudioLevel.medium, download: true),
    );
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-1')));
    await drain(tester);
    await tester.enterText(
      find.byKey(const ValueKey('ik-workspace-search')),
      '下载反馈',
    );
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await drain(tester);
    for (final song in [waiting, paused]) {
      await tester.tap(
        find.byKey(ValueKey('ik-search-platform-${song.platform.name}')),
      );
      await drain(tester);
      final row = find.byWidgetPredicate(
        (widget) => widget is IkSongTableRow && widget.song == song,
      );
      await tester.ensureVisible(row);
      await tester.tap(
        row,
        buttons: kSecondaryMouseButton,
        kind: PointerDeviceKind.mouse,
      );
      await drain(tester);
      await tester.tap(find.text('下载'));
      await drain(tester);
      expect(find.text('已有 1 首'), findsOneWidget);
      expect(find.textContaining('已开始下载'), findsNothing);
      final tasks = app.container.read(downloadProvider).tasks;
      expect(tasks, hasLength(2));
      expect(tasks[0].status, DownloadStatus.waiting);
      expect(tasks[1].status, DownloadStatus.paused);
      expect(app.container.read(playerProvider).currentSong, isNull);
      ScaffoldMessenger.of(tester.element(row)).clearSnackBars();
      await drain(tester);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('统一歌曲入口 本地文件仍可通过菜单取消本地收藏', (tester) async {
    PlatformUtils.setDebugOverride(AppPlatform.windows);
    final app = await mount(
      tester,
      workspace: true,
      alignToDesign: true,
      workspacePageRefinements: true,
      organizedPreview: true,
    );
    const song = Song(
      id: 'fixture-local-unified',
      platform: PlatformType.local,
      name: '本地收藏保留门',
      artists: [Artist(id: 'fixture-local-artist', name: '本地歌手')],
    );
    final likes = app.container.read(likesProvider.notifier);
    expect(await tester.runAsync(() => likes.toggleLike(song)), isTrue);
    await drain(tester);
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-2')));
    await drain(tester);
    final row = find.byWidgetPredicate(
      (widget) => widget is IkSongTableRow && widget.song == song,
    );
    await tester.ensureVisible(row);
    await tester.tap(
      row,
      buttons: kSecondaryMouseButton,
      kind: PointerDeviceKind.mouse,
    );
    await drain(tester);
    expect(find.text(IkStrings.removeLocal), findsOneWidget);
    await tester.tap(find.text(IkStrings.removeLocal));
    await drain(tester);
    expect(app.container.read(likesProvider).songs.contains(song), isFalse);
    expect(app.container.read(playerProvider).currentSong, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('统一歌曲入口 最近播放共享完整菜单并保留移除历史', (tester) async {
    PlatformUtils.setDebugOverride(AppPlatform.windows);
    final history = ioZone.run(
      () => HistoryNotifier(HistoryDao(db), db.songsDao),
    );
    final app = await mount(
      tester,
      workspace: true,
      alignToDesign: true,
      workspacePageRefinements: true,
      organizedPreview: true,
      historyNotifier: history,
    );
    final song = _song(PlatformType.qq, name: '统一历史菜单门');
    await tester.runAsync(
      () => ioZone.run(() async {
        await history.loadAllHistory();
        await history.recordListen(song);
      }),
    );
    await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-3')));
    await drain(tester);
    final row = find.byWidgetPredicate(
      (widget) => widget is IkSongTableRow && widget.song.id == song.id,
    );
    expect(row, findsOneWidget);
    expect(tester.widget<IkSongTableRow>(row).detail, isNull);
    await tester.tap(
      row,
      buttons: kSecondaryMouseButton,
      kind: PointerDeviceKind.mouse,
    );
    await drain(tester);
    for (final label in [
      IkStrings.album,
      IkRecentStrings.remove,
      '下一首播放',
      '添加到歌单',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    await tester.tap(find.text(IkRecentStrings.remove));
    await drain(tester);
    expect(row, findsNothing);
    expect(app.container.read(playerProvider).currentSong, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('U05 切歌装载中禁止拖动进度，装载完成后恢复', (tester) async {
    final audio = _LoadingAudio();
    final app = await mount(tester, workspace: true, audioController: audio);
    addTearDown(() {
      if (!audio.ready.isCompleted) audio.ready.complete();
    });
    final play = app.container
        .read(playerProvider.notifier)
        .playSong(_song(PlatformType.qq));
    await drain(tester);
    expect(app.container.read(playerProvider).isTransitioning, isTrue);
    final seek = find.byKey(const ValueKey('ik-bar-seek'));
    expect(tester.widget<Slider>(seek).onChanged, isNull);
    audio.ready.complete();
    await play;
    await drain(tester);
    expect(app.container.read(playerProvider).isTransitioning, isFalse);
    expect(tester.widget<Slider>(seek).onChanged, isNotNull);
    await tester.pump(const Duration(seconds: 3));
    await drain(tester);
  });

  testWidgets('K08 320宽度实际应用四导航和工具页不溢出', (tester) async {
    await mount(tester, width: 320);
    for (final label in IkShell.labels) {
      await selectTab(tester, label);
      expect(tester.takeException(), isNull, reason: label);
    }
    await tapText(tester, find.byType(WindowsMyPage), IkStrings.audio);
    expect(find.byType(IkAudioPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

Future<void> drain(WidgetTester tester) async {
  // SQLite/Hive 使用真实 IO；runAsync 让它们完成，再推进路由动画。
  // 数据页可能在动画结束后才挂载并开始 IO，交替推进两者；不对永久进度动画 settle。
  for (var turn = 0; turn < 3; turn++) {
    await tester.pump(const Duration(milliseconds: 400));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
  }
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

Future<void> captureIkUi(WidgetTester tester, String name) async {
  final directory = Platform.environment['IK_CAPTURE_UI_DIR'];
  if (directory == null) return;
  if (name.contains('source-menu-')) {
    final title = find.widgetWithText(AppBar, '音源管理');
    if (title.evaluate().isNotEmpty) {
      final text = find.descendant(of: title, matching: find.text('音源管理'));
      final element = tester.element(text);
      final paragraph = tester.renderObject<RenderParagraph>(text);
      final style = DefaultTextStyle.of(element).style;
      debugPrint(
        'IK_CAPTURE_FONT $name text=${tester.widget<Text>(text).style?.fontFamily} '
        'default=${style.fontFamily} fallback=${style.fontFamilyFallback} '
        'paragraph=${paragraph.text.style?.fontFamily}',
      );
    }
  }
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('ik-ui-capture')),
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
    if (Platform.environment.containsKey('IK_CAPTURE_UI_FONT') &&
        Directory(directory).existsSync()) {
      replaceCaptureDefaultFont(boundary);
      debugPrint(
        'IK_CAPTURE_DEFAULT_FONT $name：仅截图将 '
        '${defaultFontSpans.length} 处未指定字体替换为微软雅黑，'
        '保留原文本、字号和控件；常规断言不使用此替代。',
      );
    }
    debugDisableShadows = false;
    repaintPhysicalShapes(boundary);
    await tester.pump();
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final folder = Directory(directory);
        await folder.create(recursive: true);
        await File('${folder.path}/ik-flutter-$name.png')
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

Song _song(PlatformType platform, {String? name}) => Song(
  id: 'fixture-${platform.name}',
  platform: platform,
  name: name ?? '内容歌曲${platform.name}',
  artists: const [Artist(id: 'artist-a', name: '验收歌手')],
  album: const Album(id: 'album-a', name: '验收专辑'),
  albumId: 'album-a',
  duration: const Duration(seconds: 200),
);

LocalMusicNotifier _localLibrary() => LocalMusicNotifier(
  trackStore: MemoryLocalTrackStore(const [
    LocalTrackEntry(
      path: '/受控曲库/专辑甲/本地歌曲甲.mp3',
      mtime: 1,
      size: 1000,
      title: '本地歌曲甲',
      artistName: '本地歌手甲',
      albumName: '本地专辑甲',
      durationMs: 180000,
    ),
    LocalTrackEntry(
      path: '/受控曲库/专辑乙/本地歌曲乙.mp3',
      mtime: 1,
      size: 2000,
      title: '本地歌曲乙',
      artistName: '本地歌手乙',
      albumName: '本地专辑乙',
      durationMs: 240000,
    ),
  ]),
  lyricsStore: MemoryLocalLyricsStore(),
  rootStore: MemoryLocalScanRootStore(),
  onlineSnapshot: MemoryOnlineLibrarySnapshot(),
  ratingsStore: MemoryTrackRatingsStore(),
);

class _Content extends FakeContentPlatform {
  _Content(PlatformType platform)
    : super(
        type: platform,
        toplists: const [Toplist(id: '26', name: '验收热歌榜', songCount: 1)],
        rankedSongs: {
          '26': [RankedSong(song: _song(platform), rank: 1)],
        },
        album: const Album(
          id: 'album-a',
          name: '验收专辑',
          artistId: 'artist-a',
          artistName: '验收歌手',
        ),
        albumSongs: [_song(platform)],
        artist: const Artist(id: 'artist-a', name: '验收歌手'),
        artistTopSongs: [_song(platform)],
        newSongs: [_song(platform)],
      );
  @override
  bool get supportsDailyRecommendations => true;
  @override
  Future<List<Song>> getDailyRecommendations() async => [_song(type)];
  @override
  Future<String?> getLyrics(String songId) async =>
      '[00:00.00]验收歌词\n[00:10.00]下一句';
}

class _VipContent extends _Content {
  _VipContent() : super(PlatformType.qq);
  final qualities = <AudioLevel>[];
  @override
  Future<String> getSongUrl(
    String songId, {
    AudioLevel quality = AudioLevel.low,
  }) {
    qualities.add(quality);
    throw NoVipMembershipException('QQ音乐');
  }
}

class _IoDownloadDirectoryService extends DownloadDirectoryService {
  _IoDownloadDirectoryService(this.ioZone, Directory directory)
    : super(
        store: MemoryDownloadDirectoryStore(),
        defaultRootProvider: () async =>
            Directory('${directory.path}/vip-download'),
      );
  final Zone ioZone;
  @override
  Future<DownloadDestination> resolveDownloadDestination(
    PlatformType platformType,
    AudioLevel quality, {
    bool create = true,
  }) => ioZone.run(
    () =>
        super.resolveDownloadDestination(platformType, quality, create: create),
  );
}

// 保留真实文件格式和原仓库逻辑；IO 操作完整进入真实 Zone，避免 flush
// 的 Future 被测试 FakeAsync 持住，留下尚未完成的零字节 .tmp 文件。
class _IoPlaylistsRepository extends MyPlaylistsRepository {
  const _IoPlaylistsRepository(this.ioZone, Directory directory)
    : super(storageDirectory: directory);
  final Zone ioZone;

  @override
  Future<List<Playlist>> getPlaylists() => ioZone.run(super.getPlaylists);
  @override
  Future<Playlist> createPlaylist(String name) =>
      ioZone.run(() => super.createPlaylist(name));
  @override
  Future<List<Song>> getSongs(String id) =>
      ioZone.run(() => super.getSongs(id));
  @override
  Future<String?> exportPlaylistLink(String id) =>
      ioZone.run(() => super.exportPlaylistLink(id));
  @override
  Future<bool> addSong(String id, Song song) =>
      ioZone.run(() => super.addSong(id, song));
}

class _DeferredSourceSettings extends IkManagedSourceSettings {
  _DeferredSourceSettings(super.preferences, this.ioZone, this.gate);
  final Zone ioZone;
  final Future<void> gate;
  int saveCalls = 0;

  @override
  Future<void> save(SourceCollection next) async {
    saveCalls++;
    await gate;
    await ioZone.run(() async {
      await super.save(next);
      await preferences.box.flush();
    });
  }
}

class _MobileRetrySourceSettings extends IkManagedSourceSettings {
  _MobileRetrySourceSettings(super.preferences, this.ioZone);
  final Zone ioZone;
  int saveCalls = 0;

  @override
  Future<void> save(SourceCollection next) async {
    saveCalls++;
    if (saveCalls == 1) throw StateError('手机保存失败边界夹具');
    await ioZone.run(() async {
      await super.save(next);
      await preferences.box.flush();
    });
  }
}

class _IoVideoPreferences extends VideoPreferences {
  _IoVideoPreferences(super.box, this.ioZone);
  final Zone ioZone;

  @override
  Future<void> setCustomSource(CustomSourceConfig config) =>
      ioZone.run(() async {
        await super.setCustomSource(config);
        await box.flush();
      });

  @override
  Future<void> deleteCustomSource() => ioZone.run(() async {
    await super.deleteCustomSource();
    await box.flush();
  });
}

class _Catalog extends ExpandedVideoCatalog {
  _Catalog({this.hotTerms = const [], this.hotFailure = false});
  List<String> hotTerms;
  bool hotFailure;
  final searches = <(PlatformType, String, int)>[];
  final syncs = <(PlatformType, String)>[];
  VideoLibrary? syncResult;
  @override
  Future<List<String>> hotSearch() async {
    if (hotFailure) {
      throw const VideoFailure(VideoFailureKind.network, '热搜暂时连接失败');
    }
    return hotTerms;
  }

  @override
  Future<VideoPage> search(
    PlatformType platform,
    String query, {
    int page = 1,
    int limit = 30,
  }) async {
    searches.add((platform, query, page));
    return VideoPage(
      songs: [_song(platform, name: '搜索歌曲${platform.name}')],
      page: page,
      hasMore: false,
      total: 1,
    );
  }

  @override
  Future<VideoLibrary> syncLikes(
    PlatformType platform, {
    required String userId,
    void Function(VideoLibrary)? onProgress,
  }) async {
    syncs.add((platform, userId));
    if (syncResult != null) return syncResult!;
    return VideoLibrary(
      songs: [_song(platform, name: '$userId的收藏')],
      total: 1,
      complete: true,
    );
  }
}

class _Auth extends AuthNotifier {
  final _qr = StreamController<QrLoginStatus>.broadcast();
  String _loginId = 'account-a';
  @override
  Future<void> init() async {}
  @override
  Future<QrLoginResult> getQrCodeWithVariant(
    PlatformType platform, {
    String? authVariant,
  }) async =>
      const QrLoginResult(key: 'fixture', qrUrl: 'https://example.test/login');
  @override
  Stream<QrLoginStatus> pollQrStatus(
    PlatformType platform,
    String key, {
    String? authVariant,
  }) => _qr.stream;
  @override
  Future<User?> onQrLoginSuccess(PlatformType platform) async {
    replaceUser(_loginId);
    return state.userFor(platform);
  }

  void loginAs(String id) {
    _loginId = id;
    _qr.add(QrLoginStatus.success);
  }

  void replaceUser(String? id, {PlatformType platform = PlatformType.qq}) {
    state = state.copyWith(
      loggedUsers: {
        platform: id == null
            ? null
            : User(id: id, nickname: id, platform: platform),
      },
    );
  }

  @override
  void dispose() {
    unawaited(_qr.close());
    super.dispose();
  }
}

class _Harness {
  const _Harness(
    this.container,
    this.auth,
    this.catalog,
    this.unified, {
    this.appearance,
    this.window,
  });
  final ProviderContainer container;
  final _Auth auth;
  final _Catalog catalog;
  final WindowsMusicPreferences unified;
  final WindowsAppearance? appearance;
  final _Window? window;
}

class _Window extends WindowsWindowController {
  WindowsCloseAction action = WindowsCloseAction.minimize;
  bool available = true;
  List<String> fonts = ['Microsoft YaHei UI', 'Noto Sans SC'];

  @override
  Future<void> setCloseAction(WindowsCloseAction value) async {
    if (!available) {
      throw const DesktopConfigurationException(
        DesktopFailure.nativeUnavailable,
      );
    }
    action = value;
  }

  @override
  Future<List<String>> listFonts() async => fonts;
}

class _LoadingAudio extends IdleAudioController {
  final ready = Completer<void>();
  @override
  Future<void> setUrl(String url) => ready.future;
}

class _NoticePlayer extends PlayerNotifier {
  _NoticePlayer()
    : super(
        audioController: IdleAudioController(),
        audioControllerFactory: IdleAudioController.new,
        keepAliveController: const NoopPlaybackKeepAliveController(),
        notificationController: const NoopPlaybackNotificationController(),
        stuckWatchdogInterval: Duration.zero,
        playbackHealthCheckInterval: Duration.zero,
        playbackMemorySaveInterval: Duration.zero,
      );
  final requested = <Song>[];
  void showTrack(Song song) =>
      state = PlayerState(currentSong: song, duration: song.duration);
  void setNotice(String message) =>
      state = state.copyWith(error: () => message);
  @override
  Future<void> playSong(Song song) {
    requested.add(song);
    return super.playSong(song);
  }
}

class _UnusedSourceEngine extends Fake implements LxSourceEngine {}

class _MobilePlayer extends _NoticePlayer {
  void showQueue(List<Song> songs) => state = PlayerState(
    currentSong: songs.first,
    duration: songs.first.duration,
    position: const Duration(seconds: 45),
    playlist: songs,
    currentIndex: 0,
  );
}

class _InteractionPlayer extends _NoticePlayer {
  final queues = <({List<Song> songs, int index})>[];

  @override
  Future<void> playPlaylist(List<Song> songs, {int startIndex = 0}) async {
    queues.add((songs: songs, index: startIndex));
  }
}

class _MobilePublicRecommendations extends Fake
    implements IkPublicRecommendations {
  @override
  Future<List<IkRadioStation>> recommendedRadioCatalog() async => const [
    (id: 'interaction-radio', name: '交互验收电台', category: '音乐', cover: null),
  ];

  @override
  Future<List<Song>> recentRadioPrograms(IkRadioStation station) async => [
    _song(PlatformType.netease, name: '交互验收电台节目'),
  ];

  @override
  Future<IkPlaylistCatalogBatch> playlists(
    PlatformType platform, {
    int offset = 0,
  }) async => IkPlaylistCatalogBatch(
    platform: platform,
    playlists: [
      for (var index = 1; index <= 4; index++)
        Playlist(
          id: 'mobile-catalog-$index',
          name: '手机确定性歌单 $index',
          platform: platform,
          songCount: 12,
          creatorName: '手机验收作者',
        ),
    ],
    source: '手机离线目录夹具',
    rawCount: 4,
    endKnown: true,
  );
}
