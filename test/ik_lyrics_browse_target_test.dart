import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/lyrics/models/lyrics_line.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_scope.dart';
import 'package:mconnect/video_app/ik/ik_lyric_browse_list.dart';
import 'package:mconnect/video_app/ik/ik_windows_preview.dart';
import 'package:mconnect/video_app/windows/windows_player_page.dart';

import 'support/ik_desktop_app_fixture.dart';

const _song = Song(
  id: 'lyric-browse',
  name: '逐句浏览',
  platform: PlatformType.qq,
  artists: [],
);
const _target = Duration(minutes: 1, seconds: 44, milliseconds: 375);
final _document = LyricsDocument(
  format: LyricsFormat.lrc,
  lines: List.generate(
    25,
    (i) => LyricsLine(
      timestamp: i == 10 ? _target : Duration(seconds: i * 10),
      text: i == 10 ? '第10句，用会换行的歌词验证真实行高和选中时间' : '第$i句歌词',
      translation: 'Translation of line $i with its own line height.',
    ),
  ),
);

Finder _key(String text) => find.byKey(ValueKey(text));
Finder _scope(bool mobile) =>
    _key(mobile ? 'ik-mobile-lyrics-scroll' : 'windows-lyrics-scroll');
Finder _row(bool mobile, String text) => find
    .ancestor(
      of: find.descendant(of: _scope(mobile), matching: find.text(text)),
      matching: find.byType(InkWell),
    )
    .first;

Future<void> _move(WidgetTester tester, bool mobile, double pixels) async {
  final center = tester.getCenter(_scope(mobile));
  if (mobile) {
    final gesture = await tester.startGesture(center);
    await gesture.moveBy(Offset(0, -22 * pixels.sign));
    await tester.pump(const Duration(milliseconds: 40));
    await gesture.moveBy(Offset(0, -pixels));
    await tester.pump(const Duration(milliseconds: 180));
    await gesture.up();
  } else {
    await tester.sendEventToBinding(
      PointerScrollEvent(
        kind: PointerDeviceKind.mouse,
        position: center,
        scrollDelta: Offset(0, pixels),
      ),
    );
  }
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 70));
  await tester.pump();
}

void main() {
  final environment = IkDesktopAppTestEnvironment();
  setUpAll(environment.initialize);
  setUp(environment.reset);
  tearDown(environment.resetPlatform);
  tearDownAll(environment.dispose);

  for (final mobile in [true, false]) {
    testWidgets('${mobile ? '安卓手指' : 'Windows滚轮'}浏览01:44，仅选中行标时，轻点一次按毫秒定位', (
      tester,
    ) async {
      final app = await environment.mount(
        tester,
        mobileExperience: mobile,
        compactMobileDetails: mobile,
        platform: mobile ? AppPlatform.android : AppPlatform.windows,
        size: mobile ? const Size(360, 800) : const Size(1200, 800),
        lyrics: _document,
        extraOverrides: [
          ikPlayerLyricBrowseTimeProvider.overrideWithValue(true),
        ],
      );
      app.player.publish(
        const PlayerState(
          currentSong: _song,
          playlist: [_song],
          currentIndex: 0,
          duration: Duration(minutes: 4),
          position: Duration(minutes: 1, seconds: 43),
          isPlaying: false,
        ),
      );
      await pumpIkDesktopApp(tester);
      app.router!.go('/player');
      await pumpIkDesktopApp(tester);
      if (mobile) {
        await tester.tap(_key('ik-mobile-player-show-lyrics'));
        await pumpIkDesktopApp(tester);
      }
      expect(_key('ik-lyric-browse-time'), findsNothing);
      await _move(tester, mobile, 140);
      final row = _row(mobile, _document.lines[10].text);
      final pane = tester.getRect(_scope(mobile));
      await _move(tester, mobile, tester.getCenter(row).dy - pane.center.dy);
      final bounds = tester.getRect(row);
      expect(pane.center.dy, inInclusiveRange(bounds.top, bounds.bottom));
      expect(app.player.seeks, isEmpty);
      final time = _key('ik-lyric-browse-time');
      final jump = _key('ik-lyric-browse-jump');
      expect(time, findsOneWidget);
      expect(tester.widget<Text>(time).data, '01:44');
      for (final control in [time, jump]) {
        final point = tester.getCenter(control);
        expect(pane.contains(point), isTrue);
        expect(point.dy, inInclusiveRange(bounds.top, bounds.bottom));
      }
      expect(tester.getCenter(time).dx, lessThan(pane.center.dx));
      expect(tester.getCenter(jump).dx, greaterThan(pane.center.dx));
      await tester.tap(jump);
      await pumpIkDesktopApp(tester);
      expect(app.player.seeks, [_target]);
      expect(app.player.calls.where((call) => call == 'toggle'), isEmpty);
      expect(_key('ik-lyric-browse-time'), findsNothing);

      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpIkDesktopApp(tester);
      await _move(tester, mobile, 160);
      final largePane = tester.getRect(_scope(mobile));
      await _move(
        tester,
        mobile,
        tester.getCenter(row).dy - largePane.center.dy,
      );
      expect(time, findsOneWidget);
      expect(tester.widget<Text>(time).data, '01:44');
      final largeText = tester.getRect(
        find.descendant(
          of: _scope(mobile),
          matching: find.text(_document.lines[10].text),
        ),
      );
      expect(tester.getRect(time).right, lessThan(largeText.left));
      expect(tester.getRect(jump).left, greaterThan(largeText.right));
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 3));
      await pumpIkDesktopApp(tester);
      expect(time, findsNothing);
      expect(app.player.seeks, [_target]);
      await _move(tester, mobile, 160);
      expect(time, findsOneWidget);
      app.player.publish(
        const PlayerState(
          currentSong: Song(
            id: 'lyric-browse',
            platform: PlatformType.netease,
            name: '另一首',
            artists: [],
          ),
          duration: Duration(minutes: 4),
        ),
      );
      await pumpIkDesktopApp(tester);
      expect(time, findsNothing);
      expect(app.player.seeks, [_target]);
    });
  }

  final edgeLines = List.generate(
    21,
    (i) => LyricsLine(
      timestamp: Duration(milliseconds: i == 20 ? 20750 : i * 1000 + 300),
      text: '第$i句歌词',
      translation: '第$i句翻译被纳入实际行高',
    ),
  );
  Future<void> windows(
    WidgetTester tester,
    List<Duration> seeks, {
    Duration offset = Duration.zero,
    Duration duration = const Duration(seconds: 21),
    bool enabled = true,
    bool timed = true,
    bool loading = false,
    bool lyricsLoading = false,
    List<LyricsLine>? lines,
    String? error,
  }) async {
    tester.view.physicalSize = const Size(1100, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final page = WindowsPlayerPage(
      alignToDesign: true,
      refinedLayout: true,
      stableLyrics: true,
      lyricsAutoResumeDelay: const Duration(seconds: 3),
      song: _song,
      isPlaying: false,
      position: const Duration(seconds: 11),
      duration: duration,
      lyrics: lines ?? edgeLines,
      timedLyrics: timed,
      isLoading: loading,
      lyricsLoading: lyricsLoading,
      lyricsOffset: offset,
      lyricsError: error,
      onToggle: () {},
      onNext: () {},
      onPrevious: () {},
      onQueue: () {},
      onMode: () {},
      onSeek: seeks.add,
    );
    await tester.pumpWidget(
      MaterialApp(home: enabled ? IkLyricBrowseScope(child: page) : page),
    );
    await pumpIkDesktopApp(tester);
  }

  for (final calibration in [750, -1250]) {
    testWidgets('Windows键盘首末行居中，显示与点击使用校准 $calibration 毫秒后的同一目标', (
      tester,
    ) async {
      final seeks = <Duration>[];
      await windows(tester, seeks, offset: Duration(milliseconds: calibration));
      for (final index in [0, edgeLines.length - 1]) {
        tester
            .widget<Focus>(_key('windows-lyrics-focus'))
            .focusNode!
            .requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(
          index == 0 ? LogicalKeyboardKey.home : LogicalKeyboardKey.end,
        );
        await pumpIkDesktopApp(tester);
        final target = Duration(
          milliseconds:
              (edgeLines[index].timestamp.inMilliseconds - calibration).clamp(
                0,
                21000,
              ),
        );
        final time = _key('ik-lyric-browse-time');
        final row = _row(false, edgeLines[index].text);
        expect(
          tester.widget<Text>(time).data,
          '00:${target.inSeconds.toString().padLeft(2, '0')}',
        );
        expect(tester.getCenter(time).dy, closeTo(tester.getCenter(row).dy, 1));
        expect(
          tester.getCenter(row).dy,
          closeTo(tester.getCenter(_scope(false)).dy, 1),
        );
        final count = seeks.length;
        if (index != 0 && ikWindowsPagePreviewEnabled) {
          await tester.tap(row);
          await pumpIkDesktopApp(tester);
          expect(seeks, hasLength(count), reason: '预览歌词正文轻点保持当前播放位置');
        }
        await tester.tap(
          index == 0 || ikWindowsPagePreviewEnabled
              ? _key('ik-lyric-browse-jump')
              : row,
        );
        await pumpIkDesktopApp(tester);
        expect(seeks.skip(count), [target]);
      }
    });
  }

  testWidgets('关闭新呈现、纯文本、忙态、时长未知、错误和无歌词的浏览不显示时间或跳转', (tester) async {
    final seeks = <Duration>[];
    for (final mode in ['关闭', '纯文本', '取源中', '加载歌词', '时长未知', '歌词错误']) {
      await windows(
        tester,
        seeks,
        enabled: mode != '关闭',
        timed: mode != '纯文本',
        loading: mode == '取源中',
        lyricsLoading: mode == '加载歌词',
        duration: mode == '时长未知' ? Duration.zero : const Duration(seconds: 21),
        error: mode == '歌词错误' ? '读取失败' : null,
      );
      await _move(tester, false, 100);
      expect(_key('ik-lyric-browse-time'), findsNothing, reason: mode);
      expect(_key('ik-lyric-browse-jump'), findsNothing, reason: mode);
    }
    for (final mode in ['加载', '错误', '无词']) {
      await windows(
        tester,
        seeks,
        lines: const [],
        lyricsLoading: mode == '加载',
        error: mode == '错误' ? '读取失败' : null,
      );
      expect(
        find.text(
          mode == '加载'
              ? '正在加载歌词…'
              : mode == '错误'
              ? '读取失败'
              : '暂无歌词',
        ),
        findsOneWidget,
      );
      expect(_key('ik-lyric-browse-jump'), findsNothing);
    }
    expect(seeks, isEmpty);
  });
}
