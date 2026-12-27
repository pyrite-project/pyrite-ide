import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pyrite_ide/core/services/device/file_hash.dart';
import 'package:pyrite_ide/core/services/file/board_backend.dart';
import 'package:pyrite_ide/core/services/file/board_provider.dart';
import 'package:pyrite_ide/core/services/file/board_tree.dart';
import 'package:pyrite_ide/core/services/file/file_provider.dart';
import 'package:pyrite_ide/core/services/file/local_tree.dart';
import 'package:super_tree/super_tree.dart';

/// 记录读写路径的内存板端。
class _FakeBoardBackend implements BoardFileBackend {
  final Map<String, Uint8List> files = {};
  final Set<String> folders = {};
  bool failListing = false;
  final List<String> writtenPaths = [];
  final List<String> readPaths = [];
  final List<String> listedPaths = [];

  String _normalize(String value) => BoardFileOps.normalizePath(value);

  Uint8List _bytes(String value) => Uint8List.fromList(utf8.encode(value));

  void putFile(String boardPath, String content) {
    files[_normalize(boardPath)] = _bytes(content);
  }

  void putFolder(String boardPath) {
    folders.add(_normalize(boardPath));
  }

  String textAt(String boardPath) =>
      utf8.decode(files[_normalize(boardPath)] ?? const <int>[]);

  @override
  Future<List<BoardFileEntry>> listDirectory({String path = '/'}) =>
      listTree(path: path, includeMetadata: false);

  @override
  Future<List<BoardFileEntry>> listTree({
    String path = '/',
    bool includeMetadata = false,
  }) async {
    final normalized = _normalize(path);
    if (failListing) throw StateError('目录不可读');
    listedPaths.add(normalized);
    final prefix = normalized == '/' ? '/' : '$normalized/';
    final entries = <BoardFileEntry>[];
    for (final entry in files.entries) {
      if (!entry.key.startsWith(prefix)) continue;
      entries.add(
        BoardFileEntry(
          path: entry.key,
          name: p.posix.basename(entry.key),
          type: BoardFileEntryType.file,
          size: includeMetadata ? entry.value.length : null,
        ),
      );
    }
    for (final folder in folders) {
      if (folder == normalized || !folder.startsWith(prefix)) continue;
      entries.add(
        BoardFileEntry(
          path: folder,
          name: p.posix.basename(folder),
          type: BoardFileEntryType.folder,
          size: includeMetadata ? 0 : null,
        ),
      );
    }
    return entries;
  }

  @override
  Future<String> readTextFile(String boardPath) async =>
      utf8.decode(await readFileBytes(boardPath));

  @override
  Future<Uint8List> readFileBytes(
    String boardPath, {
    void Function(int received, int total)? onProgress,
  }) async {
    final normalized = _normalize(boardPath);
    readPaths.add(normalized);
    final data = files[normalized];
    if (data == null) {
      throw BoardFileBackendException('missing: $normalized');
    }
    onProgress?.call(data.length, data.length);
    return data;
  }

  @override
  Future<void> writeTextFile(String boardPath, String content) async {
    await writeFileBytes(boardPath, _bytes(content));
  }

  @override
  Future<void> writeFileBytes(
    String boardPath,
    List<int> bytes, {
    void Function(int sent, int total)? onProgress,
  }) async {
    final normalized = _normalize(boardPath);
    files[normalized] = Uint8List.fromList(bytes);
    writtenPaths.add(normalized);
    onProgress?.call(bytes.length, bytes.length);
  }

  @override
  Future<void> deleteFile(String boardPath) async {
    files.remove(_normalize(boardPath));
  }

  @override
  Future<void> deleteFolder(String boardPath) async {
    final normalized = _normalize(boardPath);
    final prefix = normalized == '/' ? '/' : '$normalized/';
    files.removeWhere((key, _) => key == normalized || key.startsWith(prefix));
    folders.removeWhere(
      (folder) => folder == normalized || folder.startsWith(prefix),
    );
  }

  @override
  Future<void> rename(String boardPath, String newName) async {
    final normalized = _normalize(boardPath);
    final destination = p.posix.join(p.posix.dirname(normalized), newName);
    final data = files.remove(normalized);
    if (data != null) files[destination] = data;
  }

  @override
  Future<void> move(String oldPath, String newPath) async {
    final source = _normalize(oldPath);
    final destination = _normalize(newPath);
    final data = files.remove(source);
    if (data != null) files[destination] = data;
  }

  @override
  Future<void> createFolder(String boardPath) async {
    folders.add(_normalize(boardPath));
  }

  @override
  Future<void> pathExists(String boardPath) async {
    final normalized = _normalize(boardPath);
    final prefix = normalized == '/' ? '/' : '$normalized/';
    if (files.containsKey(normalized) ||
        folders.contains(normalized) ||
        files.keys.any((key) => key.startsWith(prefix)) ||
        folders.any((folder) => folder.startsWith(prefix))) {
      return;
    }
    throw BoardFileBackendException('missing: $normalized');
  }

  @override
  Future<int?> freeSpaceBytes({String path = '/'}) async => null;

  @override
  Future<Map<String, int>> hashFiles(Iterable<String> paths) async {
    final checksums = <String, int>{};
    for (final boardPath in paths) {
      final normalized = _normalize(boardPath);
      final data = files[normalized];
      if (data != null) checksums[normalized] = crc32OfBytes(data);
    }
    return checksums;
  }
}

final _testOpsProvider = Provider<BoardFileOps>(BoardFileOps.new);
final _testTransferProvider = Provider<BoardTransfer>(
  (ref) => BoardTransfer(ref, ref.read(_testOpsProvider)),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const privateDir = '.pyrite';
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('pyrite_private_transfer_');
  });

  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  Future<File> writeLocal(String relative, String content) async {
    final file = File(p.join(tempDir.path, relative));
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
    return file;
  }

  ProviderContainer containerWith(_FakeBoardBackend backend) {
    final container = ProviderContainer(
      overrides: [boardFileBackendProvider.overrideWithValue(backend)],
    );
    addTearDown(container.dispose);
    return container;
  }

  test('localTransferSize counts only transferable files', () async {
    await writeLocal('main.py', 'print(1)');
    await writeLocal('$privateDir/device.json', '{"lastSerialPort":"COM1"}');
    await writeLocal('$privateDir/nested/state.bin', 'secret-state');
    await writeLocal('pkg/$privateDir/state.json', 'nested-secret');
    await writeLocal('pkg/ok.py', 'ok');
    await writeLocal('$privateDir.tmp', 'tmp');
    await writeLocal('$privateDir-runtime.json', 'runtime');
    await writeLocal('pkg/$privateDir.tmp', 'nested-tmp');

    final backend = _FakeBoardBackend();
    final container = containerWith(backend);
    final size = await container.read(_testOpsProvider).localTransferSize([
      tempDir.path,
    ]);

    expect(
      size,
      utf8.encode('print(1)').length +
          utf8.encode('ok').length +
          utf8.encode('tmp').length +
          utf8.encode('runtime').length +
          utf8.encode('nested-tmp').length,
    );
  });

  test('uploadFolder skips the private directory at every depth', () async {
    await writeLocal('main.py', 'print(1)');
    await writeLocal('$privateDir/device.json', '{"lastSerialPort":"COM1"}');
    await writeLocal('$privateDir/nested/state.bin', 'secret-state');
    await writeLocal('pkg/$privateDir/state.json', 'nested-secret');
    await writeLocal('pkg/ok.py', 'ok');
    await writeLocal('$privateDir.tmp', 'tmp');
    await writeLocal('$privateDir-runtime.json', 'runtime');
    await writeLocal('pkg/$privateDir.tmp', 'nested-tmp');

    final backend = _FakeBoardBackend();
    final container = containerWith(backend);
    await container
        .read(_testTransferProvider)
        .uploadFolder(tempDir.path, '/target', preflightSpace: false);

    expect(
      backend.writtenPaths,
      unorderedEquals([
        '/target/main.py',
        '/target/pkg/ok.py',
        '/target/$privateDir.tmp',
        '/target/$privateDir-runtime.json',
        '/target/pkg/$privateDir.tmp',
      ]),
    );
    expect(backend.folders, isNot(contains('/target/$privateDir')));
    expect(backend.folders, isNot(contains('/target/pkg/$privateDir')));
    expect(
      backend.files.keys.where((key) => key.contains('device.json')),
      isEmpty,
    );
  });

  test('a private root contributes nothing to preflight or upload', () async {
    final privateRoot = p.join(tempDir.path, privateDir);
    await writeLocal('$privateDir/secret.py', 'do-not-send');

    final backend = _FakeBoardBackend();
    final container = containerWith(backend);
    final ops = container.read(_testOpsProvider);

    expect(await ops.localTransferSize([privateRoot]), 0);
    await container
        .read(_testTransferProvider)
        .uploadFolder(privateRoot, '/target', preflightSpace: true);

    expect(backend.writtenPaths, isEmpty);
    expect(backend.folders, isEmpty);
    expect(backend.listedPaths, isEmpty);
  });

  test(
    'symlinks into private data are never sized or uploaded',
    () async {
      await writeLocal('main.py', 'print(1)');
      await writeLocal('$privateDir/secret.py', 'do-not-send');
      final linkFile = Link(p.join(tempDir.path, 'leak.py'))
        ..createSync(p.join(tempDir.path, privateDir, 'secret.py'));
      final linkDir = Link(p.join(tempDir.path, 'leak_dir'))
        ..createSync(p.join(tempDir.path, privateDir));
      final rootLink = Link(p.join(tempDir.path, 'root_link'))
        ..createSync(p.join(tempDir.path, privateDir));

      final backend = _FakeBoardBackend();
      final container = containerWith(backend);
      final ops = container.read(_testOpsProvider);
      final transfer = container.read(_testTransferProvider);

      expect(
        await ops.localTransferSize([tempDir.path]),
        utf8.encode('print(1)').length,
      );
      expect(await ops.localTransferSize([rootLink.path, linkFile.path]), 0);

      await transfer.uploadFolder(
        tempDir.path,
        '/target',
        preflightSpace: false,
      );
      expect(backend.writtenPaths, ['/target/main.py']);

      await transfer.uploadFolder(
        rootLink.path,
        '/blocked',
        preflightSpace: true,
      );
      expect(backend.writtenPaths, ['/target/main.py']);
      expect(backend.folders, isNot(contains('/blocked')));
      expect(linkDir.existsSync(), isTrue);
    },
    skip: Platform.isWindows,
  );

  test(
    'downloadFolder skips private relative paths and keeps local state',
    () async {
      final target = Directory(p.join(tempDir.path, 'workspace'))
        ..createSync(recursive: true);
      await writeLocal('workspace/$privateDir/local_state.json', 'keep-me');

      final backend = _FakeBoardBackend()
        ..putFile('/src/main.py', 'board-main')
        ..putFile('/src/$privateDir/board_secret.py', 'board-secret')
        ..putFile('/src/pkg/$privateDir/deep.py', 'deep-secret')
        ..putFile('/src/pkg/ok.py', 'pkg-ok')
        ..putFolder('/src/$privateDir')
        ..putFolder('/src/pkg')
        ..putFolder('/src/pkg/$privateDir');
      final container = containerWith(backend);

      final skipped = await container
          .read(_testTransferProvider)
          .downloadFolder('/src', target.path);

      expect(skipped, 0);
      expect(
        File(p.join(target.path, 'main.py')).readAsStringSync(),
        'board-main',
      );
      expect(
        File(p.join(target.path, 'pkg', 'ok.py')).readAsStringSync(),
        'pkg-ok',
      );
      expect(
        File(
          p.join(target.path, privateDir, 'local_state.json'),
        ).readAsStringSync(),
        'keep-me',
      );
      expect(
        File(p.join(target.path, privateDir, 'board_secret.py')).existsSync(),
        isFalse,
      );
      expect(
        Directory(p.join(target.path, 'pkg', privateDir)).existsSync(),
        isFalse,
      );
      expect(
        File(p.join(target.path, 'pkg', privateDir, 'deep.py')).existsSync(),
        isFalse,
      );
      expect(
        backend.readPaths,
        unorderedEquals(['/src/main.py', '/src/pkg/ok.py']),
      );
    },
  );

  test(
    'downloadFolder refuses private and linked-private destinations',
    () async {
      await writeLocal('$privateDir/local_state.json', 'keep-me');
      final backend = _FakeBoardBackend()
        ..putFile('/src/main.py', 'board-main');
      final container = containerWith(backend);
      final transfer = container.read(_testTransferProvider);

      final skippedPrivate = await transfer.downloadFolder(
        '/src',
        p.join(tempDir.path, privateDir),
      );
      expect(skippedPrivate, 0);
      expect(backend.listedPaths, isEmpty);
      expect(backend.readPaths, isEmpty);
      expect(
        File(
          p.join(tempDir.path, privateDir, 'local_state.json'),
        ).readAsStringSync(),
        'keep-me',
      );
      expect(
        File(p.join(tempDir.path, privateDir, 'main.py')).existsSync(),
        isFalse,
      );

      if (!Platform.isWindows) {
        final link = Link(p.join(tempDir.path, 'alias'))
          ..createSync(p.join(tempDir.path, privateDir));
        final skippedLink = await transfer.downloadFolder('/src', link.path);
        expect(skippedLink, 0);
        expect(backend.listedPaths, isEmpty);
        expect(backend.readPaths, isEmpty);
        expect(
          File(p.join(tempDir.path, privateDir, 'main.py')).existsSync(),
          isFalse,
        );
      }
    },
  );

  test(
    'downloadFolder avoids writing through a link pointing to private data',
    () async {
      if (Platform.isWindows) return;
      final workspace = Directory(p.join(tempDir.path, 'workspace'))
        ..createSync(recursive: true);
      Directory(p.join(workspace.path, privateDir)).createSync();
      await writeLocal('workspace/$privateDir/local_state.json', 'keep-me');
      Link(
        p.join(workspace.path, 'alias'),
      ).createSync(p.join(workspace.path, privateDir));

      final backend = _FakeBoardBackend()
        ..putFile('/src/alias/leak.py', 'should-not-land')
        ..putFile('/src/main.py', 'board-main')
        ..putFolder('/src/alias');
      final container = containerWith(backend);

      await container
          .read(_testTransferProvider)
          .downloadFolder('/src', workspace.path);

      expect(
        File(p.join(workspace.path, privateDir, 'leak.py')).existsSync(),
        isFalse,
      );
      expect(
        File(
          p.join(workspace.path, privateDir, 'local_state.json'),
        ).readAsStringSync(),
        'keep-me',
      );
      expect(
        File(p.join(workspace.path, 'main.py')).readAsStringSync(),
        'board-main',
      );
      expect(backend.readPaths, ['/src/main.py']);
    },
  );

  testWidgets(
    'downloadSelectedBoardItems refuses a private destination folder',
    (tester) async {
      final backend = _FakeBoardBackend()..putFile('/main.py', 'board-main');
      final workspace = Directory(p.join(tempDir.path, 'workspace'))
        ..createSync(recursive: true);
      final privateTarget = Directory(p.join(workspace.path, privateDir))
        ..createSync(recursive: true);
      final state = File(p.join(privateTarget.path, 'local_state.json'))
        ..writeAsStringSync('keep-me');
      final container = containerWith(backend);
      container.read(fileProvider.notifier).setDirectory(workspace);
      await tester.runAsync(
        () => container
            .read(boardFileItemsProvider.notifier)
            .buildRootFileListItems(),
      );
      container
          .read(boardFileTreeViewControllerProvider)
          .setSelectedNodeId('/main.py');
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: Scaffold(body: SizedBox.shrink())),
        ),
      );
      backend.listedPaths.clear();
      final context = tester.element(find.byType(Scaffold));

      await tester.runAsync(
        () => container
            .read(boardProvider)
            .downloadSelectedBoardItems(
              context,
              localFolderPath: privateTarget.path,
            ),
      );

      expect(state.readAsStringSync(), 'keep-me');
      expect(File(p.join(privateTarget.path, 'main.py')).existsSync(), isFalse);
      expect(backend.listedPaths, isEmpty);
      expect(backend.readPaths, isEmpty);
      expect(backend.writtenPaths, isEmpty);
    },
  );

  testWidgets(
    'downloadSelectedBoardItem refuses a focused private local folder',
    (tester) async {
      final backend = _FakeBoardBackend()..putFile('/main.py', 'board-main');
      final workspace = Directory(p.join(tempDir.path, 'workspace'))
        ..createSync(recursive: true);
      final privateTarget = Directory(p.join(workspace.path, privateDir))
        ..createSync(recursive: true);
      final state = File(p.join(privateTarget.path, 'local_state.json'))
        ..writeAsStringSync('keep-me');
      final container = containerWith(backend);
      container.read(fileProvider.notifier).setDirectory(workspace);
      await tester.runAsync(
        () => container
            .read(boardFileItemsProvider.notifier)
            .buildRootFileListItems(),
      );
      container
          .read(boardFileTreeViewControllerProvider)
          .setSelectedNodeId('/main.py');
      await tester.runAsync(
        () => container.read(localFileTreeViewControllerProvider).replaceRoots([
          TreeNode<FileSystemItem>(
            id: privateTarget.path,
            data: FolderItem(privateDir),
            canLoadChildren: true,
          ),
        ]),
      );
      container
          .read(localFileTreeViewControllerProvider)
          .setSelectedNodeId(privateTarget.path);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: Scaffold(body: SizedBox.shrink())),
        ),
      );
      backend.listedPaths.clear();
      backend.readPaths.clear();
      final context = tester.element(find.byType(Scaffold));

      await tester.runAsync(
        () => container.read(boardProvider).downloadSelectedBoardItem(context),
      );

      expect(state.readAsStringSync(), 'keep-me');
      expect(File(p.join(privateTarget.path, 'main.py')).existsSync(), isFalse);
      expect(backend.readPaths, isEmpty);
      expect(backend.writtenPaths, isEmpty);
    },
  );

  testWidgets(
    'downloadSelectedBoardItem refuses a board file named like private data',
    (tester) async {
      final backend = _FakeBoardBackend()
        ..putFile('/$privateDir', 'board-evil');
      final workspace = Directory(p.join(tempDir.path, 'workspace'))
        ..createSync(recursive: true);
      final privateTarget = Directory(p.join(workspace.path, privateDir))
        ..createSync(recursive: true);
      final state = File(p.join(privateTarget.path, 'local_state.json'))
        ..writeAsStringSync('keep-me');
      final container = containerWith(backend);
      container.read(fileProvider.notifier).setDirectory(workspace);
      await tester.runAsync(
        () => container
            .read(boardFileItemsProvider.notifier)
            .buildRootFileListItems(),
      );
      container
          .read(boardFileTreeViewControllerProvider)
          .setSelectedNodeId('/$privateDir');
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: Scaffold(body: SizedBox.shrink())),
        ),
      );
      backend.readPaths.clear();
      final context = tester.element(find.byType(Scaffold));

      await tester.runAsync(
        () => container.read(boardProvider).downloadSelectedBoardItem(context),
      );

      expect(state.readAsStringSync(), 'keep-me');
      expect(
        Directory(p.join(workspace.path, privateDir)).existsSync(),
        isTrue,
      );
      expect(backend.readPaths, isEmpty);
      expect(backend.writtenPaths, isEmpty);
    },
  );

  test(
    'uploadFolder refuses board private destinations but keeps look-alikes',
    () async {
      await writeLocal('main.py', 'print(1)');
      final backend = _FakeBoardBackend();
      final container = containerWith(backend);
      final transfer = container.read(_testTransferProvider);

      await transfer.uploadFolder(
        tempDir.path,
        '/target/$privateDir',
        preflightSpace: false,
      );
      await transfer.uploadFolder(
        tempDir.path,
        '/$privateDir/nested',
        preflightSpace: false,
      );
      expect(backend.writtenPaths, isEmpty);
      expect(backend.folders, isEmpty);
      expect(backend.listedPaths, isEmpty);

      await transfer.uploadFolder(
        tempDir.path,
        '/target/$privateDir.tmp',
        preflightSpace: false,
      );
      expect(backend.writtenPaths, ['/target/$privateDir.tmp/main.py']);
    },
  );

  test('downloadFolder refuses a board private root', () async {
    final target = Directory(p.join(tempDir.path, 'workspace'))
      ..createSync(recursive: true);
    final backend = _FakeBoardBackend()
      ..putFile('/src/$privateDir/secret.py', 'board-secret');
    final container = containerWith(backend);

    final skipped = await container
        .read(_testTransferProvider)
        .downloadFolder('/src/$privateDir', target.path);

    expect(skipped, 0);
    expect(backend.listedPaths, isEmpty);
    expect(backend.readPaths, isEmpty);
    expect(File(p.join(target.path, 'secret.py')).existsSync(), isFalse);
  });

  test('无法读取板端目录时禁止覆盖和移动', () async {
    final backend = _FakeBoardBackend()
      ..putFile('/target/$privateDir/local.json', 'keep')
      ..failListing = true;
    final ops = containerWith(backend).read(_testOpsProvider);
    expect(await ops.boardPathContainsProjectPrivate('/target'), isTrue);
    expect(await ops.prepareBoardFolderOverwrite('/target'), isFalse);
    expect(backend.textAt('/target/$privateDir/local.json'), 'keep');
  });

  test('prepareBoardFolderOverwrite preserves board private entries', () async {
    final backend = _FakeBoardBackend()
      ..putFolder('/target')
      ..putFolder('/target/$privateDir')
      ..putFile('/target/$privateDir/state.json', 'keep')
      ..putFolder('/target/sub')
      ..putFolder('/target/sub/$privateDir')
      ..putFile('/target/sub/$privateDir/deep.json', 'deep-keep')
      ..putFile('/target/old.txt', 'old')
      ..putFile('/target/sub/old.txt', 'old-sub')
      ..putFolder('/clean')
      ..putFile('/clean/old.txt', 'clean-old');
    final container = containerWith(backend);
    final ops = container.read(_testOpsProvider);

    expect(await ops.boardPathContainsProjectPrivate('/target'), isTrue);
    expect(await ops.prepareBoardFolderOverwrite('/target'), isTrue);
    expect(
      backend.files.keys.where((key) => key.startsWith('/target/')),
      unorderedEquals([
        '/target/$privateDir/state.json',
        '/target/sub/$privateDir/deep.json',
      ]),
    );
    expect(backend.folders, contains('/target/$privateDir'));
    expect(backend.folders, contains('/target/sub/$privateDir'));

    expect(await ops.prepareBoardFolderOverwrite('/clean'), isTrue);
    expect(
      backend.files.keys.where((key) => key.startsWith('/clean')),
      isEmpty,
    );
    expect(
      backend.folders.where(
        (folder) => folder == '/clean' || folder.startsWith('/clean/'),
      ),
      isEmpty,
    );
  });
}
