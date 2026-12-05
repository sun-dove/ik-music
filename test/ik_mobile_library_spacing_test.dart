import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/l10n/ik_strings.dart';
import 'package:mconnect/l10n/ik_workspace_strings.dart';
import 'package:mconnect/models/artist.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_scope.dart';

import 'support/ik_desktop_app_fixture.dart';

const _shortSong = Song(
  id: 'spacing-short',
  name: '微风',
  platform: PlatformType.qq,
  artists: [Artist(id: 'sample', name: '示例歌手')],
);
const _longSong = Song(
  id: 'spacing-long',
  name: '漫长旅途里慢慢亮起来的晨光',
  platform: PlatformType.qq,
  artists: [Artist(id: 'sample', name: '示例歌手')],
);

Finder _key(String name) => find.byKey(ValueKey(name));

Finder _button(String label) => find
    .ancestor(
      of: find.text(label).hitTestable(),
      matching: find.byWidgetPredicate((widget) => widget is ButtonStyleButton),
    )
    .first;

void main() {
  final environment = IkDesktopAppTestEnvironment();
  setUpAll(environment.initialize);
  setUp(environment.reset);
  tearDown(environment.resetPlatform);
  tearDownAll(environment.dispose);

  Future<IkDesktopAppTestHarness> openLibrary(
    WidgetTester tester, {
    double width = 360,
    double scale = 1,
    List<Song> songs = const [],
  }) async {
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final app = await environment.mount(
      tester,
      platform: AppPlatform.android,
      mobileExperience: true,
      likesSongs: songs,
      size: Size(width, 640),
    );
    await tester.tap(_key('ik-mobile-nav-2'));
    await pumpIkDesktopApp(tester);
    return app;
  }

  testWidgets('手机音乐库 360：数量、来源与账号同排且可操作', (tester) async {
    await openLibrary(tester);
    final count = tester.getCenter(find.text(IkWorkspaceStrings.tracks(0)));
    final source = tester.getRect(_button(IkWorkspaceStrings.allSources));
    final account = tester.getRect(_button(IkWorkspaceStrings.connect));
    expect(source.center.dy, closeTo(count.dy, 1));
    expect(account.center.dy, closeTo(count.dy, 1));
    expect(source.right, lessThanOrEqualTo(account.left));
    expect(source.height, greaterThanOrEqualTo(48));
    expect(account.height, greaterThanOrEqualTo(48));
    await tester.tap(_button(IkWorkspaceStrings.allSources));
    await pumpIkDesktopApp(tester);
    expect(find.byType(MenuItemButton).hitTestable(), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('手机音乐库 360：账号操作至空态文字的间距', (tester) async {
    await openLibrary(tester);
    final bottom = tester.getBottomLeft(_button(IkWorkspaceStrings.connect)).dy;
    final top = tester.getTopLeft(find.text(IkStrings.emptyLikes)).dy;
    expect(top - bottom, inInclusiveRange(0, 28));
  });

  for (final width in [320.0, 360.0]) {
    testWidgets('手机音乐库 $width：短歌曲行≤64且播放与更多触面足够', (tester) async {
      final app = await openLibrary(tester, width: width, songs: [_shortSong]);
      final row = find.byType(IkMobileSongRow);
      final title = find.descendant(
        of: row,
        matching: find.text(_shortSong.name),
      );
      final play = find
          .ancestor(of: title, matching: find.byType(InkWell))
          .first;
      final more = _key('ik-mobile-song-more-qq-spacing-short');
      expect(tester.getSize(row).height, lessThanOrEqualTo(64));
      for (final target in [play, more]) {
        expect(tester.getSize(target).height, greaterThanOrEqualTo(48));
        expect(tester.getSize(target).width, greaterThanOrEqualTo(48));
      }
      await tester.tap(title);
      await pumpIkDesktopApp(tester);
      expect(app.player.playlistCalls.single.songs, [_shortSong]);
      expect(tester.takeException(), isNull);
    });
  }

  Future<void> openPlayer(
    WidgetTester tester,
    IkDesktopAppTestHarness app,
    Song song,
  ) async {
    app.player.publish(
      PlayerState(
        currentSong: song,
        playlist: [song],
        currentIndex: 0,
        duration: const Duration(minutes: 3),
      ),
    );
    await pumpIkDesktopApp(tester);
    await tester.tap(_key('ik-mobile-mini-open'));
    await pumpIkDesktopApp(tester);
    expect(_key('ik-mobile-player-content'), findsOneWidget);
  }

  testWidgets('手机播放页 360：从迷你栏展开后封面紧邻完整曲名', (tester) async {
    final app = await openLibrary(tester);
    await openPlayer(tester, app, _shortSong);
    final cover = tester.getRect(_key('ik-mobile-player-cover'));
    final title = find.descendant(
      of: _key('ik-mobile-player-content'),
      matching: find.text(_shortSong.name),
    );
    expect(tester.getTopLeft(title).dy - cover.bottom, inInclusiveRange(0, 14));
    expect(_key('ik-mobile-player-seek').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('手机音乐库/播放页 320 大字：控件完整可达，长歌名允许换行', (tester) async {
    final app = await openLibrary(
      tester,
      width: 320,
      scale: 1.5,
      songs: [_longSong],
    );
    for (final label in [
      IkWorkspaceStrings.allSources,
      IkWorkspaceStrings.connect,
    ]) {
      final rect = tester.getRect(_button(label));
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(320));
      expect(
        tester
            .renderObject<RenderParagraph>(find.text(label).hitTestable())
            .didExceedMaxLines,
        isFalse,
      );
    }
    final row = find.byType(IkMobileSongRow);
    final title = find.descendant(of: row, matching: find.text(_longSong.name));
    await tester.ensureVisible(title);
    final rowTitle = tester.renderObject<RenderParagraph>(title);
    expect(rowTitle.didExceedMaxLines, isFalse);
    expect(
      rowTitle
          .getBoxesForSelection(
            TextSelection(baseOffset: 0, extentOffset: _longSong.name.length),
          )
          .map((box) => box.top)
          .toSet()
          .length,
      greaterThan(1),
    );
    await openPlayer(tester, app, _longSong);
    final pageTitle = find.descendant(
      of: _key('ik-mobile-player-content'),
      matching: find.text(_longSong.name),
    );
    await tester.ensureVisible(pageTitle);
    expect(
      tester.renderObject<RenderParagraph>(pageTitle).didExceedMaxLines,
      isFalse,
    );
    expect(pageTitle.hitTestable(), findsOneWidget);
    expect(_key('ik-mobile-player-seek').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
