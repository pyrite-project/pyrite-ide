import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:pyrite_ide/core/services/device/board_sync_plan.dart';
import 'package:pyrite_ide/core/services/device/board_sync_service.dart';
import 'package:pyrite_ide/core/services/device/file_hash.dart';
import 'package:pyrite_ide/core/services/device/transfer_control.dart';
import 'package:pyrite_ide/core/services/file/board_backend.dart';
import 'package:pyrite_ide/core/services/file/file_ops.dart';
import 'package:pyrite_ide/core/services/project/project_context.dart';

/// In-memory BoardFileBackend that records every write and never touches a
/// device. Only the methods the sync executor actually calls are implemented.
class _FakeBoardBackend implements BoardFileBackend {
  _FakeBoardBackend({this.failOnPaths = const {}});

  final Set<String> failOnPaths;
  final Map<String, Uint8List> files = {};
  final Set<String> folders = {};
  final List<String> writtenPaths = [];

  /// Test hook invoked with the written path, used to cancel mid-transfer.
  void Function(String path)? onWrite;

  @override
  Future<List<BoardFileEntry>> listDirectory({String path = '/'}) async {
    throw UnimplementedError();
  }

  @override
  Future<List<BoardFileEntry>> listTree({
    String path = '/',
    bool includeMetadata = false,
  }) async {
    final entries = <BoardFileEntry>[];
    for (final entry in files.entries) {
      entries.add(
        BoardFileEntry(
          path: '/${entry.key}',
          name: _boardPath.basename(entry.key),
          type: BoardFileEntryType.file,
          size: entry.value.length,
        ),
      );
    }
    return entries;
  }

  @override
  Future<String> readTextFile(String path) async =>
      String.fromCharCodes(files[path.replaceFirst('/', '')] ?? const []);

  @override
  Future<Uint8List> readFileBytes(
    String path, {
    void Function(int received, int total)? onProgress,
  }) async {
    final bytes = files[path.replaceFirst('/', '')] ?? Uint8List(0);
    onProgress?.call(bytes.length, bytes.length);
    return bytes;
  }

  @override
  Future<void> writeTextFile(String path, String content) async {}

  @override
  Future<void> writeFileBytes(
    String path,
    List<int> bytes, {
    void Function(int sent, int total)? onProgress,
  }) async {
    final key = path.replaceFirst('/', '');
    if (failOnPaths.contains(key)) {
      throw const BoardFileBackendException('simulated write failure');
    }
    writtenPaths.add(key);
    files[key] = Uint8List.fromList(bytes);
    onWrite?.call(key);
    onProgress?.call(bytes.length, bytes.length);
  }

  @override
  Future<void> deleteFile(String path) async {}

  @override
  Future<void> deleteFolder(String path) async {}

  @override
  Future<void> rename(String path, String newName) async {}

  @override
  Future<void> move(String oldPath, String newPath) async {}

  @override
  Future<void> createFolder(String path) async {
    // Matches a real device: `os.mkdir` cannot create missing parents and
    // reports them as ENOENT (only EEXIST is tolerated, via the ops layer).
    final parent = _boardPath.dirname(path);
    if (parent != '/' && !folders.contains(parent)) {
      throw const BoardFileBackendException('OSError: [Errno 2] ENOENT');
    }
    folders.add(path);
  }

  @override
  Future<void> pathExists(String path) async {}

  @override
  Future<int?> freeSpaceBytes({String path = '/'}) async => null;

  @override
  Future<Map<String, int>> hashFiles(Iterable<String> paths) async {
    final checksums = <String, int>{};
    for (final boardPath in paths) {
      final data = files[boardPath.replaceFirst('/', '')];
      if (data != null) checksums[boardPath] = crc32OfBytes(data);
    }
    return checksums;
  }
}

/// A device that cannot answer checksum queries at all; the executor must
/// fall back to transferring everything.
class _NoChecksumBackend extends _FakeBoardBackend {
  @override
  Future<Map<String, int>> hashFiles(Iterable<String> paths) async {
    throw const BoardFileBackendException('no binascii on this port');
  }
}

final _boardPath = path.Context(style: path.Style.posix);

/// Test-only provider so [BoardFileOps] can be built from a real `Ref`
/// instead of handing it a `ProviderContainer`.
final _testOpsProvider = Provider<BoardFileOps>(BoardFileOps.new);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('pyrite_sync_exec_');
  });

  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  Future<File> writeLocal(String relative, String content) async {
    final file = File(path.join(tempDir.path, relative));
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
    return file;
  }

  BoardSyncEntry uploadEntry(String relative, int size) => BoardSyncEntry(
    relativePath: relative,
    action: BoardSyncAction.uploadNew,
    direction: BoardSyncDirection.localToBoard,
    local: SyncFileInfo(relativePath: relative, size: size),
  );

  BoardSyncEntry downloadEntry(String relative, int size) => BoardSyncEntry(
    relativePath: relative,
    action: BoardSyncAction.downloadNew,
    direction: BoardSyncDirection.boardToLocal,
    board: SyncFileInfo(relativePath: relative, size: size),
  );

  BoardSyncEntry changedUploadEntry(String relative, int size) =>
      BoardSyncEntry(
        relativePath: relative,
        action: BoardSyncAction.uploadChanged,
        direction: BoardSyncDirection.localToBoard,
        local: SyncFileInfo(relativePath: relative, size: size),
        board: SyncFileInfo(relativePath: relative, size: size),
      );

  BoardSyncEntry changedDownloadEntry(String relative, int size) =>
      BoardSyncEntry(
        relativePath: relative,
        action: BoardSyncAction.downloadChanged,
        direction: BoardSyncDirection.boardToLocal,
        local: SyncFileInfo(relativePath: relative, size: size),
        board: SyncFileInfo(relativePath: relative, size: size),
      );

  BoardSyncPlan planOf(List<BoardSyncEntry> entries) =>
      BoardSyncPlan(entries: entries, localRoot: tempDir.path);

  group('项目同步边界', () {
    late _FakeBoardBackend backend;
    late BoardSyncExecutor executor;
    setUp(() {
      backend = _FakeBoardBackend();
      final container = ProviderContainer(
        overrides: [boardFileBackendProvider.overrideWithValue(backend)],
      );
      addTearDown(container.dispose);
      executor = BoardSyncExecutor(
        ops: container.read(_testOpsProvider),
        progress: container.read(fileTransferProgressProvider.notifier),
      );
    });

    Future<BoardSyncPlan> preview() async => buildWorkspaceSyncPlan(
      ops: executor.ops,
      localRoot: tempDir.path,
      boardRoot: '/focused',
      project: await ProjectContext.load(tempDir),
    );

    test('设备根双向映射，忽略仍相对工作区，设备焦点不影响项目同步', () async {
      await writeLocal('project.toml', 'kind="mpy"\n[device]\nroot="src"');
      await writeLocal('tools/build.py', 'local');
      await writeLocal('src/lib/code.py', 'code');
      await writeLocal('src/ignored.py', 'skip');
      await writeLocal(
        '.pyrsyncignore',
        'src/ignored.py\nsrc/ignored-board.py',
      );
      await writeLocal('src/.pyrite/device.json', 'private');
      for (final file in [
        'recv.py',
        'ignored-board.py',
        '.pyrite/local.json',
        'project.toml',
        '.git/config',
      ]) {
        backend.files[file] = Uint8List.fromList([42]);
      }
      final plan = await preview();
      expect(plan.localRoot, path.join(tempDir.path, 'src'));
      expect(plan.boardRoot, '/');
      expect(
        plan.ignoredEntries.map((e) => e.relativePath),
        unorderedEquals(['ignored.py', 'ignored-board.py']),
      );
      final selected = plan.defaultSelection.map((e) => e.relativePath).toSet();
      expect(selected, {'lib/code.py', 'recv.py'});
      final result = await executor.execute(
        plan: plan,
        localRoot: plan.localRoot!,
        selectedPaths: selected,
      );
      expect(result.transferred, 2);
      expect(backend.writtenPaths, ['lib/code.py']);
      expect(
        await File(path.join(tempDir.path, 'src', 'recv.py')).readAsBytes(),
        [42],
      );
    });

    test('平铺目录两端均不传项目清单，预览失效后拒绝写入', () async {
      await writeLocal('project.toml', 'kind="mpy"');
      await writeLocal('.gitignore', '/.pyrite/');
      await writeLocal('main.py', 'test');
      final plan = await preview();
      expect(plan.entries.map((e) => e.relativePath), ['main.py']);
      await writeLocal('project.toml', 'kind="plugin"');
      final result = await executor.execute(
        plan: plan,
        localRoot: tempDir.path,
      );
      expect(result.transferred, 0);
      expect(result.error, isNotNull);
      expect(backend.files, isEmpty);
    });

    test('手工拼出的选择也不能传本地状态或沿链接下载', () async {
      await writeLocal('.pyrite/device.json', 'private');
      await Link(
        path.join(tempDir.path, 'alias'),
      ).create(path.join(tempDir.path, '.pyrite'));
      backend.files['alias/device.json'] = Uint8List(8);
      backend.files['.pyrite/other'] = Uint8List(1);
      final result = await executor.execute(
        plan: planOf([
          uploadEntry('.pyrite/device.json', 7),
          downloadEntry('.pyrite/other', 1),
          downloadEntry('alias/device.json', 8),
        ]),
        localRoot: tempDir.path,
      );
      expect(result.transferred, 0);
      expect(backend.folders, isEmpty);
      expect(
        await File(
          path.join(tempDir.path, '.pyrite', 'device.json'),
        ).readAsString(),
        'private',
      );
    }, skip: Platform.isWindows);
  });

  test(
    'a truncated plan never downloads an unscanned board-only path',
    () async {
      final local = await writeLocal('notes.py', 'local edits');
      final backend = _FakeBoardBackend()
        ..files['notes.py'] = Uint8List.fromList('board copy'.codeUnits);
      final container = ProviderContainer(
        overrides: [boardFileBackendProvider.overrideWithValue(backend)],
      );
      addTearDown(container.dispose);

      final executor = BoardSyncExecutor(
        ops: container.read(_testOpsProvider),
        progress: container.read(fileTransferProgressProvider.notifier),
      );

      // The plan is hand-built with a selectable row, so only the executor's own
      // truncation guard can keep it from overwriting the local file.
      final result = await executor.execute(
        plan: BoardSyncPlan(
          entries: [downloadEntry('notes.py', 'board copy'.length)],
          localRoot: tempDir.path,
          truncated: true,
        ),
        localRoot: tempDir.path,
        selectedPaths: {'notes.py'},
      );

      expect(result.downloaded, 0);
      expect(await local.readAsString(), 'local edits');
    },
  );

  test('uploads only the selected entries through writeFileBytes', () async {
    await writeLocal('main.py', 'print(1)');
    await writeLocal('skip.py', 'skip');
    final backend = _FakeBoardBackend();
    final container = ProviderContainer(
      overrides: [boardFileBackendProvider.overrideWithValue(backend)],
    );
    addTearDown(container.dispose);

    final progress = container.read(fileTransferProgressProvider.notifier);
    final executor = BoardSyncExecutor(
      ops: container.read(_testOpsProvider),
      progress: progress,
    );

    final result = await executor.execute(
      plan: planOf([uploadEntry('main.py', 8), uploadEntry('skip.py', 4)]),
      localRoot: tempDir.path,
      selectedPaths: {'main.py'},
    );

    expect(result.uploaded, 1);
    expect(result.downloaded, 0);
    expect(result.hasFailures, isFalse);
    expect(backend.writtenPaths, ['main.py']);
    expect(String.fromCharCodes(backend.files['main.py']!), 'print(1)');
    expect(progress.state.cancelled, isFalse);
  });

  test(
    'does not create directories for entries left out of the selection',
    () async {
      await writeLocal('main.py', 'print(1)');
      await writeLocal('build/out.bin', 'artifact');
      final backend = _FakeBoardBackend();
      final container = ProviderContainer(
        overrides: [boardFileBackendProvider.overrideWithValue(backend)],
      );
      addTearDown(container.dispose);

      final executor = BoardSyncExecutor(
        ops: container.read(_testOpsProvider),
        progress: container.read(fileTransferProgressProvider.notifier),
      );

      final result = await executor.execute(
        plan: planOf([
          uploadEntry('main.py', 8),
          uploadEntry('build/out.bin', 8).copyWith(ignoredByDefault: true),
        ]),
        localRoot: tempDir.path,
        selectedPaths: {'main.py'},
      );

      // An ignored path that stays unticked must not leave an empty `/build`
      // directory behind on the board.
      expect(result.uploaded, 1);
      expect(backend.writtenPaths, ['main.py']);
      expect(backend.folders, isEmpty);
    },
  );

  test('downloads board files into the local workspace', () async {
    final backend = _FakeBoardBackend();
    backend.files['boot.py'] = Uint8List.fromList('import sys'.codeUnits);
    final container = ProviderContainer(
      overrides: [boardFileBackendProvider.overrideWithValue(backend)],
    );
    addTearDown(container.dispose);

    final executor = BoardSyncExecutor(
      ops: container.read(_testOpsProvider),
      progress: container.read(fileTransferProgressProvider.notifier),
    );

    final result = await executor.execute(
      plan: planOf([downloadEntry('boot.py', 10)]),
      localRoot: tempDir.path,
    );

    expect(result.downloaded, 1);
    final localFile = File(path.join(tempDir.path, 'boot.py'));
    expect(await localFile.exists(), isTrue);
    expect(await localFile.readAsString(), 'import sys');
  });

  test('creates the required board directories before uploading', () async {
    await writeLocal('lib/deep/a.py', 'a');
    final backend = _FakeBoardBackend();
    final container = ProviderContainer(
      overrides: [boardFileBackendProvider.overrideWithValue(backend)],
    );
    addTearDown(container.dispose);

    final plan = BoardSyncPlan(
      entries: [
        BoardSyncEntry(
          relativePath: 'lib/deep/a.py',
          action: BoardSyncAction.uploadNew,
          direction: BoardSyncDirection.localToBoard,
          local: const SyncFileInfo(relativePath: 'lib/deep/a.py', size: 1),
        ),
      ],
    );
    final executor = BoardSyncExecutor(
      ops: container.read(_testOpsProvider),
      progress: container.read(fileTransferProgressProvider.notifier),
    );

    final result = await executor.execute(plan: plan, localRoot: tempDir.path);

    // Parents must be created before their children; a device-side ENOENT on
    // mkdir would otherwise abort the whole sync as a fatal error.
    expect(result.error, isNull);
    expect(backend.folders.toList(), ['/lib', '/lib/deep']);
    expect(backend.writtenPaths, ['lib/deep/a.py']);
  });

  test('cancellation stops between files and reports it', () async {
    await writeLocal('a.py', 'a');
    await writeLocal('b.py', 'b');
    await writeLocal('c.py', 'c');
    final backend = _FakeBoardBackend();
    final container = ProviderContainer(
      overrides: [boardFileBackendProvider.overrideWithValue(backend)],
    );
    addTearDown(container.dispose);

    final progress = container.read(fileTransferProgressProvider.notifier);
    final executor = BoardSyncExecutor(
      ops: container.read(_testOpsProvider),
      progress: progress,
    );
    final token = progress.beginCancelToken();

    final plan = planOf([
      uploadEntry('a.py', 1),
      uploadEntry('b.py', 1),
      uploadEntry('c.py', 1),
    ]);

    final result = await executor.execute(
      plan: plan,
      localRoot: tempDir.path,
      cancel: token,
    );

    expect(result.cancelled, isFalse);
    expect(backend.writtenPaths, ['a.py', 'b.py', 'c.py']);

    // Mid-run cancellation: the fake backend cancels the token while writing
    // the first file, so file 1 must complete and files 2/3 must not start.
    backend.writtenPaths.clear();
    backend.onWrite = (key) {
      if (key == 'a.py') progress.requestCancel();
    };
    final midRun = await executor.execute(plan: plan, localRoot: tempDir.path);

    expect(midRun.cancelled, isTrue);
    expect(midRun.uploaded, 1);
    expect(backend.writtenPaths, ['a.py']);
    expect(progress.state.cancelled, isTrue);
    backend.onWrite = null;

    // Cancel up front: nothing may be written and the state must be clean.
    backend.writtenPaths.clear();
    final cancelledToken = FileTransferCancelToken()..cancel();
    final cancelled = await executor.execute(
      plan: plan,
      localRoot: tempDir.path,
      cancel: cancelledToken,
    );

    expect(cancelled.cancelled, isTrue);
    expect(cancelled.uploaded, 0);
    expect(backend.writtenPaths, isEmpty);
    expect(progress.state.cancelled, isTrue);
  });

  test('a single failed file does not abort the rest of the plan', () async {
    await writeLocal('ok.py', 'ok');
    await writeLocal('bad.py', 'bad');
    final backend = _FakeBoardBackend(failOnPaths: {'bad.py'});
    final container = ProviderContainer(
      overrides: [boardFileBackendProvider.overrideWithValue(backend)],
    );
    addTearDown(container.dispose);

    final executor = BoardSyncExecutor(
      ops: container.read(_testOpsProvider),
      progress: container.read(fileTransferProgressProvider.notifier),
    );

    final result = await executor.execute(
      plan: planOf([uploadEntry('bad.py', 3), uploadEntry('ok.py', 2)]),
      localRoot: tempDir.path,
    );

    expect(result.uploaded, 1);
    expect(result.failed.length, 1);
    expect(result.failed.single.entry.relativePath, 'bad.py');
    expect(backend.writtenPaths, ['ok.py']);
  });

  test(
    'skips an upload when the board copy already matches byte for byte',
    () async {
      await writeLocal('main.py', 'print(1)');
      final backend = _FakeBoardBackend();
      backend.files['main.py'] = Uint8List.fromList('print(1)'.codeUnits);
      final container = ProviderContainer(
        overrides: [boardFileBackendProvider.overrideWithValue(backend)],
      );
      addTearDown(container.dispose);

      final executor = BoardSyncExecutor(
        ops: container.read(_testOpsProvider),
        progress: container.read(fileTransferProgressProvider.notifier),
      );

      final result = await executor.execute(
        plan: planOf([changedUploadEntry('main.py', 8)]),
        localRoot: tempDir.path,
      );

      expect(result.uploaded, 0);
      expect(result.skipped, 1);
      expect(backend.writtenPaths, isEmpty);
    },
  );

  test('uploads when same-size content differs', () async {
    await writeLocal('main.py', 'print(2)');
    final backend = _FakeBoardBackend();
    backend.files['main.py'] = Uint8List.fromList('print(1)'.codeUnits);
    final container = ProviderContainer(
      overrides: [boardFileBackendProvider.overrideWithValue(backend)],
    );
    addTearDown(container.dispose);

    final executor = BoardSyncExecutor(
      ops: container.read(_testOpsProvider),
      progress: container.read(fileTransferProgressProvider.notifier),
    );

    final result = await executor.execute(
      plan: planOf([changedUploadEntry('main.py', 8)]),
      localRoot: tempDir.path,
    );

    expect(result.uploaded, 1);
    expect(result.skipped, 0);
    expect(String.fromCharCodes(backend.files['main.py']!), 'print(2)');
  });

  test('skips a download when the local copy already matches', () async {
    await writeLocal('boot.py', 'import sys');
    final backend = _FakeBoardBackend();
    backend.files['boot.py'] = Uint8List.fromList('import sys'.codeUnits);
    final container = ProviderContainer(
      overrides: [boardFileBackendProvider.overrideWithValue(backend)],
    );
    addTearDown(container.dispose);

    final executor = BoardSyncExecutor(
      ops: container.read(_testOpsProvider),
      progress: container.read(fileTransferProgressProvider.notifier),
    );

    final result = await executor.execute(
      plan: planOf([changedDownloadEntry('boot.py', 10)]),
      localRoot: tempDir.path,
    );

    expect(result.downloaded, 0);
    expect(result.skipped, 1);
    expect(
      await File(path.join(tempDir.path, 'boot.py')).readAsString(),
      'import sys',
    );
  });

  test('downloads when same-size content differs', () async {
    await writeLocal('boot.py', 'import os!');
    final backend = _FakeBoardBackend();
    backend.files['boot.py'] = Uint8List.fromList('import sys'.codeUnits);
    final container = ProviderContainer(
      overrides: [boardFileBackendProvider.overrideWithValue(backend)],
    );
    addTearDown(container.dispose);

    final executor = BoardSyncExecutor(
      ops: container.read(_testOpsProvider),
      progress: container.read(fileTransferProgressProvider.notifier),
    );

    final result = await executor.execute(
      plan: planOf([changedDownloadEntry('boot.py', 10)]),
      localRoot: tempDir.path,
    );

    expect(result.downloaded, 1);
    expect(result.skipped, 0);
    expect(
      await File(path.join(tempDir.path, 'boot.py')).readAsString(),
      'import sys',
    );
  });

  test(
    'transfers everything when the device cannot report checksums',
    () async {
      await writeLocal('main.py', 'print(1)');
      final backend = _NoChecksumBackend();
      backend.files['main.py'] = Uint8List.fromList('print(1)'.codeUnits);
      final container = ProviderContainer(
        overrides: [boardFileBackendProvider.overrideWithValue(backend)],
      );
      addTearDown(container.dispose);

      final executor = BoardSyncExecutor(
        ops: container.read(_testOpsProvider),
        progress: container.read(fileTransferProgressProvider.notifier),
      );

      final result = await executor.execute(
        plan: planOf([changedUploadEntry('main.py', 8)]),
        localRoot: tempDir.path,
      );

      expect(result.uploaded, 1);
      expect(result.skipped, 0);
      expect(backend.writtenPaths, ['main.py']);
    },
  );
}
