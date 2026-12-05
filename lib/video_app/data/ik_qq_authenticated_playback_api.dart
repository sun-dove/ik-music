import 'dart:async';

import 'package:dio/dio.dart';

import '../../core/network/api_exception.dart';
import '../../models/audio_quality.dart';
import '../../models/platform_type.dart';
import '../../models/song.dart';
import '../../platform/qq/qq_api.dart';
import '../../platform/qq/qq_endpoints.dart';
import '../custom_source/custom_source_models.dart';
import '../multi_source/source_coordinator.dart';
import 'ik_qq_guest_standard_recovery.dart';
import 'video_qq_playback_api.dart';

class IkQqAuthenticatedPlaybackApi extends IkPublicStandardQqApi {
  IkQqAuthenticatedPlaybackApi({required Dio dio, required this._session})
    : _accountDio = dio,
      super(dio: dio) {
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          final attempt = options.extra[_dispatchKey];
          if (attempt is _AccountAttempt && identical(attempt.owner, this)) {
            try {
              attempt.check();
            } catch (error) {
              handler.reject(
                DioException(
                  requestOptions: options,
                  type: DioExceptionType.cancel,
                  error: error,
                ),
              );
              return;
            }
          }
          handler.next(options);
        },
      ),
    );
  }

  final Dio _accountDio;
  final IkQqGuestSession Function() _session;
  static final _scopeKey = Object();
  static const _dispatchKey = 'ik.qqAuthenticatedDispatch';
  static final _media = RegExp(
    r'^/?(?:[a-zA-Z0-9_-]+/)*M500[a-zA-Z0-9_-]+\.mp3$',
  );
  static final _base = RegExp(
    r'^(https?)://((?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+qqmusic\.qq\.com)(/[a-z0-9_./-]*)?$',
    caseSensitive: false,
  );

  _AccountAttempt? get _attempt {
    final value = Zone.current[_scopeKey];
    return value is _AccountAttempt && identical(value.owner, this)
        ? value
        : null;
  }

  Future<T> withAuthenticatedStandardPlayback<T>(
    Song song,
    SourceCandidate candidate,
    CancelToken token,
    Future<T> Function() request, {
    bool windows = false,
    bool smartBalanced = false,
    CustomSourcePurpose purpose = CustomSourcePurpose.play,
  }) {
    if (!windows ||
        !smartBalanced ||
        purpose != CustomSourcePurpose.play ||
        song.platform != PlatformType.qq ||
        !candidate.official ||
        candidate.quality != AudioLevel.low) {
      return request();
    }
    final before = _session();
    if (!before.authenticated || !before.complete || before.busy) {
      return request();
    }
    final attempt = _AccountAttempt(this, song, token, before);
    return runZoned(
      () => withCancellation(token, () async {
        attempt.check();
        final result = await request();
        attempt.check();
        for (final publish in attempt.publications) {
          attempt.check();
          publish();
        }
        return result;
      }),
      zoneValues: {_scopeKey: attempt},
    );
  }

  void publishAuthenticatedResolution(void Function() publish) {
    final attempt = _attempt;
    if (attempt == null) {
      publish();
    } else {
      attempt.check();
      attempt.publications.add(publish);
    }
  }

  @override
  Future<Map<String, dynamic>> getSongUrl(
    String songMid, {
    AudioLevel quality = AudioLevel.low,
  }) async {
    try {
      return await super.getSongUrl(songMid, quality: quality);
    } catch (_) {
      _attempt?.check();
      rethrow;
    }
  }

  bool _matchesRequest(_AccountAttempt attempt, Map<String, dynamic> data) {
    final request = data['req_1'];
    final param = request is Map ? request['param'] : null;
    final comm = data['comm'];
    final mids = param is Map ? param['songmid'] : null;
    final files = param is Map ? param['filename'] : null;
    if (data.keys.any((key) => key != 'comm' && key != 'req_1') ||
        request is! Map ||
        request['module'] != 'music.vkey.GetVkey' ||
        request['method'] != 'UrlGetVkey' ||
        param is! Map ||
        comm is! Map ||
        param['uin'] is! String ||
        !RegExp(r'^[0-9]+$').hasMatch(param['uin'] as String) ||
        BigInt.tryParse(param['uin'] as String) == BigInt.zero ||
        comm['uin'] != param['uin'] ||
        comm['authst'] is! String ||
        (comm['authst'] as String).isEmpty ||
        param['guid'] is! String ||
        (param['guid'] as String).isEmpty ||
        mids is! List ||
        mids.length != 1 ||
        mids.single is! String ||
        files is! List ||
        files.length != 1 ||
        files.single is! String ||
        !RegExp(r'^M500[a-zA-Z0-9_-]+\.mp3$')
            .hasMatch(files.single as String)) {
      return false;
    }
    final number = int.tryParse(attempt.song.id);
    if (number == null) return mids.single == attempt.song.id;
    final info = metadata.lookup(attempt.song.id);
    return info?.songId == number && info?.songMid == mids.single;
  }

  @override
  Future<Map<String, dynamic>> musicu(Map<String, dynamic> data) async {
    final attempt = _attempt;
    if (attempt == null) return super.musicu(data);
    attempt.check();
    final matches = _matchesRequest(attempt, data);
    final response = await super.musicu(data);
    attempt.check();
    if (!matches) return response;
    final module = response['req_1'];
    final payload = module is Map ? module['data'] : null;
    final entries = payload is Map ? payload['midurlinfo'] : null;
    if (entries is! List || entries.isEmpty || entries.first is! Map) {
      return response;
    }
    final entry = entries.first as Map;
    final raw = entry['purl'];
    if (raw is! String || raw.isEmpty) return response;
    final sip = payload['sip'];
    final original = Uri.tryParse(raw)?.hasScheme == true
        ? raw
        : '${sip is List && sip.isNotEmpty ? sip.first : ''}$raw';
    final originalUri = Uri.tryParse(original);
    if (originalUri != null &&
        (originalUri.isScheme('https') || originalUri.isScheme('http')) &&
        originalUri.host.isNotEmpty &&
        originalUri.userInfo.isEmpty) {
      return response;
    }
    final param = data['req_1']['param'] as Map;
    final address = Uri.tryParse(raw);
    final path = raw.split('?').first;
    if (!_ok(response['code']) ||
        module is! Map ||
        !_ok(module['code']) ||
        entries.length != 1 ||
        !_ok(entry['result']) ||
        entry['songmid'] != (param['songmid'] as List).single ||
        entry['freeTrialInfo'] != null ||
        address == null ||
        address.hasScheme ||
        address.hasAuthority ||
        raw.contains(RegExp(r'[\x00-\x20\x7f\\#]')) ||
        !_media.hasMatch(path) ||
        path.split('/').last != (param['filename'] as List).single) {
      return response;
    }
    final List<String>? keys;
    try {
      keys = address.queryParametersAll['vkey'];
    } on FormatException {
      return response;
    }
    if (keys == null ||
        keys.length != 1 ||
        keys.single.trim().isEmpty ||
        (entry.containsKey('vkey') && entry['vkey'] != keys.single)) {
      return response;
    }
    attempt.check();
    final dispatch = QqApi.responseMapOf(
      (await _accountDio.post(
        QqEndpoints.musicu,
        data: {
          'comm': data['comm'],
          'req_0': {
            'module': 'CDN.SrfCdnDispatchServer',
            'method': 'GetCdnDispatch',
            'param': {'guid': param['guid'], 'calltype': 0, 'userip': ''},
          },
        },
        cancelToken: attempt.token,
        options: Options(
          contentType: Headers.jsonContentType,
          responseType: ResponseType.json,
          extra: {
            'video.sessionEpoch.qq': attempt.before.epoch,
            _dispatchKey: attempt,
          },
        ),
      )).data,
    );
    attempt.check();
    final route = dispatch['req_0'];
    if (dispatch['code'] == 1000 ||
        dispatch['code'] == '1000' ||
        route is Map && (route['code'] == 1000 || route['code'] == '1000')) {
      throw LoginExpiredException();
    }
    final routed = route is Map ? route['data'] : null;
    final bases = routed is Map ? routed['sip'] : null;
    if (!_ok(dispatch['code']) ||
        route is! Map ||
        !_ok(route['code']) ||
        bases is! List) {
      throw SongNotAvailableException(platform: 'QQ');
    }
    for (final scheme in ['https', 'http']) {
      for (final base in bases.whereType<String>()) {
        final match = _base.firstMatch(base);
        if (match == null || match.group(1)!.toLowerCase() != scheme) continue;
        final prefix = match.group(3) ?? '/';
        if (prefix.split('/').any((piece) => piece == '.' || piece == '..')) {
          continue;
        }
        final directory = raw.startsWith('/')
            ? ''
            : prefix.endsWith('/')
            ? prefix
            : '$prefix/';
        return {
          ...response,
          'req_1': {
            ...module,
            'data': {
              ...payload,
              'midurlinfo': [
                {...entry, 'purl': 'https://${match.group(2)}$directory$raw'},
              ],
            },
          },
        };
      }
    }
    throw SongNotAvailableException(platform: 'QQ');
  }

  static bool _ok(Object? code) => code == 0 || code == '0';
}

class _AccountAttempt {
  _AccountAttempt(this.owner, this.song, this.token, this.before);

  final IkQqAuthenticatedPlaybackApi owner;
  final Song song;
  final CancelToken token;
  final IkQqGuestSession before;
  final publications = <void Function()>[];

  void check() {
    if (token.isCancelled) throw token.cancelError!;
    final current = owner._session();
    if (current.authenticated != before.authenticated ||
        current.complete != before.complete ||
        current.busy != before.busy ||
        current.epoch != before.epoch ||
        current.revision != before.revision) {
      throw RequestCancelledException();
    }
  }
}
