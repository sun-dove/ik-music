import 'dart:ui' show SemanticsAction;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mconnect/l10n/ik_strings.dart';
import 'package:mconnect/l10n/video_strings.dart';
import 'package:mconnect/models/album.dart';
import 'package:mconnect/models/artist.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/ik/ik_song_table.dart';
import 'package:mconnect/video_app/ik/ik_workspace_theme.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_scope.dart';
import 'package:mconnect/video_app/ui/video_theme.dart';

const _rowKey = ValueKey('metadata-link-song-row');
const _title = '元数据导航验收曲目';
const _artistName = '歌手甲';
const _albumName = '专辑甲';

Song _song({
  PlatformType platform = PlatformType.qq,
  List<Artist> artists = const [Artist(id: 'artist-own', name: _artistName)],
  String? artistId = 'song-artist-fallback',
  Album? album = const Album(id: 'album-own', name: _albumName),
  String? albumId = 'song-album-preferred',
}) => Song(
  id: 'metadata-link-song',
  platform: platform,
  name: _title,
  artists: artists,
  artistId: artistId,
  album: album,
  albumId: albumId,
  duration: const Duration(minutes: 3),
);

Future<void> _drain(WidgetTester tester) async {
  await tester.pumpAndSettle(
    const Duration(milliseconds: 50),
    EnginePhase.sendSemanticsUpdate,
    const Duration(seconds: 2),
  );
}

void main() {
  for (final platform in [
    PlatformType.qq,
    PlatformType.netease,
    PlatformType.kugou,
  ]) {
    testWidgets('M05 歌手使用自身ID、专辑使用歌曲ID且不触发行播放 ${platform.name}', (
      tester,
    ) async {
      final app = await _mount(tester, song: _song(platform: platform));
      final element = tester.element(find.byKey(_rowKey));
      await tester.tap(find.text(_artistName));
      await _drain(tester);
      expect(app.plays, 0, reason: '点击歌手是详情导航，不是父歌曲行播放。');
      expect(app.visits, [
        (kind: 'artist', platform: platform.name, id: 'artist-own', name: null),
      ]);
      app.router.pop();
      await _drain(tester);
      expect(tester.element(find.byKey(_rowKey)), same(element));
      await tester.tap(find.text(_albumName));
      await _drain(tester);
      expect(app.plays, 0);
      expect(app.visits.last, (
        kind: 'album',
        platform: platform.name,
        id: 'song-album-preferred',
        name: _albumName,
      ));
      app.router.pop();
      await _drain(tester);
      await tester.tap(find.text(_title));
      await tester.pump();
      expect(app.plays, 1);
      expect(app.visits, hasLength(2));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('M05 多歌手按各自ID分别导航且主ID不套给缺ID歌手', (tester) async {
    final app = await _mount(
      tester,
      song: _song(
        artists: const [
          Artist(id: 'first-id', name: '第一歌手'),
          Artist(id: '', name: '缺ID歌手'),
          Artist(id: 'third-id', name: '第三歌手'),
        ],
      ),
    );
    for (final entry in [('第一歌手', 'first-id'), ('第三歌手', 'third-id')]) {
      await tester.tap(find.text(entry.$1));
      await _drain(tester);
      expect(app.plays, 0);
      expect(app.visits.last.id, entry.$2);
      app.router.pop();
      await _drain(tester);
    }
    final missing = find.text('缺ID歌手');
    expect(missing, findsOneWidget);
    expect(_localLink(missing), findsNothing);
    await tester.tap(missing);
    await tester.pump();
    expect(app.visits.map((visit) => visit.id), ['first-id', 'third-id']);
    expect(app.plays, 1, reason: '无ID文字仍属于既有可播放歌曲行。');
    expect(tester.takeException(), isNull);
  });

  testWidgets('M05 单一歌手无自身ID时才回退歌曲artistId', (tester) async {
    final app = await _mount(
      tester,
      song: _song(
        artists: const [Artist(id: '  ', name: _artistName)],
      ),
    );
    await tester.tap(find.text(_artistName));
    await _drain(tester);
    expect(app.plays, 0);
    expect(app.visits.single.id, 'song-artist-fallback');
    expect(tester.takeException(), isNull);
  });

  testWidgets('M05 空白歌曲albumId回退Album.id且保留专辑名称', (tester) async {
    final app = await _mount(tester, song: _song(albumId: '  '));
    await tester.tap(find.text(_albumName));
    await _drain(tester);
    expect(app.plays, 0);
    expect(app.visits.single, (
      kind: 'album',
      platform: 'qq',
      id: 'album-own',
      name: _albumName,
    ));
    expect(tester.takeException(), isNull);
  });

  testWidgets('M05 特殊ID与专辑名经路径片段和查询参数往返无损', (tester) async {
    const artistId = '歌手/甲 ?#%+&';
    const albumId = '专辑/乙 ?#%+&';
    const albumName = '夏日 / Live? #1 & 再见';
    final app = await _mount(
      tester,
      song: _song(
        artists: const [Artist(id: artistId, name: _artistName)],
        albumId: albumId,
        album: const Album(id: 'unused', name: albumName),
      ),
    );
    await tester.tap(find.text(_artistName));
    await _drain(tester);
    expect(app.plays, 0);
    expect(app.visits.single.id, artistId);
    app.router.pop();
    await _drain(tester);
    await tester.tap(find.text(albumName));
    await _drain(tester);
    expect(app.visits.last.id, albumId);
    expect(app.visits.last.name, albumName);
    expect(app.plays, 0);
    expect(tester.takeException(), isNull);
  });

  for (final entry in [
    (name: 'local', song: _song(platform: PlatformType.local)),
    (
      name: 'missing',
      song: _song(
        artists: const [Artist(id: '  ', name: _artistName)],
        artistId: ' ',
        album: const Album(id: ' ', name: _albumName),
        albumId: '',
      ),
    ),
  ]) {
    testWidgets('M05 本地或全部缺ID仍为纯文字并保持整行播放 ${entry.name}', (tester) async {
      final app = await _mount(tester, song: entry.song);
      for (final name in [_artistName, _albumName]) {
        final text = find.text(name);
        expect(text, findsOneWidget);
        expect(_localLink(text), findsNothing);
        await tester.tap(text);
        await tester.pump();
      }
      expect(app.visits, isEmpty);
      expect(app.plays, 2);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('M05 空歌手列表和无专辑不伪造可点击元数据', (tester) async {
    final app = await _mount(
      tester,
      song: _song(artists: const [], album: null),
    );
    expect(find.text(_artistName), findsNothing);
    expect(find.text(_albumName), findsNothing);
    await tester.tap(find.text(_title));
    expect(app.plays, 1);
    expect(app.visits, isEmpty);
    expect(tester.takeException(), isNull);
  });

  for (final sizing in [
    (width: 320.0, scale: 1.0),
    (width: 420.0, scale: 1.5),
    (width: 900.0, scale: 1.0),
    (width: 1600.0, scale: 2.0),
  ]) {
    testWidgets('M05 窄宽和大字歌手链接可点且原列边界不变 ${sizing.width}/${sizing.scale}', (
      tester,
    ) async {
      final app = await _mount(
        tester,
        song: _song(),
        width: sizing.width,
        scale: sizing.scale,
      );
      final showAlbum = sizing.width / sizing.scale >= 760;
      expect(find.text(_albumName), showAlbum ? findsOneWidget : findsNothing);
      expect(find.text('01'), findsNothing);
      final name = find.text(_artistName);
      expect(name.hitTestable(), findsOneWidget);
      final bounds = tester.getRect(name);
      expect(bounds.left, greaterThanOrEqualTo(0));
      expect(bounds.right, lessThanOrEqualTo(sizing.width));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(1, 1));
      await mouse.moveTo(tester.getCenter(name));
      await tester.pump(const Duration(milliseconds: 50));
      expect(app.visits, isEmpty);
      expect(app.plays, 0);
      expect(tester.takeException(), isNull);
      await mouse.removePointer();
      await tester.tap(name);
      await _drain(tester);
      expect(app.plays, 0);
      expect(app.visits.single.kind, 'artist');
      expect(tester.takeException(), isNull);
    });
  }

  for (final target in [_artistName, _albumName]) {
    for (final key in [LogicalKeyboardKey.enter, LogicalKeyboardKey.space]) {
      testWidgets('M05 元数据独立焦点键盘激活零父播放 $target/${key.keyLabel}', (
        tester,
      ) async {
        final app = await _mount(tester, song: _song());
        final text = find.text(target);
        final link = _localLink(text);
        expect(link, findsOneWidget, reason: '文字需有独立链接语义而非仅父歌曲按钮。');
        final handle = tester.ensureSemantics();
        try {
          final data = tester.getSemantics(link).getSemanticsData();
          expect(data.hasAction(SemanticsAction.tap), isTrue);
          Focus.of(tester.element(text)).requestFocus();
          await tester.pump();
          expect(Focus.of(tester.element(text)).hasFocus, isTrue);
          await tester.sendKeyEvent(key);
          await _drain(tester);
          expect(app.plays, 0);
          expect(app.visits, hasLength(1));
          expect(
            app.visits.single.kind,
            target == _artistName ? 'artist' : 'album',
          );
          expect(tester.takeException(), isNull);
        } finally {
          handle.dispose();
        }
      });
    }
  }

  testWidgets('M05 链接右键、更多与收藏保持原回调且不触发导航或播放', (tester) async {
    final app = await _mount(tester, song: _song());
    for (final target in [_artistName, _albumName]) {
      final point = tester.getCenter(find.text(target));
      await tester.tapAt(
        point,
        buttons: kSecondaryMouseButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      expect(app.menus.last.position, point);
      expect(app.menus.last.song, app.song);
    }
    await tester.tap(find.byTooltip(IkStrings.more));
    await tester.tap(find.byTooltip(VideoStrings.like));
    await tester.pump();
    expect(app.menus, hasLength(3));
    expect(app.likes, 1);
    expect(app.plays, 0);
    expect(app.visits, isEmpty);
    expect(app.legacyMore, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('M05 从详情返回保留同一列表实例与滚动位置', (tester) async {
    final app = await _mount(tester, song: _song(), scrolling: true);
    app.scroll.jumpTo(260);
    await tester.pump();
    final element = tester.element(find.byKey(_rowKey));
    final pixels = app.scroll.position.pixels;
    await tester.tap(find.text(_artistName));
    await _drain(tester);
    expect(app.visits, hasLength(1));
    expect(app.plays, 0);
    app.router.pop();
    await _drain(tester);
    expect(tester.element(find.byKey(_rowKey)), same(element));
    expect(app.scroll.position.pixels, pixels);
    expect(find.text(_artistName).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final mode in ['no-scope', 'disabled', 'legacy-callbacks', 'mobile']) {
    testWidgets('M05 旧默认与手机保持纯文字和原歌曲动作 $mode', (tester) async {
      final app = await _mount(tester, song: _song(), mode: mode);
      final name = find.text(_artistName);
      expect(name, findsOneWidget);
      expect(_localLink(name), findsNothing);
      await tester.tap(name);
      await tester.pump();
      expect(app.plays, 1);
      expect(app.visits, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }
}

Finder _localLink(Finder text) => find.ancestor(
  of: text,
  matching: find.byWidgetPredicate(
    (widget) => widget is Semantics && widget.properties.link == true,
  ),
);

Future<_Harness> _mount(
  WidgetTester tester, {
  required Song song,
  double width = 1200,
  double scale = 1,
  String mode = 'linked',
  bool scrolling = false,
}) async {
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1;
  final app = _Harness(song, mode, scrolling);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    app.router.dispose();
    app.scroll.dispose();
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  await tester.pumpWidget(
    MaterialApp.router(
      theme: IkWorkspaceTheme.aligned(VideoTheme.light),
      routerConfig: app.router,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
    ),
  );
  await _drain(tester);
  return app;
}

class _Harness {
  _Harness(this.song, this.mode, this.scrolling) {
    router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (context, state) => _home()),
        for (final kind in ['artist', 'album'])
          GoRoute(
            path: '/$kind/:platform/:id',
            builder: (context, state) {
              final visit = (
                kind: kind,
                platform: state.pathParameters['platform']!,
                id: state.pathParameters['id']!,
                name: state.uri.queryParameters['name'],
              );
              if (visits.isEmpty || visits.last != visit) visits.add(visit);
              return Scaffold(
                appBar: AppBar(title: Text('详情 $kind')),
                body: Text('${visit.platform}/${visit.id}/${visit.name}'),
              );
            },
          ),
      ],
    );
  }

  final Song song;
  final String mode;
  final bool scrolling;
  final scroll = ScrollController();
  late final GoRouter router;
  final visits = <({String kind, String platform, String id, String? name})>[];
  final menus = <({Song song, Offset? position})>[];
  int plays = 0;
  int likes = 0;
  int legacyMore = 0;

  Widget _home() {
    final row = IkSongTableRow(
      key: _rowKey,
      song: song,
      index: 0,
      onPlay: () => plays++,
      onMore: () => legacyMore++,
      onLike: () => likes++,
      cover: const SizedBox(width: 40, height: 40),
    );
    Widget body = scrolling
        ? ListView(
            controller: scroll,
            children: [
              const SizedBox(height: 300),
              row,
              const SizedBox(height: 1800),
            ],
          )
        : Align(alignment: Alignment.topCenter, child: row);
    if (mode != 'no-scope') {
      body = IkSongTableScope(
        enabled: mode != 'disabled',
        onMenu: (context, selected, position) async {
          menus.add((song: selected, position: position));
        },
        onArtist: mode == 'linked'
            ? (context, selected, id) => context.push(
                Uri(pathSegments: ['', 'artist', selected.platform.name, id])
                    .toString(),
              )
            : null,
        onAlbum: mode == 'linked'
            ? (context, selected, id) => context.push(
                Uri(
                  pathSegments: ['', 'album', selected.platform.name, id],
                  queryParameters: {'name': selected.album?.name ?? ''},
                ).toString(),
              )
            : null,
        child: body,
      );
    }
    if (mode == 'mobile') body = IkMobileScope(onRecent: () {}, child: body);
    return Scaffold(body: body);
  }
}
