import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/features/download/data/download_task_store.dart';
import 'package:mconnect/features/download/domain/entities/download_task.dart';
import 'package:mconnect/features/download/presentation/providers/download_provider.dart';
import 'package:mconnect/features/download/presentation/widgets/download_button.dart';
import 'package:mconnect/features/toplist/presentation/widgets/ranked_song_tile.dart';
import 'package:mconnect/l10n/app_localizations.dart';
import 'package:mconnect/l10n/ik_strings.dart';
import 'package:mconnect/models/album.dart';
import 'package:mconnect/models/artist.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/models/toplist.dart';
import 'package:mconnect/video_app/ik/ik_song_table.dart';
import 'package:mconnect/video_app/ik/ik_workspace_theme.dart';
import 'package:mconnect/video_app/ui/video_theme.dart';

import 'support/content_page_fakes.dart';

const _song = Song(
  id: 'ranking-song',
  platform: PlatformType.qq,
  name: '排行歌曲名称',
  artists: [Artist(id: 'ranking-artist', name: '排行歌手名称')],
  album: Album(id: 'ranking-album', name: '排行专辑名称'),
  duration: Duration(minutes: 3, seconds: 25),
);

void main() {
  for (final width in [320.0, 608.0, 948.0, 1200.0]) {
    for (final scale in [1.0, 1.5]) {
      testWidgets('排行统一歌曲列保留名次涨跌 $width/$scale', (tester) async {
        await _mount(tester, width: width, scale: scale);
        expect(find.byType(IkSongTableRow), findsOneWidget);
        expect(find.text('7'), findsOneWidget);
        expect(find.text('3'), findsOneWidget);
        expect(find.byIcon(Icons.arrow_drop_up), findsOneWidget);
        expect(find.text('01'), findsNothing);
        final title = tester.getRect(find.text(_song.name));
        final artist = tester.getRect(find.text(_song.artistNames));
        final available = (width - 48) / scale;
        if (available >= 560) {
          expect(artist.left, greaterThan(title.right));
          expect((artist.center.dy - title.center.dy).abs(), lessThan(4));
        } else {
          expect(artist.top, greaterThanOrEqualTo(title.bottom));
        }
        expect(
          find.text('排行专辑名称'),
          available >= 760 ? findsOneWidget : findsNothing,
        );
        expect(find.byType(DownloadButton), findsOneWidget);
        expect(find.byTooltip(IkStrings.more).hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final movement in [
    (change: -123, isNew: false, value: null, label: '123'),
    (change: 0, isNew: false, value: null, label: '—'),
    (change: null, isNew: true, value: null, label: '新'),
    (change: null, isNew: false, value: '123456.789%', label: '123456.789%'),
  ]) {
    testWidgets('窄窗大字完整保留排行信息 ${movement.label}', (tester) async {
      await _mount(
        tester,
        width: 320,
        scale: 1.5,
        ranked: RankedSong(
          song: _song,
          rank: 7,
          rankChange: movement.change,
          isNew: movement.isNew,
          rankValue: movement.value,
        ),
      );
      expect(find.byType(IkSongTableRow), findsOneWidget);
      final label = find.text(movement.label);
      expect(label, findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(label);
      expect(paragraph.didExceedMaxLines, isFalse);
      expect(tester.getRect(label).left, greaterThanOrEqualTo(0));
      expect(tester.getRect(label).right, lessThanOrEqualTo(320));
      expect(find.byTooltip(IkStrings.more).hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('未提供涨跌时不生成占位信息', (tester) async {
    await _mount(tester, ranked: const RankedSong(song: _song, rank: 7));
    expect(find.byType(IkSongTableRow), findsOneWidget);
    expect(find.byType(RankMovementBadge), findsNothing);
    expect(find.text('7'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('统一排行右键和更多共用曲目锚点且不误播放', (tester) async {
    final menus = <({Song song, Offset? position})>[];
    var plays = 0;
    await _mount(
      tester,
      onPlay: () => plays++,
      onMenu: (context, song, position) async =>
          menus.add((song: song, position: position)),
    );
    final pointer = tester.getCenter(find.text(_song.name));
    await tester.tapAt(
      pointer,
      buttons: kSecondaryMouseButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(menus, [(song: _song, position: pointer)]);
    expect(plays, 0);
    final more = find.widgetWithIcon(IconButton, Icons.more_horiz);
    final anchor = tester.getBottomRight(more);
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(menus, [
      (song: _song, position: pointer),
      (song: _song, position: anchor),
    ]);
    expect(plays, 0);
    await tester.tap(find.text(_song.name));
    expect(plays, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('统一排行保留下载音质选择和长按离线缓存', (tester) async {
    final downloads = _RecordingDownloads();
    var plays = 0;
    registerFake(FakeContentPlatform(type: PlatformType.qq));
    await _mount(tester, downloads: downloads, onPlay: () => plays++);
    expect(find.byType(IkSongTableRow), findsOneWidget);
    await tester.tap(find.byIcon(Icons.file_download_outlined));
    await tester.pumpAndSettle();
    final quality = AudioLevel.medium.displayNameFor(PlatformType.qq);
    expect(find.text(quality), findsOneWidget);
    await tester.tap(find.text(quality));
    await tester.pumpAndSettle();
    expect(downloads.started, [(song: _song, quality: AudioLevel.medium)]);
    expect(plays, 0);
    await tester.longPress(find.byIcon(Icons.file_download_outlined));
    await tester.pumpAndSettle();
    expect(downloads.cached, [(song: _song, quality: AudioLevel.low)]);
    expect(plays, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('统一排行保留下载进度和暂停', (tester) async {
    final task = DownloadTask(
      id: 'ranking-download',
      song: _song,
      quality: AudioLevel.low,
      status: DownloadStatus.downloading,
      progress: .42,
      createdAt: DateTime(2026, 11, 27),
    );
    final downloads = _RecordingDownloads(tasks: [task]);
    var plays = 0;
    await _mount(tester, downloads: downloads, onPlay: () => plays++);
    expect(find.byType(IkSongTableRow), findsOneWidget);
    expect(
      tester
          .widget<CircularProgressIndicator>(
            find.byType(CircularProgressIndicator),
          )
          .value,
      .42,
    );
    await tester.tap(find.byIcon(Icons.pause));
    expect(downloads.paused, ['ranking-download']);
    expect(plays, 0);
    expect(tester.takeException(), isNull);
  });

  for (final enabled in <bool?>[null, false]) {
    testWidgets('旧排行保持副行下载和长按菜单 $enabled', (tester) async {
      var menus = 0;
      await _mount(
        tester,
        enabled: enabled,
        onMenu: (_, _, _) async => menus++,
      );
      expect(find.byType(IkSongTableRow), findsNothing);
      expect(
        find.text('${_song.artistNames} · ${_song.album!.name}'),
        findsOneWidget,
      );
      expect(find.text('7'), findsOneWidget);
      expect(find.text('3'), findsOneWidget);
      expect(find.byType(DownloadButton), findsOneWidget);
      expect(find.byTooltip(IkStrings.more), findsNothing);
      await tester.tap(
        find.text(_song.name),
        buttons: kSecondaryMouseButton,
        kind: PointerDeviceKind.mouse,
      );
      expect(menus, 0);
      await tester.longPress(find.text(_song.name));
      await tester.pumpAndSettle();
      expect(find.text('下一首播放'), findsOneWidget);
      expect(find.text('添加到歌单'), findsOneWidget);
      expect(menus, 0);
      expect(tester.takeException(), isNull);
    });
  }
}

Future<void> _mount(
  WidgetTester tester, {
  double width = 1200,
  double scale = 1,
  bool? enabled = true,
  RankedSong ranked = const RankedSong(song: _song, rank: 7, rankChange: 3),
  _RecordingDownloads? downloads,
  VoidCallback? onPlay,
  Future<void> Function(BuildContext, Song, Offset?)? onMenu,
}) async {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  final page = Scaffold(
    body: SingleChildScrollView(
      child: RankedSongTile(
        ranked: ranked,
        accent: Colors.teal,
        onTap: onPlay ?? () {},
      ),
    ),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        downloadProvider.overrideWith(
          (ref) => downloads ?? _RecordingDownloads(),
        ),
      ],
      child: MaterialApp(
        theme: IkWorkspaceTheme.aligned(VideoTheme.light),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: const [Locale('zh')],
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: enabled == null
            ? page
            : IkSongTableScope(
                enabled: enabled,
                onMenu: onMenu ?? (_, _, _) async {},
                child: page,
              ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

class _RecordingDownloads extends DownloadNotifier {
  _RecordingDownloads({List<DownloadTask> tasks = const []})
    : super(
        initialState: DownloadState(tasks: tasks),
        taskStore: const NoopDownloadTaskStore(),
      );

  final started = <({Song song, AudioLevel quality})>[];
  final cached = <({Song song, AudioLevel quality})>[];
  final paused = <String>[];

  @override
  Future<bool> checkVipForDownload(Song song, AudioLevel quality) async => true;

  @override
  Future<void> startDownload(Song song, AudioLevel quality) async {
    started.add((song: song, quality: quality));
  }

  @override
  Future<CacheEnqueueReport> cacheSongs(
    List<Song> songs, {
    required AudioLevel quality,
  }) async {
    cached.addAll(songs.map((song) => (song: song, quality: quality)));
    return CacheEnqueueReport(queued: songs.length);
  }

  @override
  void pauseDownload(String taskId) => paused.add(taskId);
}
