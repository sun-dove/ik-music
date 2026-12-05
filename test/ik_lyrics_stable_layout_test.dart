import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/lyrics/models/lyrics_line.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/ui/video_theme.dart';
import 'package:mconnect/video_app/windows/windows_player_page.dart';

const _song = Song(
  id: 'stable-layout',
  platform: PlatformType.qq,
  name: '稳定歌词排版',
  artists: [],
);
const _lines = [
  LyricsLine(timestamp: Duration.zero, text: '首句歌词'),
  LyricsLine(
    timestamp: Duration(seconds: 10),
    text: '长句歌词在激活前后保持相同排版度量，不因字号或字重变化而重新换行。',
    translation:
        'A translated line keeps the same layout when it becomes active.',
  ),
  LyricsLine(timestamp: Duration(seconds: 20), text: '最后一句'),
];

Widget _page(
  Duration position, {
  bool stable = true,
  int? active,
  Duration offset = Duration.zero,
  ValueChanged<Duration>? onSeek,
}) => WindowsPlayerPage(
  song: _song,
  position: position,
  duration: const Duration(seconds: 30),
  isPlaying: true,
  alignToDesign: true,
  refinedLayout: true,
  stableLyrics: stable,
  activeLyricsIndex: active,
  lyricsOffset: offset,
  lyrics: _lines,
  lyricsAutoResumeDelay: const Duration(seconds: 3),
  playbackBar: const SizedBox(height: 70),
  onToggle: () {},
  onPrevious: () {},
  onNext: () {},
  onSeek: onSeek ?? (_) {},
  onQueue: () {},
  onMode: () {},
);

void main() {
  for (final reduce in [false, true]) {
    testWidgets('T05 准确选中即时改变而颜色平滑减少动画$reduce', (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      Future<void> mount(int active) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: VideoTheme.light,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: reduce),
              child: child!,
            ),
            home: _page(const Duration(seconds: 5), active: active),
          ),
        );
      }

      await mount(0);
      await tester.pump(const Duration(milliseconds: 300));
      final current = tester
          .widget<Text>(find.text(_lines[0].text))
          .style!
          .color;
      final inactive = tester
          .widget<Text>(find.text(_lines[1].text))
          .style!
          .color;
      await mount(1);
      final selected = find.ancestor(
        of: find.text(_lines[1].text),
        matching: find.byWidgetPredicate(
          (widget) => widget is Semantics && widget.properties.selected == true,
        ),
      );
      expect(selected, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 90));
      final middle = tester
          .widget<Text>(find.text(_lines[1].text))
          .style!
          .color;
      if (reduce) {
        expect(middle, current);
      } else {
        expect(middle, isNot(inactive));
        expect(middle, isNot(current));
      }
      await tester.pump(const Duration(milliseconds: 120));
      expect(
        tester.widget<Text>(find.text(_lines[1].text)).style!.color,
        current,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('T04 新模式点击歌词扣回偏移而旧路径保持原时间', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final targets = <Duration>[];
    for (final stable in [true, false]) {
      for (final milliseconds in [500, -500, 5000, -5000]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: VideoTheme.light,
            home: _page(
              const Duration(seconds: 10),
              stable: stable,
              offset: Duration(milliseconds: milliseconds),
              onSeek: targets.add,
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.text(_lines[1].text));
        await tester.pump();
      }
    }
    expect(targets.map((target) => target.inMilliseconds), [
      9500,
      10500,
      5000,
      15000,
      10000,
      10000,
      10000,
      10000,
    ]);
  });

  for (final brightness in Brightness.values) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('T05 稳定行度量 ${brightness.name} 字级$scale', (tester) async {
        tester.view.physicalSize = const Size(1200, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        Future<void> mount(Duration position) async {
          await tester.pumpWidget(
            MaterialApp(
              theme: brightness == Brightness.light
                  ? VideoTheme.light
                  : VideoTheme.dark,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: _page(position),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
        }

        await mount(const Duration(seconds: 5));
        final before = [
          for (final line in _lines) tester.getSize(find.text(line.text)),
        ];
        final beforeStyles = [
          for (final line in _lines)
            tester.widget<Text>(find.text(line.text)).style,
        ];
        await mount(const Duration(seconds: 10));
        final after = [
          for (final line in _lines) tester.getSize(find.text(line.text)),
        ];
        final afterStyles = [
          for (final line in _lines)
            tester.widget<Text>(find.text(line.text)).style,
        ];
        expect(tester.takeException(), isNull);
        expect(after, before, reason: '同一行激活前后不能改变高度和换行宽度');
        for (var index = 0; index < _lines.length; index++) {
          expect(afterStyles[index]?.fontSize, beforeStyles[index]?.fontSize);
          expect(
            afterStyles[index]?.fontWeight,
            beforeStyles[index]?.fontWeight,
          );
        }
      });
    }
  }
}
