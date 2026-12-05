import 'package:flutter/material.dart';

/// 取自用户录屏的基础配色；播放器的封面配色由播放页单独处理。
class VideoTheme {
  static const primary = Color(0xFF16C2B0);
  static const background = Color(0xFFEFECF0);
  static const card = Color(0xFFFCF7F9);
  static const playing = Color(0xFFDEDBEA);

  static ThemeData get light => _theme(Brightness.light);
  static ThemeData get dark => _theme(Brightness.dark);

  static Color canvas(BuildContext context) {
    final theme = Theme.of(context);
    final palette = theme.extension<IkThemeColors>();
    if (palette?.hasBackground == true ||
        theme.extension<WindowsAppearanceTheme>()?.hasBackground == true) {
      return Colors.transparent;
    }
    return palette?.background ??
        (theme.brightness == Brightness.dark
            ? const Color(0xFF17171C)
            : background);
  }

  static Color surface(BuildContext context) {
    final theme = Theme.of(context);
    final palette = theme.extension<IkThemeColors>();
    final color =
        palette?.surface ??
        (theme.brightness == Brightness.dark ? const Color(0xFF25242C) : card);
    return palette?.hasBackground == true ||
            theme.extension<WindowsAppearanceTheme>()?.hasBackground == true
        ? color.withValues(alpha: .86)
        : color;
  }

  static Color accent(BuildContext context) =>
      Theme.of(context).extension<IkThemeColors>() == null
      ? primary
      : Theme.of(context).colorScheme.primary;

  static Color textAccent(BuildContext context) {
    final theme = Theme.of(context);
    return theme.textButtonTheme.style?.foregroundColor?.resolve(
          const <WidgetState>{},
        ) ??
        theme.colorScheme.primary;
  }

  static Color secondaryText(BuildContext context) =>
      Theme.of(context).colorScheme.onSurface.withValues(alpha: .58);

  static double readableSize(BuildContext context, double legacy) =>
      Theme.of(context).extension<IkThemeColors>() != null && legacy < 12
      ? 12
      : legacy;

  static ThemeData _theme(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final scheme =
        ColorScheme.fromSeed(
          seedColor: primary,
          brightness: brightness,
        ).copyWith(
          primary: primary,
          onPrimary: const Color(0xff0b2a6b),
          surface: dark ? const Color(0xFF25242C) : card,
          onSurface: dark ? const Color(0xFFF3F0F5) : const Color(0xFF202024),
        );
    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: dark ? const Color(0xFF17171C) : background,
      fontFamily: 'sans-serif',
      appBarTheme: AppBarTheme(
        backgroundColor: dark ? const Color(0xFF17171C) : background,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleTextStyle: TextStyle(
          color: scheme.onSurface,
          fontSize: 17,
          fontWeight: FontWeight.w700,
        ),
      ),
      dividerTheme: DividerThemeData(
        color: scheme.onSurface.withValues(alpha: .1),
        space: 1,
        thickness: .6,
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(color: primary),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: dark ? primary : const Color(0xff00695f),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: dark ? primary : const Color(0xff00695f),
        ),
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: primary,
        selectionColor: primary.withValues(alpha: .2),
        selectionHandleColor: primary,
      ),
    );
  }
}

/// 仅 ik 改版装配；共享组件缺省仍使用原颜色。
class IkThemeColors extends ThemeExtension<IkThemeColors> {
  const IkThemeColors({
    required this.background,
    required this.surface,
    this.hasBackground = false,
  });
  final Color background, surface;
  final bool hasBackground;
  @override
  IkThemeColors copyWith({
    Color? background,
    Color? surface,
    bool? hasBackground,
  }) => IkThemeColors(
    background: background ?? this.background,
    surface: surface ?? this.surface,
    hasBackground: hasBackground ?? this.hasBackground,
  );
  @override
  IkThemeColors lerp(covariant IkThemeColors? other, double t) => other == null
      ? this
      : IkThemeColors(
          background: Color.lerp(background, other.background, t)!,
          surface: Color.lerp(surface, other.surface, t)!,
          hasBackground: t < .5 ? hasBackground : other.hasBackground,
        );
}

/// 仅新 Windows 装配提供该扩展；原 light/dark 及缺省颜色精确保持。
class WindowsAppearanceTheme extends ThemeExtension<WindowsAppearanceTheme> {
  const WindowsAppearanceTheme({this.hasBackground = false});
  final bool hasBackground;
  @override
  WindowsAppearanceTheme copyWith({bool? hasBackground}) =>
      WindowsAppearanceTheme(
        hasBackground: hasBackground ?? this.hasBackground,
      );
  @override
  WindowsAppearanceTheme lerp(
    covariant WindowsAppearanceTheme? other,
    double t,
  ) => t < .5 ? this : other ?? this;
}
