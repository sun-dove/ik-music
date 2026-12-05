import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/core/widgets/music_color_picker.dart';

void main() {
  for (final (touchTargets, compact, size) in [
    (false, false, const Size(28, 28)),
    (false, true, const Size(28, 28)),
    (true, false, const Size(48, 48)),
    (true, true, const Size(36, 48)),
  ]) {
    testWidgets('色板触控$touchTargets 紧凑$compact 保留22色块并使用$size槽', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MusicColorPalette(
              label: '歌词颜色',
              value: Colors.white,
              touchTargets: touchTargets,
              compactTouchTargets: compact,
              onChanged: (_) {},
            ),
          ),
        ),
      );
      final cells = find.byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            (widget.properties.label?.startsWith('歌词颜色 #') ?? false),
      );
      expect(cells, findsNWidgets(MusicColorPalette.colors.length));
      final swatches = find.descendant(
        of: cells,
        matching: find.byWidgetPredicate(
          (widget) => widget is Container && widget.decoration is BoxDecoration,
        ),
      );
      for (var i = 0; i < MusicColorPalette.colors.length; i++) {
        expect(tester.getSize(cells.at(i)), size);
        expect(tester.getSize(swatches.at(i)), const Size.square(22));
      }
      final first = tester.getRect(swatches.at(0));
      final second = tester.getRect(swatches.at(1));
      expect(second.left - first.right, size.width - 22);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('紧凑色板320dp放大字号可横滚选择末色并保留禁用状态', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    Color? applied;
    Widget palette(bool enabled) => MaterialApp(
      home: Scaffold(
        body: MusicColorPalette(
          label: '歌词颜色',
          value: Colors.white,
          touchTargets: true,
          compactTouchTargets: true,
          onChanged: enabled ? (color) => applied = color : null,
        ),
      ),
    );
    await tester.pumpWidget(palette(true));
    final last = find.byTooltip('#A67435');
    expect(last.hitTestable(), findsNothing);
    final pickerBounds = tester.getRect(find.byTooltip('自定义颜色'));
    await tester.drag(
      find.byType(SingleChildScrollView),
      const Offset(-800, 0),
    );
    await tester.pumpAndSettle();
    expect(last.hitTestable(), findsOneWidget);
    expect(tester.getRect(find.byTooltip('自定义颜色')), pickerBounds);
    await tester.tap(last);
    await tester.pump();
    expect(applied, MusicColorPalette.colors.last);
    await tester.pumpWidget(palette(false));
    applied = null;
    await tester.tap(last);
    await tester.pump();
    expect(applied, isNull);
    expect(
      tester.widget<IconButton>(find.byType(IconButton)).onPressed,
      isNull,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('music palette applies a validated custom hex color', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    Color? applied;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: MusicColorPalette(
              label: '歌词颜色',
              value: Colors.white,
              touchTargets: true,
              compactTouchTargets: true,
              onChanged: (color) => applied = color,
            ),
          ),
        ),
      ),
    );

    expect(find.byTooltip('自定义颜色'), findsOneWidget);
    expect(
      find.bySemanticsLabel(RegExp('歌词颜色 #000000', caseSensitive: false)),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip('自定义颜色'));
    await tester.pumpAndSettle();

    final hexField = find.byKey(const ValueKey('music-color-hex'));
    expect(find.byKey(const ValueKey('music-color-spectrum')), findsOneWidget);
    await tester.enterText(hexField, '#16XXAA');
    await tester.pump();
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    await tester.enterText(hexField, '#16CCAA');
    await tester.pump();
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNotNull,
    );
    tester.view.viewInsets = const FakeViewPadding(bottom: 220);
    await tester.pump();
    await tester.ensureVisible(find.text('应用颜色'));
    expect(tester.getRect(find.text('应用颜色')).bottom, lessThanOrEqualTo(348));
    await tester.tap(find.text('应用颜色'));
    await tester.pumpAndSettle();

    expect(applied, const Color(0xff16ccaa));
    expect(tester.takeException(), isNull);
    tester.view.resetViewInsets();
  });
}
