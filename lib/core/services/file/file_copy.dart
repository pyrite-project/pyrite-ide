import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:pyrite_ide/core/services/logging/app_log.dart';

// ---------------------------------------------------------------------------
// Copying local paths (tree copy/paste)
// ---------------------------------------------------------------------------
//
// The paste action duplicates what the clipboard holds; it never removes the
// source. Everything here works on absolute paths and plain `dart:io`, so the
// rules that matter -- clone a folder tree, never overwrite a name, keep going
// after one bad entry -- are testable against a temporary directory without a
// widget tree.

/// One source path that did not make it into the destination.
class FileCopyFailure {
  const FileCopyFailure(this.sourcePath, this.error);

  /// Absolute path of the item that failed; the item may already have been
  /// created if the failure happened part way through a folder tree.
  final String sourcePath;

  final Object error;

  @override
  String toString() => 'FileCopyFailure($sourcePath, $error)';
}

/// Everything a paste did, in one value.
///
/// A batch is reported as a whole because a paste is one user gesture: the
/// caller shows one message with both counts instead of a toast per path.
class FileCopyOutcome {
  const FileCopyOutcome({
    required this.copiedPaths,
    required this.failures,
    this.skippedLinks = 0,
  });

  /// Absolute destination paths the paste created.
  final List<String> copiedPaths;

  /// Paths that were skipped after an error; the rest of the batch went on.
  final List<FileCopyFailure> failures;

  /// Symbolic links that were left alone (see [copyPathsIntoDirectory]).
  final int skippedLinks;

  bool get hasFailures => failures.isNotEmpty;

  bool get isEmpty => copiedPaths.isEmpty && failures.isEmpty;
}

/// Why a paste target cannot receive [sourcePath], or `null` when it can.
enum PasteTargetProblem {
  /// The source folder is the target, or the target lives inside it.
  ///
  /// A recursive copy into its own subtree would keep discovering the files it
  /// just wrote, so this is refused before anything is created.
  intoItself,

  /// The target path does not exist (a deleted folder, an unmounted share).
  missing,

  /// The target exists but is a file, so nothing can be pasted into it.
  notADirectory,
}

/// Pure path check for [PasteTargetProblem.intoItself].
///
/// The tree menu calls this while the menu is being built, where touching the
/// disk is not an option: the answer depends only on the two paths.
PasteTargetProblem? structuralPasteProblem({
  required String sourcePath,
  required bool sourceIsDirectory,
  required String targetDirectory,
}) {
  if (!sourceIsDirectory) return null;
  final source = path.normalize(sourcePath);
  final target = path.normalize(targetDirectory);
  if (path.equals(source, target) || path.isWithin(source, target)) {
    return PasteTargetProblem.intoItself;
  }
  return null;
}

/// Full check for [sourcePath] -> [targetDirectory], including disk state.
///
/// The structural answer wins: a folder pasted into its own subtree is refused
/// with the reason the user can act on, even when the folder was already
/// deleted.
Future<PasteTargetProblem?> inspectPasteTarget({
  required String sourcePath,
  required bool sourceIsDirectory,
  required String targetDirectory,
}) async {
  final structural = structuralPasteProblem(
    sourcePath: sourcePath,
    sourceIsDirectory: sourceIsDirectory,
    targetDirectory: targetDirectory,
  );
  if (structural != null) return structural;

  final type = await FileSystemEntity.type(targetDirectory, followLinks: false);
  if (type == FileSystemEntityType.notFound) {
    return PasteTargetProblem.missing;
  }
  // A link may point at a folder; only a plain directory is a safe place to
  // write, because following a link can leave the workspace (or loop).
  if (type != FileSystemEntityType.directory) {
    return PasteTargetProblem.notADirectory;
  }
  return null;
}

/// Copies every entry of [sourcePaths] into [targetDirectory].
///
/// Rules this implements, each chosen to keep a single gesture predictable:
/// * an existing name is never replaced; the copy gets `name copy.ext` and,
///   on the next clash, `name copy 2.ext` (folders have no extension);
/// * folders are copied recursively, and symbolic links are skipped rather
///   than followed -- following them could duplicate a whole tree twice or
///   escape the workspace;
/// * one failing entry does not abort the batch: it is logged and summarised
///   in [FileCopyOutcome.failures], and the remaining paths are still copied.
Future<FileCopyOutcome> copyPathsIntoDirectory({
  required Iterable<String> sourcePaths,
  required String targetDirectory,
}) async {
  final copiedPaths = <String>[];
  final failures = <FileCopyFailure>[];
  var skippedLinks = 0;

  try {
    await Directory(targetDirectory).create(recursive: true);
  } catch (error) {
    // Every item would fail the same way, so report once per source instead of
    // attempting each copy against a directory that cannot exist.
    for (final sourcePath in sourcePaths) {
      failures.add(FileCopyFailure(sourcePath, error));
    }
    AppLog.w(
      'file-copy',
      'cannot create paste target: $targetDirectory',
      error: error,
    );
    return FileCopyOutcome(copiedPaths: copiedPaths, failures: failures);
  }

  for (final sourcePath in sourcePaths) {
    try {
      final targetPath = await nextCopyPath(sourcePath, targetDirectory);
      final type = await FileSystemEntity.type(sourcePath, followLinks: false);
      switch (type) {
        case FileSystemEntityType.file:
          await File(sourcePath).copy(targetPath);
        case FileSystemEntityType.directory:
          skippedLinks += await _copyDirectoryContents(
            sourceDirectory: sourcePath,
            targetDirectory: targetPath,
            failures: failures,
          );
        case FileSystemEntityType.link:
          // Counted, not reported as a failure: skipping is the documented
          // behaviour, and a link on its own is not something the user can fix
          // from the paste message.
          skippedLinks++;
          continue;
        default:
          throw FileSystemException('source path is missing', sourcePath);
      }
      copiedPaths.add(targetPath);
    } catch (error) {
      failures.add(FileCopyFailure(sourcePath, error));
      AppLog.w('file-copy', 'copy failed: $sourcePath', error: error);
    }
  }

  AppLog.i(
    'file-copy',
    'pasted ${copiedPaths.length} of ${failures.length + copiedPaths.length} '
        'paths into $targetDirectory (skipped $skippedLinks links)',
  );
  return FileCopyOutcome(
    copiedPaths: copiedPaths,
    failures: failures,
    skippedLinks: skippedLinks,
  );
}

/// Destination for a copy of [sourcePath] that does not overwrite anything.
///
/// `name copy.ext` first, then `name copy 2.ext` and up. The scheme is fixed
/// rather than "name (1).ext" because a paste of several files keeps every
/// copy visibly related to its source, and a user can tell a paste from a
/// re-download or an import by the name alone.
Future<String> nextCopyPath(String sourcePath, String targetDirectory) async {
  final name = path.basename(sourcePath);
  // `followLinks: false` keeps a link's own name in play instead of reading
  // through it, so a linked folder is treated as a folder by name only.
  final isDirectory =
      await FileSystemEntity.type(sourcePath, followLinks: false) ==
      FileSystemEntityType.directory;
  // `path.extension` on a folder would treat a dotted folder name as a file
  // name; folders keep their whole name and only gain the suffix.
  final extension = isDirectory ? '' : path.extension(name);
  final stem = isDirectory
      ? name
      : name.substring(0, name.length - extension.length);

  var attempt = 1;
  while (true) {
    final candidateName = attempt == 1
        ? '$stem copy$extension'
        : '$stem copy $attempt$extension';
    final candidate = path.join(targetDirectory, candidateName);
    // Both kinds are checked: a copy must never land on an existing file, and
    // a folder copy must not try to write into an existing folder either.
    // `followLinks: false` also treats a link as an occupant.
    if (await FileSystemEntity.type(candidate, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return candidate;
    }
    attempt++;
    if (attempt > 10000) {
      throw FileSystemException(
        'cannot find a free copy name for $sourcePath',
        targetDirectory,
      );
    }
  }
}

/// Recursive clone; returns the number of links skipped.
Future<int> _copyDirectoryContents({
  required String sourceDirectory,
  required String targetDirectory,
  required List<FileCopyFailure> failures,
}) async {
  await Directory(targetDirectory).create(recursive: true);

  final List<FileSystemEntity> entries;
  try {
    // `followLinks: false` is what turns a symbolic link into a [Link] entry,
    // so the loop below can see (and skip) it instead of reading through it.
    entries = await Directory(
      sourceDirectory,
    ).list(followLinks: false).toList();
  } catch (error) {
    failures.add(FileCopyFailure(sourceDirectory, error));
    AppLog.w('file-copy', 'cannot list $sourceDirectory', error: error);
    return 0;
  }

  var skippedLinks = 0;
  for (final entry in entries) {
    final targetPath = path.join(targetDirectory, path.basename(entry.path));
    if (entry is Link) {
      skippedLinks++;
      continue;
    }
    if (entry is Directory) {
      skippedLinks += await _copyDirectoryContents(
        sourceDirectory: entry.path,
        targetDirectory: targetPath,
        failures: failures,
      );
      continue;
    }
    try {
      await File(entry.path).copy(targetPath);
    } catch (error) {
      failures.add(FileCopyFailure(entry.path, error));
      AppLog.w('file-copy', 'copy failed: ${entry.path}', error: error);
    }
  }
  return skippedLinks;
}
