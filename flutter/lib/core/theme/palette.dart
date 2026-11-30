/// 四套主题色板 + 朱红点缀。
///
/// 与 PySide6 版 `ui/themes.py` 逐一对应：地面/表面/文字三色变化，
/// 朱红点缀色保持不变，延续「三色规则」（底色 / 墨色 / 朱红）。
import 'package:flutter/material.dart';

/// 朱红点缀色家族 —— 四套主题共用，识别度所在。
class AccentTokens {
  const AccentTokens._();

  static const accent = Color(0xFFF5513A);
  static const deep = Color(0xFFD63A24);
  static const onAccent = Color(0xFFFFFFFF);
  static const tint = Color(0x1AF5513A);
  static const tintStrong = Color(0x33F5513A);
}

/// 单套主题的全部色令牌。
@immutable
class Palette {
  const Palette({
    required this.id,
    required this.name,
    required this.bg,
    required this.surface,
    required this.surfaceAlt,
    required this.surfaceHover,
    required this.border,
    required this.text,
    required this.textMuted,
    required this.brightness,
  });

  final String id;
  final String name;

  /// 页面底色（画布）。
  final Color bg;

  /// 卡片 / 面板表面色。
  final Color surface;

  /// 次级表面（侧栏、输入框底）。
  final Color surfaceAlt;

  /// 悬停态表面。
  final Color surfaceHover;

  final Color border;
  final Color text;
  final Color textMuted;
  final Brightness brightness;

  Brightness get materialBrightness =>
      brightness == Brightness.dark ? Brightness.dark : Brightness.light;
}

const List<Palette> kPalettes = [
  Palette(
    id: 'daylight',
    name: '暖白晨光',
    bg: Color(0xFFF7F4EE),
    surface: Color(0xFFFFFFFF),
    surfaceAlt: Color(0xFFF1EDE4),
    surfaceHover: Color(0xFFEAE5D9),
    border: Color(0xFFE3DDD0),
    text: Color(0xFF1E2333),
    textMuted: Color(0xFF8A8FA0),
    brightness: Brightness.light,
  ),
  Palette(
    id: 'midnight',
    name: '墨蓝夜曲',
    bg: Color(0xFF10131E),
    surface: Color(0xFF1B2030),
    surfaceAlt: Color(0xFF161B29),
    surfaceHover: Color(0xFF232B40),
    border: Color(0xFF2A3145),
    text: Color(0xFFEDEAE2),
    textMuted: Color(0xFF8B90A3),
    brightness: Brightness.dark,
  ),
  Palette(
    id: 'creamy',
    name: '奶油胶片',
    bg: Color(0xFFF1E5CD),
    surface: Color(0xFFFDF7E8),
    surfaceAlt: Color(0xFFEADCBE),
    surfaceHover: Color(0xFFE3D2AE),
    border: Color(0xFFDCCDA9),
    text: Color(0xFF33281A),
    textMuted: Color(0xFF96875F),
    brightness: Brightness.light,
  ),
  Palette(
    id: 'mist',
    name: '薄雾清晨',
    bg: Color(0xFFF4F6F8),
    surface: Color(0xFFFFFFFF),
    surfaceAlt: Color(0xFFEBF0F4),
    surfaceHover: Color(0xFFDFE8EF),
    border: Color(0xFFD9E1E8),
    text: Color(0xFF2E3A4B),
    textMuted: Color(0xFF8A97A6),
    brightness: Brightness.light,
  ),
];

Palette paletteById(String id) {
  for (final p in kPalettes) {
    if (p.id == id) return p;
  }
  return kPalettes.first;
}
