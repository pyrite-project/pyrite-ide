import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

// ---------------------------------------------------------------------------
// Internal file clipboard
// ---------------------------------------------------------------------------
//
// The tree's copy/paste is deliberately independent of the OS clipboard: the
// system clipboard would hand arbitrary text to other apps, and a paste from
// another app would have no local workspace meaning. Holding absolute paths in
// a provider also lets the paste act on the tree's current selection state.
//
// This file knows nothing about the workspace provider: pruning against the
// open folder is wired by the local tree (see `local_tree.dart`), which is
// already the place that reacts to workspace changes.

/// One copied item, with the kind of node it was copied from.
///
/// The kind is captured at copy time because the menu needs it synchronously
/// to refuse a folder pasted into its own subtree; probing the disk for every
/// menu build would be the wrong trade.
class FileClipboardEntry {
  const FileClipboardEntry({required this.path, required this.isDirectory});

  /// Absolute, normalized path of the copied item.
  final String path;

  final bool isDirectory;
}

/// Absolute paths that the local tree has copied.
///
/// Copy-only: a paste duplicates, it never removes the source, so there is no
/// "cut" state to keep consistent when the source disappears from under it.
class FileClipboard {
  const FileClipboard(this.entries);

  const FileClipboard.empty() : entries = const <FileClipboardEntry>[];

  final List<FileClipboardEntry> entries;

  bool get isEmpty => entries.isEmpty;

  bool get isNotEmpty => entries.isNotEmpty;

  /// Source paths in copy order, for the IO layer.
  List<String> get paths => [for (final entry in entries) entry.path];
}

class FileClipboardNotifier extends StateNotifier<FileClipboard> {
  FileClipboardNotifier() : super(const FileClipboard.empty());

  /// Replaces the clipboard with [entries], de-duplicated and normalized.
  ///
  /// Order is kept so a multi-item paste creates files in the order the user
  /// picked them, which makes `name copy 2` land on the second source and not
  /// on whichever path happened to be fastest.
  void copy(Iterable<FileClipboardEntry> entries) {
    final unique = <FileClipboardEntry>[];
    final seen = <String>{};
    for (final entry in entries) {
      final normalized = path.normalize(entry.path);
      if (seen.add(normalized)) {
        unique.add(
          FileClipboardEntry(path: normalized, isDirectory: entry.isDirectory),
        );
      }
    }
    state = FileClipboard(List<FileClipboardEntry>.unmodifiable(unique));
  }

  void clear() {
    state = const FileClipboard.empty();
  }

  /// Drops entries that are no longer inside [workspaceRoot].
  ///
  /// Called on every workspace change. A null root means "no project open", so
  /// nothing can be pasted into the tree any more and the whole clipboard is
  /// dropped; entries that do not belong to the new root are dropped for the
  /// same reason -- a paste would otherwise write copies into a tree the user
  /// no longer sees.
  void retainInside(String? workspaceRoot) {
    if (state.isEmpty) return;
    if (workspaceRoot == null) {
      clear();
      return;
    }
    final root = path.normalize(workspaceRoot);
    final kept = <FileClipboardEntry>[
      for (final entry in state.entries)
        if (path.isWithin(root, entry.path)) entry,
    ];
    if (kept.length == state.entries.length) return;
    state = kept.isEmpty
        ? const FileClipboard.empty()
        : FileClipboard(List<FileClipboardEntry>.unmodifiable(kept));
  }
}

final StateNotifierProvider<FileClipboardNotifier, FileClipboard>
fileClipboardProvider =
    StateNotifierProvider<FileClipboardNotifier, FileClipboard>(
      (ref) => FileClipboardNotifier(),
    );

/// Resolves the paste target for a tree node: a folder receives the copy
/// inside it, a file receives copies next to itself.
String pasteTargetForNode({required String nodePath, required bool isFolder}) {
  return isFolder ? nodePath : path.dirname(nodePath);
}
