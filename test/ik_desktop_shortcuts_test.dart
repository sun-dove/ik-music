import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/l10n/video_strings.dart';
import 'package:mconnect/lyrics/models/lyrics_line.dart';
import 'package:mconnect/models/artist.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/ik/ik_shell.dart';
import 'package:mconnect/video_app/ik/ik_workspace.dart';
import 'package:mconnect/video_app/ui/source_manager_page.dart';
import 'package:mconnect/video_app/windows/windows_player_page.dart';

import 'support/ik_desktop_app_fixture.dart';

const _song = Song(
  id: 'desktop-shortcut-track',
  platform: PlatformType.qq,
  name: '桌面快捷键真实入口歌曲',
  artists: [Artist(id: 'desktop-shortcut-artist', name: '快捷键验收作者')],
  duration: Duration(minutes: 4),
);
const _keys = [
  LogicalKeyboardKey.space,
  LogicalKeyboardKey.arrowRight,
  LogicalKeyboardKey.arrowLeft,
  LogicalKeyboardKey.keyN,
  LogicalKeyboardKey.keyP,
];
const _commands = ['toggle', 'seek', 'seek', 'next', 'previous'];

PlayerState _playing({
  Duration position = const Duration(minutes: 1),
  Duration duration = const Duration(minutes: 4),
  bool transitioning = false,
}) => PlayerState(
  currentSong: _song,
  playlist: const [_song],
  currentIndex: 0,
  position: position,
  duration: duration,
  isTransitioning: transitioning,
);

RecordingDesktopPlayer _player() =>
    RecordingDesktopPlayer()..publish(_playing());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final environment = IkDesktopAppTestEnvironment();
  setUpAll(environment.initialize);
  setUp(environment.reset);
  tearDown(environment.resetPlatform);
  tearDownAll(environment.dispose);

  for (final workspace in [false, true]) {
    final shell = workspace ? '新工作区' : '旧IkShell';
    for (final entry in _keys.indexed) {
      testWidgets('K04 $shell真实入口 ${entry.$2.keyLabel} 仅派发一次', (tester) async {
        final harness = await environment.mount(
          tester,
          workspace: workspace,
          player: _player(),
        );
        expect(
          find.byType(workspace ? IkDesktopWorkspace : IkShell),
          findsOneWidget,
        );
        await _focusPage(tester);
        harness.player.clearCalls();
        await tester.sendKeyEvent(entry.$2);
        await tester.pump();
        expect(harness.player.calls, [_commands[entry.$1]]);
        if (entry.$2 == LogicalKeyboardKey.arrowRight) {
          expect(harness.player.seeks, [const Duration(seconds: 70)]);
        }
        if (entry.$2 == LogicalKeyboardKey.arrowLeft) {
          expect(harness.player.seeks, [const Duration(seconds: 50)]);
        }
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('K04 $shell长按与释放不重复播放或跳转', (tester) async {
      final harness = await environment.mount(
        tester,
        workspace: workspace,
        player: _player(),
      );
      await _focusPage(tester);
      for (final entry in _keys.indexed) {
        harness.player.clearCalls();
        await tester.sendKeyDownEvent(entry.$2);
        await tester.pump();
        await tester.sendKeyRepeatEvent(entry.$2);
        await tester.sendKeyRepeatEvent(entry.$2);
        await tester.sendKeyUpEvent(entry.$2);
        await tester.pump();
        expect(harness.player.calls, [_commands[entry.$1]]);
      }
      expect(tester.takeException(), isNull);
    });
  }

  for (final boundary in [
    (
      position: const Duration(seconds: 3),
      key: LogicalKeyboardKey.arrowLeft,
      expected: Duration.zero,
    ),
    (
      position: const Duration(seconds: 238),
      key: LogicalKeyboardKey.arrowRight,
      expected: const Duration(minutes: 4),
    ),
  ]) {
    testWidgets('K04 快进退钳制到${boundary.expected.inSeconds}秒', (tester) async {
      final player = _player()..publish(_playing(position: boundary.position));
      final harness = await environment.mount(tester, player: player);
      await _focusPage(tester);
      harness.player.clearCalls();
      await tester.sendKeyEvent(boundary.key);
      await tester.pump();
      expect(player.calls, ['seek']);
      expect(player.seeks, [boundary.expected]);
    });
  }

  testWidgets('K04 每次按键读取最新位置而非建树时快照', (tester) async {
    final harness = await environment.mount(tester, player: _player());
    await _focusPage(tester);
    harness.player.clearCalls();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    harness.player.publish(_playing(position: const Duration(seconds: 140)));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    expect(harness.player.seeks, [
      const Duration(seconds: 70),
      const Duration(seconds: 130),
    ]);
  });

  testWidgets('K04 无曲时五个快捷键均无副作用', (tester) async {
    final harness = await environment.mount(tester);
    await _focusPage(tester);
    await _pressAll(tester);
    expect(harness.player.calls, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('K04 未知时长禁用seek但保留播放与上下曲按钮语义', (tester) async {
    final player = _player()..publish(_playing(duration: Duration.zero));
    await environment.mount(tester, player: player);
    await _focusPage(tester);
    player.clearCalls();
    await _pressAll(tester);
    expect(player.calls, ['toggle', 'next', 'previous']);
    expect(player.seeks, isEmpty);
  });

  testWidgets('K04 切换中不播放或seek但上下曲沿既有按钮能力', (tester) async {
    final player = _player()..publish(_playing(transitioning: true));
    await environment.mount(tester, player: player);
    await _focusPage(tester);
    player.clearCalls();
    await _pressAll(tester);
    expect(player.calls, ['next', 'previous']);
    expect(player.seeks, isEmpty);
  });

  testWidgets('K04 Ctrl Alt Meta Shift组合不劫持', (tester) async {
    final harness = await environment.mount(tester, player: _player());
    await _focusPage(tester);
    harness.player.clearCalls();
    for (final modifier in [
      LogicalKeyboardKey.controlLeft,
      LogicalKeyboardKey.altLeft,
      LogicalKeyboardKey.metaLeft,
      LogicalKeyboardKey.shiftLeft,
    ]) {
      await tester.sendKeyDownEvent(modifier);
      await _pressAll(tester);
      await tester.sendKeyUpEvent(modifier);
    }
    expect(harness.player.calls, isEmpty);
    await _focusPage(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    expect(harness.player.calls, ['next']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('K04 搜索输入焦点保留文字光标与输入法合成', (tester) async {
    final harness = await environment.mount(tester, player: _player());
    final search = find.byKey(const ValueKey('ik-workspace-search'));
    await _expectEditingProtected(tester, search, harness.player);
    await _focusPage(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    expect(harness.player.calls, ['next']);
  });

  for (final inputKey in ['manager-search', 'manager-import-link']) {
    testWidgets('K04 音源页$inputKey输入不控制播放器', (tester) async {
      final harness = await environment.mount(
        tester,
        player: _player(),
        withSources: true,
      );
      unawaited(harness.router!.push<void>('/settings/sources'));
      await pumpIkDesktopApp(tester);
      expect(find.byType(SourceManagerPage), findsOneWidget);
      if (inputKey == 'manager-import-link') {
        await tester.tap(find.byKey(const ValueKey('manager-tab-add')));
        await pumpIkDesktopApp(tester);
      }
      final input = find.byKey(ValueKey(inputKey));
      await _expectEditingProtected(tester, input, harness.player);
      expect(tester.takeException(), isNull);
    });
  }

  for (final key in _keys) {
    testWidgets('K04 音源MenuAnchor打开时${key.keyLabel}不控制播放', (tester) async {
      final harness = await environment.mount(
        tester,
        player: _player(),
        withSources: true,
      );
      unawaited(harness.router!.push<void>('/settings/sources'));
      await pumpIkDesktopApp(tester);
      await tester.tap(find.byKey(const ValueKey('manager-tab-policy')));
      await pumpIkDesktopApp(tester);
      final trigger = find.byKey(const ValueKey('manager-policy-trigger'));
      await _focusControl(tester, trigger);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await pumpIkDesktopApp(tester);
      expect(find.byType(MenuItemButton).hitTestable(), findsNWidgets(2));
      final option = tester.widget<MenuItemButton>(
        find.byKey(const ValueKey('manager-policy-option-false')),
      );
      option.focusNode!.requestFocus();
      await tester.pump();
      expect(option.focusNode!.hasFocus, isTrue);
      harness.player.clearCalls();
      await tester.sendKeyEvent(key);
      await tester.pump();
      expect(harness.player.calls, isEmpty);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await pumpIkDesktopApp(tester);
      expect(find.byType(MenuItemButton).hitTestable(), findsNothing);
      await _focusPage(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
      expect(harness.player.calls, ['next']);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('K04 播放按钮空格只调用一次且其他按钮优先激活', (tester) async {
    final harness = await environment.mount(tester, player: _player());
    await _focusControl(tester, find.byTooltip(VideoStrings.play));
    harness.player.clearCalls();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(harness.player.calls, ['toggle']);
    await _focusControl(tester, find.byTooltip(VideoStrings.shuffle));
    harness.player.clearCalls();
    final before = harness.container.read(playerProvider).isShuffle;
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(harness.container.read(playerProvider).isShuffle, !before);
    expect(harness.player.calls, isEmpty);
  });

  testWidgets('K04 聚焦进度滑块时箭头只执行原生滑块一次', (tester) async {
    final harness = await environment.mount(tester, player: _player());
    final slider = find.byKey(const ValueKey('ik-bar-seek'));
    await _focusControl(tester, slider);
    harness.player.clearCalls();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(harness.player.calls, ['seek']);
    expect(
      harness.player.seeks.single,
      greaterThan(const Duration(minutes: 1)),
    );
    expect(harness.player.seeks.single, isNot(const Duration(seconds: 70)));
    expect(tester.takeException(), isNull);
  });

  for (final rootNavigator in [false, true]) {
    testWidgets('K04 模态弹窗阻止五键且退出后恢复 $rootNavigator', (tester) async {
      final harness = await environment.mount(tester, player: _player());
      await _focusPage(tester);
      unawaited(
        showDialog<void>(
          context: _pageContext(tester),
          useRootNavigator: rootNavigator,
          builder: (_) => const AlertDialog(
            content: Focus(autofocus: true, child: Text('快捷键模态边界')),
          ),
        ),
      );
      await pumpIkDesktopApp(tester);
      harness.player.clearCalls();
      await _pressAll(tester);
      expect(harness.player.calls, isEmpty);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await pumpIkDesktopApp(tester);
      expect(find.text('快捷键模态边界'), findsNothing);
      await _focusPage(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
      expect(harness.player.calls, ['next']);
    });
  }

  testWidgets('K04 非当前页面失焦不截获模态底部面板按键', (tester) async {
    final harness = await environment.mount(tester, player: _player());
    unawaited(
      showModalBottomSheet<void>(
        context: _pageContext(tester),
        useRootNavigator: true,
        builder: (_) => const SizedBox(
          height: 160,
          child: Focus(autofocus: true, child: Text('快捷键底部面板')),
        ),
      ),
    );
    await pumpIkDesktopApp(tester);
    harness.player.clearCalls();
    await _pressAll(tester);
    expect(harness.player.calls, isEmpty);
  });

  testWidgets('K04 播放页歌词浏览键不seek而左右键仍快进退', (tester) async {
    final document = LyricsDocument(
      format: LyricsFormat.lrc,
      lines: [
        for (var index = 0; index < 60; index++)
          LyricsLine(
            timestamp: Duration(seconds: index * 4),
            text: '快捷键歌词第${index + 1}行',
          ),
      ],
    );
    final harness = await environment.mount(
      tester,
      player: _player(),
      lyrics: document,
    );
    unawaited(harness.router!.push<void>('/player'));
    await pumpIkDesktopApp(tester);
    expect(find.byType(WindowsPlayerPage), findsOneWidget);
    final lyricsFocus = tester.widget<Focus>(
      find.byKey(const ValueKey('windows-lyrics-focus')),
    );
    lyricsFocus.focusNode!.requestFocus();
    await tester.pump();
    final scroll = tester
        .widget<SingleChildScrollView>(
          find.byKey(const ValueKey('windows-lyrics-scroll')),
        )
        .controller!;
    final before = scroll.offset;
    harness.player.clearCalls();
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await tester.pump();
    expect(scroll.offset, greaterThan(before));
    expect(harness.player.calls, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect(harness.player.calls, ['seek']);
    expect(harness.player.seeks, [const Duration(seconds: 70)]);
    expect(tester.takeException(), isNull);
  });

  for (final variant in [
    (
      name: '旧默认VideoShell',
      redesign: false,
      mobile: false,
      platform: AppPlatform.windows,
    ),
    (
      name: 'Android手机入口',
      redesign: true,
      mobile: true,
      platform: AppPlatform.android,
    ),
    (
      name: 'Windows上显式手机壳',
      redesign: true,
      mobile: true,
      platform: AppPlatform.windows,
    ),
  ]) {
    testWidgets('K04 ${variant.name}不启用桌面快捷键', (tester) async {
      final harness = await environment.mount(
        tester,
        redesign: variant.redesign,
        mobileExperience: variant.mobile,
        platform: variant.platform,
        player: _player(),
      );
      await _focusPage(tester);
      harness.player.clearCalls();
      await _pressAll(tester);
      expect(harness.player.calls, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }
}

BuildContext _pageContext(WidgetTester tester) =>
    tester.element(find.byType(Scaffold).hitTestable().last);

Future<void> _focusPage(WidgetTester tester) async {
  final scope = FocusScope.of(_pageContext(tester));
  scope.requestScopeFocus();
  await tester.pump();
  expect(FocusManager.instance.primaryFocus, same(scope));
}

Future<void> _focusControl(WidgetTester tester, Finder owner) async {
  final focusFinder = find
      .descendant(
        of: owner.hitTestable().first,
        matching: find.byWidgetPredicate((widget) => widget is Focus),
      )
      .last;
  final focus = tester.widget<Focus>(focusFinder);
  final child = find
      .descendant(of: focusFinder, matching: find.byWidget(focus.child))
      .first;
  Focus.of(tester.element(child)).requestFocus();
  await tester.pump();
}

Future<void> _pressAll(WidgetTester tester) async {
  for (final key in _keys) {
    await tester.sendKeyEvent(key);
    await tester.pump();
  }
}

Future<void> _expectEditingProtected(
  WidgetTester tester,
  Finder field,
  RecordingDesktopPlayer player,
) async {
  await tester.ensureVisible(field);
  await tester.enterText(field, 'np 文字输入');
  await tester.pump();
  final editable = tester.widget<EditableText>(
    find.descendant(of: field, matching: find.byType(EditableText)),
  );
  expect(editable.focusNode.hasFocus, isTrue);
  player.clearCalls();
  final cursor = editable.controller.selection.baseOffset;
  await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
  await tester.pump();
  expect(editable.controller.selection.baseOffset, lessThan(cursor));
  await _pressAll(tester);
  expect(player.calls, isEmpty);
  tester.testTextInput.updateEditingValue(
    const TextEditingValue(
      text: 'np 输入法',
      selection: TextSelection.collapsed(offset: 6),
      composing: TextRange(start: 3, end: 6),
    ),
  );
  await tester.pump();
  await _pressAll(tester);
  expect(player.calls, isEmpty);
  expect(editable.controller.text, 'np 输入法');
}
