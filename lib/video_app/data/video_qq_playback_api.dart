import '../../l10n/source_strings.dart';

import 'dart:async';

import 'package:dio/dio.dart';

import '../../core/network/api_exception.dart';
import '../../models/audio_quality.dart';
import '../../platform/qq/qq_endpoints.dart';
import '../../platform/qq/qq_api.dart';
import 'video_qq_api.dart';

class QqSongMetadata {
  const QqSongMetadata({
    required this.songMid,
    this.songId,
    this.mediaMid,
    this.songType,
  });
  final String songMid;
  final int? songId, songType;
  final String? mediaMid;
  Map<String, dynamic> get lxInfo => {
    'songmid': songMid,
    if (songId != null) 'songId': songId,
    if (mediaMid != null) 'strMediaMid': mediaMid,
    if (songType != null) 'songtype': songType,
  };
}

class QqMetadataStore {
  final _values = <String, QqSongMetadata>{};
  QqSongMetadata? lookup(String id) => _values[id];
  void capture(Object? value) {
    if (value is List) {
      for (final item in value) {
        capture(item);
      }
      return;
    }
    if (value is! Map) return;
    final mid = (value['mid'] ?? value['songmid'])?.toString();
    final id = int.tryParse('${value['id'] ?? value['songid']}');
    final file = value['file'];
    if (mid != null &&
        mid.isNotEmpty &&
        (file is Map ||
            value.containsKey('songid') ||
            value.containsKey('songtype'))) {
      final previous = _values[mid];
      final media = (file is Map ? file['media_mid'] : value['strMediaMid'])
          ?.toString();
      final info = QqSongMetadata(
        songMid: mid,
        songId: id ?? previous?.songId,
        mediaMid: media?.isNotEmpty == true ? media : previous?.mediaMid,
        songType:
            int.tryParse('${value['type'] ?? value['songtype']}') ??
            previous?.songType,
      );
      _values[mid] = info;
      if (info.songId != null) _values['${info.songId}'] = info;
    }
    for (final child in value.values) {
      if (child is Map || child is List) capture(child);
    }
  }
}

/// 独立入口的新取流适配器；旧 QqApi 和 VideoQqApi 保持原实现。
class VideoQqPlaybackApi extends VideoQqApi {
  VideoQqPlaybackApi({super.dio, QqMetadataStore? metadata})
    : _requestDio = dio,
      metadata = metadata ?? QqMetadataStore();
  final Dio? _requestDio;
  final QqMetadataStore metadata;
  final _details = <String, Future<QqSongMetadata?>>{};
  static final _requestToken = Object();
  Future<T> withCancellation<T>(
    CancelToken token,
    Future<T> Function() request,
  ) => runZoned(request, zoneValues: {_requestToken: token});
  final String _guid =
      (DateTime.now().microsecondsSinceEpoch % 9000000000 + 1000000000)
          .toString();
  @override
  Future<Map<String, dynamic>> musicu(Map<String, dynamic> data) async {
    final token = Zone.current[_requestToken] as CancelToken?;
    final response = token == null || _requestDio == null
        ? await super.musicu(data)
        : QqApi.responseMapOf(
            (await _requestDio.post(
              QqEndpoints.musicu,
              data: data,
              cancelToken: token,
              options: Options(
                contentType: Headers.jsonContentType,
                responseType: ResponseType.json,
              ),
            )).data,
          );
    metadata.capture(response);
    return response;
  }

  Future<QqSongMetadata?> ensureMetadata(String id) async {
    final existing = metadata.lookup(id);
    if (existing?.mediaMid != null && existing?.songId != null) return existing;
    Future<QqSongMetadata?> fetch() async {
      final response = await musicu({
        'comm': {'ct': 19, 'cv': 1845},
        'req_0': {
          'module': 'music.pf_song_detail_svr',
          'method': 'get_song_detail_yqq',
          'param': {
            if (int.tryParse(id) != null)
              'song_id': int.parse(id)
            else
              'song_mid': id,
          },
        },
      });
      metadata.capture(response);
      return metadata.lookup(id);
    }

    if (Zone.current[_requestToken] != null) return fetch();
    final pending = _details.putIfAbsent(id, fetch);
    try {
      return await pending;
    } finally {
      if (identical(_details[id], pending)) {
        unawaited(_details.remove(id));
      }
    }
  }

  @override
  Future<Map<String, dynamic>> getSongUrl(
    String songMid, {
    AudioLevel quality = AudioLevel.low,
  }) async {
    QqSongMetadata? info = metadata.lookup(songMid);
    try {
      info = await ensureMetadata(songMid) ?? info;
    } catch (_) {
      /* 详情不可用时保留已有MID回退。 */
    }
    final token = Zone.current[_requestToken] as CancelToken?;
    if (token?.isCancelled == true) throw token!.cancelError!;
    if (info == null && int.tryParse(songMid) != null) {
      throw ApiException(message: SourceStrings.qqMetadataMissing);
    }
    final cookies = <String, String>{};
    for (final part in (cookie ?? '').split(';')) {
      final separator = part.indexOf('=');
      if (separator > 0) {
        cookies[part.substring(0, separator).trim()] = part
            .substring(separator + 1)
            .trim();
      }
    }
    final uin = (cookies['qqmusic_uin'] ?? cookies['uin'] ?? '0').replaceAll(
      RegExp(r'\D'),
      '',
    );
    final key = cookies['qm_keyst'] ?? cookies['qqmusic_key'];
    final mid = info?.songMid ?? songMid;
    final file = info?.mediaMid ?? '$mid$mid';
    final prefix = switch (quality) {
      AudioLevel.low => 'M500',
      AudioLevel.medium || AudioLevel.high => 'M800',
      AudioLevel.lossless => 'F000',
      AudioLevel.hires => 'RS01',
      AudioLevel.spatial => 'Q000',
      AudioLevel.dolby => 'Q001',
      AudioLevel.master => 'AI00',
    };
    final extension = quality.index >= AudioLevel.lossless.index
        ? 'flac'
        : 'mp3';
    final response = await musicu({
      'comm': {
        'ct': 19,
        'cv': 1845,
        'uin': uin,
        'authst': ?key,
        if (key != null) 'tmeLoginType': 2,
      },
      'req_1': {
        'module': 'music.vkey.GetVkey',
        'method': 'UrlGetVkey',
        'param': {
          'uin': uin,
          'guid': _guid,
          'songmid': [mid],
          'songtype': [info?.songType ?? 0],
          'filename': ['$prefix$file.$extension'],
          'ctx': 0,
        },
      },
    });
    final module = response['req_1'];
    final codes = [response['code'], if (module is Map) module['code']];
    if (codes.any((c) => int.tryParse('$c') == 1000)) {
      throw LoginExpiredException();
    }
    if (codes.any((c) => c != null && int.tryParse('$c') != 0)) {
      throw ApiException(
        message: SourceStrings.qqPlaybackError,
        code: ApiErrorCode.requestFailed,
      );
    }
    return response;
  }
}

class _PublicStandardAttempt {
  _PublicStandardAttempt(this.songId, this.token);
  final String songId;
  final CancelToken token;
  String? publicMid;
}

class IkPublicStandardQqApi extends VideoQqPlaybackApi {
  IkPublicStandardQqApi({required Dio dio}) : super(dio: dio);

  static final _scope = Object();
  static final _attempt = Object();
  static final _cdn = RegExp(
    r'^(https?)://((?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+qqmusic\.qq\.com)(/[a-z0-9_./-]*)?$',
    caseSensitive: false,
  );
  static final _relativeMedia = RegExp(
    r'^/?(?:[a-zA-Z0-9_-]+/)*M500[a-zA-Z0-9_-]+\.mp3$',
  );

  Future<T> withPublicStandardPlayback<T>(
    CancelToken token,
    Future<T> Function() request,
  ) => runZoned(
    () => withCancellation(token, request),
    zoneValues: {_scope: token},
  );

  bool get _anonymous =>
      (cookie?.isEmpty ?? true) &&
      !_requestDio!.options.headers.entries.any(
        (entry) =>
            (entry.key.toLowerCase() == 'cookie' ||
                entry.key.toLowerCase() == 'authorization') &&
            entry.value != null &&
            entry.value != '',
      );

  @override
  Future<Map<String, dynamic>> getSongUrl(
    String songMid, {
    AudioLevel quality = AudioLevel.low,
  }) {
    final token = Zone.current[_scope];
    if (token is! CancelToken || quality != AudioLevel.low || !_anonymous) {
      return super.getSongUrl(songMid, quality: quality);
    }
    return runZoned(
      () => super.getSongUrl(songMid, quality: quality),
      zoneValues: {_attempt: _PublicStandardAttempt(songMid, token)},
    );
  }

  @override
  Future<QqSongMetadata?> ensureMetadata(String id) async {
    final attempt = Zone.current[_attempt];
    if (attempt is! _PublicStandardAttempt ||
        attempt.songId != id ||
        !_anonymous) {
      return super.ensureMetadata(id);
    }
    if (attempt.token.isCancelled) throw attempt.token.cancelError!;
    final number = int.tryParse(id);
    final details = await super.musicu({
      'comm': {'ct': 19, 'cv': 1845},
      'req_0': {
        'module': 'music.pf_song_detail_svr',
        'method': 'get_song_detail_yqq',
        'param': {if (number == null) 'song_mid': id else 'song_id': number},
      },
    });
    final module = details['req_0'];
    final payload = module is Map ? module['data'] : null;
    final track = payload is Map ? payload['track_info'] : null;
    final pay = track is Map ? track['pay'] : null;
    final mid = track is Map ? track['mid'] : null;
    if (_ok(details['code']) &&
        module is Map &&
        _ok(module['code']) &&
        track is Map &&
        track['file'] is Map &&
        mid is String &&
        mid.isNotEmpty &&
        (number == null ? mid == id : '${track['id']}' == '$number') &&
        pay is Map &&
        _ok(pay['pay_play']) &&
        _anonymous &&
        !attempt.token.isCancelled) {
      attempt.publicMid = mid;
    }
    return metadata.lookup(id);
  }

  @override
  Future<Map<String, dynamic>> musicu(Map<String, dynamic> data) async {
    final attempt = Zone.current[_attempt];
    final request = data['req_1'];
    final param = request is Map ? request['param'] : null;
    final mids = param is Map ? param['songmid'] : null;
    final files = param is Map ? param['filename'] : null;
    if (attempt is! _PublicStandardAttempt ||
        attempt.publicMid == null ||
        !_anonymous ||
        request is! Map ||
        request['module'] != 'music.vkey.GetVkey' ||
        request['method'] != 'UrlGetVkey' ||
        param is! Map ||
        param['uin'] != '0' ||
        data['comm']?['authst'] != null ||
        data.containsKey('req_0') ||
        mids is! List ||
        mids.length != 1 ||
        attempt.publicMid != mids.single ||
        files is! List ||
        files.length != 1 ||
        !(files.single is String &&
            (files.single as String).startsWith('M500'))) {
      return super.musicu(data);
    }
    final token = attempt.token;
    if (token.isCancelled) throw token.cancelError!;
    final response = await super.musicu({
      ...data,
      'req_0': {
        'module': 'CDN.SrfCdnDispatchServer',
        'method': 'GetCdnDispatch',
        'param': {'guid': param['guid'], 'calltype': 0, 'userip': ''},
      },
    });
    if (token.isCancelled) throw token.cancelError!;
    if (!_anonymous) throw SongNotAvailableException(platform: 'QQ');
    final module = response['req_1'];
    final outer = int.tryParse('${response['code']}');
    final inner = module is Map ? int.tryParse('${module['code']}') : null;
    if (outer != null && outer != 0 || inner != null && inner != 0) {
      return response;
    }
    if (outer == null || inner == null || module is! Map) {
      throw SongNotAvailableException(platform: 'QQ');
    }
    final payload = module['data'];
    final entries = payload is Map ? payload['midurlinfo'] : null;
    if (entries is! List || entries.length != 1 || entries.single is! Map) {
      throw SongNotAvailableException(platform: 'QQ');
    }
    final entry = entries.single as Map;
    if (entry['freeTrialInfo'] != null) return response;
    final raw = entry['purl'];
    if (!_ok(entry['result']) ||
        (entry['songmid'] != null && entry['songmid'] != attempt.publicMid) ||
        raw is! String ||
        raw.isEmpty) {
      throw SongNotAvailableException(platform: 'QQ');
    }
    final address = Uri.tryParse(raw);
    if (address == null || raw.contains(RegExp(r'[\x00-\x20\x7f\\#]'))) {
      throw SongNotAvailableException(platform: 'QQ');
    }
    if (address.hasScheme) {
      if (!address.isScheme('https') ||
          !raw.toLowerCase().startsWith('https://')) {
        throw SongNotAvailableException(platform: 'QQ');
      }
      final slash = raw.indexOf('/', 'https://'.length);
      if (slash >= 0 &&
          _cdn.hasMatch(raw.substring(0, slash)) &&
          _relativeMedia.hasMatch(raw.substring(slash).split('?').first)) {
        return response;
      }
      throw SongNotAvailableException(platform: 'QQ');
    }
    if (address.hasAuthority ||
        !_relativeMedia.hasMatch(raw.split('?').first)) {
      throw SongNotAvailableException(platform: 'QQ');
    }
    final dispatch = response['req_0'];
    final routed =
        dispatch is Map && _ok(dispatch['code']) && dispatch['data'] is Map
        ? dispatch['data']['sip']
        : null;
    final primary = payload['sip'];
    final bases = [
      if (primary is List) ...primary.whereType<String>(),
      if (routed is List) ...routed.whereType<String>(),
    ];
    for (final scheme in ['https', 'http']) {
      for (final base in bases) {
        final match = _cdn.firstMatch(base);
        if (match == null || match.group(1)!.toLowerCase() != scheme) continue;
        final path = match.group(3) ?? '/';
        if (path.split('/').any((piece) => piece == '..' || piece == '.')) {
          continue;
        }
        final directory = raw.startsWith('/')
            ? ''
            : path.endsWith('/')
            ? path
            : '$path/';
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
