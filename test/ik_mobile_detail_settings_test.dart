import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/audio_effects/presentation/providers/audio_effects_provider.dart';
import 'package:mconnect/features/auth/presentation/providers/auth_provider.dart';
import 'package:mconnect/features/offline_cache/presentation/providers/offline_cache_provider.dart';
import 'package:mconnect/l10n/ik_strings.dart';
import 'package:mconnect/l10n/ik_workspace_strings.dart';
import 'package:mconnect/l10n/windows_music_strings.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/user.dart';
import 'package:mconnect/video_app/data/video_catalog.dart';
import 'package:mconnect/video_app/data/video_kugou_catalog.dart';
import 'package:mconnect/video_app/ik/ik_controls.dart';
import 'package:mconnect/video_app/ik/ik_strict_settings.dart';
import 'package:mconnect/video_app/ik/ik_single_font_preview.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_lyric_fonts.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_preview.dart';
import 'package:mconnect/video_app/ui/catalog_pages.dart';
import 'package:mconnect/video_app/windows/windows_platform_icon.dart';

import 'support/ik_desktop_app_fixture.dart';

class _ConnectedAccount extends AuthNotifier {
  _ConnectedAccount(String nickname) {
    state = AuthState(
      loggedUsers: {
        PlatformType.qq: User(
          id: 'qa',
          nickname: nickname,
          platform: PlatformType.qq,
        ),
      },
    );
  }

  @override
  Future<void> init() async {}

  @override
  Future<void> logout(PlatformType platform) async {
    state = state.copyWith(loggedUsers: {...state.loggedUsers, platform: null});
  }
}

class _AccountCatalog extends ExpandedVideoCatalog {
  final syncs = <(PlatformType, String)>[];

  @override
  Future<List<String>> hotSearch() async => [];

  @override
  Future<VideoLibrary> syncLikes(
    PlatformType platform, {
    required String userId,
    void Function(VideoLibrary)? onProgress,
  }) async {
    syncs.add((platform, userId));
    return const VideoLibrary(complete: true);
  }
}

void main() {
  final app = IkDesktopAppTestEnvironment();
  setUpAll(app.initialize);
  setUp(app.reset);
  tearDown(app.resetPlatform);
  tearDownAll(app.dispose);

  Future<IkDesktopAppTestHarness> open(
    WidgetTester tester,
    String section, {
    bool compact = true,
    double width = 360,
    double scale = 1,
    String nickname = '小雨',
    _AccountCatalog? catalog,
    List<Override> overrides = const [],
  }) async {
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final harness = await app.mount(
      tester,
      mobileExperience: true,
      compactMobileDetails: compact,
      platform: AppPlatform.android,
      size: Size(width, 720),
      catalog: catalog ?? _AccountCatalog(),
      extraOverrides: [
        authProvider.overrideWith((ref) => _ConnectedAccount(nickname)),
        ...overrides,
      ],
    );
    await tester.tap(find.byKey(const ValueKey('ik-mobile-settings')));
    await pumpIkDesktopApp(tester);
    final tile = find.byKey(ValueKey('ik-mobile-settings-$section'));
    await tester.scrollUntilVisible(
      tile,
      220,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('ik-mobile-settings-page')),
        matching: find.byType(Scrollable),
      ),
    );
    if (section == 'accounts') {
      expect(
        find.descendant(of: tile, matching: find.text('平台账号')),
        findsOneWidget,
      );
      expect(find.text('音乐账号'), findsNothing);
    }
    await tester.tap(tile);
    await pumpIkDesktopApp(tester);
    expect(
      find.byKey(ValueKey('ik-mobile-settings-section-$section')),
      findsOneWidget,
    );
    return harness;
  }

  Finder row(String title) => find.byWidgetPredicate(
    (widget) => widget is IkSettingRow && widget.title == title,
  );

  Finder inRow(String title, Type type) =>
      find.descendant(of: row(title), matching: find.byType(type));

  Future<Rect> target(WidgetTester tester, Finder finder) async {
    await Scrollable.ensureVisible(tester.element(finder), alignment: .5);
    await tester.pump();
    expect(finder.hitTestable(), findsOneWidget);
    final bounds = tester.getRect(finder);
    expect(bounds.width, greaterThanOrEqualTo(48));
    expect(bounds.height, greaterThanOrEqualTo(48));
    return bounds;
  }

  testWidgets('设置细节 360dp 平台图标、昵称和账号操作归在各自紧凑行', (tester) async {
    final catalog = _AccountCatalog();
    await open(tester, 'accounts', catalog: catalog);
    expect(find.text('平台账号'), findsOneWidget);
    expect(find.text('音乐账号'), findsNothing);
    final iconCenters = <double>[];
    for (final platform in PlatformType.musicServices) {
      final icon = find.byWidgetPredicate(
        (widget) =>
            widget is WindowsPlatformIcon && widget.platform == platform,
      );
      final title = tester.getRect(find.text(videoPlatformLabel(platform)));
      final logo = tester.getRect(icon);
      final info = platform == PlatformType.qq
          ? find.text('小雨')
          : find
                .text(IkWorkspaceStrings.accountDisconnected)
                .at(platform == PlatformType.netease ? 0 : 1);
      final state = tester.getRect(info);
      debugPrint('手机设置 ${platform.name} 图标=$logo 标题=$title 状态=$state');
      expect(logo.right, lessThanOrEqualTo(title.left));
      expect(title.left - logo.right, lessThanOrEqualTo(12));
      expect(logo.center.dy, inInclusiveRange(title.top, state.bottom));
      expect(state.left, closeTo(title.left, 1));
      final action = platform == PlatformType.qq
          ? find.widgetWithText(OutlinedButton, IkWorkspaceStrings.sync)
          : find
                .widgetWithText(OutlinedButton, IkWorkspaceStrings.connect)
                .at(platform == PlatformType.netease ? 0 : 1);
      final actionBox = await target(tester, action);
      expect(actionBox.center.dy, inInclusiveRange(title.top, state.bottom));
      iconCenters.add(logo.center.dy);
    }
    for (var i = 1; i < iconCenters.length; i++) {
      expect(iconCenters[i] - iconCenters[i - 1], lessThanOrEqualTo(76));
    }
    await target(
      tester,
      find.widgetWithText(TextButton, IkWorkspaceStrings.logout),
    );
    final before = catalog.syncs.length;
    await tester.tap(
      find.widgetWithText(OutlinedButton, IkWorkspaceStrings.sync),
    );
    await pumpIkDesktopApp(tester);
    expect(catalog.syncs.skip(before), [(PlatformType.qq, 'qa')]);
  });

  testWidgets('设置细节 360dp 开关与标题同排、滑杆单独占宽且可调节', (tester) async {
    final h = await open(tester, 'audio');
    final toggle = inRow(IkStrings.fade, Switch);
    final switchBox = await target(tester, toggle);
    final title = tester.getRect(find.text(IkStrings.fade));
    debugPrint('手机设置 淡入淡出标题=$title 开关=$switchBox');
    expect(switchBox.center.dy, inInclusiveRange(title.top, title.bottom));
    expect(title.right, lessThan(switchBox.left));
    expect(tester.getSize(row(IkStrings.fade)).height, lessThanOrEqualTo(64));
    await tester.tap(toggle);
    await pumpIkDesktopApp(tester);
    expect(h.container.read(audioEffectsSettingsProvider).fadeEnabled, isTrue);
    final slider = inRow(IkStrings.fadeDuration, Slider);
    final sliderBox = await target(tester, slider);
    expect(
      sliderBox.top,
      greaterThanOrEqualTo(
        tester.getRect(find.text(IkStrings.fadeDuration)).bottom,
      ),
    );
    expect(sliderBox.width, greaterThanOrEqualTo(240));
    final previous = h.container
        .read(audioEffectsSettingsProvider)
        .fadeDuration;
    await tester.tapAt(Offset(sliderBox.right - 32, sliderBox.center.dy));
    await pumpIkDesktopApp(tester);
    expect(
      h.container.read(audioEffectsSettingsProvider).fadeDuration,
      isNot(previous),
    );
  });

  testWidgets('设置细节 360dp 短选择与标题同排并能应用菜单选项', (tester) async {
    final h = await open(tester, 'downloads');
    final select = inRow(IkWorkspaceStrings.cacheSize, OutlinedButton);
    final selectBox = await target(tester, select);
    final title = tester.getRect(find.text(IkWorkspaceStrings.cacheSize));
    debugPrint('手机设置 缓存标题=$title 选择=$selectBox');
    expect(selectBox.center.dy, inInclusiveRange(title.top, title.bottom));
    expect(title.right, lessThan(selectBox.left));
    expect(
      tester.getSize(row(IkWorkspaceStrings.cacheSize)).height,
      lessThanOrEqualTo(64),
    );
    await tester.tap(select);
    await pumpIkDesktopApp(tester);
    await tester.tap(find.widgetWithText(MenuItemButton, '2048 MB'));
    await pumpIkDesktopApp(tester);
    expect(h.container.read(offlineCacheSettingsProvider).sizeLimitMb, 2048);
  });

  testWidgets('设置细节 保存中禁用同组控件，失败保留原值并显示行内错误', (tester) async {
    final save = Completer<void>();
    final h = await open(
      tester,
      'downloads',
      width: 320,
      scale: 2,
      overrides: [
        offlineCacheSettingsProvider.overrideWith(
          (ref) => IkStrictCacheSettings(
            write: (_) => save.isCompleted ? Future<void>.value() : save.future,
          ),
        ),
      ],
    );
    final select = inRow(IkWorkspaceStrings.cacheSize, OutlinedButton);
    await target(tester, select);
    await tester.tap(select);
    await pumpIkDesktopApp(tester);
    await tester.tap(find.widgetWithText(MenuItemButton, '2048 MB'));
    await pumpIkDesktopApp(tester);
    expect(tester.widget<OutlinedButton>(select).onPressed, isNull);
    expect(
      tester
          .widget<Switch>(inRow(IkWorkspaceStrings.cacheOffline, Switch))
          .onChanged,
      isNull,
    );
    expect(
      find.descendant(
        of: row(IkWorkspaceStrings.cacheSize),
        matching: find.text(IkWorkspaceStrings.busy),
      ),
      findsOneWidget,
    );
    save.completeError(StateError('磁盘写入失败'));
    await pumpIkDesktopApp(tester);
    final error = find.descendant(
      of: row(IkWorkspaceStrings.cacheSize),
      matching: find.text(IkWorkspaceStrings.failed),
    );
    await tester.ensureVisible(error);
    expect(error.hitTestable(), findsOneWidget);
    expect(h.container.read(offlineCacheSettingsProvider).sizeLimitMb, 1024);
    expect(tester.widget<OutlinedButton>(select).onPressed, isNotNull);
    await target(tester, select);
    await tester.tap(select);
    await pumpIkDesktopApp(tester);
    await tester.tap(find.widgetWithText(MenuItemButton, '2048 MB'));
    await pumpIkDesktopApp(tester);
    expect(error, findsNothing);
    expect(h.container.read(offlineCacheSettingsProvider).sizeLimitMb, 2048);
    expect(tester.takeException(), isNull);
  });

  testWidgets('设置细节 320dp 双倍字号长昵称和退出确认均可访问', (tester) async {
    const nickname = '海边听现场录音的长昵称';
    final h = await open(
      tester,
      'accounts',
      width: 320,
      scale: 2,
      nickname: nickname,
    );
    final name = find.text(nickname);
    await tester.ensureVisible(name);
    expect(name.hitTestable(), findsOneWidget);
    for (final action in [
      find.widgetWithText(OutlinedButton, IkWorkspaceStrings.connect).first,
      find.widgetWithText(OutlinedButton, IkWorkspaceStrings.sync),
      find.widgetWithText(TextButton, IkWorkspaceStrings.logout),
    ]) {
      final rect = await target(tester, action);
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(320));
    }
    final logout = find.widgetWithText(TextButton, IkWorkspaceStrings.logout);
    await tester.tap(logout);
    await pumpIkDesktopApp(tester);
    expect(find.textContaining(IkWorkspaceStrings.logoutTitle), findsOneWidget);
    await tester.tap(
      find.widgetWithText(TextButton, WindowsMusicStrings.cancel),
    );
    await pumpIkDesktopApp(tester);
    expect(
      h.container.read(authProvider).userFor(PlatformType.qq)?.nickname,
      nickname,
    );
    await tester.tap(logout);
    await pumpIkDesktopApp(tester);
    await tester.tap(
      find.widgetWithText(FilledButton, IkWorkspaceStrings.logout),
    );
    await pumpIkDesktopApp(tester);
    expect(h.container.read(authProvider).isLoggedIn(PlatformType.qq), isFalse);
    expect(
      find.widgetWithText(OutlinedButton, IkWorkspaceStrings.connect),
      findsNWidgets(3),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('设置细节 旧手机入口仍采用原有标题与开关上下排列', (tester) async {
    await open(tester, 'audio', compact: false);
    final toggle = inRow(IkStrings.fade, Switch);
    final bounds = await target(tester, toggle);
    final title = tester.getRect(find.text(IkStrings.fade));
    if (ikAndroidPagePreview) {
      expect(bounds.center.dy, inInclusiveRange(title.top, title.bottom));
    } else {
      expect(bounds.top, greaterThan(title.bottom));
    }
  });

  if (ikSingleFontPreview) {
    for (final family in [
      '',
      'sans-serif',
      '简体黑体',
      '简体宋体',
      'YueyinLyric_0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
    ]) {
      testWidgets('MOBILE 单字体外观旧设置回退苹方 $family', (tester) async {
        await app.settings.put(ikMobileAppFontPreference, family);
        await open(tester, 'appearance', width: 320, scale: 1.5);
        expect(find.byKey(const ValueKey('ik-mobile-app-font')), findsNothing);
        expect(find.text(WindowsMusicStrings.importFont), findsNothing);
        expect(find.text(WindowsMusicStrings.font), findsNothing);
        expect(
          Theme.of(
            tester.element(
              find.byKey(
                const ValueKey('ik-mobile-settings-section-appearance'),
              ),
            ),
          ).textTheme.bodyMedium?.fontFamily,
          IkMobileLyricFonts.pingFangFamily,
        );
        expect(app.settings.get(ikMobileAppFontPreference), family);
        expect(tester.takeException(), isNull);
      });
    }
    testWidgets('MOBILE 单字体悬浮歌词设置保留字号颜色且移除字体入口', (tester) async {
      await open(tester, 'lyrics', width: 320, scale: 1.5);
      expect(find.byKey(const ValueKey('ik-floating-font')), findsNothing);
      expect(
        find.byKey(const ValueKey('ik-floating-import-font')),
        findsNothing,
      );
      expect(find.byType(Slider), findsWidgets);
      expect(find.text(IkWorkspaceStrings.lyricsFontSize), findsOneWidget);
      expect(find.text(IkWorkspaceStrings.lyricsColor), findsOneWidget);
      expect(find.text(IkWorkspaceStrings.lyricsHighlight), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  } else {
    testWidgets('MOBILE 外观选择简体黑体后立即应用并保存为全局字体', (tester) async {
      await open(tester, 'appearance');
      final picker = find.byKey(const ValueKey('ik-mobile-app-font'));
      await target(tester, picker);
      await tester.tap(picker);
      await pumpIkDesktopApp(tester);
      final option = find.widgetWithText(MenuItemButton, '简体黑体');
      expect(option.hitTestable(), findsOneWidget);
      await tester.tap(option);
      await tester.runAsync(
        () => IkMobileLyricFonts(app.settings).ensure('简体黑体'),
      );
      await tester.pumpAndSettle();
      expect(
        Theme.of(
          tester.element(
            find.byKey(const ValueKey('ik-mobile-settings-section-appearance')),
          ),
        ).textTheme.bodyMedium?.fontFamily,
        '简体黑体',
      );
      expect(app.settings.get(ikMobileAppFontPreference), '简体黑体');
      expect(tester.takeException(), isNull);
    });
  }
}
