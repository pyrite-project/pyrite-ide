import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:pyrite_ide/core/services/file/file_clipboard.dart';

void main() {
  late Directory first;
  late Directory second;

  setUp(() async {
    first = await Directory.systemTemp.createTemp('pyrite_clipboard_a_');
    second = await Directory.systemTemp.createTemp('pyrite_clipboard_b_');
  });

  tearDown(() async {
    for (final directory in [first, second]) {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    }
  });

  FileClipboardEntry entry(String absolutePath, {bool isDirectory = false}) =>
      FileClipboardEntry(path: absolutePath, isDirectory: isDirectory);

  test('copy keeps order and drops duplicate paths', () {
    final notifier = FileClipboardNotifier();

    notifier.copy([
      entry(path.join(first.path, 'b.py')),
      entry(path.join(first.path, 'a.py')),
      entry(path.join(first.path, 'b.py')),
    ]);

    expect(notifier.state.paths, [
      path.join(first.path, 'b.py'),
      path.join(first.path, 'a.py'),
    ]);
    expect(notifier.state.entries.first.isDirectory, isFalse);
  });

  test('copy keeps the node kind next to the path', () {
    final notifier = FileClipboardNotifier();

    notifier.copy([
      entry(path.join(first.path, 'src'), isDirectory: true),
      entry(path.join(first.path, 'src', 'main.py')),
    ]);

    expect(notifier.state.entries.map((entry) => entry.isDirectory), [
      true,
      false,
    ]);
  });

  test('copy normalizes separators so a paste target check stays honest', () {
    final notifier = FileClipboardNotifier();

    notifier.copy([entry(path.join(first.path, 'src', 'main.py'))]);

    expect(
      notifier.state.paths.single,
      path.normalize(path.join(first.path, 'src', 'main.py')),
    );
  });

  test('closing the workspace empties the clipboard', () {
    final notifier = FileClipboardNotifier();
    notifier.copy([entry(path.join(first.path, 'main.py'))]);

    notifier.retainInside(null);

    expect(notifier.state.isEmpty, isTrue);
  });

  test('switching workspace drops entries from the previous project', () {
    final notifier = FileClipboardNotifier();
    notifier.copy([
      entry(path.join(first.path, 'main.py')),
      entry(path.join(second.path, 'other.py')),
    ]);

    notifier.retainInside(second.path);

    expect(notifier.state.paths, [path.join(second.path, 'other.py')]);
  });

  test('staying in the same workspace keeps the clipboard untouched', () {
    final notifier = FileClipboardNotifier();
    final copied = entry(path.join(first.path, 'main.py'));
    notifier.copy([copied]);

    notifier.retainInside(first.path);

    expect(notifier.state.paths, [copied.path]);
  });

  test('paste target for a folder is the folder, for a file its parent', () {
    final file = path.join(first.path, 'src', 'main.py');

    expect(
      pasteTargetForNode(nodePath: first.path, isFolder: true),
      first.path,
    );
    expect(
      pasteTargetForNode(nodePath: file, isFolder: false),
      path.join(first.path, 'src'),
    );
  });
}
