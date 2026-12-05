import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/l10n/ik_runtime_strings.dart';
import 'package:mconnect/l10n/ik_workspace_strings.dart';
import 'package:mconnect/l10n/windows_music_strings.dart';
import 'package:mconnect/video_app/ik/ik_desktop.dart';
import 'package:mconnect/video_app/ik/ik_settings_workspace.dart';
import 'package:mconnect/video_app/ik/ik_workspace_theme.dart';
import 'package:mconnect/video_app/video_preferences.dart';
import 'package:mconnect/video_app/windows/windows_appearance.dart';
import 'package:mconnect/video_app/windows/windows_music_preferences.dart';
import 'package:mconnect/video_app/windows/windows_window_controller.dart';

void _step(String name) => debugPrintSynchronously('IK_TRAY_STATUS_STEP $name');

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() completed,
  String name,
) async {
  _step('$name:start');
  for (var attempt = 0; attempt < 20 && !completed(); attempt++) {
    await tester.pump();
  }
  expect(completed(), isTrue, reason: '异步夹具步骤未完成：$name');
  _step('$name:complete');
}

Future<void> _completeOperation(
  WidgetTester tester,
  Future<void> operation,
  String name,
) async {
  var completed = false;
  Object? failure;
  StackTrace? failureStack;
  unawaited(
    operation.then<void>(
      (_) => completed = true,
      onError: (Object error, StackTrace stack) {
        failure = error;
        failureStack = stack;
        completed = true;
      },
    ),
  );
  await _pumpUntil(tester, () => completed, name);
  if (failure != null) Error.throwWithStackTrace(failure!, failureStack!);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  _step('suite-main');
  const channel = MethodChannel('sun-dove.yueyin/ik-desktop');
  final status = find.byKey(const ValueKey('ik-background-tray-status'));
  final calls = <MethodCall>[];
  late _MemoryBox box;

  setUp(() {
    _step('setup');
    box = _MemoryBox();
    calls.clear();
    PlatformUtils.setDebugOverride(AppPlatform.windows);
  });
  tearDown(() {
    _step('teardown');
    PlatformUtils.setDebugOverride(null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  void native({
    Future<bool> Function()? configure,
    bool Function()? trayAvailable,
  }) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          _step('native:${call.method}');
          calls.add(call);
          return switch (call.method) {
            'initialize' => true,
            'capabilities' => {
              'tray': trayAvailable?.call() ?? true,
              'media': true,
              'windowMemory': true,
            },
            'configureBackground' ||
            'configureCloseToTray' => configure == null ? true : configure(),
            _ => null,
          };
        });
  }

  Future<
    ({
      WindowsAppearance appearance,
      _StatusWindow window,
      Future<void> Function() close,
    })
  >
  mount(WidgetTester tester, IkDesktopController? controller) async {
    _step('mount:start');
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    final preferences = VideoPreferences(box);
    final unified = WindowsMusicPreferences(preferences)..load();
    final window = _StatusWindow();
    final appearance = WindowsAppearance(
      preferences: unified,
      directory: _NoIoDirectory(),
      window: window,
    );
    _step('appearance-initialize:start');
    await tester.runAsync(appearance.initialize);
    _step('appearance-initialize:complete');
    final container = ProviderContainer(
      overrides: [ikDesktopProvider.overrideWithValue(controller)],
    );
    var closed = false;
    Future<void> close() async {
      if (closed) return;
      closed = true;
      _step('unmount:start');
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      appearance.dispose();
      unified.dispose();
      controller?.dispose();
      await tester.pump();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      _step('unmount:complete');
    }

    addTearDown(close);
    _step('mount:pump-widget');
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: IkWorkspaceTheme.from(ThemeData()),
          home: Scaffold(
            body: IkSettingsWorkspace(
              preferences: preferences,
              unified: unified,
              appearance: appearance,
              initialSection: 'appearance',
              alignToDesign: true,
              fixedNavigation: true,
              onThemeChanged: () {},
              onAccount: (_) {},
              onSync: (_) {},
              onSources: () {},
              onDirectory: () {},
              onDownloads: () {},
              onCache: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    _step('mount:complete');
    return (appearance: appearance, window: window, close: close);
  }

  Future<void> expectStatus(WidgetTester tester, String message) async {
    _step('expect-status:start:$message');
    expect(status, findsOneWidget);
    await tester.ensureVisible(status);
    await tester.pump();
    expect(tester.widget<Text>(status).data, message);
    final viewport = tester.getRect(find.byType(Scaffold).first);
    expect(viewport.contains(tester.getCenter(status)), isTrue);
    for (final other in [
      IkRuntimeStrings.backgroundTrayConnecting,
      IkRuntimeStrings.backgroundTrayReady,
      IkRuntimeStrings.backgroundTrayUnavailable,
      IkRuntimeStrings.closeToTrayReady,
    ]) {
      if (other != message) expect(find.text(other), findsNothing);
    }
    _step('expect-status:complete');
  }

  void expectLegacyChoice(_StatusWindow window) {
    for (final label in [
      WindowsMusicStrings.minimize,
      WindowsMusicStrings.exit,
    ]) {
      final choice = find.widgetWithText(ChoiceChip, label);
      expect(choice, findsOneWidget);
      expect(
        (choice.evaluate().single.widget as ChoiceChip).onSelected,
        isNotNull,
      );
    }
    expect(find.text(IkWorkspaceStrings.closeHint), findsOneWidget);
    expect(window.closeActions, [WindowsCloseAction.minimize]);
  }

  for (final allowed in [false, true]) {
    testWidgets('TR-UX 真实连接中到后台能力$allowed只显示对应状态', (tester) async {
      final requested = Completer<void>();
      final reply = Completer<bool>();
      native(
        configure: () {
          requested.complete();
          return reply.future;
        },
      );
      final controller = IkDesktopController.backgroundTray(
        onCommand: (_) async {},
      );
      final app = await mount(tester, controller);
      final saved = box.toMap();
      final connecting = controller.connect();
      addTearDown(() async {
        if (!reply.isCompleted) reply.complete(false);
        await _completeOperation(tester, connecting, 'pending-connect-cleanup');
      });
      await _pumpUntil(
        tester,
        () => requested.isCompleted,
        'configure-requested',
      );
      expect(requested.isCompleted, isTrue);
      expect(controller.connecting, isTrue);
      await expectStatus(tester, IkRuntimeStrings.backgroundTrayConnecting);
      reply.complete(allowed);
      await _completeOperation(tester, connecting, 'configure-replied');
      await tester.pump();
      expect(controller.available, isTrue);
      expect(controller.backgroundTrayAvailable, allowed);
      await expectStatus(
        tester,
        allowed
            ? IkRuntimeStrings.backgroundTrayReady
            : IkRuntimeStrings.backgroundTrayUnavailable,
      );
      expectLegacyChoice(app.window);
      expect(box.toMap(), saved);
      expect(
        calls
            .where((call) => call.method == 'configureBackground')
            .map((call) => call.arguments),
        [
          {'trayOnly': true},
        ],
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('任务栏预览在外观设置中指明最小化和关闭的恢复入口', (tester) async {
    native();
    final controller = IkDesktopController.closeToTray(onCommand: (_) async {});
    final app = await mount(tester, controller);
    await _completeOperation(
      tester,
      controller.connect(),
      'close-only-connect',
    );
    await tester.pump();
    await expectStatus(tester, IkRuntimeStrings.closeToTrayReady);
    expectLegacyChoice(app.window);
    expect(calls.last.method, 'configureCloseToTray');
  });

  testWidgets('TR-UX 老runner缺少后台方法时显示任务栏回退而不虚报就绪', (tester) async {
    native(configure: () async => throw MissingPluginException());
    final controller = IkDesktopController.backgroundTray(
      onCommand: (_) async {},
    );
    final app = await mount(tester, controller);
    await _completeOperation(
      tester,
      controller.connect(),
      'old-runner-connect',
    );
    await tester.pump();
    expect(controller.available, isTrue);
    expect(controller.backgroundTrayAvailable, isFalse);
    await expectStatus(tester, IkRuntimeStrings.backgroundTrayUnavailable);
    expectLegacyChoice(app.window);
    expect(tester.takeException(), isNull);
  });

  testWidgets('TR-UX 托盘更新失效后从就绪切换回退状态', (tester) async {
    var available = true;
    native(trayAvailable: () => available);
    final controller = IkDesktopController.backgroundTray(
      onCommand: (_) async {},
    );
    final app = await mount(tester, controller);
    await _completeOperation(tester, controller.connect(), 'ready-connect');
    await tester.pump();
    await expectStatus(tester, IkRuntimeStrings.backgroundTrayReady);
    final saved = box.toMap();
    available = false;
    await _completeOperation(
      tester,
      controller.update(const PlayerState(isPlaying: true)),
      'tray-loss-update',
    );
    await tester.pump();
    expect(controller.available, isTrue);
    expect(controller.tray, isFalse);
    await expectStatus(tester, IkRuntimeStrings.backgroundTrayUnavailable);
    expect(controller.backgroundTrayAvailable, isFalse);
    expectLegacyChoice(app.window);
    expect(box.toMap(), saved);
    expect(tester.takeException(), isNull);
  });

  testWidgets('TR-UX 旧controller不请求后台模式也不出现新状态文案', (tester) async {
    native();
    final controller = IkDesktopController(onCommand: (_) async {});
    final app = await mount(tester, controller);
    await _completeOperation(tester, controller.connect(), 'legacy-connect');
    await tester.pump();
    expect(controller.complete, isTrue);
    expect(controller.backgroundTrayRequested, isFalse);
    expect(calls.any((call) => call.method == 'configureBackground'), isFalse);
    expect(status, findsNothing);
    await tester.ensureVisible(find.text(WindowsMusicStrings.closeWindow));
    await tester.pump();
    expectLegacyChoice(app.window);
    expect(tester.takeException(), isNull);
  });

  testWidgets('TR-UX 未装配桌面controller保持既有关闭选择且无新状态', (tester) async {
    native();
    final app = await mount(tester, null);
    expect(status, findsNothing);
    expect(calls, isEmpty);
    await tester.ensureVisible(find.text(WindowsMusicStrings.closeWindow));
    await tester.pump();
    expectLegacyChoice(app.window);
    expect(tester.takeException(), isNull);
  });
}

class _StatusWindow extends WindowsWindowController {
  final closeActions = <WindowsCloseAction>[];

  @override
  Future<void> setCloseAction(WindowsCloseAction action) {
    _step('appearance-close-action');
    closeActions.add(action);
    return SynchronousFuture<void>(null);
  }

  @override
  Future<List<String>> listFonts() => SynchronousFuture(['Microsoft YaHei UI']);
}

class _MemoryBox extends Fake implements Box {
  final _values = <dynamic, dynamic>{};

  @override
  dynamic get(dynamic key, {dynamic defaultValue}) =>
      _values[key] ?? defaultValue;

  @override
  bool containsKey(dynamic key) => _values.containsKey(key);

  @override
  Map<dynamic, dynamic> toMap() => Map<dynamic, dynamic>.of(_values);

  @override
  Future<void> put(dynamic key, dynamic value) {
    _values[key] = value;
    return SynchronousFuture<void>(null);
  }

  @override
  Future<void> putAll(Map<dynamic, dynamic> entries) {
    _values.addAll(entries);
    return SynchronousFuture<void>(null);
  }
}

class _NoIoDirectory extends Fake implements Directory {}
