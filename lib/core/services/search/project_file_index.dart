import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;
import 'package:pyrite_ide/core/services/file/file_provider.dart';
import 'package:pyrite_ide/core/services/file/local_backend.dart';
import 'package:pyrite_ide/core/services/file/local_tree.dart';
import 'package:pyrite_ide/core/services/logging/app_log.dart';

/// How many project files the quick-open index keeps before it stops walking.
///
/// The palette only ever shows the best few dozen matches, so a project with
/// tens of thousands of files gains nothing from indexing all of them; the
/// bound is what keeps opening the palette cheap on a large checkout.
const int projectFileIndexLimit = 20000;

/// One file the quick-open index knows about.
class ProjectFileEntry {
  const ProjectFileEntry({
    required this.path,
    required this.relativePath,
    required this.name,
  });

  /// Absolute (though not necessarily resolved) path of the file.
  final String path;

  /// Path relative to the project root, always using `/` separators.
  final String relativePath;

  /// The file's own name, without any directory part.
  final String name;
}

/// Recursively lists the files under [root] for the command palette's quick
/// open.
///
/// The walk skips the `.git` directory and never follows symbolic links, so a
/// link pointing back at an ancestor cannot expand forever. `.gitignore` rules
/// are applied with a single [gitIgnoredPaths] call over the collected paths,
/// which avoids opening the repository once per file. Only metadata is read:
/// file contents are never touched. At most [limit] files are collected; the
/// list is sorted by [ProjectFileEntry.relativePath] so a partial index is
/// still deterministic.
///
/// Returns an empty list when [root] does not exist or cannot be listed.
Future<List<ProjectFileEntry>> scanProjectFiles(
  Directory root, {
  int limit = projectFileIndexLimit,
}) async {
  if (limit <= 0 || !await root.exists()) return const [];

  final rootPath = path.normalize(root.path);
  final candidates = <String>[];

  // Iterative walk: a deep checkout must not be able to overflow the stack,
  // and skipping `.git` has to happen before descending rather than after
  // thousands of git object files were yielded.
  final pending = <Directory>[Directory(rootPath)];
  while (pending.isNotEmpty && candidates.length < limit) {
    final directory = pending.removeLast();
    final List<FileSystemEntity> entities;
    try {
      entities = await directory.list(followLinks: false).toList();
    } on FileSystemException {
      // An unreadable directory (permissions, a mount that went away) is
      // skipped rather than failing the whole index.
      continue;
    }
    entities.sort((a, b) => a.path.compareTo(b.path));

    final childDirectories = <Directory>[];
    for (final entity in entities) {
      if (candidates.length >= limit) break;
      // `followLinks: false` reports symlinks as links; skipping them covers
      // both a link to a file and a link to a directory.
      if (entity is Link) continue;
      if (entity is Directory) {
        if (path.basename(entity.path) == '.git') continue;
        childDirectories.add(entity);
      } else if (entity is File) {
        candidates.add(path.normalize(entity.path));
      }
    }
    // Reversed so the walk visits directories in name order.
    for (var i = childDirectories.length - 1; i >= 0; i--) {
      pending.add(childDirectories[i]);
    }
  }

  if (candidates.isEmpty) return const [];

  final ignored = await gitIgnoredPaths(candidates);
  final entries = <ProjectFileEntry>[];
  for (final filePath in candidates) {
    if (ignored.contains(filePath)) continue;
    entries.add(
      ProjectFileEntry(
        path: filePath,
        relativePath: path
            .relative(filePath, from: rootPath)
            .replaceAll('\\', '/'),
        name: path.basename(filePath),
      ),
    );
  }
  entries.sort(
    (a, b) =>
        a.relativePath.toLowerCase().compareTo(b.relativePath.toLowerCase()),
  );
  return entries;
}

/// How long a cached index is served before the next palette opening refreshes
/// it in the background.
///
/// Nothing watches the filesystem, so a file created by another program (or by
/// a path the tree did not reload for) is otherwise invisible until the
/// workspace reloads. A minute keeps the quick-open list honest without making
/// every opening pay for a walk.
const Duration projectFileIndexFreshness = Duration(seconds: 60);

/// Scans [root] for the quick-open index.
///
/// A typedef rather than a direct [scanProjectFiles] call so tests can count
/// walks without touching the disk twice for the same answer.
typedef ProjectFileScanner =
    Future<List<ProjectFileEntry>> Function(Directory root, {int limit});

/// One completed index scan, tagged with the root and revision it describes.
class ProjectFileIndexSnapshot {
  const ProjectFileIndexSnapshot({
    required this.rootPath,
    required this.revision,
    required this.scannedAt,
    required this.entries,
  });

  /// Normalized workspace path this scan walked.
  final String rootPath;

  /// [projectFileIndexRevisionProvider] value when the scan started.
  final int revision;

  final DateTime scannedAt;
  final List<ProjectFileEntry> entries;
}

/// The quick-open index, cached across command-palette openings.
///
/// The palette's provider is auto-dispose, so re-opening it re-runs the build;
/// that build is where freshness is judged. This cache outlives those builds,
/// so a re-open within [freshness] answers without touching the disk, and an
/// older one answers from the cache first and replaces it afterwards.
class ProjectFileIndexCache {
  ProjectFileIndexCache({
    ProjectFileScanner? scan,
    this.freshness = projectFileIndexFreshness,
    DateTime Function()? clock,
  }) : _scan = scan ?? scanProjectFiles,
       _clock = clock ?? DateTime.now;

  final ProjectFileScanner _scan;

  /// How old a snapshot may be before the next opening refreshes it.
  final Duration freshness;

  final DateTime Function() _clock;

  /// Number of walks this cache has run; a test hook for "did it hit disk?".
  @visibleForTesting
  int scanCount = 0;

  ProjectFileIndexSnapshot? _snapshot;
  Future<void>? _refresh;

  /// The snapshot for [rootPath] at [revision], or `null` when the cache holds
  /// nothing this opening may use.
  ///
  /// A root change or a revision bump both miss: the first means the old paths
  /// describe another project, the second that some of them no longer exist.
  ProjectFileIndexSnapshot? snapshotFor(String rootPath, int revision) {
    final snapshot = _snapshot;
    if (snapshot == null) return null;
    if (snapshot.rootPath != rootPath || snapshot.revision != revision) {
      return null;
    }
    return snapshot;
  }

  bool isFresh(ProjectFileIndexSnapshot snapshot) =>
      _clock().difference(snapshot.scannedAt) < freshness;

  /// Walks [root] now and stores the result as the snapshot for [revision].
  Future<List<ProjectFileEntry>> scan(Directory root, int revision) async {
    final rootPath = path.normalize(root.path);
    scanCount++;
    final entries = await _scan(root, limit: projectFileIndexLimit);
    _snapshot = ProjectFileIndexSnapshot(
      rootPath: rootPath,
      revision: revision,
      scannedAt: _clock(),
      entries: entries,
    );
    return entries;
  }

  /// Refreshes a stale snapshot behind the rows the palette already shows.
  ///
  /// One walk at a time: two openings while a refresh is running share it
  /// instead of starting a second. A failure keeps the previous snapshot —
  /// an index that is a minute old beats an empty or errored palette — and is
  /// logged because no user-visible state changed.
  ///
  /// Returns the refresh's completion, so a test (or a caller that wants to
  /// wait) can observe the walk finishing. There is no timer, so disposing the
  /// palette cannot leave work scheduled that later writes into a dead ref.
  Future<void> refresh(Directory root, int revision) {
    final running = _refresh;
    if (running != null) return running;

    late final Future<void> future;
    future = scan(root, revision)
        .then<void>((_) {})
        .catchError((Object error) {
          AppLog.w(
            'quick-open',
            'background index refresh failed',
            error: error,
          );
        })
        .whenComplete(() {
          if (identical(_refresh, future)) _refresh = null;
        });
    _refresh = future;
    return future;
  }

  /// The background walk in flight, if any.
  Future<void>? get pendingRefresh => _refresh;
}

/// Bumped whenever the workspace's set of paths changed.
///
/// Every add, delete, rename, move and paste ends with the local tree
/// re-reading the directory, so the tree's own state is the hook: a snapshot
/// taken before that reload names files that may no longer exist.
final projectFileIndexRevisionProvider = StateProvider<int>((ref) => 0);

/// Explicit invalidation for callers that know the layout changed.
///
/// The tree listener below covers the app's own file operations; a caller that
/// wrote paths some other way can route through the same revision.
void refreshProjectFileIndex(Ref ref) {
  ref.read(projectFileIndexRevisionProvider.notifier).state++;
}

/// Long-lived cache, plus the listener that invalidates it.
///
/// Watching [localFileItemsProvider] rather than hooking each file operation
/// keeps this change inside the search module, and the tree reloads after
/// exactly the operations that change which paths exist.
final projectFileIndexCacheProvider = Provider<ProjectFileIndexCache>((ref) {
  final cache = ProjectFileIndexCache();
  ref.listen(localFileItemsProvider, (previous, next) {
    if (identical(previous, next)) return;
    refreshProjectFileIndex(ref);
  });
  return cache;
});

/// Files under the current workspace root, for the command palette's quick
/// open.
///
/// Auto-dispose so each palette opening re-runs this build — that is what lets
/// a stale index refresh "when the palette is opened again" — while the walk
/// is cached per workspace root by [projectFileIndexCacheProvider], so an
/// ordinary re-open costs no disk access.
///
/// A workspace that is not open yields an empty list; the dialog distinguishes
/// that case by watching [fileProvider] itself.
final projectFileIndexProvider =
    FutureProvider.autoDispose<List<ProjectFileEntry>>((ref) async {
      final root = ref.watch(fileProvider);
      if (root == null) return const <ProjectFileEntry>[];

      final revision = ref.watch(projectFileIndexRevisionProvider);
      final cache = ref.watch(projectFileIndexCacheProvider);
      final rootPath = path.normalize(root.path);

      final snapshot = cache.snapshotFor(rootPath, revision);
      if (snapshot == null) {
        // First opening for this root or revision: the palette's loading state
        // is accurate here, and the scan's outcome is published by this future.
        return cache.scan(root, revision);
      }
      if (cache.isFresh(snapshot)) return snapshot.entries;

      // Stale but still describing this root and revision: show the rows we
      // have and replace them when the background walk lands.
      var disposed = false;
      ref.onDispose(() => disposed = true);
      unawaited(
        cache.refresh(root, revision).then((_) {
          if (!disposed) ref.invalidateSelf();
        }),
      );
      return snapshot.entries;
    });
