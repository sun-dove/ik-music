import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:mconnect/core/database/app_database.dart';
import 'package:mconnect/features/library/presentation/providers/likes_provider.dart';
import 'package:mconnect/features/player/data/playback_keep_alive_service.dart';
import 'package:mconnect/features/player/data/playback_notification_service.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/features/player/presentation/providers/lyrics_provider.dart';
import 'package:mconnect/lyrics/models/lyrics_line.dart';
import 'package:mconnect/models/artist.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_playback.dart';
import 'package:mconnect/video_app/ik/ik_artwork_backdrop.dart';
import 'package:mconnect/video_app/ik/ik_player_lyrics_style.dart';
import 'package:mconnect/video_app/ui/player_page.dart';
import 'package:mconnect/video_app/ui/video_theme.dart';

import 'support/content_page_fakes.dart' show IdleAudioController;

const _redUrl = 'https://artwork.invalid/formal-red.png';
const _blueUrl = 'https://artwork.invalid/formal-blue.png';

Song _song(String coverUrl) => Song(
  id: coverUrl,
  platform: PlatformType.qq,
  name: '封面取色正式验收歌曲',
  artists: const [Artist(id: 'artwork-artist', name: '正式验收歌手')],
  coverUrl: coverUrl,
  duration: const Duration(minutes: 3),
);

Future<Uint8List> _png(Color color) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder)
      .drawRect(const Rect.fromLTWH(0, 0, 48, 48), Paint()..color = color);
  final picture = recorder.endRecording();
  final image = await picture.toImage(48, 48);
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  } finally {
    image.dispose();
    picture.dispose();
  }
}

Future<void> _cachePng(WidgetTester tester, String url, Color color) async {
  final bytes = await tester.runAsync(() => _png(color));
  final decoded = await tester.runAsync(() async {
    final codec = await ui.instantiateImageCodec(bytes!);
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  });
  final provider = NetworkImage(url);
  final cache = PaintingBinding.instance.imageCache;
  cache.evict(provider);
  cache.putIfAbsent(
    provider,
    () => OneFrameImageStreamCompleter(
      Future<ImageInfo>.value(ImageInfo(image: decoded!)),
    ),
  );
  addTearDown(() => cache.evict(provider));
}

Future<void> _settleArtwork(WidgetTester tester) async {
  for (var turn = 0; turn < 40; turn++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
    if (_pageGradient(tester) != null) break;
  }
  await tester.pump(const Duration(milliseconds: 600));
}

List<Color>? _pageGradient(WidgetTester tester) {
  final viewSize = tester.view.physicalSize / tester.view.devicePixelRatio;
  for (final element in find.byType(DecoratedBox).evaluate()) {
    final decoration = (element.widget as DecoratedBox).decoration;
    if (decoration is! BoxDecoration || decoration.gradient == null) continue;
    final size = tester.getSize(
      find.byElementPredicate((candidate) => identical(candidate, element)),
    );
    if (size.width >= viewSize.width && size.height >= viewSize.height) {
      return decoration.gradient!.colors;
    }
  }
  return null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<({ProviderContainer container, _Player player})> mountMobile(
    WidgetTester tester,
    Song song, {
    Size size = const Size(430, 932),
    double scale = 1,
    IkPlayerLyricsPreferences? preferences,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    final player = _Player()..publish(song);
    final container = ProviderContainer(
      overrides: [
        playerProvider.overrideWith((ref) => player),
        likesProvider.overrideWith((ref) => _Likes()),
        lyricsProvider.overrideWith(
          (ref) async => const LyricsDocument(
            format: LyricsFormat.lrc,
            lines: [LyricsLine(timestamp: Duration.zero, text: '封面渐变歌词')],
          ),
        ),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: VideoTheme.light,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: IkMobilePlayerPage(
            onAudio: () {},
            lyricsPreferences: preferences,
          ),
        ),
      ),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await tester.pump();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pump();
    return (container: container, player: player);
  }

  testWidgets('ART06 手机真实入口完整红蓝样本形成全幅渐变且跟随封面', (tester) async {
    await _cachePng(tester, _redUrl, const Color(0xffdc3040));
    await _cachePng(tester, _blueUrl, const Color(0xff2658d9));
    final app = await mountMobile(tester, _song(_redUrl));
    final observed = <List<Color>?>[];
    for (final cover in [_redUrl, _blueUrl]) {
      app.player.publish(_song(cover));
      await tester.pump();
      await _settleArtwork(tester);
      expect(
        find.byKey(const ValueKey('ik-mobile-player-cover')),
        findsOneWidget,
      );
      final raw = tester.widget<RawImage>(
        find.descendant(
          of: find.byKey(const ValueKey('ik-mobile-player-cover')),
          matching: find.byType(RawImage),
        ),
      );
      expect(raw.image, isNotNull);
      expect(find.text('封面取色正式验收歌曲'), findsOneWidget);
      expect(tester.takeException(), isNull);
      observed.add(_pageGradient(tester));
    }
    expect(observed, everyElement(isNotNull), reason: '两张真实封面均需形成播放页全幅渐变。');
    expect(observed[0], isNot(equals(observed[1])), reason: '不能用固定主题色冒充封面取色。');
    expect(app.player.seeks, isEmpty);
    expect(app.player.toggles, 0);
  });

  testWidgets('ART06 手机同封面位置更新保留封面且零额外播放操作', (tester) async {
    await _cachePng(tester, _redUrl, const Color(0xffdc3040));
    final song = _song(_redUrl);
    final app = await mountMobile(tester, song);
    await _settleArtwork(tester);
    for (final seconds in [1, 2, 15, 30]) {
      app.player.publish(song, position: Duration(seconds: seconds));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('ik-mobile-player-cover')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    }
    expect(app.player.seeks, isEmpty);
    expect(app.player.toggles, 0);
    expect(app.player.nextCalls, 0);
    expect(app.player.previousCalls, 0);
  });

  testWidgets('ART06 旧VideoPlayerPage缺省仍模糊封面不启用新渐变', (tester) async {
    await _cachePng(tester, _redUrl, const Color(0xffdc3040));
    tester.view.physicalSize = const Size(430, 932);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final calls = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: VideoTheme.light,
        home: VideoPlayerPage(
          song: _song(_redUrl),
          position: const Duration(seconds: 12),
          duration: const Duration(minutes: 3),
          isPlaying: false,
          onToggle: () => calls.add('toggle'),
          onPrevious: () => calls.add('previous'),
          onNext: () => calls.add('next'),
          onSeek: (_) => calls.add('seek'),
          onQueue: () => calls.add('queue'),
          onMode: () => calls.add('mode'),
        ),
      ),
    );
    await _settleArtwork(tester);
    expect(find.byType(ImageFiltered), findsOneWidget);
    expect(find.byType(IkArtworkBackdrop), findsNothing);
    expect(_pageGradient(tester), isNull);
    expect(calls, isEmpty);
    expect(tester.takeException(), isNull);
  });

  for (final dark in [false, true]) {
    testWidgets('ART06 旧VideoPlayerPage显式启用才产生渐变 $dark', (tester) async {
      await _cachePng(tester, _redUrl, const Color(0xffdc3040));
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final calls = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: dark ? VideoTheme.dark : VideoTheme.light,
          home: VideoPlayerPage(
            song: _song(_redUrl),
            position: const Duration(seconds: 12),
            duration: const Duration(minutes: 3),
            isPlaying: false,
            enableArtworkBackdrop: true,
            onToggle: () => calls.add('toggle'),
            onPrevious: () => calls.add('previous'),
            onNext: () => calls.add('next'),
            onSeek: (_) => calls.add('seek'),
            onQueue: () => calls.add('queue'),
            onMode: () => calls.add('mode'),
          ),
        ),
      );
      await _settleArtwork(tester);
      expect(find.byType(IkArtworkBackdrop), findsOneWidget);
      expect(_pageGradient(tester), isNotNull);
      expect(calls, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  for (final custom in [false, true]) {
    testWidgets('ART06 手机歌词默认仅成功取色透明并优先自定义 $custom', (tester) async {
      await _cachePng(tester, _redUrl, const Color(0xffdc3040));
      final preferences = custom
          ? IkPlayerLyricsPreferences(
              _Box(
                const IkPlayerLyricsStyle(backgroundColor: Color(0xff1b1530))
                    .toJson(),
              ),
            )
          : null;
      if (preferences != null) addTearDown(preferences.dispose);
      final app = await mountMobile(
        tester,
        _song(_redUrl),
        preferences: preferences,
      );
      await _settleArtwork(tester);
      await tester.tap(
        find.byKey(const ValueKey('ik-mobile-player-show-lyrics')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final background = tester
          .widget<ColoredBox>(
            find.byKey(const ValueKey('ik-mobile-lyrics-surface')),
          )
          .color;
      expect(background, custom ? const Color(0xff1b1530) : Colors.transparent);
      expect(_pageGradient(tester), custom ? isNull : isNotNull);
      expect(find.text('封面渐变歌词'), findsOneWidget);
      expect(app.player.seeks, isEmpty);
      expect(app.player.toggles, 0);
      expect(tester.takeException(), isNull);
    });
  }

  for (final layout in [
    (const Size(320, 568), 1.0),
    (const Size(430, 932), 2.0),
    (const Size(640, 360), 1.3),
  ]) {
    testWidgets('ART06 手机取色入口布局与播放操作保持 ${layout.$1}/${layout.$2}', (
      tester,
    ) async {
      await _cachePng(tester, _redUrl, const Color(0xffdc3040));
      final app = await mountMobile(
        tester,
        _song(_redUrl),
        size: layout.$1,
        scale: layout.$2,
      );
      await _settleArtwork(tester);
      expect(_pageGradient(tester), isNotNull);
      final toggle = find.byKey(const ValueKey('ik-mobile-player-toggle'));
      expect(toggle.hitTestable(), findsOneWidget);
      await tester.tap(toggle);
      await tester.pump();
      expect(app.player.toggles, 1);
      expect(app.player.seeks, isEmpty);
      expect(app.player.nextCalls, 0);
      expect(app.player.previousCalls, 0);
      expect(tester.takeException(), isNull);
    });
  }
}

class _Player extends PlayerNotifier {
  _Player()
    : super(
        audioController: IdleAudioController(),
        audioControllerFactory: IdleAudioController.new,
        keepAliveController: const NoopPlaybackKeepAliveController(),
        notificationController: const NoopPlaybackNotificationController(),
        playbackHealthCheckInterval: Duration.zero,
        playbackMemorySaveInterval: Duration.zero,
        stuckWatchdogInterval: Duration.zero,
      );

  final seeks = <Duration>[];
  int toggles = 0, nextCalls = 0, previousCalls = 0;

  void publish(Song song, {Duration position = Duration.zero}) {
    state = PlayerState(
      currentSong: song,
      playlist: [song],
      position: position,
      duration: song.duration,
    );
  }

  @override
  Future<void> seek(Duration position) async => seeks.add(position);

  @override
  Future<void> togglePlay() async => toggles++;

  @override
  Future<void> skipToNext() async => nextCalls++;

  @override
  Future<void> skipToPrevious() async => previousCalls++;
}

class _LikesDao extends Fake implements LikesDao {}

class _SongsDao extends Fake implements SongsDao {}

class _Likes extends LikesNotifier {
  _Likes() : super(_LikesDao(), _SongsDao());

  @override
  Future<void> loadLikes() async {}
}

class _Box extends Fake implements Box<dynamic> {
  _Box(this.value);
  final Map<String, Object?> value;

  @override
  dynamic get(dynamic key, {dynamic defaultValue}) => value;
}
