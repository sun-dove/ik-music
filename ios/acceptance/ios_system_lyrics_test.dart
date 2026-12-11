import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:mconnect/features/player/presentation/providers/lyrics_offset_provider.dart';
import 'package:mconnect/features/player/presentation/providers/lyrics_provider.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/lyrics/models/lyrics_line.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/video_app/ik/ik_player_lyrics_style.dart';
import 'package:mconnect/video_app/ios/ios_system_lyrics.dart';

const _chan = IosSystemLyrics.channel;
const _song = Song(
  id: 'one',
  platform: PlatformType.local,
  name: '第一首',
  artists: [],
);
const _second = Song(
  id: 'two',
  platform: PlatformType.local,
  name: '第二首',
  artists: [],
);

class _Player extends StateNotifier<PlayerState> implements PlayerNotifier {
  _Player()
    : super(
        const PlayerState(currentSong: _song, duration: Duration(minutes: 5)),
      );
  int pauses = 0;
  void switchTo(Song song) =>
      state = PlayerState(currentSong: song, isPlaying: true);
  @override
  Future<void> pause() async {
    pauses++;
    state = state.copyWith(isPlaying: false);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late _Player player;
  late ProviderContainer container;
  late Map<String, Object?> status;
  late List<Map<dynamic, dynamic>> packets;
  late List<String> calls;
  late bool decline;
  late int lyricsLoads;
  late Completer<LyricsDocument?> oldLyrics;
  setUp(() {
    player = _Player();
    decline = false;
    packets = [];
    calls = [];
    lyricsLoads = 0;
    oldLyrics = Completer();
    status = {
      'pipSupported': true,
      'pipActive': false,
      'pipPrepared': false,
      'lockActive': false,
      'lockAllowed': true,
      'message': '',
    };
    messenger.setMockMethodCallHandler(_chan, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'sync':
          packets.add(Map.from(call.arguments as Map));
          return true;
        case 'startPicture':
          status['pipPrepared'] = true;
        case 'stopPicture':
          status['pipActive'] = false;
          status['pipPrepared'] = false;
        case 'startLock':
          if (decline) {
            throw PlatformException(code: 'live_disabled', message: '系统未授权');
          }
          status['lockActive'] = true;
        case 'stopLock':
          status['lockActive'] = false;
      }
      return Map.of(status);
    });
    container = ProviderContainer(
      overrides: [
        playerProvider.overrideWith((ref) => player),
        lyricsOffsetProvider.overrideWith((ref) => LyricsOffsetNotifier()),
        lyricsProvider.overrideWith((ref) async {
          lyricsLoads++;
          final song = ref.watch(playerProvider.select((s) => s.currentSong));
          if (song == _song) return oldLyrics.future;
          return const LyricsDocument(
            format: LyricsFormat.lrc,
            lines: [
              LyricsLine(
                timestamp: Duration(milliseconds: 125),
                text: '新歌首句',
                translation: '翻译',
                words: [
                  WordTiming(
                    word: '新歌',
                    start: Duration(milliseconds: 150),
                    duration: Duration(milliseconds: 375),
                  ),
                ],
              ),
              LyricsLine(timestamp: Duration(seconds: 6), text: '新歌尾句'),
            ],
          );
        }),
      ],
    );
  });
  tearDown(() {
    container.dispose();
    messenger.setMockMethodCallHandler(_chan, null);
  });

  Future<dynamic> incoming(String method, Map<String, dynamic> args) async {
    final response = Completer<ByteData?>();
    const codec = StandardMethodCodec();
    await messenger.handlePlatformMessage(
      _chan.name,
      codec.encodeMethodCall(MethodCall(method, args)),
      response.complete,
    );
    final data = await response.future;
    return data == null ? null : codec.decodeEnvelope(data);
  }

  test('主屏元数据无需启动歌词解析，画中画系统回调才确认开启，停止保持播放', () async {
    final service = container.read(iosSystemLyricsProvider);
    await service.refresh();
    expect(packets.last['title'], '第一首');
    expect(lyricsLoads, 0);
    await service.action('startPicture');
    expect(service.pipPrepared, isTrue);
    expect(service.pipActive, isFalse);
    status['pipActive'] = true;
    await incoming('state', Map<String, dynamic>.from(status));
    expect(service.pipActive, isTrue);
    await service.action('stopPicture');
    expect(service.pipPrepared, isFalse);
    expect(player.pauses, 0);
  });

  test('换歌丢弃迟到的旧时间轴，完整发送新歌词、翻译与真实开始时间', () async {
    final service = container.read(iosSystemLyricsProvider);
    await service.refresh();
    await service.action('startLock');
    player.switchTo(_second);
    await container.read(lyricsProvider.future);
    await Future<void>.delayed(Duration.zero);
    oldLyrics.complete(
      const LyricsDocument(
        format: LyricsFormat.lrc,
        lines: [LyricsLine(timestamp: Duration.zero, text: '迟到的旧歌')],
      ),
    );
    await Future<void>.delayed(Duration.zero);
    final data = packets.where((m) => m['title'] == '第二首').toList();
    expect(data, isNotEmpty);
    expect(data.toString(), isNot(contains('迟到的旧歌')));
    final rows = data
        .map((m) => m['lines'])
        .whereType<List>()
        .lastWhere((a) => a.isNotEmpty);
    expect(rows, [
      {
        'time': 0.125,
        'text': '新歌首句',
        'translation': '翻译',
        'words': [
          {'word': '新歌', 'start': 0.15, 'duration': 0.375},
        ],
      },
      {'time': 6.0, 'text': '新歌尾句', 'translation': ''},
    ]);
    expect(
      await incoming('command', {
        'action': 'pause',
        'key': lyricsOffsetSongKey(_song),
      }),
      false,
    );
    expect(
      await incoming('command', {
        'action': 'pause',
        'key': lyricsOffsetSongKey(_second),
      }),
      true,
    );
    expect(player.pauses, 1);
    await service.action('stopLock');
    expect(service.lockActive, false);
  });

  test('画中画复用播放器字号与颜色，修改和恢复时同步', () async {
    final box = await Hive.openBox('settings', bytes: Uint8List(0));
    final preferences = IkPlayerLyricsPreferences(box);
    try {
      await preferences.save(
        const IkPlayerLyricsStyle(
          fontSize: 31,
          currentLineColor: Color(0xffc84539),
          otherLineColor: Color(0xffaabbcc),
          backgroundColor: Color(0xff123456),
          shadowOpacity: .5,
        ),
      );
      final service = container.read(iosSystemLyricsProvider);
      await service.refresh();
      expect(packets.any((m) => m.containsKey('style')), isFalse);
      await service.action('startPicture');
      final style =
          packets.lastWhere((m) => m.containsKey('style'))['style'] as Map;
      expect(style, containsPair('fontSize', 31.0));
      expect(style, containsPair('currentLineColor', 0xffc84539));
      expect(style, containsPair('otherLineColor', 0xffaabbcc));
      expect(style, containsPair('backgroundColor', 0xff123456));
      expect(style, containsPair('shadowOpacity', .5));
      await preferences.reset();
      await Future<void>.delayed(Duration.zero);
      final restored =
          packets.lastWhere((m) => m.containsKey('style'))['style'] as Map;
      expect(restored.containsKey('fontSize'), isFalse);
      expect(restored.containsKey('currentLineColor'), isFalse);
      await service.action('stopPicture');
    } finally {
      preferences.dispose();
      await box.close();
    }
  });

  testWidgets('锁屏开启失败保留可重试操作并显示系统原因', (tester) async {
    decline = true;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(body: IosSystemLyricsControls()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('锁屏歌词'));
    await tester.pumpAndSettle();
    expect(find.text('系统未授权'), findsOneWidget);
    expect(container.read(iosSystemLyricsProvider).lockActive, false);
    decline = false;
    await tester.tap(find.text('锁屏歌词'));
    await tester.pumpAndSettle();
    expect(find.text('锁屏实时活动已开启'), findsOneWidget);
    expect(calls.where((m) => m == 'startLock'), hasLength(2));
    await tester.pumpWidget(const SizedBox());
  });
}
