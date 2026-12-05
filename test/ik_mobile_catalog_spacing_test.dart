import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/l10n/ik_library_revision_strings.dart';
import 'package:mconnect/l10n/ik_mobile_strings.dart';
import 'package:mconnect/l10n/ik_recommendation_catalog_strings.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/playlist.dart';
import 'package:mconnect/video_app/data/ik_playlist_catalog_provider.dart';
import 'package:mconnect/video_app/data/ik_public_recommendations.dart';
import 'package:mconnect/video_app/data/video_kugou_catalog.dart';

import 'support/ik_desktop_app_fixture.dart';

final _hotTerms = [
  '我们的歌',
  '冰雪奇缘2',
  '张杰',
  '桥边姑娘',
  '星辰大海',
  '哪吒 李宇春',
  '左手指月',
  '邓紫棋',
  '酒醉的蝴蝶',
  '左肩',
  for (var n = 11; n <= 30; n++) '热词$n',
];

class _SearchCatalog extends ExpandedVideoCatalog {
  @override
  Future<List<String>> hotSearch() async => _hotTerms;
}

class _PlaylistCatalog extends Fake implements IkPublicRecommendations {
  @override
  Future<IkPlaylistCatalogBatch> playlists(
    PlatformType platform, {
    int offset = 0,
  }) async => IkPlaylistCatalogBatch(
    platform: platform,
    playlists: [
      for (var i = 0; i < 24; i++)
        Playlist(id: 'space-$i', name: '歌单 $i', platform: platform),
    ],
    source: IkRecommendationCatalogStrings.source(platform),
    rawCount: 24,
    endKnown: true,
  );
}

void main() {
  final app = IkDesktopAppTestEnvironment();
  setUpAll(app.initialize);
  setUp(app.reset);
  tearDown(app.resetPlatform);
  tearDownAll(app.dispose);

  Future<void> mount(
    WidgetTester tester, {
    double width = 360,
    double scale = 1,
  }) async {
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    await app.mount(
      tester,
      mobileExperience: true,
      platform: AppPlatform.android,
      size: Size(width, 640),
      catalog: _SearchCatalog(),
      extraOverrides: [
        ikPlaylistCatalogProvider(PlatformType.netease).overrideWith(
          (ref) => IkPlaylistCatalogNotifier(
            PlatformType.netease,
            _PlaylistCatalog(),
          ),
        ),
      ],
    );
  }

  Finder key(String name) => find.byKey(ValueKey(name));
  final title = find.text(IkRecommendationCatalogStrings.playlists);
  final source = key('ik-catalog-platform-select');
  final expand = find.widgetWithText(
    TextButton,
    IkLibraryRevisionStrings.expandHotSearch,
  );
  final collapse = find.widgetWithText(
    TextButton,
    IkLibraryRevisionStrings.collapseHotSearch,
  );

  Future<void> search(WidgetTester tester) async {
    await tester.tap(key('ik-mobile-nav-1'));
    await pumpIkDesktopApp(tester);
  }

  testWidgets('手机版间距 D1 普通字号首屏真实歌单封面的上沿不超过390dp', (tester) async {
    await mount(tester);
    final first = key('ik-catalog-netease-space-0');
    final y = tester.getTopLeft(first).dy;
    debugPrint('手机排版 首张封面上沿=$y');
    expect(y, lessThanOrEqualTo(390));
    expect(find.text(IkMobileStrings.newSongs).hitTestable(), findsOneWidget);
    expect(find.text(IkMobileStrings.toplists).hitTestable(), findsOneWidget);
  });

  testWidgets('手机版间距 D2 360dp 歌单标题与可操作的来源选择同排', (tester) async {
    await mount(tester);
    final delta = (tester.getCenter(title).dy - tester.getCenter(source).dy)
        .abs();
    debugPrint('手机排版 歌单标题与来源中心纵差=$delta');
    expect(delta, lessThanOrEqualTo(2));
    expect(source.hitTestable(), findsOneWidget);
  });

  testWidgets('手机版间距 两个标题行的最右操作与16dp内容边距对齐', (tester) async {
    await mount(tester);
    final refresh = find.byTooltip(IkRecommendationCatalogStrings.refresh);
    final discoveryEnd = tester.getRect(refresh).right;
    await search(tester);
    final searchEnd = tester.getRect(expand).right;
    debugPrint('手机排版 标题操作右缘=[$discoveryEnd, $searchEnd]');
    expect([discoveryEnd, searchEnd], everyElement(closeTo(344, 1)));
  });

  testWidgets('手机版间距 S1 热搜展开操作同排且可展开、收起30个完整热词', (tester) async {
    await mount(tester);
    await search(tester);
    final heading = find.text(IkLibraryRevisionStrings.hotSearch);
    final delta = (tester.getCenter(expand).dy - tester.getCenter(heading).dy)
        .abs();
    debugPrint('手机排版 热搜与展开中心纵差=$delta');
    expect(delta, lessThanOrEqualTo(2));
    expect(find.byType(ActionChip), findsNWidgets(10));
    expect(tester.getSize(expand).height, greaterThanOrEqualTo(48));
    await tester.tap(expand);
    await pumpIkDesktopApp(tester);
    expect(find.byType(ActionChip), findsNWidgets(30));
    expect(find.text(_hotTerms.last), findsOneWidget);
    await tester.tap(collapse);
    await pumpIkDesktopApp(tester);
    expect(find.byType(ActionChip), findsNWidgets(10));
  });

  testWidgets('手机版间距 S2 搜索热词首行和后续行收紧，十个触面都保留48dp', (tester) async {
    await mount(tester);
    await search(tester);
    final rows = <double>{};
    for (final term in _hotTerms.take(10)) {
      final chip = find.widgetWithText(ActionChip, term);
      final rect = tester.getRect(chip);
      expect(rect.width, greaterThanOrEqualTo(48), reason: term);
      expect(rect.height, greaterThanOrEqualTo(48), reason: term);
      rows.add(rect.top);
    }
    final tops = rows.toList()..sort();
    debugPrint('手机排版 热词各行上沿=$tops');
    expect(tops.first, lessThanOrEqualTo(225));
    expect(tops.length, greaterThan(1));
    for (var i = 1; i < tops.length; i++) {
      expect(tops[i] - tops[i - 1], lessThanOrEqualTo(50));
    }
  });

  testWidgets('手机版间距 320dp双倍字号仍可访问推荐来源和完整热词操作', (tester) async {
    await mount(tester, width: 320, scale: 2);
    for (final control in [
      source,
      find.byTooltip(IkRecommendationCatalogStrings.refresh),
    ]) {
      await tester.ensureVisible(control);
      await tester.pump();
      expect(control.hitTestable(), findsOneWidget);
    }
    await search(tester);
    await tester.ensureVisible(expand);
    await tester.tap(expand);
    await pumpIkDesktopApp(tester);
    final last = find.widgetWithText(ActionChip, _hotTerms.last);
    await tester.ensureVisible(last);
    await tester.pump();
    expect(last.hitTestable(), findsOneWidget);
    expect(tester.getRect(last).right, lessThanOrEqualTo(320));
    expect(tester.takeException(), isNull);
  });
}
