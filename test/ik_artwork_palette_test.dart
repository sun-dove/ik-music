import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/video_app/ik/ik_artwork_backdrop.dart';
import 'package:mconnect/video_app/ik/ik_theme.dart';
import 'package:mconnect/video_app/ui/video_theme.dart';

Future<Uint8List> _png(Color color) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder)
      .drawRect(const Rect.fromLTWH(0, 0, 48, 48), Paint()..color = color);
  final picture = recorder.endRecording();
  final image = await picture.toImage(48, 48);
  try {
    return (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer
        .asUint8List();
  } finally {
    image.dispose();
    picture.dispose();
  }
}

Future<ui.Image> _decode(Color color) async {
  final bytes = await _png(color);
  final codec = await ui.instantiateImageCodec(bytes);
  try {
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
}

Future<void> _waitForArtwork(WidgetTester tester) async {
  for (var turn = 0; turn < 40; turn++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
    if (_gradient(tester) != null) break;
  }
  await tester.pump(const Duration(milliseconds: 600));
}

List<Color>? _gradient(WidgetTester tester) {
  for (final element in find.byType(DecoratedBox).evaluate()) {
    final decoration = (element.widget as DecoratedBox).decoration;
    if (decoration is! BoxDecoration || decoration.gradient == null) continue;
    final size = tester.getSize(
      find.byElementPredicate((candidate) => identical(candidate, element)),
    );
    if (size.width >= 400 && size.height >= 800) {
      return decoration.gradient!.colors;
    }
  }
  return null;
}

Color? _solidBackground(WidgetTester tester) {
  for (final element in find.byType(DecoratedBox).evaluate()) {
    final decoration = (element.widget as DecoratedBox).decoration;
    if (decoration is! BoxDecoration || decoration.color == null) continue;
    final size = tester.getSize(
      find.byElementPredicate((candidate) => identical(candidate, element)),
    );
    if (size.width >= 400 && size.height >= 800) return decoration.color;
  }
  return null;
}

double _contrast(Color foreground, Color background) {
  final first = Color.alphaBlend(foreground, background).computeLuminance();
  final second = background.computeLuminance();
  return ((first > second ? first : second) + .05) /
      ((first < second ? first : second) + .05);
}

class _ProbeCompleter extends ImageStreamCompleter {
  void publish(ui.Image image) => setImage(ImageInfo(image: image));

  void fail() => reportError(
    exception: StateError('正式封面错误样例'),
    stack: StackTrace.current,
    context: ErrorDescription('正式受控图片流'),
    silent: true,
  );
}

class _ProbeImage extends ImageProvider<_ProbeImage> {
  _ProbeImage() {
    handle = completer.keepAlive();
  }

  final completer = _ProbeCompleter();
  late final ImageStreamCompleterHandle handle;
  var resolves = 0;

  @override
  Future<_ProbeImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  void resolveStreamForKey(
    ImageConfiguration configuration,
    ImageStream stream,
    _ProbeImage key,
    ImageErrorListener handleError,
  ) {
    resolves++;
    stream.setCompleter(completer);
  }

  void dispose() => handle.dispose();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  var active = false;
  var childInitializations = 0;

  Future<void> mount(
    WidgetTester tester, {
    required ImageProvider? cover,
    required String identity,
    bool enabled = true,
    bool dark = false,
    bool highContrast = false,
    bool reduceMotion = false,
    bool customBackground = false,
    String position = '0',
  }) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    final theme = IkTheme.from(dark ? VideoTheme.dark : VideoTheme.light);
    await tester.pumpWidget(
      MaterialApp(
        theme: customBackground
            ? theme.copyWith(
                extensions: [
                  ...theme.extensions.values,
                  const WindowsAppearanceTheme(hasBackground: true),
                ],
              )
            : theme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            highContrast: highContrast,
            disableAnimations: reduceMotion,
          ),
          child: child!,
        ),
        home: Scaffold(
          body: IkArtworkBackdrop.palette(
            cover: cover,
            identity: identity,
            enabled: enabled,
            child: Builder(
              builder: (context) {
                active = IkArtworkBackdrop.isActive(context);
                return _StateProbe(
                  onInit: () => childInitializations++,
                  child: SizedBox.expand(child: Text('位置$position')),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  setUp(() {
    active = false;
    childInitializations = 0;
  });

  tearDown(() async {
    final binding = TestWidgetsFlutterBinding.instance;
    binding.platformDispatcher.implicitView!.resetPhysicalSize();
    binding.platformDispatcher.implicitView!.resetDevicePixelRatio();
  });

  for (final dark in [false, true]) {
    testWidgets('PALETTE 真实红蓝PNG形成不同渐变且明暗文字合格 $dark', (tester) async {
      final samples = <List<Color>>[];
      for (final entry in [Colors.red, Colors.blue].indexed) {
        final bytes = await tester.runAsync(() => _png(entry.$2));
        final image = MemoryImage(bytes!);
        addTearDown(image.evict);
        await mount(
          tester,
          cover: image,
          identity: 'real-$dark-${entry.$1}',
          dark: dark,
        );
        await _waitForArtwork(tester);
        expect(active, isTrue);
        expect(_gradient(tester), isNotNull);
        final colors = _gradient(tester)!;
        expect(colors.length, greaterThanOrEqualTo(2));
        final theme = IkTheme.from(dark ? VideoTheme.dark : VideoTheme.light);
        final accent = theme.textButtonTheme.style!.foregroundColor!.resolve(
          {},
        )!;
        for (final color in colors) {
          expect(color.a, 1);
          expect(
            _contrast(theme.colorScheme.onSurface, color),
            greaterThanOrEqualTo(4.5),
          );
          expect(_contrast(accent, color), greaterThanOrEqualTo(4.5));
        }
        samples.add(colors);
        expect(tester.takeException(), isNull);
      }
      expect(samples[0], isNot(equals(samples[1])));
      expect(childInitializations, 1);
    });

    for (final entry in [Colors.white, Colors.black].indexed) {
      testWidgets('PALETTE 真实近白近黑封面不被默认过滤器丢弃 $dark/${entry.$1}', (
        tester,
      ) async {
        final bytes = await tester.runAsync(() => _png(entry.$2));
        final image = MemoryImage(bytes!);
        addTearDown(image.evict);
        await mount(
          tester,
          cover: image,
          identity: 'neutral-$dark-${entry.$1}',
          dark: dark,
        );
        await _waitForArtwork(tester);
        expect(_gradient(tester), isNotNull);
        expect(active, isTrue);
        final theme = IkTheme.from(dark ? VideoTheme.dark : VideoTheme.light);
        expect(
          _gradient(tester)!
              .map((color) => _contrast(theme.colorScheme.onSurface, color)),
          everyElement(greaterThanOrEqualTo(4.5)),
        );
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final invalid in ['null', 'transparent', 'broken']) {
    testWidgets('PALETTE $invalid失败回原child并清旧色', (tester) async {
      final redBytes = await tester.runAsync(() => _png(Colors.red));
      final red = MemoryImage(redBytes!);
      addTearDown(red.evict);
      await mount(tester, cover: red, identity: 'failure-start-$invalid');
      await _waitForArtwork(tester);
      expect(active, isTrue);
      final ImageProvider? image;
      if (invalid == 'null') {
        image = null;
      } else {
        image = MemoryImage(
          invalid == 'transparent'
              ? (await tester.runAsync(() => _png(Colors.transparent)))!
              : Uint8List.fromList([0, 1, 2, 3]),
        );
        addTearDown(image.evict);
      }
      await mount(tester, cover: image, identity: 'failure-$invalid');
      await _waitForArtwork(tester);
      expect(_gradient(tester), isNull);
      expect(active, isFalse);
      expect(find.text('位置0'), findsOneWidget);
      expect(childInitializations, 1);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('PALETTE disabled不resolve且无渐变', (tester) async {
    final cover = _ProbeImage();
    addTearDown(cover.dispose);
    await mount(
      tester,
      cover: cover,
      identity: 'disabled-probe',
      enabled: false,
    );
    expect(cover.resolves, 0);
    expect(cover.completer.hasListeners, isFalse);
    expect(_gradient(tester), isNull);
    expect(active, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('PALETTE 同封面位置更新不重复resolve或重建child', (tester) async {
    final cover = _ProbeImage();
    addTearDown(cover.dispose);
    cover.completer.publish(
      (await tester.runAsync(() => _decode(Colors.red)))!,
    );
    await mount(tester, cover: cover, identity: 'ticks-probe');
    await _waitForArtwork(tester);
    expect(active, isTrue);
    for (final position in ['1', '2', '15', '30']) {
      await mount(
        tester,
        cover: cover,
        identity: 'ticks-probe',
        position: position,
      );
      expect(find.text('位置$position'), findsOneWidget);
    }
    expect(cover.resolves, 1);
    expect(childInitializations, 1);
    expect(cover.completer.hasListeners, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('PALETTE A迟到不覆盖B且换图不保留旧请求监听', (tester) async {
    final delayed = _ProbeImage();
    final current = _ProbeImage();
    addTearDown(delayed.dispose);
    addTearDown(current.dispose);
    await mount(tester, cover: delayed, identity: 'late-a');
    expect(delayed.completer.hasListeners, isTrue);
    current.completer.publish(
      (await tester.runAsync(() => _decode(Colors.blue)))!,
    );
    await mount(tester, cover: current, identity: 'late-b');
    await _waitForArtwork(tester);
    final currentColors = _gradient(tester);
    expect(currentColors, isNotNull);
    expect(delayed.completer.hasListeners, isFalse);
    delayed.completer.publish(
      (await tester.runAsync(() => _decode(Colors.red)))!,
    );
    await _waitForArtwork(tester);
    expect(_gradient(tester), currentColors);
    expect(childInitializations, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('PALETTE 相同identity但provider改变不复用旧色', (tester) async {
    final first = _ProbeImage();
    final second = _ProbeImage();
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    first.completer.publish(
      (await tester.runAsync(() => _decode(Colors.red)))!,
    );
    second.completer.publish(
      (await tester.runAsync(() => _decode(Colors.blue)))!,
    );
    await mount(tester, cover: first, identity: 'same-key-new-provider');
    await _waitForArtwork(tester);
    final firstColors = _gradient(tester);
    expect(firstColors, isNotNull);
    await mount(tester, cover: second, identity: 'same-key-new-provider');
    await _waitForArtwork(tester);
    expect(_gradient(tester), isNotNull);
    expect(_gradient(tester), isNot(firstColors));
    expect(second.resolves, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('PALETTE 销毁拆监听且迟到图片不setState', (tester) async {
    final cover = _ProbeImage();
    addTearDown(cover.dispose);
    await mount(tester, cover: cover, identity: 'dispose-probe');
    expect(cover.completer.hasListeners, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(cover.completer.hasListeners, isFalse);
    cover.completer.publish(
      (await tester.runAsync(() => _decode(Colors.red)))!,
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('PALETTE 三秒超时回退并拆监听不接纳迟到色', (tester) async {
    final cover = _ProbeImage();
    addTearDown(cover.dispose);
    await mount(tester, cover: cover, identity: 'timeout-probe');
    expect(cover.completer.hasListeners, isTrue);
    await tester.pump(const Duration(seconds: 3, milliseconds: 1));
    expect(cover.completer.hasListeners, isFalse);
    cover.completer.publish(
      (await tester.runAsync(() => _decode(Colors.red)))!,
    );
    await _waitForArtwork(tester);
    expect(_gradient(tester), isNull);
    expect(active, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('PALETTE provider显式报错安静回退并释放监听', (tester) async {
    final cover = _ProbeImage();
    addTearDown(cover.dispose);
    await mount(tester, cover: cover, identity: 'error-probe');
    expect(cover.completer.hasListeners, isTrue);
    cover.completer.fail();
    await tester.pump();
    expect(cover.completer.hasListeners, isFalse);
    expect(_gradient(tester), isNull);
    expect(active, isFalse);
    expect(tester.takeException(), isNull);
  });

  for (final reason in ['timeout', 'dispose', 'switch']) {
    testWidgets('PALETTE 取消$reason后的迟到错误不逃逸', (tester) async {
      final cover = _ProbeImage();
      addTearDown(cover.dispose);
      await mount(tester, cover: cover, identity: 'late-error-$reason');
      expect(cover.completer.hasListeners, isTrue);
      if (reason == 'timeout') {
        await tester.pump(const Duration(seconds: 3, milliseconds: 1));
      } else if (reason == 'dispose') {
        await tester.pumpWidget(const SizedBox.shrink());
      } else {
        await mount(tester, cover: null, identity: 'late-error-next');
      }
      expect(cover.completer.hasListeners, isFalse);
      cover.completer.fail();
      await tester.pump();
      expect(_gradient(tester), isNull);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('PALETTE 明暗只改呈现不重抽色且child保持', (tester) async {
    final cover = _ProbeImage();
    addTearDown(cover.dispose);
    cover.completer.publish(
      (await tester.runAsync(() => _decode(Colors.red)))!,
    );
    await mount(tester, cover: cover, identity: 'brightness-probe');
    await _waitForArtwork(tester);
    final light = _gradient(tester);
    expect(light, isNotNull);
    await mount(tester, cover: cover, identity: 'brightness-probe', dark: true);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 450));
    expect(_gradient(tester), isNotNull);
    expect(_gradient(tester), isNot(light));
    expect(cover.resolves, 1);
    expect(childInitializations, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('PALETTE 高对比稳定surface并停止无用取色', (tester) async {
    final cover = _ProbeImage();
    addTearDown(cover.dispose);
    await mount(
      tester,
      cover: cover,
      identity: 'high-contrast-probe',
      highContrast: true,
    );
    expect(
      _solidBackground(tester),
      IkTheme.from(VideoTheme.light).colorScheme.surface,
    );
    expect(_gradient(tester), isNull);
    expect(active, isFalse);
    expect(cover.resolves, 0);
    expect(childInitializations, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('PALETTE 减少动画立即呈现真实终态', (tester) async {
    final cover = _ProbeImage();
    addTearDown(cover.dispose);
    cover.completer.publish(
      (await tester.runAsync(() => _decode(Colors.blue)))!,
    );
    await mount(
      tester,
      cover: cover,
      identity: 'reduce-motion-probe',
      reduceMotion: true,
    );
    await _waitForArtwork(tester);
    expect(_gradient(tester), isNotNull);
    final animations = tester.widgetList<AnimatedContainer>(
      find.descendant(
        of: find.byType(IkArtworkBackdrop),
        matching: find.byType(AnimatedContainer),
      ),
    );
    expect(
      animations.every((widget) => widget.duration == Duration.zero),
      isTrue,
    );
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('PALETTE 用户背景优先即使高对比也不覆盖', (tester) async {
    final cover = _ProbeImage();
    addTearDown(cover.dispose);
    await mount(
      tester,
      cover: cover,
      identity: 'custom-background-probe',
      customBackground: true,
      highContrast: true,
    );
    expect(cover.resolves, 0);
    expect(active, isFalse);
    expect(_gradient(tester), isNull);
    expect(_solidBackground(tester), isNull);
    expect(tester.takeException(), isNull);
  });

  for (final mode in ['high-contrast', 'disabled', 'custom']) {
    testWidgets('PALETTE 成功后切换$mode立即清色且恢复不重抽色', (tester) async {
      final cover = _ProbeImage();
      addTearDown(cover.dispose);
      cover.completer.publish(
        (await tester.runAsync(() => _decode(Colors.red)))!,
      );
      final identity = 'switch-$mode';
      await mount(tester, cover: cover, identity: identity);
      await _waitForArtwork(tester);
      final original = _gradient(tester);
      expect(original, isNotNull);
      expect(active, isTrue);
      await mount(
        tester,
        cover: cover,
        identity: identity,
        enabled: mode != 'disabled',
        highContrast: mode == 'high-contrast',
        customBackground: mode == 'custom',
      );
      if (mode == 'custom') {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(active, isFalse);
      expect(_gradient(tester), isNull);
      expect(
        _solidBackground(tester),
        mode == 'high-contrast'
            ? IkTheme.from(VideoTheme.light).colorScheme.surface
            : isNull,
      );
      expect(cover.completer.hasListeners, isFalse);
      expect(cover.resolves, 1);
      expect(childInitializations, 1);
      if (mode == 'custom') {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await mount(tester, cover: cover, identity: identity);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 450));
      expect(active, isTrue);
      expect(_gradient(tester), original);
      expect(cover.resolves, 1);
      expect(childInitializations, 1);
      expect(tester.takeException(), isNull);
    });
  }

  for (final mode in ['high-contrast', 'disabled', 'custom']) {
    testWidgets('PALETTE 停用$mode时换同identity封面恢复不得读旧缓存', (tester) async {
      final first = _ProbeImage();
      final second = _ProbeImage();
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      first.completer.publish(
        (await tester.runAsync(() => _decode(Colors.red)))!,
      );
      second.completer.publish(
        (await tester.runAsync(() => _decode(Colors.blue)))!,
      );
      final identity = 'disabled-same-key-$mode';
      await mount(tester, cover: first, identity: identity);
      await _waitForArtwork(tester);
      final firstColors = _gradient(tester);
      expect(firstColors, isNotNull);
      await mount(
        tester,
        cover: first,
        identity: identity,
        enabled: mode != 'disabled',
        highContrast: mode == 'high-contrast',
        customBackground: mode == 'custom',
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(active, isFalse);
      await mount(
        tester,
        cover: second,
        identity: identity,
        enabled: mode != 'disabled',
        highContrast: mode == 'high-contrast',
        customBackground: mode == 'custom',
      );
      expect(second.resolves, 0);
      expect(_gradient(tester), isNull);
      await mount(tester, cover: second, identity: identity);
      await tester.pump(const Duration(milliseconds: 200));
      await _waitForArtwork(tester);
      expect(_gradient(tester), isNotNull);
      expect(_gradient(tester), isNot(firstColors));
      expect(second.resolves, 1);
      expect(first.resolves, 1);
      expect(childInitializations, 1);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('PALETTE 已成功颜色跨挂载缓存且超过32项逐出', (tester) async {
    final covers = <_ProbeImage>[];
    addTearDown(() {
      for (final cover in covers) {
        cover.dispose();
      }
    });
    for (var index = 0; index < 33; index++) {
      final cover = _ProbeImage();
      covers.add(cover);
      cover.completer.publish(
        (await tester.runAsync(() => _decode(Colors.red)))!,
      );
      await mount(tester, cover: cover, identity: 'bounded-cache-$index');
      await _waitForArtwork(tester);
      expect(_gradient(tester), isNotNull);
      await tester.pumpWidget(const SizedBox.shrink());
    }
    await mount(tester, cover: covers.last, identity: 'bounded-cache-32');
    await _waitForArtwork(tester);
    expect(covers.last.resolves, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await mount(tester, cover: covers.first, identity: 'bounded-cache-0');
    await _waitForArtwork(tester);
    expect(covers.first.resolves, 2);
    expect(tester.takeException(), isNull);
  });
}

class _StateProbe extends StatefulWidget {
  const _StateProbe({required this.onInit, required this.child});
  final VoidCallback onInit;
  final Widget child;

  @override
  State<_StateProbe> createState() => _StateProbeState();
}

class _StateProbeState extends State<_StateProbe> {
  @override
  void initState() {
    super.initState();
    widget.onInit();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
