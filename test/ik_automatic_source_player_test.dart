import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:just_audio/just_audio.dart' show ProcessingState;
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/player/data/playback_keep_alive_service.dart';
import 'package:mconnect/features/player/data/playback_notification_service.dart';
import 'package:mconnect/features/player/data/player_audio_controller.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/platform/qq/qq_platform.dart';
import 'package:mconnect/video_app/built_in/catalog_coordinator.dart';
import 'package:mconnect/video_app/built_in/catalog_player.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/multi_source/balanced_source_planner.dart';
import 'package:mconnect/video_app/multi_source/multi_source_player.dart';
import 'package:mconnect/video_app/multi_source/source_collection.dart';
import 'package:mconnect/video_app/multi_source/source_coordinator.dart';
import 'package:mconnect/video_app/video_preferences.dart';

import 'support/content_page_fakes.dart' show IdleAudioController;

const _song = Song(
  id: 'one',
  name: '第一首',
  platform: PlatformType.qq,
  artists: [],
);
const _other = Song(
  id: 'two',
  name: '第二首',
  platform: PlatformType.qq,
  artists: [],
);

class _Box extends Fake implements Box {
  @override
  dynamic get(dynamic key, {dynamic defaultValue}) => defaultValue;

  @override
  Future<void> putAll(Map<dynamic, dynamic> entries) async {}
}

class _CatalogCoordinator extends Fake implements IkSourceCatalogCoordinator {}

class _Audio extends IdleAudioController {
  final loads = <String>[];
  final positions = StreamController<Duration>.broadcast();
  final events = StreamController<AudioPlaybackState>.broadcast();
  bool active = false;
  @override
  bool get playing => active;
  @override
  Stream<Duration> get positionStream => positions.stream;
  @override
  Stream<AudioPlaybackState> get playerStateStream => events.stream;
  @override
  Duration position = Duration.zero;

  @override
  Future<void> setUrl(String url) async {
    loads.add(url);
    position = Duration.zero;
  }

  @override
  Future<void> play() async {
    active = true;
    events.add(
      const AudioPlaybackState(
        playing: true,
        processingState: ProcessingState.ready,
      ),
    );
  }

  @override
  Future<void> pause() async {
    active = false;
    events.add(
      const AudioPlaybackState(
        playing: false,
        processingState: ProcessingState.ready,
      ),
    );
  }

  @override
  Future<void> stop() async => active = false;

  Future<void> advance() async {
    position = const Duration(milliseconds: 80);
    positions.add(position);
    await Future<void>.delayed(Duration.zero);
  }
}

class _Request {
  _Request(this.song, this.candidate, this.token, this.started);
  final Song song;
  final SourceCandidate candidate;
  final CancelToken token;
  final int started;
  final result = Completer<ResolvedSource>();
  String get url => 'https://media.example/${song.id}/${candidate.key}';

  void succeed() {
    if (!result.isCompleted) {
      result.complete(ResolvedSource(candidate, Uri.parse(url)));
    }
  }

  void reject() =>
      result.completeError(const SourceFailure('upstream', '上游没有可用地址'));
}

class _Fixture {
  _Fixture({
    required AppPlatform platform,
    bool automatic = true,
    bool adaptive = false,
    bool balanced = false,
    Duration search = const Duration(seconds: 30),
    Duration hedge = const Duration(seconds: 1),
  }) {
    PlatformUtils.setDebugOverride(platform);
    settings.value = SourceCollection(
      autoSwitch: true,
      entries: [
        for (final id in ['A', 'B'])
          SourceEntry(
            id,
            LxSourceConfig(
              name: id,
              version: '1',
              origin: Uri.https('fixture.example', '/$id.js'),
              script: 'fixture',
              sha256: id,
              enabled: true,
              sources: const {
                'tx': ['128k'],
              },
            ),
          ),
      ],
    );
    player = MultiSourceVideoPlayerNotifier(
      settings: settings,
      router: PreparedSourceRouter(
        platformResolver: (_) => QqPlatform(),
        fixedQuality: (_) => AudioLevel.low,
      ),
      quickSourceRecovery: true,
      quickBudget: const Duration(seconds: 15),
      quickResolveTimeout: const Duration(seconds: 5),
      preservePlaybackOnSettingsChange: platform == AppPlatform.windows,
      balancedPlanner: BalancedSourcePlanner(),
      smartBalancedEnabled: () => balanced,
      resolve: (song, candidate, token) {
        final next = _Request(
          song,
          candidate,
          token,
          clock.elapsedMilliseconds,
        );
        requests.add(next);
        waiters.remove(requests.length - 1)?.complete(next);
        respond?.call(next);
        return next.result.future;
      },
      audioController: audio,
      audioControllerFactory: () => audio,
      notificationController: const NoopPlaybackNotificationController(),
      keepAliveController: const NoopPlaybackKeepAliveController(),
      onProgress: views.add,
    );
    if (automatic) {
      player.enableAutomaticSourcePlayback(
        searchTimeout: search,
        hedgeDelay: hedge,
      );
    }
    if (adaptive) player.enableAdaptiveSourceHedging();
    if (balanced) player.enableResilientBalancedRecovery();
    player.enableAndroidStableMediaResume();
    addTearDown(() async {
      player.cancelSourceAttempts();
      for (final request in requests) {
        request.succeed();
      }
      await Future<void>.delayed(Duration.zero);
      player.dispose();
      await audio.positions.close();
      await audio.events.close();
      settings.dispose();
    });
  }

  final settings = SourceSettings(VideoPreferences(_Box()));
  final audio = _Audio();
  final clock = Stopwatch()..start();
  final requests = <_Request>[];
  final waiters = <int, Completer<_Request>>{};
  final views = <SourcePlaybackView>[];
  void Function(_Request)? respond;
  late final MultiSourceVideoPlayerNotifier player;

  Future<_Request> at(int index) => index < requests.length
      ? Future.value(requests[index])
      : (waiters[index] ??= Completer<_Request>()).future.timeout(
          const Duration(seconds: 7),
        );

  Future<int> firstProgress() async {
    await Future<void>.delayed(const Duration(milliseconds: 80));
    await audio.advance();
    expect(player.state.position, const Duration(milliseconds: 80));
    return clock.elapsedMilliseconds;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => PlatformUtils.setDebugOverride(null));

  for (final known in [false, true]) {
    test('Windows均衡初探保留慢源完整机会，已播响=$known', () async {
      final f = _Fixture(
        platform: AppPlatform.windows,
        adaptive: true,
        balanced: true,
      );
      if (known) {
        f.respond = (request) {
          if (request.candidate.id == 'A') {
            request.succeed();
          } else {
            request.reject();
          }
        };
        await f.player.playSong(_song);
        await f.firstProgress();
      }
      final firstRequest = f.requests.length;
      final firstLoad = f.audio.loads.length;
      final delayTimers = <Timer>[];
      addTearDown(() {
        for (final timer in delayTimers) {
          timer.cancel();
        }
      });
      f.respond = (request) {
        if (request.candidate.id == 'A') {
          delayTimers.add(Timer(const Duration(seconds: 6), request.succeed));
        } else {
          request.reject();
        }
      };
      await f.player.playSong(_other);
      final attempts = f.requests
          .skip(firstRequest)
          .where((request) => request.candidate.id == 'A')
          .toList();
      expect(attempts, hasLength(known ? 1 : 2));
      expect(f.audio.loads.length - firstLoad, 1);
      expect(f.audio.loads.last, attempts.last.url);
      expect(f.player.state.isPlaying, isTrue);
      if (!known) {
        expect(attempts.first.token.isCancelled, isTrue);
        expect(
          attempts[1].started - attempts[0].started,
          greaterThanOrEqualTo(4900),
        );
      }
    });
  }

  for (final platform in [AppPlatform.android, AppPlatform.windows]) {
    for (final scenario in [
      'official',
      'cold_fallback',
      'warm_fallback',
      'cross_song_cold_fallback',
      'cross_song_warm_fallback',
    ]) {
      test('起播基准 ${platform.name} $scenario', () async {
        final samples = <Map<String, int>>[];
        for (var sample = 0; sample < 3; sample++) {
          final f = _Fixture(
            platform: platform,
            adaptive: const bool.fromEnvironment('ADAPTIVE_SOURCE_HEDGING'),
          );
          void fallback(_Request request) {
            if (request.candidate.official) {
              request.reject();
            } else if (request.candidate.id == 'B') {
              Timer(const Duration(milliseconds: 300), request.succeed);
            }
          }

          if (scenario == 'warm_fallback' ||
              scenario == 'cross_song_warm_fallback') {
            f.respond = fallback;
            await f.player.playSong(_song);
            await f.firstProgress();
            // 预热轨推进到下一秒，重播后 80 毫秒能跨过控制器的逐秒节流。
            f.audio.position = const Duration(seconds: 1);
            f.audio.positions.add(f.audio.position);
            await Future<void>.delayed(Duration.zero);
          }
          final firstRequest = f.requests.length;
          final firstLoad = f.audio.loads.length;
          final started = f.clock.elapsedMilliseconds;
          var address = 0;
          f.respond = (request) {
            final success = scenario == 'official'
                ? request.candidate.official
                : request.candidate.id == 'B';
            if (success) {
              Timer(
                Duration(milliseconds: scenario == 'official' ? 150 : 300),
                () {
                  address = f.clock.elapsedMilliseconds - started;
                  request.succeed();
                },
              );
            } else if (request.candidate.official &&
                scenario != 'warm_fallback') {
              request.reject();
            }
          };
          await f.player.playSong(
            scenario.startsWith('cross_song_') ? _other : _song,
          );
          final heard = await f.firstProgress();
          expect(f.player.state.isPlaying, isTrue);
          expect(f.audio.loads.length - firstLoad, 1);
          expect(f.views.any((view) => view.canContinue), isFalse);
          samples.add({
            'addressMs': address,
            'progressMs': heard - started,
            'requests': f.requests.length - firstRequest,
            'loads': f.audio.loads.length - firstLoad,
          });
        }
        debugPrint(
          'PERF ${jsonEncode({'platform': platform.name, 'scenario': scenario, 'samples': samples})}',
        );
      });
    }
  }

  test('正式目录入口沿用同一音质候选范围', () {
    final f = _Fixture(platform: AppPlatform.windows);
    final player = IkCatalogPlayerNotifier(
      catalogCoordinator: _CatalogCoordinator(),
      settings: f.settings,
      router: PreparedSourceRouter(
        platformResolver: (_) => QqPlatform(),
        fixedQuality: (_) => AudioLevel.low,
      ),
      resolve: (_, _, _) => throw UnimplementedError(),
    );
    addTearDown(player.dispose);
    for (final highest in [false, true]) {
      f.settings.value = f.settings.value.copyWith(highestQuality: highest);
      expect(
        player.candidatesFor(_song, AudioLevel.high).map((c) => c.key),
        f.player.candidatesFor(_song, AudioLevel.high).map((c) => c.key),
      );
    }
  });

  for (final automatic in [false, true]) {
    test('官方150毫秒直达，播放前后不发备用请求，自动选源=$automatic', () async {
      final f = _Fixture(platform: AppPlatform.android, automatic: automatic);
      final start = f.clock.elapsedMilliseconds;
      final action = f.player.playSong(_song);
      final official = await f.at(0);
      expect(official.candidate.official, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      final resolved = f.clock.elapsedMilliseconds;
      official.succeed();
      await action;
      final heard = await f.firstProgress();
      expect(f.requests, hasLength(1));
      expect(f.audio.loads, [official.url]);
      expect(f.player.state.isPlaying, isTrue);
      expect(f.views.where((v) => v.busy).any((v) => v.automatic), automatic);
      debugPrint(
        '官方直达 auto=$automatic 地址=${resolved - start}ms 首次进度=${heard - start}ms 请求数=${f.requests.length}',
      );
    });
  }

  for (final (platform, automatic) in [
    (AppPlatform.android, false),
    (AppPlatform.android, true),
    (AppPlatform.windows, true),
  ]) {
    test('$platform 官方失败、A挂起、B在300毫秒返回，由B独占播放，自动选源=$automatic', () async {
      final f = _Fixture(platform: platform, automatic: automatic);
      final start = f.clock.elapsedMilliseconds;
      final action = f.player.playSong(_song);
      (await f.at(0)).reject();
      final a = await f.at(1);
      final b = await f.at(2);
      expect([a.candidate.id, b.candidate.id], ['A', 'B']);
      if (automatic) {
        expect(a.token.isCancelled, isFalse, reason: 'A 的单请求期限仍有余量时 B 已启动');
      }
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final resolved = f.clock.elapsedMilliseconds;
      b.succeed();
      await action;
      final heard = await f.firstProgress();
      a.succeed();
      await Future<void>.delayed(Duration.zero);
      expect(f.audio.loads, [b.url]);
      expect(f.player.state.isPlaying, isTrue);
      expect(f.views.any((v) => v.canContinue), isFalse);
      if (automatic) {
        final requestCount = f.requests.length;
        final position = f.player.state.position;
        await f.player.pause();
        expect(f.player.state.isPlaying, isFalse);
        expect(f.player.state.position, position);
        expect(f.requests, hasLength(requestCount));
        expect(f.audio.loads, [b.url]);
        await f.player.togglePlay();
        await Future<void>.delayed(Duration.zero);
        expect(f.player.state.isPlaying, isTrue);
        expect(f.player.state.position, position);
        expect(f.requests, hasLength(requestCount));
        expect(f.audio.loads, [b.url]);
        final nextPosition = position + const Duration(seconds: 1);
        f.audio.position = nextPosition;
        f.audio.positions.add(nextPosition);
        await Future<void>.delayed(Duration.zero);
        expect(f.player.state.position, nextPosition);
      }
      debugPrint(
        '慢源接手 ${platform.name} auto=$automatic A至B=${b.started - a.started}ms 地址=${resolved - start}ms 首次进度=${heard - start}ms',
      );
    });
  }

  test('同曲再播保留官方首选，只在备用的进度前进后优先复用该备用', () async {
    final f = _Fixture(
      platform: AppPlatform.android,
      hedge: const Duration(milliseconds: 30),
    );
    for (final heard in [false, true]) {
      final first = f.requests.length;
      final action = f.player.playSong(_song);
      final official = await f.at(first);
      expect(official.candidate.official, isTrue);
      official.reject();
      final a = await f.at(first + 1);
      expect(a.candidate.id, 'A');
      final b = await f.at(first + 2);
      expect(b.candidate.id, 'B');
      b.succeed();
      await action;
      if (heard) await f.firstProgress();
      a.succeed();
    }
    final first = f.requests.length;
    final replay = f.player.playSong(_song);
    final official = await f.at(first);
    expect(official.candidate.official, isTrue);
    official.reject();
    final cached = await f.at(first + 1);
    expect(cached.candidate.id, 'B');
    cached.succeed();
    await replay;
  });

  for (final interruption in ['暂停', '取消', '切歌']) {
    test('并发解析中$interruption，旧请求迟到不打开音频', () async {
      final f = _Fixture(
        platform: AppPlatform.android,
        hedge: const Duration(milliseconds: 30),
      );
      final previous = f.player.playSong(_song);
      final official = await f.at(0);
      final a = await f.at(1);
      if (interruption == '切歌') {
        final current = f.player.playSong(_other);
        final next = await f.at(2);
        expect(next.song.id, _other.id);
        next.succeed();
        await current;
        expect(f.audio.loads, [next.url]);
      } else if (interruption == '暂停') {
        await f.player.pause();
      } else {
        f.player.cancelSourceAttempts();
      }
      official.succeed();
      a.succeed();
      await previous;
      expect(official.token.isCancelled && a.token.isCancelled, isTrue);
      expect(f.audio.loads.where((url) => url.contains('/one/')), isEmpty);
      expect(f.player.state.isPlaying, interruption == '切歌');
    });
  }

  for (final platform in [AppPlatform.android, AppPlatform.windows]) {
    for (final preference in ['设置最高可用', '显式最高可用', '固定档位']) {
      test('$platform 切换音质尊重$preference', () async {
        final f = _Fixture(platform: platform);
        final initial = f.player.playSong(_song);
        (await f.at(0)).succeed();
        await initial;
        await f.settings.save(
          f.settings.value.copyWith(highestQuality: preference == '设置最高可用'),
        );
        final action = f.player.switchQuality(
          AudioLevel.high,
          preferHighest: preference == '显式最高可用',
        );
        final first = await f.at(1);
        if (preference == '固定档位') {
          expect(first.candidate.quality, AudioLevel.high);
          first.reject();
          await action;
          expect(f.requests, hasLength(2));
          expect(f.player.state.isPlaying, isFalse);
        } else {
          expect(first.candidate.quality, AudioLevel.hires);
          first.reject();
          final fallback = await f.at(2);
          expect(fallback.candidate.quality, AudioLevel.lossless);
          fallback.succeed();
          await action;
          expect(f.audio.loads.last, fallback.url);
          expect(f.player.state.isPlaying, isTrue);
        }
      });
    }
  }

  test('达到总截止即终止等待，未完成的候选迟到也不能起播', () async {
    final f = _Fixture(
      platform: AppPlatform.android,
      search: const Duration(milliseconds: 240),
      hedge: const Duration(milliseconds: 40),
    );
    final action = f.player.playSong(_song);
    final official = await f.at(0);
    final a = await f.at(1);
    await action.timeout(const Duration(seconds: 2));
    expect(f.player.state.isTransitioning, isFalse);
    expect(f.player.state.isPlaying, isFalse);
    expect(f.player.state.error, contains('超时'));
    expect(f.views.last.automatic, isTrue);
    expect(f.views.last.canContinue, isTrue);
    expect(official.token.isCancelled && a.token.isCancelled, isTrue);
    for (final request in f.requests) {
      request.succeed();
    }
    await Future<void>.delayed(Duration.zero);
    expect(f.audio.loads, isEmpty);
    final firstUntried = f.requests.length;
    final retry = f.player.continueSources();
    final b = await f.at(firstUntried);
    expect(b.candidate.id, 'B');
    b.succeed();
    await retry;
    expect(f.audio.loads, [b.url]);
    expect(f.player.state.isPlaying, isTrue);
  });
}
