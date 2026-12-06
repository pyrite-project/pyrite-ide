/// One colour a REPL SGR attribute can ask for.
///
/// A SGR colour is deliberately kept as the number the device sent rather than
/// a resolved value: the 16 base colours depend on the active theme, and the
/// palette can only be decided at paint time. Resolving here would freeze the
/// colour of text that was printed before the user switched themes.
class ReplAnsiColor {
  const ReplAnsiColor.palette(this.index) : red = 0, green = 0, blue = 0;

  const ReplAnsiColor.rgb(this.red, this.green, this.blue) : index = -1;

  /// Palette index in 0..255, or -1 when this is a 24-bit colour.
  final int index;
  final int red;
  final int green;
  final int blue;

  bool get isRgb => index < 0;

  @override
  bool operator ==(Object other) =>
      other is ReplAnsiColor &&
      other.index == index &&
      other.red == red &&
      other.green == green &&
      other.blue == blue;

  @override
  int get hashCode => Object.hash(index, red, green, blue);

  @override
  String toString() => isRgb ? 'rgb($red,$green,$blue)' : 'palette($index)';
}

/// The SGR attributes in effect from one point of the transcript onward.
///
/// Immutable and value-equal, so the transcript can merge neighbouring text
/// that shares a style into one run instead of storing a style per character.
class ReplAnsiStyle {
  const ReplAnsiStyle({
    this.foreground,
    this.background,
    this.bold = false,
    this.dim = false,
    this.italic = false,
    this.underline = false,
    this.reverse = false,
    this.conceal = false,
  });

  /// The state after a reset: the output's own colour, no attributes.
  static const ReplAnsiStyle none = ReplAnsiStyle();

  /// `null` means "use the transcript's foreground", which is what SGR 39 asks
  /// for and what makes uncoloured output follow the theme.
  final ReplAnsiColor? foreground;
  final ReplAnsiColor? background;
  final bool bold;
  final bool dim;
  final bool italic;
  final bool underline;
  final bool reverse;
  final bool conceal;

  bool get isPlain =>
      foreground == null &&
      background == null &&
      !bold &&
      !dim &&
      !italic &&
      !underline &&
      !reverse &&
      !conceal;

  /// Copies this style, treating [foreground]/[background] as "clear" when they
  /// are passed explicitly as `null`.
  ///
  /// A plain nullable parameter cannot express both "leave unchanged" and
  /// "clear to default", and SGR 39/49 need the latter; the [_unset] sentinel
  /// keeps the call sites readable.
  ReplAnsiStyle copyWith({
    Object? foreground = _unset,
    Object? background = _unset,
    bool? bold,
    bool? dim,
    bool? italic,
    bool? underline,
    bool? reverse,
    bool? conceal,
  }) {
    return ReplAnsiStyle(
      foreground: identical(foreground, _unset)
          ? this.foreground
          : foreground as ReplAnsiColor?,
      background: identical(background, _unset)
          ? this.background
          : background as ReplAnsiColor?,
      bold: bold ?? this.bold,
      dim: dim ?? this.dim,
      italic: italic ?? this.italic,
      underline: underline ?? this.underline,
      reverse: reverse ?? this.reverse,
      conceal: conceal ?? this.conceal,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ReplAnsiStyle &&
      other.foreground == foreground &&
      other.background == background &&
      other.bold == bold &&
      other.dim == dim &&
      other.italic == italic &&
      other.underline == underline &&
      other.reverse == reverse &&
      other.conceal == conceal;

  @override
  int get hashCode => Object.hash(
    foreground,
    background,
    bold,
    dim,
    italic,
    underline,
    reverse,
    conceal,
  );

  @override
  String toString() =>
      'ReplAnsiStyle(fg: $foreground, bg: $background, '
      'bold: $bold, dim: $dim, italic: $italic, underline: $underline, '
      'reverse: $reverse, conceal: $conceal)';
}

const Object _unset = Object();

/// A stretch of transcript text painted with one style.
///
/// Offsets are absolute into the transcript's plain text — the escape
/// sequences that produced the style are never part of that text — so a run
/// lines up with a selection or a traceback range without any translation.
class ReplAnsiRun {
  const ReplAnsiRun({
    required this.start,
    required this.end,
    required this.style,
  });

  final int start;
  final int end;
  final ReplAnsiStyle style;

  int get length => end - start;

  @override
  String toString() => 'ReplAnsiRun($start..$end, $style)';
}
