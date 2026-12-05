import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:mconnect/core/database/app_database.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/floating_lyrics/presentation/providers/floating_lyrics_provider.dart';
import 'package:mconnect/features/library/presentation/providers/likes_provider.dart';
import 'package:mconnect/features/player/data/playback_keep_alive_service.dart';
import 'package:mconnect/features/player/data/playback_notification_service.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/ik/ik_lyrics_action.dart';
import 'package:mconnect/video_app/ik/ik_playback_bar.dart';
import 'package:mconnect/video_app/ik/ik_theme.dart';
import 'package:mconnect/video_app/ui/video_theme.dart';

import 'support/content_page_fakes.dart';

const _track = Song(
  id: 'seek-preview-current',
  platform: PlatformType.qq,
  name: '进度悬停正式验收曲目',
  artists: [],
);

IkPlaybackBar _previewBar() =>
    IkPlaybackBar.seekPreview(onOpen: () {}, onAudio: () {});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.mconnect.mconnect/floating_lyrics');
  late Directory scratch;
  late AppDatabase database;
  final preview = find.byKey(const ValueKey('ik-bar-seek-preview'));

  setUpAll(() async {
    scratch = await Directory.systemTemp.createTemp('ik-seek-preview-');
    Hive.init(scratch.path);
    await Hive.openBox('settings');
    database = AppDatabase.forTesting(NativeDatabase.memory());
    await database.customSelect('SELECT 1').get();
  });

  setUp(() {
    PlatformUtils.setDebugOverride(AppPlatform.windows);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => true);
  });

  tearDown(() {
    PlatformUtils.setDebugOverride(null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  tearDownAll(() async {
    await database.close();
    await Hive.close();
    final target = scratch.absolute.path;
    if (!target.startsWith(
          '${Directory.systemTemp.absolute.path}${Platform.pathSeparator}',
        ) ||
        !scratch.uri.pathSegments
            .where((part) => part.isNotEmpty)
            .last
            .startsWith('ik-seek-preview-')) {
      throw StateError('拒绝删除非进度悬停门创建的临时目录');
    }
    if (await scratch.exists()) await scratch.delete(recursive: true);
  });

  Future<
    ({
      ProviderContainer container,
      _PreviewPlayer player,
      _TrackGeometry geometry,
      Future<void> Function() close,
    })
  >
  mount(
    WidgetTester tester, {
    double width = 1200,
    double scale = 1,
    TextDirection direction = TextDirection.ltr,
    EdgeInsets? sliderPadding,
    IkPlaybackBar? bar,
    bool nestedOverlay = false,
  }) async {
    tester.view.physicalSize = Size(width, 640);
    tester.view.devicePixelRatio = 1;
    final player = _PreviewPlayer();
    final likes = LikesNotifier(database.likesDao, database.songsDao);
    await tester.runAsync(likes.loadAllLikes);
    final container = ProviderContainer(
      overrides: [
        playerProvider.overrideWith((ref) => player),
        likesProvider.overrideWith((ref) => likes),
        floatingLyricsProvider.overrideWith(
          (ref) => IkStrictFloatingLyricsNotifier(save: (_) async {}),
        ),
      ],
    );
    final geometry = _TrackGeometry();
    final playback = Align(
      alignment: Alignment.bottomCenter,
      child: bar ?? _previewBar(),
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: IkTheme.from(VideoTheme.light).copyWith(
            sliderTheme: SliderThemeData(
              trackShape: geometry,
              padding: sliderPadding,
            ),
          ),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: Directionality(textDirection: direction, child: child!),
          ),
          home: Scaffold(
            body: nestedOverlay
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(71, 23, 49, 37),
                    child: Overlay(
                      initialEntries: [OverlayEntry(builder: (_) => playback)],
                    ),
                  )
                : playback,
          ),
        ),
      ),
    );
    await tester.pump();
    var closed = false;
    Future<void> close() async {
      if (closed) return;
      closed = true;
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await tester.pump();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    }

    addTearDown(close);
    return (
      container: container,
      player: player,
      geometry: geometry,
      close: close,
    );
  }

  String? previewText(WidgetTester tester) {
    if (preview.evaluate().isEmpty) return null;
    return tester
        .widget<Text>(find.descendant(of: preview, matching: find.byType(Text)))
        .data;
  }

  void expectPreviewInside(WidgetTester tester, double width) {
    expect(preview, findsOneWidget);
    final bounds = tester.getRect(preview);
    expect(bounds.left, greaterThanOrEqualTo(0));
    expect(bounds.right, lessThanOrEqualTo(width));
    expect(bounds.top, greaterThanOrEqualTo(0));
    expect(bounds.bottom, lessThanOrEqualTo(640));
    expect(preview.hitTestable(), findsNothing);
  }

  int semanticsCount(WidgetTester tester) {
    var count = 0;
    void collect(SemanticsNode node) {
      count++;
      node.visitChildren((child) {
        collect(child);
        return true;
      });
    }

    collect(
      tester
          .binding
          .renderViews
          .single
          .owner!
          .semanticsOwner!
          .rootSemanticsNode!,
    );
    return count;
  }

  for (final width in [800.0, 1024.0, 1920.0]) {
    for (final scale in [1.0, 2.0]) {
      for (final direction in TextDirection.values) {
        testWidgets('H01 真实轨道悬停四点仅预览 $width/$scale/${direction.name}', (
          tester,
        ) async {
          final app = await mount(
            tester,
            width: width,
            scale: scale,
            direction: direction,
          );
          final handle = tester.ensureSemantics();
          try {
            await tester.pump();
            final beforeCount = semanticsCount(tester);
            final before = app.container.read(playerProvider);
            final seek = find.byKey(const ValueKey('ik-bar-seek'));
            final originalBounds = tester.getRect(seek);
            final mouse = await tester.createGesture(
              kind: PointerDeviceKind.mouse,
            );
            await mouse.addPointer(location: const Offset(1, 1));
            addTearDown(mouse.removePointer);
            final shown = <String?>[];
            for (final fraction in [0.0, .25, .5, 1.0]) {
              await mouse.moveTo(app.geometry.point(fraction, direction));
              await tester.pump();
              shown.add(previewText(tester));
              if (preview.evaluate().isNotEmpty) {
                expectPreviewInside(tester, width);
              }
              expect(semanticsCount(tester), beforeCount);
              expect(tester.getRect(seek), originalBounds);
              expect(app.player.seeks, isEmpty);
              expect(app.container.read(playerProvider), same(before));
            }
            expect(shown, ['0:00', '1:00', '2:00', '4:00']);
            await mouse.moveTo(const Offset(1, 1));
            await tester.pump();
            expect(preview, findsNothing);
            expect(tester.takeException(), isNull);
          } finally {
            handle.dispose();
          }
        });
      }
    }
  }

  for (final direction in TextDirection.values) {
    testWidgets('H01 显式padding按实际轨道而非整控件映射 ${direction.name}', (tester) async {
      final app = await mount(
        tester,
        direction: direction,
        sliderPadding: const EdgeInsets.fromLTRB(28, 16, 44, 16),
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(1, 1));
      addTearDown(mouse.removePointer);
      final shown = <String?>[];
      for (final fraction in [0.0, .25, .5, 1.0]) {
        await mouse.moveTo(app.geometry.point(fraction, direction));
        await tester.pump();
        shown.add(previewText(tester));
      }
      expect(shown, ['0:00', '1:00', '2:00', '4:00']);
      expect(app.player.seeks, isEmpty);
      expectPreviewInside(tester, 1200);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('H02 拖动迟回写仍显示本地目标且保持原seek调用序列', (tester) async {
    final baseline = <Duration>[];
    final shown = <String?>[];
    for (final original in [true, false]) {
      final app = await mount(
        tester,
        bar: original
            ? IkPlaybackBar.adaptiveAuxiliary(onOpen: () {}, onAudio: () {})
            : null,
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(1, 1));
      await mouse.moveTo(app.geometry.point(.25, TextDirection.ltr));
      await mouse.down(app.geometry.point(.25, TextDirection.ltr));
      await tester.pump(const Duration(milliseconds: 150));
      if (!original) shown.add(previewText(tester));
      for (final fraction in [.5, .75]) {
        await mouse.moveTo(app.geometry.point(fraction, TextDirection.ltr));
        await tester.pump();
        if (!original) shown.add(previewText(tester));
      }
      await mouse.up();
      await tester.pump();
      expect(app.container.read(playerProvider).position.inSeconds, 17);
      expect(app.player.seeks.length, greaterThanOrEqualTo(3));
      if (original) {
        baseline.addAll(app.player.seeks);
      } else {
        expect(app.player.seeks, baseline);
        expect(shown, ['1:00', '2:00', '3:00']);
      }
      await mouse.removePointer();
      await app.close();
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('H02 禁用与切歌清除悬停且不产生seek', (tester) async {
    final app = await mount(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(1, 1));
    addTearDown(mouse.removePointer);
    for (final state in [
      const PlayerState(),
      const PlayerState(currentSong: _track),
      const PlayerState(
        currentSong: _track,
        duration: Duration(minutes: 4),
        isTransitioning: true,
      ),
      const PlayerState(
        currentSong: Song(
          id: 'seek-preview-next',
          platform: PlatformType.qq,
          name: '下一曲',
          artists: [],
        ),
        duration: Duration(minutes: 2),
      ),
    ]) {
      app.player.publish(_PreviewPlayer.initial);
      await tester.pump();
      await mouse.moveTo(const Offset(1, 1));
      await mouse.moveTo(app.geometry.point(.5, TextDirection.ltr));
      await tester.pump();
      expect(previewText(tester), '2:00');
      app.player.publish(state);
      await tester.pump();
      expect(preview, findsNothing);
      expect(app.player.seeks, isEmpty);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('H02 同会话缩放重新计算轨道且销毁不残留预览', (tester) async {
    final app = await mount(tester, width: 1920);
    final before = app.container.read(playerProvider);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(1, 1));
    addTearDown(mouse.removePointer);
    for (final width in [1920.0, 1024.0, 800.0, 1920.0]) {
      tester.view.physicalSize = Size(width, 640);
      await tester.pump();
      await mouse.moveTo(const Offset(1, 1));
      await mouse.moveTo(app.geometry.point(.75, TextDirection.ltr));
      await tester.pump();
      expect(previewText(tester), '3:00');
      expectPreviewInside(tester, width);
      expect(app.container.read(playerProvider), same(before));
      expect(app.player.seeks, isEmpty);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(preview, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('H01 轨道两端外留白悬停不显示假时间', (tester) async {
    final app = await mount(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(1, 1));
    addTearDown(mouse.removePointer);
    await mouse.moveTo(app.geometry.point(.5, TextDirection.ltr));
    await tester.pump();
    expect(previewText(tester), '2:00');
    for (final side in [0.0, 1.0]) {
      final point =
          app.geometry.point(side, TextDirection.ltr) +
          Offset(side == 0 ? -4 : 4, 0);
      final sliderBounds = tester.getRect(
        find.byKey(const ValueKey('ik-bar-seek')),
      );
      expect(sliderBounds.contains(point), isTrue);
      await mouse.moveTo(point);
      await tester.pump();
      expect(preview, findsNothing);
    }
    expect(app.player.seeks, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('H02 鼠标不移动的窗口缩放仍按新轨道更新时间', (tester) async {
    final app = await mount(tester, width: 1920);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    final pointer = app.geometry.point(.5, TextDirection.ltr);
    await mouse.addPointer(location: const Offset(1, 1));
    addTearDown(mouse.removePointer);
    await mouse.moveTo(pointer);
    await tester.pump();
    expect(previewText(tester), '2:00');
    final bounds = tester.getRect(preview);
    tester.view.physicalSize = const Size(1880, 640);
    await tester.pump();
    await tester.pump();
    final start = app.geometry.point(0, TextDirection.ltr);
    final end = app.geometry.point(1, TextDirection.ltr);
    final fraction = (pointer.dx - start.dx) / (end.dx - start.dx);
    final expected = Duration(milliseconds: (240000 * fraction).round());
    expect(
      previewText(tester),
      '${expected.inMinutes}:${(expected.inSeconds % 60).toString().padLeft(2, '0')}',
    );
    expect(tester.getRect(preview).center.dx, closeTo(bounds.center.dx, 1));
    expect(app.player.seeks, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('H03 内嵌Overlay偏移后气泡跟随真实窗口坐标', (tester) async {
    final app = await mount(tester, nestedOverlay: true);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(1, 1));
    addTearDown(mouse.removePointer);
    final pointer = app.geometry.point(.5, TextDirection.ltr);
    await mouse.moveTo(pointer);
    await tester.pump();
    expect(previewText(tester), '2:00');
    expectPreviewInside(tester, 1200);
    final bounds = tester.getRect(preview);
    expect(bounds.center.dx, closeTo(pointer.dx, 1));
    expect(bounds.bottom, lessThan(pointer.dy));
    expect(app.player.seeks, isEmpty);
    expect(tester.takeException(), isNull);
  });

  for (final original in [
    (name: 'default', bar: IkPlaybackBar(onOpen: () {}, onAudio: () {})),
    (
      name: 'aligned',
      bar: IkPlaybackBar.aligned(onOpen: () {}, onAudio: () {}),
    ),
    (
      name: 'anchoredSong',
      bar: IkPlaybackBar.anchoredSong(onOpen: () {}, onAudio: () {}),
    ),
    (
      name: 'adaptiveAuxiliary',
      bar: IkPlaybackBar.adaptiveAuxiliary(onOpen: () {}, onAudio: () {}),
    ),
  ]) {
    testWidgets('H03 旧构造${original.name}不启用悬停预览', (tester) async {
      final app = await mount(tester, bar: original.bar);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(1, 1));
      addTearDown(mouse.removePointer);
      await mouse.moveTo(app.geometry.point(.5, TextDirection.ltr));
      await tester.pump();
      expect(preview, findsNothing);
      expect(app.player.seeks, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }
}

class _TrackGeometry extends RoundedRectSliderTrackShape {
  Rect? _global;

  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) {
    final rectangle = super.getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    if (sliderTheme.overlayShape is RoundSliderOverlayShape &&
        (sliderTheme.overlayShape as RoundSliderOverlayShape).overlayRadius ==
            10) {
      final origin = parentBox.localToGlobal(Offset.zero) - offset;
      _global = rectangle.shift(origin);
    }
    return rectangle;
  }

  Offset point(double fraction, TextDirection direction) {
    final rectangle = _global!;
    final visual = direction == TextDirection.rtl ? 1 - fraction : fraction;
    return Offset(
      rectangle.left + rectangle.width * visual,
      rectangle.center.dy,
    );
  }
}

class _PreviewPlayer extends PlayerNotifier {
  _PreviewPlayer()
    : super(
        audioController: IdleAudioController(),
        audioControllerFactory: IdleAudioController.new,
        keepAliveController: const NoopPlaybackKeepAliveController(),
        notificationController: const NoopPlaybackNotificationController(),
        stuckWatchdogInterval: Duration.zero,
        playbackHealthCheckInterval: Duration.zero,
        playbackMemorySaveInterval: Duration.zero,
      ) {
    state = initial;
  }

  static const initial = PlayerState(
    currentSong: _track,
    duration: Duration(minutes: 4),
    position: Duration(seconds: 17),
  );

  final seeks = <Duration>[];
  void publish(PlayerState value) => state = value;

  @override
  Future<void> seek(Duration position) async => seeks.add(position);
}
