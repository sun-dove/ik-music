import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/models/artist.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/ui/video_shell.dart';

import 'support/ik_desktop_app_fixture.dart';

const _songs = [
  Song(
    id: 'disc-1',
    platform: PlatformType.qq,
    name: '晴天',
    artists: [Artist(id: 'singer', name: '演唱者')],
    coverUrl: 'https://example.invalid/cover/disc-1.jpg',
  ),
  Song(
    id: 'disc-1',
    platform: PlatformType.netease,
    name: '夜色',
    artists: [Artist(id: 'singer', name: '演唱者')],
  ),
];

Finder _key(String name) => find.byKey(ValueKey(name));

Finder get _cover => _key('ik-mobile-player-cover');

Finder get _rotation =>
    find.descendant(of: _cover, matching: find.byType(RotationTransition));

double _angle(WidgetTester tester) {
  final transform = tester.widget<Transform>(
    find.descendant(of: _rotation, matching: find.byType(Transform)).first,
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
    bool compact = true,
  }) async {
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    final app = await environment.mount(
      tester,
      mobileExperience: true,
      compactMobileDetails: compact,
      platform: AppPlatform.android,
      size: size,
    );
    app.player.publish(
      PlayerState(
        currentSong: _songs.first,
        playlist: _songs,
        currentIndex: 0,
        position: const Duration(seconds: 17),
        duration: const Duration(minutes: 3),
      ),
    );
    await pumpIkDesktopApp(tester);
    await tester.tap(_key('ik-mobile-mini-open'));
    await pumpIkDesktopApp(tester);
    final route = ModalRoute.of(tester.element(_cover))!;
    await tester.pump(route.transitionDuration);
    await tester.pump();
    expect(route.animation!.isCompleted, isTrue);
    return app;
  }

  for (final size in const [Size(320, 568), Size(360, 800), Size(430, 932)]) {
    testWidgets('手机唱片 $size 居中显示当前封面，曲名、歌词和进度首屏可达', (tester) async {
      await openPlayer(tester, size: size);
      final disc = tester.getRect(_cover);
      expect(disc.width, closeTo(math.min(200, size.width * .54), 1));
      expect(disc.height, closeTo(disc.width, .01));
      expect(disc.center.dx, closeTo(size.width / 2, 1));
      final artwork = find.descendant(
        of: _cover,
        matching: find.byType(VideoCover),
      );
      expect(tester.widget<VideoCover>(artwork).url, _songs.first.coverUrl);
      expect(
        find.descendant(of: _cover, matching: find.byType(ClipOval)),
        findsWidgets,
      );
      final hub = tester.getRect(_key('ik-mobile-player-disc-hub'));
      expect((hub.center - disc.center).distance, lessThan(.1));
      expect(hub.width, inExclusiveRange(disc.width * .05, disc.width * .24));

      final content = _key('ik-mobile-player-content');
      final title = find.descendant(
        of: content,
        matching: find.text(_songs.first.name),
      );
      final lyrics = _key('ik-mobile-player-show-lyrics');
      final seek = _key('ik-mobile-player-seek');
      for (final target in [
        title,
        lyrics,
        seek,
        _key('ik-mobile-player-more'),
      ]) {
        expect(target.hitTestable(), findsOneWidget);
      }
      expect(tester.getTopLeft(title).dy, greaterThanOrEqualTo(disc.bottom));
      final lyricsToSeek =
          tester.getTopLeft(seek).dy - tester.getBottomLeft(lyrics).dy;
      expect(
        lyricsToSeek,
        inInclusiveRange(0, size.height * .16),
        reason: '缩小封面后，歌词入口和进度条之间不能留下大块空白',
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('手机唱片播时慢转，暂停保留角度，同曲进度更新后续转，跨平台同 ID 换曲归零', (tester) async {
    final app = await openPlayer(tester);
    final initial = app.container.read(playerProvider);
    expect(_rotation, findsOneWidget);
    expect(_angle(tester), closeTo(0, .001));
    app.player.publish(initial.copyWith(isPlaying: true));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final firstAngle = _angle(tester);
    expect(firstAngle, inInclusiveRange(.1, .6));
    app.player.publish(initial);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(_angle(tester), closeTo(firstAngle, .001));
    app.player.publish(
      initial.copyWith(isPlaying: true, position: const Duration(seconds: 32)),
    );
    await tester.pump();
    expect(_angle(tester), closeTo(firstAngle, .001));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(_angle(tester), closeTo(2 * firstAngle, .01));
    app.player.publish(
      initial.copyWith(
        currentSong: _songs.last,
        currentIndex: 1,
        isPlaying: true,
      ),
    );
    await tester.pump();
    expect(_angle(tester), closeTo(0, .001));
    expect(
      find.descendant(
        of: _cover,
        matching: find.byIcon(Icons.music_note_rounded),
      ),
      findsOneWidget,
    );
    expect(app.player.calls, isEmpty);
    expect(app.player.seeks, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('手机唱片响应系统减少动态，歌词、菜单和收起都可用', (tester) async {
    final app = await openPlayer(tester);
    app.player.publish(
      app.container.read(playerProvider).copyWith(isPlaying: true),
    );
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(_rotation, findsOneWidget);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pump();
    final held = _angle(tester);
    await tester.pump(const Duration(seconds: 3));
    expect(_angle(tester), closeTo(held, .001));
    tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(_angle(tester), greaterThan(held));

    await tester.tap(_key('ik-mobile-player-more'));
    await pumpIkDesktopApp(tester);
    expect(_key('ik-mobile-player-more-sheet').hitTestable(), findsOneWidget);
    final obscured = _angle(tester);
    await tester.pump(const Duration(seconds: 2));
    expect(_angle(tester), closeTo(obscured, .001));
    await tester.tap(_key('ik-mobile-player-more-close'));
    await pumpIkDesktopApp(tester);
    await tester.tap(_key('ik-mobile-player-show-lyrics'));
    await pumpIkDesktopApp(tester);
    expect(_cover, findsNothing);
    await tester.tap(_key('ik-mobile-player-show-cover'));
    await pumpIkDesktopApp(tester);
    expect(_cover, findsOneWidget);
    await tester.tap(_key('ik-mobile-player-toggle'));
    expect(app.player.calls, ['toggle']);
    await tester.tap(_key('ik-mobile-player-close'));
    await pumpIkDesktopApp(tester);
    expect(_cover, findsNothing);
    expect(_key('ik-mobile-mini-open').hitTestable(), findsOneWidget);
    expect(app.player.seeks, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('原手机入口仍使用原尺寸的静态方形封面', (tester) async {
    await openPlayer(tester, compact: false);
    final cover = tester.widget<VideoCover>(_cover);
    expect(cover.size, 312);
    expect(cover.radius, 20);
    expect(cover.url, _songs.first.coverUrl);
    expect(_rotation, findsNothing);
    expect(tester.takeException(), isNull);
  });
}
