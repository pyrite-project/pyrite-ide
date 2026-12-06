import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pyrite_ide/core/services/editor/repl_completion_controller.dart';
import 'package:pyrite_ide/core/services/editor/repl_history_store.dart';
import 'package:pyrite_ide/core/services/editor/repl_input_controller.dart';

void main() {
  group('ReplInputController', () {
    test('keeps an input surface available while a program is running', () {
      final controller = ReplInputController();
      addTearDown(controller.dispose);

      controller.setMode(ReplInteractionMode.passthrough);

      expect(controller.hasVisibleInput, isTrue);
      expect(controller.isInlineEditable, isFalse);
    });

    late ReplInputController controller;

    setUp(() {
      controller = ReplInputController();
    });

    tearDown(() {
      controller.dispose();
    });

    test('recognizes complete and incomplete Python input', () {
      controller.text.text = 'print(1)';
      expect(controller.canSubmit, isTrue);

      controller.text.text = 'if ready:';
      expect(controller.canSubmit, isFalse);

      controller.text.text = 'print(';
      expect(controller.canSubmit, isFalse);

      controller.text.text = "print('ready')";
      expect(controller.canSubmit, isTrue);
    });

    test('adds indentation after a block opener', () {
      controller.text.text = 'if ready:';
      controller.text.selection = const TextSelection(
        baseOffset: 9,
        extentOffset: 9,
      );

      controller.insertIndentedNewline();

      expect(controller.text.text, 'if ready:\n    ');
    });

    test('backspace removes one leading indentation unit', () {
      controller.text.value = const TextEditingValue(
        text: 'for i in range(5):\n        ',
        selection: TextSelection.collapsed(offset: 27),
      );

      expect(controller.deleteIndentationUnit(), isTrue);
      expect(controller.text.text, 'for i in range(5):\n    ');
      expect(controller.text.selection.baseOffset, 23);
    });

    test('backspace leaves spaces inside source text to the editor', () {
      controller.text.value = const TextEditingValue(
        text: '    print',
        selection: TextSelection.collapsed(offset: 9),
      );

      expect(controller.deleteIndentationUnit(), isFalse);
      expect(controller.text.text, '    print');
    });

    test('completion replaces only the active token', () {
      controller.text.value = const TextEditingValue(
        text: 'value = pri + 1',
        selection: TextSelection.collapsed(offset: 11),
      );

      controller.applyCompletion(
        const ReplCompletionItem(
          label: 'print',
          insertText: 'print',
          replaceStart: 8,
          replaceEnd: 11,
          kind: ReplCompletionKind.builtin,
          source: ReplCompletionSource.staticCatalog,
        ),
      );

      expect(controller.text.text, 'value = print + 1');
      expect(controller.text.selection.baseOffset, 13);
    });

    test('applies a completion to the text it was requested for', () {
      controller.text.value = const TextEditingValue(
        text: 'pri',
        selection: TextSelection.collapsed(offset: 3),
      );
      // The popup was requested for "pri"; the user typed one more character
      // before accepting the item.
      controller.text.value = const TextEditingValue(
        text: 'prin',
        selection: TextSelection.collapsed(offset: 4),
      );

      controller.applyCompletion(
        const ReplCompletionItem(
          label: 'print',
          insertText: 'print',
          replaceStart: 0,
          replaceEnd: 3,
          kind: ReplCompletionKind.builtin,
          source: ReplCompletionSource.staticCatalog,
        ),
      );

      expect(controller.text.text, 'print');
      expect(controller.text.selection.baseOffset, 5);
    });

    test('does not apply a completion after the caret leaves the token', () {
      controller.text.value = const TextEditingValue(
        text: 'pri',
        selection: TextSelection.collapsed(offset: 3),
      );
      controller.text.selection = const TextSelection.collapsed(offset: 1);

      controller.applyCompletion(
        const ReplCompletionItem(
          label: 'print',
          insertText: 'print',
          replaceStart: 0,
          replaceEnd: 3,
          kind: ReplCompletionKind.builtin,
          source: ReplCompletionSource.staticCatalog,
        ),
      );

      expect(controller.text.text, 'pri');
      expect(controller.text.selection.baseOffset, 1);
    });

    test('drops a completion the typed text no longer matches', () {
      controller.text.value = const TextEditingValue(
        text: 'pri',
        selection: TextSelection.collapsed(offset: 3),
      );
      controller.text.value = const TextEditingValue(
        text: 'prix',
        selection: TextSelection.collapsed(offset: 4),
      );

      controller.applyCompletion(
        const ReplCompletionItem(
          label: 'print',
          insertText: 'print',
          replaceStart: 0,
          replaceEnd: 3,
          kind: ReplCompletionKind.builtin,
          source: ReplCompletionSource.staticCatalog,
        ),
      );

      expect(controller.text.text, 'prix');
      expect(controller.text.selection.baseOffset, 4);
    });

    test('submits compound input only after an empty line', () {
      controller.text.value = const TextEditingValue(
        text: 'if ready:\n    print(1)',
        selection: TextSelection(baseOffset: 22, extentOffset: 22),
      );

      expect(controller.handleEnter(), isFalse);
      expect(controller.text.text, 'if ready:\n    print(1)\n    ');
      expect(controller.handleEnter(), isTrue);
      expect(controller.canSubmit, isTrue);
    });

    test('ignores brackets inside comments and triple quoted strings', () {
      controller.text.text = "value = '''('''  # [";
      expect(controller.canSubmit, isTrue);
    });

    test('restores the draft after history navigation', () {
      controller.setMode(ReplInteractionMode.prompt);
      controller.text.text = 'first()';
      expect(controller.takeSubmission(), 'first()');
      controller.setMode(ReplInteractionMode.prompt);
      controller.text.text = 'second()';
      expect(controller.takeSubmission(), 'second()');
      controller.setMode(ReplInteractionMode.prompt);
      controller.text.text = 'draft';

      expect(controller.showPreviousHistory(), isTrue);
      expect(controller.text.text, 'second()');
      expect(controller.showPreviousHistory(), isTrue);
      expect(controller.text.text, 'first()');
      expect(controller.showNextHistory(), isTrue);
      expect(controller.text.text, 'second()');
      expect(controller.showNextHistory(), isTrue);
      expect(controller.text.text, 'draft');
    });

    group('readline editing keys', () {
      test('Ctrl+A and Ctrl+E move to the current line bounds', () {
        controller.text.value = const TextEditingValue(
          text: 'first line\nsecond line\nthird',
          selection: TextSelection.collapsed(offset: 16),
        );

        expect(controller.moveToLineStart(), isTrue);
        expect(controller.text.selection.baseOffset, 11);
        expect(controller.moveToLineEnd(), isTrue);
        expect(controller.text.selection.baseOffset, 22);

        // At the very start of the very first line Ctrl+A is a no-op that
        // still leaves a collapsed caret.
        controller.text.value = const TextEditingValue(
          text: 'only',
          selection: TextSelection.collapsed(offset: 0),
        );
        expect(controller.moveToLineStart(), isFalse);
        expect(controller.text.selection.baseOffset, 0);
      });

      test('Ctrl+A moves to the start of the caret line in a block', () {
        controller.text.value = const TextEditingValue(
          text: 'if ready:\n    print(1)',
          selection: TextSelection.collapsed(offset: 20),
        );

        controller.moveToLineStart();

        expect(controller.text.selection.baseOffset, 10);
      });

      test('Ctrl+F and Ctrl+B step one character and stop at the bounds', () {
        controller.text.value = const TextEditingValue(
          text: 'abc',
          selection: TextSelection.collapsed(offset: 1),
        );

        expect(controller.moveForwardCharacter(), isTrue);
        expect(controller.text.selection.baseOffset, 2);
        expect(controller.moveBackwardCharacter(), isTrue);
        expect(controller.text.selection.baseOffset, 1);

        controller.text.value = const TextEditingValue(
          text: 'abc',
          selection: TextSelection.collapsed(offset: 3),
        );
        expect(controller.moveForwardCharacter(), isFalse);
        expect(controller.text.selection.baseOffset, 3);

        controller.text.value = const TextEditingValue(
          text: 'abc',
          selection: TextSelection.collapsed(offset: 0),
        );
        expect(controller.moveBackwardCharacter(), isFalse);
        expect(controller.text.selection.baseOffset, 0);
      });

      test('Ctrl+F and Ctrl+B treat a surrogate pair as one character', () {
        controller.text.value = const TextEditingValue(
          text: 'a😀b',
          selection: TextSelection.collapsed(offset: 1),
        );

        controller.moveForwardCharacter();
        expect(controller.text.selection.baseOffset, 3);

        controller.moveBackwardCharacter();
        expect(controller.text.selection.baseOffset, 1);
      });

      test('Ctrl+K deletes to the end of the current line only', () {
        controller.text.value = const TextEditingValue(
          text: 'keep\ncut this\nkeep too',
          selection: TextSelection.collapsed(offset: 7),
        );

        expect(controller.deleteToLineEnd(), isTrue);
        expect(controller.text.text, 'keep\ncu\nkeep too');
        expect(controller.text.selection.baseOffset, 7);
      });

      test('Ctrl+U deletes back to the start of the current line', () {
        controller.text.value = const TextEditingValue(
          text: 'keep\ndrop this\nkeep too',
          selection: TextSelection.collapsed(offset: 7),
        );

        expect(controller.deleteToLineStart(), isTrue);
        expect(controller.text.text, 'keep\nop this\nkeep too');
        expect(controller.text.selection.baseOffset, 5);
      });

      test('Ctrl+W deletes the previous word and the gap before it', () {
        controller.text.value = const TextEditingValue(
          text: 'foo bar  ',
          selection: TextSelection.collapsed(offset: 9),
        );

        expect(controller.deletePreviousWord(), isTrue);
        expect(controller.text.text, 'foo ');
        expect(controller.text.selection.baseOffset, 4);

        expect(controller.deletePreviousWord(), isTrue);
        expect(controller.text.text, '');
        expect(controller.text.selection.baseOffset, 0);

        // The line is the boundary: the word on the previous line survives.
        controller.text.value = const TextEditingValue(
          text: 'a\nb c',
          selection: TextSelection.collapsed(offset: 5),
        );
        expect(controller.deletePreviousWord(), isTrue);
        expect(controller.text.text, 'a\nb ');
        expect(controller.text.selection.baseOffset, 4);
        expect(controller.deletePreviousWord(), isTrue);
        expect(controller.text.text, 'a\n');
        expect(controller.text.selection.baseOffset, 2);
        expect(controller.deletePreviousWord(), isFalse);
        expect(controller.text.text, 'a\n');
      });

      test('every command collapses a selection to the caret first', () {
        controller.text.value = const TextEditingValue(
          text: 'hello world',
          selection: TextSelection(baseOffset: 0, extentOffset: 5),
        );

        // Extent is the caret the user sees, so Ctrl+F continues from there.
        expect(controller.moveForwardCharacter(), isTrue);
        expect(controller.text.selection.baseOffset, 6);
        expect(controller.text.text, 'hello world');

        controller.text.value = const TextEditingValue(
          text: 'hello world',
          selection: TextSelection(baseOffset: 11, extentOffset: 6),
        );
        expect(controller.deleteToLineEnd(), isTrue);
        expect(controller.text.text, 'hello ');
        expect(controller.text.selection.baseOffset, 6);

        controller.text.value = const TextEditingValue(
          text: 'hello world',
          selection: TextSelection(baseOffset: 8, extentOffset: 2),
        );
        expect(controller.deleteToLineStart(), isTrue);
        expect(controller.text.text, 'llo world');
        expect(controller.text.selection.baseOffset, 0);
      });

      test('the commands are no-ops on an empty line', () {
        controller.text.value = const TextEditingValue(
          text: 'a\n\nb',
          selection: TextSelection.collapsed(offset: 2),
        );

        expect(controller.moveToLineStart(), isFalse);
        expect(controller.moveToLineEnd(), isFalse);
        expect(controller.deleteToLineStart(), isFalse);
        expect(controller.deleteToLineEnd(), isFalse);
        expect(controller.deletePreviousWord(), isFalse);
        expect(controller.text.text, 'a\n\nb');
        expect(controller.text.selection.baseOffset, 2);
      });
    });
  });

  test('formats multiline input as a clean local transcript', () {
    final payload = formatReplSubmissionEcho(
      'for i in range(5):\n    print(i)\n\n',
    );

    expect(payload, 'for i in range(5):\r\n...     print(i)\r\n');
  });

  test('formats a single line without adding a continuation prompt', () {
    expect(formatReplSubmissionEcho('print(1)'), 'print(1)\r\n');
  });

  test('tracks prompts across fragmented output', () {
    final modes = <ReplInteractionMode>[];
    final tracker = ReplPromptTracker(onMode: modes.add);

    tracker.add('boot\n>');
    tracker.add('>> ');
    tracker.add('\n... ');

    expect(modes, [
      ReplInteractionMode.prompt,
      ReplInteractionMode.continuation,
    ]);
  });

  test('tracks prompts wrapped in ANSI output and split escape sequences', () {
    final modes = <ReplInteractionMode>[];
    final tracker = ReplPromptTracker(onMode: modes.add);

    tracker.add('\x1b[32');
    tracker.add('m>>> \x1b[0m');
    tracker.add('\n\x1b[33m.');
    tracker.add('.. \x1b[0m');

    expect(modes, [
      ReplInteractionMode.prompt,
      ReplInteractionMode.continuation,
    ]);
  });

  test('reset discards an incomplete ANSI sequence', () {
    final modes = <ReplInteractionMode>[];
    final tracker = ReplPromptTracker(onMode: modes.add);

    tracker.add('\x1b[');
    tracker.reset();
    tracker.add('>>> ');

    expect(modes, [ReplInteractionMode.unknown, ReplInteractionMode.prompt]);
  });

  group('history buckets', () {
    late Directory dir;
    final controllers = <ReplInputController>[];

    ReplInputController make({String bucket = '', ReplHistoryStore? store}) {
      final controller = ReplInputController(
        store: store ?? ReplHistoryStore(directory: dir.path),
        deviceBucket: bucket,
      );
      controllers.add(controller);
      return controller;
    }

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('pyrite_repl_bucket_');
    });

    tearDown(() async {
      for (final controller in controllers) {
        controller.dispose();
      }
      controllers.clear();
      // dispose() writes the history out in the background; deleting the
      // directory under it fails on Windows until that write has closed.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    ReplHistoryStore store() => ReplHistoryStore(directory: dir.path);

    /// The command the Up-arrow would show, or null when history is empty.
    String? pageBack(ReplInputController controller) =>
        controller.showPreviousHistory() ? controller.text.text : null;

    test('a command recorded on one device does not leak to another', () async {
      final controller = make(bucket: 'COM3');

      controller.text.text = 'import webrepl';
      controller.takeSubmission();
      await controller.flushHistory();

      await controller.useDeviceBucket('COM7');

      expect(controller.deviceBucket, 'COM7');
      expect(pageBack(controller), isNull);
    });

    test('reconnecting restores the device history', () async {
      final history = store();
      await history.save('COM3', ['a', 'b', 'c']);

      final controller = make(bucket: 'COM7', store: history);

      await controller.useDeviceBucket('COM3');

      expect(pageBack(controller), 'c');
    });

    test('switching away writes the device history out first', () async {
      final history = store();
      final controller = make(bucket: 'COM3', store: history);

      controller.text.text = 'repl.enter()';
      controller.takeSubmission();
      await controller.useDeviceBucket('COM7');

      expect(await history.load('COM3'), ['repl.enter()']);
    });

    test('the in-progress line survives a device switch', () async {
      final controller = make();

      controller.text.text = 'half typed';
      await controller.useDeviceBucket('COM3');

      // Rebucketing is a storage concern; the console's own draft is not.
      expect(controller.text.text, 'half typed');
    });

    test('switching to the same bucket is a no-op', () async {
      final controller = make(bucket: 'COM3');

      controller.text.text = 'kept';
      await controller.useDeviceBucket('COM3');

      expect(controller.text.text, 'kept');
    });
  });
}
