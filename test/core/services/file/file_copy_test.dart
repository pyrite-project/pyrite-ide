import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:pyrite_ide/core/services/file/file_copy.dart';

void main() {
  late Directory temporaryDirectory;

  setUp(() async {
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'pyrite_file_copy_test_',
    );
  });

  tearDown(() async {
    if (await temporaryDirectory.exists()) {
      await temporaryDirectory.delete(recursive: true);
    }
  });

  Directory subdirectory(String name) =>
      Directory(path.join(temporaryDirectory.path, name));

  group('nextCopyPath', () {
    test('a first clone gets the copy suffix before the extension', () async {
      final source = File(path.join(temporaryDirectory.path, 'main.py'))
        ..writeAsStringSync('print(1)\n');

      final target = await nextCopyPath(source.path, temporaryDirectory.path);

      expect(path.basename(target), 'main copy.py');
    });

    test('a second clash counts up without touching the first copy', () async {
      final source = File(path.join(temporaryDirectory.path, 'main.py'))
        ..writeAsStringSync('print(1)\n');
      File(
        path.join(temporaryDirectory.path, 'main copy.py'),
      ).writeAsStringSync('copy\n');

      final target = await nextCopyPath(source.path, temporaryDirectory.path);

      expect(path.basename(target), 'main copy 2.py');
    });

    test('a folder keeps its whole name and gains no extension', () async {
      final source = Directory(path.join(temporaryDirectory.path, 'lib.v2'))
        ..createSync();

      final target = await nextCopyPath(source.path, temporaryDirectory.path);

      expect(path.basename(target), 'lib.v2 copy');
    });

    test('a dotfile keeps its dot as part of the name', () async {
      final source = File(path.join(temporaryDirectory.path, '.env'))
        ..writeAsStringSync('A=1\n');

      final target = await nextCopyPath(source.path, temporaryDirectory.path);

      expect(path.basename(target), '.env copy');
    });
  });

  group('copyPathsIntoDirectory', () {
    test(
      'copies a file next to itself without overwriting the original',
      () async {
        final source = File(path.join(temporaryDirectory.path, 'notes.txt'))
          ..writeAsStringSync('original\n');

        final outcome = await copyPathsIntoDirectory(
          sourcePaths: [source.path],
          targetDirectory: temporaryDirectory.path,
        );

        expect(outcome.hasFailures, isFalse);
        expect(outcome.copiedPaths, hasLength(1));
        expect(path.basename(outcome.copiedPaths.single), 'notes copy.txt');
        expect(source.readAsStringSync(), 'original\n');
        expect(
          File(outcome.copiedPaths.single).readAsStringSync(),
          'original\n',
        );
      },
    );

    test(
      'copies a folder recursively, including empty nested folders',
      () async {
        final source = subdirectory('src')..createSync();
        File(path.join(source.path, 'boot.py')).writeAsStringSync('boot\n');
        final nested = Directory(path.join(source.path, 'pkg'))..createSync();
        File(path.join(nested.path, 'main.py')).writeAsStringSync('main\n');
        Directory(path.join(nested.path, 'empty')).createSync();

        final destination = subdirectory('dst')..createSync();
        final outcome = await copyPathsIntoDirectory(
          sourcePaths: [source.path],
          targetDirectory: destination.path,
        );

        expect(outcome.hasFailures, isFalse);
        expect(path.basename(outcome.copiedPaths.single), 'src copy');
        final copiedRoot = outcome.copiedPaths.single;
        expect(File(path.join(copiedRoot, 'boot.py')).existsSync(), isTrue);
        expect(
          File(path.join(copiedRoot, 'pkg', 'main.py')).readAsStringSync(),
          'main\n',
        );
        expect(
          Directory(path.join(copiedRoot, 'pkg', 'empty')).existsSync(),
          isTrue,
        );
      },
    );

    test('one missing source does not stop the rest of the batch', () async {
      final good = File(path.join(temporaryDirectory.path, 'good.py'))
        ..writeAsStringSync('ok\n');
      final missing = path.join(temporaryDirectory.path, 'gone.py');

      final outcome = await copyPathsIntoDirectory(
        sourcePaths: [missing, good.path],
        targetDirectory: temporaryDirectory.path,
      );

      expect(outcome.failures, hasLength(1));
      expect(outcome.failures.single.sourcePath, missing);
      expect(outcome.copiedPaths, hasLength(1));
      expect(
        File(path.join(temporaryDirectory.path, 'good copy.py')).existsSync(),
        isTrue,
      );
    });

    test('two sources with the same name both survive the paste', () async {
      final first = subdirectory('a')..createSync();
      final second = subdirectory('b')..createSync();
      File(path.join(first.path, 'same.txt')).writeAsStringSync('a\n');
      File(path.join(second.path, 'same.txt')).writeAsStringSync('b\n');
      final destination = subdirectory('dst')..createSync();

      final outcome = await copyPathsIntoDirectory(
        sourcePaths: [
          path.join(first.path, 'same.txt'),
          path.join(second.path, 'same.txt'),
        ],
        targetDirectory: destination.path,
      );

      expect(outcome.copiedPaths, hasLength(2));
      expect(
        File(path.join(destination.path, 'same copy.txt')).readAsStringSync(),
        'a\n',
      );
      expect(
        File(path.join(destination.path, 'same copy 2.txt')).readAsStringSync(),
        'b\n',
      );
    });

    test('a symbolic link inside a folder is skipped, not followed', () async {
      final source = subdirectory('linked')..createSync();
      File(path.join(source.path, 'real.txt')).writeAsStringSync('real\n');
      final link = Link(path.join(source.path, 'alias.txt'));
      try {
        link.createSync(path.join(source.path, 'real.txt'));
      } on FileSystemException {
        // Creating a symlink needs a privilege Windows may not grant here;
        // the branch under test is the `entry is Link` check above.
        markTestSkipped('symbolic links are not permitted on this machine');
        return;
      }
      final destination = subdirectory('dst')..createSync();

      final outcome = await copyPathsIntoDirectory(
        sourcePaths: [source.path],
        targetDirectory: destination.path,
      );

      expect(outcome.hasFailures, isFalse);
      expect(outcome.skippedLinks, 1);
      final copiedRoot = outcome.copiedPaths.single;
      expect(File(path.join(copiedRoot, 'real.txt')).existsSync(), isTrue);
      expect(Link(path.join(copiedRoot, 'alias.txt')).existsSync(), isFalse);
    });
  });

  group('structuralPasteProblem', () {
    test('refuses a folder pasted into its own subfolder', () {
      final problem = structuralPasteProblem(
        sourcePath: path.join(temporaryDirectory.path, 'src'),
        sourceIsDirectory: true,
        targetDirectory: path.join(temporaryDirectory.path, 'src', 'pkg'),
      );

      expect(problem, PasteTargetProblem.intoItself);
    });

    test('refuses a folder pasted onto itself', () {
      final source = path.join(temporaryDirectory.path, 'src');

      expect(
        structuralPasteProblem(
          sourcePath: source,
          sourceIsDirectory: true,
          targetDirectory: source,
        ),
        PasteTargetProblem.intoItself,
      );
    });

    test('allows a folder pasted into a sibling folder', () {
      expect(
        structuralPasteProblem(
          sourcePath: path.join(temporaryDirectory.path, 'src'),
          sourceIsDirectory: true,
          targetDirectory: path.join(temporaryDirectory.path, 'dst'),
        ),
        isNull,
      );
    });

    test('allows a file pasted into a folder that contains its name', () {
      // A file is never recursively copied, so `src/main.py` into `src` is a
      // normal duplicate and must not be blocked by the folder rule.
      expect(
        structuralPasteProblem(
          sourcePath: path.join(temporaryDirectory.path, 'src', 'main.py'),
          sourceIsDirectory: false,
          targetDirectory: path.join(temporaryDirectory.path, 'src'),
        ),
        isNull,
      );
    });
  });

  group('inspectPasteTarget', () {
    test('reports a deleted target folder', () async {
      final problem = await inspectPasteTarget(
        sourcePath: path.join(temporaryDirectory.path, 'src'),
        sourceIsDirectory: true,
        targetDirectory: path.join(temporaryDirectory.path, 'gone'),
      );

      expect(problem, PasteTargetProblem.missing);
    });

    test('reports a file used as a paste target', () async {
      final file = File(path.join(temporaryDirectory.path, 'file.txt'))
        ..writeAsStringSync('x\n');

      final problem = await inspectPasteTarget(
        sourcePath: path.join(temporaryDirectory.path, 'other.txt'),
        sourceIsDirectory: false,
        targetDirectory: file.path,
      );

      expect(problem, PasteTargetProblem.notADirectory);
    });
  });
}
