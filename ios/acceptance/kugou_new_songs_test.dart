// 正式验收位于 ios/acceptance；允许读取 StateNotifier 的验收状态。
// ignore_for_file: invalid_use_of_visible_for_testing_member, invalid_use_of_protected_member

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/core/network/api_exception.dart';
import 'package:mconnect/core/network/platform_http.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/new_songs/presentation/pages/new_songs_page.dart';
import 'package:mconnect/features/new_songs/presentation/providers/new_songs_provider.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/platform/base/music_platform.dart';
import 'package:mconnect/platform/kugou/kugou_api.dart';
import 'package:mconnect/platform/kugou/kugou_platform.dart';
import 'package:mconnect/video_app/ik/ik_song_table.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_scope.dart';

// 正式验收门：真实 adapter/provider/页面，仅替换 HTTP 与播放边界。
// 网络实读另行记录，不将第三方即时可用性混入确定性门。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() {
    PlatformUtils.setDebugOverride(null);
  });

  test('旧构造器仍不支持新歌，且不发请求', () async {
    final requests = <RequestOptions>[];
    final platform = KugouPlatform(api: _api(requests: requests));
    expect(platform.supportsNewSongs, isFalse);
    await expectLater(
      platform.getNewSongs(),
      throwsA(
        isA<UnsupportedActionException>().having(
          (error) => error.details,
          '原拒绝说明',
          '新歌接口（newcd/list、album/newsongs）已被服务端拒绝访问',
        ),
      ),
    );
    expect(requests, isEmpty);
  });

  for (final entry in _regions.entries) {
    test('${entry.key.name} 使用官方 type=${entry.value} 并复用歌曲解析', () async {
      final requests = <RequestOptions>[];
      final platform = _platform(_api(requests: requests));
      expect(platform.supportsNewSongs, isTrue);
      final songs = await platform.getNewSongs(region: entry.key, limit: 1);
      expect(songs, hasLength(1));
      expect(songs.single.id, '${entry.value}a');
      expect(songs.single.name, '新歌 ${entry.value}a');
      expect(songs.single.artistNames, '歌手甲, 歌手乙');
      expect(songs.single.duration, const Duration(seconds: 185));
      expect(songs.single.platform, PlatformType.kugou);
      expect(songs.single.coverUrl, 'https://example.invalid/480.jpg');
      expect(requests.single.uri.scheme, 'https');
      expect(requests.single.uri.host, 'm.kugou.com');
      expect(requests.single.uri.path, '/newsong/index/${entry.value}');
      expect(requests.single.uri.queryParameters, {'json': 'true'});
    });
  }

  test('全部按地区轮询合并、hash 去重、忽略 addtime 且遵守 limit', () async {
    final requests = <RequestOptions>[];
    final platform = _platform(
      _api(
        requests: requests,
        reply: (options) {
          final type = _type(options);
          return {
            'type': type,
            'newSongList': [
              _song('${type}a'),
              _song('shared'),
              _song('${type}b')..['addtime'] = '2099-01-01 00:00:00',
            ],
          };
        },
      ),
    );
    final songs = await platform.getNewSongs(limit: 7);
    expect(songs.map((song) => song.id), [
      '1a',
      '2a',
      '4a',
      '5a',
      'shared',
      '1b',
      '2b',
    ]);
    expect(requests.map(_type), [1, 2, 4, 5]);
  });

  test('全部覆盖完整列表与不等长地区，地区内重复 hash 也只保留一次', () async {
    final platform = _platform(
      _api(
        reply: (options) {
          final type = _type(options);
          return {
            'type': type,
            'newSongList': type == 2
                ? []
                : [
                    _song('$type'),
                    _song('$type'),
                    if (type == 5) _song('tail'),
                  ],
          };
        },
      ),
    );
    expect((await platform.getNewSongs()).map((song) => song.id), [
      '1',
      '4',
      '5',
      'tail',
    ]);
  });

  for (final limit in [0, -1]) {
    test('limit=$limit 返回空列表且不请求', () async {
      final requests = <RequestOptions>[];
      expect(
        await _platform(_api(requests: requests)).getNewSongs(limit: limit),
        isEmpty,
      );
      expect(requests, isEmpty);
    });
  }

  test('港台明确不支持且不请求回落分类', () async {
    final requests = <RequestOptions>[];
    await expectLater(
      _platform(_api(requests: requests))
          .getNewSongs(region: NewSongRegion.hongKongTaiwan),
      throwsA(
        isA<UnsupportedActionException>().having(
          (error) => error.details,
          '分类说明',
          contains('不提供港台'),
        ),
      ),
    );
    expect(requests, isEmpty);
  });

  final invalidReplies = <String, Object>{
    '地区静默回落': {
      'type': 1,
      'newSongList': [_song('a')],
    },
    '缺少地区': {'newSongList': []},
    '缺少列表': {'type': 2},
    '列表错误类型': {'type': 2, 'newSongList': {}},
    '列表含非歌曲': {
      'type': 2,
      'newSongList': [null],
    },
    '歌曲缺少 hash': {
      'type': 2,
      'newSongList': [_song('')],
    },
    '歌曲缺少名称': {
      'type': 2,
      'newSongList': [
        _song('a')
          ..remove('songname')
          ..remove('filename'),
      ],
    },
    '歌曲缺少时长': {
      'type': 2,
      'newSongList': [_song('a')..remove('duration')],
    },
    'HTML': '<html>upstream error</html>',
    '畸形 JSON': '{"type":2,',
    'WAF 拒绝': 'Access Deny ! No Actions !',
  };
  for (final entry in invalidReplies.entries) {
    test('${entry.key} 作为真实失败，不冒充空列表', () async {
      await expectLater(
        _platform(_api(reply: (_) => entry.value))
            .getNewSongs(region: NewSongRegion.western),
        throwsA(isA<ApiException>()),
      );
    });
  }

  test('合法空列表与带资源标签 JSON 正常返回', () async {
    final api = _api(
      reply: (_) =>
          '<!--KG_TAG_RES_START-->'
          '{"type":"2","newSongList":[]}'
          '<!--KG_TAG_RES_END-->',
    );
    expect(
      await _platform(api).getNewSongs(region: NewSongRegion.western),
      isEmpty,
    );
  });

  for (final failure in [
    (type: DioExceptionType.connectionError, code: ApiErrorCode.network),
    (type: DioExceptionType.receiveTimeout, code: ApiErrorCode.requestTimeout),
  ]) {
    test('${failure.type.name} 保留现有网络错误分类', () async {
      final platform = _platform(
        _api(
          reply: (options) =>
              throw DioException(requestOptions: options, type: failure.type),
        ),
      );
      await expectLater(
        platform.getNewSongs(region: NewSongRegion.chinese),
        throwsA(
          isA<ApiException>().having(
            (error) => error.code,
            '错误分类',
            failure.code,
          ),
        ),
      );
    });
  }

  test('全部中任一地区失败则报告失败，不静默截断地区覆盖', () async {
    final platform = _platform(
      _api(
        reply: (options) =>
            _type(options) == 5 ? 'Access Deny' : _response(_type(options)),
      ),
    );
    await expectLater(platform.getNewSongs(), throwsA(isA<ApiException>()));
  });

  for (final host in [
    AppPlatform.windows,
    AppPlatform.android,
    AppPlatform.ios,
  ]) {
    testWidgets('${host.name} 新歌列表、四地区、单曲与全部播放接入原播放器', (tester) async {
      final requests = <RequestOptions>[];
      final player = _Player();
      final notifier = _notifier(_api(requests: requests));
      await tester.runAsync(notifier.load);
      await _showPage(tester, host, notifier, player);
      expect(find.text('新歌 1a'), findsOneWidget);
      await tester.tap(find.text('播放全部'));
      await tester.pumpAndSettle();
      expect(player.calls.single.$1, 0);
      expect(player.calls.single.$2.map((song) => song.id), [
        '1a',
        '2a',
        '4a',
        '5a',
        '1b',
        '2b',
        '4b',
        '5b',
      ]);
      await tester.tap(
        find.descendant(
          of: find.byWidgetPredicate(
            (widget) => widget is IkSongTableRow && widget.song.id == '2a',
          ),
          matching: find.byTooltip('播放'),
        ),
      );
      // 桌面歌曲行还接收双击，单击按钮需等待父级手势判定结束。
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(player.calls.last.$1, 1);
      expect(player.calls.last.$2[1].id, '2a');
      for (final entry in _regions.entries) {
        final chip = find.widgetWithText(
          ChoiceChip,
          newSongRegionLabels[entry.key]!,
        );
        await tester.ensureVisible(chip);
        await _tapAndLoad(tester, chip, notifier);
        expect(notifier.state.region, entry.key);
        expect(find.text('新歌 ${entry.value}a'), findsOneWidget);
        expect(requests.last.uri.path, '/newsong/index/${entry.value}');
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('${host.name} 失败可重试、空态与港台说明均不显示播放操作', (tester) async {
      var mode = 'failure';
      final requests = <RequestOptions>[];
      final notifier = _notifier(
        _api(
          requests: requests,
          reply: (options) {
            if (mode == 'failure') {
              throw DioException(
                requestOptions: options,
                type: DioExceptionType.receiveTimeout,
              );
            }
            return mode == 'empty'
                ? {'type': _type(options), 'newSongList': []}
                : _response(_type(options));
          },
        ),
      );
      await tester.runAsync(notifier.load);
      await _showPage(tester, host, notifier, _Player());
      final error = notifier.state.errorForPlatform(PlatformType.kugou)!;
      expect(find.text(error), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      expect(find.text('播放全部'), findsNothing);
      mode = 'success';
      await _tapAndLoad(tester, find.text('重试'), notifier);
      expect(find.text('新歌 1a'), findsOneWidget);
      final requestCount = requests.length;
      final hongKong = find.widgetWithText(ChoiceChip, '港台');
      await tester.ensureVisible(hongKong);
      await _tapAndLoad(tester, hongKong, notifier);
      expect(requests, hasLength(requestCount));
      expect(find.textContaining('不提供港台'), findsOneWidget);
      expect(find.text('播放全部'), findsNothing);
      mode = 'empty';
      final all = find.widgetWithText(ChoiceChip, '全部');
      await tester.ensureVisible(all);
      await _tapAndLoad(tester, all, notifier);
      expect(find.text('暂无新歌数据'), findsOneWidget);
      expect(find.text('播放全部'), findsNothing);
      expect(find.text('重试'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
}

const _regions = {
  NewSongRegion.chinese: 1,
  NewSongRegion.western: 2,
  NewSongRegion.korean: 4,
  NewSongRegion.japanese: 5,
};

Map<String, dynamic> _song(String hash) => {
  'hash': hash,
  'songname': '新歌 $hash',
  'filename': '歌手甲 - 新歌 $hash',
  'duration': 185,
  'album_sizable_cover': 'https://example.invalid/{size}.jpg',
  'authors': [
    {'author_id': 1, 'author_name': '歌手甲'},
    {'author_id': 2, 'author_name': '歌手乙'},
  ],
};

Map<String, dynamic> _response(int type) => {
  'type': type,
  'newSongList': [_song('${type}a'), _song('${type}b')],
};

int _type(RequestOptions options) => int.parse(options.uri.pathSegments.last);

KugouApi _api({
  List<RequestOptions>? requests,
  Object Function(RequestOptions)? reply,
}) {
  final dio = createPlatformDio(label: '酷狗音乐', maxRetries: 0)
    ..httpClientAdapter = _ResponseAdapter((options) {
      requests?.add(options);
      return reply?.call(options) ?? _response(_type(options));
    });
  addTearDown(() => dio.close(force: true));
  return KugouApi(dio: dio);
}

KugouPlatform _platform(KugouApi api) =>
    KugouPlatform(api: api, enableNewSongs: true);

NewSongsNotifier _notifier(KugouApi api) {
  final platform = _platform(api);
  return NewSongsNotifier(
    supportedTypes: const [PlatformType.kugou],
    platformResolver: (_) => platform,
  );
}

Future<void> _showPage(
  WidgetTester tester,
  AppPlatform host,
  NewSongsNotifier notifier,
  _Player player,
) async {
  PlatformUtils.setDebugOverride(host);
  tester.view.physicalSize = host == AppPlatform.windows
      ? const Size(1100, 900)
      : const Size(393, 852);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  Widget page = const NewSongsPage(alignToDesign: true);
  if (host != AppPlatform.windows) {
    page = IkMobileScope.configured(
      onRecent: () {},
      compactDetails: true,
      refinedPages: true,
      child: page,
    );
  } else {
    page = IkSongTableScope(desktopTrackInteraction: true, child: page);
  }
  await tester.runAsync(() async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          newSongsProvider.overrideWith((_) => notifier),
          playerProvider.overrideWith((_) => player),
        ],
        child: MaterialApp(home: page),
      ),
    );
    await _waitForLoad(tester, notifier);
  });
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(ChoiceChip, '酷狗音乐'));
  await tester.pumpAndSettle();
}

Future<void> _tapAndLoad(
  WidgetTester tester,
  Finder finder,
  NewSongsNotifier notifier,
) async {
  await tester.runAsync(() async {
    await tester.tap(finder);
    await _waitForLoad(tester, notifier);
  });
  await tester.pumpAndSettle();
}

Future<void> _waitForLoad(
  WidgetTester tester,
  NewSongsNotifier notifier,
) async {
  for (var attempt = 0; attempt < 200; attempt++) {
    await tester.pump();
    if (!notifier.state.isLoading) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  throw StateError('新歌页面未完成请求');
}

class _ResponseAdapter implements HttpClientAdapter {
  _ResponseAdapter(this.reply);
  final Object Function(RequestOptions) reply;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final body = reply(options);
    return ResponseBody.fromString(
      body is String ? body : jsonEncode(body),
      200,
      headers: {
        Headers.contentTypeHeader: ['text/plain; charset=utf-8'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _Player extends StateNotifier<PlayerState> implements PlayerNotifier {
  _Player() : super(const PlayerState());
  final calls = <(int, List<Song>)>[];

  @override
  Future<void> playPlaylist(List<Song> songs, {int startIndex = 0}) async {
    calls.add((startIndex, songs));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
