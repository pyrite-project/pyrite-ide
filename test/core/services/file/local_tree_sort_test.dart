import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:pyrite_ide/core/models/settings.dart';
import 'package:pyrite_ide/core/services/file/file_provider.dart';
import 'package:pyrite_ide/core/services/file/local_tree.dart';
import 'package:pyrite_ide/core/services/settings.dart';
import 'package:super_tree/super_tree.dart';

void main() {
  late Directory temporaryDirectory;
  late ProviderContainer container;
  late Directory zDocs;
  late Directory zNested;

  Future<void> writeFile(String filePath) => File(filePath).writeAsString('');

  setUp(() async {
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'pyrite_local_tree_sort_test_',
    );
    zDocs = Directory(path.join(temporaryDirectory.path, 'z_docs'));
    zNested = Directory(path.join(zDocs.path, 'z_nested'));
    await zNested.create(recursive: true);
    await Directory(path.join(temporaryDirectory.path, 'Assets')).create();
    await writeFile(path.join(zNested.path, 'deep.py'));
    await writeFile(path.join(zDocs.path, 'b.py'));
    await writeFile(path.join(zDocs.path, 'a.txt'));
    for (final name in ['boot.py', 'main.py', 'notes.txt', 'README.md']) {
      await writeFile(path.join(temporaryDirectory.path, name));
    }
    container = ProviderContainer();
    container.read(fileProvider.notifier).setDirectory(temporaryDirectory);
    await container
        .read(localFileItemsProvider.notifier)
        .buildRootFileListItems();
  });

  tearDown(() async {
    container.dispose();
    if (await temporaryDirectory.exists()) {
      await temporaryDirectory.delete(recursive: true);
    }
  });

  LocalFileItemsNotifier notifier() =>
      container.read(localFileItemsProvider.notifier);

  TreeController<FileSystemItem> controller() =>
      container.read(localFileTreeViewControllerProvider);

  List<String> rootNames() =>
      controller().roots.map((node) => node.data.name).toList();

  List<String> childNames(String folderPath) => controller()
      .findNodeById(folderPath)!
      .children
      .map((node) => node.data.name)
      .toList();

  Future<void> ensureExpanded(String folderPath) async {
    final node = controller().findNodeById(folderPath)!;
    if (!node.isExpanded) await controller().toggleNodeExpansion(node);
  }

  Future<void> waitUntil(bool Function() condition) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) {
        fail('Timed out waiting for condition');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  test('loads folders before files at every level', () async {
    expect(rootNames(), [
      'Assets',
      'z_docs',
      'boot.py',
      'main.py',
      'notes.txt',
      'README.md',
    ]);

    await ensureExpanded(zDocs.path);
    expect(childNames(zDocs.path), ['z_nested', 'a.txt', 'b.py']);

    await ensureExpanded(zNested.path);
    expect(childNames(zNested.path), ['deep.py']);
  });

  test('switching the sort mode reorders expanded folders', () async {
    await ensureExpanded(zDocs.path);
    expect(childNames(zDocs.path), ['z_nested', 'a.txt', 'b.py']);

    container.read(fileSortModeProvider.notifier).state = FileSortMode.byType;
    await notifier().buildRootFileListItems();

    expect(rootNames(), [
      'Assets',
      'z_docs',
      'README.md',
      'boot.py',
      'main.py',
      'notes.txt',
    ]);
    expect(childNames(zDocs.path), ['z_nested', 'b.py', 'a.txt']);
  });

  test(
    'refresh keeps folders first across roots and expanded folders',
    () async {
      await ensureExpanded(zDocs.path);

      await Directory(path.join(temporaryDirectory.path, 'middle')).create();
      await writeFile(path.join(temporaryDirectory.path, 'aaa.py'));
      await Directory(path.join(zDocs.path, 'aaa_dir')).create();
      await writeFile(path.join(zDocs.path, 'zz.txt'));

      await notifier().buildRootFileListItems();

      expect(rootNames(), [
        'Assets',
        'middle',
        'z_docs',
        'aaa.py',
        'boot.py',
        'main.py',
        'notes.txt',
        'README.md',
      ]);
      expect(childNames(zDocs.path), [
        'aaa_dir',
        'z_nested',
        'a.txt',
        'b.py',
        'zz.txt',
      ]);
    },
  );

  test('incremental insertion follows folders-first ordering', () async {
    await ensureExpanded(zDocs.path);

    final rootFolder = path.join(temporaryDirectory.path, 'noted_dir');
    await Directory(rootFolder).create();
    await notifier().notePathAdded(rootFolder, isFolder: true);

    final rootFile = path.join(temporaryDirectory.path, 'zz.txt');
    await writeFile(rootFile);
    await notifier().notePathAdded(rootFile, isFolder: false);

    final childFolder = path.join(zDocs.path, 'noted_child');
    await Directory(childFolder).create();
    await notifier().notePathAdded(childFolder, isFolder: true);

    final childFile = path.join(zDocs.path, 'zz.py');
    await writeFile(childFile);
    await notifier().notePathAdded(childFile, isFolder: false);

    expect(rootNames(), [
      'Assets',
      'noted_dir',
      'z_docs',
      'boot.py',
      'main.py',
      'notes.txt',
      'README.md',
      'zz.txt',
    ]);
    expect(childNames(zDocs.path), [
      'noted_child',
      'z_nested',
      'a.txt',
      'b.py',
      'zz.py',
    ]);
  });

  test('incremental insertion follows type mode file grouping', () async {
    container.read(fileSortModeProvider.notifier).state = FileSortMode.byType;
    await notifier().buildRootFileListItems();

    final folder = path.join(temporaryDirectory.path, 'added_dir');
    await Directory(folder).create();
    await notifier().notePathAdded(folder, isFolder: true);

    final mpyFile = path.join(temporaryDirectory.path, 'added.mpy');
    await writeFile(mpyFile);
    await notifier().notePathAdded(mpyFile, isFolder: false);

    final txtFile = path.join(temporaryDirectory.path, 'added.txt');
    await writeFile(txtFile);
    await notifier().notePathAdded(txtFile, isFolder: false);

    expect(rootNames(), [
      'added_dir',
      'Assets',
      'z_docs',
      'README.md',
      'added.mpy',
      'boot.py',
      'main.py',
      'added.txt',
      'notes.txt',
    ]);
  });

  test('renaming files and folders keeps folders-first ordering', () async {
    await ensureExpanded(zDocs.path);

    final boot = path.join(temporaryDirectory.path, 'boot.py');
    controller().renameNode(boot, 'zzz.py');
    final renamedBoot = path.join(temporaryDirectory.path, 'zzz.py');
    await waitUntil(() => controller().findNodeById(renamedBoot) != null);
    expect(rootNames(), [
      'Assets',
      'z_docs',
      'main.py',
      'notes.txt',
      'README.md',
      'zzz.py',
    ]);

    controller().renameNode(zDocs.path, 'b_docs');
    final renamedFolder = path.join(temporaryDirectory.path, 'b_docs');
    await waitUntil(() => controller().findNodeById(renamedFolder) != null);
    expect(rootNames(), [
      'Assets',
      'b_docs',
      'main.py',
      'notes.txt',
      'README.md',
      'zzz.py',
    ]);

    await ensureExpanded(renamedFolder);
    expect(childNames(renamedFolder), ['z_nested', 'a.txt', 'b.py']);

    final child = path.join(renamedFolder, 'b.py');
    controller().renameNode(child, '0.py');
    final renamedChild = path.join(renamedFolder, '0.py');
    await waitUntil(() => controller().findNodeById(renamedChild) != null);
    expect(childNames(renamedFolder), ['z_nested', '0.py', 'a.txt']);
  });

  test('renaming a newly created file re-sorts it into order', () async {
    final created = path.join(temporaryDirectory.path, 'mmm_new');
    await container
        .read(fileProvider.notifier)
        .createFileAndStartRename(created);
    expect(rootNames(), [
      'Assets',
      'z_docs',
      'boot.py',
      'main.py',
      'mmm_new',
      'notes.txt',
      'README.md',
    ]);

    controller().renameNode(created, 'aaa.py');
    final renamed = path.join(temporaryDirectory.path, 'aaa.py');
    await waitUntil(() => controller().findNodeById(renamed) != null);
    expect(rootNames(), [
      'Assets',
      'z_docs',
      'aaa.py',
      'boot.py',
      'main.py',
      'notes.txt',
      'README.md',
    ]);
  });
}
