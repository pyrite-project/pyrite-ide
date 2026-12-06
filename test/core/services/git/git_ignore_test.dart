import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:git2dart/git2dart.dart';
import 'package:path/path.dart' as path;
import 'package:pyrite_ide/core/services/git/git_ignore.dart';

void main() {
  late Directory workdir;
  late File ignoreFile;

  setUp(() async {
    workdir = await Directory.systemTemp.createTemp('pyrite_git_ignore_');
    ignoreFile = File(path.join(workdir.path, '.gitignore'));
  });

  tearDown(() async {
    if (await workdir.exists()) {
      await workdir.delete(recursive: true);
    }
  });

  test(
    'a file is written relative to the work tree with / separators',
    () async {
      final nested = Directory(path.join(workdir.path, 'src', 'gen'))
        ..createSync(recursive: true);
      final file = File(path.join(nested.path, 'out.bin'))
        ..writeAsStringSync('x');

      final result = await appendGitIgnoreEntries(
        workdir: workdir.path,
        absolutePaths: [file.path],
      );

      expect(result.added, ['src/gen/out.bin']);
      expect(result.existing, isEmpty);
      expect(ignoreFile.readAsStringSync(), 'src/gen/out.bin\n');
    },
  );

  test(
    'a folder gets a trailing slash so git treats it as a directory',
    () async {
      final folder = Directory(path.join(workdir.path, 'build'))..createSync();

      final result = await appendGitIgnoreEntries(
        workdir: workdir.path,
        absolutePaths: [folder.path],
      );

      expect(result.added, ['build/']);
      expect(ignoreFile.readAsStringSync(), 'build/\n');
    },
  );

  test('an existing directory entry is recognized without its slash', () async {
    ignoreFile.writeAsStringSync('build/\n');
    final folder = Directory(path.join(workdir.path, 'build'))..createSync();

    final result = await appendGitIgnoreEntries(
      workdir: workdir.path,
      absolutePaths: [folder.path],
    );

    expect(result.added, isEmpty);
    expect(result.existing, ['build/']);
    expect(ignoreFile.readAsStringSync(), 'build/\n');
  });

  test('existing comments and a missing final newline are preserved', () async {
    ignoreFile.writeAsStringSync('# keep me\n*.log');
    final file = File(path.join(workdir.path, 'secret.txt'))
      ..writeAsStringSync('x');

    final result = await appendGitIgnoreEntries(
      workdir: workdir.path,
      absolutePaths: [file.path],
    );

    expect(result.added, ['secret.txt']);
    expect(ignoreFile.readAsStringSync(), '# keep me\n*.log\nsecret.txt\n');
  });

  test('paths outside the work tree are skipped', () async {
    final outside = await Directory.systemTemp.createTemp(
      'pyrite_git_ignore_outside_',
    );
    addTearDown(() async {
      if (await outside.exists()) await outside.delete(recursive: true);
    });
    final file = File(path.join(outside.path, 'x.py'))..writeAsStringSync('x');

    final result = await appendGitIgnoreEntries(
      workdir: workdir.path,
      absolutePaths: [file.path],
    );

    expect(result.isEmpty, isTrue);
    expect(result.outsideWorkdir, 1);
    expect(ignoreFile.existsSync(), isFalse);
  });

  test('the same batch writes each pattern once', () async {
    final file = File(path.join(workdir.path, 'a.txt'))..writeAsStringSync('x');

    final result = await appendGitIgnoreEntries(
      workdir: workdir.path,
      absolutePaths: [file.path, file.path],
    );

    expect(result.added, ['a.txt']);
    expect(
      ignoreFile.readAsStringSync().split('\n').where((l) => l == 'a.txt'),
      hasLength(1),
    );
  });

  group('discoverGitWorkdir', () {
    test('returns null for a folder outside any repository', () {
      // The system temp directory is not part of this repository, so this is
      // the "plain folder" answer the menu row depends on.
      expect(discoverGitWorkdir(workdir.path), isNull);
    });

    test('returns the repository root for a nested folder', () async {
      final repo = Repository.init(path: workdir.path);
      repo.free();
      final nested = Directory(path.join(workdir.path, 'src', 'pkg'))
        ..createSync(recursive: true);

      final found = discoverGitWorkdir(nested.path);

      expect(found, isNotNull);
      expect(path.equals(found!, workdir.path), isTrue);
    });

    test('returns null for a bare repository', () async {
      final bare = Directory(path.join(workdir.path, 'bare.git'))..createSync();
      final repo = Repository.init(path: bare.path, bare: true);
      repo.free();

      expect(discoverGitWorkdir(bare.path), isNull);
    });
  });
}
