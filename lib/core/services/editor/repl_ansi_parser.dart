import 'package:pyrite_ide/core/services/editor/repl_ansi_style.dart';

/// Applies one SGR parameter list to [current].
///
/// [parameters] is the text between `ESC [` and the terminating `m`, for
/// instance `1;31` or `38;5;196`. An empty list (`ESC[m`) means reset, which is
/// what most devices send when they want to return to plain output.
///
/// Unknown codes are ignored rather than resetting the style: SGR is a large
/// space and a sequence the REPL does not model (say, blink or a font choice)
/// must not silently drop the colour that came before it.
ReplAnsiStyle applySgr(ReplAnsiStyle current, String parameters) {
  if (parameters.isEmpty) return ReplAnsiStyle.none;
  final codes = parameters
      .split(';')
      .map((part) => int.tryParse(part) ?? 0)
      .toList(growable: false);
  var style = current;
  var index = 0;
  while (index < codes.length) {
    final code = codes[index];
    switch (code) {
      case 0:
        style = ReplAnsiStyle.none;
      case 1:
        style = style.copyWith(bold: true);
      case 2:
        style = style.copyWith(dim: true);
      case 3:
        style = style.copyWith(italic: true);
      case 4:
        style = style.copyWith(underline: true);
      case 7:
        style = style.copyWith(reverse: true);
      case 8:
        style = style.copyWith(conceal: true);
      case 22:
        style = style.copyWith(bold: false, dim: false);
      case 23:
        style = style.copyWith(italic: false);
      case 24:
        style = style.copyWith(underline: false);
      case 27:
        style = style.copyWith(reverse: false);
      case 28:
        style = style.copyWith(conceal: false);
      case 39:
        style = style.copyWith(foreground: null);
      case 49:
        style = style.copyWith(background: null);
      case >= 30 && <= 37:
        style = style.copyWith(foreground: ReplAnsiColor.palette(code - 30));
      case >= 90 && <= 97:
        style = style.copyWith(
          foreground: ReplAnsiColor.palette(code - 90 + 8),
        );
      case >= 40 && <= 47:
        style = style.copyWith(background: ReplAnsiColor.palette(code - 40));
      case >= 100 && <= 107:
        style = style.copyWith(
          background: ReplAnsiColor.palette(code - 100 + 8),
        );
      case 38 || 48:
        final extended = _extendedColor(codes, index);
        if (extended != null) {
          index += extended.consumed;
          style = code == 38
              ? style.copyWith(foreground: extended.color)
              : style.copyWith(background: extended.color);
        } else {
          // Truncated or unknown extended form: stop here rather than reading
          // its numbers as ordinary codes, which would repaint the text.
          index = codes.length;
        }
      default:
        break;
    }
    index++;
  }
  return style;
}

/// Parses `5;n` or `2;r;g;b` after a 38/48 introducer.
///
/// [consumed] counts the parameters after the introducer, so the caller can
/// skip them instead of reading them again as standalone codes.
({ReplAnsiColor color, int consumed})? _extendedColor(
  List<int> codes,
  int introducer,
) {
  var index = introducer + 1;
  if (index >= codes.length) return null;
  final mode = codes[index];
  index++;
  if (mode == 5) {
    if (index >= codes.length) return null;
    return (color: ReplAnsiColor.palette(codes[index]), consumed: 2);
  }
  if (mode == 2) {
    if (index + 2 >= codes.length) return null;
    return (
      color: ReplAnsiColor.rgb(
        codes[index],
        codes[index + 1],
        codes[index + 2],
      ),
      consumed: 4,
    );
  }
  // A mode the REPL does not model (for example the colon-separated form some
  // emitters use); leave the sequence alone rather than misreading its numbers
  // as top-level codes.
  return null;
}
