import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/features/player/data/playback_keep_alive_service.dart';
import 'package:mconnect/features/player/data/playback_notification_service.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/models/artist.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_playback.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_shell.dart';
import 'package:mconnect/video_app/multi_source/multi_source_player.dart';

import 'support/content_page_fakes.dart';

const _song = Song(
  id: 'mini-motion',
  name: '连续收放歌曲',
  platform: PlatformType.qq,
  artists: [Artist(id: 'artist', name: '歌手')],
  duration: Duration(minutes: 3),
);
const _miniKey = ValueKey('mini-motion-slot');
const _pageKey = ValueKey('mini-motion-body');

class _MotionPlayer extends PlayerNotifier {
  _MotionPlayer()
    : super(
        audioController: IdleAudioController(),
        audioControllerFactory: IdleAudioController.new,
        keepAliveController: const NoopPlaybackKeepAliveController(),
        notificationController: const NoopPlaybackNotificationController(),
        stuckWatchdogInterval: Duration.zero,
        playbackHealthCheckInterval: Duration.zero,
        playbackMemorySaveInterval: Duration.zero,
      );

  int toggles = 0;
  final seeks = <Duration>[];

  void showSong() => state = const PlayerState(
    currentSong: _song,
    playlist: [_song],
    currentIndex: 0,
    duration: Duration(minutes: 3),
  );

  void clearSong() => state = const PlayerState();

  void position(Duration value) => state = state.copyWith(position: value);

  @override
  Future<void> togglePlay() async => toggles++;

  @override
  Future<void> seek(Duration value) async => seeks.add(value);
}

Future<_MotionPlayer> _mount(
  WidgetTester tester, {
  bool initialSong = false,
  bool reduceMotion = false,
  Size size = const Size(360, 800),
  double scale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  final player = _MotionPlayer();
  if (initialSong) player.showSong();
  final container = ProviderContainer(
    overrides: [
      playerProvider.overrideWith((ref) => player),
      sourcePlaybackViewProvider.overrideWith(
        (ref) => const SourcePlaybackView(),
      ),
    ],
  );
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: reduceMotion,
            textScaler: TextScaler.linear(scale),
          ),
          child: child!,
        ),
        home: IkMobileShell(
          index: 0,
          onSelect: (_) {},
          onBack: () {},
          onSettings: () {},
          onAccount: () {},
          showRouteBody: false,
          pages: const [
            SizedBox.expand(key: _pageKey),
            SizedBox(),
            SizedBox(),
          ],
          miniPlayer: SizedBox(
            key: _miniKey,
            child: IkMobileMiniPlayer(onOpen: () {}),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox());
    container.dispose();
    await tester.pump();
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  return player;
}

double _height(WidgetTester tester) =>
    tester.getSize(find.byKey(_miniKey)).height;

void main() {
  testWidgets('MINI-M01 无曲到有曲真实壳高度逐帧展开，不突然跳满', (tester) async {
    final player = await _mount(tester);
    final initialBody = tester.getSize(find.byKey(_pageKey)).height;
    expect(_height(tester), 0);
    player.showSong();
    await tester.pump();
    expect(_height(tester), 0);
    await tester.pump(const Duration(milliseconds: 70));
    final middle = _height(tester);
    final middleBody = tester.getSize(find.byKey(_pageKey)).height;
    await tester.pumpAndSettle();
    final expanded = _height(tester);
    expect(middle, greaterThan(0));
    expect(middle, lessThan(expanded));
    expect(initialBody - middleBody, closeTo(middle, .1));
    expect(player.toggles, 0);
    expect(player.seeks, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('MINI-M02 有曲到无曲保留收缩过程，终点零高且无操作残留', (tester) async {
    final player = await _mount(tester, initialSong: true);
    final expanded = _height(tester);
    player.clearSong();
    await tester.pump();
    expect(_height(tester), closeTo(expanded, .1));
    await tester.pump(const Duration(milliseconds: 70));
    expect(_height(tester), greaterThan(0));
    expect(_height(tester), lessThan(expanded));
    await tester.pumpAndSettle();
    expect(_height(tester), 0);
    expect(find.byKey(const ValueKey('ik-mobile-mini-toggle')), findsNothing);
    expect(find.byKey(const ValueKey('ik-mobile-mini-open')), findsNothing);
    expect(player.toggles, 0);
    expect(player.seeks, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('MINI-M03 中途反向连续收放，同曲进度不会改变高度', (tester) async {
    final player = await _mount(tester, initialSong: true);
    final expanded = _height(tester);
    player.clearSong();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final shrinking = _height(tester);
    expect(shrinking, inExclusiveRange(0, expanded));
    player.showSong();
    await tester.pump();
    expect(_height(tester), closeTo(shrinking, .1));
    await tester.pumpAndSettle();
    expect(_height(tester), closeTo(expanded, .1));
    player.position(const Duration(seconds: 38));
    await tester.pump();
    expect(_height(tester), closeTo(expanded, .1));
    expect(player.seeks, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('MINI-M04 减少动画立即收放，首次有曲不额外播放', (tester) async {
    final player = await _mount(tester, reduceMotion: true);
    player.showSong();
    await tester.pump();
    expect(_height(tester), greaterThanOrEqualTo(62));
    player.clearSong();
    await tester.pump();
    expect(_height(tester), 0);
    expect(player.toggles, 0);
    expect(player.seeks, isEmpty);
    expect(tester.takeException(), isNull);
  });

  for (final layout in const [
    (size: Size(320, 568), scale: 1.0),
    (size: Size(320, 360), scale: 1.5),
    (size: Size(430, 932), scale: 2.0),
  ]) {
    testWidgets('MINI-M05 收放终点触控与窄屏大字 ${layout.size}/${layout.scale}', (
      tester,
    ) async {
      final player = await _mount(
        tester,
        size: layout.size,
        scale: layout.scale,
      );
      player.showSong();
      await tester.pumpAndSettle();
      final toggle = find.byKey(const ValueKey('ik-mobile-mini-toggle'));
      expect(toggle.hitTestable(), findsOneWidget);
      expect(tester.getSize(toggle).width, greaterThanOrEqualTo(48));
      expect(tester.getSize(toggle).height, greaterThanOrEqualTo(48));
      await tester.tap(toggle);
      expect(player.toggles, 1);
      player.clearSong();
      await tester.pumpAndSettle();
      expect(_height(tester), 0);
      expect(
        find.byKey(const ValueKey('ik-mobile-navigation')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }
}
