// ignore: deprecated_member_use
import 'package:flutter/material.dart';

class AppTheme {
  static const background = Color(0xff080b10);
  static const surface = Color(0xff111622);
  static const border = Color(0xff1e293b);
  static const emerald = Color(0xff00e676);
  static const amber = Color(0xffffb300);
  static const crimson = Color(0xffff3d57);
  static const cyan = Color(0xff00d2ff);
  static const violet = Color(0xff7c4dff);

  static ThemeData get dark {
    final base = ThemeData(
      brightness: Brightness.dark,
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(
        seedColor: cyan,
        brightness: Brightness.dark,
        surface: surface,
      ).copyWith(
        primary: cyan,
        secondary: emerald,
        error: crimson,
        surface: surface,
        onSurface: const Color(0xfff2f5fa),
      ),
      scaffoldBackgroundColor: background,
      cardTheme: const CardThemeData(
        color: surface,
        margin: EdgeInsets.zero,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(20)),
          side: BorderSide(color: border),
        ),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: background,
        foregroundColor: Color(0xfff2f5fa),
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: surface,
        indicatorColor: cyan.withAlpha(30),
        elevation: 0,
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => TextStyle(
            fontSize: 11,
            fontWeight: states.contains(WidgetState.selected)
                ? FontWeight.w700
                : FontWeight.w500,
            color: states.contains(WidgetState.selected)
                ? cyan
                : const Color(0xff8994a6),
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surface,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: cyan, width: 1.4),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: surface,
        selectedColor: cyan.withAlpha(32),
        side: const BorderSide(color: border),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      ),
    );
    final text = base.textTheme;
    TextStyle? numeric(TextStyle? style) =>
        style?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
    return base.copyWith(
      textTheme: text.copyWith(
        displayLarge: numeric(text.displayLarge),
        displayMedium: numeric(text.displayMedium),
        displaySmall: numeric(text.displaySmall),
        headlineLarge: numeric(text.headlineLarge),
        headlineMedium: numeric(text.headlineMedium),
        headlineSmall: numeric(text.headlineSmall),
        titleLarge: numeric(text.titleLarge),
        titleMedium: numeric(text.titleMedium),
        titleSmall: numeric(text.titleSmall),
        bodyLarge: numeric(text.bodyLarge),
        bodyMedium: numeric(text.bodyMedium),
        bodySmall: numeric(text.bodySmall),
        labelLarge: numeric(text.labelLarge),
        labelMedium: numeric(text.labelMedium),
        labelSmall: numeric(text.labelSmall),
      ),
    );
  }
}
