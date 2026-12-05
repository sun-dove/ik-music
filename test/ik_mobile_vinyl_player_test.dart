import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/player/presentation/providers/lyrics_provider.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/l10n/video_strings.dart';
import 'package:mconnect/lyrics/models/lyrics_line.dart';
import 'package:mconnect/models/artist.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_scope.dart';
import 'package:mconnect/video_app/ui/video_shell.dart';

import 'support/ik_desktop_app_fixture.dart';

const _song = Song(
  platform: PlatformType.netease,
  id: 'vinyl',
  name: '东方城墙',
  artists: [Artist(id: 'artist', name: '故事开讲')],
  coverUrl: 'https://example.invalid/vinyl-test-cover.jpg',
);
const _otherSong = Song(
  platform: PlatformType.qq,
  id: 'vinyl',
  name: '这是一首需要在小屏幕换行的长歌名（特别现场演奏版本）',
  artists: [Artist(id: 'another', name: '两位歌手共同演唱的现场录音')],
);
final _timed = LyricsDocument(
  format: LyricsFormat.lrc,
  lines: List.generate(
    11,
    (i) => LyricsLine(
      text: '第 $i 句',
      timestamp: Duration(seconds: i * 10),
      translation: i == 4 ? '第四句的译文' : null,
    ),
  ),
);
Finder _key(String value) => find.byKey(ValueKey(value));
Finder get _display => _key('ik-mobile-player-show-lyrics');
Finder get _toggle => _key('ik-mobile-player-toggle');
Finder get _record => _key('ik-mobile-vinyl-record');

double _angle(WidgetTester tester) {
  final matrix = tester
      .widget<Transform>(
        find.descendant(of: _record, matching: find.byType(Transform)).first,
      )
      .transform;
  return math.atan2(matrix.entry(1, 0), matrix.entry(0, 0));
}

void main() {
  final environment = IkDesktopAppTestEnvironment();
  setUpAll(environment.initialize);
  setUp(environment.reset);
  tearDown(environment.resetPlatform);
  tearDownAll(environment.dispose);

  Future<IkDesktopAppTestHarness> open(
    WidgetTester tester, {
    Size size = const Size(360, 800),
    double scale = 1,
    Song song = _song,
    bool enable = true,
    Future<LyricsDocument?> Function()? lyrics,
  }) async {
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    final app = await environment.mount(
      tester,
      size: size,
      platform: AppPlatform.android,
      mobileExperience: true,
      compactMobileDetails: true,
      lyrics: _timed,
      extraOverrides: [
        ikMobileGramophoneProvider.overrideWithValue(true),
        ikMobileVinylPlayerProvider.overrideWithValue(enable),
        if (lyrics != null) lyricsProvider.overrideWith((ref) => lyrics()),
      ],
    );
    app.player.publish(
      PlayerState(
        currentSong: song,
        playlist: [song],
        currentIndex: 0,
        position: const Duration(seconds: 43),
        duration: const Duration(minutes: 3),
      ),
    );
    await pumpIkDesktopApp(tester);
    await tester.tap(_key('ik-mobile-mini-open'));
    await pumpIkDesktopApp(tester);
    await tester.pump(const Duration(milliseconds: 500));
    if (scale != 1) {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpIkDesktopApp(tester);
    }
    return app;
  }

  for (final (size, count) in const [
    (Size(320, 568), 1),
    (Size(360, 800), 3),
    (Size(430, 932), 5),
  ]) {
    testWidgets('手机 $size 使用安全区底沿，圆片和歌词按实际余量布局', (tester) async {
      await open(tester, size: size);
      final play = tester.getRect(_toggle);
      expect(size.height - 24 - play.bottom, inInclusiveRange(12, 24));
      expect(play.shortestSide, greaterThanOrEqualTo(48));
      final platter = tester.getRect(_record);
      expect(platter.width, closeTo(platter.height, 1));
      expect(platter.center.dx, closeTo(size.width / 2, 1));
      expect(
        platter.width,
        inInclusiveRange(size.width * .42, size.width * .84),
      );
      final cover = tester.widget<VideoCover>(_key('ik-mobile-vinyl-cover'));
      expect(cover.size / platter.width, inInclusiveRange(.57, .71));
      expect(cover.url, _song.coverUrl);
      expect(_key('ik-mobile-vinyl-arm'), findsOneWidget);
      final lines = find.descendant(
        of: _display,
        matching: find.textContaining('第 ', findRichText: true),
      );
      expect(lines, findsNWidgets(count));
      expect(find.text('第 4 句').hitTestable(), findsOneWidget);
      for (final key in [
        'like',
        'previous',
        'toggle',
        'next',
        'mode',
        'queue',
        'seek',
      ]) {
        expect(
          _key('ik-mobile-player-$key').hitTestable(),
          findsOneWidget,
          reason: key,
        );
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('歌词随真实位置更新，切换完整歌词复用同一请求，显示译文和前后句', (tester) async {
    var requests = 0;
    final app = await open(
      tester,
      lyrics: () async {
        requests++;
        return _timed;
      },
    );
    expect(find.text('第四句的译文'), findsOneWidget);
    final base = app.container.read(playerProvider);
    app.player.publish(base.copyWith(position: const Duration(seconds: 53)));
    await pumpIkDesktopApp(tester);
    expect(
      tester.widget<Text>(find.text('第 5 句')).style?.fontWeight,
      FontWeight.w700,
    );
    expect(find.text('第 3 句'), findsNothing);
    await tester.tap(_display);
    await pumpIkDesktopApp(tester);
    await tester.tap(_key('ik-mobile-player-show-cover'));
    await pumpIkDesktopApp(tester);
    expect(find.text('第 5 句'), findsOneWidget);
    expect(requests, 1);
    expect(app.player.seeks, isEmpty);
  });

  testWidgets('暂停保角、续播同角、切歌重置、减少动态并使用无图回退', (tester) async {
    final app = await open(tester);
    final state = app.container.read(playerProvider);
    final arm = _key('ik-mobile-vinyl-arm');
    final parked = tester.widget<AnimatedRotation>(arm).turns;
    app.player.publish(state.copyWith(isPlaying: true));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    final spinning = _angle(tester);
    expect(spinning, greaterThan(.1));
    expect(tester.widget<AnimatedRotation>(arm).turns, isNot(parked));
    app.player.publish(state);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(_angle(tester), closeTo(spinning, .001));
    app.player.publish(state.copyWith(isPlaying: true));
    await tester.pump();
    expect(_angle(tester), closeTo(spinning, .001));
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pump();
    final reduced = _angle(tester);
    await tester.pump(const Duration(seconds: 2));
    expect(_angle(tester), closeTo(reduced, .001));
    expect(tester.widget<AnimatedRotation>(arm).duration, Duration.zero);
    app.player.publish(state.copyWith(currentSong: _otherSong));
    await tester.pump();
    expect(_angle(tester), closeTo(0, .001));
    expect(
      find.descendant(
        of: _key('ik-mobile-vinyl-cover'),
        matching: find.byIcon(Icons.music_note_rounded),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('自动换句向上过渡，减少动态时立即换行', (tester) async {
    final app = await open(tester);
    final state = app.container.read(playerProvider);
    app.player.publish(state.copyWith(position: const Duration(seconds: 53)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 38));
    final incoming = find.text('第 6 句');
    expect(find.text('第 3 句'), findsOneWidget);
    final firstY = tester.getTopLeft(incoming).dy;
    await tester.pump(const Duration(milliseconds: 64));
    expect(tester.getTopLeft(incoming).dy, lessThan(firstY));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('第 3 句'), findsNothing);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pump();
    app.player.publish(state.copyWith(position: const Duration(seconds: 63)));
    await tester.pump();
    expect(find.text('第 4 句'), findsNothing);
    expect(find.text('第 7 句'), findsOneWidget);
  });

  for (final size in const [Size(320, 568), Size(640, 320)]) {
    testWidgets('双倍字号 $size 的长标题和歌词可浏览，底部控件可直接使用', (tester) async {
      final app = await open(tester, size: size, scale: 2, song: _otherSong);
      expect(_toggle.hitTestable(), findsOneWidget);
      await tester.ensureVisible(_display);
      await tester.pump();
      expect(_display.hitTestable(), findsOneWidget);
      expect(_toggle.hitTestable(), findsOneWidget);
      await tester.tap(_toggle);
      expect(app.player.calls, ['toggle']);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('请求加载、失败可重试、未匹配均保留播放器，并在新文档可用后呈现原文', (tester) async {
    var current = Completer<LyricsDocument?>();
    final app = await open(tester, lyrics: () => current.future);
    expect(find.text(VideoStrings.loadingLyrics), findsOneWidget);
    current.completeError(StateError('离线'));
    await pumpIkDesktopApp(tester);
    expect(find.text(VideoStrings.lyricsRetry), findsOneWidget);
    current = Completer<LyricsDocument?>();
    await tester.tap(_key('ik-mobile-vinyl-lyrics-retry'));
    await pumpIkDesktopApp(tester);
    current.complete(null);
    await pumpIkDesktopApp(tester);
    expect(find.text(VideoStrings.noLyrics), findsOneWidget);
    current = Completer<LyricsDocument?>();
    app.container.invalidate(lyricsProvider);
    current.complete(
      const LyricsDocument(
        lines: [LyricsLine(timestamp: Duration.zero, text: '纯音乐，请欣赏')],
      ),
    );
    await pumpIkDesktopApp(tester);
    expect(find.text('纯音乐，请欣赏'), findsOneWidget);
    await tester.tap(_toggle);
    expect(app.player.calls, ['toggle']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('关闭新版独立开关可返回原先的铜喇叭', (tester) async {
    await open(tester, enable: false);
    expect(_key('ik-mobile-gramophone'), findsOneWidget);
    expect(_record, findsNothing);
  });
}
