import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:just_audio/just_audio.dart' show ProcessingState;
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/player/data/playback_keep_alive_service.dart';
import 'package:mconnect/features/player/data/playback_notification_service.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/l10n/ik_playback_notice_strings.dart';
import 'package:mconnect/l10n/video_strings.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/platform/qq/qq_platform.dart';
import 'package:mconnect/video_app/ik/ik_playback_notice.dart';
import 'package:mconnect/video_app/lx_source/lx_runtime.dart';
import 'package:mconnect/video_app/lx_source/lx_runtime_v3.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/multi_source/multi_source_player.dart';
import 'package:mconnect/video_app/multi_source/source_collection.dart';
import 'package:mconnect/video_app/multi_source/source_coordinator.dart';
import 'package:mconnect/video_app/multi_source/source_service.dart';
import 'package:mconnect/video_app/video_preferences.dart';
import 'package:mconnect/video_app/windows/ik_serialized_windows_lx_sandbox.dart';

LxSandbox _underTest(LxSandbox delegate) =>
    IkSerializedWindowsLxSandbox(delegate);

const _limit = Duration(seconds: 4);
const _song = Song(
  id: 'same-song',
  name: '人工重复播放歌曲',
  platform: PlatformType.qq,
  artists: [],
  duration: Duration(seconds: 82),
);
const _nextSong = Song(
  id: 'next-song',
  name: '人工切换歌曲',
  platform: PlatformType.qq,
  artists: [],
  duration: Duration(seconds: 60),
);
const _script = '''
lx.on(lx.EVENT_NAMES.request, ({info}) => new Promise((resolve, reject) => {
  lx.request('https://fixture.example/play/' + info.musicInfo.songmid,
    {method:'GET'}, (error, response, body) => {
      if (error || response.statusCode !== 200) reject(Error('fixture denied'));
      else resolve(body.url);
    });
}));
lx.send(lx.EVENT_NAMES.inited, {sources:{tx:{
  type:'music', actions:['musicUrl'], qualitys:['128k']
}}});
''';

void main() {
  setUp(() => PlatformUtils.setDebugOverride(AppPlatform.windows));
  tearDown(() => PlatformUtils.setDebugOverride(null));

  testWidgets('E1 已证并发脚本错误后重播成功，真实播放器状态清除旧错误组件', (tester) async {
    final oldGate = (await tester.runAsync(() async => _ResponseGate()))!;
    final newGate = (await tester.runAsync(() async => _ResponseGate()))!;
    final fixture = await _mount(tester, [oldGate, newGate], directFirst: true);
    await _startHeld(tester, fixture, oldGate);
    await _releaseAndFinish(tester, fixture, oldGate);
    expect(fixture.host.overlaps, 1);
    expect(fixture.player.state.isPlaying, isFalse);
    expect(fixture.audio.loads, isEmpty);
    expect(fixture.view.details, contains(VideoStrings.lxScriptFailed));
    expect(find.byType(IkPlaybackNotice), findsOneWidget);
    expect(find.text(IkPlaybackNoticeStrings.failed), findsOneWidget);
    await tester.tap(find.text(IkPlaybackNoticeStrings.details));
    await tester.pumpAndSettle();
    expect(find.text(fixture.view.details), findsOneWidget);

    await _startHeld(tester, fixture, newGate);
    expect(fixture.player.state.error, isNull);
    expect(find.byType(IkPlaybackNotice), findsNothing);
    expect(find.text('正在解析'), findsOneWidget);
    expect(find.text('正在播放'), findsNothing);
    await _releaseAndFinish(tester, fixture, newGate);
    expect(fixture.host.overlaps, 1, reason: '新轮不能再次制造旧并发错误');
    expect(fixture.player.state.isPlaying, isTrue);
    expect(fixture.player.state.isTransitioning, isFalse);
    expect(fixture.player.state.error, isNull);
    expect(fixture.view.sourceName, '人工备用源');
    expect(fixture.view.canContinue, isFalse);
    expect(fixture.view.details, isNot(contains(VideoStrings.lxScriptFailed)));
    expect(fixture.audio.loads, ['https://media.example/same-song.mp3']);
    expect(fixture.audio.playCalls, 1);
    expect(find.text('正在播放'), findsOneWidget);
    expect(find.byType(IkPlaybackNotice), findsNothing);
    for (final seconds in [1, 2]) {
      fixture.audio.tick(Duration(seconds: seconds));
      await tester.pump();
      expect(fixture.player.state.position, Duration(seconds: seconds));
    }
    expect(fixture.errors, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('E2 实际暂停操作撤销并发取流，迟到回调不加载或假显示播放', (tester) async {
    final gate = (await tester.runAsync(() async => _ResponseGate()))!;
    final fixture = await _mount(tester, [gate]);
    await _startHeld(tester, fixture, gate);
    await tester.runAsync(() async {
      await fixture.player.pause();
      await fixture.action;
      await gate.exited.future.timeout(_limit);
      await fixture.sandbox.settle();
    });
    await tester.pumpAndSettle();
    expect(fixture.host.overlaps, 0);
    expect(fixture.host.delivered, isEmpty);
    expect(fixture.audio.loads, isEmpty);
    expect(fixture.audio.playCalls, 0);
    expect(fixture.player.state.isPlaying, isFalse);
    expect(fixture.player.state.isTransitioning, isFalse);
    expect(fixture.player.state.error, isNull);
    expect(fixture.view.sourceName, isNull);
    expect(fixture.view.details, isEmpty);
    expect(fixture.view.canContinue, isFalse);
    expect(find.byType(IkPlaybackNotice), findsNothing);
    expect(find.text('正在播放'), findsNothing);
    expect(find.text('正在解析'), findsNothing);
    expect(fixture.errors, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('E3 实际换曲撤销旧轮，只加载新歌曲且旧回调不能覆盖来源', (tester) async {
    final gate = (await tester.runAsync(() async => _ResponseGate()))!;
    final fixture = await _mount(tester, [gate]);
    await _startHeld(tester, fixture, gate);
    await tester.runAsync(() async {
      fixture.start(_nextSong);
      await fixture.action;
      await gate.exited.future.timeout(_limit);
      await Future.wait(fixture.actions).timeout(_limit);
      await fixture.sandbox.settle();
    });
    await tester.pumpAndSettle();
    expect(fixture.host.overlaps, 0);
    expect(fixture.host.delivered, ['next-song']);
    expect(fixture.audio.loads, ['https://media.example/next-song.mp3']);
    expect(fixture.audio.playCalls, 1);
    expect(fixture.player.state.currentSong, _nextSong);
    expect(fixture.player.state.isPlaying, isTrue);
    expect(fixture.player.state.isTransitioning, isFalse);
    expect(fixture.player.state.error, isNull);
    expect(fixture.view.sourceName, '人工备用源');
    expect(fixture.view.details, isNot(contains(VideoStrings.lxScriptFailed)));
    expect(find.text('正在播放'), findsOneWidget);
    expect(find.byType(IkPlaybackNotice), findsNothing);
    fixture.audio.tick(const Duration(seconds: 2));
    await tester.pump();
    expect(fixture.player.state.position, const Duration(seconds: 2));
    expect(fixture.errors, isEmpty);
    expect(tester.takeException(), isNull);
  });
}

Future<_Fixture> _mount(
  WidgetTester tester,
  List<_ResponseGate> gates, {
  bool directFirst = false,
}) async {
  final fixture = (await tester.runAsync(
    () async => _Fixture(gates, directFirst: directFirst),
  ))!;
  addTearDown(() => fixture.close(tester));
  await tester.pumpWidget(_NoticeHost(fixture));
  return fixture;
}

Future<void> _startHeld(
  WidgetTester tester,
  _Fixture fixture,
  _ResponseGate gate,
) async {
  await tester.runAsync(() async {
    fixture.start(_song);
    await gate.entered.future.timeout(_limit);
    await gate.drainRequested.future.timeout(_limit);
  });
  await tester.pump();
}

Future<void> _releaseAndFinish(
  WidgetTester tester,
  _Fixture fixture,
  _ResponseGate gate,
) async {
  await tester.runAsync(() async {
    gate.resume();
    await fixture.action;
    await fixture.sandbox.settle();
  });
  await tester.pumpAndSettle();
}

class _Fixture extends ChangeNotifier {
  _Fixture(List<_ResponseGate> gates, {required bool directFirst}) {
    host = _SinkBoundarySandbox(gates);
    sandbox = _ObservedSandbox(
      host,
      _underTest(host),
      directFirst: directFirst,
    );
    dio = Dio()..httpClientAdapter = _FixtureHttpAdapter();
    final engine = LxSourceRuntimeV3(
      sandbox: sandbox,
      dio: dio,
      vendors: '',
      environment: 'desktop',
      timeout: _limit,
    );
    settings = SourceSettings(VideoPreferences(_MemoryBox()))
      ..value = SourceCollection(
        autoSwitch: true,
        sourceFirst: true,
        entries: [
          SourceEntry(
            'fixture-source',
            LxSourceConfig(
              name: '人工备用源',
              version: '1',
              origin: Uri.parse('https://fixture.example/source.js'),
              script: _script,
              sha256: 'public-fixture',
              enabled: true,
              sources: const {
                'tx': ['128k'],
              },
            ),
          ),
        ],
      );
    final service = MultiSourceService(
      engine: engine,
      platformResolver: (_) => QqPlatform(),
      officialResolve: (_, _, _) async =>
          throw const SourceFailure('url', '人工官方对照无地址'),
    );
    player = MultiSourceVideoPlayerNotifier(
      settings: settings,
      router: PreparedSourceRouter(
        platformResolver: (_) => QqPlatform(),
        fixedQuality: (_) => AudioLevel.low,
      ),
      quickSourceRecovery: true,
      preservePlaybackOnSettingsChange: true,
      quickBudget: const Duration(seconds: 6),
      quickResolveTimeout: _limit,
      quickLoadTimeout: _limit,
      resolve: (song, candidate, token) =>
          service.resolve(song, candidate, token),
      onProgress: (next) {
        view = next;
        notifyListeners();
      },
      audioController: audio,
      audioControllerFactory: () => audio,
      notificationController: const NoopPlaybackNotificationController(),
      keepAliveController: const NoopPlaybackKeepAliveController(),
    );
    unlisten = player.addListener(
      (_) => notifyListeners(),
      fireImmediately: false,
    );
  }

  final executionZone = Zone.current;
  final audio = _Audio();
  final actions = <Future<void>>[];
  final errors = <Object>[];
  late final _SinkBoundarySandbox host;
  late final _ObservedSandbox sandbox;
  late final Dio dio;
  late final SourceSettings settings;
  late final MultiSourceVideoPlayerNotifier player;
  late final void Function() unlisten;
  SourcePlaybackView view = const SourcePlaybackView();
  Future<void>? action;
  bool _closed = false;

  void start(Song song) {
    action = executionZone
        .run(() => player.playSong(song))
        .then<void>(
          (_) {},
          onError: (Object error, StackTrace stack) => errors.add(error),
        );
    actions.add(action!);
  }

  Future<void> close(WidgetTester tester) async {
    if (_closed) return;
    _closed = true;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      await player.pause();
      for (final gate in host.gates) {
        gate.resume();
      }
      await Future.wait(actions).timeout(const Duration(seconds: 6));
      await sandbox.settle();
      unlisten();
      player.dispose();
      settings.dispose();
      dio.close(force: true);
      await Future<void>.delayed(Duration.zero);
    });
    super.dispose();
    await tester.pump();
  }
}

class _NoticeHost extends StatelessWidget {
  const _NoticeHost(this.fixture);
  final _Fixture fixture;

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: Scaffold(
      body: Center(
        child: ListenableBuilder(
          listenable: fixture,
          builder: (context, _) {
            final state = fixture.player.state;
            final source = fixture.view;
            final failed =
                state.error?.isNotEmpty == true &&
                !state.isPlaying &&
                !state.isTransitioning &&
                !source.busy;
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  state.isTransitioning
                      ? '正在解析'
                      : state.isPlaying
                      ? '正在播放'
                      : '未播放',
                ),
                if (failed)
                  IkPlaybackNotice(
                    title: IkPlaybackNoticeStrings.failed,
                    reason: state.error!,
                    details: source.details,
                    actionLabel: '重试',
                    onAction: () => fixture.start(_song),
                  ),
              ],
            );
          },
        ),
      ),
    ),
  );
}

class _MemoryBox extends Fake implements Box {
  @override
  dynamic get(dynamic key, {dynamic defaultValue}) => defaultValue;
}

class _Audio implements PlayerAudioController {
  final positions = StreamController<Duration>.broadcast();
  final events = StreamController<AudioPlaybackState>.broadcast();
  final loads = <String>[];
  int playCalls = 0;
  bool active = false;
  Duration currentPosition = Duration.zero;

  @override
  bool get playing => active;
  @override
  Duration get position => currentPosition;
  @override
  double get volume => 1;
  @override
  Stream<Duration> get positionStream => positions.stream;
  @override
  Stream<Duration?> get durationStream => const Stream.empty();
  @override
  Stream<AudioPlaybackState> get playerStateStream => events.stream;
  @override
  Future<void> setUrl(String url) async {
    currentPosition = Duration.zero;
    loads.add(url);
  }

  @override
  Future<void> play() async {
    playCalls++;
    active = true;
    events.add(
      const AudioPlaybackState(
        playing: true,
        processingState: ProcessingState.ready,
      ),
    );
  }

  void tick(Duration value) {
    currentPosition = value;
    positions.add(value);
  }

  @override
  Future<void> stop() async => active = false;
  @override
  Future<void> pause() async => active = false;
  @override
  Future<void> seek(Duration position) async => currentPosition = position;
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> applyEqualizer({
    required bool enabled,
    required List<double> bandGains,
  }) async {}
  @override
  Future<void> dispose() async {
    await positions.close();
    await events.close();
  }
}

class _ResponseGate {
  final entered = Completer<void>();
  final drainRequested = Completer<void>();
  final released = Completer<void>();
  final exited = Completer<void>();

  void resume() {
    if (!released.isCompleted) released.complete();
  }
}

class _ObservedSandbox implements LxSandbox {
  _ObservedSandbox(this.host, this.serialized, {required this.directFirst});
  final _SinkBoundarySandbox host;
  final LxSandbox serialized;
  final bool directFirst;
  final routes = <String, LxSandbox>{};
  final gates = <String, _ResponseGate?>{};
  final pending = <Future<void>>[];

  @override
  Future<void> create(String id) {
    final index = routes.length;
    final delegate = directFirst && index == 0 ? host : serialized;
    routes[id] = delegate;
    gates[id] = index < host.gates.length ? host.gates[index] : null;
    return delegate.create(id);
  }

  @override
  Future<void> close(String id) => routes[id]!.close(id);

  @override
  Future<String> evaluate(String id, String code) {
    final result = routes[id]!.evaluate(id, code);
    pending.add(
      result.then<void>((_) {}, onError: (Object error, StackTrace stack) {}),
    );
    final gate = gates[id];
    if (code == '__lxHost.drain()' &&
        gate != null &&
        gate.entered.isCompleted &&
        !gate.exited.isCompleted &&
        !gate.drainRequested.isCompleted) {
      gate.drainRequested.complete();
    }
    return result;
  }

  Future<void> settle() async {
    await Future.wait(pending).timeout(_limit);
  }
}

class _SinkBoundarySandbox implements LxSandbox {
  _SinkBoundarySandbox(this.gates);
  final List<_ResponseGate> gates;
  final sessions = <String, _Session>{};
  final delivered = <String>[];
  int overlaps = 0;

  @override
  Future<void> create(String id) async {
    final index = sessions.length;
    sessions[id] = _Session(index < gates.length ? gates[index] : null);
  }

  @override
  Future<void> close(String id) async {
    final session = sessions[id];
    if (session == null || session.closed) return;
    session.closed = true;
    session.gate?.resume();
  }

  @override
  Future<String> evaluate(String id, String code) async {
    final session = sessions[id];
    if (session == null || session.closed) {
      throw const LxSourceException('cancelled', '人工沙箱已关闭');
    }
    if (session.busy) {
      overlaps++;
      throw StateError('StreamSink is bound to a stream');
    }
    session.busy = true;
    try {
      if (code.endsWith(';"loaded";')) {
        if (!code.contains(_script)) throw StateError('未收到人工脚本');
        session.loaded = true;
      } else if (code.startsWith('__lxHost.resolve(')) {
        final request =
            jsonDecode(code.substring(17, code.lastIndexOf(');'))) as Map;
        final music = (request['info'] as Map)['musicInfo'] as Map;
        session.songId = music['songmid'] as String;
      } else if (code.startsWith('__lxHost.response(')) {
        final gate = session.gate;
        if (gate != null) {
          gate.entered.complete();
          try {
            await gate.released.future;
            if (session.closed) {
              throw const LxSourceException('cancelled', '人工沙箱已关闭');
            }
          } finally {
            gate.exited.complete();
          }
        }
        final response = jsonDecode(
          code.substring(code.indexOf(',') + 1, code.lastIndexOf(');')),
        ) as Map;
        delivered.add(session.songId!);
        session.result = (response['body'] as Map)['url'] as String;
      } else if (code == '__lxHost.drain()') {
        final request = session.songId != null && !session.requested;
        if (request) session.requested = true;
        return jsonEncode({
          'ready': session.loaded,
          'sources': {
            'tx': {
              'type': 'music',
              'actions': ['musicUrl'],
              'qualitys': ['128k'],
            },
          },
          'queue': [
            if (request)
              {
                'id': 1,
                'url': 'https://fixture.example/play/${session.songId}',
                'options': {'method': 'GET'},
              },
          ],
          'done': session.result != null,
          'result': session.result,
          'error': null,
        });
      }
      return '';
    } finally {
      session.busy = false;
    }
  }
}

class _Session {
  _Session(this.gate);
  final _ResponseGate? gate;
  bool loaded = false, requested = false, busy = false, closed = false;
  String? songId, result;
}

class _FixtureHttpAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.uri.scheme != 'https' ||
        options.uri.host != 'fixture.example' ||
        options.method != 'GET') {
      throw StateError('人工门出现未声明请求');
    }
    return ResponseBody.fromString(
      jsonEncode({
        'url': 'https://media.example/${options.uri.pathSegments.last}.mp3',
      }),
      200,
    );
  }

  @override
  void close({bool force = false}) {}
}
