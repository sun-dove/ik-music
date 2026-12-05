import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/core/widgets/music_color_picker.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/lyrics/models/lyrics_line.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/ik/ik_estimated_word_preview.dart';
import 'package:mconnect/video_app/ik/ik_controls.dart';
import 'package:mconnect/video_app/ik/ik_desktop_lyrics_style.dart';
import 'package:mconnect/video_app/ik/ik_lyrics_render_mode.dart';
import 'package:mconnect/video_app/ik/ik_lyrics_style_panel.dart';
import 'package:mconnect/video_app/ik/ik_timed_lyric_text.dart';
import 'package:mconnect/video_app/ik/ik_windows_preview.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_preview.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_scope.dart';

import 'support/ik_desktop_app_fixture.dart';

const _song = Song(
  id: 'word-preview-pages',
  name: '歌词预览接线',
  platform: PlatformType.qq,
  artists: [],
);
const _document = LyricsDocument(
  format: LyricsFormat.lrc,
  lines: [
    LyricsLine(timestamp: Duration.zero, text: '风从海边轻轻吹过'),
    LyricsLine(
      timestamp: Duration(seconds: 10),
      text: '原始词时间',
      words: [
        WordTiming(
          word: '原始',
          start: Duration(seconds: 10),
          duration: Duration(seconds: 2),
        ),
        WordTiming(
          word: '词时间',
          start: Duration(seconds: 13),
          duration: Duration(seconds: 3),
        ),
      ],
    ),
    LyricsLine(timestamp: Duration(seconds: 20), text: '最后一句保留歌曲时长'),
  ],
);
const _duration = Duration(seconds: 28);

Finder _key(String value) => find.byKey(ValueKey(value));
Finder get _previewSwitch => _key('ik-estimated-word-preview-switch');
Finder get _modeSelect => _key('ik-lyrics-render-mode-select');
Finder get _modeButton =>
    find.descendant(of: _modeSelect, matching: find.byType(OutlinedButton));
const _modeLabels = {
  IkLyricsRenderMode.line: '整句高亮',
  IkLyricsRenderMode.timed: '按时间逐字',
  IkLyricsRenderMode.estimated: '估算逐字',
};
const _modeDescriptions = {
  IkLyricsRenderMode.line: '当前播放的整句统一高亮',
  IkLyricsRenderMode.timed: '按歌词自带的逐字时间高亮，普通歌词整句显示',
  IkLyricsRenderMode.estimated: '优先使用逐字时间，普通歌词按句估算',
};
Finder _line(String text) => find.byWidgetPredicate(
  (widget) => widget is IkTimedLyricText && widget.line.text == text,
);

void main() {
  final environment = IkDesktopAppTestEnvironment();
  setUpAll(environment.initialize);
  setUp(environment.reset);
  tearDown(environment.resetPlatform);
  tearDownAll(environment.dispose);

  Future<IkDesktopAppTestHarness> open(
    WidgetTester tester, {
    required bool mobile,
    required Size size,
    LyricsDocument document = _document,
  }) async {
    final app = await environment.mount(
      tester,
      mobileExperience: mobile,
      compactMobileDetails: mobile,
      platform: mobile ? AppPlatform.android : AppPlatform.windows,
      size: size,
      lyrics: document,
      extraOverrides: [
        if (mobile) ikMobileVinylPlayerProvider.overrideWithValue(true),
        ikCompactLyricsEnabledProvider.overrideWithValue(!mobile),
      ],
    );
    app.player.publish(
      const PlayerState(
        currentSong: _song,
        playlist: [_song],
        currentIndex: 0,
        position: Duration(seconds: 5),
        duration: _duration,
      ),
    );
    await pumpIkDesktopApp(tester);
    app.router!.go('/player');
    await pumpIkDesktopApp(tester);
    return app;
  }

  Future<void> showStyle(WidgetTester tester, bool mobile) async {
    final lyricsStyle = _key('ik-mobile-lyrics-style-toggle');
    if (mobile && lyricsStyle.evaluate().isNotEmpty) {
      await tester.tap(lyricsStyle);
    } else if (mobile) {
      await tester.tap(_key('ik-mobile-player-more'));
      await pumpIkDesktopApp(tester);
      await tester.ensureVisible(find.text('歌词样式'));
      await tester.tap(find.text('歌词样式'));
    } else {
      await tester.tap(_key('ik-player-lyrics-style-toggle'));
    }
    await pumpIkDesktopApp(tester);
  }

  Future<void> selectMode(WidgetTester tester, IkLyricsRenderMode mode) async {
    await tester.ensureVisible(_modeButton);
    await tester.tap(_modeButton);
    await pumpIkDesktopApp(tester);
    for (final label in _modeLabels.values) {
      expect(find.widgetWithText(MenuItemButton, label), findsOneWidget);
    }
    final current = tester.widget<IkSelect<IkLyricsRenderMode>>(_modeSelect);
    expect(
      find.descendant(
        of: find.widgetWithText(MenuItemButton, _modeLabels[current.value]!),
        matching: find.byIcon(Icons.check_rounded),
      ),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(MenuItemButton, _modeLabels[mode]!));
    await pumpIkDesktopApp(tester);
  }

  void expectModeControl(WidgetTester tester, IkLyricsRenderMode mode) {
    expect(
      tester.widget<IkSelect<IkLyricsRenderMode>>(_modeSelect).value,
      mode,
    );
    expect(
      find.descendant(of: _modeButton, matching: find.text(_modeLabels[mode]!)),
      findsOneWidget,
    );
    expect(_key('ik-lyrics-render-mode-description'), findsNothing);
    for (final description in _modeDescriptions.values) {
      expect(find.text(description), findsNothing);
    }
    expect(_previewSwitch, findsNothing);
  }

  void expectPaletteSizing(WidgetTester tester, bool mobile) {
    final palettes = find.byType(MusicColorPalette);
    expect(palettes, findsWidgets);
    final cells = find.descendant(
      of: palettes,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            (widget.properties.label?.contains('#') ?? false),
      ),
    );
    for (final cell in cells.evaluate()) {
      expect(
        tester.getSize(find.byElementPredicate((element) => element == cell)),
        mobile ? const Size(36, 48) : const Size(28, 28),
      );
    }
  }

  void expectRendering(
    WidgetTester tester,
    IkLyricsRenderMode mode, {
    int index = 0,
    bool active = true,
  }) {
    final finder = _line(_document.lines[index].text);
    final line = tester.widget<IkTimedLyricText>(finder);
    expect(line.wordPreview, isTrue);
    expect(line.renderMode, mode);
    expect(line.estimateUntimedWords, mode == IkLyricsRenderMode.estimated);
    expect(line.trackDuration, _duration);
    expect(line.line, same(_document.lines[index]));
    final text = tester.widget<Text>(
      find.descendant(of: finder, matching: find.byType(Text)),
    );
    final words =
        mode != IkLyricsRenderMode.line &&
        (line.line.hasWordTiming || mode == IkLyricsRenderMode.estimated);
    expect(text.textSpan != null, words);
    if (!words) {
      expect(text.data, line.line.text);
      if (active) expect(text.style!.color, line.sungColor);
    }
  }

  for (final mobile in [false, true]) {
    final platform = mobile ? '安卓' : 'Windows';
    final previewEnabled =
        ikWordLyricsPreview &&
        (mobile ? ikAndroidPagePreview : ikWindowsPagePreview);

    testWidgets('$platform三个渲染方式在播放与桌面设置联动并逐项重进保留', (tester) async {
      final size = mobile ? const Size(360, 800) : const Size(1200, 800);
      var app = await open(tester, mobile: mobile, size: size);
      expectRendering(tester, IkLyricsRenderMode.estimated);
      if (mobile) {
        await tester.tap(_key('ik-mobile-player-show-lyrics'));
        await pumpIkDesktopApp(tester);
        expectRendering(tester, IkLyricsRenderMode.estimated);
      }
      await showStyle(tester, mobile);
      expectModeControl(tester, IkLyricsRenderMode.estimated);
      expectPaletteSizing(tester, mobile);
      for (final mode in IkLyricsRenderMode.values) {
        await selectMode(tester, mode);
        expect(app.container.read(ikLyricsRenderModeProvider), mode);
        expectModeControl(tester, mode);
        expectRendering(tester, mode);
        await tester.tap(
          _key(
            mobile
                ? 'ik-mobile-lyrics-style-close'
                : 'ik-player-lyrics-style-toggle',
          ),
        );
        await pumpIkDesktopApp(tester);
        if (mobile) {
          await tester.tap(
            find.text(_document.lines.first.text, findRichText: true),
          );
          await pumpIkDesktopApp(tester);
          expect(_key('ik-mobile-player-show-lyrics'), findsOneWidget);
          expectRendering(tester, mode);
        }
        app.router!.go('/settings/lyrics');
        await pumpIkDesktopApp(tester);
        await tester.ensureVisible(_modeSelect);
        expectModeControl(tester, mode);
        expectPaletteSizing(tester, mobile);
        final alternate = mode == IkLyricsRenderMode.line
            ? IkLyricsRenderMode.timed
            : IkLyricsRenderMode.line;
        await selectMode(tester, alternate);
        expect(app.container.read(ikLyricsRenderModeProvider), alternate);
        expectModeControl(tester, alternate);
        await selectMode(tester, mode);
        expect(app.container.read(ikLyricsRenderModeProvider), mode);
        expectModeControl(tester, mode);
        expect(app.player.seeks, isEmpty);
        expect(
          app.container.read(playerProvider).position,
          const Duration(seconds: 5),
        );
        expect(tester.takeException(), isNull);
        await app.close();

        app = await open(tester, mobile: mobile, size: size);
        expect(app.container.read(ikLyricsRenderModeProvider), mode);
        expectRendering(tester, mode);
        if (mobile) {
          await tester.tap(_key('ik-mobile-player-show-lyrics'));
          await pumpIkDesktopApp(tester);
        }
        await showStyle(tester, mobile);
        expectModeControl(tester, mode);
      }
      expect(tester.takeException(), isNull);
    }, skip: !previewEnabled);

    testWidgets('$platform渲染方式按钮在小窗口和放大字号下可操作', (tester) async {
      final app = await open(
        tester,
        mobile: mobile,
        size: mobile ? const Size(320, 640) : const Size(900, 680),
      );
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpIkDesktopApp(tester);
      await showStyle(tester, mobile);
      expectPaletteSizing(tester, mobile);
      for (final mode in IkLyricsRenderMode.values) {
        await tester.ensureVisible(_modeButton);
        await pumpIkDesktopApp(tester);
        expect(_modeButton.hitTestable(), findsOneWidget);
        await selectMode(tester, mode);
        expect(app.container.read(ikLyricsRenderModeProvider), mode);
        expectModeControl(tester, mode);
      }
      await tester.tap(
        _key(
          mobile
              ? 'ik-mobile-lyrics-style-close'
              : 'ik-player-lyrics-style-toggle',
        ),
      );
      await pumpIkDesktopApp(tester);
      app.router!.go('/settings/lyrics');
      await pumpIkDesktopApp(tester);
      expectPaletteSizing(tester, mobile);
      final picker = find
          .widgetWithIcon(IconButton, Icons.color_lens_outlined)
          .first;
      await Scrollable.ensureVisible(tester.element(picker), alignment: .5);
      await pumpIkDesktopApp(tester);
      expect(picker.hitTestable(), findsOneWidget);
      await tester.tap(picker);
      await pumpIkDesktopApp(tester);
      expect(_key('music-color-spectrum'), findsOneWidget);
      expect(find.text('应用颜色').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    }, skip: !previewEnabled);

    testWidgets('$platform整句模式统一真实逐字行颜色，按时间和估算沿用原词', (tester) async {
      final app = await open(
        tester,
        mobile: mobile,
        size: mobile ? const Size(360, 800) : const Size(1200, 800),
      );
      app.player.publish(
        app.container
            .read(playerProvider)
            .copyWith(position: const Duration(seconds: 11)),
      );
      await pumpIkDesktopApp(tester);
      if (mobile) {
        expectRendering(tester, IkLyricsRenderMode.estimated, index: 1);
        await tester.tap(_key('ik-mobile-player-show-lyrics'));
        await pumpIkDesktopApp(tester);
      }
      await showStyle(tester, mobile);
      for (final mode in IkLyricsRenderMode.values) {
        await selectMode(tester, mode);
        await tester.pump(const Duration(milliseconds: 500));
        expectRendering(tester, mode, index: 1);
        final native = tester.widget<IkTimedLyricText>(
          _line(_document.lines[1].text),
        );
        expect(native.line.words, same(_document.lines[1].words));
        if (mode != IkLyricsRenderMode.line) {
          final text = tester.widget<Text>(
            find.descendant(
              of: _line(_document.lines[1].text),
              matching: find.byType(Text),
            ),
          );
          final span = text.textSpan! as TextSpan;
          final colors = span.children!
              .cast<TextSpan>()
              .map((part) => part.style!.color)
              .toSet();
          expect(colors.length, greaterThan(1));
        }
      }
      await selectMode(tester, IkLyricsRenderMode.line);
      await tester.tap(
        _key(
          mobile
              ? 'ik-mobile-lyrics-style-close'
              : 'ik-player-lyrics-style-toggle',
        ),
      );
      await pumpIkDesktopApp(tester);
      app.player.publish(
        app.container
            .read(playerProvider)
            .copyWith(position: const Duration(seconds: 14), isPlaying: true),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expectRendering(tester, IkLyricsRenderMode.line, index: 1);
      if (mobile) {
        await tester.tap(find.text(_document.lines[1].text));
        await pumpIkDesktopApp(tester);
        expectRendering(tester, IkLyricsRenderMode.line, index: 1);
      }
      expect(app.player.seeks, isEmpty);
      expect(tester.takeException(), isNull);
    }, skip: !previewEnabled);

    testWidgets('$platform无句时间的文本歌词保持整句显示', (tester) async {
      await open(
        tester,
        mobile: mobile,
        size: mobile ? const Size(360, 800) : const Size(1200, 800),
        document: const LyricsDocument(
          format: LyricsFormat.unknown,
          lines: [LyricsLine(timestamp: Duration.zero, text: '没有句时间的完整文本')],
        ),
      );
      expect(find.text('没有句时间的完整文本'), findsOneWidget);
      expect(find.byType(IkTimedLyricText), findsNothing);
      if (mobile) {
        await tester.tap(_key('ik-mobile-player-show-lyrics'));
        await pumpIkDesktopApp(tester);
        expect(find.text('没有句时间的完整文本'), findsOneWidget);
        expect(find.byType(IkTimedLyricText), findsNothing);
      }
      expect(tester.takeException(), isNull);
    }, skip: !previewEnabled);
  }

  testWidgets('渲染方式保存中禁用，失败保留选项并可重试', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final pending = Completer<void>();
    var saves = 0;
    final notifier = IkLyricsRenderModeNotifier(
      initial: IkLyricsRenderMode.estimated,
      persist: (_) {
        saves++;
        return saves == 1 ? pending.future : Future<void>.value();
      },
    );
    final container = ProviderContainer(
      overrides: [ikLyricsRenderModeProvider.overrideWith((ref) => notifier)],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: EdgeInsets.all(16),
              child: IkLyricsRenderModeControl(),
            ),
          ),
        ),
      ),
    );
    await selectMode(tester, IkLyricsRenderMode.line);
    expect(
      tester.widget<IkSelect<IkLyricsRenderMode>>(_modeSelect).enabled,
      isFalse,
    );
    expect(tester.widget<OutlinedButton>(_modeButton).onPressed, isNull);
    expectModeControl(tester, IkLyricsRenderMode.estimated);
    pending.completeError(StateError('验收保存失败'));
    await tester.pump();
    await tester.pump();
    expect(find.text('歌词渲染方式保存失败，请重试'), findsOneWidget);
    expect(
      container.read(ikLyricsRenderModeProvider),
      IkLyricsRenderMode.estimated,
    );
    expect(tester.widget<OutlinedButton>(_modeButton).onPressed, isNotNull);
    await selectMode(tester, IkLyricsRenderMode.line);
    expect(saves, 2);
    expect(container.read(ikLyricsRenderModeProvider), IkLyricsRenderMode.line);
    expectModeControl(tester, IkLyricsRenderMode.line);
    expect(_key('ik-lyrics-render-mode-error'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('逐字开关保存中禁用，失败保留旧状态并可重试', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final pending = Completer<void>();
    var saves = 0;
    final notifier = IkEstimatedWordPreviewNotifier(
      initial: true,
      persist: (_) {
        saves++;
        return saves == 1 ? pending.future : Future<void>.value();
      },
    );
    final container = ProviderContainer(
      overrides: [
        ikEstimatedWordPreviewProvider.overrideWith((ref) => notifier),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: EdgeInsets.all(16),
              child: IkEstimatedWordPreviewControl(),
            ),
          ),
        ),
      ),
    );
    await tester.tap(_previewSwitch);
    await tester.pump();
    expect(tester.widget<SwitchListTile>(_previewSwitch).onChanged, isNull);
    expect(tester.widget<SwitchListTile>(_previewSwitch).value, isTrue);
    pending.completeError(StateError('验收保存失败'));
    await tester.pump();
    await tester.pump();
    expect(find.text('逐字预览设置保存失败，请重试'), findsOneWidget);
    expect(container.read(ikEstimatedWordPreviewProvider), isTrue);
    expect(tester.widget<SwitchListTile>(_previewSwitch).onChanged, isNotNull);
    await tester.tap(_previewSwitch);
    await tester.pump();
    await tester.pump();
    expect(saves, 2);
    expect(container.read(ikEstimatedWordPreviewProvider), isFalse);
    expect(tester.widget<SwitchListTile>(_previewSwitch).value, isFalse);
    expect(_key('ik-estimated-word-preview-error'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
