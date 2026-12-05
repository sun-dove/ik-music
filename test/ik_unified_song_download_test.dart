import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/core/share/song_actions.dart';
import 'package:mconnect/core/utils/snackbar_helper.dart';
import 'package:mconnect/features/download/data/download_task_store.dart';
import 'package:mconnect/features/download/domain/entities/download_task.dart';
import 'package:mconnect/features/download/presentation/providers/download_provider.dart';
import 'package:mconnect/features/download/presentation/providers/download_quality_provider.dart';
import 'package:mconnect/features/player/data/playback_keep_alive_service.dart';
import 'package:mconnect/features/player/data/playback_notification_service.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/l10n/app_localizations.dart';
import 'package:mconnect/l10n/ik_alignment_strings.dart';
import 'package:mconnect/models/artist.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/ik/ik_download_submission.dart';

import 'support/content_page_fakes.dart';

const _song = Song(
  id: 'unified-download',
  platform: PlatformType.qq,
  name: '下载反馈验收歌曲',
  artists: [Artist(id: 'artist', name: '验收歌手')],
);

void main() {
  for (final status in [
    DownloadStatus.waiting,
    DownloadStatus.downloading,
    DownloadStatus.paused,
  ]) {
    testWidgets('统一下载已有 ${status.name} 不重复启动或误报新增', (tester) async {
      final downloads = _Downloads(tasks: [_task(status)]);
      final fixture = await _mount(tester, downloads: downloads);
      await _chooseDownload(tester);
      expect(downloads.starts, isEmpty);
      expect(fixture.downloadCalls, 1);
      expect(find.text('已有 1 首'), findsOneWidget);
      expect(find.textContaining('已开始下载'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('统一下载立即失败提示提交失败', (tester) async {
    final downloads = _Downloads(failImmediately: true);
    final fixture = await _mount(tester, downloads: downloads);
    await _chooseDownload(tester);
    expect(downloads.starts, [(song: _song, quality: AudioLevel.medium)]);
    expect(fixture.downloadCalls, 1);
    expect(find.text('提交失败 1 首'), findsOneWidget);
    expect(find.textContaining('已开始下载'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('统一下载等待真实任务恢复后再判重', (tester) async {
    final store = _DeferredStore();
    final downloads = _Downloads(store: store);
    await _mount(tester, downloads: downloads);
    await _chooseDownload(tester);
    final startsBeforeReady = List.of(downloads.starts);
    store.restored.complete([_task(DownloadStatus.paused)]);
    await tester.pumpAndSettle();
    expect(startsBeforeReady, isEmpty);
    expect(downloads.starts, isEmpty);
    expect(find.text('已有 1 首'), findsOneWidget);
    expect(find.textContaining('已开始下载'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('统一下载沿当前下载音质提交且仅反馈一次', (tester) async {
    final downloads = _Downloads();
    final fixture = await _mount(
      tester,
      downloads: downloads,
      quality: AudioLevel.lossless,
    );
    await _chooseDownload(tester);
    expect(downloads.starts, [(song: _song, quality: AudioLevel.lossless)]);
    expect(fixture.downloadCalls, 1);
    expect(find.text('新增 1 首'), findsOneWidget);
    expect(find.textContaining('已开始下载'), findsNothing);
    expect(find.byType(SnackBar), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('统一下载旧失败任务保留请求重试分类', (tester) async {
    final downloads = _Downloads(tasks: [_task(DownloadStatus.failed)]);
    await _mount(tester, downloads: downloads);
    await _chooseDownload(tester);
    expect(downloads.starts, [(song: _song, quality: AudioLevel.medium)]);
    expect(find.text('已请求重试 1 首'), findsOneWidget);
    expect(find.textContaining('已开始下载'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('旧默认菜单下载提示和音质保持原行为', (tester) async {
    final downloads = _Downloads();
    final fixture = await _mount(tester, downloads: downloads, legacy: true);
    await _chooseDownload(tester);
    expect(downloads.starts, [(song: _song, quality: AudioLevel.medium)]);
    expect(fixture.downloadCalls, 0);
    expect(find.textContaining('已开始下载：${_song.name}'), findsOneWidget);
    expect(find.text('新增 1 首'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('统一下载回调异常反馈失败且不落旧默认动作', (tester) async {
    final downloads = _Downloads();
    final fixture = await _mount(
      tester,
      downloads: downloads,
      failCallback: true,
    );
    await _chooseDownload(tester);
    expect(downloads.starts, isEmpty);
    expect(fixture.downloadCalls, 1);
    expect(find.textContaining('操作失败'), findsOneWidget);
    expect(find.textContaining('已开始下载'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final mode in ['cancel', 'local', 'completed', 'next', 'extra']) {
    testWidgets('统一下载回调不影响其他菜单路径 $mode', (tester) async {
      final downloads = _Downloads();
      final fixture = await _mount(
        tester,
        downloads: downloads,
        isLocal: mode == 'local',
        isDownloaded: mode == 'completed',
      );
      await tester.tap(find.text('打开歌曲菜单'));
      await tester.pumpAndSettle();
      if (mode == 'local') {
        expect(find.text('下载'), findsNothing);
      } else if (mode == 'completed') {
        expect(find.text('已下载'), findsOneWidget);
        await tester.tap(find.text('已下载'));
      } else if (mode == 'next') {
        await tester.tap(find.text('下一首播放'));
      } else if (mode == 'extra') {
        await tester.tap(find.text('验收附加动作'));
      } else {
        await tester.tapAt(const Offset(4, 4));
      }
      await tester.pumpAndSettle();
      expect(downloads.starts, isEmpty);
      expect(fixture.downloadCalls, 0);
      expect(fixture.player.played, mode == 'next' ? [_song] : isEmpty);
      expect(fixture.extraCalls, mode == 'extra' ? 1 : 0);
      expect(tester.takeException(), isNull);
    });
  }
}

Future<void> _chooseDownload(WidgetTester tester) async {
  await tester.tap(find.text('打开歌曲菜单'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('下载'));
  await tester.pumpAndSettle();
}

DownloadTask _task(DownloadStatus status) => DownloadTask(
  id: DownloadTask.buildId(_song, AudioLevel.medium),
  song: _song,
  quality: AudioLevel.medium,
  status: status,
  createdAt: DateTime(2026, 11, 27),
);

Future<_Fixture> _mount(
  WidgetTester tester, {
  required _Downloads downloads,
  AudioLevel quality = AudioLevel.medium,
  bool legacy = false,
  bool failCallback = false,
  bool isLocal = false,
  bool isDownloaded = false,
}) async {
  final fixture = _Fixture(downloads, quality, failCallback);
  tester.view.physicalSize = const Size(1000, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        downloadProvider.overrideWith((ref) => downloads),
        downloadQualityProvider.overrideWithValue((platform) => quality),
        playerProvider.overrideWith((ref) => fixture.player),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: const [Locale('zh')],
        home: Consumer(
          builder: (context, ref, _) {
            ref.watch(downloadProvider);
            ref.watch(playerProvider);
            return Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () async {
                    final extras = [
                      SongMenuExtraAction(
                        label: '验收附加动作',
                        icon: Icons.info_outline,
                        onSelected: () async {
                          fixture.extraCalls++;
                          return const SongActionResult();
                        },
                      ),
                    ];
                    if (legacy) {
                      await showSongActionsMenuAt(
                        context,
                        ref,
                        song: _song,
                        isLocal: isLocal,
                        isDownloaded: isDownloaded,
                        extraActions: extras,
                      );
                    } else {
                      await showSongActionsMenuAtWithDownload(
                        context,
                        ref,
                        song: _song,
                        onDownload: () => fixture.download(context),
                        isLocal: isLocal,
                        isDownloaded: isDownloaded,
                        extraActions: extras,
                      );
                    }
                  },
                  child: const Text('打开歌曲菜单'),
                ),
              ),
            );
          },
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return fixture;
}

class _Fixture {
  _Fixture(this.downloads, this.quality, this.failCallback);
  final _Downloads downloads;
  final AudioLevel quality;
  final bool failCallback;
  final player = _Player();
  int downloadCalls = 0, extraCalls = 0;

  Future<void> download(BuildContext context) async {
    downloadCalls++;
    if (failCallback) throw StateError('下载回调异常');
    final report = await submitIkDownloads(
      songs: [_song],
      qualityFor: (_) => quality,
      readTasks: () => downloads.tasks,
      start: downloads.startDownload,
      ready: downloads.ready,
    );
    if (!context.mounted) return;
    showInfoSnackBar(
      context,
      IkAlignmentStrings.submission(
        added: report.added,
        existing: report.existing,
        retried: report.retried,
        failed: report.failed,
      ),
    );
  }
}

class _Downloads extends DownloadNotifier {
  _Downloads({
    List<DownloadTask> tasks = const [],
    DownloadTaskStore? store,
    this.failImmediately = false,
  }) : super(
         initialState: store == null ? DownloadState(tasks: tasks) : null,
         taskStore: store ?? const NoopDownloadTaskStore(),
         policy: () => const DownloadQueuePolicy(autoRetry: false),
       );

  final bool failImmediately;
  final starts = <({Song song, AudioLevel quality})>[];
  List<DownloadTask> get tasks => state.tasks;

  @override
  Future<void> startDownload(Song song, AudioLevel quality) async {
    starts.add((song: song, quality: quality));
    final id = DownloadTask.buildId(song, quality);
    final existing = state.tasks.where((task) => task.id == id).firstOrNull;
    if (existing != null && existing.status != DownloadStatus.failed) return;
    state = state.copyWith(
      tasks: [
        ...state.tasks.where((task) => task.id != id),
        DownloadTask(
          id: id,
          song: song,
          quality: quality,
          status: failImmediately
              ? DownloadStatus.failed
              : DownloadStatus.waiting,
          createdAt: DateTime(2026, 11, 27),
        ),
      ],
    );
  }
}

class _DeferredStore implements DownloadTaskStore {
  final restored = Completer<List<DownloadTask>>();
  @override
  Future<List<DownloadTask>> load() => restored.future;
  @override
  Future<void> save(List<DownloadTask> tasks) async {}
}

class _Player extends PlayerNotifier {
  _Player()
    : super(
        audioController: IdleAudioController(),
        keepAliveController: const NoopPlaybackKeepAliveController(),
        notificationController: const NoopPlaybackNotificationController(),
        stuckWatchdogInterval: Duration.zero,
        playbackHealthCheckInterval: Duration.zero,
        playbackMemorySaveInterval: Duration.zero,
      );
  final played = <Song>[];
  @override
  Future<void> playSong(Song song) async => played.add(song);
}
