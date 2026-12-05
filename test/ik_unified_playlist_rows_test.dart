import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/core/database/app_database.dart';
import 'package:mconnect/features/download/data/download_task_store.dart';
import 'package:mconnect/features/download/presentation/providers/download_provider.dart';
import 'package:mconnect/features/library/data/my_playlists_repository.dart';
import 'package:mconnect/features/library/presentation/pages/playlist_detail_page.dart';
import 'package:mconnect/features/library/presentation/providers/likes_provider.dart';
import 'package:mconnect/features/library/presentation/providers/my_playlists_provider.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/l10n/app_localizations.dart';
import 'package:mconnect/l10n/video_strings.dart';
import 'package:mconnect/models/album.dart';
import 'package:mconnect/models/artist.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/playlist.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/platform/base/music_platform.dart';
import 'package:mconnect/platform/base/platform_registry.dart';
import 'package:mconnect/video_app/ik/ik_workspace_theme.dart';
import 'package:mconnect/video_app/ik/ik_song_table.dart';
import 'package:mconnect/video_app/ik/ik_workspace.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_scope.dart';
import 'package:mconnect/video_app/ui/video_shell.dart';
import 'package:mconnect/video_app/ui/playlist_artwork.dart';
import 'package:mconnect/video_app/ui/video_theme.dart';

import 'support/content_page_fakes.dart';

const _songs = [
  Song(
    id: 'unified-first',
    name: '第一首统一曲目',
    platform: PlatformType.qq,
    artists: [Artist(id: 'artist-first', name: '第一位歌手')],
    album: Album(id: 'album-first', name: '第一张专辑'),
    duration: Duration(seconds: 192),
  ),
  Song(
    id: 'unified-second',
    name: '第二首统一曲目',
    platform: PlatformType.qq,
    artists: [Artist(id: 'artist-second', name: '第二位歌手')],
    album: Album(id: 'album-second', name: '第二张专辑'),
    duration: Duration(seconds: 248),
  ),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final font = Platform.environment['IK_CAPTURE_UI_FONT'];
    if (font == null) return;
    final data = ByteData.sublistView(await File(font).readAsBytes());
    for (final family in [
      'sans-serif',
      'Roboto',
      'Ahem',
      'Microsoft YaHei UI',
    ]) {
      await (FontLoader(family)..addFont(Future.value(data))).load();
    }
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  testWidgets('新版手机平台歌单单击选中双击播放并显示封面', (tester) async {
    final fixture = _Fixture();
    await fixture.mount(tester, width: 390, mobile: true);
    expect(find.byType(PlaylistArtwork), findsOneWidget);
    await tester.tap(find.text(_songs[1].name));
    await tester.pump(const Duration(milliseconds: 400));
    expect(fixture.player.played, isEmpty);
    expect(find.byType(IkMobileSongRow), findsNWidgets(_songs.length));
    expect(
      find.descendant(
        of: find.byType(IkMobileSongRow),
        matching: find.byType(VideoCover),
      ),
      findsNWidgets(_songs.length),
    );
    await tester.tap(find.text(_songs[1].name));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text(_songs[1].name));
    await tester.pumpAndSettle();
    expect(fixture.player.played, _songs);
    expect(fixture.player.startIndex, 1);
    expect(find.byType(PlaylistDetailPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final width in [320.0, 390.0]) {
    for (final scale in [1.0, 1.5]) {
      testWidgets('新版手机平台歌单播放键和多选入口 $width/$scale', (tester) async {
        final fixture = _Fixture();
        await fixture.mount(tester, width: width, scale: scale, mobile: true);
        final row = find.byWidgetPredicate(
          (widget) => widget is IkMobileSongRow && widget.song == _songs[1],
        );
        await tester.tap(
          find.descendant(of: row, matching: find.byTooltip(VideoStrings.play)),
        );
        await tester.pumpAndSettle();
        expect(fixture.player.played, _songs);
        expect(fixture.player.startIndex, 1);
        fixture.player.played = [];
        await tester.longPress(find.text(_songs[1].name));
        await tester.pumpAndSettle();
        expect(find.byType(Checkbox), findsNWidgets(_songs.length));
        expect(find.text('已选 1 首'), findsOneWidget);
        await tester.tap(find.text(_songs.first.name));
        await tester.pumpAndSettle();
        expect(find.text('已选 2 首'), findsOneWidget);
        expect(fixture.player.played, isEmpty);
        await tester.tap(find.byTooltip('退出多选'));
        await tester.pumpAndSettle();
        expect(find.byType(IkMobileSongRow), findsNWidgets(_songs.length));
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('新版手机自建歌单保留拖动与筛选后准确播放起点', (tester) async {
    final fixture = _Fixture();
    await fixture.mount(tester, width: 390, mobile: true, local: true);
    expect(find.byType(ReorderableDragStartListener), findsNWidgets(2));
    await tester.enterText(find.byType(TextField), _songs[1].name);
    await tester.pumpAndSettle();
    expect(find.text(_songs.first.name), findsNothing);
    await tester.tap(find.text(_songs[1].name).last);
    await tester.pump(const Duration(milliseconds: 400));
    expect(fixture.player.played, isEmpty);
    await tester.tap(find.text(_songs[1].name).last);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text(_songs[1].name).last);
    await tester.pumpAndSettle();
    expect(fixture.player.played, _songs);
    expect(fixture.player.startIndex, 1);
    expect(tester.takeException(), isNull);
  });

  for (final unified in [true, false]) {
    testWidgets('歌单统一列：${unified ? '移除序号' : '旧入口保留序号'}', (tester) async {
      final fixture = _Fixture();
      await fixture.mount(tester, unified: unified);
      expect(find.text('#'), unified ? findsNothing : findsOneWidget);
      expect(find.text('01'), unified ? findsNothing : findsOneWidget);
      expect(find.text('02'), unified ? findsNothing : findsOneWidget);
      expect(find.text('歌手'), findsOneWidget);
      for (final song in _songs) {
        final title = tester.getRect(find.text(song.name));
        final artist = tester.getRect(find.text(song.artistNames));
        expect(artist.left, greaterThan(title.right));
        expect((title.center.dy - artist.center.dy).abs(), lessThan(4));
      }
      expect(find.text('来源'), unified ? findsOneWidget : findsNothing);
      expect(tester.takeException(), isNull);
      await _capture(tester, unified ? '歌单-1200-统一列' : '歌单-1200-旧入口');
    });
  }

  for (final width in [390.0, 720.0, 960.0]) {
    testWidgets('歌单统一列：${width.toInt()}宽与大字保留歌手及准确播放起点', (tester) async {
      final fixture = _Fixture();
      final scale = width == 960 ? 1.5 : 1.0;
      await fixture.mount(tester, width: width, scale: scale);
      final title = tester.getRect(find.text(_songs[1].name));
      final artist = tester.getRect(find.text(_songs[1].artistNames));
      if ((width - 48) / scale >= 560) {
        expect(artist.left, greaterThan(title.right));
        expect((artist.center.dy - title.center.dy).abs(), lessThan(4));
      } else {
        expect(artist.top, greaterThan(title.top));
      }
      expect(find.text('01'), findsNothing);
      expect(find.text('02'), findsNothing);
      await _capture(tester, '歌单-${width.toInt()}-$scale');
      await tester.tap(find.text(_songs[1].name));
      await tester.pump();
      expect(
        fixture.player.played.map((song) => song.id),
        _songs.map((song) => song.id),
      );
      expect(fixture.player.startIndex, 1);
      expect(tester.takeException(), isNull);
    });
  }

  for (final width in [900.0, 1260.0, 1920.0]) {
    testWidgets('歌单正文统一边距且宽屏适度收拢 $width', (tester) async {
      final fixture = _Fixture();
      await fixture.mount(tester, width: width, boundedWorkspace: true);
      final page = tester.getRect(find.byType(PlaylistDetailPage));
      final sidebar = width >= 1100 ? 204.0 : 168.0;
      expect(page.width, lessThanOrEqualTo(1400));
      expect(page.left, closeTo(sidebar, .5));
      expect(page.width, closeTo((width - sidebar).clamp(0, 1400), .5));
      final heading = tester.getRect(find.text('歌曲'));
      final actions = tester.getRect(find.byTooltip('歌曲操作').first);
      expect(heading.left, closeTo(page.left + 24, .5));
      expect(actions.right, lessThanOrEqualTo(page.right - 24));
      final artist = find.text(_songs.first.artistNames);
      if (page.width - 48 >= 560) {
        expect(
          tester.getTopLeft(artist).dx,
          closeTo(tester.getTopLeft(find.text('歌手')).dx, .5),
        );
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('歌单统一列：工作区作用域显式开启，缺省构造仍能统一', (tester) async {
    final fixture = _Fixture();
    await fixture.mount(tester, unified: false, scope: true);
    expect(find.text('#'), findsNothing);
    expect(find.text('01'), findsNothing);
    expect(find.text('来源'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('歌单统一列：右键准确歌曲不播放，下一首使用同一曲目', (tester) async {
    final fixture = _Fixture();
    await fixture.mount(tester);
    final pointer = tester.getCenter(find.text(_songs[1].name));
    await tester.tapAt(
      pointer,
      buttons: kSecondaryMouseButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(fixture.player.played, isEmpty);
    expect(find.text('下一首播放'), findsOneWidget);
    expect(find.text('添加到歌单'), findsOneWidget);
    await tester.tap(find.text('下一首播放'));
    await tester.pumpAndSettle();
    expect(fixture.player.queued.single.id, _songs[1].id);
    expect(fixture.player.played, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('歌单统一列：本机拖动手柄、多选与菜单取消仍可用', (tester) async {
    final fixture = _Fixture();
    await fixture.mount(tester, local: true);
    expect(
      find.byType(ReorderableDragStartListener),
      findsNWidgets(_songs.length),
    );
    expect(find.text('01'), findsNothing);
    await tester.longPress(find.text(_songs[1].name));
    await tester.pumpAndSettle();
    expect(find.byType(Checkbox), findsNWidgets(_songs.length));
    expect(find.text('已选 1 首'), findsOneWidget);
    await tester.tap(find.byTooltip('退出多选'));
    await tester.pumpAndSettle();
    expect(
      find.byType(ReorderableDragStartListener),
      findsNWidgets(_songs.length),
    );
    await tester.tap(find.byTooltip('歌曲操作').first);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('第一首统一曲目'), findsOneWidget);
    expect(fixture.player.played, isEmpty);
    expect(tester.takeException(), isNull);
  });
}

class _Fixture {
  final platform = _PlaylistPlatform();
  final player = _RecordingPlayer();
  final database = AppDatabase.forTesting(NativeDatabase.memory());

  Future<void> mount(
    WidgetTester tester, {
    double width = 1200,
    double scale = 1,
    bool unified = true,
    bool local = false,
    bool scope = false,
    bool boundedWorkspace = false,
    bool mobile = false,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 900);
    PlatformRegistry.register(platform);
    final likes = _MemoryLikes(database);
    final theme = IkWorkspaceTheme.aligned(VideoTheme.light);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          playerProvider.overrideWith((ref) => player),
          likesProvider.overrideWith((ref) => likes),
          downloadProvider.overrideWith(
            (ref) => DownloadNotifier(
              initialState: const DownloadState(),
              taskStore: const NoopDownloadTaskStore(),
            ),
          ),
          myPlaylistsProvider.overrideWith(
            (ref) => MyPlaylistsNotifier(repository: _PlaylistRepository()),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: const [Locale('zh')],
          theme: Platform.environment['IK_CAPTURE_UI_FONT'] == null
              ? theme
              : theme.copyWith(
                  appBarTheme: theme.appBarTheme.copyWith(
                    titleTextStyle: theme.appBarTheme.titleTextStyle?.copyWith(
                      fontFamily: 'Microsoft YaHei UI',
                    ),
                  ),
                ),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: mobile
                ? IkMobileScope.configured(
                    onRecent: () {},
                    compactDetails: true,
                    refinedPages: true,
                    child: child!,
                  )
                : child!,
          ),
          home: IkSongTableScope(
            enabled: scope,
            child: RepaintBoundary(
              key: const ValueKey('unified-playlist-capture'),
              child: Builder(
                builder: (context) {
                  final page = PlaylistDetailPage(
                    platform: local ? PlatformType.local : PlatformType.qq,
                    playlistId: 'unified-list',
                    playlistName: '统一歌单',
                    desktopTable: !mobile,
                    unifiedSongRows: unified,
                  );
                  return boundedWorkspace
                      ? IkDesktopWorkspace(
                          index: 2,
                          onSelect: (_) {},
                          onAccount: () {},
                          pages: List.filled(5, const SizedBox.shrink()),
                          playbackBar: const SizedBox(height: 80),
                          routeBody: page,
                          showRouteBody: true,
                          routeContentMaxWidth: 1400,
                        )
                      : page;
                },
              ),
            ),
          ),
        ),
      ),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await database.close();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpAndSettle();
  }
}

Future<void> _capture(WidgetTester tester, String name) async {
  final path = Platform.environment['IK_CAPTURE_UI_DIR'];
  if (path == null) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('unified-playlist-capture')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final directory = Directory(path);
      await directory.create(recursive: true);
      await File('${directory.path}/$name.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

class _PlaylistPlatform extends MusicPlatform {
  @override
  PlatformType get platformType => PlatformType.qq;
  @override
  String get platformName => 'QQ音乐';
  @override
  bool get isLoggedIn => false;
  @override
  Future<List<Song>> getPlaylistDetail(String playlistId) async => _songs;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecordingPlayer extends PlayerNotifier {
  _RecordingPlayer() : super(audioController: IdleAudioController());
  List<Song> played = [];
  int? startIndex;
  final queued = <Song>[];
  @override
  Future<void> playPlaylist(List<Song> songs, {int startIndex = 0}) async {
    played = List.of(songs);
    this.startIndex = startIndex;
  }

  @override
  void playNext(Song song) => queued.add(song);
  @override
  Future<void> playSong(Song song) async => queued.add(song);
}

class _MemoryLikes extends LikesNotifier {
  _MemoryLikes(AppDatabase database)
    : super(database.likesDao, database.songsDao);
  @override
  Future<void> loadLikes() async {}
}

class _PlaylistRepository extends MyPlaylistsRepository {
  @override
  Future<List<Playlist>> getPlaylists() async => const [];
  @override
  Future<List<Song>> getSongs(String playlistId) async => _songs;
}
