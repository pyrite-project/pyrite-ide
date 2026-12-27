import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:pyrite_ide/core/services/file/file_ops.dart';
import 'package:pyrite_ide/core/services/file/file_provider.dart';
import 'package:pyrite_ide/core/services/file/local_tree.dart';
import 'package:super_tree/super_tree.dart';

class _NoopLocalFileItemsNotifier extends LocalFileItemsNotifier {
  _NoopLocalFileItemsNotifier(super.ref);

  @override
  Future<List<TreeNode<FileSystemItem>>> buildRootFileListItems() async =>
      const [];

  @override
  Future<void> notePathAdded(
    String addedPath, {
    required bool isFolder,
  }) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const privateDir = '.pyrite';
  late Directory root;
  late Directory workspace;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('pyrite_private_local_');
    workspace = Directory(path.join(root.path, 'workspace'))
      ..createSync(recursive: true);
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  File writeFile(String filePath, String content) {
    final file = File(filePath);
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(content);
    return file;
  }

  ProviderContainer createContainer() {
    final container = ProviderContainer(
      overrides: [
        localFileItemsProvider.overrideWith(_NoopLocalFileItemsNotifier.new),
      ],
    );
    addTearDown(container.dispose);
    container.read(fileProvider.notifier).setDirectory(workspace);
    return container;
  }

  Future<void> pumpShell(WidgetTester tester, ProviderContainer container) {
    return tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: SizedBox.shrink())),
      ),
    );
  }

  testWidgets(
    'importExternalPaths excludes private sources and subdirectories',
    (tester) async {
      final sentinel = writeFile(
        path.join(workspace.path, privateDir, 'local_state.json'),
        'keep-me',
      );
      final sourcePkg = Directory(path.join(root.path, 'external', 'pkg'))
        ..createSync(recursive: true);
      writeFile(path.join(sourcePkg.path, 'main.py'), 'print(1)');
      writeFile(
        path.join(sourcePkg.path, privateDir, 'device.json'),
        'do-not-copy',
      );
      writeFile(
        path.join(sourcePkg.path, 'nested', privateDir, 'deep.json'),
        'do-not-copy',
      );
      writeFile(path.join(sourcePkg.path, 'nested', 'ok.py'), 'ok');
      final privateSource = Directory(
        path.join(root.path, 'external', privateDir),
      )..createSync(recursive: true);
      writeFile(path.join(privateSource.path, 'evil.py'), 'evil');
      final insidePrivate = writeFile(
        path.join(privateSource.path, 'inside.txt'),
        'inside',
      );

      final container = createContainer();
      await pumpShell(tester, container);
      final context = tester.element(find.byType(Scaffold));

      await tester.runAsync(
        () => container.read(fileProvider.notifier).importExternalPaths(
          context,
          [sourcePkg.path, insidePrivate.path],
        ),
      );

      expect(
        File(path.join(workspace.path, 'pkg', 'main.py')).readAsStringSync(),
        'print(1)',
      );
      expect(
        File(
          path.join(workspace.path, 'pkg', 'nested', 'ok.py'),
        ).readAsStringSync(),
        'ok',
      );
      expect(
        File(
          path.join(workspace.path, 'pkg', privateDir, 'device.json'),
        ).existsSync(),
        isFalse,
      );
      expect(
        File(
          path.join(workspace.path, 'pkg', 'nested', privateDir, 'deep.json'),
        ).existsSync(),
        isFalse,
      );
      expect(
        File(path.join(workspace.path, privateDir, 'evil.py')).existsSync(),
        isFalse,
      );
      expect(
        File(path.join(workspace.path, privateDir, 'inside.txt')).existsSync(),
        isFalse,
      );
      expect(
        File(path.join(workspace.path, 'inside.txt')).existsSync(),
        isFalse,
      );
      expect(sentinel.readAsStringSync(), 'keep-me');
    },
  );

  testWidgets(
    'importExternalPaths overwrite preserves nested private data and replaces public files',
    (tester) async {
      final target = Directory(path.join(workspace.path, 'dest'))..createSync();
      final privateState = writeFile(
        path.join(target.path, privateDir, 'device.json'),
        'keep-me',
      );
      final oldPublic = writeFile(path.join(target.path, 'old.txt'), 'old');
      final external = Directory(path.join(root.path, 'external', 'dest'))
        ..createSync(recursive: true);
      writeFile(path.join(external.path, 'new.txt'), 'new');
      writeFile(
        path.join(external.path, privateDir, 'evil.json'),
        'do-not-copy',
      );

      final container = createContainer();
      await pumpShell(tester, container);
      final context = tester.element(find.byType(Scaffold));
      final navigator = Navigator.of(context);

      await tester.runAsync(() async {
        final operation = container
            .read(fileProvider.notifier)
            .importExternalPaths(context, [external.path]);
        for (var i = 0; i < 200 && !navigator.canPop(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(navigator.canPop(), isTrue);
        navigator.pop(FileConflictAction.overwrite);
        await operation;
      });

      expect(privateState.readAsStringSync(), 'keep-me');
      expect(File(path.join(target.path, 'new.txt')).readAsStringSync(), 'new');
      expect(oldPublic.existsSync(), isFalse);
      expect(
        File(path.join(target.path, privateDir, 'evil.json')).existsSync(),
        isFalse,
      );
    },
  );

  testWidgets('含私有目录的移动整项跳过，不拆散项目或重定位未移动的标签', (tester) async {
    final pkg = Directory(path.join(workspace.path, 'pkg'))..createSync();
    final sourceFile = writeFile(path.join(pkg.path, 'a.py'), 'print(1)');
    final nestedPrivate = writeFile(
      path.join(pkg.path, privateDir, 'device.json'),
      'keep-state',
    );
    final lib = Directory(path.join(workspace.path, 'lib'))..createSync();

    final container = createContainer();
    await pumpShell(tester, container);
    final context = tester.element(find.byType(Scaffold));
    final notifier = container.read(fileProvider.notifier);

    await tester.runAsync(
      () => notifier.moveLocalNodes(context, [
        TreeNode<FileSystemItem>(id: pkg.path, data: FolderItem('pkg')),
      ], lib.path),
    );

    expect(Directory(path.join(lib.path, 'pkg')).existsSync(), isFalse);
    expect(sourceFile.readAsStringSync(), 'print(1)');
    expect(nestedPrivate.readAsStringSync(), 'keep-state');
    expect(
      Directory(path.join(lib.path, 'pkg', privateDir)).existsSync(),
      isFalse,
    );

    await tester.runAsync(
      () => notifier.moveLocalNodes(context, [
        TreeNode<FileSystemItem>(
          id: path.join(pkg.path, privateDir),
          data: FolderItem(privateDir),
        ),
      ], lib.path),
    );
    expect(
      File(
        path.join(workspace.path, 'pkg', privateDir, 'device.json'),
      ).readAsStringSync(),
      'keep-state',
    );
    expect(Directory(path.join(lib.path, privateDir)).existsSync(), isFalse);

    final otherFile = writeFile(path.join(workspace.path, 'b.py'), 'print(2)');
    await tester.runAsync(
      () => notifier.moveLocalNodes(context, [
        TreeNode<FileSystemItem>(id: otherFile.path, data: FileItem('b.py')),
      ], path.join(workspace.path, privateDir)),
    );
    expect(otherFile.readAsStringSync(), 'print(2)');
    expect(Directory(path.join(lib.path, privateDir)).existsSync(), isFalse);
  });
}
