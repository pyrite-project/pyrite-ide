import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:pyrite_ide/core/services/logging/app_log.dart';

/// Name of the ignore list read from the local workspace root.
///
/// The file is a plain list of workspace-relative paths, one per line: `#`
/// starts a comment and blank lines are skipped.
///
/// The list has two consumers, both of which must honour it:
/// * the sync preview, which starts the matching rows unchecked — nothing is
///   deleted, and every ignored row can still be ticked by hand;
/// * folder uploads (`BoardTransfer.uploadFolder`), which skip the matching
///   paths entirely so a `build/` or `node_modules/` tree never reaches the
///   board's small filesystem.
///
/// Uploading one explicitly selected file still transfers it: the ignore list
/// describes trees, not a single deliberate action.
const String syncIgnoreFileName = '.pyrsyncignore';

/// One parsed line of a `.pyrsyncignore` file.
///
/// Matching keeps the parts of `.gitignore` that matter for a flat path list:
/// * `*` matches inside one path segment, `**` spans segments, `?` matches a
///   single character;
/// * a pattern without a `/` matches at any depth, so `build` also covers
///   `sub/build`;
/// * a pattern that matches a directory also matches everything below it, so
///   `build` covers `build/out.bin` without needing a trailing `/*`.
class SyncIgnorePattern {
  SyncIgnorePattern._(this.pattern, this._matcher);

  /// Normalized text of the line this pattern was built from.
  final String pattern;

  final RegExp _matcher;

  /// Parses one line, returning `null` for blanks and comments.
  static SyncIgnorePattern? tryParse(String line) {
    // Windows-authored files use `\` separators; treat them as `/` so the same
    // list works on every platform the IDE runs on.
    var text = line.trim().replaceAll('\\', '/');
    if (text.isEmpty || text.startsWith('#')) return null;
    // Every path compared against a pattern is relative to the sync root, so a
    // leading `/` or `./` only restates that.
    while (text.startsWith('/')) {
      text = text.substring(1);
    }
    while (text.startsWith('./')) {
      text = text.substring(2);
    }
    // A trailing slash marks a directory; matching a directory already covers
    // its contents, so the marker does not change the semantics here.
    while (text.endsWith('/')) {
      text = text.substring(0, text.length - 1);
    }
    if (text.isEmpty) return null;

    final anchored = text.contains('/');
    final buffer = StringBuffer('^');
    // Unanchored patterns match a path segment at any depth.
    if (!anchored) buffer.write(r'(?:.*/)?');
    for (var index = 0; index < text.length; index++) {
      final char = text[index];
      if (char == '*') {
        final doubleStar = index + 1 < text.length && text[index + 1] == '*';
        if (!doubleStar) {
          buffer.write(r'[^/]*');
          continue;
        }
        index++;
        if (index + 1 < text.length && text[index + 1] == '/') {
          // `**/` also matches zero directories.
          index++;
          buffer.write(r'(?:.*/)?');
        } else {
          buffer.write('.*');
        }
      } else if (char == '?') {
        buffer.write(r'[^/]');
      } else {
        buffer.write(RegExp.escape(char));
      }
    }
    // Anything below a matched directory is matched too.
    buffer.write(r'(?:/.*)?$');
    return SyncIgnorePattern._(text, RegExp(buffer.toString()));
  }

  /// Whether [relativePath] is this pattern or lives below it.
  bool matches(String relativePath) => _matcher.hasMatch(relativePath);

  @override
  String toString() => 'SyncIgnorePattern($pattern)';
}

/// The paths a workspace asked the sync preview to leave alone.
class SyncIgnoreRules {
  const SyncIgnoreRules(this.patterns);

  const SyncIgnoreRules.empty() : patterns = const <SyncIgnorePattern>[];

  /// Patterns in file order; empty means "nothing was configured".
  final List<SyncIgnorePattern> patterns;

  bool get isEmpty => patterns.isEmpty;

  bool get isNotEmpty => patterns.isNotEmpty;

  /// Whether [relativePath] should start the preview unchecked.
  ///
  /// The `.pyrsyncignore` file itself is always ignored: it configures the IDE,
  /// it is not part of the program the board should run.
  bool shouldIgnore(String relativePath) {
    final normalized = _normalizeRelative(relativePath);
    if (normalized.isEmpty) return false;
    if (normalized == syncIgnoreFileName) return true;
    for (final pattern in patterns) {
      if (pattern.matches(normalized)) return true;
    }
    return false;
  }

  /// Parses the whole file. Malformed lines are dropped instead of aborting the
  /// parse, so one bad line cannot disable the rest of the list.
  static SyncIgnoreRules parse(String content) {
    final patterns = <SyncIgnorePattern>[];
    for (final line in const LineSplitter().convert(content)) {
      final pattern = SyncIgnorePattern.tryParse(line);
      if (pattern != null) patterns.add(pattern);
    }
    return SyncIgnoreRules(patterns);
  }

  @override
  String toString() => 'SyncIgnoreRules(${patterns.length} patterns)';
}

String _normalizeRelative(String relativePath) {
  var normalized = relativePath.replaceAll('\\', '/');
  while (normalized.startsWith('./')) {
    normalized = normalized.substring(2);
  }
  if (normalized.startsWith('/')) normalized = normalized.substring(1);
  return normalized;
}

/// Reads `<localRoot>/.pyrsyncignore`.
///
/// A missing file is the normal case and yields no rules. An unreadable file
/// degrades to "no rules" after a log line: aborting the sync would be a worse
/// failure than running it with the ignore list unapplied, and the preview
/// still lists every path so the user can see what is about to move.
Future<SyncIgnoreRules> loadSyncIgnoreRules(String localRoot) async {
  final file = File(path.join(localRoot, syncIgnoreFileName));
  try {
    if (!await file.exists()) return const SyncIgnoreRules.empty();
    // `allowMalformed` keeps a stray byte from turning the whole ignore list
    // into an exception; paths are ASCII in practice. A leading BOM is absorbed
    // by the per-line trim in [SyncIgnorePattern.tryParse].
    final content = utf8.decode(await file.readAsBytes(), allowMalformed: true);
    return SyncIgnoreRules.parse(content);
  } on FileSystemException catch (error) {
    debugPrint('[sync] cannot read $syncIgnoreFileName: $error');
    return const SyncIgnoreRules.empty();
  }
}

/// [SyncIgnoreRules] bound to the root they were read from.
///
/// The rules themselves match workspace-relative paths, but a folder upload
/// only knows absolute paths. This wrapper does the translation once, so every
/// caller (sync preview, folder upload, upload pre-flight) applies exactly the
/// same answer for the same file.
class SyncIgnoreFilter {
  const SyncIgnoreFilter({required this.rules, required this.root});

  /// Rules parsed from `<root>/.pyrsyncignore`; empty means "nothing listed".
  final SyncIgnoreRules rules;

  /// Absolute directory the rules are relative to (normally the workspace).
  final String root;

  bool get isEmpty => rules.isEmpty;

  bool get isNotEmpty => rules.isNotEmpty;

  /// Whether [absolutePath] is covered by the ignore list.
  ///
  /// Paths outside [root] are never ignored: the list only describes the
  /// workspace, and a user who drags in an unrelated file means to upload it.
  /// The `.pyrsyncignore` file itself is always ignored (see
  /// [SyncIgnoreRules.shouldIgnore]) so the IDE's own configuration never
  /// lands on the board.
  bool isIgnored(String absolutePath) {
    final normalizedRoot = path.normalize(root);
    final normalizedPath = path.normalize(absolutePath);
    if (!path.isWithin(normalizedRoot, normalizedPath)) return false;
    final relative = path.relative(normalizedPath, from: normalizedRoot);
    if (relative == '.') return false;
    return rules.shouldIgnore(relative);
  }

  @override
  String toString() => 'SyncIgnoreFilter($root, $rules)';
}

/// Reads `<root>/.pyrsyncignore` and binds it to [root].
///
/// Always returns a filter: even an empty or missing list still hides the
/// `.pyrsyncignore` file itself from folder uploads.
Future<SyncIgnoreFilter> loadSyncIgnoreFilter(String root) async =>
    SyncIgnoreFilter(rules: await loadSyncIgnoreRules(root), root: root);

// ---------------------------------------------------------------------------
// Writing the ignore list
// ---------------------------------------------------------------------------

/// Header written when the file is created.
///
/// A bare list of paths with no title invites the file to be deleted as a
/// leftover; two comment lines are enough to explain what it belongs to and
/// that it is parsed rather than read by hand.
const String _syncIgnoreHeader =
    '# Paths in this file are skipped when syncing this project to the board.\n'
    '# One workspace-relative path per line; a line starting with # is a comment.\n';

/// What [appendSyncIgnoreEntries] did, so the caller can say it once.
class SyncIgnoreAppendResult {
  const SyncIgnoreAppendResult({
    required this.added,
    required this.existing,
    required this.outsideRoot,
  });

  /// Workspace-relative paths that were written, in input order.
  final List<String> added;

  /// Paths already present (after the same normalization used for matching).
  final List<String> existing;

  /// Paths skipped because they are not inside the workspace. Kept as a count
  /// rather than a list: they cannot be written into a root-relative list, and
  /// one number is all the message needs.
  final int outsideRoot;

  bool get isEmpty => added.isEmpty && existing.isEmpty;
}

/// Adds [absolutePaths] to `<root>/.pyrsyncignore`, creating the file when it
/// does not exist yet.
///
/// Written paths are workspace-relative with `/` separators, because that is
/// what [SyncIgnorePattern] matches against on every platform. Duplicates are
/// detected against the existing lines with the same tolerance the parser
/// applies (`./` prefix, surrounding whitespace, `\` separators), so a line the
/// user typed by hand is recognized and not written twice. Existing comments
/// and blank lines are preserved verbatim -- this only appends.
Future<SyncIgnoreAppendResult> appendSyncIgnoreEntries({
  required Directory root,
  required Iterable<String> absolutePaths,
}) async {
  final file = File(path.join(root.path, syncIgnoreFileName));
  var content = '';
  if (await file.exists()) {
    // `allowMalformed` mirrors the reader: one stray byte must not stop the
    // user from adding to a list they can see and edit.
    content = utf8.decode(await file.readAsBytes(), allowMalformed: true);
  }

  final seen = <String>{
    for (final line in const LineSplitter().convert(content))
      if (!line.trim().startsWith('#')) _normalizeIgnoreEntry(line),
  }..removeWhere((entry) => entry.isEmpty);

  final added = <String>[];
  final existing = <String>[];
  var outsideRoot = 0;
  final normalizedRoot = path.normalize(root.path);
  for (final absolutePath in absolutePaths) {
    final normalized = path.normalize(absolutePath);
    // A list that is relative to the workspace cannot describe anything
    // outside it, and silently dropping the item is better than writing a
    // pattern that would never match.
    if (!path.isWithin(normalizedRoot, normalized)) {
      outsideRoot++;
      continue;
    }
    final relative = _normalizeIgnoreEntry(
      path.relative(normalized, from: normalizedRoot),
    );
    if (relative.isEmpty) continue;
    if (seen.add(relative)) {
      added.add(relative);
    } else {
      existing.add(relative);
    }
  }

  if (added.isEmpty) {
    return SyncIgnoreAppendResult(
      added: const [],
      existing: existing,
      outsideRoot: outsideRoot,
    );
  }

  final buffer = StringBuffer();
  if (content.isEmpty) {
    buffer.write(_syncIgnoreHeader);
  } else {
    buffer.write(content);
    // A file without a final newline would otherwise glue the new entry onto
    // the last line the user wrote.
    if (!content.endsWith('\n')) buffer.write('\n');
  }
  for (final entry in added) {
    buffer.write('$entry\n');
  }
  await file.writeAsString(buffer.toString(), flush: true);

  AppLog.i(
    'sync-ignore',
    'added ${added.length} entries to ${file.path} '
        '(${existing.length} already present, $outsideRoot outside root)',
  );
  return SyncIgnoreAppendResult(
    added: added,
    existing: existing,
    outsideRoot: outsideRoot,
  );
}

/// Compares entries the way the parser reads them: trim, `/` separators, no
/// leading `./` or `/`, no trailing `/`.
String _normalizeIgnoreEntry(String value) {
  var text = value.trim().replaceAll('\\', '/');
  while (text.startsWith('./')) {
    text = text.substring(2);
  }
  while (text.startsWith('/')) {
    text = text.substring(1);
  }
  while (text.endsWith('/')) {
    text = text.substring(0, text.length - 1);
  }
  return text;
}
