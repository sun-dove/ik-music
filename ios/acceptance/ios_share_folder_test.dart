import 'dart:io';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:mconnect/features/download/data/download_directory_service.dart';
import 'package:mconnect/features/download/data/download_task_store.dart';
import 'package:mconnect/features/download/domain/entities/download_failure.dart';
import 'package:mconnect/features/download/domain/entities/download_task.dart';
import 'package:mconnect/features/download/presentation/providers/download_provider.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/core/share/deep_link_service.dart';
import 'package:mconnect/core/transfer/transfer_providers.dart';
import 'package:mconnect/features/local_music/data/local_music_repository.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/models/artist.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/video_app/ik/ik_link_runtime.dart';
import 'package:mconnect/video_app/ios/ios_local_music_picker.dart';
import 'package:mconnect/video_app/ios/ios_download_folders.dart';
import 'package:mconnect/video_app/ios/ios_share_inbox.dart';
import 'package:mconnect/video_app/ios/ios_ui_capabilities.dart';

const files = MethodChannel('app.videomusic.player/files');

class _Scanner implements LocalMusicScanner {
  final roots = <String>[];
  @override
  Future<LocalMusicScanResult> scanDirectory(String path) async {
    roots.add(path);
    return LocalMusicScanResult(songs: const [], rootPath: path);
  }
}

class _NoLinks implements LinkSource {
  @override
  Future<Uri?> initialLink() async => null;
  @override
  Stream<Uri> links() => const Stream.empty();
}

class _SilentPlayer extends StateNotifier<PlayerState>
    implements PlayerNotifier {
  _SilentPlayer() : super(const PlayerState());
  final played = <Song>[];
  @override
  Future<void> playSong(Song song) async => played.add(song);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(files, null));

  test('选择、取消、换目录和重启保留任务目标；授权失效后可重试并离线播放', () async {
    final root = await Directory.systemTemp.createTemp(
      'luk-ios-download-gate-',
    );
    Hive.init(root.path);
    final settings = await Hive.openBox('ios_download_folder_gate');
    addTearDown(() async {
      await Hive.close();
      await root.delete(recursive: true);
    });
    final folders = IosDownloadFolders(settings);
    var choice = 'A', expired = false, failWrite = true, requests = 0;
    final published = <String>[];
    messenger.setMockMethodCallHandler(files, (call) async {
      switch (call.method) {
        case 'pickDownloadFolder':
          return choice.isEmpty ? null : {'id': choice, 'name': '目录$choice'};
        case 'checkDownloadFolder':
          if (expired) {
            throw PlatformException(code: 'permission', message: '请重新选择目录A');
          }
          return null;
        case 'publishDownload':
          final args = call.arguments as Map;
          if (failWrite) {
            throw PlatformException(code: 'write', message: '文件提供者写入失败');
          }
          expect(await File(args['source'] as String).readAsBytes(), [
            1,
            2,
            3,
            4,
          ]);
          published.add(args['id'] as String);
          return {'bytes': 4, 'name': args['name']};
        default:
          fail('未知下载目录调用 ${call.method}');
      }
    });
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests++;
            handler.resolve(
              Response<ResponseBody>(
                requestOptions: options,
                data: ResponseBody.fromBytes([1, 2, 3, 4], 200),
                statusCode: 200,
                headers: Headers.fromMap({
                  'content-length': ['4'],
                }),
              ),
            );
          },
        ),
      );
    final manager = IosDownloadManager(
      folders: folders,
      supportDirectory: root,
      directoryService: DownloadDirectoryService(
        defaultRootProvider: () async => root,
      ),
      dio: dio,
      freeSpaceProbe: (_) async => null,
      urlResolver: (_, _) async => 'https://example.invalid/synthetic',
    );
    final queue = ProviderContainer(
      overrides: [
        downloadProvider.overrideWith(
          (_) => DownloadNotifier(
            manager: manager,
            initialState: const DownloadState(),
          ),
        ),
      ],
    );
    addTearDown(queue.dispose);
    final downloads = queue.read(downloadProvider.notifier);
    const song = Song(
      id: '1',
      platform: PlatformType.netease,
      name: '合成下载',
      artists: [Artist(id: 'a', name: '样例')],
      duration: Duration(seconds: 1),
    );
    downloads.pauseQueue();
    await folders.pick();
    await downloads.startDownload(song, AudioLevel.low);
    final task = queue.read(downloadProvider).tasks.single;
    expect(task.destinationId, 'A');
    expect(DownloadTask.fromJson(task.toJson())!.destinationId, 'A');
    final old = DownloadTask.fromJson(
      Map.of(task.toJson())..remove('destinationId'),
    )!;
    expect(old.toJson().containsKey('destinationId'), isFalse);
    choice = '';
    expect(await folders.pick(), isFalse);
    expect(folders.id, 'A');
    choice = 'B';
    await folders.pick();
    expect(IosDownloadFolders(settings).id, 'B');
    await folders.reset();
    expect(folders.id, isNull);
    expired = true;
    var result = await manager.download(task).last;
    expect(result.failure?.kind, DownloadFailureKind.storagePermission);
    expect(requests, 0);
    expired = false;
    result = await manager.download(task).last;
    expect(result.failure?.kind, DownloadFailureKind.disk);
    expect(requests, 1);
    failWrite = false;
    result = await manager.download(task).last;
    expect(result.completed, isTrue);
    expect(requests, 1);
    expect(published, ['A']);
    final done = task.copyWith(
      status: DownloadStatus.completed,
      filePath: () => result.filePath,
    );
    await HiveDownloadTaskStore().save([done]);
    final reopened = ProviderContainer(
      overrides: [
        downloadProvider.overrideWith(
          (_) => DownloadNotifier(taskStore: HiveDownloadTaskStore()),
        ),
      ],
    );
    addTearDown(reopened.dispose);
    final restored = reopened.read(downloadProvider.notifier);
    await restored.ready;
    expect(reopened.read(downloadProvider).tasks.single.destinationId, 'A');
    expect(await File((await restored.localFilePathFor(song))!).readAsBytes(), [
      1,
      2,
      3,
      4,
    ]);
    await folders.pick();
    expect(folders.id, 'B');
    for (final legacy in [old, old.copyWith(isOfflineCache: true)]) {
      final privateDownload = await manager.download(legacy).last;
      expect(privateDownload.completed, isTrue);
      expect(privateDownload.filePath, contains('downloads'));
      expect(await File(privateDownload.filePath!).readAsBytes(), [1, 2, 3, 4]);
    }
    expect(published, ['A']);
  });

  test('通过同一扫描器接收旧文件与授权目录；取消或授权失效保留已导入文件', () async {
    final root = await Directory.systemTemp.createTemp(
      'lukmusic-ios-folder-gate-',
    );
    addTearDown(() => root.delete(recursive: true));
    final source = File('${root.path}/fixture.mp3');
    await source.writeAsBytes([1, 2, 3]);
    final scanner = _Scanner();
    final picker = IosFolderMusicPicker(
      scanner,
      documentsDirectory: () async => root,
      selectFiles: () async => FilePickerResult([
        PlatformFile(name: 'fixture.mp3', size: 3, path: source.path),
      ]),
    );
    var allow = false;
    var expired = false;
    messenger.setMockMethodCallHandler(files, (call) async {
      expect(call.arguments, containsAll(['mp3', 'lrc']));
      if (call.method == 'pickFolder') return allow ? true : null;
      expect(call.method, 'rescanFolder');
      if (expired) throw PlatformException(code: 'files', message: '请重新授权');
      return null;
    });
    final imported = await picker.pickAndScanDirectory();
    expect(await picker.pickFolder(), isNull);
    expect(scanner.roots, [imported!.selectedDirectory]);
    allow = true;
    expect(
      (await picker.pickFolder())!.selectedDirectory,
      imported.selectedDirectory,
    );
    expect(
      (await picker.rescanSavedRoot())!.rootPath,
      imported.selectedDirectory,
    );
    expired = true;
    await expectLater(
      picker.rescanSavedRoot(),
      throwsA(isA<PlatformException>()),
    );
    expect(scanner.roots.length, 3);
    expect(
      await File('${imported.selectedDirectory}/fixture.mp3').readAsBytes(),
      [1, 2, 3],
    );
  });

  testWidgets('收件列表先预览，明确选择后进入歌曲、歌单或搜索', (tester) async {
    final contents = <String, String>{
      'song': 'mconnect://song?platform=netease&id=synthetic',
      'playlist': 'https://example.invalid/list',
      'document':
          '#EXTM3U\n#EXTINF:1,合成\nmconnect://song?platform=netease&id=one',
      'plain': '本机合成搜索词',
    };
    final consumed = <String>[], searched = <String>[];
    var picks = 0;
    messenger.setMockMethodCallHandler(files, (call) async {
      switch (call.method) {
        case 'listShares':
          return [
            for (final k in contents.keys) {'id': k, 'preview': k},
          ];
        case 'readShare':
          return contents[call.arguments];
        case 'finishShare':
          contents.remove(call.arguments);
          return null;
        case 'pickShareFile':
          picks++;
          return null;
        default:
          fail('收到未知的通道调用 ${call.method}');
      }
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          iosShareSearchProvider.overrideWithValue(
            (text) async => searched.add(text),
          ),
        ],
        child: MaterialApp(
          theme: ThemeData(platform: TargetPlatform.iOS),
          home: IosShareInboxRuntime(
            onOpen: () {},
            onKnownText: (text) async => consumed.add(text),
            child: const IosShareInboxPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(consumed, isEmpty);
    expect(searched, isEmpty);
    await tester.tap(find.text('打开分享文稿'));
    await tester.pumpAndSettle();
    expect(picks, 1);
    for (final entry in {
      'plain': '在音乐平台搜索',
      'song': '播放歌曲',
      'playlist': '导入歌单',
      'document': '导入歌单',
    }.entries) {
      await tester.tap(find.text(entry.key));
      await tester.pumpAndSettle();
      expect(find.text('收到的分享'), findsOneWidget);
      expect(find.text(contents[entry.key]!), findsOneWidget);
      await tester.tap(find.text('返回'));
      await tester.pumpAndSettle();
      expect(consumed, isNot(contains(contents[entry.key])));
      expect(searched, isNot(contains(contents[entry.key])));
      await tester.tap(find.text(entry.key));
      await tester.pumpAndSettle();
      await tester.tap(find.text(entry.value));
      await tester.pumpAndSettle();
    }
    expect(consumed, [
      contents['song'],
      contents['playlist'],
      contents['document'],
    ]);
    expect(searched, [contents['plain']]);
    await tester.tap(find.byTooltip('标记已处理并移出收件箱').first);
    await tester.pumpAndSettle();
    expect(contents.length, 3);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('本机分享文件损坏显示错误，再次读取可恢复', (tester) async {
    var failing = true;
    messenger.setMockMethodCallHandler(files, (call) async {
      if (failing) throw PlatformException(code: 'files', message: '无法识别此分享文稿');
      return [];
    });
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: IosShareInboxPage())),
    );
    await tester.pumpAndSettle();
    expect(find.text('无法识别此分享文稿'), findsOneWidget);
    failing = false;
    await tester.tap(find.byTooltip('重新读取'));
    await tester.pumpAndSettle();
    expect(find.text('无法识别此分享文稿'), findsNothing);
    expect(find.textContaining('暂无分享'), findsOneWidget);
  });

  testWidgets(
    '正式 iPhone 接收器把单曲送入播放器、带单曲链接的 M3U 全文送入导入页',
    (tester) async {
      // ignore: invalid_use_of_visible_for_testing_member
      PlatformUtils.setDebugOverride(AppPlatform.ios);
      // ignore: invalid_use_of_visible_for_testing_member
      addTearDown(() => PlatformUtils.setDebugOverride(null));
      final player = _SilentPlayer();
      final app = ProviderContainer(
        overrides: [playerProvider.overrideWith((_) => player)],
      );
      addTearDown(app.dispose);
      const song = 'mconnect://song?platform=netease&id=synthetic-song';
      const m3u = '#EXTM3U\n#EXTINF:5,合成曲目\n$song';
      final routes = <String>[];
      messenger.setMockMethodCallHandler(files, (call) async {
        if (call.method == 'listShares') {
          return [
            {'id': 'one', 'preview': '收件一'},
            {'id': 'two', 'preview': '收件二'},
          ];
        }
        if (call.method == 'readShare') {
          return call.arguments == 'one' ? song : m3u;
        }
        fail('未知的调用 ${call.method}');
      });
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: app,
          child: MaterialApp(
            home: IkLinkRuntime(
              source: _NoLinks(),
              onNavigate: routes.add,
              child: const IosShareInboxPage(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(player.played, isEmpty);
      for (final action in {'收件一': '播放歌曲', '收件二': '导入歌单'}.entries) {
        await tester.tap(find.text(action.key));
        await tester.pumpAndSettle();
        await tester.tap(find.text(action.value));
        await tester.pumpAndSettle();
      }
      expect(routes, ['/player', '/import-playlist']);
      expect(player.played.single.id, 'synthetic-song');
      expect(app.read(pendingPlaylistTransferProvider), m3u);
    },
    skip: !ikIosUi,
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );
}
