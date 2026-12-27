import 'dart:io';
import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:git2dart/git2dart.dart';
import 'package:path/path.dart' as path;
import 'package:pyrite_ide/core/models/settings.dart';
import 'package:pyrite_ide/core/services/editor/file_open_codec.dart';
import 'package:pyrite_ide/core/services/file/file_provider.dart';
import 'package:pyrite_ide/core/services/file/file_rename.dart';
import 'package:pyrite_ide/core/services/file/file_sort.dart';
import 'package:super_tree/super_tree.dart';

// ---------------------------------------------------------------------------
// Local workspace provider (alias)
// ---------------------------------------------------------------------------

final ProviderListenable<Directory?> localWorkspaceProvider = fileProvider;

// ---------------------------------------------------------------------------
// Git-aware tree item types
// ---------------------------------------------------------------------------

class LocalFolderItem extends FolderItem {
  LocalFolderItem(super.name, {this.isGitIgnored = false});

  final bool isGitIgnored;
}

class LocalFileItem extends FileItem {
  LocalFileItem(super.name, {this.isGitIgnored = false});

  final bool isGitIgnored;
}

bool isGitIgnoredItem(FileSystemItem item) {
  return switch (item) {
    LocalFolderItem(:final isGitIgnored) => isGitIgnored,
    LocalFileItem(:final isGitIgnored) => isGitIgnored,
    _ => false,
  };
}

// ---------------------------------------------------------------------------
// Tree building
// ---------------------------------------------------------------------------

String getPattern() {
  if (Platform.isWindows) {
    return "\\";
  }
  return "/";
}

Future<List<TreeNode<FileSystemItem>>> buildFileListItems(
  Stream<FileSystemEntity> datas, {
  FileSortMode sortMode = FileSortMode.byName,
}) async {
  final entities = <FileSystemEntity>[];
  final items = <TreeNode<FileSystemItem>>[];
  final pattern = getPattern();

  try {
    await for (final data in datas) {
      entities.add(data);
    }
  } on FileSystemException {
    // Ignore: macOS sandbox/file permissions may deny some paths.
  }

  final ignoredPaths = await gitIgnoredPaths(entities.map((data) => data.path));
  for (final data in entities) {
    final isIgnored = ignoredPaths.contains(path.normalize(data.path));
    if (data is Directory) {
      items.add(
        TreeNode(
          id: data.path,
          data: LocalFolderItem(
            data.path.split(pattern).last,
            isGitIgnored: isIgnored,
          ),
          canLoadChildren: true,
        ),
      );
    } else {
      items.add(
        TreeNode(
          id: data.path,
          data: LocalFileItem(
            data.path.split(pattern).last,
            isGitIgnored: isIgnored,
          ),
        ),
      );
    }
  }

  items.sort(
    (a, b) => compareLocalFileTreeEntries(
      firstIsFolder: a.data is FolderItem,
      firstName: a.data.name,
      secondIsFolder: b.data is FolderItem,
      secondName: b.data.name,
      mode: sortMode,
    ),
  );
  return items;
}

// ---------------------------------------------------------------------------
// Git ignore support
// ---------------------------------------------------------------------------

/// Whether [filePath] is a git ignore file.
///
/// Editing one of these changes which rows of the local pane are hidden, so a
/// save has to re-read the tree even though the save itself added no file.
bool isGitIgnoreFilePath(String filePath) {
  return path.basename(filePath) == '.gitignore';
}

Future<Set<String>> gitIgnoredPaths(Iterable<String> entityPaths) async {
  final normalizedPaths = entityPaths.map(path.normalize).toList();
  if (normalizedPaths.isEmpty) return const {};

  try {
    final startPath = Directory(normalizedPaths.first).existsSync()
        ? normalizedPaths.first
        : path.dirname(normalizedPaths.first);
    final gitDir = Repository.discover(startPath: startPath);
    final repo = Repository.open(gitDir);
    try {
      final gitRoot = path.normalize(repo.workdir);
      if (gitRoot.isEmpty) return const {};

      final relativePaths = <String, String>{};
      for (final entityPath in normalizedPaths) {
        final isInRepo =
            path.equals(gitRoot, entityPath) ||
            path.isWithin(gitRoot, entityPath);
        if (!isInRepo) continue;
        final relativePath = path
            .relative(entityPath, from: gitRoot)
            .replaceAll('\\', '/');
        relativePaths[relativePath] = entityPath;
      }
      if (relativePaths.isEmpty) return const {};

      final ignored = <String>{};
      for (final entry in relativePaths.entries) {
        if (Ignore.pathIsIgnored(repo: repo, path: entry.key)) {
          ignored.add(entry.value);
        }
      }
      return ignored;
    } finally {
      repo.free();
    }
  } catch (_) {
    return const {};
  }
}

// ---------------------------------------------------------------------------
// System file dialogs
// ---------------------------------------------------------------------------

Future<File?> sysGetFile() async {
  final XFile? file = await openFile();
  if (file != null) {
    return File(file.path);
  } else {
    return null;
  }
}

Future<File?> sysCreateFile() async {
  final FileSaveLocation? path0 = await getSaveLocation();
  File? file;
  if (path0 != null) {
    final String path = path0.path;
    file = File(path);
    await file.create();
  } else {
    file = null;
  }
  return file;
}

/// Writes [content] to a user-chosen path.
///
/// [encoding] and [byteOrderMark] reproduce the source file's character set, so
/// saving a GBK or UTF-16 buffer to a new name does not transcode it to UTF-8.
/// Returns the written path, or null when the user cancelled.
Future<String?> sysSaveAs(
  String content, {
  String? encoding,
  bool byteOrderMark = false,
}) async {
  final FileSaveLocation? path0 = await getSaveLocation();
  if (path0 == null) return null;
  final file = File(path0.path);
  await file.create();
  if (encoding == null && !byteOrderMark) {
    await file.writeAsString(content, flush: true);
  } else {
    await file.writeAsBytes(
      encodeFileText(content, encoding: encoding, byteOrderMark: byteOrderMark),
      flush: true,
    );
  }
  return file.path;
}

// ---------------------------------------------------------------------------
// Basic file operations
// ---------------------------------------------------------------------------

Future<Stream<FileSystemEntity>> getFileList(String path) async {
  return Directory(path).list();
}

Future<String> renameDir(String sourcePath, String newName) async {
  final targetPath = renamedLocalSiblingPath(sourcePath, newName);
  await _ensureRenameTargetAvailable(sourcePath, targetPath);
  if (path.normalize(sourcePath) != path.normalize(targetPath)) {
    await Directory(sourcePath).rename(targetPath);
  }
  return targetPath;
}

Future<String> renameFile(String sourcePath, String newName) async {
  final targetPath = renamedLocalSiblingPath(sourcePath, newName);
  await _ensureRenameTargetAvailable(sourcePath, targetPath);
  if (path.normalize(sourcePath) != path.normalize(targetPath)) {
    await File(sourcePath).rename(targetPath);
  }
  return targetPath;
}

Future<void> _ensureRenameTargetAvailable(
  String sourcePath,
  String targetPath,
) async {
  if (path.equals(sourcePath, targetPath)) return;
  final targetType = await FileSystemEntity.type(
    targetPath,
    followLinks: false,
  );
  if (targetType == FileSystemEntityType.notFound) return;
  // On a case-insensitive filesystem — Windows, and the default macOS volume —
  // a case-only rename finds the source itself at the target path. That is not
  // a collision: the user is respelling one file, and treating it as a
  // collision made renaming `Foo.py` to `foo.py` impossible.
  if (await FileSystemEntity.identical(sourcePath, targetPath)) return;
  throw FileRenameTargetExistsException(targetPath);
}

Future<void> deleteDir(String path) async {
  final directory = Directory(path);
  await directory.delete(recursive: true);
}

Future<void> deleteFile(String path) async {
  final file = File(path);
  await file.delete();
}

Future<String> getFileContent(String path) async {
  final file = File(path);
  return await file.readAsString();
}

// ---------------------------------------------------------------------------
// Unique name generators
// ---------------------------------------------------------------------------

Future<String> createFileWithUniqueName(String desiredPath) async {
  final uniquePath = await getUniqueFilePath(desiredPath);

  final directory = path.dirname(uniquePath);
  await Directory(directory).create(recursive: true);

  final file = File(uniquePath);
  await file.create();

  return uniquePath;
}

Future<String> getUniqueFilePath(
  String originalPath, {
  int maxAttempts = 10000,
}) async {
  if (!await File(originalPath).exists()) {
    return originalPath;
  }

  final directory = path.dirname(originalPath);
  final basename = path.basenameWithoutExtension(originalPath);
  final extension = path.extension(originalPath);

  int attempt = 1;
  while (attempt <= maxAttempts) {
    final candidatePath = path.join(
      directory,
      '$basename ($attempt)$extension',
    );
    if (!await File(candidatePath).exists()) {
      return candidatePath;
    }
    attempt++;
  }

  throw Exception('无法生成唯一文件名，已达最大尝试次数 ($maxAttempts)');
}

Future<String> getUniqueFolderPath(
  String desiredPath, {
  int maxAttempts = 10000,
}) async {
  if (!await Directory(desiredPath).exists()) {
    return desiredPath;
  }
  final dir = path.dirname(desiredPath);
  final basename = path.basename(desiredPath);
  int attempt = 1;
  while (attempt <= maxAttempts) {
    final candidate = path.join(dir, '$basename ($attempt)');
    if (!await Directory(candidate).exists()) {
      return candidate;
    }
    attempt++;
  }
  throw Exception('无法生成唯一文件夹名，已达最大尝试次数 $maxAttempts');
}

Future<String> createFolderWithUniqueName(String desiredPath) async {
  final uniquePath = await getUniqueFolderPath(desiredPath);
  final parentDir = path.dirname(uniquePath);
  await Directory(parentDir).create(recursive: true);
  await Directory(uniquePath).create();
  return uniquePath;
}
