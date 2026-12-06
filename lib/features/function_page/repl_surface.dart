import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;
import 'package:pyrite_ide/core/constants/corner_radius.dart';
import 'package:pyrite_ide/core/constants/selection.dart';
import 'package:pyrite_ide/core/models/editor.dart';
import 'package:pyrite_ide/core/services/editor/editor_controller_provider.dart';
import 'package:pyrite_ide/core/services/editor/editor_split.dart';
import 'package:pyrite_ide/core/services/editor/repl_ansi_palette.dart';
import 'package:pyrite_ide/core/services/editor/repl_completion_controller.dart';
import 'package:pyrite_ide/core/services/editor/repl_input_controller.dart';
import 'package:pyrite_ide/core/services/editor/repl_lsp_completion_source.dart';
import 'package:pyrite_ide/core/services/editor/repl_traceback_frames.dart';
import 'package:pyrite_ide/core/services/editor/repl_transcript_controller.dart';
import 'package:pyrite_ide/core/services/editor/tabbed_view_controller_provider.dart';
import 'package:pyrite_ide/core/services/editor/terminal.dart';
import 'package:pyrite_ide/core/services/file/board_backend.dart'
    show BoardFileOps, getLocalFile;
import 'package:pyrite_ide/core/services/file/board_provider.dart';
import 'package:pyrite_ide/core/services/serial/active_device_provider.dart';
import 'package:pyrite_ide/core/services/serial/base_usb_serial.dart';
import 'package:pyrite_ide/core/services/serial/device_executor.dart';
import 'package:pyrite_ide/core/services/serial/serial_provider.dart';
import 'package:pyrite_ide/core/services/serial/web_repl_provider.dart';
import 'package:pyrite_ide/core/services/settings.dart';
import 'package:pyrite_ide/core/services/status_bar/running_operation_provider.dart';
import 'package:pyrite_ide/features/edit_core/lsp_location_dialog.dart';
import 'package:pyrite_ide/features/terminal/terminal_context_menu.dart';

/// Input history is bucketed per device: the label of the attached board, or
/// empty when nothing is attached.
final replDeviceBucketProvider = Provider<String>((ref) {
  return ref.watch(activeDeviceLabelProvider) ?? '';
});

final replInputControllerProvider = Provider<ReplInputController>((ref) {
  final controller = ReplInputController(
    deviceBucket: ref.read(replDeviceBucketProvider),
  );
  // The bucket is swapped inside the controller rather than by rebuilding it.
  // The REPL surface reads this provider once and keeps the controller in a
  // field, and it survives a device switch — a new instance here would leave
  // the console holding a disposed notifier.
  ref.listen(replDeviceBucketProvider, (_, next) {
    unawaited(controller.useDeviceBucket(next));
  });
  ref.onDispose(controller.dispose);
  return controller;
});

final replTranscriptControllerProvider = Provider<ReplTranscriptController>((
  ref,
) {
  final controller = ReplTranscriptController();
  ref.onDispose(controller.dispose);
  return controller;
});

/// Default scrollbar thickness, mirroring the private constant the framework's
/// scrollbar uses when the theme does not set one.
const double _fallbackScrollbarThickness = 8;

/// The device path a traceback's [file] names.
///
/// MicroPython prints the path the interpreter ran the file from, which can be
/// absolute (`/lib/x.py`, since `/lib` is on the default `sys.path` of boards
/// such as the ESP32) or bare (`main.py`). Device paths are always rooted and
/// use a single leading separator, so every spelling has to be mapped onto
/// that one form before the device and the local mirror are asked about it.
@visibleForTesting
String boardPathForTracebackFile(String file) =>
    BoardFileOps.normalizePath(file);

class ReplSurface extends ConsumerStatefulWidget {
  const ReplSurface({
    super.key,
    required this.backgroundColor,
    required this.foregroundColor,
    required this.textStyle,
  });

  final Color backgroundColor;
  final Color foregroundColor;
  final TextStyle textStyle;

  @override
  ConsumerState<ReplSurface> createState() => _ReplSurfaceState();
}

class _ReplSurfaceState extends ConsumerState<ReplSurface> {
  final _focusNode = FocusNode(debugLabel: 'repl-input');
  final _scrollController = ScrollController();

  /// The transcript's scroll viewport, used to keep a drag inside what the user
  /// can actually see.
  final _transcriptViewportKey = GlobalKey();
  final _inputBlockKey = GlobalKey();
  final _editableTextKey = GlobalKey<EditableTextState>();

  /// The transcript's [Text.rich], so a tap can be mapped back to a text
  /// offset through its [RenderParagraph].
  final _transcriptTextKey = GlobalKey();
  final _completionLayerLink = LayerLink();

  late final ReplInputController _input;
  late final ReplTranscriptController _transcript;
  late final ReplPromptTracker _tracker;
  late final ReplCompletionController _completion;
  late final ReplLspCompletionSource _lspCompletion;
  late final ReplSignatureController _signature;
  late final void Function(String) _inputSink;
  late final void Function(String) _deviceOutputSink;
  late final void Function() _runStartedSink;
  late final void Function() _runFinishedSink;
  void Function(String)? _previousOutput;
  void Function(String)? _previousDeviceOutputSink;
  void Function()? _previousClearSink;
  void Function()? _previousRunStartedSink;
  void Function()? _previousRunFinishedSink;
  String? _selectedOutput;

  /// The transcript's selection, held as text offsets.
  ///
  /// Offsets, not a painted range: the highlight has to survive scrolling, a
  /// resize, and new output arriving below it. The REPL paints the highlight
  /// itself (see [_TranscriptSelectionPainter]) because `SelectionArea` clamps
  /// a drag that leaves the paragraph to the paragraph's corners, which turns a
  /// near-miss at the top edge into "select everything from the first line".
  TextSelection? _transcriptSelection;
  bool _draggingTranscript = false;

  /// Last primary press on the transcript, for double-click word selection.
  ({DateTime at, Offset position})? _lastTranscriptTap;

  /// Whether the pointer rests on a traceback frame's link, which swaps the
  /// transcript cursor from the caret to the click hand.
  bool _hoveringTracebackFrame = false;

  /// Traceback frame ranges memoised for pointer hit-testing, `null` when the
  /// transcript has changed since the last scan.
  List<TracebackFrameRange>? _transcriptFrameRangeCache;
  String _promptFilterPending = '';
  int _displayAnsiState = 0;
  String _displayAnsiParameters = '';
  bool _displayAtLineStart = true;
  bool _managedOutputAtLineStart = true;
  bool _hasClaimedInitialFocus = false;
  String? _activePrompt;
  String? _pendingDeviceEcho;
  double? _focusScrollAnchor;
  Timer? _focusScrollTimer;

  /// How long the transcript holds its offset after the input takes focus.
  ///
  /// Long enough to cover the `bringIntoView` scroll that follows a focus
  /// request, short enough that a click never feels like it locks the panel.
  static const Duration _focusScrollHold = Duration(milliseconds: 200);
  OverlayEntry? _completionOverlay;
  OverlayEntry? _signatureOverlay;
  Timer? _completionDebounce;
  Timer? _signatureDebounce;
  String _lastInputText = '';
  String _observedInputText = '';
  TextSelection _observedInputSelection = const TextSelection.collapsed(
    offset: -1,
  );
  final Map<String, List<String>> _runtimeCompletionCache = {};
  Rect? _caretRectInTarget;
  bool _completionOpensAbove = false;

  @override
  void initState() {
    super.initState();
    _input = ref.read(replInputControllerProvider);
    _transcript = ref.read(replTranscriptControllerProvider);
    _tracker = ReplPromptTracker(onMode: _onPromptMode);
    _lspCompletion = ReplLspCompletionSource(
      currentController: () => ref
          .read(editorControllerMapProvider.notifier)
          .getSelectedController(),
    );
    _signature = ReplSignatureController(provider: _provideSignatureHint);
    _signature.addListener(_syncSignatureOverlay);
    _completion = ReplCompletionController(provider: _provideCompletionItems);
    _completion.addListener(_syncCompletionOverlay);
    _observedInputText = _input.text.text;
    _observedInputSelection = _input.text.selection;
    _input.text.addListener(_handleInputValueChanged);
    _transcript.addListener(_handleTranscriptUpdated);
    _scrollController.addListener(_keepFocusScrollPosition);
    _inputSink = _sendInput;
    _deviceOutputSink = _handleDeviceOutput;
    _runStartedSink = _handleExternalRunStarted;
    _runFinishedSink = _handleExternalRunFinished;
    _previousOutput = repl.onOutput;
    _previousDeviceOutputSink = replOutputSink;
    _previousClearSink = replClearSink;
    _previousRunStartedSink = replRunStartedSink;
    _previousRunFinishedSink = replRunFinishedSink;
    repl.onOutput = _inputSink;
    replInputSink = _inputSink;
    replOutputSink = _deviceOutputSink;
    replClearSink = _clearTranscript;
    replRunStartedSink = _runStartedSink;
    replRunFinishedSink = _runFinishedSink;
    ref.listenManual(serialProvider, (_, _) => _syncConnection());
    ref.listenManual(webReplProvider, (_, _) => _syncConnection());
  }

  @override
  void dispose() {
    if (repl.onOutput == _inputSink) repl.onOutput = _previousOutput;
    if (replInputSink == _inputSink) replInputSink = null;
    if (replOutputSink == _deviceOutputSink) {
      replOutputSink = _previousDeviceOutputSink;
    }
    if (replClearSink == _clearTranscript) replClearSink = _previousClearSink;
    if (replRunStartedSink == _runStartedSink) {
      replRunStartedSink = _previousRunStartedSink;
    }
    if (replRunFinishedSink == _runFinishedSink) {
      replRunFinishedSink = _previousRunFinishedSink;
    }
    _transcript.removeListener(_handleTranscriptUpdated);
    _input.text.removeListener(_handleInputValueChanged);
    _scrollController.removeListener(_keepFocusScrollPosition);
    _focusScrollTimer?.cancel();
    _completion.removeListener(_syncCompletionOverlay);
    _completionDebounce?.cancel();
    _signature.removeListener(_syncSignatureOverlay);
    _signatureDebounce?.cancel();
    _completionOverlay?.remove();
    _completionOverlay = null;
    _signatureOverlay?.remove();
    _signatureOverlay = null;
    _completion.dispose();
    _signature.dispose();
    _lspCompletion.dispose();
    _focusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox.expand(
      child: AnimatedBuilder(
        animation: Listenable.merge(<Listenable>[
          _input,
          _transcript,
          _completion,
        ]),
        builder: (context, _) {
          return Container(
            key: const ValueKey('repl-background'),
            color: widget.backgroundColor,
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: _handleSurfacePointerDown,
              child: LayoutBuilder(
                builder: (context, _) {
                  final inputVisible = _input.hasVisibleInput;
                  return NotificationListener<ScrollNotification>(
                    onNotification: _handleScrollNotification,
                    child: Scrollbar(
                      controller: _scrollController,
                      child: SingleChildScrollView(
                        key: _transcriptViewportKey,
                        controller: _scrollController,
                        padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (!_transcript.isEmpty) _buildTranscript(context),
                            _buildInputBlock(context, visible: inputVisible),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildTranscript(BuildContext context) {
    final outputStyle = _outputStyle();
    final promptStyle = _promptStyle(context);
    final scheme = Theme.of(context).colorScheme;
    // The frame's link styling invites the click; the cursor is what confirms
    // it under the pointer, so it becomes the click hand exactly where a tap
    // would jump. A `TextSpan.mouseCursor` cannot do this: a plain paragraph
    // never resolves span cursors without a recognizer, which the span builder
    // deliberately avoids.
    return MouseRegion(
      key: const ValueKey('repl-transcript-region'),
      cursor: _hoveringTracebackFrame
          ? SystemMouseCursors.click
          : SystemMouseCursors.text,
      onHover: _handleTranscriptHover,
      onExit: _handleTranscriptHoverExit,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _handleTranscriptPointerDown,
        onPointerMove: _handleTranscriptPointerMove,
        onPointerUp: _handleTranscriptPointerUp,
        onPointerCancel: _handleTranscriptPointerUp,
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTapUp: _handleTranscriptTap,
          onSecondaryTapUp: _showTranscriptContextMenu,
          child: CustomPaint(
            // Painted behind the text, in the paragraph's own coordinates, so
            // the highlight scrolls with the transcript without bookkeeping.
            painter: _TranscriptSelectionPainter(
              textKey: _transcriptTextKey,
              selection: _transcriptSelection,
              textLength: _transcript.text.length,
              color: AppSelection.text(scheme),
            ),
            child: Text.rich(
              _buildTranscriptSpan(
                outputStyle,
                promptStyle,
                TextStyle(
                  // A link-coloured, underlined file:line is the affordance
                  // that says this is clickable, and a traceback is exactly
                  // where the user is looking when they want to go there.
                  color: scheme.primary,
                  decoration: TextDecoration.underline,
                  decorationColor: scheme.primary.withValues(alpha: .5),
                ),
              ),
              key: _transcriptTextKey,
              softWrap: true,
            ),
          ),
        ),
      ),
    );
  }

  /// Whether [kind] is a pointer that selects text instead of scrolling it.
  ///
  /// Mirrors Flutter's own rule for `SelectableRegion`: a finger drag belongs to
  /// the scroll view, a mouse or pen drag selects.
  static bool _selectsWithPointer(PointerDeviceKind kind) =>
      kind == PointerDeviceKind.mouse ||
      kind == PointerDeviceKind.stylus ||
      kind == PointerDeviceKind.invertedStylus;

  /// Text offset under [globalPosition], clamped to the visible viewport.
  ///
  /// Clamping is the point of this method: without it a drag that overshoots the
  /// panel maps onto content that is scrolled out of sight, and the selection
  /// silently grows to cover text the user cannot see.
  int? _transcriptOffsetAt(Offset globalPosition) {
    final paragraph = _transcriptTextKey.currentContext?.findRenderObject();
    if (paragraph is! RenderParagraph) return null;
    var position = globalPosition;
    final viewport = _transcriptViewportKey.currentContext?.findRenderObject();
    if (viewport is RenderBox && viewport.hasSize) {
      final rect = viewport.localToGlobal(Offset.zero) & viewport.size;
      position = Offset(position.dx, position.dy.clamp(rect.top, rect.bottom));
    }
    final local = paragraph.globalToLocal(position);
    final length = _transcript.text.length;
    return paragraph.getPositionForOffset(local).offset.clamp(0, length);
  }

  void _handleTranscriptPointerDown(PointerDownEvent event) {
    if (event.buttons != kPrimaryButton) return;
    if (!_selectsWithPointer(event.kind)) return;
    // The scrollbar overlaps the transcript, so a press on the thumb would
    // otherwise begin a selection drag instead of scrolling.
    if (_isOnScrollbar(event.position)) return;
    final offset = _transcriptOffsetAt(event.position);
    if (offset == null) return;
    final now = DateTime.now();
    final last = _lastTranscriptTap;
    final isDoubleTap =
        last != null &&
        now.difference(last.at) < const Duration(milliseconds: 400) &&
        (last.position - event.position).distance < 8;
    _lastTranscriptTap = (at: now, position: event.position);
    if (isDoubleTap) {
      // Double-click selects the word under the pointer, the same affordance a
      // text field offers; the drag below would otherwise collapse it again.
      final word = _transcriptWordRangeAt(offset);
      _draggingTranscript = false;
      if (word != null) {
        _setTranscriptSelection(
          TextSelection(baseOffset: word.$1, extentOffset: word.$2),
        );
      }
      return;
    }
    _draggingTranscript = true;
    _setTranscriptSelection(TextSelection.collapsed(offset: offset));
  }

  /// Word boundaries around [offset], or `null` when the offset sits between
  /// words and has nothing to select.
  (int, int)? _transcriptWordRangeAt(int offset) {
    final paragraph = _transcriptTextKey.currentContext?.findRenderObject();
    if (paragraph is! RenderParagraph) return null;
    final word = paragraph.getWordBoundary(TextPosition(offset: offset));
    if (word.start == word.end) return null;
    return (word.start, word.end);
  }

  void _handleTranscriptPointerMove(PointerMoveEvent event) {
    if (!_draggingTranscript) return;
    if (event.buttons != kPrimaryButton) {
      _endTranscriptDrag();
      return;
    }
    final offset = _transcriptOffsetAt(event.position);
    if (offset == null) return;
    final base = _transcriptSelection?.baseOffset ?? offset;
    _setTranscriptSelection(
      TextSelection(baseOffset: base, extentOffset: offset),
    );
  }

  void _handleTranscriptPointerUp(PointerEvent _) => _endTranscriptDrag();

  void _endTranscriptDrag() {
    if (!_draggingTranscript) return;
    _draggingTranscript = false;
    // A press that never moved leaves nothing to copy; drop it so the menu does
    // not offer "copy" for an empty range.
    if (_transcriptSelection?.isCollapsed ?? true) {
      _setTranscriptSelection(null);
    }
  }

  /// Stores [selection] (clamped to the current transcript) and republishes the
  /// selected text for the menu and Ctrl+C.
  void _setTranscriptSelection(TextSelection? selection) {
    if (!mounted) return;
    final text = _transcript.text;
    final normalized = selection == null
        ? null
        : TextSelection(
            baseOffset: selection.baseOffset.clamp(0, text.length),
            extentOffset: selection.extentOffset.clamp(0, text.length),
          );
    final value = normalized == null || normalized.isCollapsed
        ? null
        : text.substring(normalized.start, normalized.end);
    // The transcript is one huge paragraph: rebuilding it for a pointer move
    // that stays inside the same character would cost a full re-layout.
    if (normalized == _transcriptSelection && value == _selectedOutput) return;
    setState(() {
      _transcriptSelection = normalized;
      _selectedOutput = value;
    });
  }

  void _selectAllTranscript() {
    final text = _transcript.text;
    if (text.isEmpty) return;
    _setTranscriptSelection(
      TextSelection(baseOffset: 0, extentOffset: text.length),
    );
  }

  /// Resolves a tap in the transcript to a traceback frame, if it landed on
  /// one.
  ///
  /// Position is mapped back to a text offset through the paragraph rather than
  /// through a per-span recognizer, because a recognizer would be rebuilt on
  /// every transcript append and would have to be disposed each time. With
  /// wrapping on, a tap can land at the same vertical position on any of the
  /// visual lines, so the paragraph — not the widget — is the authority.
  void _handleTranscriptTap(TapUpDetails details) {
    final renderObject = _transcriptTextKey.currentContext?.findRenderObject();
    if (renderObject is! RenderParagraph) return;
    final position = renderObject.getPositionForOffset(details.localPosition);
    final offset = position.offset;
    for (final range in _transcriptFrameRanges()) {
      if (offset < range.start || offset > range.end) continue;
      _openTracebackFrame(range.frame);
      return;
    }
  }

  /// Drops the memoised traceback frame ranges so the next pointer event scans
  /// the transcript it actually lands on.
  void _handleTranscriptUpdated() {
    _transcriptFrameRangeCache = null;
  }

  /// Traceback frame ranges for the current transcript, scanned at most once
  /// per transcript change.
  ///
  /// Pointer events ask for these offsets far more often than the transcript
  /// changes — every hover wiggle re-asks whether it rests on a frame, and each
  /// ask would otherwise re-join the whole transcript just to answer — so the
  /// scan is memoised and dropped when the transcript notifies. The cursor, the
  /// tap and the span styling all read this one result.
  List<TracebackFrameRange> _transcriptFrameRanges() {
    return _transcriptFrameRangeCache ??= tracebackFrameRanges(
      _transcript.text,
    );
  }

  /// Swaps the transcript cursor to the click hand while it rests on a frame.
  ///
  /// Hover fires for every pointer wiggle, but only entering or leaving a frame
  /// changes anything, so the rebuild happens at those boundaries only.
  void _handleTranscriptHover(PointerHoverEvent event) {
    _setHoveringTracebackFrame(_isOverTracebackFrame(event.position));
  }

  void _handleTranscriptHoverExit(PointerExitEvent event) {
    _setHoveringTracebackFrame(false);
  }

  void _setHoveringTracebackFrame(bool hovering) {
    if (_hoveringTracebackFrame == hovering) return;
    setState(() {
      _hoveringTracebackFrame = hovering;
    });
  }

  /// Whether [globalPosition] rests on a traceback frame's link.
  bool _isOverTracebackFrame(Offset globalPosition) {
    final offset = _transcriptOffsetAt(globalPosition);
    if (offset == null) return false;
    for (final range in _transcriptFrameRanges()) {
      if (offset >= range.start && offset <= range.end) return true;
    }
    return false;
  }

  /// Opens the editor at the frame the user tapped.
  ///
  /// A frame that resolves to nothing is reported in the transcript rather than
  /// dropped silently: the common case is a device-side file with no local
  /// counterpart, and a click that appears to do nothing is indistinguishable
  /// from a broken console.
  void _openTracebackFrame(TracebackFrame frame) {
    // Python reports 1-based line numbers; the editor's line and column APIs
    // are 0-based. Handing over the raw number lands the caret one line below
    // the frame the traceback named.
    final line = editorLineFor(frame);
    if (line < 0) return;
    unawaited(_openTracebackFrameAt(frame.file, line));
  }

  /// Resolves [file] and reveals [line], preferring the device's own copy.
  ///
  /// The device is asked first because the traceback came from it: the file the
  /// program actually died in is the board file, and a same-named local file is
  /// a different file that happens to share a name. Only when no device is
  /// attached, or it does not hold the file, does this fall back to local
  /// search.
  Future<void> _openTracebackFrameAt(String file, int line) async {
    if (await _openBoardTracebackFrame(file, line)) return;
    if (!mounted) return;
    final resolved = _resolveReplSourcePath(file);
    if (resolved == null) {
      _reportUnresolvedFrame(file);
      return;
    }
    await revealLspLocation(context, ref, resolved, line, 0);
  }

  /// Opens [file] from the attached device, if the device holds it.
  ///
  /// Returns whether the jump was handled. The board file is downloaded into the
  /// same support-directory cache the file tree uses, so this works whether or
  /// not the user has opened the file before — previously an unopened board
  /// file had no local path to resolve to and the click did nothing.
  Future<bool> _openBoardTracebackFrame(String file, int line) async {
    if (!_deviceAttached) return false;
    final boardPath = boardPathForTracebackFile(file);
    final ops = ref.read(boardProvider).ops;
    try {
      if (!await ops.boardPathExistsAny(boardPath)) return false;
      if (!mounted) return false;
      final local = await getLocalFile(boardPath);
      await local.writeAsString(await ops.getFileContent(boardPath));
      if (!mounted) return false;
      await ref
          .read(tabbedViewControllerProvider.notifier)
          .openFile(
            context,
            file: local,
            isBoardFile: true,
            boardFilePath: boardPath,
          );
      if (!mounted) return false;
      // A fresh tab opens into the group the user is working in, and an
      // already-open one is focused wherever it lives, so the active group --
      // not the primary one -- is what holds the tab this jump went to.
      final controller = editorTabValueOf(
        ref.read(activeEditorControllerProvider).selectedTab,
      )?.editorController;
      if (controller == null) return true;
      // The device's copy can be shorter than the line the frame named, for
      // instance when the file was edited after the crash; both the offset
      // lookup and the scroll reject a line past the end.
      final target = line < controller.lineCount ? line : 0;
      final offset = controller
          .getLineStartOffset(target)
          .clamp(0, controller.length);
      controller.selection = TextSelection.collapsed(offset: offset);
      controller.scrollToLine(target);
      return true;
    } catch (_) {
      // A device that is busy, mid-upload, or answering with an error must not
      // break the tap; the local search below still gets its turn.
      return false;
    }
  }

  /// Whether a board is attached over serial or WebREPL.
  ///
  /// Reading the device costs a round trip, so it is only attempted when there
  /// is something listening.
  bool get _deviceAttached =>
      ref.read(serialProvider).isConnected ||
      switch (ref.read(webReplProvider).state) {
        WebReplState.connected || WebReplState.waitingPassword => true,
        _ => false,
      };

  /// Notes in the transcript that a frame's file could not be located.
  ///
  /// Rendered as an ordinary output line rather than a dialog so it stays in the
  /// scrollback, where the traceback that prompted it still is. It is written
  /// without SGR, so it takes the plain output style and reads as the console's
  /// own note rather than as something the device printed.
  void _reportUnresolvedFrame(String file) {
    _transcript.append('\r\ncannot locate $file — no matching file here\r\n');
    _managedOutputAtLineStart = true;
    _scheduleScrollToBottom();
  }

  /// Maps a traceback's file name onto a path on this machine.
  ///
  /// The device reports a bare name like `main.py`, relative to wherever the
  /// firmware's cwd was, so the name is resolved against the local directory
  /// of an open file tab and finally against the bare name relative to the
  /// process cwd. This is the fallback for when the device cannot be reached;
  /// [\_ReplSurfaceState._openBoardTracebackFrame] gets first refusal.
  String? _resolveReplSourcePath(String file) {
    final candidates = <String>[
      for (final root in _localSearchRoots())
        if (_isBareName(file)) path.join(root, file),
      file,
    ];
    for (final candidate in candidates) {
      if (File(candidate).existsSync()) return candidate;
    }
    return null;
  }

  /// Whether [file] is a bare name with no directory part.
  ///
  /// Only these get anchored onto a search root; a name that already carries a
  /// separator is used verbatim, since the device spelled out a real location.
  static bool _isBareName(String file) =>
      !file.contains('/') && !file.contains(r'\');

  /// Directories a bare device file name is likely to sit in.
  ///
  /// Derived from open file tabs rather than a stored workspace root: the tabs
  /// are the only record of where the user's code actually is. The selected tab
  /// comes first because that is the file being worked on right now, and each
  /// directory is walked up to its project root so a traceback naming
  /// `main.py` resolves even when the open file lives in a subdirectory.
  List<String> _localSearchRoots() {
    final tabs = ref.read(editorLayoutProvider).tabs;
    final roots = <String>[];
    final selected = editorTabValueOf(
      ref.read(activeEditorControllerProvider).selectedTab,
    );

    void addFrom(TabDataValue? value) {
      if (value == null || value.type != 'file') return;
      final fileDir = path.dirname(value.filePath);
      if (!Directory(fileDir).existsSync()) return;
      final projectRoot = _projectRootOf(fileDir);
      roots
        ..add(fileDir)
        ..add(projectRoot);
    }

    addFrom(selected);
    for (final tab in tabs) {
      addFrom(editorTabValueOf(tab));
    }
    return roots.where((root) => root.isNotEmpty).toList();
  }

  /// Walks up from [directory] looking for the marker that roots a project.
  ///
  /// The directory itself is returned when no marker is found, so this never
  /// fails to produce a usable root — a plain folder of scripts has no marker
  /// and is still the right place to look.
  static const _projectMarkers = <String>[
    '.git',
    'pubspec.yaml',
    'pyproject.toml',
    'package.json',
  ];

  String _projectRootOf(String directory) {
    var current = Directory(directory);
    for (var depth = 0; depth < 16; depth++) {
      for (final marker in _projectMarkers) {
        if (File(path.join(current.path, marker)).existsSync()) {
          return current.path;
        }
      }
      final parent = current.parent;
      if (parent.path == current.path) break;
      current = parent;
    }
    return directory;
  }

  Widget _buildInputBlock(BuildContext context, {required bool visible}) {
    final style = _inputStyle();
    if (_input.mode == ReplInteractionMode.unknown) {
      return const SizedBox.shrink();
    }
    if (!visible) {
      return SizedBox(
        height: 1,
        width: 1,
        child: IgnorePointer(
          child: Opacity(
            opacity: 0,
            child: _InlineReplEditor(
              editableKey: _editableTextKey,
              controller: _input,
              focusNode: _focusNode,
              style: style,
              onKeyEvent: _handleEditorKey,
              onChanged: _handleTextChanged,
            ),
          ),
        ),
      );
    }

    final lineCount = '\n'.allMatches(_input.text.text).length + 1;
    return CompositedTransformTarget(
      link: _completionLayerLink,
      child: Row(
        key: _inputBlockKey,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _PromptGutter(
            lineCount: lineCount,
            showPrompt: _input.isInlineEditable,
            continuation: _input.mode == ReplInteractionMode.continuation,
            style: _promptStyle(context),
          ),
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 20, maxHeight: 160),
              child: _InlineReplEditor(
                editableKey: _editableTextKey,
                controller: _input,
                focusNode: _focusNode,
                style: style,
                onKeyEvent: _handleEditorKey,
                onChanged: _handleTextChanged,
              ),
            ),
          ),
        ],
      ),
    );
  }

  TextStyle _outputStyle() {
    return widget.textStyle.copyWith(
      color: widget.foregroundColor.withValues(alpha: .78),
      height: ref.watch(terminalLineHeight),
    );
  }

  TextStyle _inputStyle() {
    return widget.textStyle.copyWith(
      color: widget.foregroundColor,
      height: ref.watch(terminalLineHeight),
    );
  }

  TextStyle _promptStyle(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return _inputStyle().copyWith(
      color: scheme.primary,
      fontWeight: FontWeight.w600,
    );
  }

  /// Builds the transcript's inline spans, highlighting prompts and styling
  /// traceback frames as links.
  ///
  /// Prompts and frames are matched in a single pass and the matches are sorted,
  /// because two separate passes would emit whichever came last in the text
  /// rather than the earlier one. Frames get link styling but no recognizer:
  /// a [TapGestureRecognizer] built here would have to be disposed, and a
  /// recognizer rebuilt on every transcript append is exactly how those leak.
  /// The tap is resolved from the tap position against these same offsets by
  /// [\_ReplSurfaceState._handleTranscriptTap].
  /// Builds the transcript's inline spans, layering prompt and traceback
  /// styling over the SGR colours the device printed.
  ///
  /// The three sources are merged on one boundary set rather than applied one
  /// after another: a [TextSpan] cannot be split by the renderer, so an ANSI
  /// run that crossed a prompt or a frame would paint over it. The priority is
  /// frame > prompt > ANSI > base output style — a traceback link is the thing
  /// the user is asked to click, and the prompt is the console's own chrome, so
  /// both outrank whatever colour the device chose for its text. Adjacent
  /// stretches with the same style are merged, keeping one span per colour
  /// change rather than one per boundary. The plain text of the result is
  /// exactly [ReplTranscriptController.text], which is what the selection and
  /// traceback offsets are measured against.
  TextSpan _buildTranscriptSpan(
    TextStyle outputStyle,
    TextStyle promptStyle,
    TextStyle frameStyle,
  ) {
    final text = _transcript.text;
    if (text.isEmpty) return TextSpan(style: outputStyle);
    final length = text.length;
    final prompts = <({int start, int end})>[
      for (final match in RegExp(
        r'^(>>> |\.\.\. )',
        multiLine: true,
      ).allMatches(text))
        (start: match.start, end: match.end),
    ];
    final frames = _transcriptFrameRanges();
    final ansiRuns = _transcript.ansiRuns;
    final palette = replAnsiPalette(Theme.of(context).brightness);

    final boundaries = SplayTreeSet<int>()
      ..add(0)
      ..add(length);
    void addBounds(int start, int end) {
      if (start >= end) return;
      boundaries
        ..add(start.clamp(0, length))
        ..add(end.clamp(0, length));
    }

    for (final range in prompts) {
      addBounds(range.start, range.end);
    }
    for (final range in frames) {
      addBounds(range.start, range.end);
    }
    for (final run in ansiRuns) {
      addBounds(run.start, run.end);
    }

    final points = boundaries.toList(growable: false);
    final spans = <InlineSpan>[];
    final buffer = StringBuffer();
    TextStyle? currentStyle;
    var promptIndex = 0;
    var frameIndex = 0;
    var ansiIndex = 0;

    void flush() {
      if (buffer.isEmpty) return;
      spans.add(TextSpan(text: buffer.toString(), style: currentStyle));
      buffer.clear();
    }

    for (var index = 0; index < points.length - 1; index++) {
      final start = points[index];
      final end = points[index + 1];
      if (start >= end) continue;
      // Each list is sorted and disjoint, so one forward cursor per source is
      // enough; the boundary set guarantees a segment is entirely inside or
      // entirely outside every range.
      while (promptIndex < prompts.length &&
          prompts[promptIndex].end <= start) {
        promptIndex++;
      }
      while (frameIndex < frames.length && frames[frameIndex].end <= start) {
        frameIndex++;
      }
      while (ansiIndex < ansiRuns.length && ansiRuns[ansiIndex].end <= start) {
        ansiIndex++;
      }
      final inPrompt =
          promptIndex < prompts.length &&
          prompts[promptIndex].start <= start &&
          prompts[promptIndex].end >= end;
      final inFrame =
          frameIndex < frames.length &&
          frames[frameIndex].start <= start &&
          frames[frameIndex].end >= end;
      final run =
          ansiIndex < ansiRuns.length &&
              ansiRuns[ansiIndex].start <= start &&
              ansiRuns[ansiIndex].end >= end
          ? ansiRuns[ansiIndex]
          : null;
      final TextStyle style;
      if (inFrame) {
        style = frameStyle;
      } else if (inPrompt) {
        style = promptStyle;
      } else if (run != null) {
        style = replAnsiTextStyle(
          base: outputStyle,
          ansi: run.style,
          palette: palette,
          background: widget.backgroundColor,
        );
      } else {
        style = outputStyle;
      }
      if (style != currentStyle) {
        flush();
        currentStyle = style;
      }
      buffer.write(text.substring(start, end));
    }
    flush();
    return TextSpan(children: spans, style: outputStyle);
  }

  /// Clears the output selection and refocuses the input, but only for the
  /// primary button: the transcript's right-click menu needs the selection to
  /// survive the press that opens it.
  void _handleSurfacePointerDown(PointerDownEvent event) {
    if (event.buttons != kPrimaryButton) return;
    if (_isOnScrollbar(event.position)) {
      // Grabbing the scrollbar is not a click into the panel: taking focus here
      // would arm [_focusScrollAnchor], and that anchor cannot tell the input's
      // focus scroll apart from the thumb drag, so it would revert the drag on
      // every frame and leave the thumb frozen under the pointer.
      _focusScrollAnchor = null;
      return;
    }
    // A press on the transcript starts its own selection (a click collapses it),
    // so clearing here would wipe the word a double-click just selected.
    if (!_isOnTranscript(event.position)) _clearOutputSelection();
    if (_input.hasVisibleInput) {
      _requestInputFocus(force: true, preserveScroll: true);
    }
  }

  /// Whether [globalPosition] lands on the transcript's scrollbar.
  ///
  /// The scrollbar is painted on top of the transcript, so a press on the thumb
  /// also reaches the transcript's own pointer handlers. Without this guard a
  /// drag of the thumb would both start a text selection and be reverted by the
  /// focus scroll anchor. The scrollbar uses its default orientation, so the
  /// strip is the trailing edge of the viewport.
  bool _isOnScrollbar(Offset globalPosition) {
    final viewport = _transcriptViewportKey.currentContext?.findRenderObject();
    if (viewport is! RenderBox || !viewport.hasSize) return false;
    if (!_scrollController.hasClients) return false;
    // Nothing is painted (and nothing is draggable) when the content fits.
    final position = _scrollController.position;
    if (position.maxScrollExtent - position.minScrollExtent <= 0) return false;
    final rect = viewport.localToGlobal(Offset.zero) & viewport.size;
    if (!rect.contains(globalPosition)) return false;
    // Same geometry the scrollbar paints with: the track hugs the trailing edge,
    // inset by the window's safe-area padding and `thickness` wide.
    final safeRight = MediaQuery.paddingOf(context).right;
    final theme = ScrollbarTheme.of(context);
    final thickness =
        theme.thickness?.resolve(<WidgetState>{}) ??
        _fallbackScrollbarThickness;
    return globalPosition.dx >= rect.right - safeRight - thickness;
  }

  bool _isOnTranscript(Offset globalPosition) {
    final paragraph = _transcriptTextKey.currentContext?.findRenderObject();
    if (paragraph is! RenderBox || !paragraph.hasSize) return false;
    final rect = paragraph.localToGlobal(Offset.zero) & paragraph.size;
    return rect.contains(globalPosition);
  }

  void _onPromptMode(ReplInteractionMode mode) {
    if (!mounted) return;
    if (mode != ReplInteractionMode.prompt &&
        mode != ReplInteractionMode.continuation) {
      _signature.dismiss();
    }
    if (mode == ReplInteractionMode.prompt ||
        mode == ReplInteractionMode.continuation) {
      if (mode == ReplInteractionMode.prompt) {
        _runtimeCompletionCache.clear();
      }
      _activePrompt = mode == ReplInteractionMode.prompt ? '>>> ' : '... ';
      _input.setMode(mode);
      _requestInputFocus(force: !_hasClaimedInitialFocus);
      _scheduleScrollToBottom(force: true);
    } else if (_input.mode == ReplInteractionMode.submitting) {
      _activePrompt = null;
      _input.setMode(ReplInteractionMode.passthrough);
    } else if (_input.text.text.isEmpty) {
      _activePrompt = null;
      _input.setMode(mode);
    }
  }

  void _sendInput(String data) {
    final encode = ref.read(chineseToUnicodeConversion);
    final outbound = encode ? encodeReplInputForDevice(data) : data;
    final web = ref.read(webReplProvider);
    if (web.state == WebReplState.connected ||
        web.state == WebReplState.waitingPassword) {
      ref.read(webReplProvider.notifier).sendText(outbound);
      return;
    }
    if (ref.read(serialProvider).isConnected) {
      ref.read(serialProvider.notifier).sendCommand(outbound, chunked: false);
    }
  }

  void _handleDeviceOutput(String data) {
    if (data.isNotEmpty) {
      _managedOutputAtLineStart = data.endsWith('\n') || data.endsWith('\r');
    }
    _tracker.add(data);
    _appendFilteredDeviceOutput(data);
    _scheduleScrollToBottom();
  }

  void _syncConnection() {
    if (!mounted) return;
    final serialConnected = ref.read(serialProvider).isConnected;
    final webState = ref.read(webReplProvider).state;
    final webConnected =
        webState == WebReplState.connected ||
        webState == WebReplState.waitingPassword;
    if (!serialConnected && !webConnected) {
      _runtimeCompletionCache.clear();
      _flushPromptFilter();
      _displayAnsiState = 0;
      _displayAnsiParameters = '';
      _tracker.reset();
    }
  }

  KeyEventResult _handleEditorKey(FocusNode _, KeyEvent event) {
    if (event is KeyRepeatEvent) {
      if (_completion.isOpen &&
          (event.logicalKey == LogicalKeyboardKey.enter ||
              event.logicalKey == LogicalKeyboardKey.tab ||
              event.logicalKey == LogicalKeyboardKey.arrowUp ||
              event.logicalKey == LogicalKeyboardKey.arrowDown)) {
        return KeyEventResult.handled;
      }
      return event.logicalKey == LogicalKeyboardKey.enter
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final control =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    if (control && key == LogicalKeyboardKey.keyC && _copyOutputSelection()) {
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.escape && _signature.isOpen) {
      _signature.dismiss();
      return KeyEventResult.handled;
    }

    if (_completion.isOpen) {
      switch (key) {
        case LogicalKeyboardKey.escape:
          _completion.dismiss();
          return KeyEventResult.handled;
        case LogicalKeyboardKey.arrowUp:
          _completion.move(-1);
          return KeyEventResult.handled;
        case LogicalKeyboardKey.arrowDown:
          _completion.move(1);
          return KeyEventResult.handled;
        case LogicalKeyboardKey.enter:
        case LogicalKeyboardKey.tab:
          _acceptCompletion();
          return KeyEventResult.handled;
        default:
          break;
      }
    }

    if (!_input.isInlineEditable) {
      if (_input.mode == ReplInteractionMode.passthrough) {
        if (control && key == LogicalKeyboardKey.keyC) {
          if (!_input.text.selection.isCollapsed) return KeyEventResult.ignored;
          if (!_interruptManagedRun()) _sendInput('\x03');
          return KeyEventResult.handled;
        }
        if (control && key == LogicalKeyboardKey.keyD) {
          if (_input.text.text.isEmpty) _sendInput('\x04');
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.enter) {
          _submitPassthroughInput();
          return KeyEventResult.handled;
        }
        // Keep arrows, backspace, delete and paste in the local line editor.
        return KeyEventResult.ignored;
      }
      _completion.dismiss();
      if (_input.mode == ReplInteractionMode.submitting) {
        if (control && key == LogicalKeyboardKey.keyC) {
          if (!_interruptManagedRun()) _sendInput('\x03');
        }
        return KeyEventResult.handled;
      }
      if (control && key == LogicalKeyboardKey.keyC && _interruptManagedRun()) {
        return KeyEventResult.handled;
      }
      if (control && key == LogicalKeyboardKey.keyV) {
        unawaited(_pasteToDevice());
        return KeyEventResult.handled;
      }
      final encoded = _encodePassthroughKey(key, control: control);
      if (encoded != null) {
        _sendInput(encoded);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (control && key == LogicalKeyboardKey.keyC) {
      if (!_input.text.selection.isCollapsed) return KeyEventResult.ignored;
      _commitActivePrompt();
      _input.text.clear();
      _input.setMode(ReplInteractionMode.passthrough);
      _sendInput('\x03');
      return KeyEventResult.handled;
    }
    if (control && key == LogicalKeyboardKey.keyD) {
      if (_input.text.text.isEmpty) {
        _commitActivePrompt();
        _input.setMode(ReplInteractionMode.passthrough);
        _sendInput('\x04');
      }
      return KeyEventResult.handled;
    }
    if (control && key == LogicalKeyboardKey.enter) {
      _submit();
      return KeyEventResult.handled;
    }
    if (control && key == LogicalKeyboardKey.space) {
      unawaited(_requestCompletion(manual: true));
      return KeyEventResult.handled;
    }
    // Readline/emacs line-editing keys for the prompt's local editor. Only the
    // plain control modifier is intercepted: on macOS Cmd+A must keep meaning
    // Select All, so the meta key has to fall through to the platform shortcut
    // instead of being folded into the same `control` check the block above
    // uses. Every key below is consumed even when it changed nothing, because
    // otherwise the framework's own Ctrl+A select-all would fire on top of a
    // caret that is already at the line start.
    if (HardwareKeyboard.instance.isControlPressed &&
        !HardwareKeyboard.instance.isMetaPressed) {
      switch (key) {
        case LogicalKeyboardKey.keyA:
          _input.moveToLineStart();
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyE:
          _input.moveToLineEnd();
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyF:
          _input.moveForwardCharacter();
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyB:
          _input.moveBackwardCharacter();
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyK:
          _input.deleteToLineEnd();
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyU:
          _input.deleteToLineStart();
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyW:
          _input.deletePreviousWord();
          return KeyEventResult.handled;
        default:
          break;
      }
    }
    if (key == LogicalKeyboardKey.arrowUp && _input.showPreviousHistory()) {
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown && _input.showNextHistory()) {
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.tab) {
      final context = _completionContext();
      if (context.hasQuery) {
        unawaited(_requestCompletion(manual: true));
      } else {
        _input.insert('    ');
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.backspace && _input.deleteIndentationUnit()) {
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter) {
      if (_input.text.text.trim().isEmpty) {
        _commitActivePrompt();
        _input.text.clear();
        _sendInput('\r\n');
        _input.setMode(ReplInteractionMode.passthrough);
        return KeyEventResult.handled;
      }
      if (_input.handleEnter()) _submit();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  String? _encodePassthroughKey(
    LogicalKeyboardKey key, {
    required bool control,
  }) {
    if (control && key.keyLabel.length == 1) {
      final code = key.keyLabel.toUpperCase().codeUnitAt(0);
      if (code >= 0x41 && code <= 0x5a) {
        return String.fromCharCode(code - 0x40);
      }
    }
    return switch (key) {
      LogicalKeyboardKey.arrowUp => '\x1b[A',
      LogicalKeyboardKey.arrowDown => '\x1b[B',
      LogicalKeyboardKey.arrowRight => '\x1b[C',
      LogicalKeyboardKey.arrowLeft => '\x1b[D',
      LogicalKeyboardKey.home => '\x1b[H',
      LogicalKeyboardKey.end => '\x1b[F',
      LogicalKeyboardKey.pageUp => '\x1b[5~',
      LogicalKeyboardKey.pageDown => '\x1b[6~',
      LogicalKeyboardKey.delete => '\x1b[3~',
      LogicalKeyboardKey.backspace => '\x08',
      LogicalKeyboardKey.tab => '\t',
      LogicalKeyboardKey.enter => '\r',
      LogicalKeyboardKey.escape => '\x1b',
      _ => null,
    };
  }

  void _submit() {
    _completion.dismiss();
    _signature.dismiss();
    final wasContinuation = _input.mode == ReplInteractionMode.continuation;
    final value = _input.takeSubmission();
    if (value == null) return;
    final prompt = _activePrompt ?? (wasContinuation ? '... ' : '>>> ');
    _activePrompt = null;
    if (!value.contains('\n')) {
      final source = '$value\r\n';
      _pendingDeviceEcho = encodeReplInputForDevice(source);
      _transcript.append('$prompt$value\r\n');
      _displayAtLineStart = true;
      _sendInput('$value\r\n');
      _input.setMode(ReplInteractionMode.passthrough);
      return;
    }
    _transcript.append('$prompt${formatReplSubmissionEcho(value)}');
    _managedOutputAtLineStart = true;
    _scheduleScrollToBottom(force: true);
    unawaited(_executeManagedSubmission(value));
  }

  void _requestInputFocus({bool force = false, bool preserveScroll = false}) {
    final primary = FocusManager.instance.primaryFocus;
    if (!force && primary != null && primary != _focusNode) return;
    final preservedOffset = preserveScroll && _scrollController.hasClients
        ? _scrollController.offset
        : null;
    _focusScrollAnchor = preservedOffset;
    if (preservedOffset != null) {
      // The anchor is released on a clock, not on a frame count. `EditableText`
      // scrolls itself into view while taking focus, and that scroll can land on
      // any of the next few frames — but a frame is only guaranteed to arrive
      // while something else is animating. Waiting for frames therefore risked
      // leaving the anchor set indefinitely, which pinned every later scroll to
      // the offset the user happened to click at.
      _focusScrollTimer?.cancel();
      _focusScrollTimer = Timer(_focusScrollHold, () {
        _focusScrollAnchor = null;
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _hasClaimedInitialFocus = true;
      _focusNode.requestFocus();
      if (preservedOffset != null) _restoreFocusScrollOffset(preservedOffset);
    });
  }

  void _keepFocusScrollPosition() {
    final anchor = _focusScrollAnchor;
    if (anchor == null || !_scrollController.hasClients) {
      return;
    }
    final position = _scrollController.position;
    if ((position.pixels - anchor).abs() < .5) return;
    final target = anchor.clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    position.jumpTo(target.toDouble());
  }

  /// Drops the scroll anchor as soon as the user scrolls on their own.
  ///
  /// The anchor only exists to undo the scroll `EditableText` performs while
  /// taking focus. A wheel or drag scroll is the user's decision and must win,
  /// otherwise the transcript would look pinned to whatever offset the last
  /// click happened at.
  bool _handleScrollNotification(ScrollNotification notification) {
    if (notification is UserScrollNotification &&
        notification.direction != ScrollDirection.idle) {
      _focusScrollAnchor = null;
    }
    return false;
  }

  /// Puts the transcript back where it was before the input took focus.
  void _restoreFocusScrollOffset(double offset) {
    // A user scroll releases the anchor; once that happened this restore is no
    // longer wanted and would only yank the transcript back.
    if (_focusScrollAnchor == null) return;
    if (!mounted || !_scrollController.hasClients) {
      _focusScrollAnchor = null;
      return;
    }
    final position = _scrollController.position;
    final target = offset.clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    position.jumpTo(target.toDouble());
  }

  void _handleTextChanged(String value) {
    if (_input.isInlineEditable) {
      _scheduleScrollToBottom(force: true);
      final previous = _lastInputText;
      _lastInputText = value;
      final appendedOneCharacter =
          value.length == previous.length + 1 && value.startsWith(previous);
      final appendedCharacter = appendedOneCharacter
          ? value.substring(value.length - 1)
          : null;
      if (appendedCharacter == '(' || appendedCharacter == ',') {
        _signatureDebounce?.cancel();
        _signatureDebounce = Timer(const Duration(milliseconds: 80), () {
          if (mounted) unawaited(_requestSignature(appendedCharacter));
        });
      } else if (appendedCharacter == ')' || appendedCharacter == '\n') {
        _signature.dismiss();
      }
      if (appendedOneCharacter && RegExp(r'[A-Za-z0-9_.]$').hasMatch(value)) {
        _completionDebounce?.cancel();
        _completionDebounce = Timer(const Duration(milliseconds: 120), () {
          if (mounted) unawaited(_requestCompletion());
        });
      } else if (_completion.isOpen && !appendedOneCharacter) {
        _completion.dismiss();
      }
      return;
    }
    if (value.isEmpty) return;
    if (_input.mode == ReplInteractionMode.submitting) {
      _input.text.clear();
      return;
    }
    if (!_input.text.value.composing.isCollapsed) return;
    if (_input.mode == ReplInteractionMode.passthrough) return;
    _sendInput(value);
    _input.text.clear();
  }

  /// Dismisses the completion popup when the caret moves without the text
  /// changing.
  ///
  /// Every item in the popup carries the token range it was requested for.
  /// Arrow keys, Home/End, and clicks move the caret through
  /// [EditableText.onChanged]'s blind spot — only `onChanged` sees edits, and
  /// moving the caret edits nothing — so without this the popup would keep
  /// offering items for a range that is no longer under the caret, and
  /// accepting one would splice it into unrelated text. Dismissing also
  /// invalidates a request still in flight, so a late result cannot reopen the
  /// popup for the old caret position.
  void _handleInputValueChanged() {
    final value = _input.text.value;
    final textChanged = value.text != _observedInputText;
    final selectionChanged = value.selection != _observedInputSelection;
    _observedInputText = value.text;
    _observedInputSelection = value.selection;
    if (textChanged || !selectionChanged) return;
    if (!_completion.isOpen && !_completion.isLoading) return;
    _completion.dismiss();
  }

  void _submitPassthroughInput() {
    final value = _input.text.text;
    final source = '$value\r\n';
    _pendingDeviceEcho = encodeReplInputForDevice(source);
    _transcript.append(source);
    _displayAtLineStart = true;
    _input.text.clear();
    _sendInput(source);
    _scheduleScrollToBottom(force: true);
  }

  ReplCompletionContext _completionContext({bool manual = false}) {
    final selection = _input.text.selection;
    final cursor = selection.extentOffset < 0
        ? _input.text.text.length
        : selection.extentOffset;
    return ReplCompletionContext.fromText(
      _input.text.text,
      cursor,
      manual: manual,
    );
  }

  Future<void> _requestCompletion({bool manual = false}) async {
    if (!_input.isInlineEditable) {
      _completion.dismiss();
      return;
    }
    final context = _completionContext(manual: manual);
    if (!manual && !context.shouldAutoTrigger) {
      _completion.dismiss();
      return;
    }
    await _completion.request(context);
  }

  Future<void> _requestSignature(String? triggerCharacter) async {
    if (!_input.isInlineEditable) {
      _signature.dismiss();
      return;
    }
    final selection = _input.text.selection;
    final cursor = selection.extentOffset < 0
        ? _input.text.text.length
        : selection.extentOffset;
    final context = ReplSignatureContext.fromText(
      _input.text.text,
      cursor,
      triggerCharacter: triggerCharacter,
    );
    if (context == null) {
      _signature.dismiss();
      return;
    }
    await _signature.request(context);
  }

  Future<ReplSignatureHint?> _provideSignatureHint(
    ReplSignatureContext context,
  ) async {
    final lsp = await _lspCompletion
        .signature(context)
        .timeout(const Duration(milliseconds: 700), onTimeout: () => null);
    return lsp ?? ReplSignatureCatalog.find(context);
  }

  Future<List<ReplCompletionItem>> _provideCompletionItems(
    ReplCompletionContext context,
  ) async {
    final staticItems = await ReplCompletionCatalog.complete(context);
    final backendAllowed = context.manual || context.isMemberAccess;
    final lspFuture = backendAllowed
        ? _lspCompletion
              .complete(context)
              .timeout(
                const Duration(milliseconds: 700),
                onTimeout: () => const <ReplCompletionItem>[],
              )
        : Future.value(const <ReplCompletionItem>[]);
    final dynamicAllowed = context.shouldQueryRuntime;
    final serial = ref.read(serialProvider);
    final web = ref.read(webReplProvider);
    final runtimeFuture =
        dynamicAllowed &&
            serial.isConnected &&
            web.state != WebReplState.connected &&
            web.state != WebReplState.waitingPassword
        ? _runtimeCompletionItems(context)
        : Future.value(const <ReplCompletionItem>[]);
    final results = await Future.wait([lspFuture, runtimeFuture]);
    return _mergeCompletionItems([staticItems, results[0], results[1]]);
  }

  Future<List<ReplCompletionItem>> _runtimeCompletionItems(
    ReplCompletionContext context,
  ) async {
    final key = context.owner ?? '<globals>';
    var names = _runtimeCompletionCache[key];
    if (names == null) {
      names = await queryReplNamesAtPrompt(ref, owner: context.owner);
      if (names != null) _runtimeCompletionCache[key] = names;
    }
    if (names == null) return const [];
    return [
      for (final name in names)
        if (name.startsWith(context.token))
          ReplCompletionItem(
            label: name,
            insertText: name,
            replaceStart: context.replaceStart,
            replaceEnd: context.replaceEnd,
            kind: context.owner == null
                ? ReplCompletionKind.variable
                : ReplCompletionKind.property,
            source: ReplCompletionSource.runtime,
            detail: 'device',
          ),
    ];
  }

  List<ReplCompletionItem> _mergeCompletionItems(
    List<List<ReplCompletionItem>> groups,
  ) {
    final merged = <String, ReplCompletionItem>{
      for (final group in groups)
        for (final item in group) item.label: item,
    };
    final result = merged.values.toList()
      ..sort((a, b) {
        final source = a.source.index.compareTo(b.source.index);
        return source != 0 ? source : a.label.compareTo(b.label);
      });
    return result.take(80).toList(growable: false);
  }

  void _acceptCompletion() {
    final selected = _completion.selected;
    if (selected == null) return;
    _completion.dismiss();
    _input.applyCompletion(selected);
    _lastInputText = _input.text.text;
    _scheduleScrollToBottom(force: true);
  }

  void _syncCompletionOverlay() {
    if (!mounted) return;
    if (_completion.isOpen && _completionOverlay == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_completion.isOpen || _completionOverlay != null) {
          return;
        }
        _updateCaretAnchor();
        final caret = _caretRectInTarget;
        final target = _inputBlockKey.currentContext?.findRenderObject();
        final targetWidth = target is RenderBox ? target.size.width : 320.0;
        final viewport = MediaQuery.sizeOf(context);
        final popupWidth = math.min(
          360.0,
          math.max(1.0, math.min(targetWidth, viewport.width - 24.0)),
        );
        final popupHeight = math.min(
          math.max(1.0, viewport.height - 24.0),
          math.max(36.0, math.min(_completion.items.length * 36.0, 240.0)),
        );
        final left = (caret?.left ?? 0).clamp(
          0.0,
          (targetWidth - popupWidth).clamp(0.0, targetWidth),
        );
        final anchor = _completionOpensAbove
            ? (caret?.topLeft ?? Offset.zero)
            : (caret?.bottomLeft ?? Offset.zero);
        final overlay = Overlay.of(context, rootOverlay: true);
        final entry = OverlayEntry(
          builder: (_) => Positioned(
            left: 0,
            top: 0,
            width: popupWidth,
            height: popupHeight,
            child: CompositedTransformFollower(
              link: _completionLayerLink,
              targetAnchor: Alignment.topLeft,
              followerAnchor: _completionOpensAbove
                  ? Alignment.bottomLeft
                  : Alignment.topLeft,
              offset: Offset(
                left,
                anchor.dy + (_completionOpensAbove ? -4 : 4),
              ),
              showWhenUnlinked: false,
              child: _ReplCompletionPopup(
                controller: _completion,
                onSelected: (index) {
                  _completion.select(index);
                  _acceptCompletion();
                },
              ),
            ),
          ),
        );
        _completionOverlay = entry;
        overlay.insert(entry);
      });
    } else if (!_completion.isOpen && _completionOverlay != null) {
      _completionOverlay!.remove();
      _completionOverlay = null;
    }
  }

  void _syncSignatureOverlay() {
    if (!mounted) return;
    if (_signature.isOpen && _signatureOverlay == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_signature.isOpen || _signatureOverlay != null) {
          return;
        }
        _updateCaretAnchor();
        final caret = _caretRectInTarget ?? Rect.zero;
        final target = _inputBlockKey.currentContext?.findRenderObject();
        final targetWidth = target is RenderBox ? target.size.width : 320.0;
        final viewport = MediaQuery.sizeOf(context);
        final popupWidth = math.min(
          480.0,
          math.max(1.0, math.min(targetWidth, viewport.width - 24.0)),
        );
        final popupHeight = math.min(
          64.0,
          math.max(1.0, viewport.height - 24.0),
        );
        final left = caret.left.clamp(
          0.0,
          (targetWidth - popupWidth).clamp(0.0, targetWidth),
        );
        final overlay = Overlay.of(context, rootOverlay: true);
        final entry = OverlayEntry(
          builder: (_) => Positioned(
            left: 0,
            top: 0,
            width: popupWidth,
            height: popupHeight,
            child: CompositedTransformFollower(
              link: _completionLayerLink,
              targetAnchor: Alignment.topLeft,
              followerAnchor: Alignment.bottomLeft,
              offset: Offset(left, caret.top - 4),
              showWhenUnlinked: false,
              child: _ReplSignaturePopup(controller: _signature),
            ),
          ),
        );
        _signatureOverlay = entry;
        overlay.insert(entry);
      });
    } else if (!_signature.isOpen && _signatureOverlay != null) {
      _signatureOverlay!.remove();
      _signatureOverlay = null;
    }
  }

  void _updateCaretAnchor() {
    final editable = _editableTextKey.currentState?.renderEditable;
    final target = _inputBlockKey.currentContext?.findRenderObject();
    if (editable == null || target is! RenderBox) return;
    final selection = _input.text.selection;
    final offset = selection.extentOffset < 0
        ? _input.text.text.length
        : selection.extentOffset.clamp(0, _input.text.text.length);
    final caret = editable.getLocalRectForCaret(TextPosition(offset: offset));
    final globalTopLeft = editable.localToGlobal(caret.topLeft);
    final globalBottomRight = editable.localToGlobal(caret.bottomRight);
    final targetTopLeft = target.localToGlobal(Offset.zero);
    _caretRectInTarget = Rect.fromLTRB(
      globalTopLeft.dx - targetTopLeft.dx,
      globalTopLeft.dy - targetTopLeft.dy,
      globalBottomRight.dx - targetTopLeft.dx,
      globalBottomRight.dy - targetTopLeft.dy,
    );
    final screenHeight = MediaQuery.sizeOf(context).height;
    _completionOpensAbove =
        screenHeight - globalBottomRight.dy < 200 && globalTopLeft.dy > 200;
  }

  bool _copyOutputSelection([String? text]) {
    final value = text ?? _selectedOutput;
    if (value == null || value.isEmpty) return false;
    unawaited(Clipboard.setData(ClipboardData(text: value)));
    return true;
  }

  /// The REPL's right-click menu drops search: the transcript has no search
  /// bar to open.
  static const Set<TerminalContextAction> _replMenuActions = {
    TerminalContextAction.copy,
    TerminalContextAction.paste,
    TerminalContextAction.selectAll,
    TerminalContextAction.clear,
  };

  Future<void> _showTranscriptContextMenu(TapUpDetails details) async {
    // Captured before the menu opens: the menu must act on what was selected
    // when the user right-clicked, not on whatever the selection has become by
    // the time a row is picked.
    //
    // The menu itself does not take focus (see `showPyriteMenu`), which is what
    // keeps the highlight visible behind it — a route that grabbed focus would
    // make the SelectionArea drop its selection on the spot.
    final selected = _selectedOutput;
    final action = await showTerminalContextMenu(
      context,
      globalPosition: details.globalPosition,
      hasSelection: selected != null && selected.isNotEmpty,
      actions: _replMenuActions,
    );
    if (!mounted || action == null) return;
    switch (action) {
      case TerminalContextAction.copy:
        _copyOutputSelection(selected);
      case TerminalContextAction.paste:
        await _pasteIntoReplInput();
      case TerminalContextAction.selectAll:
        _selectAllTranscript();
      case TerminalContextAction.clear:
        _clearTranscript();
      case TerminalContextAction.search:
        break;
    }
  }

  /// Pastes the clipboard where typing would go: the local input editor while
  /// it is editable, the device otherwise — the same split Ctrl+V follows.
  Future<void> _pasteIntoReplInput() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text == null || text.isEmpty) return;
    if (_input.isInlineEditable) {
      _input.insert(text);
      _requestInputFocus(force: true, preserveScroll: true);
      _scheduleScrollToBottom(force: true);
      return;
    }
    await _pasteToDevice();
  }

  void _clearOutputSelection() {
    if (_transcriptSelection == null && _selectedOutput == null) return;
    _setTranscriptSelection(null);
  }

  void _clearTranscript() {
    _clearOutputSelection();
    _completion.dismiss();
    _signature.dismiss();
    _promptFilterPending = '';
    _displayAnsiState = 0;
    _displayAnsiParameters = '';
    _pendingDeviceEcho = null;
    _runtimeCompletionCache.clear();
    _displayAtLineStart = true;
    _managedOutputAtLineStart = true;
    _transcript.clear();
  }

  void _handleExternalRunStarted() {
    if (!mounted) return;
    _completion.dismiss();
    _signature.dismiss();
    if (_input.isInlineEditable) {
      _transcript.append('${_takeActivePrompt()}\r\n');
    }
    _pendingDeviceEcho = null;
    _runtimeCompletionCache.clear();
    _managedOutputAtLineStart = true;
    _input.setMode(ReplInteractionMode.passthrough);
    _scheduleScrollToBottom(force: true);
  }

  void _handleExternalRunFinished() {
    if (!mounted) return;
    _completion.dismiss();
    _signature.dismiss();
    if (!_managedOutputAtLineStart) _transcript.append('\r\n');
    _managedOutputAtLineStart = true;
    _runtimeCompletionCache.clear();
    _activePrompt = '>>> ';
    _input.setMode(ReplInteractionMode.prompt);
    _requestInputFocus();
    _scheduleScrollToBottom(force: true);
  }

  String _takeActivePrompt() {
    final prompt =
        _activePrompt ??
        (_input.mode == ReplInteractionMode.continuation ? '... ' : '>>> ');
    _activePrompt = null;
    return prompt;
  }

  void _commitActivePrompt() {
    _transcript.append(_takeActivePrompt());
    _scheduleScrollToBottom(force: true);
  }

  bool _interruptManagedRun() {
    for (final operation in ref.read(runningOperationsProvider)) {
      if (operation.id == 'repl-console' && operation.onInterrupt != null) {
        operation.onInterrupt!();
        return true;
      }
    }
    return false;
  }

  Future<void> _pasteToDevice() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text != null && text.isNotEmpty) _sendInput(text);
  }

  Future<void> _executeManagedSubmission(String source) async {
    final output = _terminalDecoder();
    final error = _terminalDecoder();
    try {
      final web = ref.read(webReplProvider);
      if (web.state == WebReplState.connected) {
        await ref
            .read(webReplProvider.notifier)
            .executeStreaming(
              source,
              onStarted: _markManagedRunStarted,
              onStdout: output.add,
              onStderr: error.add,
            );
      } else if (ref.read(serialProvider).isConnected) {
        await runPythonOnDeviceStreaming(
          ref,
          source,
          runningOperationId: 'repl-console',
          onStarted: _markManagedRunStarted,
          onStdout: output.add,
          onStderr: error.add,
        );
      } else {
        throw StateError('Device is not connected.');
      }
    } catch (exception) {
      _writeManagedOutput('[REPL] $exception\r\n');
    } finally {
      output.close();
      error.close();
      if (mounted) {
        _transcript.append(_managedOutputAtLineStart ? '' : '\r\n');
        _input.setMode(ReplInteractionMode.prompt);
        _requestInputFocus();
        _scheduleScrollToBottom(force: true);
      }
    }
  }

  ByteConversionSink _terminalDecoder() {
    return const Utf8Decoder(allowMalformed: true).startChunkedConversion(
      StringConversionSink.fromStringSink(_ReplStringSink(_writeManagedOutput)),
    );
  }

  void _markManagedRunStarted() {
    if (mounted) _input.setMode(ReplInteractionMode.passthrough);
  }

  void _writeManagedOutput(String data) {
    if (data.isEmpty) return;
    _transcript.append(data);
    _managedOutputAtLineStart = data.endsWith('\n') || data.endsWith('\r');
    _scheduleScrollToBottom();
  }

  /// Feeds device output into the transcript, keeping SGR colouring and
  /// filtering the prompt echo out of the visible text.
  ///
  /// The filter works on the visible stream, so the escape sequences are
  /// carried inside [_promptFilterPending] and flagged as zero-width when that
  /// buffer is drained: the prompt is still recognised by its visible `>>> `
  /// prefix, and the SGR that arrived before or after it keeps its position
  /// relative to the text that survives. Other CSI and OSC sequences are still
  /// discarded here — only SGR has a meaning for a transcript that does not lay
  /// out a terminal grid.
  void _appendFilteredDeviceOutput(String data) {
    for (final code in data.codeUnits) {
      if (_displayAnsiState == 0) {
        if (code == 0x1b) {
          _displayAnsiState = 1;
        } else if (!_swallowEcho(String.fromCharCode(code))) {
          _promptFilterPending += String.fromCharCode(code);
        }
        continue;
      }
      if (_displayAnsiState == 1) {
        if (code == 0x5b) {
          _displayAnsiState = 2;
          _displayAnsiParameters = '';
        } else if (code == 0x5d) {
          _displayAnsiState = 3;
        } else {
          _displayAnsiState = 0;
        }
        continue;
      }
      if (_displayAnsiState == 2) {
        if (code >= 0x40 && code <= 0x7e) {
          if (code == 0x6d) {
            _promptFilterPending +=
                '\x1b[$_displayAnsiParameters'
                'm';
          }
          _displayAnsiState = 0;
          _displayAnsiParameters = '';
        } else {
          _displayAnsiParameters += String.fromCharCode(code);
        }
        continue;
      }
      if (_displayAnsiState == 3) {
        if (code == 0x07) {
          _displayAnsiState = 0;
        } else if (code == 0x1b) {
          _displayAnsiState = 4;
        }
        continue;
      }
      if (code == 0x5c) {
        _displayAnsiState = 0;
      } else {
        _displayAnsiState = 3;
      }
    }

    final output = StringBuffer();
    while (_promptFilterPending.isNotEmpty) {
      // Every queued escape sequence is a complete SGR, so it can be skipped
      // verbatim: it paints the text after it and never starts a prompt.
      if (_promptFilterPending.startsWith('\x1b[')) {
        final end = _promptFilterPending.indexOf('m');
        if (end < 0) break;
        output.write(_promptFilterPending.substring(0, end + 1));
        _promptFilterPending = _promptFilterPending.substring(end + 1);
        continue;
      }
      if (_displayAtLineStart &&
          (_promptFilterPending.startsWith('>>> ') ||
              _promptFilterPending.startsWith('... '))) {
        _promptFilterPending = _promptFilterPending.substring(4);
        _displayAtLineStart = false;
        continue;
      }
      if (_displayAtLineStart &&
          ('>>> '.startsWith(_promptFilterPending) ||
              '... '.startsWith(_promptFilterPending))) {
        break;
      }
      final rune = _promptFilterPending.runes.first;
      final length = String.fromCharCode(rune).length;
      _promptFilterPending = _promptFilterPending.substring(length);
      output.write(String.fromCharCode(rune));
      _displayAtLineStart = rune == 0x0a || rune == 0x0d;
    }
    if (output.isNotEmpty) _transcript.append(output.toString());
  }

  /// Whether [char] is part of the device echoing back what we just sent.
  ///
  /// The comparison is character by character rather than chunk by chunk so an
  /// echo can straddle a transport chunk without losing the rest of it.
  bool _swallowEcho(String char) {
    final echo = _pendingDeviceEcho;
    if (echo == null) return false;
    if (echo.isEmpty) {
      _pendingDeviceEcho = null;
      return false;
    }
    if (echo.startsWith(char)) {
      final rest = echo.substring(char.length);
      _pendingDeviceEcho = rest.isEmpty ? null : rest;
      return true;
    }
    _pendingDeviceEcho = null;
    return false;
  }

  void _flushPromptFilter() {
    if (_promptFilterPending.isEmpty) return;
    _transcript.append(_promptFilterPending);
    _promptFilterPending = '';
  }

  void _scheduleScrollToBottom({bool force = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scrollController.hasClients) return;
        final position = _scrollController.position;
        if (force || position.pixels >= position.maxScrollExtent - 32) {
          position.jumpTo(position.maxScrollExtent);
        }
      });
    });
  }
}

class _PromptGutter extends StatelessWidget {
  const _PromptGutter({
    required this.lineCount,
    required this.showPrompt,
    required this.continuation,
    required this.style,
  });

  final int lineCount;
  final bool showPrompt;
  final bool continuation;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final continuationStyle = style.copyWith(
      color: style.color?.withValues(alpha: .72),
      fontWeight: FontWeight.normal,
    );
    return SizedBox(
      width: showPrompt ? 42 : 0,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var index = 0; index < lineCount; index++)
            Text(
              showPrompt ? (index == 0 && !continuation ? '>>> ' : '... ') : '',
              style: continuation || index > 0 ? continuationStyle : style,
              maxLines: 1,
            ),
        ],
      ),
    );
  }
}

class _ReplSignaturePopup extends StatelessWidget {
  const _ReplSignaturePopup({required this.controller});

  final ReplSignatureController controller;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final hint = controller.hint;
        if (hint == null) return const SizedBox.shrink();
        return TapRegion(
          onTapOutside: (_) => controller.dismiss(),
          child: Material(
            key: const ValueKey('repl-signature-popup'),
            elevation: 6,
            color: scheme.surfaceContainer,
            borderRadius: context.outerCorners,
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              child: Row(
                children: [
                  Icon(Icons.functions, size: 16, color: scheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      hint.label,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: scheme.onSurface,
                        fontFamily: 'monospace',
                        fontSize: 12,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${hint.activeParameter + 1}',
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _ReplCompletionPopup extends StatelessWidget {
  const _ReplCompletionPopup({
    required this.controller,
    required this.onSelected,
  });

  final ReplCompletionController controller;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final items = controller.items;
        if (items.isEmpty) return const SizedBox.shrink();
        final selectedIndex = controller.selectedIndex;
        final documentation = selectedIndex >= 0 && selectedIndex < items.length
            ? items[selectedIndex].documentation
            : null;
        return TapRegion(
          onTapOutside: (_) => controller.dismiss(),
          child: Material(
            key: const ValueKey('repl-completion-popup'),
            elevation: 8,
            color: scheme.surfaceContainer,
            borderRadius: context.outerCorners,
            clipBehavior: Clip.antiAlias,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Flexible(
                  child: ListView.builder(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    shrinkWrap: true,
                    itemCount: items.length,
                    itemBuilder: (context, index) {
                      final item = items[index];
                      final selected = index == selectedIndex;
                      return InkWell(
                        onTap: () => onSelected(index),
                        child: Container(
                          height: 34,
                          color: selected
                              ? scheme.primary.withValues(alpha: .14)
                              : Colors.transparent,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: Row(
                            children: [
                              Icon(
                                _completionIcon(item.kind),
                                size: 16,
                                color: selected
                                    ? scheme.primary
                                    : scheme.onSurfaceVariant,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  item.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: scheme.onSurface,
                                    fontWeight: selected
                                        ? FontWeight.w600
                                        : FontWeight.normal,
                                  ),
                                ),
                              ),
                              if (item.detail != null)
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 130,
                                  ),
                                  child: Text(
                                    item.detail!,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: scheme.onSurfaceVariant,
                                      fontSize: 11,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
                // The docstring pane is what makes the list usable for
                // MicroPython, where `help()` is often the only documentation
                // there is: the label says what a name is called and the
                // signature says how many arguments it takes, but neither says
                // what it does. It follows the selection, so arrowing down
                // through the list previews each entry.
                if (documentation != null && documentation.trim().isNotEmpty)
                  _CompletionDocumentationPane(
                    text: documentation,
                    separatorColor: scheme.outlineVariant,
                    textColor: scheme.onSurfaceVariant,
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

IconData _completionIcon(ReplCompletionKind kind) => switch (kind) {
  ReplCompletionKind.keyword => Icons.code,
  ReplCompletionKind.builtin => Icons.functions,
  ReplCompletionKind.module => Icons.folder_open,
  ReplCompletionKind.function => Icons.functions_outlined,
  ReplCompletionKind.className => Icons.category_outlined,
  ReplCompletionKind.variable => Icons.data_object,
  ReplCompletionKind.property => Icons.tune,
  ReplCompletionKind.constant => Icons.pin,
  ReplCompletionKind.text => Icons.text_fields,
};

/// Docstring pane under the completion list.
///
/// Bounded so a long docstring cannot push the list off screen: the list is the
/// part the user navigates, and a pane tall enough to do that would make the
/// popup useless.
class _CompletionDocumentationPane extends StatelessWidget {
  const _CompletionDocumentationPane({
    required this.text,
    required this.separatorColor,
    required this.textColor,
  });

  final String text;
  final Color separatorColor;
  final Color textColor;

  /// Enough for a signature and a couple of wrapped lines of prose, which is
  /// what most MicroPython docstrings open with.
  static const double _maxHeight = 96;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(maxHeight: _maxHeight),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: separatorColor)),
      ),
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
      child: SingleChildScrollView(
        child: Text(
          text,
          // A docstring is prose with its own line structure; keeping the
          // signature apart from the description the way `help()` shows it is
          // the point of displaying it at all.
          style: TextStyle(color: textColor, fontSize: 11.5, height: 1.35),
        ),
      ),
    );
  }
}

class _InlineReplEditor extends StatelessWidget {
  const _InlineReplEditor({
    required this.editableKey,
    required this.controller,
    required this.focusNode,
    required this.style,
    required this.onKeyEvent,
    required this.onChanged,
  });

  final GlobalKey<EditableTextState> editableKey;
  final ReplInputController controller;
  final FocusNode focusNode;
  final TextStyle style;
  final FocusOnKeyEventCallback onKeyEvent;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return Focus(
      onKeyEvent: onKeyEvent,
      child: EditableText(
        key: editableKey,
        controller: controller.text,
        focusNode: focusNode,
        style: style,
        cursorColor: Theme.of(context).colorScheme.primary,
        backgroundCursorColor: Colors.transparent,
        keyboardType: TextInputType.multiline,
        textInputAction: TextInputAction.newline,
        scrollPadding: EdgeInsets.zero,
        maxLines: null,
        autofocus: false,
        onChanged: onChanged,
        selectionColor: AppSelection.text(Theme.of(context).colorScheme),
      ),
    );
  }
}

class _ReplStringSink implements StringSink {
  const _ReplStringSink(this.onWrite);

  final void Function(String data) onWrite;

  @override
  void write(Object? object) => onWrite(object?.toString() ?? '');

  @override
  void writeAll(Iterable<Object?> objects, [String separator = '']) {
    onWrite(objects.join(separator));
  }

  @override
  void writeCharCode(int charCode) => onWrite(String.fromCharCode(charCode));

  @override
  void writeln([Object? object = '']) => onWrite('${object ?? ''}\n');
}

/// Paints the REPL transcript's selection highlight.
///
/// The rectangles come from the transcript's own [RenderParagraph], which is the
/// only object that knows how the text wrapped. They are therefore in the
/// paragraph's coordinate space, so the highlight scrolls with the text instead
/// of having to be repositioned on every scroll.
class _TranscriptSelectionPainter extends CustomPainter {
  const _TranscriptSelectionPainter({
    required this.textKey,
    required this.selection,
    required this.textLength,
    required this.color,
  });

  /// Key of the [Text.rich] whose [RenderParagraph] owns the layout.
  final GlobalKey textKey;

  /// Range to highlight; `null` or collapsed paints nothing.
  final TextSelection? selection;

  /// Length of the text the offsets refer to. A change means the boxes may have
  /// moved even when the offsets did not, so it is part of [shouldRepaint].
  final int textLength;

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final current = selection;
    if (current == null || current.isCollapsed) return;
    final paragraph = textKey.currentContext?.findRenderObject();
    if (paragraph is! RenderParagraph) return;
    // The transcript drops its oldest lines once it is long enough, which moves
    // every offset; clamp instead of handing the paragraph a stale range.
    final length = paragraph.text.toPlainText().length;
    final start = current.start.clamp(0, length);
    final end = current.end.clamp(0, length);
    if (start == end) return;
    final paint = Paint()..color = color;
    for (final box in paragraph.getBoxesForSelection(
      TextSelection(baseOffset: start, extentOffset: end),
    )) {
      canvas.drawRect(box.toRect(), paint);
    }
  }

  @override
  bool shouldRepaint(_TranscriptSelectionPainter oldDelegate) =>
      oldDelegate.selection != selection ||
      oldDelegate.textLength != textLength ||
      oldDelegate.color != color;
}
