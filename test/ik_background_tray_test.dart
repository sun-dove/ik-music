import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/video_app/ik/ik_desktop.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('sun-dove.yueyin/ik-desktop');
  final calls = <MethodCall>[];
  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return switch (call.method) {
            'initialize' => true,
            'capabilities' => {
              'tray': true,
              'media': true,
              'windowMemory': true,
            },
            'configureBackground' => true,
            _ => null,
          };
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('TR01 新IK后台入口显式配置托盘隐藏模式', () async {
    final controller = IkDesktopController.backgroundTray(
      onCommand: (_) async {},
    );
    addTearDown(controller.dispose);
    await controller.connect();
    expect(
      calls
          .where((call) => call.method == 'configureBackground')
          .map((call) => call.arguments),
      [
        {'trayOnly': true},
      ],
    );
  });

  test('任务栏预览只向支持的宿主请求关闭到托盘，旧宿主回退', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final supported in [true, false]) {
      calls.clear();
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'initialize') return true;
        if (call.method == 'capabilities') return {'tray': true};
        if (call.method == 'configureCloseToTray' && supported) return true;
        throw MissingPluginException();
      });
      final controller = IkDesktopController.closeToTray(
        onCommand: (_) async {},
      );
      await controller.connect();
      expect(controller.backgroundTrayAvailable, supported);
      expect(calls.map((call) => call.method), [
        'initialize',
        'capabilities',
        'configureCloseToTray',
      ]);
      controller.dispose();
    }
  });

  test('TR02 原生后台模式托盘失败不隐藏且退出未被接管', () {
    final source = File('windows/runner/ik_desktop_host.cpp')
        .readAsStringSync();
    expect(source, contains('tray_only_background_ && tray_available_'));
    expect(source, contains('wparam == SIZE_MINIMIZED'));
    expect(source, contains('SW_HIDE'));
    final begin = source.indexOf('if (message == kTrayMessage)');
    final end = source.indexOf('if (message == kMediaMessage)', begin);
    expect(begin, greaterThanOrEqualTo(0));
    expect(end, greaterThan(begin));
    expect(source.substring(begin, end), contains('ShowTrayMenu()'));
    final policy = File('windows/runner/windows_desktop_policy.h')
        .readAsStringSync();
    expect(
      policy,
      contains('if (minimize_ && !force_exit_ && !ending_session_)'),
    );
    expect(policy, contains('DestroyWindow(window)'));
  });

  test('TR04 旧controller不调用新配置且老runner安全回退', () async {
    final legacy = IkDesktopController(onCommand: (_) async {});
    await legacy.connect();
    expect(calls.any((call) => call.method == 'configureBackground'), isFalse);
    legacy.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          return switch (call.method) {
            'initialize' => true,
            'capabilities' => {
              'tray': true,
              'media': true,
              'windowMemory': true,
            },
            _ => throw MissingPluginException(),
          };
        });
    final next = IkDesktopController.backgroundTray(onCommand: (_) async {});
    addTearDown(next.dispose);
    await next.connect();
    expect(next.available, isTrue);
    expect(next.backgroundTrayAvailable, isFalse);
  });

  test('TR05 原生命令事件只分发不重新初始化窗口', () async {
    final commands = <String>[];
    final controller = IkDesktopController.backgroundTray(
      onCommand: (command) async {
        commands.add(command);
      },
    );
    addTearDown(controller.dispose);
    await controller.connect();
    final count = calls.length;
    for (final command in ['previous', 'toggle', 'next']) {
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            channel.name,
            const StandardMethodCodec().encodeMethodCall(
              MethodCall('command', command),
            ),
            (_) {},
          );
    }
    expect(commands, ['previous', 'toggle', 'next']);
    expect(calls, hasLength(count));
  });

  test('TR03 新右键菜单不使用主窗口唤前台', () {
    final source = File('windows/runner/ik_desktop_host.cpp')
        .readAsStringSync();
    final begin = source.indexOf('void IkDesktopHost::ShowTrayMenu()');
    final end = source.indexOf('void IkDesktopHost::DispatchCommand', begin);
    final body = source.substring(begin, end);
    expect(body, contains('tray_menu_owner_'));
    expect(body, contains('SetForegroundWindow(menu_owner)'));
    expect(body, isNot(contains('ShowWindowNow()')));
    expect(body, contains('Command::kToggle'));
    expect(body, contains('Command::kPrevious'));
    expect(body, contains('Command::kNext'));
  });

  test('TR06 托盘更新失效时隐藏主窗必须恢复可见源码契约', () {
    final source = File('windows/runner/ik_desktop_host.cpp')
        .readAsStringSync();
    final begin = source.indexOf('void IkDesktopHost::UpdateTrayIcon()');
    final end = source.indexOf('void IkDesktopHost::ShowTrayMenu()', begin);
    expect(begin, greaterThanOrEqualTo(0));
    expect(end, greaterThan(begin));
    final body = source.substring(begin, end);
    expect(body, contains('NIM_MODIFY'));
    expect(body, contains('tray_available_ = false'));
    expect(body, contains('tray_only_background_'));
    expect(body, contains('!IsWindowVisible(window_)'));
    expect(body, contains('ShowWindowNow()'));
  });

  test('TR07 关闭后台模式时恢复已隐藏窗口源码契约', () {
    final source = File('windows/runner/ik_desktop_host.cpp')
        .readAsStringSync();
    final begin = source.indexOf('bool IkDesktopHost::ConfigureBackground(');
    final end = source.indexOf('RECT IkDesktopHost::ClampBounds', begin);
    expect(begin, greaterThanOrEqualTo(0));
    expect(end, greaterThan(begin));
    final body = source.substring(begin, end);
    expect(body, contains('!tray_only'));
    expect(body, contains('!IsWindowVisible(window_)'));
    expect(body, contains('ShowWindowNow()'));
  });
}
