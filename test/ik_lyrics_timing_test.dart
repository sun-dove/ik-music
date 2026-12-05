import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/features/player/data/playback_keep_alive_service.dart';
import 'package:mconnect/features/player/data/playback_notification_service.dart';
import 'package:mconnect/features/player/presentation/providers/lyrics_provider.dart';
import 'package:mconnect/features/player/presentation/providers/lyrics_offset_provider.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/lyrics/models/lyrics_line.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/ik/ik_playback_lyrics.dart';
import 'package:mconnect/video_app/ik/ik_playback_clock.dart';
import 'package:mconnect/video_app/ik/ik_lyrics_frame.dart';
import 'package:mconnect/video_app/ui/video_theme.dart';
import 'package:mconnect/video_app/windows/windows_player_page.dart';

import 'support/content_page_fakes.dart' show IdleAudioController;

const _song = Song(
  id: 'lyrics-subsecond-clock',
  platform: PlatformType.qq,
  name: '歌词时间轴确定性验收',
  artists: [],
  duration: Duration(seconds: 30),
);

const _document = LyricsDocument(
  format: LyricsFormat.lrc,
  lines: [
    LyricsLine(timestamp: Duration.zero, text: '边界前一行'),
    LyricsLine(timestamp: Duration(milliseconds: 10100), text: '十秒一百毫秒应立即高亮'),
    LyricsLine(timestamp: Duration(seconds: 20), text: '二十秒后一行'),
  ],
);

const _sampleMilliseconds = [10000, 10100, 10350, 10900, 11000];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('LYRIC CLOCK 旧PlayerNotifier保留整秒节流兼容反证', () async {
    final audio = _TimingAudio();
    final player = _TimingPlayer(audio);
    addTearDown(() async {
      player.dispose();
      await audio.dispose();
    });
    final samples = <Map<String, int>>[];
    for (final milliseconds in _sampleMilliseconds) {
      audio.emit(Duration(milliseconds: milliseconds));
      samples.add({
        'controllerMs': audio.position.inMilliseconds,
        'publishedMs': player.state.position.inMilliseconds,
        'lagMs':
            audio.position.inMilliseconds -
            player.state.position.inMilliseconds,
      });
    }
    debugPrintSynchronously('LYRIC_CLOCK_SAMPLES ${jsonEncode(samples)}');
    expect(
      samples.map((sample) => sample['controllerMs']),
      _sampleMilliseconds,
      reason: '五次输入必须完整，不得在首个失败处截断记录。',
    );
    expect(samples.map((sample) => sample['publishedMs']), [
      10000,
      10000,
      10000,
      10000,
      11000,
    ], reason: '新精细能力不得改变共享状态原发布节奏；原五样本红日志保留。');
  });

  Future<
    ({ProviderContainer container, _TimingAudio audio, _TimingPlayer player})
  >
  mount(WidgetTester tester, {required bool windows}) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    final audio = _TimingAudio();
    final player = _TimingPlayer(audio);
    final container = ProviderContainer(
      overrides: [
        playerProvider.overrideWith((ref) => player),
        lyricsProvider.overrideWith((ref) async => _document),
        lyricsOffsetProvider.overrideWith((ref) => LyricsOffsetNotifier()),
        ikPlaybackClockProvider.overrideWithValue(audio.clock),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await audio.dispose();
      await tester.pump();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    audio.emit(const Duration(seconds: 10));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: VideoTheme.light.copyWith(platform: TargetPlatform.windows),
          home: _TimingLyricsSurface(windows: windows),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    return (container: container, audio: audio, player: player);
  }

  for (final windows in [true, false]) {
    final surface = windows ? 'Windows播放页' : '底栏歌词';
    testWidgets('LYRIC UI $surface跨10100毫秒边界立即换行', (tester) async {
      final mounted = await mount(tester, windows: windows);
      final samples = <Map<String, Object>>[];
      for (final milliseconds in _sampleMilliseconds) {
        mounted.audio.emit(Duration(milliseconds: milliseconds));
        await tester.pump();
        final current = windows
            ? _document.lines
                  .where(
                    (line) => find
                        .ancestor(
                          of: find.text(line.text),
                          matching: find.byWidgetPredicate(
                            (widget) =>
                                widget is Semantics &&
                                widget.properties.selected == true,
                          ),
                        )
                        .evaluate()
                        .isNotEmpty,
                  )
                  .map((line) => line.text)
                  .toList()
            : _document.lines
                  .where((line) => find.text(line.text).evaluate().isNotEmpty)
                  .map((line) => line.text)
                  .toList();
        samples.add({
          'controllerMs': mounted.audio.position.inMilliseconds,
          'publishedMs': mounted.player.state.position.inMilliseconds,
          'currentLines': current,
        });
      }
      debugPrintSynchronously(
        'LYRIC_UI_SAMPLES ${jsonEncode({'surface': surface, 'samples': samples})}',
      );
      expect(samples, hasLength(_sampleMilliseconds.length));
      expect(samples.first['currentLines'], [
        _document.lines.first.text,
      ], reason: '尚未跨过10100毫秒边界时不能提前换行。');
      expect(samples.last['currentLines'], [
        _document.lines[1].text,
      ], reason: '整数秒后的控制样本须可正确换行，避免把挂载失败误作时序红门。');
      expect(
        samples.skip(1).map((sample) => sample['currentLines']),
        List.generate(4, (_) => [_document.lines[1].text]),
        reason: '已收到10100/10350/10900毫秒位置，不应继续显示上一行直到11000毫秒。',
      );
    });
  }
}

class _TimingAudio extends IdleAudioController {
  final _positions = StreamController<Duration>.broadcast(sync: true);
  Duration _position = Duration.zero;
  Future<void>? _closing;
  final clock = _TimingClock();

  @override
  bool get playing => true;

  @override
  Duration get position => _position;

  @override
  Stream<Duration> get positionStream => _positions.stream;

  void emit(Duration position) {
    _position = position;
    _positions.add(position);
    clock.emit(position);
  }

  @override
  Future<void> dispose() =>
      _closing ??= Future.wait([_positions.close(), clock.close()])
          .then((_) {});
}

class _TimingPlayer extends PlayerNotifier {
  _TimingPlayer(_TimingAudio audio)
    : super(
        audioController: audio,
        audioControllerFactory: IdleAudioController.new,
        keepAliveController: const NoopPlaybackKeepAliveController(),
        notificationController: const NoopPlaybackNotificationController(),
        stuckWatchdogInterval: Duration.zero,
        playbackHealthCheckInterval: Duration.zero,
        playbackMemorySaveInterval: Duration.zero,
      ) {
    state = const PlayerState(
      currentSong: _song,
      playlist: [_song],
      duration: Duration(seconds: 30),
      isPlaying: true,
    );
  }
}

class _TimingLyricsSurface extends ConsumerWidget {
  const _TimingLyricsSurface({required this.windows});

  final bool windows;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final player = ref.watch(playerProvider);
    if (!windows) {
      return Scaffold(
        body: Center(
          child: SizedBox(
            width: 800,
            child: IkPlaybackLyrics.precise(
              position: player.position,
              isPlaying: player.isPlaying,
              isTransitioning: player.isTransitioning,
            ),
          ),
        ),
      );
    }
    final frame = ref.watch(ikLyricsFrameProvider);
    return WindowsPlayerPage(
      alignToDesign: true,
      stableLyrics: true,
      activeLyricsIndex: frame.index,
      lyricsOffset: frame.offset,
      song: _song,
      lyrics: _document.lines,
      position: player.position,
      duration: player.duration,
      isPlaying: player.isPlaying,
      onToggle: () {},
      onPrevious: () {},
      onNext: () {},
      onSeek: (_) {},
      onQueue: () {},
      onMode: () {},
      playbackBar: const SizedBox(height: 70),
    );
  }
}

class _TimingClock implements IkPlaybackClockSource {
  final _events = StreamController<IkPlaybackClockSnapshot>.broadcast(
    sync: true,
  );
  IkPlaybackClockSnapshot _snapshot = const IkPlaybackClockSnapshot();

  @override
  Duration get elapsed => Duration.zero;

  @override
  IkPlaybackClockSnapshot get snapshot => _snapshot;

  @override
  Stream<IkPlaybackClockSnapshot> get snapshots => _events.stream;

  void emit(Duration position) {
    _snapshot = IkPlaybackClockSnapshot(
      songKey: 'qq:${_song.id}',
      mediaGeneration: 1,
      sequence: _snapshot.sequence + 1,
      position: position,
      status: IkPlaybackClockStatus.sampled,
    );
    _events.add(_snapshot);
  }

  Future<void> close() => _events.close();
}
