import 'package:flutter_test/flutter_test.dart';
import 'package:dio/dio.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/playlist.dart';
import 'package:mconnect/platform/base/platform_registry.dart';
import 'package:mconnect/platform/kugou/kugou_api.dart';
import 'package:mconnect/platform/kugou/kugou_platform.dart';
import 'package:mconnect/video_app/data/video_kugou_catalog.dart';
import 'package:mconnect/video_app/data/video_catalog.dart';

void main() {
  test('酷狗搜索保留平台hash与总数，不能把未支持的平台当空结果', () async {
    final api = _Api();
    PlatformRegistry.register(KugouPlatform(api: api));
    final catalog = ExpandedVideoCatalog();
    final page = await catalog.search(PlatformType.kugou, '验收');
    expect(page.total, 51);
    expect(page.hasMore, isTrue);
    expect(page.songs.single.id, 'hash-0');
    expect(page.songs.single.platform, PlatformType.kugou);
  });
  test('酷狗喜欢遍历全部分页，后页失败保留已获取歌曲并明确不完整', () async {
    final api = _Api()..failPage = 3;
    PlatformRegistry.register(KugouPlatform(api: api));
    final catalog = ExpandedVideoCatalog();
    final library = await catalog.syncLikes(PlatformType.kugou, userId: 'u');
    expect(api.pages, [1, 2, 3]);
    expect(library.songs, hasLength(100));
    expect(library.complete, isFalse);
    expect(library.error, isNotNull);
  });
  test('酷狗收藏写入返回空对象不能提示收藏成功', () async {
    final api = _Api();
    final catalog = VideoKugouCatalog(api: api);
    final song = (await catalog.search('歌')).songs.single;
    await expectLater(
      catalog.setLiked(song, true),
      throwsA(
        isA<VideoFailure>().having(
          (error) => error.kind,
          '错误类别',
          VideoFailureKind.invalidResponse,
        ),
      ),
    );
  });
  test('用户歌单逐页合并创建与收藏，详情用原listid完整翻页', () async {
    final api = _Api();
    final catalog = VideoKugouCatalog(api: api);
    final playlists = await catalog.playlists(userId: 'u');
    expect(api.playlistPages, [1, 2]);
    expect(playlists.complete, isTrue);
    expect(playlists.items, hasLength(51));
    expect(playlists.items.first.id, 'collection-0');
    expect(playlists.items.first.editableId, 'list-0');
    final songs = await catalog.playlistSongs(
      playlists.items.first,
      userId: 'u',
    );
    expect(api.songPages, [1, 2]);
    expect(songs.songs, hasLength(101));
    expect(songs.complete, isTrue);
    expect(songs.songs.map((song) => song.id), [
      for (var i = 100; i >= 0; i--) 'hash-$i',
    ]);
  });
  test('未登录与服务端返回结构缺失不能伪装为空歌单', () async {
    final catalog = VideoKugouCatalog(api: _Api()..invalidPlaylists = true);
    expect(
      (await catalog.playlists(userId: '')).error?.kind,
      VideoFailureKind.notLoggedIn,
    );
    expect(
      (await catalog.playlists(userId: 'u')).error?.kind,
      VideoFailureKind.invalidResponse,
    );
  });
  test('概念版收藏从本人我喜欢目录经v3取全117首并保留客户端身份', () async {
    final requests = <RequestOptions>[];
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            requests.add(request);
            final body = request.data is Map ? request.data as Map : const {};
            final page = body['page'] as int? ?? 1;
            final data = request.path.endsWith('/v7/get_all_list')
                ? {
                    'status': 1,
                    'data': {
                      'total': 1,
                      'list_create_list': [
                        {
                          'global_collection_id': 'collection_private',
                          'listid': 'liked-list',
                          'listname': '我喜欢',
                          'count': 117,
                        },
                      ],
                      'list_collect_list': [],
                    },
                  }
                : request.path.endsWith('/v4/get_list_all_file_v3')
                ? {
                    'status': 1,
                    'data': {
                      'count': 117,
                      'info': [
                        for (
                          var i = (page - 1) * 100;
                          i < page * 100 && i < 117;
                          i++
                        )
                          {'hash': 'hash-$i', 'filename': '歌手 - 歌$i'},
                      ],
                    },
                  }
                : {'status': 0, 'error_code': 20010};
            handler.resolve(
              Response(requestOptions: request, statusCode: 200, data: data),
            );
          },
        ),
      );
    final api = KugouApi(dio: dio)
      ..setClientMode(KugouPlaybackClient.lite)
      ..setUserId('fixture-user');
    final progress = <VideoLibrary>[];
    final result = await VideoKugouCatalog(api: api)
        .syncLikes(userId: 'fixture-user', onProgress: progress.add);
    expect(result.error, isNull);
    expect(result.complete, isTrue);
    expect(result.songs, hasLength(117));
    expect(result.songs.map((song) => song.id), [
      for (var i = 116; i >= 0; i--) 'hash-$i',
    ]);
    expect(progress.map((snapshot) => snapshot.songs.length), [100, 117]);
    expect(progress.first.songs.first.id, 'hash-99');
    expect(progress.first.songs.last.id, 'hash-0');
    expect(progress.last.songs, result.songs);
    expect(requests.map((r) => r.uri.path), [
      '/uc/collection/song/list',
      '/v7/get_all_list',
      '/v4/get_list_all_file_v3',
      '/v4/get_list_all_file_v3',
    ]);
    for (final request in requests) {
      expect(request.queryParameters['appid'], 3116);
    }
    expect((requests[2].data as Map)['listid'], 'liked-list');
    expect((requests[3].data as Map)['page'], 2);
  });
  test('酷狗20010接口拒绝保留重试，不能认定登录已过期', () async {
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            handler.resolve(
              Response(
                requestOptions: request,
                statusCode: 200,
                data: {'status': 0, 'error_code': 20010},
              ),
            );
          },
        ),
      );
    final result = await VideoKugouCatalog(api: KugouApi(dio: dio))
        .syncLikes(userId: 'fixture-user');
    expect(result.error?.kind, VideoFailureKind.unavailable);
    expect(result.error?.canRetry, isTrue);
  });
  test('旧收藏入口能完整读取时继续沿用，云目录不额外请求', () async {
    final api = _Api();
    final result = await VideoKugouCatalog(api: api).syncLikes(userId: 'u');
    expect(result.complete, isTrue);
    expect(result.songs, hasLength(121));
    expect(result.songs.map((song) => song.id), [
      for (var i = 0; i < 121; i++) 'hash-$i',
    ]);
    expect(api.pages, [1, 2, 3]);
    expect(api.playlistPages, isEmpty);
  });
  test('重复歌曲页停止分页并显示已读的部分结果', () async {
    final api = _Api()..repeatSongPage = true;
    final result = await VideoKugouCatalog(api: api).playlistSongs(
      const Playlist(
        id: 'global',
        name: '云歌单',
        platform: PlatformType.kugou,
        editId: 'list-0',
      ),
      userId: 'u',
    );
    expect(api.songPages, [1, 2]);
    expect(result.songs, hasLength(100));
    expect(result.songs.map((song) => song.id), [
      for (var i = 99; i >= 0; i--) 'hash-$i',
    ]);
    expect(result.complete, isFalse);
    expect(result.error?.kind, VideoFailureKind.incomplete);
  });
  test('空收藏回退只读本人唯一喜欢歌单，重名和目录失败不会伪装为空', () async {
    final api = _FallbackApi();
    final catalog = VideoKugouCatalog(api: api);
    final result = await catalog.syncLikes(userId: 'u');
    expect(result.complete, isTrue);
    expect(result.songs.single.name, '云收藏');
    expect(api.songPages, 1);

    api.ambiguous = true;
    final ambiguous = await catalog.syncLikes(userId: 'u');
    expect(ambiguous.complete, isFalse);
    expect(ambiguous.error?.kind, VideoFailureKind.invalidResponse);
    expect(api.songPages, 1);

    api.failDirectory = true;
    final failed = await catalog.syncLikes(userId: 'u');
    expect(failed.complete, isFalse);
    expect(failed.error, isNotNull);

    api.failDirectory = false;
    api.emptyDirectory = true;
    final empty = await catalog.syncLikes(userId: 'u');
    expect(empty.complete, isTrue);
    expect(empty.songs, isEmpty);
  });
  test('目录将别人的收藏歌单保留只读，云分页换会话拒绝旧数据', () async {
    final api = _FallbackApi();
    final catalog = VideoKugouCatalog(api: api);
    final directory = await catalog.playlists(userId: 'u');
    expect(directory.items.first.editable, isTrue);
    expect(directory.items.last.collected, isTrue);
    expect(directory.items.last.editable, isFalse);
    api.changeSession = true;
    final result = await catalog.playlistSongs(
      directory.items.first,
      userId: 'u',
    );
    expect(result.error?.kind, VideoFailureKind.cancelled);
    expect(result.songs, isEmpty);
  });
  test('云目录第二页换账号后不会发布第一页的旧账号歌单', () async {
    final api = _Api()..changeDirectorySession = true;
    final result = await VideoKugouCatalog(api: api).playlists(userId: 'u');
    expect(api.playlistPages, [1, 2]);
    expect(result.items, isEmpty);
    expect(result.error?.kind, VideoFailureKind.cancelled);
  });
  test('云文件名只清理末尾音频扩展名，明确歌名与中间文本保留', () async {
    final api = _FallbackApi()
      ..songRows = [
        {'hash': 'a', 'filename': '歌手 - 他他他 (DJAh版).mp3'},
        {
          'hash': 'b',
          'FileName': '风起天阑.MP3',
          'albumid': 42,
          'albumname': '风起天阑',
        },
        {
          'hash': 'c',
          'filename': '歌手 - 录音.mp3 - Live.flac',
          'songname': '原始标题.mp3',
        },
        {'hash': 'd', 'name': '歌手 - 录音.mp3 - Live.flac'},
        {'hash': 'e', 'filename': '歌手 - Version.2'},
      ];
    final result = await VideoKugouCatalog(api: api).playlistSongs(
      const Playlist(
        id: 'global',
        name: '我喜欢',
        platform: PlatformType.kugou,
        editId: 'mine',
      ),
      userId: 'u',
    );
    expect(result.songs.map((song) => song.name), [
      'Version.2',
      '录音.mp3 - Live',
      '原始标题.mp3',
      '风起天阑',
      '他他他 (DJAh版)',
    ]);
    final albumSong = result.songs.singleWhere((song) => song.id == 'b');
    expect(albumSong.album?.name, '风起天阑');
    expect(albumSong.albumId, '42');
    expect(result.songs.last.artists.single.name, '歌手');
  });
  test('酷狗公开和分享歌单继续保留平台返回顺序', () async {
    final api = _Api();
    final catalog = VideoKugouCatalog(api: api);
    for (final id in ['public', 'collection_shared']) {
      final result = await catalog.playlistSongs(
        Playlist(id: id, name: '平台歌单', platform: PlatformType.kugou),
        userId: 'u',
      );
      expect(result.complete, isTrue);
      expect(result.songs.map((song) => song.id), [
        'hash-0',
        'hash-1',
        'hash-2',
      ]);
    }
  });
}

class _Api extends KugouApi {
  int? failPage;
  final pages = <int>[];
  final playlistPages = <int>[];
  final songPages = <int>[];
  bool invalidPlaylists = false;
  bool repeatSongPage = false;
  bool changeDirectorySession = false;
  @override
  Future<Map<String, dynamic>> collectSong(String hash) async => {};
  @override
  Future<Map<String, dynamic>> getUserPlaylists({
    int page = 1,
    int limit = 50,
  }) async {
    playlistPages.add(page);
    if (page == 2 && changeDirectorySession) markPersonalDailySessionChanged();
    if (invalidPlaylists) return {'status': 1, 'data': {}};
    return {
      'status': 1,
      'data': {
        'total': 51,
        'list_create_list': [
          for (var i = (page - 1) * 50; i < page * 50 && i < 51; i++)
            {
              'global_collection_id': 'collection-$i',
              'listid': 'list-$i',
              'listname': '歌单$i',
              'song_num': 101,
            },
        ],
        'list_collect_list': [],
      },
    };
  }

  @override
  Future<Map<String, dynamic>> getCloudPlaylistSongPage(
    String listid, {
    int page = 1,
    int limit = 100,
  }) async {
    expect(listid, 'list-0');
    songPages.add(page);
    final responsePage = repeatSongPage ? 1 : page;
    return {
      'status': 1,
      'data': {
        'total': 101,
        'songs': [
          for (
            var i = (responsePage - 1) * limit;
            i < responsePage * limit && i < 101;
            i++
          )
            _song(i),
        ],
      },
    };
  }

  @override
  Future<Map<String, dynamic>> getPlaylistSongs(
    String id, {
    int page = 1,
    int limit = 100,
  }) async => {
    'status': 1,
    'data': {
      'total': 3,
      'info': [for (var i = 0; i < 3; i++) _song(i)],
    },
  };

  @override
  Future<Map<String, dynamic>> getSharedPlaylistSongs(
    String id, {
    int page = 1,
    int limit = 100,
  }) => getPlaylistSongs(id, page: page, limit: limit);

  Map<String, dynamic> _song(int index) => {
    'hash': 'hash-$index',
    'songname': '歌$index',
    'singername': '歌手',
    'album_id': 'album-1',
    'HQFileHash': 'hq-$index',
  };
  @override
  Future<Map<String, dynamic>> search(
    String keyword, {
    int page = 1,
    int limit = 30,
  }) async => {
    'status': 1,
    'data': {
      'total': 51,
      'info': [_song(0)],
    },
  };
  @override
  Future<Map<String, dynamic>> getLikedSongs({
    int page = 1,
    int limit = 50,
  }) async {
    pages.add(page);
    if (page == failPage) throw StateError('fixture');
    return {
      'status': 1,
      'data': {
        'total': 121,
        'info': [
          for (var i = (page - 1) * 50; i < page * 50 && i < 121; i++) _song(i),
        ],
      },
    };
  }
}

class _FallbackApi extends KugouApi {
  bool ambiguous = false;
  bool failDirectory = false;
  bool emptyDirectory = false;
  bool changeSession = false;
  int songPages = 0;
  List<Map<String, Object>>? songRows;

  @override
  Future<Map<String, dynamic>> getLikedSongs({
    int page = 1,
    int limit = 50,
  }) async => {
    'status': 1,
    'data': {'total': 0, 'info': []},
  };

  @override
  Future<Map<String, dynamic>> getUserPlaylists({
    int page = 1,
    int limit = 50,
  }) async {
    if (failDirectory) throw StateError('目录读取失败');
    return {
      'status': 1,
      'data': {
        'list_create_list': emptyDirectory
            ? []
            : [
                {
                  'listid': 'mine',
                  'listname': '我喜欢',
                  'list_create_userid': 'u',
                  'count': 1,
                },
                if (ambiguous)
                  {
                    'listid': 'duplicate',
                    'listname': '我喜欢',
                    'list_create_userid': 'u',
                  },
              ],
        'list_collect_list': emptyDirectory
            ? []
            : [
                {
                  'listid': 'other',
                  'listname': '我喜欢',
                  'list_create_userid': 'another',
                },
              ],
      },
    };
  }

  @override
  Future<Map<String, dynamic>> getCloudPlaylistSongPage(
    String listid, {
    int page = 1,
    int limit = 100,
  }) async {
    expect(listid, 'mine');
    songPages++;
    if (changeSession) markPersonalDailySessionChanged();
    return {
      'status': 1,
      'data': {
        'count': songRows?.length ?? 1,
        'info':
            songRows ??
            [
              {'hash': 'cloud', 'filename': '歌手 - 云收藏'},
            ],
      },
    };
  }
}
