import 'dart:ui' show Brightness;

import 'package:flutter/painting.dart';

import 'package:pyrite_ide/core/services/editor/repl_ansi_style.dart';

/// Colour palettes for REPL SGR output.
///
/// The transcript sits on the same dark or light panel the terminal does, and
/// the 16 base colours are exactly the ones that stop being readable when they
/// are borrowed from the other brightness. They therefore come in two sets; the
/// 256-colour cube and truecolor values are absolute, as the device intended
/// them.
const List<Color> _darkAnsiPalette = <Color>[
  Color(0xFF000000),
  Color(0xFFCD3131),
  Color(0xFF0DBC79),
  Color(0xFFE5E510),
  Color(0xFF2472C8),
  Color(0xFFBC3FBC),
  Color(0xFF11A8CD),
  Color(0xFFE5E5E5),
  Color(0xFF666666),
  Color(0xFFF14C4C),
  Color(0xFF23D18B),
  Color(0xFFF5F543),
  Color(0xFF3B8EEA),
  Color(0xFFD670D6),
  Color(0xFF29B8DB),
  Color(0xFFFFFFFF),
];

const List<Color> _lightAnsiPalette = <Color>[
  Color(0xFF000000),
  Color(0xFFCD3131),
  Color(0xFF008000),
  Color(0xFF795E00),
  Color(0xFF0451A5),
  Color(0xFFAF00DB),
  Color(0xFF00838F),
  Color(0xFF666666),
  Color(0xFF767676),
  Color(0xFFE51400),
  Color(0xFF16C60C),
  Color(0xFFB89500),
  Color(0xFF0066BF),
  Color(0xFFBC05BC),
  Color(0xFF0598BC),
  Color(0xFF333333),
];

/// The 16 base SGR colours for [brightness].
List<Color> replAnsiPalette(Brightness brightness) =>
    brightness == Brightness.dark ? _darkAnsiPalette : _lightAnsiPalette;

/// Resolves [color] against [palette], or `null` for "default foreground".
Color? replAnsiColor(ReplAnsiColor? color, List<Color> palette) {
  if (color == null) return null;
  if (color.isRgb) {
    return Color.fromARGB(255, color.red, color.green, color.blue);
  }
  final index = color.index;
  if (index < 0 || index > 255) return null;
  if (index < 16) return palette[index];
  return _xterm256(index);
}

/// The standard xterm 256-colour cube and greyscale ramp.
Color _xterm256(int index) {
  if (index >= 232) {
    final level = 8 + (index - 232) * 10;
    return Color.fromARGB(255, level, level, level);
  }
  final cube = index - 16;
  int channel(int value) => value == 0 ? 0 : 55 + value * 40;
  return Color.fromARGB(
    255,
    channel(cube ~/ 36),
    channel((cube ~/ 6) % 6),
    channel(cube % 6),
  );
}

/// Merges one ANSI run's style onto [base].
///
/// The transcript background is needed for reverse video and conceal, which
/// are defined against the cell's background rather than a fixed colour.
TextStyle replAnsiTextStyle({
  required TextStyle base,
  required ReplAnsiStyle ansi,
  required List<Color> palette,
  required Color background,
}) {
  var foreground = replAnsiColor(ansi.foreground, palette);
  var backgroundOverride = replAnsiColor(ansi.background, palette);
  if (ansi.reverse) {
    final swapped = foreground ?? base.color;
    foreground = backgroundOverride ?? background;
    backgroundOverride = swapped;
  }
  var color = foreground ?? base.color;
  if (ansi.conceal) color = backgroundOverride ?? background;
  // Dimmed text keeps the printed character visible without competing with
  // normal output, which is why it fades rather than disappears.
  if (ansi.dim && color != null) color = color.withValues(alpha: .55);
  return base.copyWith(
    color: color,
    backgroundColor: backgroundOverride,
    fontWeight: ansi.bold ? FontWeight.w700 : null,
    fontStyle: ansi.italic ? FontStyle.italic : null,
    decoration: ansi.underline ? TextDecoration.underline : null,
    decorationColor: ansi.underline ? color : null,
  );
}
