import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pyrite_ide/core/services/file/file_provider.dart';
import 'package:pyrite_ide/core/services/project/project_context.dart';
import 'package:pyrite_ide/core/services/project/project_device_provider.dart';
import 'package:pyrite_ide/core/services/project/project_device_store.dart';
import 'package:pyrite_ide/core/services/project/project_provider.dart';

class _RecordingStore extends ProjectDeviceStore {
  _RecordingStore(this.port);

  final String? port;
  final List<String> reads = <String>[];

  @override
  String? readLastSerialPort(String projectRoot) {
    reads.add(projectRoot);
    return port;
  }
}

ProjectContext _mpy(String root) => ProjectContext(
  root: root,
  kind: ProjectKind.mpy,
  name: 'car',
  deviceRoot: root,
  entry: 'main.py',
);

void main() {
  late Directory parent;

  setUp(() {
    parent = Directory(
      Directory.systemTemp
          .createTempSync('project_device_provider_')
          .resolveSymbolicLinksSync(),
    );
  });

  tearDown(() {
    if (parent.existsSync()) parent.deleteSync(recursive: true);
  });

  Future<String?> readPortFor(
    ProjectContext? project, {
    _RecordingStore? store,
  }) async {
    final recording = store ?? _RecordingStore('/dev/ttyACM0');
    final container = ProviderContainer(
      overrides: [
        projectProvider.overrideWith((ref) async => project),
        projectDeviceStoreProvider.overrideWithValue(recording),
      ],
    );
    addTearDown(container.dispose);
    await container.read(projectProvider.future);
    final port = container.read(projectLastSerialPortProvider);
    if (project == null || !isMpyProjectContext(project)) {
      expect(recording.reads, isEmpty);
    } else {
      expect(recording.reads, [project.root]);
    }
    return port;
  }

  test('只为有效的 MPy 项目读取串口记录', () async {
    expect(await readPortFor(_mpy('/tmp/car')), '/dev/ttyACM0');
    expect(await readPortFor(null), isNull);
    expect(
      await readPortFor(
        const ProjectContext(
          root: '/tmp/plain',
          kind: ProjectKind.plain,
          name: 'p',
        ),
      ),
      isNull,
    );
    expect(
      await readPortFor(
        const ProjectContext(
          root: '/tmp/plugin',
          kind: ProjectKind.plugin,
          name: 'pl',
        ),
      ),
      isNull,
    );
    expect(
      await readPortFor(
        const ProjectContext(
          root: '/tmp/exp',
          kind: ProjectKind.exp,
          name: 'e',
        ),
      ),
      isNull,
    );
    expect(
      await readPortFor(
        const ProjectContext(
          root: '/tmp/bad',
          kind: ProjectKind.mpy,
          name: 'bad',
          error: 'project.toml 格式错误',
        ),
      ),
      isNull,
    );
  });

  test('工作区切换和关闭后不沿用上一个项目的串口', () async {
    final car = Directory(p.join(parent.path, 'car'))..createSync();
    File(p.join(car.path, 'project.toml')).writeAsStringSync('kind="mpy"');
    const store = ProjectDeviceStore();
    expect(
      await store.saveLastSerialPort(car.path, '/dev/ttyACM0'),
      ProjectDeviceSaveResult.saved,
    );

    final plain = Directory(p.join(parent.path, 'plain'))..createSync();
    final plainData = Directory(p.join(plain.path, '.pyrite'))
      ..createSync(recursive: true);
    File(
      p.join(plainData.path, 'device.json'),
    ).writeAsStringSync('{"lastSerialPort":"COM_PLAIN"}');

    final rover = Directory(p.join(parent.path, 'rover'))..createSync();
    File(p.join(rover.path, 'project.toml')).writeAsStringSync('kind="mpy"');
    expect(
      await store.saveLastSerialPort(rover.path, '/dev/ttyUSB7'),
      ProjectDeviceSaveResult.saved,
    );

    final broken = Directory(p.join(parent.path, 'broken'))..createSync();
    File(p.join(broken.path, 'project.toml')).writeAsStringSync('kind=');
    expect(
      await store.saveLastSerialPort(broken.path, 'COM_BROKEN'),
      ProjectDeviceSaveResult.saved,
    );

    final container = ProviderContainer();
    addTearDown(container.dispose);
    final files = container.read(fileProvider.notifier);

    files.setDirectory(car);
    expect(
      (await container.read(projectProvider.future))!.kind,
      ProjectKind.mpy,
    );
    expect(container.read(projectLastSerialPortProvider), '/dev/ttyACM0');

    // 刚切换时新清单尚未加载，旧的端口不能在此期间透出。
    files.setDirectory(plain);
    expect(container.read(projectLastSerialPortProvider), isNull);
    expect(
      (await container.read(projectProvider.future))!.kind,
      ProjectKind.plain,
    );
    expect(container.read(projectLastSerialPortProvider), isNull);

    files.setDirectory(rover);
    await container.read(projectProvider.future);
    expect(container.read(projectLastSerialPortProvider), '/dev/ttyUSB7');

    files.setDirectory(broken);
    await container.read(projectProvider.future);
    expect(container.read(projectLastSerialPortProvider), isNull);

    files.closeDirectory();
    expect(container.read(projectLastSerialPortProvider), isNull);
    expect(await container.read(projectProvider.future), isNull);
  });

  test('isSameProjectRoot 比较规范化路径与链接别名', () {
    final root = Directory(p.join(parent.path, 'real'))..createSync();
    expect(isSameProjectRoot(root.path, '${root.path}/'), isTrue);
    expect(isSameProjectRoot(root.path, null), isFalse);
    expect(isSameProjectRoot(root.path, p.join(parent.path, 'other')), isFalse);

    if (Platform.isWindows) return;
    final alias = Link(p.join(parent.path, 'alias'));
    alias.createSync(root.path);
    expect(isSameProjectRoot(root.path, alias.path), isTrue);
  });
}
