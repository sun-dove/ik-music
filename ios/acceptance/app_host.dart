import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher, PointerDeviceKind;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'package:mconnect/main_ios.dart' as production;
import 'package:mconnect/video_app/ik/ik_discovery_catalog_page.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_playback.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_shell.dart';
import 'package:mconnect/video_app/video_app.dart';

// 正式启动门：运行真实入口和原生插件，通过屏幕上的导航完成发现→搜索→发现。
// 不要求联网推荐加载成功，不把空队列下隐藏的小播放器当成缺陷。
var _reported = false;
var _step = 'startup';
var _pointer = 0;
Timer? _deadline;

void main() {
  runZonedGuarded(() {
    final binding = WidgetsFlutterBinding.ensureInitialized();
    FlutterError.onError = (details) {
      _finish('flutter_error');
      FlutterError.presentError(details);
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      _uncaught(error, stack);
      return true;
    };
    _deadline = Timer(const Duration(seconds: 60), () => _finish('timeout'));
    unawaited(_run(binding));
  }, _uncaught);
}

void _uncaught(Object error, StackTrace stack) {
  _finish('unhandled_error');
  FlutterError.presentError(
    FlutterErrorDetails(exception: error, stack: stack),
  );
}

void _finish([String? reason]) {
  if (_reported) return;
  _reported = true;
  _deadline?.cancel();
  // ignore: avoid_print
  print(
    reason == null
        ? 'LUKMUSIC_IOS_APP_GATE=PASS'
        : 'LUKMUSIC_IOS_APP_GATE=FAIL:$_step/$reason',
  );
}

Future<void> _run(WidgetsBinding binding) async {
  if (!Platform.isIOS || !kDebugMode) {
    _finish('ios_debug_required');
    return;
  }
  await production.main();
  final home = await _waitFor(binding, 'home', _homeReady);
  if (home == null) return;

  _step = 'open_search';
  await _tap(binding, home.keyed('ik-mobile-nav-1')!);
  final search = await _waitFor(binding, 'search', (screen) {
    final field = screen.keyed('ik-mobile-search-field')?.widget;
    return _shellReady(screen, 1) &&
        field is TextField &&
        field.enabled != false &&
        !field.readOnly &&
        field.onSubmitted != null;
  });
  if (search == null) return;

  _step = 'return_home';
  await _tap(binding, search.keyed('ik-mobile-nav-0')!);
  if (await _waitFor(binding, 'returned_home', _homeReady) == null) return;
  // 留出异步初始化及导航回调的观察窗口，不能只看到首帧就放行。
  await Future<void>.delayed(const Duration(seconds: 1));
  if (await _waitFor(binding, 'settled_home', _homeReady) == null) return;
  _finish();
}

bool _homeReady(_Screen screen) =>
    _shellReady(screen, 0) &&
    screen.keyed('ik-mobile-discovery')?.widget is IkDiscoveryCatalogPage;

bool _shellReady(_Screen screen, int index) {
  final app = screen.widget<VideoMusicApp>();
  final shell = screen.widget<IkMobileShell>();
  final settings = screen.keyed('ik-mobile-settings')?.widget;
  if (app?.mobileExperience != true ||
      shell == null ||
      shell.index != index ||
      shell.showRouteBody ||
      screen.widget<IkMobileMiniPlayer>() == null ||
      settings is! IconButton ||
      settings.onPressed == null) {
    return false;
  }
  for (var destination = 0; destination < 3; destination++) {
    final element = screen.keyed('ik-mobile-nav-$destination');
    final button = element?.widget;
    if (element == null ||
        button is! InkWell ||
        button.onTap == null ||
        _tapPoint(element) == null) {
      return false;
    }
  }
  return true;
}

Future<_Screen?> _waitFor(
  WidgetsBinding binding,
  String step,
  bool Function(_Screen) ready,
) async {
  _step = step;
  while (!_reported) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await binding.endOfFrame;
    if (_reported) return null;
    final screen = _Screen.capture(binding.rootElement);
    if (screen.failed) {
      _finish('startup_failure_screen');
      return null;
    }
    if (ready(screen)) return screen;
  }
  return null;
}

Offset? _tapPoint(Element element) {
  final render = element.findRenderObject();
  if (render is! RenderBox ||
      !render.attached ||
      !render.hasSize ||
      render.size.isEmpty) {
    return null;
  }
  final point = render.localToGlobal(render.size.center(Offset.zero));
  final view = View.of(element);
  final viewport = Offset.zero & (view.physicalSize / view.devicePixelRatio);
  return viewport.contains(point) ? point : null;
}

Future<void> _tap(WidgetsBinding binding, Element element) async {
  final point = _tapPoint(element);
  if (point == null) {
    _finish('navigation_not_visible');
    return;
  }
  final pointer = ++_pointer;
  final viewId = View.of(element).viewId;
  binding.handlePointerEvent(
    PointerDownEvent(
      viewId: viewId,
      pointer: pointer,
      kind: PointerDeviceKind.touch,
      position: point,
      buttons: kPrimaryButton,
    ),
  );
  await Future<void>.delayed(const Duration(milliseconds: 50));
  binding.handlePointerEvent(
    PointerUpEvent(
      viewId: viewId,
      pointer: pointer,
      kind: PointerDeviceKind.touch,
      position: point,
    ),
  );
}

class _Screen {
  _Screen.capture(Element? root) {
    void visit(Element element) {
      elements.add(element);
      final value = element.widget;
      if (value is ErrorWidget ||
          (value is Text && (value.data ?? '').startsWith('LukMusic 启动失败'))) {
        failed = true;
      }
      // IndexedStack 与 Offstage 的隐藏页不能充当当前已显示的页面。
      element.debugVisitOnstageChildren(visit);
    }

    if (root != null) visit(root);
  }

  final elements = <Element>[];
  var failed = false;

  Element? keyed(String key) {
    for (final element in elements) {
      if (element.widget.key == ValueKey(key)) return element;
    }
    return null;
  }

  T? widget<T extends Widget>() {
    for (final element in elements) {
      final value = element.widget;
      if (value is T) return value;
    }
    return null;
  }
}
