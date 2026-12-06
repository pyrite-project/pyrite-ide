import 'dart:async';

import 'package:flutter/material.dart';
import 'package:pyrite_ide/core/services/editor/repl_completion_controller.dart';
import 'package:pyrite_ide/core/services/editor/repl_history_store.dart';

enum ReplInteractionMode {
  unknown,
  prompt,
  continuation,
  submitting,
  passthrough,
}

class ReplInputController extends ChangeNotifier {
  ReplInputController({ReplHistoryStore? store, String deviceBucket = ''})
    : _store = store ?? ReplHistoryStore(),
      _deviceBucket = deviceBucket {
    text.addListener(_onTextChanged);
    // Fire and forget: the first Up-arrow before the file has been read sees an
    // empty history rather than blocking the console on a disk read.
    unawaited(_restoreHistory());
  }

  final TextEditingController text = TextEditingController();
  final ReplHistoryStore _store;

  /// Device this history belongs to — a serial port name or a WebREPL host.
  ///
  /// Empty before a device is connected, in which case nothing is loaded and
  /// nothing is written: an unattached REPL has no commands worth keeping, and
  /// attributing them to some default device would mix them into a real one's
  /// history later.
  String get deviceBucket => _deviceBucket;
  String _deviceBucket;

  final List<String> _history = <String>[];
  ReplInteractionMode _mode = ReplInteractionMode.unknown;
  int? _historyIndex;
  String _historyDraft = '';
  bool _draftInHistory = false;
  bool _restoringHistory = false;

  /// Debounce for the disk write, so holding Up-arrow through a long history
  /// does not rewrite the file once per entry.
  Timer? _saveDebounce;
  static const _saveDelay = Duration(milliseconds: 400);

  /// Points this controller at another device's history.
  ///
  /// The old bucket is written out before the new one is read, so unplugging a
  /// board cannot lose its commands. Swapping in place rather than building a
  /// new controller matters because the console outlives the device switch and
  /// holds this object in a field — a replacement would leave it holding a
  /// disposed notifier.
  Future<void> useDeviceBucket(String bucket) async {
    if (bucket == _deviceBucket) return;
    await flushHistory();
    _deviceBucket = bucket;
    _historyIndex = null;
    _historyDraft = '';
    _draftInHistory = false;
    _history.clear();
    await _restoreHistory(replace: true);
  }

  Future<void> _restoreHistory({bool replace = false}) async {
    if (_deviceBucket.isEmpty) return;
    final entries = await _store.load(_deviceBucket);
    if (entries.isEmpty) return;
    if (replace) {
      _history
        ..clear()
        ..addAll(entries);
    } else {
      // A draft slot may already hold the in-progress line; dropping it here
      // would lose what the user was typing when the load landed.
      _history.insertAll(0, entries);
    }
    if (_history.length > ReplHistoryStore.maxEntriesPerBucket) {
      _history.removeRange(
        0,
        _history.length - ReplHistoryStore.maxEntriesPerBucket,
      );
    }
    // The console reads this controller before it starts listening, so the
    // history is loaded either way; only the notification waits for a listener.
    if (hasListeners) notifyListeners();
  }

  void _scheduleSave() {
    if (deviceBucket.isEmpty) return;
    _saveDebounce?.cancel();
    _saveDebounce = Timer(_saveDelay, () {
      unawaited(
        _store.save(_deviceBucket, List<String>.unmodifiable(_history)),
      );
    });
  }

  ReplInteractionMode get mode => _mode;
  bool get isInlineEditable =>
      _mode == ReplInteractionMode.prompt ||
      _mode == ReplInteractionMode.continuation;
  bool get hasVisibleInput =>
      isInlineEditable || _mode == ReplInteractionMode.passthrough;

  void setMode(ReplInteractionMode mode) {
    if (_mode == mode) return;
    _mode = mode;
    notifyListeners();
  }

  void reset() {
    _mode = ReplInteractionMode.unknown;
    _historyIndex = null;
    _historyDraft = '';
    _draftInHistory = false;
    text.clear();
    notifyListeners();
  }

  String? takeSubmission() {
    final value = text.text;
    if (value.trim().isEmpty) return null;
    _removeDraftHistory();
    if (_history.isEmpty || _history.last != value) {
      _history.add(value);
      if (_history.length > ReplHistoryStore.maxEntriesPerBucket) {
        _history.removeAt(0);
      }
      _scheduleSave();
    }
    _historyIndex = null;
    _historyDraft = '';
    text.clear();
    _mode = ReplInteractionMode.submitting;
    notifyListeners();
    return value;
  }

  bool showPreviousHistory() => _moveHistory(-1);

  bool showNextHistory() => _moveHistory(1);

  void insert(String value) {
    final selection = text.selection;
    final start = selection.start < 0 ? text.text.length : selection.start;
    final end = selection.end < 0 ? start : selection.end;
    text.value = text.value.copyWith(
      text: '${text.text.substring(0, start)}$value${text.text.substring(end)}',
      selection: TextSelection.collapsed(offset: start + value.length),
      composing: TextRange.empty,
    );
  }

  /// The caret a readline command starts from.
  ///
  /// A non-collapsed selection is collapsed to its extent first, because the
  /// extent is the caret the user actually sees; the base offset only records
  /// where the drag began, which may be on either side. Collapsing to the
  /// extent means every command continues from the same point the cursor is
  /// drawn at, even when the selection was made backwards.
  int _collapsedCaret() {
    final selection = text.selection;
    if (selection.extentOffset < 0) return text.text.length;
    return selection.extentOffset.clamp(0, text.text.length);
  }

  /// Start and end offsets of the logical line containing [offset].
  ///
  /// The inline editor holds an entire compound statement, so the line — not
  /// the whole block — is the boundary these commands work against: Ctrl+A at
  /// the end of a continuation line goes to that line's start, not to the
  /// first line of the block.
  (int, int) _lineBounds(int offset) {
    final source = text.text;
    final start = offset <= 0 ? 0 : source.lastIndexOf('\n', offset - 1) + 1;
    final newline = source.indexOf('\n', offset);
    return (start, newline == -1 ? source.length : newline);
  }

  void _setCaret(int offset) {
    final caret = offset.clamp(0, text.text.length);
    final selection = text.selection;
    if (selection.isCollapsed && selection.baseOffset == caret) return;
    text.value = text.value.copyWith(
      selection: TextSelection.collapsed(offset: caret),
      composing: TextRange.empty,
    );
  }

  /// Replaces [start]..[end] with nothing and leaves the caret at [caret].
  void _deleteRange(int start, int end, int caret) {
    text.value = text.value.copyWith(
      text: text.text.replaceRange(start, end, ''),
      selection: TextSelection.collapsed(offset: caret),
      composing: TextRange.empty,
    );
  }

  /// Moves the caret to the start of the current line (Ctrl+A).
  bool moveToLineStart() {
    final caret = _collapsedCaret();
    final (lineStart, _) = _lineBounds(caret);
    _setCaret(lineStart);
    return lineStart != caret;
  }

  /// Moves the caret to the end of the current line (Ctrl+E).
  bool moveToLineEnd() {
    final caret = _collapsedCaret();
    final (_, lineEnd) = _lineBounds(caret);
    _setCaret(lineEnd);
    return lineEnd != caret;
  }

  /// Advances the caret one character (Ctrl+F).
  ///
  /// Surrogate pairs count as one character, otherwise the caret could land
  /// between the halves of an emoji and the next edit would corrupt it.
  bool moveForwardCharacter() {
    final source = text.text;
    final caret = _collapsedCaret();
    if (caret >= source.length) return false;
    var next = caret + 1;
    if (next < source.length && _isLowSurrogate(source.codeUnitAt(next))) {
      next++;
    }
    _setCaret(next);
    return true;
  }

  /// Moves the caret one character back (Ctrl+B).
  bool moveBackwardCharacter() {
    final source = text.text;
    final caret = _collapsedCaret();
    if (caret <= 0) return false;
    var previous = caret - 1;
    if (previous > 0 && _isLowSurrogate(source.codeUnitAt(previous))) {
      previous--;
    }
    _setCaret(previous);
    return true;
  }

  /// Deletes from the caret to the end of the current line (Ctrl+K).
  bool deleteToLineEnd() {
    final caret = _collapsedCaret();
    final (_, lineEnd) = _lineBounds(caret);
    if (caret >= lineEnd) {
      _setCaret(caret);
      return false;
    }
    _deleteRange(caret, lineEnd, caret);
    return true;
  }

  /// Deletes from the start of the current line to the caret (Ctrl+U).
  bool deleteToLineStart() {
    final caret = _collapsedCaret();
    final (lineStart, _) = _lineBounds(caret);
    if (caret <= lineStart) {
      _setCaret(caret);
      return false;
    }
    _deleteRange(lineStart, caret, lineStart);
    return true;
  }

  /// Deletes the word before the caret (Ctrl+W).
  ///
  /// Whitespace between the caret and the previous word goes with it, so
  /// pressing Ctrl+W repeatedly walks back word by word instead of needing an
  /// extra press per gap.
  bool deletePreviousWord() {
    final caret = _collapsedCaret();
    final (lineStart, _) = _lineBounds(caret);
    var start = caret;
    while (start > lineStart && _isSpaceAt(text.text, start - 1)) {
      start--;
    }
    while (start > lineStart && !_isSpaceAt(text.text, start - 1)) {
      start--;
    }
    if (start >= caret) {
      _setCaret(caret);
      return false;
    }
    _deleteRange(start, caret, start);
    return true;
  }

  static bool _isSpaceAt(String source, int index) {
    final unit = source.codeUnitAt(index);
    return unit == 0x20 || unit == 0x09;
  }

  static bool _isLowSurrogate(int unit) => unit >= 0xdc00 && unit <= 0xdfff;

  /// Applies [item] to the buffer, but only while the buffer still matches the
  /// token the item was requested for.
  ///
  /// The item's range belongs to the text as it was when completion was
  /// requested. The popup survives further typing and caret movement, so by
  /// the time the item is accepted that range may no longer cover the token at
  /// the caret. Splicing at the stale offsets would leave everything typed
  /// since the request in place — "pri", then "n", then "print" becomes
  /// "printn" — and a caret moved elsewhere would have its surroundings
  /// overwritten. The token under the caret therefore replaces the carried
  /// range, but only while it still starts where the request did, covers at
  /// least the requested token, and is still a prefix of the chosen item.
  /// Otherwise the request no longer describes what is being typed, and the
  /// completion is dropped rather than guessed.
  void applyCompletion(ReplCompletionItem item) {
    final source = text.text;
    final selection = text.selection;
    final cursor = selection.extentOffset < 0
        ? source.length
        : selection.extentOffset.clamp(0, source.length);
    final requestedStart = item.replaceStart.clamp(0, source.length);
    final requestedEnd = item.replaceEnd.clamp(requestedStart, source.length);
    final current = ReplCompletionContext.fromText(source, cursor);
    if (current.replaceStart != requestedStart ||
        current.replaceEnd - current.replaceStart <
            requestedEnd - requestedStart ||
        !item.label.startsWith(current.token)) {
      return;
    }
    final start = current.replaceStart;
    final nextText = source.replaceRange(
      start,
      current.replaceEnd,
      item.insertText,
    );
    // A snippet carries the argument the user is meant to type over; the
    // selection is what makes it a template rather than finished code. Anything
    // else leaves the caret after the inserted text.
    final snippetStart = item.snippetSelectionStart;
    final snippetEnd = item.snippetSelectionEnd;
    _restoringHistory = true;
    text.value = text.value.copyWith(
      text: nextText,
      selection: snippetStart == null || snippetEnd == null
          ? TextSelection.collapsed(offset: start + item.insertText.length)
          : TextSelection(
              baseOffset: start + snippetStart,
              extentOffset: start + snippetEnd,
            ),
      composing: TextRange.empty,
    );
    _restoringHistory = false;
  }

  bool deleteIndentationUnit({int width = 4}) {
    final selection = text.selection;
    if (!selection.isCollapsed || selection.baseOffset <= 0) return false;
    final offset = selection.baseOffset.clamp(0, text.text.length);
    final lineStart = text.text.lastIndexOf('\n', offset - 1) + 1;
    final prefix = text.text.substring(lineStart, offset);
    if (prefix.isEmpty || prefix.trim().isNotEmpty) return false;

    var start = offset;
    if (text.text[start - 1] == '\t') {
      start--;
    } else {
      var removed = 0;
      while (start > lineStart &&
          removed < width &&
          text.text[start - 1] == ' ') {
        start--;
        removed++;
      }
      if (removed == 0) return false;
    }
    text.value = text.value.copyWith(
      text: text.text.replaceRange(start, offset, ''),
      selection: TextSelection.collapsed(offset: start),
      composing: TextRange.empty,
    );
    return true;
  }

  bool get canSubmit {
    final source = text.text;
    if (source.trim().isEmpty) return false;
    final stripped = source.trimRight();
    if (stripped.endsWith(':') || stripped.endsWith('\\')) return false;
    var round = 0;
    var square = 0;
    var curly = 0;
    var quote = '';
    var triple = false;
    var escaped = false;
    var comment = false;
    for (var i = 0; i < source.length; i++) {
      final char = source[i];
      if (comment) {
        if (char == '\n') comment = false;
        continue;
      }
      if (quote.isNotEmpty) {
        if (triple && source.startsWith('$quote$quote$quote', i)) {
          quote = '';
          triple = false;
          i += 2;
          continue;
        }
        if (escaped) {
          escaped = false;
        } else if (char == '\\') {
          escaped = true;
        } else if (!triple && char == quote) {
          quote = '';
        }
        continue;
      }
      if (char == '#') {
        comment = true;
        continue;
      }
      if (char == "'" || char == '"') {
        quote = char;
        triple = source.startsWith('$char$char$char', i);
        if (triple) i += 2;
      } else if (char == '(') {
        round++;
      } else if (char == ')') {
        round--;
      } else if (char == '[') {
        square++;
      } else if (char == ']') {
        square--;
      } else if (char == '{') {
        curly++;
      } else if (char == '}') {
        curly--;
      }
    }
    if (quote.isNotEmpty || round > 0 || square > 0 || curly > 0) return false;
    final firstLine = source
        .split('\n')
        .map((line) => line.trim())
        .firstWhere(
          (line) => line.isNotEmpty && !line.startsWith('#'),
          orElse: () => '',
        );
    final compound = RegExp(
      r'^(?:async\s+)?(?:if|while|for|with|try|def|class)\b',
    ).hasMatch(firstLine);
    if (compound) {
      final withoutIndent = source.replaceAll(RegExp(r'[ \t]'), '');
      if (!withoutIndent.endsWith('\n\n')) return false;
    }
    return true;
  }

  bool handleEnter() {
    if (canSubmit) return true;
    final selection = text.selection;
    final offset = selection.baseOffset < 0
        ? text.text.length
        : selection.baseOffset;
    final atEnd = selection.isCollapsed && offset == text.text.length;
    final currentLine = text.text.substring(0, offset).split('\n').last;
    if (atEnd && currentLine.trim().isEmpty && text.text.contains('\n')) {
      final trimmed = text.text.replaceFirst(RegExp(r'[ \t]+$'), '');
      text.value = TextEditingValue(
        text: '$trimmed\n',
        selection: TextSelection.collapsed(offset: trimmed.length + 1),
      );
      if (canSubmit) return true;
    }
    insertIndentedNewline();
    return false;
  }

  void insertIndentedNewline() {
    final offset = text.selection.baseOffset < 0
        ? text.text.length
        : text.selection.baseOffset;
    final before = text.text.substring(0, offset);
    final line = before.split('\n').last;
    final indent = RegExp(r'^\s*').firstMatch(line)?.group(0) ?? '';
    final extra = line.trimRight().endsWith(':') ? '    ' : '';
    insert('\n$indent$extra');
  }

  @override
  void dispose() {
    // Unawaited: dispose cannot be async, and the write cannot throw (the
    // store swallows its own errors), so letting it finish in the background
    // loses nothing.
    unawaited(flushHistory());
    text.removeListener(_onTextChanged);
    text.dispose();
    super.dispose();
  }

  void _onTextChanged() {
    if (!_restoringHistory) {
      _historyIndex = null;
      _removeDraftHistory();
    }
    notifyListeners();
  }

  bool _moveHistory(int direction) {
    if (_history.isEmpty || text.selection.isCollapsed == false) return false;
    final rawOffset = text.selection.baseOffset;
    final offset = rawOffset < 0
        ? text.text.length
        : rawOffset.clamp(0, text.text.length);
    final lineStart = offset == 0
        ? 0
        : text.text.lastIndexOf('\n', offset - 1) + 1;
    final lineEnd = text.text.indexOf('\n', offset);
    final end = lineEnd == -1 ? text.text.length : lineEnd;
    if (text.text.contains('\n') &&
        ((direction < 0 && offset != lineStart) ||
            (direction > 0 && offset != end))) {
      return false;
    }
    if (_historyIndex == null) {
      if (direction > 0) return false;
      _historyDraft = text.text;
      _ensureDraftHistory();
      _historyIndex = _history.length > 1 ? _history.length - 2 : 0;
    } else {
      final next = _historyIndex! + direction;
      if (next < 0 || next >= _history.length) return false;
      _historyIndex = next;
    }

    final value = _history[_historyIndex!];
    _restoringHistory = true;
    text.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(
        offset: _draftInHistory && _historyIndex == _history.length - 1
            ? value.length
            : direction < 0
            ? value.length
            : 0,
      ),
    );
    _restoringHistory = false;
    notifyListeners();
    return true;
  }

  void _ensureDraftHistory() {
    if (_draftInHistory) return;
    if (_history.length >= 500) _history.removeAt(0);
    _history.add(_historyDraft);
    _draftInHistory = true;
  }

  void _removeDraftHistory() {
    if (!_draftInHistory) return;
    if (_history.isNotEmpty) _history.removeLast();
    _draftInHistory = false;
  }

  /// Flushes any pending history write.
  ///
  /// Called from [dispose] so the last command survives a quit that happens
  /// inside the debounce window — which is exactly what happens when the user
  /// types a command and immediately closes the IDE.
  Future<void> flushHistory() async {
    _saveDebounce?.cancel();
    _saveDebounce = null;
    if (_deviceBucket.isEmpty) return;
    await _store.save(_deviceBucket, List<String>.unmodifiable(_history));
  }
}

String formatReplSubmissionEcho(String source) {
  final normalized = source.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final lines = normalized.split('\n');
  while (lines.isNotEmpty && lines.last.trim().isEmpty) {
    lines.removeLast();
  }
  if (lines.isEmpty) return '\r\n';
  final echo = StringBuffer(lines.first);
  for (final line in lines.skip(1)) {
    echo.write('\r\n... $line');
  }
  echo.write('\r\n');
  return echo.toString();
}

class ReplPromptTracker {
  ReplPromptTracker({required this.onMode});

  final void Function(ReplInteractionMode mode) onMode;
  String _tail = '';
  String _ansiPending = '';

  void add(String data) {
    final scan = _stripAnsi('$_ansiPending$data');
    _ansiPending = scan.pending;
    final normalized =
        '$_tail'
        '${scan.visible.replaceAll('\r\n', '\n').replaceAll('\r', '\n')}';
    if (RegExp(r'(?:^|\n)>>> ?$').hasMatch(normalized)) {
      _tail = _suffix(normalized);
      onMode(ReplInteractionMode.prompt);
      return;
    }
    if (RegExp(r'(?:^|\n)\.\.\. ?$').hasMatch(normalized)) {
      _tail = _suffix(normalized);
      onMode(ReplInteractionMode.continuation);
      return;
    }
    _tail = _suffix(normalized);
  }

  void reset() {
    _tail = '';
    _ansiPending = '';
    onMode(ReplInteractionMode.unknown);
  }

  String _suffix(String value) =>
      value.length <= 32 ? value : value.substring(value.length - 32);

  _AnsiScanResult _stripAnsi(String value) {
    final visible = StringBuffer();
    var state = 0;
    var pendingStart = -1;
    for (var i = 0; i < value.length; i++) {
      final code = value.codeUnitAt(i);
      if (state == 0) {
        if (code == 0x1b) {
          state = 1;
          pendingStart = i;
        } else {
          visible.writeCharCode(code);
        }
        continue;
      }
      if (state == 1) {
        if (code == 0x5b) {
          state = 2;
        } else if (code == 0x5d) {
          state = 3;
        } else {
          state = 0;
          pendingStart = -1;
        }
        continue;
      }
      if (state == 2) {
        if (code >= 0x40 && code <= 0x7e) {
          state = 0;
          pendingStart = -1;
        }
        continue;
      }
      if (state == 3) {
        if (code == 0x07) {
          state = 0;
          pendingStart = -1;
        } else if (code == 0x1b) {
          state = 4;
        }
        continue;
      }
      if (code == 0x5c) {
        state = 0;
        pendingStart = -1;
      } else {
        state = 3;
      }
    }
    return _AnsiScanResult(
      visible: visible.toString(),
      pending: pendingStart < 0 ? '' : value.substring(pendingStart),
    );
  }
}

class _AnsiScanResult {
  const _AnsiScanResult({required this.visible, required this.pending});

  final String visible;
  final String pending;
}
