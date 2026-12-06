import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:pyrite_ide/core/services/device/sync_ignore.dart';

void main() {
  late Directory root;
  late File ignoreFile;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('pyrite_sync_ignore_append_');
    ignoreFile = File(path.join(root.path, syncIgnoreFileName));
  });

  tearDown(() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  test(
    'creating the file writes a comment header and the relative path',
    () async {
      final result = await appendSyncIgnoreEntries(
        root: root,
        absolutePaths: [path.join(root.path, 'build')],
      );

      expect(result.added, ['build']);
      expect(result.existing, isEmpty);
      final content = ignoreFile.readAsStringSync();
      expect(content, startsWith('#'));
      expect(content.split('\n'), contains('build'));
      // The file must be readable by the same parser the sync preview uses.
      final rules = await loadSyncIgnoreRules(root.path);
      expect(rules.shouldIgnore('build/out.bin'), isTrue);
    },
  );

  test('appends without dropping the lines the user wrote', () async {
    ignoreFile.writeAsStringSync(
      '# my list\n'
      'build\n'
      '\n'
      'vendor\n',
    );

    final result = await appendSyncIgnoreEntries(
      root: root,
      absolutePaths: [path.join(root.path, 'generated')],
    );

    expect(result.added, ['generated']);
    final lines = ignoreFile.readAsStringSync().split('\n');
    expect(lines[0], '# my list');
    expect(lines[1], 'build');
    expect(lines[2], '');
    expect(lines[3], 'vendor');
    expect(lines, contains('generated'));
    // Existing entries are untouched, so no header is written on append.
    expect(
      ignoreFile.readAsStringSync(),
      isNot(contains('skipped when syncing')),
    );
  });

  test('a path already in the list is reported, not written twice', () async {
    ignoreFile.writeAsStringSync('./build/\n');

    final result = await appendSyncIgnoreEntries(
      root: root,
      absolutePaths: [path.join(root.path, 'build')],
    );

    expect(result.added, isEmpty);
    expect(result.existing, ['build']);
    expect(ignoreFile.readAsStringSync(), './build/\n');
  });

  test(
    'a folder becomes a workspace-relative path without separators',
    () async {
      final folder = Directory(path.join(root.path, 'lib', 'gen'))
        ..createSync(recursive: true);

      final result = await appendSyncIgnoreEntries(
        root: root,
        absolutePaths: [folder.path],
      );

      expect(result.added, ['lib/gen']);
      expect(
        SyncIgnoreRules.parse(
          ignoreFile.readAsStringSync(),
        ).shouldIgnore('lib/gen/a.py'),
        isTrue,
      );
    },
  );

  test(
    'Windows separators in the input are normalized to forward slashes',
    () async {
      final folder = Directory(path.join(root.path, 'pkg', 'build'))
        ..createSync(recursive: true);
      final windowsStyle = folder.path.replaceAll('/', '\\');

      final result = await appendSyncIgnoreEntries(
        root: root,
        absolutePaths: [windowsStyle],
      );

      expect(result.added, ['pkg/build']);
    },
  );

  test('the same batch only writes each path once', () async {
    final result = await appendSyncIgnoreEntries(
      root: root,
      absolutePaths: [
        path.join(root.path, 'build'),
        path.join(root.path, 'build'),
      ],
    );

    expect(result.added, ['build']);
    expect(
      ignoreFile.readAsStringSync().split('\n').where((l) => l == 'build'),
      hasLength(1),
    );
  });

  test('paths outside the workspace are counted, never written', () async {
    final outside = await Directory.systemTemp.createTemp(
      'pyrite_sync_ignore_outside_',
    );
    addTearDown(() async {
      if (await outside.exists()) await outside.delete(recursive: true);
    });

    final result = await appendSyncIgnoreEntries(
      root: root,
      absolutePaths: [File(path.join(outside.path, 'x.py')).path],
    );

    expect(result.isEmpty, isTrue);
    expect(result.outsideRoot, 1);
    expect(ignoreFile.existsSync(), isFalse);
  });
}
