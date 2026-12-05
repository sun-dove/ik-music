import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/auth/presentation/providers/auth_provider.dart';
import 'package:mconnect/features/library/presentation/pages/import_playlist_page.dart';
import 'package:mconnect/features/library/presentation/providers/platform_playlists_provider.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/l10n/app_localizations.dart';
import 'package:mconnect/l10n/ik_mobile_strings.dart';
import 'package:mconnect/l10n/ik_workspace_strings.dart';
import 'package:mconnect/l10n/windows_music_strings.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/playlist.dart';
import 'package:mconnect/models/user.dart';
import 'package:mconnect/video_app/data/video_catalog.dart';
import 'package:mconnect/video_app/data/video_kugou_catalog.dart';
import 'package:mconnect/video_app/ik/ik_library_workspace.dart';
import 'package:mconnect/video_app/ik/ik_windows_preview.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_preview.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_shell.dart';

import 'support/ik_desktop_app_fixture.dart';
import 'support/content_page_fakes.dart';

class _PlaylistAccounts extends AuthNotifier {
  AuthState get current => state;

  @override
  Future<void> init() async {}

  void signIn(PlatformType platform, String id) {
    state = state.copyWith(
      loggedUsers: {
        ...state.loggedUsers,
        platform: User(id: id, nickname: '账号$id', platform: platform),
      },
      expiredPlatform: () => null,
    );
  }

  void expire(PlatformType platform) {
    state = state.copyWith(
      loggedUsers: {...state.loggedUsers, platform: null},
      expiredPlatform: () => platform,
      expiryNoticeId: state.expiryNoticeId + 1,
    );
  }

  @override
  Future<void> logout(PlatformType platform) async {
    state = state.copyWith(loggedUsers: {...state.loggedUsers, platform: null});
  }
}

class _AccountPlaylists extends FakeContentPlatform {
  _AccountPlaylists(this.accounts, PlatformType platform)
    : super(type: platform);

  final _PlaylistAccounts accounts;

  @override
  bool get isLoggedIn => accounts.current.isLoggedIn(type);

  @override
  Future<List<Playlist>> getUserPlaylists() async {
    final id = accounts.current.userFor(type)?.id;
    return id == null
        ? const []
        : [Playlist(id: id, name: '账号$id的歌单', platform: type)];
  }
}

class _AccountCatalog extends ExpandedVideoCatalog {
  @override
  Future<List<String>> hotSearch() async => [];

  @override
  Future<VideoLibrary> syncLikes(
    PlatformType platform, {
    required String userId,
    void Function(VideoLibrary)? onProgress,
  }) async => const VideoLibrary(complete: true);
}

void main() {
  final env = IkDesktopAppTestEnvironment();
  setUpAll(env.initialize);
  setUp(env.reset);
  tearDown(env.resetPlatform);
  tearDownAll(env.dispose);

  Finder key(String name) => find.byKey(ValueKey(name));
  final recent = key('ik-mobile-recent-entry');
  final likes = key('ik-library-category-likes');
  final playlists = key('ik-library-category-playlists');
  final importAction = key('ik-mobile-import-playlist');

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pump();
    await tester.tap(target);
    await pumpIkDesktopApp(tester);
    await tester.pump(const Duration(milliseconds: 350));
  }

  Future<IkDesktopAppTestHarness> open(
    WidgetTester tester, {
    bool preview = true,
    double width = 360,
    double scale = 1,
  }) async {
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final app = await env.mount(
      tester,
      mobileExperience: true,
      compactMobileDetails: preview,
      platform: AppPlatform.android,
      size: Size(width, 720),
      extraOverrides: [
        platformPlaylistsProvider.overrideWith(
          (ref) => PlatformPlaylistsNotifier(supportedTypes: const []),
        ),
      ],
    );
    await tap(tester, key('ik-mobile-nav-2'));
    return app;
  }

  testWidgets('最近播放入口位置与当前安卓入口一致，一次进入并能返回', (tester) async {
    final app = await open(tester);
    final initial = app.container.read(playerProvider);
    final recentBox = tester.getRect(recent);
    if (ikAndroidPagePreview) {
      final settingsBox = tester.getRect(key('ik-mobile-settings'));
      expect(recentBox.center.dy, closeTo(settingsBox.center.dy, 2));
      expect(recentBox.right, lessThanOrEqualTo(settingsBox.left));
      expect(
        find.descendant(
          of: recent,
          matching: find.byIcon(Icons.history_rounded),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: find.byType(IkLibraryWorkspace), matching: recent),
        findsNothing,
      );
    } else {
      final likesBox = tester.getRect(likes);
      expect(
        (recentBox.center.dy - likesBox.center.dy).abs(),
        lessThanOrEqualTo(2),
      );
      expect(recentBox.left, greaterThanOrEqualTo(likesBox.right));
      expect(
        recentBox.right,
        lessThanOrEqualTo(tester.getRect(playlists).left),
      );
    }
    expect(recentBox.height, greaterThanOrEqualTo(48));
    expect(recent.hitTestable(), findsOneWidget);
    await tap(tester, recent);
    expect(key('ik-mobile-recent').hitTestable(), findsOneWidget);
    await tester.binding.handlePopRoute();
    await pumpIkDesktopApp(tester);
    expect(recent.hitTestable(), findsOneWidget);
    expect(app.container.read(playerProvider).currentSong, initial.currentSong);
    await tap(tester, key('ik-mobile-nav-1'));
    expect(recent.hitTestable(), findsNothing);
    await tap(tester, key('ik-mobile-nav-0'));
    expect(recent.hitTestable(), findsNothing);
  });

  testWidgets('从我的歌单导入后返回仍停在我的歌单', (tester) async {
    final app = await open(tester);
    final libraryState = tester.state(find.byType(IkLibraryWorkspace));
    expect(importAction, findsNothing);
    await tap(tester, playlists);
    if (ikAndroidPagePreview) {
      await tap(tester, key('ik-mobile-playlists-more'));
    }
    expect(importAction.hitTestable(), findsOneWidget);
    expect(
      find.descendant(
        of: importAction,
        matching: find.text(IkWorkspaceStrings.importPlaylist),
      ),
      findsOneWidget,
    );
    if (!ikAndroidPagePreview) {
      final createLabel = AppLocalizations.of(tester.element(importAction))!
          .libraryNewPlaylist;
      final create = find.byTooltip(createLabel);
      expect(create.hitTestable(), findsOneWidget);
      expect(
        tester.getCenter(importAction).dy,
        closeTo(tester.getCenter(create).dy, 2),
      );
    }
    expect(tester.getSize(importAction).height, greaterThanOrEqualTo(48));
    final initial = app.container.read(playerProvider);
    await tap(tester, importAction);
    expect(find.byType(ImportPlaylistPage).hitTestable(), findsOneWidget);
    await tester.binding.handlePopRoute();
    await pumpIkDesktopApp(tester);
    expect(tester.state(find.byType(IkLibraryWorkspace)), same(libraryState));
    expect(
      (ikAndroidPagePreview ? key('ik-mobile-playlists-more') : importAction)
          .hitTestable(),
      findsOneWidget,
    );
    expect(app.container.read(playerProvider).playlist, initial.playlist);
  });

  testWidgets('320dp 大字号仍能触达歌单导入和历史入口', (tester) async {
    await open(tester, width: 320, scale: 1.7);
    await tap(tester, playlists);
    if (ikAndroidPagePreview) {
      await tap(tester, key('ik-mobile-playlists-more'));
    }
    await tester.ensureVisible(importAction);
    await tester.pump();
    final box = tester.getRect(importAction);
    expect(box.left, greaterThanOrEqualTo(0));
    expect(box.right, lessThanOrEqualTo(320));
    expect(importAction.hitTestable(), findsOneWidget);
    if (ikAndroidPagePreview) {
      await tester.binding.handlePopRoute();
      await pumpIkDesktopApp(tester);
    } else {
      await tester.drag(key('ik-mobile-library'), const Offset(0, 260));
      await pumpIkDesktopApp(tester);
      final categoryBar = find
          .ancestor(of: playlists, matching: find.byType(SingleChildScrollView))
          .first;
      await tester.drag(categoryBar, const Offset(220, 0));
      await pumpIkDesktopApp(tester);
    }
    expect(recent.hitTestable(), findsOneWidget);
    await tester.tap(recent);
    await pumpIkDesktopApp(tester);
    expect(key('ik-mobile-recent').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('手机非紧凑构造的历史入口与预览开关对应', (tester) async {
    await open(tester, preview: false);
    expect(recent.hitTestable(), findsOneWidget);
    expect(importAction.hitTestable(), findsOneWidget);
    expect(tester.getCenter(recent).dy, lessThan(tester.getCenter(likes).dy));
  });

  testWidgets('手机壳的历史回调可选，旧构造可独立显示音乐库', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: IkMobileShell(
          index: 2,
          onSelect: (_) {},
          onBack: () {},
          onSettings: () {},
          onAccount: () {},
          pages: const [SizedBox(), SizedBox(), Text('音乐库内容')],
          miniPlayer: const SizedBox(),
          showRouteBody: false,
        ),
      ),
    );
    expect(find.text('音乐库内容'), findsOneWidget);
    expect(recent, findsNothing);
    expect(key('ik-mobile-settings'), findsOneWidget);
    expect(find.byTooltip(IkMobileStrings.accounts), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('安卓账号从我的歌单进入设置，退出后可换号并刷新歌单', (tester) async {
    final accounts = _PlaylistAccounts();
    final app = await env.mount(
      tester,
      mobileExperience: true,
      compactMobileDetails: true,
      platform: AppPlatform.android,
      size: const Size(360, 720),
      catalog: _AccountCatalog(),
      extraOverrides: [
        authProvider.overrideWith((ref) => accounts),
        platformPlaylistsProvider.overrideWith(
          (ref) => PlatformPlaylistsNotifier(
            platformResolver: (platform) =>
                _AccountPlaylists(accounts, platform),
          ),
        ),
      ],
    );
    expect(find.byTooltip(IkMobileStrings.accounts), findsNothing);
    await tap(tester, key('ik-mobile-nav-2'));
    await tap(tester, playlists);
    await tap(
      tester,
      find.widgetWithText(Tab, PlatformType.netease.displayName),
    );
    final login = key('ik-playlists-login-netease');
    expect(login.hitTestable(), findsOneWidget);
    expect(find.text('去登录'), findsOneWidget);
    await tap(tester, login);
    expect(
      key('ik-mobile-settings-section-accounts').hitTestable(),
      findsOneWidget,
    );
    accounts.signIn(PlatformType.netease, 'A');
    await pumpIkDesktopApp(tester);
    await tester.binding.handlePopRoute();
    await pumpIkDesktopApp(tester);
    expect(find.text('账号A的歌单'), findsOneWidget);
    final manage = key('ik-playlists-account-netease');
    expect(manage.hitTestable(), findsOneWidget);
    expect(login, findsNothing);
    await tap(tester, manage);
    await tap(
      tester,
      find.widgetWithText(TextButton, IkWorkspaceStrings.logout),
    );
    await tap(
      tester,
      find.widgetWithText(TextButton, WindowsMusicStrings.cancel),
    );
    expect(accounts.current.isLoggedIn(PlatformType.netease), isTrue);
    await tap(
      tester,
      find.widgetWithText(TextButton, IkWorkspaceStrings.logout),
    );
    await tap(
      tester,
      find.widgetWithText(FilledButton, IkWorkspaceStrings.logout),
    );
    expect(accounts.current.isLoggedIn(PlatformType.netease), isFalse);
    await tester.binding.handlePopRoute();
    await pumpIkDesktopApp(tester);
    expect(find.text('账号A的歌单'), findsNothing);
    expect(login.hitTestable(), findsOneWidget);
    await tap(tester, login);
    accounts.signIn(PlatformType.netease, 'B');
    await pumpIkDesktopApp(tester);
    await tester.binding.handlePopRoute();
    await pumpIkDesktopApp(tester);
    expect(find.text('账号B的歌单'), findsOneWidget);
    expect(find.text('账号A的歌单'), findsNothing);
    expect(app.player.calls, isEmpty);
    expect(tester.takeException(), isNull);
  }, skip: !ikAndroidPagePreview);

  testWidgets('安卓未登录和过期平台在窄屏大字号下可前往账号设置', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.7;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final accounts = _PlaylistAccounts()..expire(PlatformType.kugou);
    await env.mount(
      tester,
      mobileExperience: true,
      compactMobileDetails: true,
      platform: AppPlatform.android,
      size: const Size(320, 720),
      extraOverrides: [
        authProvider.overrideWith((ref) => accounts),
        platformPlaylistsProvider.overrideWith(
          (ref) => PlatformPlaylistsNotifier(supportedTypes: const []),
        ),
      ],
    );
    await tap(tester, key('ik-mobile-nav-2'));
    await tap(tester, playlists);
    for (final platform in [PlatformType.qq, PlatformType.kugou]) {
      await tap(tester, find.widgetWithText(Tab, platform.displayName));
      final login = key('ik-playlists-login-${platform.name}');
      final bounds = tester.getRect(login);
      expect(bounds.left, greaterThanOrEqualTo(0));
      expect(bounds.right, lessThanOrEqualTo(320));
      expect(bounds.height, greaterThanOrEqualTo(48));
      expect(
        find.text(platform == PlatformType.kugou ? '重新登录' : '去登录'),
        findsOneWidget,
      );
      await tap(tester, login);
      expect(
        key('ik-mobile-settings-section-accounts').hitTestable(),
        findsOneWidget,
      );
      await tester.binding.handlePopRoute();
      await pumpIkDesktopApp(tester);
      expect(login.hitTestable(), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  }, skip: !ikAndroidPagePreview);

  testWidgets('Windows保留侧栏账号入口，平台歌单去登录可打开账号设置', (tester) async {
    await env.mount(tester);
    final account = key('ik-workspace-account');
    expect(account.hitTestable(), findsOneWidget);
    await tap(tester, key('ik-workspace-nav-2'));
    await tap(tester, playlists);
    await tap(
      tester,
      find.widgetWithText(Tab, PlatformType.netease.displayName),
    );
    final login = key('ik-playlists-login-netease');
    expect(login.hitTestable(), findsOneWidget);
    await tap(tester, login);
    expect(
      find.text(IkWorkspaceStrings.accountHint).hitTestable(),
      findsOneWidget,
    );
    expect(account.hitTestable(), findsOneWidget);
    await tester.binding.handlePopRoute();
    await pumpIkDesktopApp(tester);
    expect(login.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, skip: !ikWindowsPagePreview);
}
