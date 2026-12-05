import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/features/album/presentation/pages/album_page.dart';
import 'package:mconnect/features/artist/presentation/pages/artist_page.dart';
import 'package:mconnect/features/download/data/download_task_store.dart';
import 'package:mconnect/features/download/presentation/providers/download_provider.dart';
import 'package:mconnect/features/download/presentation/widgets/download_button.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/features/toplist/presentation/widgets/ranked_song_tile.dart';
import 'package:mconnect/l10n/app_localizations.dart';
import 'package:mconnect/l10n/ik_strings.dart';
import 'package:mconnect/models/album.dart';
import 'package:mconnect/models/artist.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/models/toplist.dart';
import 'package:mconnect/video_app/ik/ik_song_table.dart';
import 'package:mconnect/video_app/ik/ik_workspace_theme.dart';
import 'package:mconnect/video_app/ui/video_theme.dart';

import 'support/content_page_fakes.dart';

final _songs = [
  song(
    'detail-first',
    PlatformType.qq,
    name: '详情第一曲',
    artist: '第一位歌手',
    trackNumber: 1,
  ),
  song(
    'detail-second',
    PlatformType.qq,
    name: '详情第二曲',
    artist: '第二位歌手',
    trackNumber: 2,
  ),
];

void main() {
  for (final page in ['album', 'artist']) {
    testWidgets('$page 统一列与右键更多同一曲目，点击保持列表起点', (tester) async {
      final player = _RecordingPlayer();
      final menus = <({Song song, Offset? position})>[];
      registerFake(
        FakeContentPlatform(
          type: PlatformType.qq,
          album: const Album(id: 'detail-album', name: '详情专辑'),
          albumSongs: _songs,
          artist: const Artist(id: 'detail-artist', name: '详情歌手'),
          artistTopSongs: _songs,
        ),
      );
      await _mount(
        tester,
        player: player,
        onMenu: (context, selected, position) async =>
            menus.add((song: selected, position: position)),
        child: page == 'album'
            ? const AlbumPage(
                platform: PlatformType.qq,
                albumId: 'detail-album',
              )
            : const ArtistPage(
                platform: PlatformType.qq,
                artistId: 'detail-artist',
              ),
      );
      expect(find.byType(IkSongTableRow), findsNWidgets(2));
      expect(find.byType(DownloadButton), findsNWidgets(2));
      expect(find.text('01'), findsNothing);
      final row = find.ancestor(
        of: find.text('详情第二曲'),
        matching: find.byType(IkSongTableRow),
      );
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      final pointer = tester.getCenter(find.text('详情第二曲'));
      await tester.tapAt(
        pointer,
        buttons: kSecondaryMouseButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(menus.single.song.id, 'detail-second');
      expect(menus.single.position, pointer);
      expect(player.played, isEmpty);
      await tester.tap(
        find.descendant(of: row, matching: find.byTooltip(IkStrings.more)),
      );
      await tester.pumpAndSettle();
      expect(menus.last.song.id, 'detail-second');
      expect(menus.length, 2);
      await tester.tap(find.text('详情第二曲'));
      await tester.pumpAndSettle();
      expect(
        player.played.map((value) => value.id),
        _songs.map((value) => value.id),
      );
      expect(player.startIndex, 1);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('榜单保留名次涨跌，右键和更多准确且不播放', (tester) async {
    final player = _RecordingPlayer();
    final menus = <Song>[];
    await _mount(
      tester,
      player: player,
      onMenu: (context, selected, position) async => menus.add(selected),
      child: Scaffold(
        body: RankedSongTile(
          ranked: RankedSong(song: _songs[1], rank: 7, rankChange: 3),
          accent: Colors.teal,
          onTap: () => player.playPlaylist(_songs, startIndex: 1),
        ),
      ),
    );
    expect(find.text('7'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    await tester.tap(
      find.text('详情第二曲'),
      buttons: kSecondaryMouseButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(menus.single.id, 'detail-second');
    expect(player.played, isEmpty);
    await tester.tap(find.byTooltip(IkStrings.more));
    await tester.pumpAndSettle();
    expect(menus.map((value) => value.id), ['detail-second', 'detail-second']);
    expect(find.text('7'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _mount(
  WidgetTester tester, {
  required Widget child,
  required _RecordingPlayer player,
  required Future<void> Function(BuildContext, Song, Offset?) onMenu,
}) async {
  tester.view.physicalSize = const Size(1200, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        playerProvider.overrideWith((ref) => player),
        downloadProvider.overrideWith(
          (ref) => DownloadNotifier(
            initialState: const DownloadState(),
            taskStore: const NoopDownloadTaskStore(),
          ),
        ),
      ],
      child: Consumer(
        builder: (context, ref, _) {
          ref.watch(playerProvider);
          return MaterialApp(
            theme: IkWorkspaceTheme.aligned(VideoTheme.light),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: const [Locale('zh')],
            home: IkSongTableScope(onMenu: onMenu, child: child),
          );
        },
      ),
    ),
  );
  await tester.pumpAndSettle();
}

class _RecordingPlayer extends PlayerNotifier {
  _RecordingPlayer() : super(audioController: IdleAudioController());
  List<Song> played = [];
  int? startIndex;
  @override
  Future<void> playPlaylist(List<Song> songs, {int startIndex = 0}) async {
    played = List.of(songs);
    this.startIndex = startIndex;
  }
}
