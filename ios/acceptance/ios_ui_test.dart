import 'dart:convert';
import 'dart:io';
import 'dart:async';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart' hide RepeatMode;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/library/presentation/providers/likes_provider.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/features/player/presentation/providers/lyrics_provider.dart';
import 'package:mconnect/features/player/presentation/providers/lyrics_offset_provider.dart';
import 'package:mconnect/l10n/app_localizations.dart';
import 'package:mconnect/l10n/ik_lyrics_style_strings.dart';
import 'package:mconnect/l10n/ik_workspace_strings.dart';
import 'package:mconnect/l10n/ik_source_catalog_strings.dart';
import 'package:mconnect/l10n/ik_source_workspace_strings.dart';
import 'package:mconnect/l10n/windows_music_strings.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/video_app/built_in/catalog.dart';
import 'package:mconnect/video_app/built_in/catalog_coordinator.dart';
import 'package:mconnect/video_app/built_in/catalog_panel.dart';
import 'package:mconnect/video_app/built_in/fixed_importer.dart';
import 'package:mconnect/video_app/built_in/managed_settings.dart';
import 'package:mconnect/video_app/ik/ik_controls.dart';
import 'package:mconnect/video_app/ik/ik_settings_workspace.dart';
import 'package:mconnect/video_app/ik/ik_player_lyrics_style.dart';
import 'package:mconnect/video_app/ik/ik_playback_clock.dart';
import 'package:mconnect/video_app/ik/ik_lyrics_style_panel.dart';
import 'package:mconnect/video_app/ik/ik_theme.dart';
import 'package:mconnect/video_app/ik/ik_workspace_navigation.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_lyric_fonts.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_scope.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_playback.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_shell.dart';
import 'package:mconnect/video_app/ios/ios_ui_capabilities.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/multi_source/multi_source_player.dart';
import 'package:mconnect/video_app/multi_source/source_collection.dart';
import 'package:mconnect/video_app/ui/source_manager_page.dart';
import 'package:mconnect/video_app/video_preferences.dart';
import 'package:mconnect/video_app/windows/windows_appearance.dart';
import 'package:mconnect/video_app/windows/windows_music_preferences.dart';
import 'package:path/path.dart' as p;
// 正式门仅替换原生目录边界，避免向验收机的应用数据目录写入。
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

// 正式 iOS 外观门：使用真实组件、文件校验和 Hive 持久化；文件选择器由系统边界返回。
// 原生文件授权、实际字体观感和真机安全区由 app_host 与真机门另行覆盖。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pickerChannel = MethodChannel('miguelruivo.flutter.plugins.filepicker');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  late Box box;
  late VideoPreferences preferences;
  late WindowsMusicPreferences unified;
  late WindowsAppearance appearance;
  late PathProviderPlatform previousPaths;
  List<Map<String, Object?>>? selection;
  var pickerCalls = 0;

  setUp(() async {
    // ignore: invalid_use_of_visible_for_testing_member
    PlatformUtils.setDebugOverride(AppPlatform.ios);
    root = await Directory.systemTemp.createTemp('lukmusic-ios-ui-');
    Hive.init(root.path);
    box = await Hive.openBox('settings');
    preferences = VideoPreferences(box);
    unified = WindowsMusicPreferences(preferences)..load();
    appearance = WindowsAppearance(
      preferences: unified,
      directory: Directory(p.join(root.path, 'appearance')),
      useBundledPingFang: true,
    );
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    selection = null;
    pickerCalls = 0;
    messenger.setMockMethodCallHandler(pickerChannel, (call) async {
      pickerCalls++;
      return selection;
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(pickerChannel, null);
    PathProviderPlatform.instance = previousPaths;
    appearance.dispose();
    unified.dispose();
    await box.close();
    // ignore: invalid_use_of_visible_for_testing_member
    PlatformUtils.setDebugOverride(null);
    final temporaryRoot = await Directory.systemTemp.resolveSymbolicLinks();
    final target = await root.resolveSymbolicLinks();
    if (!p.isWithin(temporaryRoot, target) ||
        !p.basename(target).startsWith('lukmusic-ios-ui-')) {
      throw StateError('拒绝清理验收目录之外的路径');
    }
    await Directory(target).delete(recursive: true);
  });

  Future<void> showAppearance(
    WidgetTester tester, {
    double textScale = 1,
  }) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: ThemeData(platform: TargetPlatform.iOS),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: Scaffold(
            body: IkMobileScope.configured(
              onRecent: () {},
              compactDetails: true,
              refinedPages: true,
              child: IkSettingsWorkspace.mobile(
                preferences: preferences,
                appearance: appearance,
                unified: unified,
                initialSection: 'appearance',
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
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(finder);
      await tester.pump();
      for (var attempt = 0; attempt < 200; attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
        if (find.text(IkWorkspaceStrings.busy).evaluate().isEmpty) return;
      }
      throw StateError('外观操作未完成');
    });
    await tester.pumpAndSettle();
  }

  test('iOS 字体只列随包 PingFang 和已导入字体，缺省字体可恢复', () async {
    final fonts = IkMobileLyricFonts(box);
    expect(fonts.labels, {
      IkMobileLyricFonts.pingFangFamily: IkLyricsStyleStrings.pingFang,
    });
    expect(fonts.appFamily, IkMobileLyricFonts.pingFangFamily);
    await box.put(ikMobileAppFontPreference, IkLyricsStyleStrings.sansChinese);
    expect(fonts.appFamily, IkMobileLyricFonts.pingFangFamily);
    expect(fonts.manages(IkLyricsStyleStrings.sansChinese), isFalse);
  });

  test('iOS 开关不改变 Android 与 Windows 原有字体资源集合', () {
    for (final platform in [AppPlatform.android, AppPlatform.windows]) {
      // ignore: invalid_use_of_visible_for_testing_member
      PlatformUtils.setDebugOverride(platform);
      expect(ikIosUiEnabled, isFalse);
      final fonts = IkMobileLyricFonts(box);
      expect(fonts.labels.keys, containsAll(IkMobileLyricFonts.bundled.keys));
      expect(
        fonts.resolveFamily(IkLyricsStyleStrings.sansChinese),
        IkLyricsStyleStrings.sansChinese,
      );
    }
  });

  testWidgets('iPhone 导航贴近屏幕底部并覆盖背景，Android 原间距保留', (tester) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final boundaryKey = GlobalKey();
    for (final platform in [AppPlatform.ios, AppPlatform.android]) {
      // ignore: invalid_use_of_visible_for_testing_member
      PlatformUtils.setDebugOverride(platform);
      for (final brightness in Brightness.values) {
        final theme = IkTheme.from(
          ThemeData(
            brightness: brightness,
            platform: platform == AppPlatform.ios
                ? TargetPlatform.iOS
                : TargetPlatform.android,
          ),
        );
        for (final inset
            in platform == AppPlatform.ios ? [0.0, 34.0] : [34.0]) {
          final scenario = '${platform.name}/${brightness.name}/$inset';
          var selected = -1;
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  padding: EdgeInsets.only(bottom: inset),
                  viewPadding: EdgeInsets.only(bottom: inset),
                ),
                child: child!,
              ),
              home: RepaintBoundary(
                key: boundaryKey,
                child: IkMobileShell(
                  index: 0,
                  onSelect: (index) => selected = index,
                  onBack: () {},
                  onSettings: () {},
                  onAccount: () {},
                  pages: const [
                    SizedBox(),
                    SizedBox(),
                    SizedBox(),
                    SizedBox(),
                    SizedBox(),
                  ],
                  miniPlayer: const SizedBox.shrink(),
                  showRouteBody: false,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          for (var index = 0; index < 3; index++) {
            final button = find.byKey(ValueKey('ik-mobile-nav-$index'));
            final bottom = platform == AppPlatform.ios
                ? inset.clamp(0.0, 16.0)
                : inset;
            expect(
              tester.getRect(button).bottom,
              852 - bottom,
              reason: scenario,
            );
            await tester.tap(button);
            expect(selected, index, reason: scenario);
          }
          await tester.pumpAndSettle();
          final bottomColor = await tester.runAsync(() async {
            final boundary =
                boundaryKey.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final image = await boundary.toImage(pixelRatio: 1);
            try {
              final pixels = (await image.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              ))!;
              final offset = ((image.height - 2) * image.width + 2) * 4;
              return Color.fromARGB(
                pixels.getUint8(offset + 3),
                pixels.getUint8(offset),
                pixels.getUint8(offset + 1),
                pixels.getUint8(offset + 2),
              );
            } finally {
              image.dispose();
            }
          });
          expect(
            bottomColor,
            platform == AppPlatform.ios
                ? theme.colorScheme.surface
                : theme.scaffoldBackgroundColor,
            reason: scenario,
          );
          expect(tester.takeException(), isNull, reason: scenario);
        }
      }
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('字体与背景入口可点，取消系统选择不写偏好', (tester) async {
    await showAppearance(tester);
    final fontPicker = tester.widget<IkSelect<String>>(
      find.byKey(const ValueKey('ik-mobile-app-font')),
    );
    expect(fontPicker.enabled, isTrue);
    expect(fontPicker.items.keys, ['', IkMobileLyricFonts.pingFangFamily]);
    final before = Map<dynamic, dynamic>.from(box.toMap());
    await tap(
      tester,
      find.widgetWithText(OutlinedButton, IkLyricsStyleStrings.importFont),
    );
    await tap(
      tester,
      find.widgetWithText(OutlinedButton, WindowsMusicStrings.chooseImage),
    );
    expect(pickerCalls, 2);
    expect(box.toMap(), before);
    expect(appearance.backgroundFile, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('字体选择先预览，取消不应用，确认后使用同一持久化键', (tester) async {
    await showAppearance(tester);
    await tap(tester, find.byKey(const ValueKey('ik-mobile-app-font')));
    await tap(
      tester,
      find.widgetWithText(MenuItemButton, IkLyricsStyleStrings.systemFont),
    );
    expect(box.containsKey(ikMobileAppFontPreference), isFalse);
    final sample = tester.widget<Text>(
      find.text(IkWorkspaceStrings.fontSample),
    );
    expect(sample.style?.fontFamily, '');
    await tap(
      tester,
      find.widgetWithText(TextButton, WindowsMusicStrings.cancel),
    );
    expect(box.containsKey(ikMobileAppFontPreference), isFalse);
    await tap(tester, find.byKey(const ValueKey('ik-mobile-app-font')));
    await tap(
      tester,
      find.widgetWithText(MenuItemButton, IkLyricsStyleStrings.systemFont),
    );
    await tap(
      tester,
      find.widgetWithText(OutlinedButton, WindowsMusicStrings.apply),
    );
    expect(box.get(ikMobileAppFontPreference), '');
    expect(IkMobileLyricFonts(box).appFamily, '');
  });

  testWidgets('不支持的字体显示具体原因且不保存', (tester) async {
    await showAppearance(tester);
    selection = [
      {'name': 'font.ttc', 'size': 4, 'path': p.join(root.path, 'font.ttc')},
    ];
    await tap(
      tester,
      find.widgetWithText(OutlinedButton, IkLyricsStyleStrings.importFont),
    );
    expect(
      find.text(IkLyricsStyleStrings.fontCollectionUnsupported),
      findsOneWidget,
    );
    expect(box.toMap(), isEmpty);
  });

  test('有效 OTF 复制到私有目录，原文件移除后仍可恢复；坏文件不保存', () async {
    final source = await File('assets/fonts/PingFangSC-Regular.otf')
        .copy(p.join(root.path, '导入.otf'));
    final fonts = IkMobileLyricFonts(box);
    final family = await fonts.importFile(source, '导入.otf');
    expect(fonts.labels[family], '导入');
    final copied = await fonts.nativeFile(family);
    expect(p.isWithin(root.path, copied.path), isTrue);
    expect(await copied.readAsBytes(), await source.readAsBytes());
    await source.delete();
    await box.put(ikMobileAppFontPreference, family);
    await box.close();
    box = await Hive.openBox('settings');
    final restored = IkMobileLyricFonts(box);
    await restored.ensure(family);
    expect(restored.appFamily, family);
    expect(restored.labels[family], '导入');
    final before = Map<dynamic, dynamic>.from(box.toMap());
    final bad = await File(p.join(root.path, 'bad.ttf'))
        .writeAsBytes([1, 2, 3, 4]);
    await expectLater(
      fonts.importFile(bad, 'bad.ttf'),
      throwsA(isA<DesktopConfigurationException>()),
    );
    expect(box.toMap(), before);
  });

  testWidgets('背景先预览，取消不落盘，应用后重建可恢复，坏图不覆盖', (tester) async {
    final image = File('assets/branding/lukmusic/app-icon.png')
        .copySync(p.join(root.path, 'image.png'));
    await showAppearance(tester);
    selection = [
      {'name': 'image.png', 'size': image.lengthSync(), 'path': image.path},
    ];
    final choose = find.widgetWithText(
      OutlinedButton,
      WindowsMusicStrings.chooseImage,
    );
    await tap(tester, choose);
    expect(find.byType(WindowsBackground), findsOneWidget);
    expect(unified.value.background, isNull);
    await tap(
      tester,
      find.widgetWithText(TextButton, WindowsMusicStrings.cancel),
    );
    expect(unified.value.background, isNull);
    expect(appearance.directory.existsSync(), isFalse);
    await tap(tester, choose);
    await tap(
      tester,
      find.widgetWithText(OutlinedButton, WindowsMusicStrings.apply),
    );
    final saved = unified.value.background!;
    expect(appearance.backgroundFile, isNotNull);
    final restartedPreferences = WindowsMusicPreferences(preferences)..load();
    final restarted = WindowsAppearance(
      preferences: restartedPreferences,
      directory: appearance.directory,
    );
    addTearDown(restarted.dispose);
    addTearDown(restartedPreferences.dispose);
    await tester.runAsync(restarted.initializeMobileBackground);
    expect(restartedPreferences.value.background?.file, saved.file);
    expect(restarted.backgroundFile?.path, appearance.backgroundFile?.path);
    expect(
      restarted.mobileBackgroundTheme(ThemeData()).scaffoldBackgroundColor,
      Colors.transparent,
    );
    final bad = File(p.join(root.path, 'bad.png'))..writeAsBytesSync([1, 2, 3]);
    selection = [
      {'name': 'bad.png', 'size': 3, 'path': bad.path},
    ];
    await tap(tester, choose);
    expect(
      find.text(WindowsMusicStrings.failure(DesktopFailure.invalidImage)),
      findsOneWidget,
    );
    expect(unified.value.background?.file, saved.file);
  });

  testWidgets('iPhone 窄屏与放大字号下外观操作无布局异常', (tester) async {
    await showAppearance(tester, textScale: 1.5);
    expect(find.byKey(const ValueKey('ik-mobile-app-font')), findsOneWidget);
    await tester.drag(
      find.byType(SingleChildScrollView),
      const Offset(0, -650),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('正式播放快捷栏及歌词字体导入接入 iOS，未开启 Android 原生时钟', (tester) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final lyricsPreferences = IkPlayerLyricsPreferences(box);
    addTearDown(lyricsPreferences.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          playerProvider.overrideWith((ref) => _UiPlayer()),
          likesProvider.overrideWith((ref) => _Likes()),
          lyricsProvider.overrideWith((ref) async => null),
          lyricsOffsetProvider.overrideWith((ref) => LyricsOffsetNotifier()),
        ],
        child: MaterialApp(
          home: IkMobileScope.configured(
            onRecent: () {},
            compactDetails: true,
            refinedPages: true,
            child: IkMobilePlayerPage(
              onAudio: () {},
              lyricsPreferences: lyricsPreferences,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      ProviderScope.containerOf(tester.element(find.byType(IkMobilePlayerPage)))
          .read(ikAndroidLyricClockProvider),
      isNull,
    );
    expect(
      find.byKey(const ValueKey('ik-mobile-player-shortcuts')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<IconButton>(
            find.byKey(const ValueKey('ik-mobile-player-effects')),
          )
          .onPressed,
      isNotNull,
    );
    await tap(tester, find.byKey(const ValueKey('ik-mobile-player-more')));
    await tap(
      tester,
      find.widgetWithText(ListTile, IkLyricsStyleStrings.style),
    );
    final panel = tester.widget<IkLyricsStylePanel>(
      find.byType(IkLyricsStylePanel),
    );
    expect(panel.fontLabels.keys, [IkMobileLyricFonts.pingFangFamily]);
    expect(panel.onImportFont, isNotNull);
    expect(panel.loadFontSample, isNotNull);
    expect(panel.wordPreviewControl, isNotNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('iPhone 手动上下首采用队列动作，不受单曲循环和已播放时长影响', (tester) async {
    final player = _UiPlayer(initial: _transportState());
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          playerProvider.overrideWith((ref) => player),
          likesProvider.overrideWith((ref) => _Likes()),
          lyricsProvider.overrideWith((ref) async => null),
          lyricsOffsetProvider.overrideWith((ref) => LyricsOffsetNotifier()),
        ],
        child: MaterialApp(
          home: IkMobileScope.configured(
            onRecent: () {},
            compactDetails: true,
            refinedPages: true,
            child: IkMobilePlayerPage(onAudio: () {}),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tap(tester, find.byKey(const ValueKey('ik-mobile-player-previous')));
    await tap(tester, find.byKey(const ValueKey('ik-mobile-player-next')));
    expect(player.transportActions, ['queue.previous', 'queue.next']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('iPhone 失败后的迷你播放器下一首采用队列动作', (tester) async {
    final player = _UiPlayer(initial: _transportState(error: '当前歌曲准备失败'));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          playerProvider.overrideWith((ref) => player),
          sourcePlaybackViewProvider.overrideWith(
            (ref) => const SourcePlaybackView(automatic: true),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: IkMobileMiniPlayer(onOpen: () {}),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tap(tester, find.byKey(const ValueKey('ik-mobile-mini-next')));
    expect(player.transportActions, ['queue.next']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  for (final platform in [
    AppPlatform.ios,
    AppPlatform.android,
    AppPlatform.windows,
  ]) {
    testWidgets('${platform.name} 音源目录逐项展开及六音收起重开无灰块', (tester) async {
      // 真实场景：目录路由展开许可说明和固定版本，再返回并重进目录。
      // 使用真实目录全部条目；移动端保留外层滚动视图的 PageStorageKey。
      // ignore: invalid_use_of_visible_for_testing_member
      PlatformUtils.setDebugOverride(platform);
      final mobile = platform != AppPlatform.windows;
      tester.view.physicalSize = mobile
          ? const Size(393, 852)
          : const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final catalog = IkSourceCatalog.fromJson(
        jsonDecode(
          File('assets/source-catalog/pdone-v1.json').readAsStringSync(),
        ) as Map<String, dynamic>,
      );
      final settings = IkManagedSourceSettings(preferences)..load();
      addTearDown(settings.dispose);
      final importer = IkFixedSourceImporter(engine: _Engine());
      addTearDown(importer.dispose);
      final coordinator = IkSourceCatalogCoordinator(
        catalog: catalog,
        settings: settings,
        importer: importer,
        runtimeId: '${platform.name}-lx3',
      );
      addTearDown(coordinator.dispose);
      Widget workspace(String section) => mobile
          ? IkSettingsWorkspace.mobile(
              preferences: preferences,
              appearance: appearance,
              unified: unified,
              initialSection: section,
              onThemeChanged: () {},
              onAccount: (_) {},
              onSync: (_) {},
              onSources: () {},
              onDirectory: () {},
              onDownloads: () {},
              onCache: () {},
            )
          : IkSettingsWorkspace(
              preferences: preferences,
              appearance: appearance,
              unified: unified,
              initialSection: section,
              alignToDesign: true,
              fixedNavigation: true,
              onThemeChanged: () {},
              onAccount: (_) {},
              onSync: (_) {},
              onSources: () {},
              onDirectory: () {},
              onDownloads: () {},
              onCache: () {},
            );
      final router = createIkRefinedWorkspaceRouter(
        navigatorKey: GlobalKey<NavigatorState>(),
        workspace: (_, child, _) => Overlay.wrap(child: child),
        player: (_) => const SizedBox(),
        settings: (_, section) => Scaffold(
          appBar: AppBar(leading: const BackButton()),
          body: mobile
              ? SafeArea(top: false, child: workspace(section))
              : workspace(section),
        ),
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [ikSourceCatalogProvider.overrideWithValue(coordinator)],
          child: MaterialApp.router(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: const [Locale('zh')],
            theme: ThemeData(
              platform: switch (platform) {
                AppPlatform.ios => TargetPlatform.iOS,
                AppPlatform.android => TargetPlatform.android,
                _ => TargetPlatform.windows,
              },
            ),
            routerConfig: router,
            builder: (_, child) => mobile
                ? IkMobileScope.configured(
                    onRecent: () {},
                    compactDetails: true,
                    refinedPages: true,
                    child: child!,
                  )
                : child!,
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> openDirectory() async {
        unawaited(router.push<void>('/settings/sources'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.byType(ExpansionTile),
          findsNWidgets(catalog.entries.length),
        );
      }

      Future<void> expandAndCollapse(IkCatalogEntry entry) async {
        final tile = find.byKey(ValueKey('ik-catalog-${entry.sourceKey}'));
        final title = find.descendant(
          of: tile,
          matching: find.text(entry.displayName),
        );
        final version = find.descendant(
          of: tile,
          matching: find.widgetWithText(
            SelectableText,
            IkSourceCatalogStrings.fixedVersion(
              entry.path,
              entry.contentSha256,
            ),
          ),
        );
        Future<void> toggle() async {
          await tester.ensureVisible(title);
          await tester.pumpAndSettle();
          await tester.tap(title);
          await tester.pumpAndSettle();
        }

        await toggle();
        expect(tester.takeException(), isNull, reason: entry.displayName);
        expect(find.byType(ErrorWidget), findsNothing);
        expect(
          find.descendant(of: tile, matching: find.text(entry.licenseNote)),
          findsOneWidget,
        );
        expect(version, findsOneWidget);
        await tester.ensureVisible(version);
        await tester.pumpAndSettle();
        expect(tester.getSize(version).height, greaterThan(0));
        expect(tester.takeException(), isNull, reason: entry.displayName);
        await toggle();
        expect(tester.takeException(), isNull, reason: entry.displayName);
        expect(version, findsNothing);
      }

      await openDirectory();
      final sixyin = catalog.entries.singleWhere(
        (entry) => entry.sourceKey == 'pdone:sixyin',
      );
      await expandAndCollapse(sixyin);
      for (final entry in catalog.entries) {
        await expandAndCollapse(entry);
      }
      router.pop();
      await tester.pumpAndSettle();
      await openDirectory();
      await expandAndCollapse(sixyin);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('准备期间草稿不被覆盖，失败可重试，退出后在播放边界发布且重进一致', (tester) async {
    const script = '// iOS catalog acceptance';
    final bytes = utf8.encode(script);
    final catalog = IkSourceCatalog(
      catalogVersion: 1,
      commit: 'a' * 40,
      entries: [
        IkCatalogEntry(
          sourceKey: 'pdone:gate',
          displayName: '验收目录源',
          path: 'gate/v1.js',
          byteLength: bytes.length,
          contentSha256: sha256.convert(bytes).toString(),
          autoPolicy: 'prepare',
          licenseEvidence: 'openLicense',
          licenseNote: '验收脚本',
        ),
      ],
    );
    final settings = IkManagedSourceSettings(preferences)..load();
    addTearDown(settings.dispose);
    final existing = LxSourceConfig(
      name: '用户原有源',
      version: '1',
      origin: Uri.https('example.com', '/user.js'),
      script: '// user',
      sha256: sha256.convert(utf8.encode('// user')).toString(),
      sources: const {
        'tx': ['128k'],
      },
      enabled: true,
    );
    await tester.runAsync(
      () => settings.save(
        SourceCollection(entries: [SourceEntry('user', existing)]),
      ),
    );
    var offline = true;
    final download = Completer<List<int>>();
    final importer = IkFixedSourceImporter(
      engine: _Engine(),
      fetch: (_, _) async {
        if (offline) throw const LxSourceException('network', '下载连接失败');
        return download.future;
      },
    );
    addTearDown(importer.dispose);
    final coordinator = IkSourceCatalogCoordinator(
      catalog: catalog,
      settings: settings,
      importer: importer,
      runtimeId: 'ios-lx3',
      isPlaybackActive: () => true,
    );
    addTearDown(coordinator.dispose);
    Future<void> showManager() => tester.pumpWidget(
      ProviderScope(
        overrides: [ikSourceCatalogProvider.overrideWithValue(coordinator)],
        child: MaterialApp(
          home: AnimatedBuilder(
            animation: coordinator,
            builder: (_, _) => IkSourceEditingScope(
              child: SourceManagerPage.mobile(
                initial: settings.value,
                updatePanel: const IkSourceCatalogPanel.inSourceWorkspace(),
                catalogPanel: const IkSourceCatalogPanel.inSourceWorkspace(),
                maintenanceNotice: IkSourceCatalogStrings.progress(
                  coordinator.readyCount,
                  coordinator.pendingCount,
                  coordinator.items.length,
                ),
                onImport: (_, _) async => throw StateError('此场景不手动导入'),
                onInspect: (_, _) async {},
                onSave: settings.save,
                onHttp: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await showManager();
    await tester.pumpAndSettle();
    expect(settings.editing, isTrue);
    await tester.runAsync(coordinator.prepareOnce);
    await tester.pumpAndSettle();
    expect(coordinator.items.single.failureCode, 'network');
    await tap(tester, find.byKey(const ValueKey('manager-enabled-user')));
    expect(
      tester
          .widget<Switch>(find.byKey(const ValueKey('manager-enabled-user')))
          .value,
      isFalse,
    );
    expect(settings.value.entries.single.config.enabled, isTrue);
    await tap(tester, find.byKey(const ValueKey('manager-mobile-maintenance')));
    await tap(tester, find.text(IkSourceWorkspaceStrings.builtInDetails));
    expect(
      find.text(IkSourceCatalogStrings.stage(IkSourceStage.waitingNetwork)),
      findsOneWidget,
    );
    await tap(tester, find.text('验收目录源'));
    expect(find.text('下载连接失败'), findsOneWidget);
    offline = false;
    await tap(
      tester,
      find.widgetWithText(OutlinedButton, IkSourceCatalogStrings.retry),
    );
    expect(coordinator.busy, isTrue);
    expect(
      tester
          .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, IkSourceCatalogStrings.retry),
          )
          .onPressed,
      isNull,
    );
    final running = coordinator.prepareOnce();
    await tester.runAsync(() async {
      download.complete(bytes);
      await running;
    });
    await tester.pumpAndSettle();
    expect(coordinator.pendingCount, 1);
    expect(settings.value.entries, hasLength(1));
    expect(
      find.text(IkSourceCatalogStrings.stage(IkSourceStage.pendingApply)),
      findsOneWidget,
    );
    Navigator.of(
      tester.element(find.byKey(const PageStorageKey('ik-catalog-details'))),
    ).pop();
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<Switch>(find.byKey(const ValueKey('manager-enabled-user')))
          .value,
      isFalse,
    );
    await tap(tester, find.byKey(const ValueKey('manager-save')));
    await tester.runAsync(() => settings.serialize(() async {}));
    await tester.pumpAndSettle();
    expect(settings.value.entries.single.config.enabled, isFalse);
    expect(coordinator.pendingCount, 1);
    await tester.pumpWidget(const SizedBox());
    expect(settings.editing, isFalse);
    expect(settings.value.entries, hasLength(1));
    await tester.runAsync(coordinator.commitAtPlaybackBoundary);
    expect(coordinator.pendingCount, 0);
    expect(settings.value.entries, hasLength(2));
    expect(settings.value.entries.first.config.enabled, isFalse);
    await showManager();
    await tester.pumpAndSettle();
    expect(find.text('用户原有源'), findsOneWidget);
    expect(find.text('验收目录源'), findsOneWidget);
    expect(
      tester
          .widget<Switch>(find.byKey(const ValueKey('manager-enabled-user')))
          .value,
      isFalse,
    );
    await tester.pumpWidget(const SizedBox());
  });
}

class _Engine implements LxSourceEngine {
  @override
  Future<Map<String, List<String>>> inspect(
    String script, {
    CancelToken? cancelToken,
  }) async => const {
    'tx': ['128k'],
  };
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UiPlayer extends StateNotifier<PlayerState> implements PlayerNotifier {
  _UiPlayer({PlayerState? initial})
    : super(
        initial ??
            const PlayerState(
              currentSong: Song(
                id: '/gate/music.mp3',
                platform: PlatformType.local,
                name: '验收歌曲',
                artists: [],
              ),
            ),
      );
  final transportActions = <String>[];

  @override
  Future<void> previousQueueEntry() async =>
      transportActions.add('queue.previous');

  @override
  Future<void> nextQueueEntry() async => transportActions.add('queue.next');

  @override
  Future<void> skipToPrevious() async => transportActions.add('skip.previous');

  @override
  Future<void> skipToNext() async => transportActions.add('skip.next');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

PlayerState _transportState({String? error}) {
  const songs = [
    Song(
      id: '/gate/previous.mp3',
      platform: PlatformType.local,
      name: '上一首',
      artists: [],
    ),
    Song(
      id: '/gate/current.mp3',
      platform: PlatformType.local,
      name: '当前歌曲',
      artists: [],
    ),
    Song(
      id: '/gate/next.mp3',
      platform: PlatformType.local,
      name: '下一首',
      artists: [],
    ),
  ];
  return PlayerState(
    currentSong: songs[1],
    playlist: songs,
    currentIndex: 1,
    position: const Duration(seconds: 10),
    duration: const Duration(minutes: 3),
    repeatMode: RepeatMode.one,
    error: error,
  );
}

class _Likes extends StateNotifier<LikesState> implements LikesNotifier {
  _Likes() : super(const LikesState());
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
  @override
  Future<String?> getTemporaryPath() async => root;
}
