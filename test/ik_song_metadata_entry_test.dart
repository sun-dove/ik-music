import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/album/presentation/pages/album_page.dart';
import 'package:mconnect/features/album/presentation/providers/album_provider.dart';
import 'package:mconnect/features/artist/presentation/pages/artist_page.dart';
import 'package:mconnect/features/artist/presentation/providers/artist_provider.dart';
import 'package:mconnect/features/library/presentation/pages/playlist_detail_page.dart';
import 'package:mconnect/features/new_songs/presentation/pages/new_songs_page.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/models/album.dart';
import 'package:mconnect/models/artist.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/data/video_catalog.dart';
import 'package:mconnect/video_app/data/video_kugou_catalog.dart';
import 'package:mconnect/video_app/ik/ik_home_page.dart';
import 'package:mconnect/video_app/ik/ik_library_workspace.dart';
import 'package:mconnect/video_app/ik/ik_recent_page.dart';
import 'package:mconnect/video_app/ik/ik_search_workspace.dart';
import 'package:mconnect/video_app/ik/ik_song_table.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_scope.dart';

import 'support/ik_desktop_app_fixture.dart';

const _song = Song(
  id: 'metadata-entry-song',
  platform: PlatformType.qq,
  name: '真实入口元数据曲目',
  artists: [Artist(id: '歌手/甲?#%+&', name: '入口歌手甲')],
  artistId: '不得替代有效Artist.id',
  album: Album(id: '不得替代有效song.albumId', name: '入口专辑 / Live?#&'),
  albumId: '专辑/乙?#%+&',
  duration: Duration(minutes: 4),
);

Future<void> _drain(WidgetTester tester) async {
  for (var index = 0; index < 4; index++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Finder _row() => find
    .byWidgetPredicate(
      (widget) => widget is IkSongTableRow && widget.song == _song,
    )
    .hitTestable();

Finder _rowText(String value) =>
    find.descendant(of: _row(), matching: find.text(value));

void main() {
  final environment = IkDesktopAppTestEnvironment();
  setUpAll(environment.initialize);
  setUp(environment.reset);
  tearDown(environment.resetPlatform);
  tearDownAll(environment.dispose);

  for (final width in [900.0, 1260.0, 1920.0, 2560.0]) {
    testWidgets('Windows正文在窗口与全屏铺满可用宽度 $width', (tester) async {
      final app = await environment.mount(
        tester,
        likesSongs: const [_song],
        historySongs: const [_song],
        size: Size(width, 900),
      );
      final sidebar = width >= 1100 ? 204.0 : 168.0;
      void expectFullWidth(Type pageType) {
        final page = tester.getRect(find.byType(pageType));
        expect(page.left, closeTo(sidebar, .5), reason: '$pageType 左边距');
        expect(page.right, closeTo(width, .5), reason: '$pageType 右侧无空栏');
      }

      for (final page in [
        IkHomePage,
        IkSearchWorkspace,
        IkLibraryWorkspace,
        IkRecentPage,
      ].indexed) {
        await tester.tap(find.byKey(ValueKey('ik-workspace-nav-${page.$1}')));
        await _drain(tester);
        expectFullWidth(page.$2);
      }
      for (final detail in [
        ('/new-songs', NewSongsPage),
        ('/playlist/qq/width-check?name=全屏歌单', PlaylistDetailPage),
        ('/album/qq/width-check?name=全屏专辑', AlbumPage),
        ('/artist/qq/width-check', ArtistPage),
      ]) {
        unawaited(app.router!.push<void>(detail.$1));
        await _drain(tester);
        await tester.pump(const Duration(milliseconds: 600));
        expectFullWidth(detail.$2);
        app.router!.pop();
        await _drain(tester);
        await tester.pump(const Duration(milliseconds: 600));
      }
      expect(tester.takeException(), isNull);
    });
  }

  for (final entry in ['library', 'recent', 'search']) {
    testWidgets('M05-ENTRY 实际桌面$entry作者专辑路由、返回与播放器隔离', (tester) async {
      final artists = <ArtistKey>[];
      final albums = <AlbumKey>[];
      final catalog = _Catalog();
      final app = await environment.mount(
        tester,
        likesSongs: const [_song],
        historySongs: const [_song],
        catalog: catalog,
        extraOverrides: [
          artistPageProvider.overrideWith((ref, key) async {
            artists.add(key);
            return const ArtistPageData(
              artist: Artist(id: '歌手/甲?#%+&', name: '详情歌手'),
            );
          }),
          albumDetailProvider.overrideWith((ref, key) async {
            albums.add(key);
            return const AlbumDetailData(
              album: Album(id: '专辑/乙?#%+&', name: '详情专辑'),
            );
          }),
        ],
      );
      addTearDown(app.close);
      if (entry == 'search') {
        final search = find.byKey(const ValueKey('ik-workspace-search'));
        await tester.enterText(search, '元数据关键词');
        await tester.testTextInput.receiveAction(TextInputAction.search);
      } else {
        await tester.tap(
          find.byKey(
            ValueKey('ik-workspace-nav-${entry == 'library' ? 2 : 3}'),
          ),
        );
      }
      await _drain(tester);
      expect(_row(), findsOneWidget);
      final list = switch (entry) {
        'library' => find.byType(IkLibraryWorkspace),
        'recent' => find.byType(IkRecentPage),
        _ => find.byType(IkSearchWorkspace),
      };
      final listElement = tester.element(list);
      final before = app.container.read(playerProvider);
      app.player.clearCalls();
      final queryCount = catalog.queries.length;

      await tester.tap(_rowText(_song.artists.single.name));
      await _drain(tester);
      expect(app.player.calls, isEmpty, reason: '实际入口不能将作者导航冒泡成播放。');
      expect(app.player.seeks, isEmpty);
      expect(app.container.read(playerProvider), same(before));
      expect(find.byType(ArtistPage), findsOneWidget);
      expect(artists, [(platform: PlatformType.qq, artistId: '歌手/甲?#%+&')]);
      final artistPage = tester.widget<ArtistPage>(find.byType(ArtistPage));
      expect(artistPage.platform, PlatformType.qq);
      expect(artistPage.artistId, '歌手/甲?#%+&');

      app.router!.pop();
      await _drain(tester);
      expect(tester.element(list), same(listElement));
      expect(_row(), findsOneWidget);
      expect(catalog.queries, hasLength(queryCount));
      if (entry == 'search') {
        expect(
          tester
              .widget<TextField>(
                find.byKey(const ValueKey('ik-workspace-search')),
              )
              .controller!
              .text,
          '元数据关键词',
        );
      }

      await tester.tap(_rowText(_song.album!.name));
      await _drain(tester);
      expect(find.byType(AlbumPage), findsOneWidget);
      final albumPage = tester.widget<AlbumPage>(find.byType(AlbumPage));
      expect(albumPage.platform, PlatformType.qq);
      expect(albumPage.albumId, '专辑/乙?#%+&');
      expect(albumPage.albumName, _song.album!.name);
      expect(albums, [(platform: PlatformType.qq, albumId: '专辑/乙?#%+&')]);
      expect(app.player.calls, isEmpty);
      expect(app.container.read(playerProvider), same(before));

      app.router!.pop();
      await _drain(tester);
      expect(tester.element(list), same(listElement));
      await tester.tap(_rowText(_song.name));
      await _drain(tester);
      expect(app.player.playlistCalls, hasLength(1));
      expect(app.player.playlistCalls.single.songs, const [_song]);
      expect(app.player.playlistCalls.single.startIndex, 0);
      expect(app.player.seeks, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  for (final key in [LogicalKeyboardKey.space, LogicalKeyboardKey.enter]) {
    testWidgets('M05-ENTRY 实际桌面链接${key.keyLabel}导航不触发全局播放器', (tester) async {
      final player = RecordingDesktopPlayer()
        ..publish(
          const PlayerState(
            currentSong: _song,
            playlist: [_song],
            currentIndex: 0,
            position: Duration(minutes: 1),
            duration: Duration(minutes: 4),
          ),
        );
      final app = await environment.mount(
        tester,
        likesSongs: const [_song],
        player: player,
        extraOverrides: [
          artistPageProvider.overrideWith(
            (ref, key) async => const ArtistPageData(
              artist: Artist(id: '歌手/甲?#%+&', name: '详情歌手'),
            ),
          ),
          albumDetailProvider.overrideWith(
            (ref, key) async => const AlbumDetailData(
              album: Album(id: '专辑/乙?#%+&', name: '详情专辑'),
            ),
          ),
        ],
      );
      addTearDown(app.close);
      await tester.tap(find.byKey(const ValueKey('ik-workspace-nav-2')));
      await _drain(tester);
      final listElement = tester.element(find.byType(IkLibraryWorkspace));
      final before = app.container.read(playerProvider);
      for (final artist in [true, false]) {
        final text = _rowText(
          artist ? _song.artists.single.name : _song.album!.name,
        );
        expect(text, findsOneWidget);
        final focus = Focus.of(tester.element(text));
        focus.requestFocus();
        await tester.pump();
        expect(focus.hasPrimaryFocus, isTrue);
        player.clearCalls();
        await tester.sendKeyEvent(key);
        await _drain(tester);
        expect(player.calls, isEmpty);
        expect(player.seeks, isEmpty);
        expect(app.container.read(playerProvider), same(before));
        expect(find.byType(artist ? ArtistPage : AlbumPage), findsOneWidget);
        expect(app.router!.state.uri.pathSegments, [
          artist ? 'artist' : 'album',
          'qq',
          artist ? '歌手/甲?#%+&' : '专辑/乙?#%+&',
        ]);
        if (artist) {
          final page = tester.widget<ArtistPage>(find.byType(ArtistPage));
          expect(page.platform, PlatformType.qq);
          expect(page.artistId, '歌手/甲?#%+&');
        } else {
          final page = tester.widget<AlbumPage>(find.byType(AlbumPage));
          expect(page.platform, PlatformType.qq);
          expect(page.albumId, '专辑/乙?#%+&');
          expect(page.albumName, _song.album!.name);
          expect(
            app.router!.state.uri.queryParameters['name'],
            _song.album!.name,
          );
        }
        app.router!.pop();
        await _drain(tester);
        expect(
          tester.element(find.byType(IkLibraryWorkspace)),
          same(listElement),
        );
      }
      expect(tester.takeException(), isNull);
    });
  }

  for (final mobile in [false, true]) {
    testWidgets('M05-ENTRY ${mobile ? '手机' : '旧桌面'}默认不注入元数据跳转', (tester) async {
      final app = await environment.mount(
        tester,
        mobileExperience: mobile,
        platform: mobile ? AppPlatform.android : AppPlatform.windows,
        quickExperienceRefinements: mobile,
        likesSongs: const [_song],
      );
      addTearDown(app.close);
      await tester.tap(
        find.byKey(ValueKey(mobile ? 'ik-mobile-nav-2' : 'ik-workspace-nav-2')),
      );
      await _drain(tester);
      final text = find
          .descendant(
            of: find.byType(IkLibraryWorkspace),
            matching: find.text(_song.artists.single.name),
          )
          .hitTestable();
      expect(text, findsOneWidget);
      expect(
        find.ancestor(
          of: text,
          matching: find.byWidgetPredicate(
            (widget) => widget is Semantics && widget.properties.link == true,
          ),
        ),
        findsNothing,
      );
      if (mobile) {
        expect(find.byType(IkMobileSongRow).hitTestable(), findsOneWidget);
      }
      app.player.clearCalls();
      await tester.tap(text);
      await _drain(tester);
      expect(find.byType(ArtistPage), findsNothing);
      expect(find.byType(AlbumPage), findsNothing);
      expect(app.player.playlistCalls, hasLength(1));
      expect(app.player.seeks, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }
}

class _Catalog extends ExpandedVideoCatalog {
  final queries = <({PlatformType platform, String query, int page})>[];

  @override
  Future<List<String>> hotSearch() async => const [];

  @override
  Future<VideoPage> search(
    PlatformType platform,
    String query, {
    int page = 1,
    int limit = 30,
  }) async {
    queries.add((platform: platform, query: query, page: page));
    return VideoPage(
      songs: platform == PlatformType.qq ? const [_song] : const [],
      page: page,
      hasMore: false,
      total: platform == PlatformType.qq ? 1 : 0,
    );
  }
}
