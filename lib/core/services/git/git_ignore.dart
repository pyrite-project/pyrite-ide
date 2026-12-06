import 'dart:convert';
import 'dart:io';

import 'package:git2dart/git2dart.dart';
import 'package:path/path.dart' as path;
import 'package:pyrite_ide/core/services/logging/app_log.dart';

// ---------------------------------------------------------------------------
// Writing .gitignore from the file tree
// ---------------------------------------------------------------------------
//
// `.gitignore` is per-repository, not per-workspace: a workspace can sit in a
// subdirectory of a repo, and the patterns must be relative to the repository
// root or git ignores them. Everything below therefore resolves the work tree
// first and writes to `<workdir>/.gitignore`.

/// Work tree that contains [startPath], or `null` when there is no repository.
///
/// `Repository.discover` walks parent directories, so any path inside a repo
/// answers with that repo. A bare repository has no work tree and no
/// `.gitignore` git would read for the checked-out files, hence the empty
/// `workdir` check. Failure is not an error here: "no repository" is the normal
/// state of a plain folder and only decides whether the menu row appears.
String? discoverGitWorkdir(String startPath) {
  try {
    final gitDir = Repository.discover(startPath: startPath);
    final repo = Repository.open(gitDir);
    try {
      // Checked before `normalize`: an empty workdir normalizes to `.`, which
      // would pass as a usable root and write `.gitignore` into the cwd.
      final workdir = repo.workdir;
      if (workdir.isEmpty) return null;
      return path.normalize(workdir);
    } finally {
      repo.free();
    }
  } catch (error) {
    // Not a repository, a bare one, a permission problem, or a native library
    // that is missing on this platform -- all mean "no menu row".
    AppLog.d('git-ignore', 'no work tree at $startPath', error: error);
    return null;
  }
}

/// What [appendGitIgnoreEntries] did.
class GitIgnoreAppendResult {
  const GitIgnoreAppendResult({
    required this.added,
    required this.existing,
    required this.outsideWorkdir,
  });

  /// Patterns written, relative to the work tree, `/` separated.
  final List<String> added;

  /// Patterns already covered by a line in the file, in input order.
  final List<String> existing;

  /// Paths outside the work tree; git cannot ignore them and they are not
  /// written.
  final int outsideWorkdir;

  bool get isEmpty => added.isEmpty && existing.isEmpty;
}

/// Adds [absolutePaths] to `<workdir>/.gitignore`, creating the file when it
/// does not exist yet.
///
/// Each path becomes a pattern relative to the work tree with `/` separators
/// (a Windows-written `\` would be read by git as an escape). Directories get a
/// trailing `/` so git treats the name as a directory even before it exists in
/// an index. Duplicates ignore that marker, trailing whitespace and a `./`
/// prefix, which is how git reads the same line. Existing content -- in
/// particular the user's comments -- is preserved verbatim and the new
/// patterns are appended.
Future<GitIgnoreAppendResult> appendGitIgnoreEntries({
  required String workdir,
  required Iterable<String> absolutePaths,
}) async {
  final workdirPath = path.normalize(workdir);
  final file = File(path.join(workdirPath, '.gitignore'));
  var content = '';
  if (await file.exists()) {
    content = utf8.decode(await file.readAsBytes(), allowMalformed: true);
  }

  final seen = <String>{
    for (final line in const LineSplitter().convert(content))
      _normalizeGitIgnorePattern(line),
  }..removeWhere((entry) => entry.isEmpty);

  final added = <String>[];
  final existing = <String>[];
  var outsideWorkdir = 0;
  for (final absolutePath in absolutePaths) {
    final normalized = path.normalize(absolutePath);
    if (!path.isWithin(workdirPath, normalized)) {
      outsideWorkdir++;
      continue;
    }
    final relative = path
        .relative(normalized, from: workdirPath)
        .replaceAll('\\', '/');
    if (relative.isEmpty || relative == '.') continue;
    final isDirectory =
        FileSystemEntity.typeSync(normalized, followLinks: false) ==
        FileSystemEntityType.directory;
    final pattern = isDirectory ? '$relative/' : relative;
    if (!seen.add(_normalizeGitIgnorePattern(pattern))) {
      existing.add(pattern);
      continue;
    }
    added.add(pattern);
  }

  if (added.isEmpty) {
    return GitIgnoreAppendResult(
      added: const [],
      existing: existing,
      outsideWorkdir: outsideWorkdir,
    );
  }

  final buffer = StringBuffer();
  if (content.isNotEmpty) {
    buffer.write(content);
    // Appending straight after a last line without a newline would produce one
    // merged pattern that matches neither path.
    if (!content.endsWith('\n')) buffer.write('\n');
  }
  for (final pattern in added) {
    buffer.write('$pattern\n');
  }
  await file.writeAsString(buffer.toString(), flush: true);

  AppLog.i(
    'git-ignore',
    'added ${added.length} patterns to ${file.path} '
        '(${existing.length} already present, $outsideWorkdir outside workdir)',
  );
  return GitIgnoreAppendResult(
    added: added,
    existing: existing,
    outsideWorkdir: outsideWorkdir,
  );
}

/// Comparison key for a `.gitignore` line: no leading `./`, no trailing `/`,
/// no surrounding whitespace.
///
/// Comments and blank lines normalize to a string that cannot collide with a
/// real pattern only because callers drop empties; `#` lines keep their text,
/// so an appended path is never mistaken for a comment.
String _normalizeGitIgnorePattern(String value) {
  var text = value.trim().replaceAll('\\', '/');
  while (text.startsWith('./')) {
    text = text.substring(2);
  }
  while (text.endsWith('/')) {
    text = text.substring(0, text.length - 1);
  }
  return text;
}
