import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:pyrite_ide/core/services/project/private_path.dart';

void main() {
  const privateDir = '.pyrite';
  final upperPrivateDir = privateDir.toUpperCase();

  group('isProjectPrivatePath', () {
    test(
      'matches the private directory at any depth and with either slash',
      () {
        expect(isProjectPrivatePath(privateDir), isTrue);
        expect(isProjectPrivatePath('$privateDir/device.json'), isTrue);
        expect(isProjectPrivatePath('/repo/$privateDir/device.json'), isTrue);
        expect(
          isProjectPrivatePath('C:\\repo\\$privateDir\\device.json'),
          isTrue,
        );
        expect(
          isProjectPrivatePath('C:/repo\\$privateDir/device.json'),
          isTrue,
        );
        expect(
          isProjectPrivatePath('repo/sub/$privateDir/nested/a.txt'),
          isTrue,
        );
        expect(isProjectPrivatePath('$privateDir/'), isTrue);
        expect(isProjectPrivatePath('./$privateDir/a'), isTrue);
        expect(isProjectPrivatePath('$privateDir\\a'), isTrue);
      },
    );

    test('comparison is case-insensitive for the whole segment', () {
      expect(isProjectPrivatePath(upperPrivateDir), isTrue);
      expect(isProjectPrivatePath('repo/$upperPrivateDir/x'), isTrue);
      expect(isProjectPrivatePath('C:\\repo\\$upperPrivateDir\\x'), isTrue);
    });

    test('does not match look-alike file names', () {
      expect(isProjectPrivatePath('$privateDir-runtime.json'), isFalse);
      expect(isProjectPrivatePath('$privateDir.tmp'), isFalse);
      expect(isProjectPrivatePath('/repo/$privateDir-runtime.json'), isFalse);
      expect(isProjectPrivatePath('/repo/$privateDir.tmp'), isFalse);
      expect(isProjectPrivatePath('$privateDir.bak'), isFalse);
      expect(isProjectPrivatePath('${privateDir}2/file'), isFalse);
      expect(isProjectPrivatePath('my$privateDir/file'), isFalse);
      expect(isProjectPrivatePath('repo/$privateDir-runtime.json/x'), isFalse);
    });

    test('ordinary paths are not private', () {
      expect(isProjectPrivatePath(''), isFalse);
      expect(isProjectPrivatePath('/'), isFalse);
      expect(isProjectPrivatePath('/repo/main.py'), isFalse);
      expect(isProjectPrivatePath('C:\\repo\\main.py'), isFalse);
      expect(isProjectPrivatePath('/repo/.gitignore'), isFalse);
      expect(isProjectPrivatePath('/repo/.hidden/main.py'), isFalse);
      expect(isProjectPrivatePath('src/proj/main.py'), isFalse);
    });
  });

  group('isSafeLocalTransferPath', () {
    late Directory root;
    late Directory workspace;
    late Directory privateDirOnDisk;
    late File privateFile;
    late File normalFile;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('pyrite_private_path_');
      workspace = Directory(path.join(root.path, 'workspace'))
        ..createSync(recursive: true);
      privateDirOnDisk = Directory(path.join(workspace.path, privateDir))
        ..createSync(recursive: true);
      privateFile = File(path.join(privateDirOnDisk.path, 'device.json'))
        ..writeAsStringSync('{"lastSerialPort":"/dev/ttyUSB0"}');
      normalFile = File(path.join(workspace.path, 'main.py'))
        ..writeAsStringSync('print(1)');
    });

    tearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });

    test('accepts ordinary existing and not-yet-existing local paths', () {
      expect(isSafeLocalTransferPath(normalFile.path), isTrue);
      expect(isSafeLocalTransferPath(workspace.path), isTrue);
      expect(
        isSafeLocalTransferPath(path.join(workspace.path, 'new_dir', 'a.py')),
        isTrue,
      );
      expect(
        isSafeLocalTransferPath(
          path.join(workspace.path, '$privateDir-runtime.json'),
        ),
        isTrue,
      );
      expect(
        isSafeLocalTransferPath(path.join(workspace.path, '$privateDir.tmp')),
        isTrue,
      );
    });

    test('rejects private paths at any depth', () {
      expect(isSafeLocalTransferPath(privateDirOnDisk.path), isFalse);
      expect(isSafeLocalTransferPath(privateFile.path), isFalse);
      expect(
        isSafeLocalTransferPath(path.join(privateDirOnDisk.path, 'new')),
        isFalse,
      );
      expect(
        isSafeLocalTransferPath(
          path.join(workspace.path, 'sub', privateDir, 'x'),
        ),
        isFalse,
      );
    });

    test(
      'rejects links that resolve into the private directory',
      () {
        final linkFile = Link(path.join(workspace.path, 'alias.json'))
          ..createSync(privateFile.path);
        final linkDir = Link(path.join(workspace.path, 'alias'))
          ..createSync(privateDirOnDisk.path);
        final linkToLink = Link(path.join(workspace.path, 'alias2'))
          ..createSync(linkDir.path);

        expect(isSafeLocalTransferPath(linkFile.path), isFalse);
        expect(isSafeLocalTransferPath(linkDir.path), isFalse);
        expect(isSafeLocalTransferPath(linkToLink.path), isFalse);
        expect(
          isSafeLocalTransferPath(path.join(linkDir.path, 'new_file.py')),
          isFalse,
        );
        expect(
          isSafeLocalTransferPath(
            path.join(linkDir.path, 'sub', 'new_file.py'),
          ),
          isFalse,
        );
      },
      skip: Platform.isWindows,
    );

    test(
      'accepts links that resolve to ordinary locations only',
      () {
        final linkFile = Link(path.join(workspace.path, 'safe_link.py'))
          ..createSync(normalFile.path);
        final safeDir = Directory(path.join(workspace.path, 'real'))
          ..createSync();
        final linkDir = Link(path.join(workspace.path, 'safe_link_dir'))
          ..createSync(safeDir.path);

        expect(isSafeLocalTransferPath(linkFile.path), isTrue);
        expect(isSafeLocalTransferPath(linkDir.path), isTrue);
        expect(
          isSafeLocalTransferPath(path.join(linkDir.path, 'not_yet.py')),
          isTrue,
        );
      },
      skip: Platform.isWindows,
    );

    test(
      'treats a broken link as unsafe rather than guessing',
      () {
        final broken = Link(path.join(workspace.path, 'broken'))
          ..createSync(path.join(workspace.path, 'missing_target'));
        expect(isSafeLocalTransferPath(broken.path), isFalse);
      },
      skip: Platform.isWindows,
    );

    test('rejects paths that climb through the private segment', () {
      expect(
        isSafeLocalTransferPath(
          path.join(workspace.path, privateDir, '..', 'main.py'),
        ),
        isFalse,
      );
    });
  });
}
