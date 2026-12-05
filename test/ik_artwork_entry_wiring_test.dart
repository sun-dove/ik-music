import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/models/artist.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/ik/ik_artwork_backdrop.dart';
import 'package:mconnect/video_app/ik/ik_playback_bar.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_playback.dart';
import 'package:mconnect/video_app/ui/player_page.dart';
import 'package:mconnect/video_app/ui/video_shell.dart';
import 'package:mconnect/video_app/windows/windows_player_page.dart';

import 'support/ik_desktop_app_fixture.dart';

const _song = Song(
  id: 'artwork-entry-no-cover',
  platform: PlatformType.qq,
  name: '取色接线无封面歌曲',
  artists: [Artist(id: 'artwork-entry-artist', name: '接线歌手')],
  duration: Duration(minutes: 4),
);

RecordingDesktopPlayer _player() => RecordingDesktopPlayer()
  ..publish(
    const PlayerState(
      currentSong: _song,
      playlist: [_song],
      currentIndex: 0,
      position: Duration(minutes: 1),
      duration: Duration(minutes: 4),
    ),
  );

Future<void> _drain(WidgetTester tester) async {
  for (var frame = 0; frame < 7; frame++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void _expectIsolated(
  WidgetTester tester,
  IkDesktopAppTestHarness app,
  PlayerState before,
) {
  expect(app.player.calls, isEmpty);
  expect(app.player.seeks, isEmpty);
  expect(app.container.read(playerProvider), same(before));
  expect(tester.takeException(), isNull);
}

void main() {
  final environment = IkDesktopAppTestEnvironment();
  setUpAll(environment.initialize);
  setUp(environment.reset);
  tearDown(environment.resetPlatform);
  tearDownAll(environment.dispose);

  testWidgets('A06-ENTRY 旧VideoMusicApp迷你入口显式启用取色且空封面不操作播放器', (tester) async {
    final app = await environment.mount(
      tester,
      redesign: false,
      workspace: false,
      quickExperienceRefinements: false,
      player: _player(),
    );
    expect(app.router, isNull);
    expect(find.byType(VideoPlayerPage), findsNothing);
    final before = app.container.read(playerProvider);
    app.player.clearCalls();
    await tester.tap(
      find
          .descendant(
            of: find.byType(VideoMiniPlayer),
            matching: find.text(_song.name),
          )
          .hitTestable(),
    );
    await _drain(tester);
    final page = tester.widget<VideoPlayerPage>(find.byType(VideoPlayerPage));
    expect(page.song, same(_song));
    expect(page.enableArtworkBackdrop, isTrue);
    final background = find.descendant(
      of: find.byType(VideoPlayerPage),
      matching: find.byType(IkArtworkBackdrop),
    );
    expect(background, findsOneWidget);
    final backdrop = tester.widget<IkArtworkBackdrop>(background);
    expect(backdrop.enabled, isTrue);
    expect(backdrop.cover, isNull);
    expect(backdrop.identity, 'qq:artwork-entry-no-cover:');
    expect(find.byType(WindowsPlayerPage), findsNothing);
    _expectIsolated(tester, app, before);
    await tester.tap(
      find
          .descendant(
            of: find.byType(VideoPlayerPage),
            matching: find.byType(InkWell),
          )
          .first,
    );
    await _drain(tester);
    expect(find.byType(VideoPlayerPage), findsNothing);
    expect(find.byType(VideoMiniPlayer).hitTestable(), findsOneWidget);
    _expectIsolated(tester, app, before);
  });

  testWidgets('A06-ENTRY 新Windows实际播放入口保留既有IkCoverTheme', (tester) async {
    final app = await environment.mount(tester, player: _player());
    final before = app.container.read(playerProvider);
    app.player.clearCalls();
    await tester.tap(
      find
          .descendant(
            of: find.byType(IkPlaybackBar),
            matching: find.text(_song.name),
          )
          .hitTestable(),
    );
    await _drain(tester);
    expect(app.router!.state.uri.path, '/player');
    final page = tester.widget<WindowsPlayerPage>(
      find.byType(WindowsPlayerPage),
    );
    expect(page.song, same(_song));
    final background = find.descendant(
      of: find.byType(WindowsPlayerPage),
      matching: find.byType(IkCoverTheme),
    );
    expect(background, findsOneWidget);
    expect(tester.widget<IkCoverTheme>(background).cover, isNull);
    expect(find.byType(IkArtworkBackdrop), findsNothing);
    expect(find.byType(VideoPlayerPage), findsNothing);
    _expectIsolated(tester, app, before);
    app.router!.pop();
    await _drain(tester);
    expect(find.byType(WindowsPlayerPage), findsNothing);
    _expectIsolated(tester, app, before);
  });

  testWidgets('A06-ENTRY 手机实际迷你入口启用取色且保持空封面回退', (tester) async {
    final app = await environment.mount(
      tester,
      mobileExperience: true,
      platform: AppPlatform.android,
      size: const Size(430, 932),
      player: _player(),
    );
    final before = app.container.read(playerProvider);
    app.player.clearCalls();
    await tester.tap(find.byKey(const ValueKey('ik-mobile-mini-open')));
    await _drain(tester);
    expect(app.router!.state.uri.path, '/player');
    expect(find.byType(IkMobilePlayerPage), findsOneWidget);
    final background = find.descendant(
      of: find.byType(IkMobilePlayerPage),
      matching: find.byType(IkArtworkBackdrop),
    );
    expect(background, findsOneWidget);
    final backdrop = tester.widget<IkArtworkBackdrop>(background);
    expect(backdrop.enabled, isTrue);
    expect(backdrop.cover, isNull);
    expect(backdrop.identity, 'qq:artwork-entry-no-cover:');
    expect(find.byType(WindowsPlayerPage), findsNothing);
    expect(find.byType(VideoPlayerPage), findsNothing);
    _expectIsolated(tester, app, before);
    await tester.tap(find.byKey(const ValueKey('ik-mobile-player-close')));
    await _drain(tester);
    expect(find.byType(IkMobilePlayerPage), findsNothing);
    expect(
      find.byKey(const ValueKey('ik-mobile-mini-open')).hitTestable(),
      findsOneWidget,
    );
    _expectIsolated(tester, app, before);
  });
}
