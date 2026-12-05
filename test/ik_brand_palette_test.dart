import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/video_app/ik/ik_theme.dart';
import 'package:mconnect/video_app/ik/ik_workspace_theme.dart';
import 'package:mconnect/video_app/ui/video_theme.dart';

const _brand = Color(0xff16c2b0);

double _contrast(Color foreground, Color background) {
  final foregroundLight = foreground.computeLuminance();
  final backgroundLight = background.computeLuminance();
  final lighter = foregroundLight > backgroundLight
      ? foregroundLight
      : backgroundLight;
  final darker = foregroundLight > backgroundLight
      ? backgroundLight
      : foregroundLight;
  return (lighter + .05) / (darker + .05);
}

void main() {
  for (final dark in [false, true]) {
    for (final mode in ['video', 'mobile', 'workspace', 'aligned']) {
      test('BRAND 主色进度与选区保持一致 $mode/$dark', () {
        final base = dark ? VideoTheme.dark : VideoTheme.light;
        final theme = switch (mode) {
          'mobile' => IkTheme.from(base),
          'workspace' => IkWorkspaceTheme.from(base),
          'aligned' => IkWorkspaceTheme.aligned(base),
          _ => base,
        };
        expect(theme.colorScheme.primary, _brand);
        expect(theme.progressIndicatorTheme.color, _brand);
        expect(theme.textSelectionTheme.cursorColor, _brand);
        expect(theme.textSelectionTheme.selectionHandleColor, _brand);
        expect(
          theme.textSelectionTheme.selectionColor,
          _brand.withValues(alpha: .2),
        );
        expect(
          _contrast(theme.colorScheme.onPrimary, _brand),
          greaterThanOrEqualTo(4.5),
        );
      });
    }
  }

  testWidgets('BRAND 真实按钮主色填充与文字对比，浅色链接不使用低对比鲜绿', (tester) async {
    final theme = IkWorkspaceTheme.aligned(VideoTheme.light);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(
          body: Column(
            children: [
              FilledButton(onPressed: () {}, child: const Text('播放')),
              TextButton(onPressed: () {}, child: const Text('跳转')),
              const CircularProgressIndicator(),
            ],
          ),
        ),
      ),
    );
    final filled = tester.widget<Material>(
      find
          .descendant(
            of: find.byType(FilledButton),
            matching: find.byType(Material),
          )
          .first,
    );
    final playText = tester.widget<DefaultTextStyle>(
      find
          .ancestor(
            of: find.text('播放'),
            matching: find.byType(DefaultTextStyle),
          )
          .first,
    );
    final linkText = tester.widget<DefaultTextStyle>(
      find
          .ancestor(
            of: find.text('跳转'),
            matching: find.byType(DefaultTextStyle),
          )
          .first,
    );
    expect(filled.color, _brand);
    expect(_contrast(playText.style.color!, _brand), greaterThanOrEqualTo(4.5));
    expect(
      _contrast(linkText.style.color!, theme.scaffoldBackgroundColor),
      greaterThanOrEqualTo(4.5),
    );
    expect(tester.takeException(), isNull);
  });

  test('BRAND 自定义背景优先，扩展复制插值不损失原语义', () {
    final theme = IkWorkspaceTheme.aligned(
      VideoTheme.dark.copyWith(
        extensions: [const WindowsAppearanceTheme(hasBackground: true)],
      ),
    );
    final colors = theme.extension<IkThemeColors>()!;
    expect(colors.hasBackground, isTrue);
    expect(theme.scaffoldBackgroundColor, Colors.transparent);
    expect(colors.copyWith().background, colors.background);
    expect(colors.lerp(colors, .5).surface, colors.surface);
  });
}
