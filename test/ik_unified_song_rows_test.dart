import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/core/database/app_database.dart';
import 'package:mconnect/features/library/presentation/providers/history_provider.dart';
import 'package:mconnect/features/library/presentation/providers/likes_provider.dart';
import 'package:mconnect/features/player/data/playback_keep_alive_service.dart';
import 'package:mconnect/features/player/data/playback_notification_service.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/l10n/ik_alignment_strings.dart';
import 'package:mconnect/l10n/ik_recent_strings.dart';
import 'package:mconnect/l10n/ik_strings.dart';
import 'package:mconnect/l10n/video_strings.dart';
import 'package:mconnect/models/album.dart';
import 'package:mconnect/models/artist.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/ik/ik_recent_page.dart';
import 'package:mconnect/video_app/ik/ik_catalog_pages.dart';
import 'package:mconnect/video_app/ik/ik_song_table.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_scope.dart';

import 'support/content_page_fakes.dart';

const _song = Song(
  id: 'unified-song',
  platform: PlatformType.qq,
  name: '统一歌曲名称',
  artists: [Artist(id: 'artist', name: '独立歌手名称')],
  album: Album(id: 'album', name: '独立专辑名称'),
  duration: Duration(minutes: 3, seconds: 42),
);

void main() {
  for (final width in [320.0, 1200.0]) {
    for (final scale in [1.0, 1.5]) {
      for (final auxiliary in ['none', 'like', 'primary']) {
        testWidgets('桌面操作列连续按钮组 $width/$scale/$auxiliary', (tester) async {
          var likes = 0;
          var extras = 0;
          await _mount(
            tester,
            IkSongTableScope(
              desktopTrackInteraction: true,
              onMenu: (_, _, _) async {},
              child: Column(
                children: [
                  const IkSongTableHeader(),
                  IkSongTableRow(
                    song: _song,
                    index: 0,
                    onPlay: () {},
                    onMore: () {},
                    onLike: auxiliary == 'like' ? () => likes++ : null,
                    primaryAction: auxiliary == 'primary'
                        ? IconButton(
                            tooltip: '下载歌曲',
                            onPressed: () => extras++,
                            icon: const Icon(Icons.download_rounded),
                          )
                        : null,
                  ),
                ],
              ),
            ),
            width: width,
            scale: scale,
          );
          final play = tester.getCenter(find.byTooltip(VideoStrings.play));
          final more = tester.getCenter(find.byTooltip(IkStrings.more));
          final slot = width / scale < 420 ? 40.0 : 48.0;
          expect(
            more.dx - play.dx,
            closeTo(slot * (auxiliary == 'none' ? 1 : 2), .1),
          );
          expect(
            (play.dx + more.dx) / 2,
            closeTo(
              tester.getCenter(find.text(IkAlignmentStrings.actions)).dx,
              .1,
            ),
          );
          expect(find.byTooltip(IkStrings.more).hitTestable(), findsOneWidget);
          if (auxiliary == 'like') {
            await tester.tap(find.byTooltip(VideoStrings.like));
            await tester.pump(const Duration(milliseconds: 400));
            await tester.pumpAndSettle();
            expect(likes, 1);
          }
          if (auxiliary == 'primary') {
            await tester.tap(find.byTooltip('下载歌曲'));
            await tester.pump(const Duration(milliseconds: 400));
            await tester.pumpAndSettle();
            expect(extras, 1);
          }
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  testWidgets('桌面当前曲暂停续播保留进度并遵从跨源匹配', (tester) async {
    final player = _Player();
    const alternate = Song(
      id: 'other-source-current',
      platform: PlatformType.netease,
      name: '统一歌曲名称',
      artists: [Artist(id: 'other-id', name: '独立歌手名称')],
    );
    player.setCurrent(alternate, const Duration(seconds: 37));
    var restarts = 0;
    await _mount(
      tester,
      ProviderScope(
        overrides: [playerProvider.overrideWith((ref) => player)],
        child: IkSongTableScope(
          desktopTrackInteraction: true,
          onMenu: (_, _, _) async {},
          child: IkSongTableRow(
            song: _song,
            index: 0,
            playing: true,
            onPlay: () => restarts++,
            onMore: () {},
          ),
        ),
      ),
    );
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    expect(find.byIcon(Icons.graphic_eq_rounded), findsNothing);
    await tester.tap(find.byTooltip(VideoStrings.play));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(player.toggles, 1);
    expect(restarts, 0);
    expect(player.state.position, const Duration(seconds: 37));
    expect(player.state.currentSong, alternate);
    expect(find.byTooltip(VideoStrings.pause), findsOneWidget);
    expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
    await tester.tap(find.byTooltip(VideoStrings.pause));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(player.toggles, 2);
    expect(player.state.isPlaying, isFalse);
    expect(restarts, 0);
    expect(player.state.position, const Duration(seconds: 37));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('桌面普通行保留双击与独立播放按钮', (tester) async {
    var plays = 0;
    await _mount(
      tester,
      IkSongTableScope(
        desktopTrackInteraction: true,
        onMenu: (_, _, _) async {},
        child: _SongTable(onPlay: () => plays++),
      ),
    );
    await tester.tap(find.text(_song.name));
    await tester.pump(const Duration(milliseconds: 400));
    expect(plays, 0);
    await tester.tap(find.text(_song.name));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text(_song.name));
    await tester.pump();
    expect(plays, 1);
    await tester.tap(find.byTooltip(VideoStrings.play));
    await tester.pumpAndSettle();
    expect(plays, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('新版手机歌曲单击选中双击播放并提供播放按钮', (tester) async {
    var plays = 0;
    await _mount(
      tester,
      IkSongTableScope(
        desktopTrackInteraction: true,
        onMenu: (_, _, _) async {},
        child: IkMobileScope.configured(
          onRecent: () {},
          compactDetails: true,
          refinedPages: true,
          child: _SongTable(onPlay: () => plays++),
        ),
      ),
      width: 390,
    );
    expect(find.byType(IkMobileSongRow), findsOneWidget);
    await tester.tap(find.text(_song.name));
    await tester.pump(const Duration(milliseconds: 400));
    expect(plays, 0);
    expect(find.byTooltip(VideoStrings.play), findsOneWidget);
    await tester.tap(find.text(_song.name));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text(_song.name));
    await tester.pump();
    expect(plays, 1);
    await tester.tap(find.byTooltip(VideoStrings.play));
    await tester.pumpAndSettle();
    expect(plays, 2);
    expect(tester.takeException(), isNull);
  });

  for (final width in [320.0, 390.0]) {
    for (final scale in [1.0, 1.5]) {
      testWidgets('新版手机两种歌曲行选中互斥与菜单不播放 $width/$scale', (tester) async {
        var plays = 0;
        var menus = 0;
        const other = Song(
          id: 'second-mobile-row',
          platform: PlatformType.netease,
          name: '另一个歌曲标题',
          artists: [Artist(id: 'other', name: '第二位歌手')],
        );
        await _mount(
          tester,
          IkMobileScope.configured(
            onRecent: () {},
            compactDetails: true,
            refinedPages: true,
            child: Column(
              children: [
                IkSongTableRow(
                  song: _song,
                  index: 0,
                  onPlay: () => plays++,
                  onMore: () => menus++,
                ),
                IkSongTile(
                  song: other,
                  onTap: () => plays++,
                  onMore: () => menus++,
                ),
              ],
            ),
          ),
          width: width,
          scale: scale,
        );
        bool selected(Song song) => tester
            .widgetList<Semantics>(
              find.descendant(
                of: find.byWidgetPredicate(
                  (widget) => widget is IkMobileSongRow && widget.song == song,
                ),
                matching: find.byType(Semantics),
              ),
            )
            .any((semantics) => semantics.properties.selected == true);
        await tester.tap(find.text(_song.name));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump();
        expect(selected(_song), isTrue);
        expect(selected(other), isFalse);
        await tester.tap(find.text(other.name));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump();
        expect(selected(_song), isFalse);
        expect(selected(other), isTrue);
        expect(plays, 0);
        await tester.longPress(find.text(other.name));
        await tester.pumpAndSettle();
        expect(menus, 1);
        await tester.tap(
          find.byKey(const ValueKey('ik-mobile-song-more-qq-unified-song')),
        );
        await tester.pumpAndSettle();
        expect(menus, 2);
        expect(plays, 0);
        await tester.tap(find.text(other.name));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(find.text(other.name));
        await tester.pumpAndSettle();
        expect(plays, 1);
        expect(
          find.byTooltip(VideoStrings.play).hitTestable(),
          findsNWidgets(2),
        );
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('缺省手机歌曲行保留单击播放和更多', (tester) async {
    var plays = 0;
    await _mount(
      tester,
      IkMobileScope(
        onRecent: () {},
        child: _SongTable(onPlay: () => plays++),
      ),
      width: 390,
    );
    await tester.tap(find.text(_song.name));
    await tester.pump();
    expect(plays, 1);
    expect(find.byTooltip(VideoStrings.play), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('新版手机当前歌曲播放按钮暂停续播保持进度', (tester) async {
    final player = _Player();
    player.setCurrent(_song, const Duration(seconds: 37));
    var restarts = 0;
    await _mount(
      tester,
      ProviderScope(
        overrides: [playerProvider.overrideWith((ref) => player)],
        child: IkMobileScope.configured(
          onRecent: () {},
          compactDetails: true,
          refinedPages: true,
          child: IkSongTableRow(
            song: _song,
            index: 0,
            playing: true,
            onPlay: () => restarts++,
            onMore: () {},
          ),
        ),
      ),
      width: 320,
    );
    await tester.tap(find.byTooltip(VideoStrings.play));
    await tester.pumpAndSettle();
    expect(player.toggles, 1);
    expect(player.state.position, const Duration(seconds: 37));
    expect(find.byTooltip(VideoStrings.pause), findsOneWidget);
    await tester.tap(find.byTooltip(VideoStrings.pause));
    await tester.pumpAndSettle();
    expect(player.toggles, 2);
    expect(player.state.isPlaying, isFalse);
    expect(restarts, 0);
    expect(tester.takeException(), isNull);
  });

  for (final width in [
    320.0,
    419.0,
    420.0,
    459.0,
    460.0,
    559.0,
    560.0,
    759.0,
    760.0,
    899.0,
    900.0,
    1200.0,
  ]) {
    for (final scale in [1.0, 1.5]) {
      testWidgets('统一普通歌曲列边界 $width/$scale', (tester) async {
        await _mount(
          tester,
          const IkSongTableScope(child: _SongTable()),
          width: width,
          scale: scale,
        );
        final available = width / scale;
        expect(find.text('#'), findsNothing);
        expect(find.text('01'), findsNothing);
        expect(
          find.text('歌手'),
          available >= 560 ? findsOneWidget : findsNothing,
        );
        expect(
          find.text('专辑'),
          available >= 760 ? findsOneWidget : findsNothing,
        );
        expect(
          find.text('来源'),
          available >= 900 ? findsOneWidget : findsNothing,
        );
        expect(
          find.text('时长'),
          available >= 460 ? findsOneWidget : findsNothing,
        );
        final title = tester.getRect(find.text(_song.name));
        final artist = tester.getRect(find.text(_song.artistNames));
        if (available >= 560) {
          expect(artist.left, greaterThan(title.right));
          expect((artist.center.dy - title.center.dy).abs(), lessThan(4));
          expect(
            find.text('QQ 音乐'),
            available >= 900 ? findsOneWidget : findsNothing,
          );
        } else {
          expect(artist.top, greaterThanOrEqualTo(title.bottom));
          expect(find.text('QQ 音乐'), findsOneWidget);
        }
        expect(find.byTooltip(IkStrings.more).hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final enabled in <bool?>[null, false]) {
    testWidgets('旧入口与关闭作用域保留序号、副行和更多 $enabled', (tester) async {
      var legacyCalls = 0;
      var scopeCalls = 0;
      final table = _SongTable(onMore: () => legacyCalls++);
      await _mount(
        tester,
        enabled == null
            ? table
            : IkSongTableScope(
                enabled: enabled,
                onMenu: (_, _, _) async => scopeCalls++,
                child: table,
              ),
        width: 700,
      );
      expect(find.text('#'), findsOneWidget);
      expect(find.text('01'), findsOneWidget);
      expect(find.text('歌手'), findsNothing);
      expect(find.text('专辑'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text(_song.artistNames)).dy,
        greaterThan(tester.getBottomLeft(find.text(_song.name)).dy),
      );
      await tester.tap(find.byTooltip(IkStrings.more));
      await _secondaryTap(tester, tester.getCenter(find.text(_song.name)));
      expect(legacyCalls, 1);
      expect(scopeCalls, 0);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('作用域菜单接收准确歌曲及右键/按钮锚点，不误播放', (tester) async {
    final calls = <({Song song, Offset? position})>[];
    var plays = 0;
    var legacyCalls = 0;
    await _mount(
      tester,
      IkSongTableScope(
        onMenu: (context, song, position) async {
          calls.add((song: song, position: position));
        },
        child: _SongTable(onPlay: () => plays++, onMore: () => legacyCalls++),
      ),
    );
    final pointer = tester.getCenter(find.text(_song.name));
    await _secondaryTap(tester, pointer);
    expect(calls, [(song: _song, position: pointer)]);
    expect(plays, 0);
    final moreButton = find.widgetWithIcon(IconButton, Icons.more_horiz);
    final anchor = tester.getBottomRight(moreButton);
    await tester.tap(moreButton);
    await tester.pumpAndSettle();
    expect(calls, [
      (song: _song, position: pointer),
      (song: _song, position: anchor),
    ]);
    expect(legacyCalls, 0);
    expect(plays, 0);
    await tester.tap(find.text(_song.name));
    expect(plays, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('行专属菜单覆盖工作区通用菜单且保留真实锚点', (tester) async {
    var scopeCalls = 0;
    final positions = <Offset?>[];
    await _mount(
      tester,
      IkSongTableScope(
        onMenu: (_, _, _) async => scopeCalls++,
        child: _SongTable(
          onMenu: (_, position) async => positions.add(position),
        ),
      ),
    );
    final pointer = tester.getCenter(find.text(_song.name));
    await _secondaryTap(tester, pointer);
    final moreButton = find.widgetWithIcon(IconButton, Icons.more_horiz);
    final anchor = tester.getBottomRight(moreButton);
    await tester.tap(moreButton);
    expect(positions, [pointer, anchor]);
    expect(scopeCalls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('作用域未注入菜单时右键与更多共用真实歌曲动作', (tester) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final likes = _Likes(database);
    var plays = 0;
    await _mount(
      tester,
      ProviderScope(
        overrides: [likesProvider.overrideWith((ref) => likes)],
        child: IkSongTableScope(child: _SongTable(onPlay: () => plays++)),
      ),
    );
    await _secondaryTap(tester, tester.getCenter(find.text(_song.name)));
    for (final label in ['下一首播放', '添加到歌单', '下载', '喜欢', '复制链接', '分享']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(plays, 0);
    await tester.tap(find.text('喜欢'));
    await tester.pumpAndSettle();
    expect(likes.toggled, [_song]);
    expect(find.text('已添加到我喜欢'), findsOneWidget);
    await tester.tap(find.byTooltip(IkStrings.more));
    await tester.pumpAndSettle();
    expect(find.text('取消喜欢'), findsOneWidget);
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    await tester.tap(find.text(_song.name));
    expect(plays, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('缺省旧入口仍将真实更多按钮上下文交给原回调', (tester) async {
    Offset? anchor;
    var legacyCalls = 0;
    await _mount(
      tester,
      IkSongTableRow(
        song: _song,
        index: 0,
        onPlay: () {},
        onMore: () => legacyCalls++,
        onMoreWithContext: (buttonContext) {
          final button = buttonContext.findRenderObject()! as RenderBox;
          anchor = button.localToGlobal(button.size.bottomRight(Offset.zero));
        },
      ),
    );
    final button = find.widgetWithIcon(IconButton, Icons.more_horiz);
    final expected = tester.getBottomRight(button);
    await tester.tap(button);
    expect(anchor, expected);
    expect(legacyCalls, 0);
    expect(tester.takeException(), isNull);
  });

  for (final enabled in [true, false]) {
    testWidgets('最近播放时间可选隐藏、去重排序及移除菜单 $enabled', (tester) async {
      final database = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(database.close);
      final older = DateTime(2026, 11, 26, 10, 20);
      final newer = DateTime(2026, 11, 27, 11, 30);
      const duplicate = Song(
        id: 'same-recording',
        platform: PlatformType.netease,
        name: '统一歌曲名称',
        artists: [Artist(id: 'other-artist-id', name: '独立歌手名称')],
      );
      const other = Song(
        id: 'other',
        platform: PlatformType.qq,
        name: '另一首歌曲',
        artists: [Artist(id: 'artist', name: '另一位歌手')],
      );
      final history = _History(database, [
        HistoryEntry(song: duplicate, listenedAt: older),
        HistoryEntry(song: other, listenedAt: older),
        HistoryEntry(song: _song, listenedAt: newer),
      ]);
      final player = _Player();
      var genericMenus = 0;
      await _mount(
        tester,
        ProviderScope(
          overrides: [
            historyProvider.overrideWith((ref) => history),
            likesProvider.overrideWith((ref) => _Likes(database)),
            playerProvider.overrideWith((ref) => player),
          ],
          child: IkSongTableScope(
            enabled: enabled,
            onMenu: (_, _, _) async => genericMenus++,
            child: IkRecentPage(
              alignToDesign: true,
              contextActions: true,
              onNavigate: (_) {},
              onMore: (_) {},
            ),
          ),
        ),
      );
      expect(find.byType(IkSongTableRow), findsNWidgets(2));
      expect(
        tester.getTopLeft(find.text(_song.name)).dy,
        lessThan(tester.getTopLeft(find.text(other.name)).dy),
      );
      for (final date in [older, newer]) {
        expect(
          find.text(IkAlignmentStrings.listenedAt(date)),
          enabled ? findsNothing : findsOneWidget,
        );
      }
      await tester.tap(find.text(other.name));
      expect(player.queue, [_song, other]);
      expect(player.startIndex, 1);
      await _secondaryTap(tester, tester.getCenter(find.text(_song.name)));
      expect(find.text(IkRecentStrings.remove), findsOneWidget);
      expect(genericMenus, 0);
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(IkStrings.more).first);
      await tester.pumpAndSettle();
      expect(find.text(IkRecentStrings.remove), findsOneWidget);
      await tester.tap(find.text(IkRecentStrings.remove));
      await tester.pumpAndSettle();
      expect(history.removed, [_song, duplicate]);
      expect(find.byType(IkSongTableRow), findsOneWidget);
      expect(find.text(_song.name), findsNothing);
      expect(find.text(IkRecentStrings.removed), findsOneWidget);
      expect(genericMenus, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}

Future<void> _mount(
  WidgetTester tester,
  Widget child, {
  double width = 1200,
  double scale = 1,
}) async {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(
          size: Size(width, 900),
          textScaler: TextScaler.linear(scale),
        ),
        child: Scaffold(body: child),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _secondaryTap(WidgetTester tester, Offset position) async {
  final gesture = await tester.startGesture(
    position,
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await gesture.up();
  await tester.pumpAndSettle();
}

class _SongTable extends StatelessWidget {
  const _SongTable({this.onMore, this.onPlay, this.onMenu});
  final VoidCallback? onMore, onPlay;
  final Future<void> Function(BuildContext, Offset?)? onMenu;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      const IkSongTableHeader(),
      IkSongTableRow(
        song: _song,
        index: 0,
        onPlay: onPlay ?? () {},
        onMore: onMore ?? () {},
        onMenu: onMenu,
      ),
    ],
  );
}

class _History extends HistoryNotifier {
  _History(AppDatabase database, List<HistoryEntry> entries)
    : super(database.historyDao, database.songsDao) {
    state = HistoryState(entries: entries);
  }
  final removed = <Song>[];

  @override
  Future<void> loadHistory() async {}

  @override
  Future<bool> removeRecentSongsHistory(Iterable<Song> songs) async {
    removed.addAll(songs);
    state = state.copyWith(
      entries: state.entries
          .where((entry) => !removed.contains(entry.song))
          .toList(),
    );
    return true;
  }
}

class _Likes extends LikesNotifier {
  _Likes(AppDatabase database) : super(database.likesDao, database.songsDao);
  final toggled = <Song>[];

  @override
  Future<void> loadLikes() async {}

  @override
  Future<bool> toggleLike(Song song) async {
    toggled.add(song);
    state = state.copyWith(songs: [song]);
    return true;
  }
}

class _Player extends PlayerNotifier {
  _Player()
    : super(
        audioController: IdleAudioController(),
        audioControllerFactory: IdleAudioController.new,
        keepAliveController: const NoopPlaybackKeepAliveController(),
        notificationController: const NoopPlaybackNotificationController(),
        stuckWatchdogInterval: Duration.zero,
        playbackHealthCheckInterval: Duration.zero,
        playbackMemorySaveInterval: Duration.zero,
      );
  List<Song>? queue;
  int? startIndex;
  int toggles = 0;

  void setCurrent(Song song, Duration position) {
    state = state.copyWith(currentSong: song, position: position);
  }

  @override
  Future<void> togglePlay() async {
    toggles++;
    state = state.copyWith(isPlaying: !state.isPlaying);
  }

  @override
  Future<void> playPlaylist(List<Song> songs, {int startIndex = 0}) async {
    queue = songs;
    this.startIndex = startIndex;
  }
}
