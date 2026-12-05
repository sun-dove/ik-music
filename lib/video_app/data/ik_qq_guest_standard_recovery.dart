import 'package:dio/dio.dart';

import '../../core/network/api_exception.dart';
import '../../core/network/platform_http.dart';
import '../../models/audio_quality.dart';
import '../../models/platform_type.dart';
import '../../models/song.dart';
import '../../platform/qq/qq_api.dart';
import '../custom_source/custom_source_models.dart';
import '../multi_source/quick_source_transport.dart';
import '../multi_source/source_coordinator.dart';
import '../playback/video_platforms.dart';
import 'video_qq_playback_api.dart';

class IkQqGuestSession {
  const IkQqGuestSession({
    required this.authenticated,
    required this.complete,
    required this.busy,
    required this.epoch,
    required this.revision,
  });

  final bool authenticated, complete, busy;
  final int epoch, revision;

  bool get _eligible => !authenticated && !complete && !busy;

  bool _matches(IkQqGuestSession other) =>
      authenticated == other.authenticated &&
      complete == other.complete &&
      busy == other.busy &&
      epoch == other.epoch &&
      revision == other.revision;
}

class IkQqGuestStandardRecovery {
  IkQqGuestStandardRecovery({
    required this._resolve,
    required this._session,
    this.onResolved,
    this.httpClientAdapter,
  });

  final Future<ResolvedSource> Function(Song, SourceCandidate, CancelToken)
  _resolve;
  final IkQqGuestSession Function() _session;
  final void Function(VideoStreamInfo)? onResolved;
  final HttpClientAdapter Function()? httpClientAdapter;

  Future<ResolvedSource> resolveStandard(
    Song song,
    SourceCandidate candidate,
    CancelToken token, {
    bool windows = false,
    bool smartBalanced = false,
    CustomSourcePurpose purpose = CustomSourcePurpose.play,
  }) async {
    if (!windows ||
        !smartBalanced ||
        purpose != CustomSourcePurpose.play ||
        song.platform != PlatformType.qq ||
        !candidate.official ||
        candidate.quality != AudioLevel.low) {
      return _resolve(song, candidate, token);
    }
    final before = _session();
    try {
      return await _resolve(song, candidate, token);
    } on SourceFailure catch (error) {
      if (error.code != 'url' ||
          !before._eligible ||
          !before._matches(_session()) ||
          token.isCancelled) {
        rethrow;
      }
    }

    void check() {
      if (token.isCancelled) throw token.cancelError!;
      if (!before._matches(_session())) throw RequestCancelledException();
    }

    check();
    final dio = createPlatformDio(
      platform: PlatformType.qq,
      onSessionExpired: (_) {},
      headers: {
        'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
        'Referer': 'https://y.qq.com/',
        'Origin': 'https://y.qq.com',
      },
    );
    try {
      if (httpClientAdapter != null) {
        dio.httpClientAdapter = httpClientAdapter!();
      }
      QuickSourceTransport.install(dio);
      final api = _StrictGuestApi(dio, song.id, token, check);
      VideoStreamInfo? pendingInfo;
      final platform = VideoQqPlatform(
        api: api,
        onResolved: (info) => pendingInfo = info,
      );
      final url = await api.withPublicStandardPlayback(
        token,
        () => platform.getSongUrl(song.id, quality: AudioLevel.low),
      );
      check();
      final uri = Uri.tryParse(url);
      if (uri == null ||
          !uri.isScheme('https') ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty) {
        throw SongNotAvailableException(platform: 'QQ');
      }
      final info = pendingInfo;
      if (info != null) onResolved?.call(info);
      return ResolvedSource(
        candidate,
        uri,
        format: info?.actualFormat,
        bitrate: info?.actualBitrate,
      );
    } finally {
      dio.close(force: true);
    }
  }
}

class _StrictGuestApi extends IkPublicStandardQqApi {
  _StrictGuestApi(Dio dio, this.songId, this.token, this.check)
    : super(dio: dio) {
    dio.interceptors.add(
      InterceptorsWrapper(
        onResponse: (response, handler) {
          final body = response.requestOptions.data;
          final request = body is Map ? body['req_0'] : null;
          if (request is Map &&
              request['module'] == 'music.pf_song_detail_svr' &&
              request['method'] == 'get_song_detail_yqq' &&
              identical(response.requestOptions.cancelToken, token)) {
            final details = QqApi.responseMapOf(response.data);
            final module = details['req_0'];
            final payload = module is Map ? module['data'] : null;
            final track = payload is Map ? payload['track_info'] : null;
            final pay = track is Map ? track['pay'] : null;
            final number = int.tryParse(songId);
            _qualified =
                _ok(details['code']) &&
                module is Map &&
                _ok(module['code']) &&
                track is Map &&
                track['file'] is Map &&
                track['mid'] is String &&
                (track['mid'] as String).isNotEmpty &&
                (number == null
                    ? track['mid'] == songId
                    : '${track['id']}' == '$number') &&
                pay is Map &&
                _ok(pay['pay_play']);
            if (_qualified) _qualifiedMid = track['mid'] as String;
          }
          handler.next(response);
        },
      ),
    );
  }

  final String songId;
  final CancelToken token;
  final void Function() check;
  bool _qualified = false;
  String? _qualifiedMid;
  Object? _detailFailure;

  @override
  Future<Map<String, dynamic>> getSongUrl(
    String songMid, {
    AudioLevel quality = AudioLevel.low,
  }) async {
    try {
      return await super.getSongUrl(songMid, quality: quality);
    } catch (_) {
      check();
      final failure = _detailFailure;
      if (failure != null) throw failure;
      rethrow;
    }
  }

  @override
  Future<QqSongMetadata?> ensureMetadata(String id) async {
    check();
    try {
      final result = await super.ensureMetadata(id);
      check();
      if (!_qualified) throw SongNotAvailableException(platform: 'QQ');
      return result;
    } catch (error) {
      _detailFailure = error;
      rethrow;
    }
  }

  @override
  Future<Map<String, dynamic>> musicu(Map<String, dynamic> data) {
    check();
    if (data.containsKey('req_1')) {
      final failure = _detailFailure;
      if (failure != null) throw failure;
      if (!_qualified) throw SongNotAvailableException(platform: 'QQ');
      final request = data['req_1'];
      final param = request is Map ? request['param'] : null;
      final mids = param is Map ? param['songmid'] : null;
      final files = param is Map ? param['filename'] : null;
      if (request is! Map ||
          request['module'] != 'music.vkey.GetVkey' ||
          request['method'] != 'UrlGetVkey' ||
          param is! Map ||
          param['uin'] != '0' ||
          data['comm']?['authst'] != null ||
          data.containsKey('req_0') ||
          mids is! List ||
          mids.length != 1 ||
          mids.single != _qualifiedMid ||
          files is! List ||
          files.length != 1 ||
          files.single is! String ||
          !(files.single as String).startsWith('M500')) {
        throw SongNotAvailableException(platform: 'QQ');
      }
    }
    return super.musicu(data);
  }

  static bool _ok(Object? value) => value == 0 || value == '0';
}
