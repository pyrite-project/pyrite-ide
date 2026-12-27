import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:git2dart/git2dart.dart' as git;
import 'package:path/path.dart' as p;
import 'package:pyrite_ide/core/services/project/private_path.dart';
import 'package:pyrite_ide/core/services/project/project_device_store.dart';

void main() {
  late Directory parent;
  late Directory root;
  const store = ProjectDeviceStore();

  String dataDirPath(String projectRoot) =>
      p.join(projectRoot, projectPrivateDirectoryName);
  String devicePath(String projectRoot) =>
      p.join(dataDirPath(projectRoot), projectDeviceFileName);
  File deviceFile(String projectRoot) => File(devicePath(projectRoot));
  File dataGitignore(String projectRoot) =>
      File(p.join(dataDirPath(projectRoot), '.gitignore'));

  setUp(() {
    parent = Directory(
      Directory.systemTemp
          .createTempSync('project_device_store_')
          .resolveSymbolicLinksSync(),
    );
    root = Directory(p.join(parent.path, 'car'))..createSync();
  });

  tearDown(() {
    if (parent.existsSync()) parent.deleteSync(recursive: true);
  });

  void initRepo(Directory dir) {
    final repo = git.Repository.init(path: dir.path);
    repo.free();
  }

  T withRepo<T>(Directory dir, T Function(git.Repository repo) body) {
    final repo = git.Repository.open(
      git.Repository.discover(startPath: dir.path),
    );
    try {
      return body(repo);
    } finally {
      repo.free();
    }
  }

  bool isIgnored(Directory repoRoot, String relativePath) => withRepo(
    repoRoot,
    (repo) => git.Ignore.pathIsIgnored(repo: repo, path: relativePath),
  );

  Set<git.GitStatus>? statusFile(Directory repoRoot, String relativePath) =>
      withRepo(repoRoot, (repo) {
        try {
          return repo.statusFile(relativePath);
        } catch (_) {
          return null;
        }
      });

  bool isTracked(Directory repoRoot, String relativePath) =>
      withRepo(repoRoot, (repo) {
        final index = repo.index;
        try {
          return index.find(relativePath);
        } finally {
          index.free();
        }
      });

  void stage(Directory repoRoot, String relativePath) {
    withRepo(repoRoot, (repo) {
      final index = repo.index;
      try {
        index.add(relativePath);
        index.write();
      } finally {
        index.free();
      }
    });
  }

  List<int>? indexBytes(Directory repoRoot) {
    final file = File(p.join(repoRoot.path, '.git', 'index'));
    return file.existsSync() ? file.readAsBytesSync() : null;
  }

  test('只更新 lastSerialPort 并保留已有字段，原子写入不留临时文件', () async {
    expect(
      await store.saveLastSerialPort(root.path, '/dev/ttyACM0'),
      ProjectDeviceSaveResult.saved,
    );
    final raw =
        jsonDecode(deviceFile(root.path).readAsStringSync())
            as Map<String, dynamic>;
    expect(raw, {'lastSerialPort': '/dev/ttyACM0'});
    expect(store.readLastSerialPort(root.path), '/dev/ttyACM0');

    deviceFile(root.path).writeAsStringSync(
      jsonEncode({
        'lastSerialPort': 'COM1',
        'extra': true,
        'nested': {'keep': 1},
      }),
    );
    expect(
      await store.saveLastSerialPort(root.path, '/dev/ttyUSB3'),
      ProjectDeviceSaveResult.saved,
    );
    final updated =
        jsonDecode(deviceFile(root.path).readAsStringSync())
            as Map<String, dynamic>;
    expect(updated, {
      'lastSerialPort': '/dev/ttyUSB3',
      'extra': true,
      'nested': {'keep': 1},
    });
    final leftovers = Directory(dataDirPath(root.path))
        .listSync()
        .map((entity) => p.basename(entity.path))
        .where((name) => name.endsWith('.tmp'))
        .toList();
    expect(leftovers, isEmpty);
  });

  test('读取偏好只在数据目录和普通文件存在时返回，不创建目录', () async {
    expect(store.readLastSerialPort(root.path), isNull);
    expect(Directory(dataDirPath(root.path)).existsSync(), isFalse);

    Directory(dataDirPath(root.path)).createSync();
    deviceFile(root.path).writeAsStringSync('{not json');
    expect(store.readLastSerialPort(root.path), isNull);

    deviceFile(root.path).writeAsStringSync('{"lastSerialPort": 7}');
    expect(store.readLastSerialPort(root.path), isNull);

    deviceFile(root.path).writeAsStringSync('[]');
    expect(store.readLastSerialPort(root.path), isNull);

    deviceFile(
      root.path,
    ).writeAsStringSync('{"lastSerialPort":"COM7","other":1}');
    expect(store.readLastSerialPort(root.path), 'COM7');
  });

  test('损坏或非对象的偏好保持原样，下一次可正常更新', () async {
    var index = 0;
    for (final content in ['{not json', '[]', '"text"', '', '{"bad":']) {
      final dir = Directory(p.join(parent.path, 'broken_${index++}'))
        ..createSync();
      Directory(p.join(dir.path, projectPrivateDirectoryName)).createSync();
      final file = File(
        p.join(dir.path, projectPrivateDirectoryName, projectDeviceFileName),
      )..writeAsStringSync(content);
      expect(
        await store.saveLastSerialPort(dir.path, 'COM8'),
        ProjectDeviceSaveResult.failed,
        reason: content,
      );
      expect(file.readAsStringSync(), content, reason: content);
      expect(
        File(
          p.join(dir.path, projectPrivateDirectoryName, '.gitignore'),
        ).existsSync(),
        isFalse,
        reason: content,
      );
    }

    // 有效对象中的坏字段可被修正，同时未知字段保留。
    final dir = Directory(p.join(parent.path, 'fixable'))..createSync();
    Directory(p.join(dir.path, projectPrivateDirectoryName)).createSync();
    final file = File(
      p.join(dir.path, projectPrivateDirectoryName, projectDeviceFileName),
    )..writeAsStringSync('{"lastSerialPort":7,"keep":"x"}');
    expect(
      await store.saveLastSerialPort(dir.path, 'COM8'),
      ProjectDeviceSaveResult.saved,
    );
    expect(jsonDecode(file.readAsStringSync()), {
      'lastSerialPort': 'COM8',
      'keep': 'x',
    });
  });

  test('非 Git 项目首次保存也写目录内自忽略规则', () async {
    expect(
      await store.saveLastSerialPort(root.path, '/dev/ttyACM0'),
      ProjectDeviceSaveResult.saved,
    );
    expect(File(p.join(root.path, '.gitignore')).existsSync(), isFalse);
    expect(dataGitignore(root.path).existsSync(), isTrue);
    expect(
      dataGitignore(root.path).readAsStringSync().split('\n'),
      contains('*'),
    );
    expect(store.readLastSerialPort(root.path), '/dev/ttyACM0');
  });

  test('Git 项目首次保存用目录内规则忽略，不修改根 .gitignore 或索引', () async {
    initRepo(root);
    final rootIgnore = File(p.join(root.path, '.gitignore'))
      ..writeAsStringSync('*.log\n');
    final indexBefore = indexBytes(root);

    expect(
      await store.saveLastSerialPort(root.path, '/dev/ttyACM0'),
      ProjectDeviceSaveResult.saved,
    );

    expect(rootIgnore.readAsStringSync(), '*.log\n');
    expect(dataGitignore(root.path).existsSync(), isTrue);
    expect(
      dataGitignore(root.path).readAsStringSync().split('\n'),
      contains('*'),
    );
    final relDevice = '$projectPrivateDirectoryName/$projectDeviceFileName';
    expect(isIgnored(root, relDevice), isTrue);
    expect(statusFile(root, relDevice), {git.GitStatus.ignored});
    expect(statusFile(root, '$projectPrivateDirectoryName/.gitignore'), {
      git.GitStatus.ignored,
    });
    expect(isTracked(root, relDevice), isFalse);
    expect(indexBytes(root), indexBefore);
  });

  test('根 .gitignore 已忽略数据目录时不再写目录内规则', () async {
    initRepo(root);
    final rootIgnore = File(p.join(root.path, '.gitignore'))
      ..writeAsStringSync('/$projectPrivateDirectoryName/\n');
    final indexBefore = indexBytes(root);

    expect(
      await store.saveLastSerialPort(root.path, '/dev/ttyACM0'),
      ProjectDeviceSaveResult.saved,
    );

    expect(rootIgnore.readAsStringSync(), '/$projectPrivateDirectoryName/\n');
    expect(dataGitignore(root.path).existsSync(), isFalse);
    final relDevice = '$projectPrivateDirectoryName/$projectDeviceFileName';
    expect(isIgnored(root, relDevice), isTrue);
    expect(statusFile(root, relDevice), {git.GitStatus.ignored});
    expect(indexBytes(root), indexBefore);
  });

  test('目录内已有未跟踪 .gitignore 时补充 *，再次保存保持幂等', () async {
    initRepo(root);
    Directory(dataDirPath(root.path)).createSync();
    final inner = dataGitignore(root.path)..writeAsStringSync('foo\n');

    expect(
      await store.saveLastSerialPort(root.path, '/dev/ttyACM0'),
      ProjectDeviceSaveResult.saved,
    );
    final afterFirst = inner.readAsStringSync();
    expect(afterFirst.split('\n'), containsAll(<String>['foo', '*']));
    expect(
      isIgnored(root, '$projectPrivateDirectoryName/$projectDeviceFileName'),
      isTrue,
    );
    expect(File(p.join(root.path, '.gitignore')).existsSync(), isFalse);

    expect(
      await store.saveLastSerialPort(root.path, '/dev/ttyUSB1'),
      ProjectDeviceSaveResult.saved,
    );
    expect(inner.readAsStringSync(), afterFirst);
    expect(store.readLastSerialPort(root.path), '/dev/ttyUSB1');
  });

  test('已跟踪的串口记录被拒绝保存，索引与规则文件保持原样', () async {
    initRepo(root);
    Directory(dataDirPath(root.path)).createSync();
    final device = deviceFile(root.path)
      ..writeAsStringSync('{"lastSerialPort":"OLD"}');
    final relDevice = '$projectPrivateDirectoryName/$projectDeviceFileName';
    stage(root, relDevice);
    expect(isTracked(root, relDevice), isTrue);
    final indexBefore = indexBytes(root);

    expect(
      await store.saveLastSerialPort(root.path, 'COM9'),
      ProjectDeviceSaveResult.tracked,
    );

    expect(device.readAsStringSync(), '{"lastSerialPort":"OLD"}');
    expect(dataGitignore(root.path).existsSync(), isFalse);
    expect(indexBytes(root), indexBefore);
  });

  test('被根规则忽略但已被跟踪的记录同样拒绝保存', () async {
    initRepo(root);
    File(
      p.join(root.path, '.gitignore'),
    ).writeAsStringSync('/$projectPrivateDirectoryName/\n');
    Directory(dataDirPath(root.path)).createSync();
    final device = deviceFile(root.path)
      ..writeAsStringSync('{"lastSerialPort":"OLD"}');
    final relDevice = '$projectPrivateDirectoryName/$projectDeviceFileName';
    stage(root, relDevice);
    final indexBefore = indexBytes(root);

    expect(
      await store.saveLastSerialPort(root.path, 'COM9'),
      ProjectDeviceSaveResult.tracked,
    );

    expect(device.readAsStringSync(), '{"lastSerialPort":"OLD"}');
    expect(indexBytes(root), indexBefore);
  });

  test('目录内 .gitignore 已被跟踪且未忽略记录时不修改它', () async {
    initRepo(root);
    Directory(dataDirPath(root.path)).createSync();
    final inner = dataGitignore(root.path)..writeAsStringSync('foo\n');
    final relIgnore = '$projectPrivateDirectoryName/.gitignore';
    stage(root, relIgnore);
    final indexBefore = indexBytes(root);

    expect(
      await store.saveLastSerialPort(root.path, 'COM9'),
      ProjectDeviceSaveResult.tracked,
    );

    expect(inner.readAsStringSync(), 'foo\n');
    expect(deviceFile(root.path).existsSync(), isFalse);
    expect(indexBytes(root), indexBefore);
  });

  test('嵌套项目只忽略自己的数据目录', () async {
    initRepo(parent);
    expect(
      await store.saveLastSerialPort(root.path, '/dev/ttyACM0'),
      ProjectDeviceSaveResult.saved,
    );
    expect(
      isIgnored(
        parent,
        'car/$projectPrivateDirectoryName/$projectDeviceFileName',
      ),
      isTrue,
    );
    expect(File(p.join(parent.path, '.gitignore')).existsSync(), isFalse);
    expect(Directory(dataDirPath(parent.path)).existsSync(), isFalse);

    // 相邻项目的私有目录不受 car 的规则影响。
    Directory(
      p.join(parent.path, 'other', projectPrivateDirectoryName),
    ).createSync(recursive: true);
    File(
      p.join(
        parent.path,
        'other',
        projectPrivateDirectoryName,
        projectDeviceFileName,
      ),
    ).writeAsStringSync('{}');
    expect(
      isIgnored(
        parent,
        'other/$projectPrivateDirectoryName/$projectDeviceFileName',
      ),
      isFalse,
    );
  });

  test('工作区根为链接时仍写在真实项目位置并自忽略', () async {
    initRepo(parent);
    final alias = Link(p.join(parent.path, 'car-alias'));
    alias.createSync(root.path);

    expect(
      await store.saveLastSerialPort(alias.path, '/dev/ttyUSB3'),
      ProjectDeviceSaveResult.saved,
    );

    expect(
      deviceFile(root.path).readAsStringSync(),
      '{"lastSerialPort":"/dev/ttyUSB3"}',
    );
    expect(
      isIgnored(
        parent,
        'car/$projectPrivateDirectoryName/$projectDeviceFileName',
      ),
      isTrue,
    );
    expect(File(p.join(parent.path, '.gitignore')).existsSync(), isFalse);
    expect(store.readLastSerialPort(alias.path), '/dev/ttyUSB3');
    expect(store.readLastSerialPort(root.path), '/dev/ttyUSB3');
  }, skip: Platform.isWindows);

  test('符号链接的数据目录、记录或规则文件都不被跟随', () async {
    // 数据目录是指向项目外目录的链接。
    final outside = Directory(p.join(parent.path, 'outside'))..createSync();
    Link(dataDirPath(root.path)).createSync(outside.path);
    expect(
      await store.saveLastSerialPort(root.path, '/dev/ttyACM0'),
      ProjectDeviceSaveResult.unsafe,
    );
    expect(outside.listSync().whereType<File>(), isEmpty);
    expect(store.readLastSerialPort(root.path), isNull);

    // device.json 是指向项目外文件的链接。
    final project2 = Directory(p.join(parent.path, 'project2'))..createSync();
    Directory(dataDirPath(project2.path)).createSync();
    final externalDevice = File(p.join(outside.path, 'device.json'))
      ..writeAsStringSync('{"lastSerialPort":"EXTERNAL"}');
    Link(devicePath(project2.path)).createSync(externalDevice.path);
    expect(
      await store.saveLastSerialPort(project2.path, '/dev/ttyACM0'),
      ProjectDeviceSaveResult.unsafe,
    );
    expect(externalDevice.readAsStringSync(), '{"lastSerialPort":"EXTERNAL"}');
    expect(store.readLastSerialPort(project2.path), isNull);

    // 目录内忽略规则本身也是链接。
    final project3 = Directory(p.join(parent.path, 'project3'))..createSync();
    Directory(dataDirPath(project3.path)).createSync();
    final externalIgnore = File(p.join(outside.path, '.gitignore'))
      ..writeAsStringSync('foo\n');
    Link(dataGitignore(project3.path).path).createSync(externalIgnore.path);
    expect(
      await store.saveLastSerialPort(project3.path, '/dev/ttyACM0'),
      ProjectDeviceSaveResult.unsafe,
    );
    expect(externalIgnore.readAsStringSync(), 'foo\n');
    expect(deviceFile(project3.path).existsSync(), isFalse);
  }, skip: Platform.isWindows);

  test('目录不可写和项目目录缺失返回 failed 而不抛出', () async {
    expect(
      await store.saveLastSerialPort(p.join(root.path, 'missing'), 'COM1'),
      ProjectDeviceSaveResult.failed,
    );

    if (Platform.isWindows) {
      markTestSkipped('Windows 不通过 chmod 模拟只读目录');
      return;
    }
    if (Process.runSync('id', ['-u']).stdout.toString().trim() == '0') {
      markTestSkipped('root 用户不受目录只读权限限制');
      return;
    }
    final readOnly = Directory(p.join(parent.path, 'readonly'))..createSync();
    final chmod = Process.runSync('chmod', ['555', readOnly.path]);
    expect(chmod.exitCode, 0);
    try {
      expect(
        await store.saveLastSerialPort(readOnly.path, 'COM1'),
        ProjectDeviceSaveResult.failed,
      );
    } finally {
      Process.runSync('chmod', ['755', readOnly.path]);
    }
  }, skip: Platform.isWindows);

  test('并发保存时临时文件互不覆盖，最终记录为其中之一', () async {
    final results = await Future.wait([
      store.saveLastSerialPort(root.path, 'COM1'),
      store.saveLastSerialPort(root.path, 'COM2'),
    ]);
    expect(results, everyElement(ProjectDeviceSaveResult.saved));
    expect(store.readLastSerialPort(root.path), anyOf('COM1', 'COM2'));
    final leftovers = Directory(dataDirPath(root.path))
        .listSync()
        .map((entity) => p.basename(entity.path))
        .where((name) => name.endsWith('.tmp'))
        .toList();
    expect(leftovers, isEmpty);
  });
}
