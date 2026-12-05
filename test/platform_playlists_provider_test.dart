import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/core/network/api_exception.dart';
import 'package:mconnect/core/storage/session_storage.dart';
import 'package:mconnect/features/library/presentation/providers/platform_playlists_provider.dart';
import 'package:mconnect/features/library/presentation/pages/playlist_detail_page.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/playlist.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/models/user.dart';
import 'package:mconnect/platform/base/music_platform.dart';
import 'package:mconnect/platform/base/platform_registry.dart';
import 'package:mconnect/platform/kugou/kugou_api.dart';
import 'package:mconnect/platform/kugou/kugou_platform.dart';

void main() {
  test('实际酷狗平台入口读云目录并保留listid，失败给页面明确错误', () async {
    final api = _CloudApi()..setUserId('fixture');
    final platform = _CloudPlatform(api: api);
    final notifier = PlatformPlaylistsNotifier(
      supportedTypes: const [PlatformType.kugou],
      platformResolver: (_) => platform,
    );
    addTearDown(notifier.dispose);
    await notifier.load();
    final playlist = notifier.state.playlistsFor(PlatformType.kugou).single;
    expect(playlist.id, 'global');
    expect(playlist.editId, 'private-list');
    expect(notifier.state.errorsByPlatform, isEmpty);
    final songs = await notifier.loadSongs(playlist);
    expect(songs.single.name, '云端歌曲');
    expect(api.requestedListId, 'private-list');
    api.fail = true;
    await notifier.load();
    expect(notifier.state.errorsByPlatform[PlatformType.kugou], isNotEmpty);
  });

  testWidgets('云歌单详情使用目录listid，错误页重试后展示真实空态', (tester) async {
    final api = _CloudApi()
      ..setUserId('fixture')
      ..fail = true;
    PlatformRegistry.register(_CloudPlatform(api: api));
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: PlaylistDetailPage(
            platform: PlatformType.kugou,
            playlistId: 'global',
            cloudListId: 'private-list',
            playlistName: '我喜欢',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(api.requestedListId, 'private-list');
    expect(find.text('加载歌单失败'), findsOneWidget);
    expect(find.text('歌单暂无歌曲'), findsNothing);
    api.fail = false;
    api.empty = true;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('加载歌单失败'), findsNothing);
    expect(find.text('歌单暂无歌曲'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('playlist loading publishes fast platforms while another platform is still pending', () async {
    final hangingLoad = Completer<List<Playlist>>();
    final notifier = PlatformPlaylistsNotifier(
      supportedTypes: const [PlatformType.netease, PlatformType.qq],
      platformResolver: (platform) {
        if (platform == PlatformType.netease) {
          return _FakePlaylistPlatform(
            platform: platform,
            playlists: const [
              Playlist(id: 'p1', name: '歌单 1', platform: PlatformType.netease),
            ],
          );
        }
        return _FakePlaylistPlatform(
          platform: platform,
          loadCompleter: hangingLoad,
        );
      },
      operationTimeout: const Duration(milliseconds: 40),
    );

    final loadFuture = notifier.load();
    await Future<void>.delayed(const Duration(milliseconds: 5));

    expect(notifier.state.playlistsFor(PlatformType.netease), hasLength(1));
    expect(notifier.state.isLoadingFor(PlatformType.netease), isFalse);
    expect(notifier.state.isLoadingFor(PlatformType.qq), isTrue);

    await loadFuture;

    expect(notifier.state.isLoading, isFalse);
    expect(notifier.state.playlistsFor(PlatformType.netease), hasLength(1));
    expect(notifier.state.errorsByPlatform[PlatformType.qq], contains('超时'));
  });

  test('create rejects playlists without a routeable id', () async {
    final notifier = PlatformPlaylistsNotifier(
      supportedTypes: const [PlatformType.kugou],
      platformResolver: (_) => _FakePlaylistPlatform(
        platform: PlatformType.kugou,
        createdPlaylist: const Playlist(
          id: '',
          name: '12',
          platform: PlatformType.kugou,
          editable: true,
        ),
      ),
      operationTimeout: const Duration(milliseconds: 40),
    );

    final playlist = await notifier.create(PlatformType.kugou, '12');

    expect(playlist, isNull);
    expect(notifier.state.playlistsFor(PlatformType.kugou), isEmpty);
    expect(
      notifier.state.errorsByPlatform[PlatformType.kugou],
      contains('新建歌单失败'),
    );
  });

  // task-5: a 401 must clear the session, a network error must NOT.
  group('session expiry wiring', () {
    test('a LoginExpiredException reports the expired session', () async {
      final expired = <PlatformType>[];
      final notifier = PlatformPlaylistsNotifier(
        supportedTypes: const [PlatformType.netease],
        platformResolver: (platform) => _ThrowingPlaylistPlatform(
          platform: platform,
          error: LoginExpiredException(),
        ),
        onSessionExpired: expired.add,
      );

      await notifier.load();

      expect(expired, [PlatformType.netease]);
      expect(
        notifier.state.errorsByPlatform[PlatformType.netease],
        '登录已过期，请重新登录',
      );
    });

    test('a plain network error never logs the user out', () async {
      final expired = <PlatformType>[];
      final notifier = PlatformPlaylistsNotifier(
        supportedTypes: const [PlatformType.netease],
        platformResolver: (platform) => _ThrowingPlaylistPlatform(
          platform: platform,
          error: NetworkException(),
        ),
        onSessionExpired: expired.add,
      );

      await notifier.load();

      expect(
        expired,
        isEmpty,
        reason: 'a timeout must not be treated as a 401',
      );
      expect(
        notifier.state.errorsByPlatform[PlatformType.netease],
        contains('加载失败'),
      );
    });

    test('no callback configured still degrades to an error message', () async {
      final notifier = PlatformPlaylistsNotifier(
        supportedTypes: const [PlatformType.qq],
        platformResolver: (platform) => _ThrowingPlaylistPlatform(
          platform: platform,
          error: LoginExpiredException(),
        ),
      );

      await notifier.load();

      expect(notifier.state.errorsByPlatform[PlatformType.qq], '登录已过期，请重新登录');
    });
  });
}

class _CloudPlatform extends KugouPlatform {
  _CloudPlatform({required super.api});

  @override
  bool get isLoggedIn => true;
}

class _CloudApi extends KugouApi {
  bool fail = false;
  bool empty = false;
  String? requestedListId;

  @override
  Future<Map<String, dynamic>> getUserPlaylists({
    int page = 1,
    int limit = 50,
  }) async => fail
      ? {'status': 0, 'error_code': 20010}
      : {
          'status': 1,
          'data': {
            'list_create_list': [
              {
                'global_collection_id': 'global',
                'listid': 'private-list',
                'listname': '我喜欢',
              },
            ],
          },
        };

  @override
  Future<Map<String, dynamic>> getCloudPlaylistSongPage(
    String listid, {
    int page = 1,
    int limit = 100,
  }) async {
    requestedListId = listid;
    return fail
        ? {'status': 0, 'error_code': 20010}
        : {
            'status': 1,
            'data': {
              'count': empty ? 0 : 1,
              'info': empty
                  ? []
                  : [
                      {'hash': 'cloud-song', 'filename': '歌手 - 云端歌曲'},
                    ],
            },
          };
  }
}

/// A platform whose playlist call always fails with [error].
class _ThrowingPlaylistPlatform extends _FakePlaylistPlatform {
  _ThrowingPlaylistPlatform({required super.platform, required this.error});

  final Object error;

  @override
  Future<List<Playlist>> getUserPlaylists() async => throw error;
}

class _FakePlaylistPlatform extends MusicPlatform {
  final PlatformType platform;
  final List<Playlist> playlists;
  final Completer<List<Playlist>>? loadCompleter;
  final Playlist? createdPlaylist;

  _FakePlaylistPlatform({
    required this.platform,
    this.playlists = const [],
    this.loadCompleter,
    this.createdPlaylist,
  });

  @override
  PlatformType get platformType => platform;

  @override
  String get platformName => platform.displayName;

  @override
  bool get isLoggedIn => true;

  @override
  Future<List<Playlist>> getUserPlaylists() async {
    final completer = loadCompleter;
    if (completer != null) return completer.future;
    return playlists;
  }

  @override
  Future<void> saveSession(SessionStorage storage) async {}

  @override
  Future<void> restoreSession(SessionStorage storage) async {}

  @override
  Future<QrLoginResult> getQrCode() => throw UnimplementedError();

  @override
  Stream<QrLoginStatus> pollQrStatus(String key) => throw UnimplementedError();

  @override
  Future<LoginResult> loginByPhone(String phone, String code) =>
      throw UnimplementedError();

  @override
  Future<LoginResult> sendPhoneCode(String phone) async =>
      const LoginResult(success: false, error: 'unsupported');

  @override
  Future<User?> getUserInfo() async => null;

  @override
  Future<void> logout() async {}

  @override
  Future<List<Song>> search(
    String keyword, {
    int page = 1,
    int limit = 30,
  }) async => const [];

  @override
  Future<List<Playlist>> searchPlaylists(
    String keyword, {
    int page = 1,
    int limit = 30,
  }) async => const [];

  @override
  Future<String> getSongUrl(
    String songId, {
    AudioLevel quality = AudioLevel.low,
  }) async => '';

  @override
  Future<List<AudioQuality>> getAvailableQualities(String songId) async =>
      const [];

  @override
  Future<String?> getLyrics(String songId) async => null;

  @override
  Future<List<Song>> getPlaylistDetail(String playlistId) async => const [];

  @override
  Future<List<Song>> getLikedSongs() async => const [];

  @override
  Future<bool> likeSong(String songId, {bool like = true}) async => false;

  @override
  Future<bool> addSongToPlaylist(String playlistId, Song song) async => false;

  @override
  Future<Playlist?> createPlaylist(String name) async => createdPlaylist;

  @override
  Future<bool> collectPlaylist(
    String playlistId, {
    bool collect = true,
  }) async => false;

  @override
  Future<List<Song>> getDailyRecommendations() async => const [];

  @override
  Future<List<Song>> getRankingList() async => const [];

  @override
  Future<VipLevel> getVipStatus() async => VipLevel.free;

  @override
  Future<Playlist?> parseShareLink(String url) async => null;
}
