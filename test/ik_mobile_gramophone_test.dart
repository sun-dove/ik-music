import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/models/artist.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_scope.dart';
import 'package:mconnect/video_app/ui/video_shell.dart';

import 'support/ik_desktop_app_fixture.dart';

const _songs = [
  Song(
    id: 'same',
    platform: PlatformType.netease,
    name: '寒烟',
    artists: [Artist(id: 'a', name: '歌手甲')],
    coverUrl: 'https://example.invalid/sleeve.jpg',
  ),
  Song(
    id: 'same',
    platform: PlatformType.qq,
    name: '一首在窄屏上需要自然折行的长歌名（演唱会版）',
    artists: [Artist(id: 'b', name: '两位歌手共同演唱的现场录音')],
  ),
];

Finder _key(String value) => find.byKey(ValueKey(value));
Finder get _machine => _key('ik-mobile-gramophone');
Finder get _record => _key('ik-mobile-gramophone-record');
Finder get _arm => _key('ik-mobile-gramophone-arm');
Finder get _label => _key('ik-mobile-gramophone-label');
Finder get _lyrics => _key('ik-mobile-player-show-lyrics');
Finder get _seek => _key('ik-mobile-player-seek');
Finder get _play => _key('ik-mobile-player-toggle');

double _angle(WidgetTester tester) {
  final transform = tester.widget<Transform>(
    find.descendant(of: _record, matching: find.byType(Transform)).first,
  );
  return math.atan2(
    transform.transform.entry(1, 0),
    transform.transform.entry(0, 0),
  );
}

void main() {
  final environment = IkDesktopAppTestEnvironment();
  setUpAll(environment.initialize);
  setUp(environment.reset);
  tearDown(environment.resetPlatform);
  tearDownAll(environment.dispose);

  Future<IkDesktopAppTestHarness> openPlayer(
    WidgetTester tester, {
    Size size = const Size(360, 800),
    bool enable = true,
    int index = 0,
    double scale = 1,
  }) async {
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    final app = await environment.mount(
      tester,
      mobileExperience: true,
      compactMobileDetails: true,
      platform: AppPlatform.android,
      size: size,
      extraOverrides: [
        if (enable) ikMobileGramophoneProvider.overrideWithValue(true),
      ],
    );
    app.player.publish(
      PlayerState(
        currentSong: _songs[index],
        playlist: _songs,
        currentIndex: index,
        position: const Duration(seconds: 17),
        duration: const Duration(minutes: 3),
      ),
    );
    await pumpIkDesktopApp(tester);
    await tester.tap(_key('ik-mobile-mini-open'));
    await pumpIkDesktopApp(tester);
    final route = ModalRoute.of(tester.element(_key('ik-mobile-player-page')))!;
    await tester.pump(route.transitionDuration);
    await tester.pump();
    expect(route.animation!.isCompleted, isTrue);
    if (scale != 1) {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpIkDesktopApp(tester);
    }
    return app;
  }

  for (final size in const [Size(320, 568), Size(360, 800), Size(430, 932)]) {
    testWidgets('顶部“正在播放”栏与唱机相邻，不随竖屏高度拉开 $size', (tester) async {
      await openPlayer(tester, size: size);
      final illustration = _machine.evaluate().isEmpty
          ? _key('ik-mobile-player-cover')
          : _machine;
      final headerBottom = tester
          .getBottomLeft(_key('ik-mobile-player-more'))
          .dy;
      expect(
        tester.getTopLeft(illustration).dy - headerBottom,
        inInclusiveRange(8, 20),
      );
      expect(tester.takeException(), isNull);
    });
    testWidgets('安卓留声机 $size 居中、小于屏宽并显示当前专辑标签', (tester) async {
      await openPlayer(tester, size: size);
      expect(_machine, findsOneWidget);
      final frame = tester.getRect(_machine);
      expect(frame.center.dx, closeTo(size.width / 2, 1));
      expect(
        frame.width,
        inInclusiveRange(140, math.min(300, size.width * .85)),
      );
      expect(frame.height, lessThan(frame.width));
      expect(tester.widget<VideoCover>(_label).url, _songs.first.coverUrl);
      expect(_arm, findsOneWidget);
      expect(_record, findsOneWidget);
      expect(tester.takeException(), isNull);
    });
    testWidgets('安卓播放页 $size 的曲名紧跟插画，歌词和进度相邻，主要操作首屏可点', (tester) async {
      await openPlayer(tester, size: size);
      final illustration = _machine.evaluate().isEmpty
          ? _key('ik-mobile-player-cover')
          : _machine;
      final title = find.descendant(
        of: _key('ik-mobile-player-page'),
        matching: find.text(_songs.first.name),
      );
      expect(
        tester.getTopLeft(title).dy - tester.getBottomLeft(illustration).dy,
        inInclusiveRange(8, 28),
      );
      expect(
        tester.getTopLeft(_seek).dy - tester.getBottomLeft(_lyrics).dy,
        inInclusiveRange(0, 24),
      );
      for (final target in [
        title,
        _lyrics,
        _seek,
        _play,
        _key('ik-mobile-player-like'),
      ]) {
        expect(target.hitTestable(), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('留声机随真实播放和暂停落针抬针，继续沿用角度，另一平台同 ID 换曲复位且显示无封面占位', (tester) async {
    final app = await openPlayer(tester);
    final paused = app.container.read(playerProvider);
    expect(_record, findsOneWidget);
    final parked = tester.widget<AnimatedRotation>(_arm).turns;
    expect(_angle(tester), closeTo(0, .001));
    app.player.publish(paused.copyWith(isPlaying: true));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final spinning = _angle(tester);
    expect(spinning, inInclusiveRange(.08, .65));
    expect(tester.widget<AnimatedRotation>(_arm).turns, isNot(parked));
    app.player.publish(paused);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(_angle(tester), closeTo(spinning, .001));
    expect(tester.widget<AnimatedRotation>(_arm).turns, parked);
    app.player.publish(
      paused.copyWith(isPlaying: true, position: const Duration(seconds: 32)),
    );
    await tester.pump();
    expect(_angle(tester), closeTo(spinning, .001));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(_angle(tester), closeTo(spinning * 2, .01));
    app.player.publish(
      paused.copyWith(
        currentSong: _songs.last,
        currentIndex: 1,
        isPlaying: true,
      ),
    );
    await tester.pump();
    expect(_angle(tester), closeTo(0, .001));
    expect(tester.widget<VideoCover>(_label).url, isNull);
    expect(
      find.descendant(
        of: _label,
        matching: find.byIcon(Icons.music_note_rounded),
      ),
      findsOneWidget,
    );
    expect(app.player.calls, isEmpty);
    expect(app.player.seeks, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('减少动态时盘面静止，更多面板和歌词返回仍在本曲，播放按钮沿用原指令', (tester) async {
    final app = await openPlayer(tester);
    final initial = app.container.read(playerProvider);
    app.player.publish(initial.copyWith(isPlaying: true));
    await pumpIkDesktopApp(tester);
    expect(_record, findsOneWidget);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pump();
    final held = _angle(tester);
    await tester.pump(const Duration(seconds: 2));
    expect(_angle(tester), closeTo(held, .001));
    expect(tester.widget<AnimatedRotation>(_arm).duration, Duration.zero);
    tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
    await pumpIkDesktopApp(tester);
    await tester.tap(_key('ik-mobile-player-more'));
    await pumpIkDesktopApp(tester);
    final covered = _angle(tester);
    await tester.pump(const Duration(seconds: 2));
    expect(_angle(tester), closeTo(covered, .001));
    await tester.tap(_key('ik-mobile-player-more-close'));
    await pumpIkDesktopApp(tester);
    await tester.tap(_lyrics);
    await pumpIkDesktopApp(tester);
    expect(_machine, findsNothing);
    await tester.tap(_key('ik-mobile-player-show-cover'));
    await pumpIkDesktopApp(tester);
    expect(_machine, findsOneWidget);
    expect(app.container.read(playerProvider).currentSong, _songs.first);
    await tester.tap(_play);
    expect(app.player.calls, ['toggle']);
    expect(tester.takeException(), isNull);
  });

  for (final size in const [Size(320, 568), Size(640, 320)]) {
    testWidgets('双倍字号 $size 的长歌名可见，歌词往返及播放可触达', (tester) async {
      await openPlayer(tester, size: size, scale: 2, index: 1);
      final title = _key('ik-mobile-gramophone-title');
      expect(title, findsOneWidget);
      await tester.ensureVisible(title);
      await tester.pump();
      expect(title.hitTestable(), findsOneWidget);
      await tester.ensureVisible(_lyrics);
      await tester.pump();
      expect(_lyrics.hitTestable(), findsOneWidget);
      await tester.tap(_lyrics);
      await pumpIkDesktopApp(tester);
      await tester.tap(_key('ik-mobile-player-show-cover'));
      await pumpIkDesktopApp(tester);
      await tester.ensureVisible(_play);
      await tester.pump();
      expect(_play.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('缺省关闭留声机时旧的手机唱片入口继续可用', (tester) async {
    await openPlayer(tester, enable: false);
    expect(_machine, findsNothing);
    expect(_key('ik-mobile-player-disc-hub'), findsOneWidget);
    expect(_lyrics.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
