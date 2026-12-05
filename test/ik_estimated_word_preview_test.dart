import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:mconnect/lyrics/lyrics_progress.dart';
import 'package:mconnect/lyrics/models/lyrics_line.dart';
import 'package:mconnect/video_app/ik/ik_estimated_word_preview.dart';
import 'package:mconnect/video_app/ik/ik_playback_clock.dart';
import 'package:mconnect/video_app/ik/ik_lyrics_render_mode.dart';
import 'package:mconnect/video_app/ik/ik_timed_lyric_text.dart';

void main() {
  test('真实字词时间保持原对象和词间停顿', () {
    const line = LyricsLine(
      timestamp: Duration(seconds: 1),
      text: '你好',
      words: [
        WordTiming(
          word: '你',
          start: Duration(seconds: 1),
          duration: Duration(milliseconds: 300),
        ),
        WordTiming(
          word: '好',
          start: Duration(seconds: 2),
          duration: Duration(milliseconds: 900),
        ),
      ],
    );
    expect(
      ikEstimatedWordTimingLine(
        line,
        nextTimestamp: const Duration(seconds: 5),
      ),
      same(line),
    );
    expect(playedFraction(line, const Duration(milliseconds: 1800)), .5);
  });

  for (final text in [
    '春风吹过山海',
    'Hello, world!',
    '你👨‍👩‍👧‍👦好e\u0301',
    '「慢慢唱……」',
  ]) {
    test('估算保持完整字素和正文 $text', () {
      final original = LyricsLine(
        timestamp: const Duration(seconds: 2),
        text: text,
        translation: '译文保留',
      );
      final estimated = ikEstimatedWordTimingLine(
        original,
        nextTimestamp: const Duration(seconds: 6),
      );
      expect(original.words, isNull);
      expect(estimated.translation, original.translation);
      expect(estimated.words!.map((word) => word.word), text.characters);
      expect(estimated.words!.map((word) => word.word).join(), text);
      expect(estimated.words!.first.start, original.timestamp);
      expect(
        estimated.words!.last.start + estimated.words!.last.duration,
        lessThan(const Duration(seconds: 6)),
      );
      var previous = 0.0;
      for (var ms = 1950; ms <= 6050; ms += 10) {
        final progress = playedFraction(estimated, Duration(milliseconds: ms));
        expect(progress.isFinite, isTrue);
        expect(progress, inInclusiveRange(previous, 1.0));
        previous = progress;
      }
      expect(previous, 1);
    });
  }

  test('长间奏末句和短边界的估算有界且无非有限数', () {
    const line = LyricsLine(timestamp: Duration(seconds: 2), text: '等你');
    final gap = ikEstimatedWordTimingLine(
      line,
      nextTimestamp: const Duration(seconds: 60),
    );
    expect(
      gap.words!.last.start + gap.words!.last.duration,
      lessThan(const Duration(seconds: 5)),
    );
    final last = ikEstimatedWordTimingLine(
      line,
      trackDuration: const Duration(milliseconds: 2200),
    );
    expect(
      last.words!.last.start + last.words!.last.duration,
      lessThanOrEqualTo(const Duration(milliseconds: 2200)),
    );
    for (final us in [1, 10, 500, 999, 1000, 1100]) {
      final short = ikEstimatedWordTimingLine(
        line,
        nextTimestamp: line.timestamp + Duration(microseconds: us),
      );
      for (var ms = 1999; ms <= 2002; ms++) {
        expect(
          playedFraction(short, Duration(milliseconds: ms)).isFinite,
          isTrue,
        );
      }
    }
    expect(
      ikEstimatedWordTimingLine(
        line,
        trackDuration: const Duration(seconds: 1),
      ),
      same(line),
    );
  });

  test('空白及纯标点保持原行', () {
    for (final text in ['', '   ', '……']) {
      final line = LyricsLine(timestamp: Duration.zero, text: text);
      expect(ikEstimatedWordTimingLine(line), same(line));
    }
  });

  test('设置串行保存失败保留原值且下次可恢复', () async {
    final first = Completer<void>();
    final writes = <bool>[];
    final settings = IkEstimatedWordPreviewNotifier(
      initial: false,
      persist: (value) {
        writes.add(value);
        return writes.length == 1 ? first.future : Future<void>.value();
      },
    );
    addTearDown(settings.dispose);
    final failed = settings.setEnabled(true);
    final expectedFailure = expectLater(failed, throwsStateError);
    final recovered = settings.setEnabled(false);
    await Future<void>.delayed(Duration.zero);
    expect(writes, [true]);
    expect(settings.state, isFalse);
    first.completeError(StateError('保存失败'));
    await expectedFailure;
    await recovered;
    expect(writes, [true, false]);
    expect(settings.state, isFalse);
  });

  test('渲染方式串行保存失败保留原模式，后续操作可重试', () async {
    final first = Completer<void>();
    final writes = <IkLyricsRenderMode>[];
    final settings = IkLyricsRenderModeNotifier(
      initial: IkLyricsRenderMode.timed,
      persist: (value) {
        writes.add(value);
        return writes.length == 1 ? first.future : Future<void>.value();
      },
    );
    addTearDown(settings.dispose);
    final failed = settings.setMode(IkLyricsRenderMode.line);
    final expectedFailure = expectLater(failed, throwsStateError);
    final recovered = settings.setMode(IkLyricsRenderMode.estimated);
    await Future<void>.delayed(Duration.zero);
    expect(writes, [IkLyricsRenderMode.line]);
    expect(settings.state, IkLyricsRenderMode.timed);
    first.completeError(StateError('保存失败'));
    await expectedFailure;
    await recovered;
    expect(writes, [IkLyricsRenderMode.line, IkLyricsRenderMode.estimated]);
    expect(settings.state, IkLyricsRenderMode.estimated);
  });

  group('渲染方式设置兼容', () {
    late Directory temporary;
    setUp(() async {
      temporary = await Directory.systemTemp.createTemp('ik-render-mode-');
      Hive.init(temporary.path);
      await Hive.openBox('settings');
    });
    tearDown(() async {
      await Hive.close();
      await temporary.delete(recursive: true);
    });

    for (final oldValue in [null, false, true]) {
      test('旧逐字开关 $oldValue 迁移并保存新模式', () async {
        final box = Hive.box('settings');
        if (oldValue != null) {
          await box.put('ik_estimated_word_preview', oldValue);
        }
        final container = ProviderContainer();
        final inherited = oldValue ?? ikWordLyricsPreview;
        expect(
          container.read(ikLyricsRenderModeProvider),
          inherited ? IkLyricsRenderMode.estimated : IkLyricsRenderMode.timed,
        );
        await container
            .read(ikLyricsRenderModeProvider.notifier)
            .setMode(IkLyricsRenderMode.line);
        expect(box.get('ik_lyrics_render_mode'), 'line');
        expect(box.get('ik_estimated_word_preview'), oldValue);
        container.dispose();
        final reopened = ProviderContainer();
        addTearDown(reopened.dispose);
        expect(
          reopened.read(ikLyricsRenderModeProvider),
          IkLyricsRenderMode.line,
        );
      });
    }

    test('三个保存模式优先于旧开关，未知模式回退到既有设置', () async {
      final box = Hive.box('settings');
      await box.put('ik_estimated_word_preview', false);
      for (final mode in IkLyricsRenderMode.values) {
        await box.put('ik_lyrics_render_mode', mode.name);
        final container = ProviderContainer();
        expect(container.read(ikLyricsRenderModeProvider), mode);
        container.dispose();
      }
      await box.put('ik_lyrics_render_mode', 'future-mode');
      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect(
        container.read(ikLyricsRenderModeProvider),
        IkLyricsRenderMode.timed,
      );
    });
  });

  testWidgets('三种方式即时控制普通和原始词时间歌词的颜色', (tester) async {
    const ordinary = LyricsLine(timestamp: Duration.zero, text: '你好');
    const timed = LyricsLine(
      timestamp: Duration.zero,
      text: '你好',
      words: [
        WordTiming(
          word: '你',
          start: Duration.zero,
          duration: Duration(seconds: 1),
        ),
        WordTiming(
          word: '好',
          start: Duration(seconds: 2),
          duration: Duration(seconds: 1),
        ),
      ],
    );
    for (final line in [ordinary, timed]) {
      for (final mode in IkLyricsRenderMode.values) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: IkTimedLyricText(
                line: line,
                position: const Duration(milliseconds: 500),
                nextTimestamp: const Duration(seconds: 4),
                playing: false,
                renderMode: mode,
                // 显式模式覆盖旧参数，保留旧构造本身的缺省行为。
                estimateUntimedWords: true,
                style: const TextStyle(fontSize: 32),
                sungColor: Colors.white,
                pendingColor: Colors.grey,
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        final text = tester.widget<Text>(find.byType(Text));
        final words =
            mode != IkLyricsRenderMode.line &&
            (line.hasWordTiming || mode == IkLyricsRenderMode.estimated);
        if (words) {
          expect(text.textSpan!.toPlainText(), '你好');
          final colors = (text.textSpan! as TextSpan).children!
              .cast<TextSpan>()
              .map((span) => span.style!.color)
              .toSet();
          expect(colors.length, greaterThan(1));
        } else {
          expect(text.data, '你好');
          expect(text.style!.color, Colors.white);
        }
        expect(tester.takeException(), isNull);
      }
    }
    expect(ordinary.words, isNull);
    expect(timed.words!.first.duration, const Duration(seconds: 1));
  });

  testWidgets('逐字预览在同字内连续变色并在暂停及过期采样冻结', (tester) async {
    final clock = _Clock();
    addTearDown(clock.events.close);
    Future<void> mount({bool estimate = true, bool playing = true}) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: IkTimedLyricText(
              line: const LyricsLine(timestamp: Duration.zero, text: '你好'),
              position: Duration.zero,
              nextTimestamp: const Duration(seconds: 2),
              trackDuration: const Duration(seconds: 10),
              playing: playing,
              playbackClock: clock,
              playbackSongKey: 'word-preview',
              wordPreview: true,
              estimateUntimedWords: estimate,
              style: const TextStyle(fontSize: 32),
              sungColor: Colors.white,
              pendingColor: Colors.grey,
            ),
          ),
        ),
      );
    }

    Color firstColor() {
      final text = tester.widget<Text>(find.byType(Text));
      final span = text.textSpan! as TextSpan;
      return (span.children!.first as TextSpan).style!.color!;
    }

    await mount();
    final first = firstColor();
    clock.elapsed = const Duration(milliseconds: 80);
    await tester.pump(const Duration(milliseconds: 80));
    final second = firstColor();
    clock.elapsed = const Duration(milliseconds: 160);
    await tester.pump(const Duration(milliseconds: 80));
    final third = firstColor();
    expect(first.r, lessThan(second.r));
    expect(second.r, lessThan(third.r));
    clock.elapsed = const Duration(milliseconds: 260);
    await tester.pump(const Duration(milliseconds: 100));
    final expired = firstColor();
    clock.elapsed = const Duration(seconds: 2);
    await tester.pump(const Duration(seconds: 1));
    expect(firstColor(), expired);
    await mount(playing: false);
    final paused = firstColor();
    clock.elapsed = const Duration(seconds: 3);
    await tester.pump(const Duration(seconds: 1));
    expect(firstColor(), paused);
    await mount(estimate: false, playing: false);
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.widget<Text>(find.byType(Text)).data, '你好');
    expect(tester.takeException(), isNull);
  });
}

class _Clock implements IkPlaybackClockSource {
  final events = StreamController<IkPlaybackClockSnapshot>.broadcast(
    sync: true,
  );
  @override
  Duration elapsed = Duration.zero;
  @override
  final snapshot = const IkPlaybackClockSnapshot(
    songKey: 'word-preview',
    status: IkPlaybackClockStatus.sampled,
    position: Duration(milliseconds: 100),
    observedAt: Duration.zero,
    speed: 1,
    paused: false,
    buffering: false,
    duration: Duration(seconds: 10),
  );
  @override
  Stream<IkPlaybackClockSnapshot> get snapshots => events.stream;
}
