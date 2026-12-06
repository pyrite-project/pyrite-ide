import 'package:flutter/foundation.dart';
import 'package:pyrite_ide/core/services/editor/repl_ansi_parser.dart';
import 'package:pyrite_ide/core/services/editor/repl_ansi_style.dart';

/// Incremental, display-oriented transcript for the interactive REPL.
///
/// The device protocol is handled before this layer. This buffer only turns
/// terminal-like text controls into a stable document that Flutter can lay out
/// and select without a second terminal grid.
///
/// The buffer keeps at most [maxLines] lines. A program that prints in a loop
/// would otherwise grow this list — and the `text` built from it — without
/// bound for as long as it runs, turning a long `while True: print(...)`
/// session into a memory leak the user never asked for. Dropping the oldest
/// lines is what a terminal does with its scrollback: the visible tail stays
/// correct and the head is expendable.
///
/// SGR colouring is stored as runs of text per line rather than as a style per
/// character. A coloured `while True: print(...)` is the same loop that makes
/// the line cap necessary, so the style storage has to be bounded by that cap
/// too: dropping a line drops its runs with it, and a run covers however many
/// characters shared one style. The escape sequences themselves never enter
/// the text, which is what keeps every offset the selection and traceback code
/// holds valid.
class ReplTranscriptController extends ChangeNotifier {
  ReplTranscriptController({this.maxLines = defaultMaxLines})
    : assert(maxLines > 0);

  /// Lines retained in the transcript before the oldest are dropped.
  ///
  /// 5000 lines is far more than a user scrolls through by hand and small
  /// enough that the joined string stays cheap to build.
  static const int defaultMaxLines = 5000;

  final int maxLines;

  final List<_TranscriptLine> _lines = <_TranscriptLine>[_TranscriptLine()];
  int _ansiState = 0;
  String _ansiParameters = '';
  ReplAnsiStyle _style = ReplAnsiStyle.none;
  bool _pendingCarriageReturn = false;
  _TranscriptLine? _carriageReturnOriginalLine;
  bool _changed = false;
  int _droppedLines = 0;
  List<ReplAnsiRun>? _runCache;

  /// How many lines were dropped from the head since the last [clear].
  ///
  /// Callers that map a transcript offset back onto device output — the
  /// traceback link taps do this — need to know the document shifted.
  int get droppedLines => _droppedLines;

  String get text {
    final buffer = StringBuffer(_lines.first.text);
    for (var index = 1; index < _lines.length; index++) {
      buffer
        ..write('\n')
        ..write(_lines[index].text);
    }
    return buffer.toString();
  }

  bool get isEmpty => _lines.length == 1 && _lines.first.text.isEmpty;

  int get lineCount => _lines.length;

  /// Every styled stretch of the transcript, in absolute offsets into [text].
  ///
  /// Runs are sorted and disjoint, and are rebuilt only after the transcript
  /// changed: the view asks for them on every rebuild (hover, selection,
  /// scroll), which is far more often than output arrives.
  List<ReplAnsiRun> get ansiRuns {
    final cached = _runCache;
    if (cached != null) return cached;
    final runs = <ReplAnsiRun>[];
    var offset = 0;
    for (final line in _lines) {
      for (final run in line.runs) {
        runs.add(
          ReplAnsiRun(
            start: offset + run.start,
            end: offset + run.end,
            style: run.style,
          ),
        );
      }
      // The newline joining this line to the next one is part of [text] even
      // though it lives in no line, so every offset after it shifts by one.
      offset += line.text.length + 1;
    }
    return _runCache = List<ReplAnsiRun>.unmodifiable(runs);
  }

  void append(String data) {
    if (data.isEmpty) return;
    for (final rune in data.runes) {
      _appendRune(rune);
    }
    _trimToLimit();
    if (_changed) {
      _changed = false;
      _runCache = null;
      notifyListeners();
    }
  }

  void clear() {
    _lines
      ..clear()
      ..add(_TranscriptLine());
    _ansiState = 0;
    _ansiParameters = '';
    _style = ReplAnsiStyle.none;
    _pendingCarriageReturn = false;
    _carriageReturnOriginalLine = null;
    _runCache = null;
    _droppedLines = 0;
    notifyListeners();
  }

  /// Drops the oldest lines once the buffer is over [maxLines].
  ///
  /// At least one line is kept: the last entry is the live line being typed,
  /// and removing it would make the next append write to a line that no
  /// longer exists.
  void _trimToLimit() {
    final excess = _lines.length - maxLines;
    if (excess <= 0) return;
    _lines.removeRange(0, excess);
    _droppedLines += excess;
    // Every absolute run offset moved, even though no text was appended.
    _runCache = null;
  }

  void _appendRune(int rune) {
    if (_pendingCarriageReturn) {
      _pendingCarriageReturn = false;
      if (rune == 0x0a) {
        // CRLF is a line break, not a rewrite: put back the line the CR
        // cleared before opening the next one.
        _lines[_lines.length - 1] =
            _carriageReturnOriginalLine ?? _TranscriptLine();
        _carriageReturnOriginalLine = null;
        _lines.add(_TranscriptLine());
        _changed = true;
        return;
      }
      _carriageReturnOriginalLine = null;
    }

    if (_ansiState != 0) {
      _consumeAnsiRune(rune);
      return;
    }

    switch (rune) {
      case 0x1b: // ESC
        _ansiState = 1;
        _ansiParameters = '';
        return;
      case 0x0a: // LF
        _lines.add(_TranscriptLine());
        _changed = true;
        return;
      case 0x0d: // CR: wait to distinguish CRLF from a line rewrite.
        if (!_pendingCarriageReturn) {
          _carriageReturnOriginalLine = _lines.last;
        }
        if (_lines.last.text.isNotEmpty) {
          _lines[_lines.length - 1] = _TranscriptLine();
          _changed = true;
        }
        _pendingCarriageReturn = true;
        return;
      case 0x08: // BS
        if (_lines.last.removeLastRune()) _changed = true;
        return;
      case 0x07: // BEL
      case 0x00: // NUL
        return;
    }

    if (rune >= 0x20 || rune == 0x09) {
      _lines.last.write(String.fromCharCode(rune), _style);
      _changed = true;
    }
  }

  void _consumeAnsiRune(int rune) {
    if (_ansiState == 1) {
      if (rune == 0x5b) {
        _ansiState = 2; // CSI
        _ansiParameters = '';
      } else if (rune == 0x5d) {
        _ansiState = 3; // OSC
      } else {
        _ansiState = 0;
      }
      return;
    }

    if (_ansiState == 2) {
      if (rune >= 0x40 && rune <= 0x7e) {
        // SGR is the only control sequence this transcript can honour: it
        // changes how following text is painted. Cursor moves, erases and
        // private modes still need a real terminal grid, so they are dropped
        // exactly as before.
        if (rune == 0x6d) {
          _style = applySgr(_style, _ansiParameters);
        }
        _ansiState = 0;
        _ansiParameters = '';
      } else {
        _ansiParameters += String.fromCharCode(rune);
      }
      return;
    }

    // OSC sequences terminate with BEL or ESC followed by '\\'.
    if (rune == 0x07) {
      _ansiState = 0;
    } else if (rune == 0x1b) {
      _ansiState = 4;
    } else if (_ansiState == 4 && rune == 0x5c) {
      _ansiState = 0;
    }
  }
}

/// One transcript line: its visible text and the styled spans inside it.
///
/// Run offsets are line-local here and only become absolute in
/// [ReplTranscriptController.ansiRuns], so trimming the head of the buffer does
/// not have to rewrite any stored offset.
class _TranscriptLine {
  String text = '';
  final List<_LineRun> runs = <_LineRun>[];

  void write(String value, ReplAnsiStyle style) {
    final start = text.length;
    text += value;
    if (style.isPlain) return;
    final end = text.length;
    if (runs.isNotEmpty && runs.last.end == start && runs.last.style == style) {
      // A run per style change, not per character: a coloured loop would
      // otherwise allocate one object per printed character.
      runs.last.end = end;
      return;
    }
    runs.add(_LineRun(start, end, style));
  }

  /// Removes the last rune and trims the runs that covered it.
  bool removeLastRune() {
    if (text.isEmpty) return false;
    final runes = text.runes.toList(growable: false);
    text = String.fromCharCodes(runes.take(runes.length - 1));
    final length = text.length;
    while (runs.isNotEmpty && runs.last.start >= length) {
      runs.removeLast();
    }
    if (runs.isNotEmpty && runs.last.end > length) {
      runs.last.end = length;
    }
    return true;
  }
}

class _LineRun {
  _LineRun(this.start, this.end, this.style);

  final int start;
  int end;
  final ReplAnsiStyle style;
}
