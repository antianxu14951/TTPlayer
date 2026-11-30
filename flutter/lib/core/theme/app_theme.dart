/// Material 3 主题构建。
///
/// 色阶不再像 QSS 时代那样手写 800 行样式表，而是从色板种子生成
/// ColorScheme，再在组件主题上做统一微调（圆角 / 间距 / 字体）。
library;
import 'package:flutter/material.dart';

import 'palette.dart';

ThemeData buildAppTheme(Palette p) {
  final scheme = ColorScheme.fromSeed(
    seedColor: AccentTokens.accent,
    brightness: p.materialBrightness,
    primary: AccentTokens.accent,
    onPrimary: AccentTokens.onAccent,
    secondary: AccentTokens.deep,
    surface: p.surface,
    onSurface: p.text,
  );

  final radius = BorderRadius.circular(12);

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: p.bg,
    fontFamilyFallback: const ['Microsoft YaHei UI', 'Microsoft YaHei'],
    splashFactory: InkSparkle.splashFactory,
    dividerTheme: DividerThemeData(color: p.border, thickness: 1, space: 1),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: p.text,
        borderRadius: radius,
      ),
      textStyle: TextStyle(color: p.surface, fontSize: 12),
    ),
    textTheme: TextTheme(
      headlineMedium: TextStyle(
        fontWeight: FontWeight.w700,
        color: p.text,
        letterSpacing: -0.5,
      ),
      titleMedium: TextStyle(fontWeight: FontWeight.w600, color: p.text),
      titleSmall: TextStyle(fontWeight: FontWeight.w600, color: p.text),
      bodyMedium: TextStyle(color: p.text, height: 1.4),
      bodySmall: TextStyle(color: p.textMuted, height: 1.35),
      labelLarge: TextStyle(
        fontWeight: FontWeight.w600,
        color: p.text,
      ),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: p.bg,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: false,
    ),
    cardTheme: CardThemeData(
      color: p.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: p.border),
      ),
      margin: EdgeInsets.zero,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: p.surfaceAlt,
      hintStyle: TextStyle(color: p.textMuted),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      border: OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: radius,
        borderSide: const BorderSide(color: AccentTokens.accent, width: 1.4),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: AccentTokens.accent,
        foregroundColor: AccentTokens.onAccent,
        shape: RoundedRectangleBorder(borderRadius: radius),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: p.text,
        side: BorderSide(color: p.border),
        shape: RoundedRectangleBorder(borderRadius: radius),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(foregroundColor: AccentTokens.accent),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(foregroundColor: p.text),
    ),
    sliderTheme: SliderThemeData(
      activeTrackColor: AccentTokens.accent,
      thumbColor: AccentTokens.accent,
      inactiveTrackColor: p.border,
      trackHeight: 3,
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
    ),
    listTileTheme: ListTileThemeData(
      shape: RoundedRectangleBorder(borderRadius: radius),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: p.surfaceAlt,
      side: BorderSide.none,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
      labelStyle: TextStyle(color: p.text, fontSize: 12),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? AccentTokens.onAccent
            : p.surface,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? AccentTokens.accent
            : p.border,
      ),
      trackOutlineColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? Colors.transparent
            : p.border,
      ),
    ),
    dropdownMenuTheme: DropdownMenuThemeData(
      menuStyle: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(p.surface),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: p.border),
          ),
        ),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: p.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: p.text,
      contentTextStyle: TextStyle(color: p.surface),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: AccentTokens.accent,
      linearTrackColor: Color(0x22F5513A),
    ),
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: WidgetStatePropertyAll(p.border),
      radius: const Radius.circular(999),
      thickness: WidgetStatePropertyAll(6.0),
    ),
    tabBarTheme: TabBarThemeData(
      labelColor: AccentTokens.accent,
      unselectedLabelColor: p.textMuted,
      indicatorColor: AccentTokens.accent,
      dividerColor: p.border,
    ),
  );
}

/// 语义扩展色：QSS 时代的 @@TINT@@ 等令牌在 Flutter 里挂到 ThemeExtension，
/// 避免业务代码里到处 Color(0x...)。
class TTColors extends ThemeExtension<TTColors> {
  const TTColors({
    required this.accent,
    required this.accentDeep,
    required this.accentTint,
    required this.border,
    required this.muted,
    required this.surfaceAlt,
    required this.surfaceHover,
  });

  final Color accent;
  final Color accentDeep;
  final Color accentTint;
  final Color border;
  final Color muted;
  final Color surfaceAlt;
  final Color surfaceHover;

  @override
  TTColors copyWith({
    Color? accent,
    Color? accentDeep,
    Color? accentTint,
    Color? border,
    Color? muted,
    Color? surfaceAlt,
    Color? surfaceHover,
  }) {
    return TTColors(
      accent: accent ?? this.accent,
      accentDeep: accentDeep ?? this.accentDeep,
      accentTint: accentTint ?? this.accentTint,
      border: border ?? this.border,
      muted: muted ?? this.muted,
      surfaceAlt: surfaceAlt ?? this.surfaceAlt,
      surfaceHover: surfaceHover ?? this.surfaceHover,
    );
  }

  @override
  TTColors lerp(TTColors? other, double t) {
    if (other == null) return this;
    return TTColors(
      accent: Color.lerp(accent, other.accent, t)!,
      accentDeep: Color.lerp(accentDeep, other.accentDeep, t)!,
      accentTint: Color.lerp(accentTint, other.accentTint, t)!,
      border: Color.lerp(border, other.border, t)!,
      muted: Color.lerp(muted, other.muted, t)!,
      surfaceAlt: Color.lerp(surfaceAlt, other.surfaceAlt, t)!,
      surfaceHover: Color.lerp(surfaceHover, other.surfaceHover, t)!,
    );
  }
}

/// 从色板构造扩展色。
TTColors ttColorsFrom(Palette p) => TTColors(
      accent: AccentTokens.accent,
      accentDeep: AccentTokens.deep,
      accentTint: AccentTokens.tint,
      border: p.border,
      muted: p.textMuted,
      surfaceAlt: p.surfaceAlt,
      surfaceHover: p.surfaceHover,
    );

/// 便捷取扩展色。
TTColors ttColors(BuildContext context) =>
    Theme.of(context).extension<TTColors>()!;
