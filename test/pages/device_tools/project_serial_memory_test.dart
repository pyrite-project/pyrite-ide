import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pyrite_ide/core/i18n/i18n_key.dart';
import 'package:pyrite_ide/core/models/board_manager.dart';
import 'package:pyrite_ide/core/models/serial_port_descriptor.dart';
import 'package:pyrite_ide/core/services/file/file_provider.dart';
import 'package:pyrite_ide/core/services/message/ide_message.dart';
import 'package:pyrite_ide/core/services/project/project_context.dart';
import 'package:pyrite_ide/core/services/project/project_device_provider.dart';
import 'package:pyrite_ide/core/services/project/project_device_store.dart';
import 'package:pyrite_ide/core/services/project/project_provider.dart';
import 'package:pyrite_ide/core/services/serial/serial_provider.dart';
import 'package:pyrite_ide/pages/device_tools/device_tools_page.dart';

const _acm0 = SerialPortDescriptor(path: '/dev/ttyACM0');
const _ttyS0 = SerialPortDescriptor(path: '/dev/ttyS0');
const _ports = <SerialPortDescriptor>[_acm0, _ttyS0];

class _FakeSerialNotifier extends SerialNotifier {
  _FakeSerialNotifier(super.ref, List<SerialPortDescriptor> ports) {
    state = SerialProviderState(ports: ports);
  }

  final List<String> connectCalls = <String>[];
  bool failOpen = false;
  Completer<void>? gate;

  @override
  Future<void> performUpdate() async {}

  @override
  Future<void> refresh() async {}

  @override
  Future<void> connectPort(String path) async {
    connectCalls.add(path);
    final pending = gate;
    if (pending != null) await pending.future;
    if (failOpen) throw SerialOpenException(path, null);
    state = state.copyWith(selectedPortName: path, isConnected: true);
  }
}

class _FakeDeviceStore extends ProjectDeviceStore {
  _FakeDeviceStore({this.port});

  String? port;
  final List<(String, String)> saveCalls = <(String, String)>[];
  ProjectDeviceSaveResult nextResult = ProjectDeviceSaveResult.saved;
  bool throwOnSave = false;

  @override
  String? readLastSerialPort(String projectRoot) => port;

  @override
  Future<ProjectDeviceSaveResult> saveLastSerialPort(
    String projectRoot,
    String portPath,
  ) async {
    if (throwOnSave) throw StateError('save failed');
    saveCalls.add((projectRoot, portPath));
    if (nextResult == ProjectDeviceSaveResult.saved) port = portPath;
    return nextResult;
  }
}

class _Panel {
  _Panel(this.container, this.serial, this.store);

  final ProviderContainer container;
  final _FakeSerialNotifier serial;
  final _FakeDeviceStore store;
}

ProjectContext _mpy(String root) => ProjectContext(
  root: root,
  kind: ProjectKind.mpy,
  name: 'car',
  deviceRoot: root,
  entry: 'main.py',
);

ProjectContext _plain(String root) =>
    ProjectContext(root: root, kind: ProjectKind.plain, name: 'plain');

Directory _tempDir(String prefix) {
  final dir = Directory.systemTemp
      .createTempSync(prefix)
      .resolveSymbolicLinksSync();
  addTearDown(() {
    final created = Directory(dir);
    if (created.existsSync()) created.deleteSync(recursive: true);
  });
  return Directory(dir);
}

Future<_Panel> _pumpPanel(
  WidgetTester tester, {
  required Directory workspace,
  Map<String, ProjectContext> contexts = const {},
  _FakeDeviceStore? store,
}) async {
  final deviceStore = store ?? _FakeDeviceStore();
  late _FakeSerialNotifier serial;
  final container = ProviderContainer(
    overrides: [
      serialProvider.overrideWith((ref) {
        serial = _FakeSerialNotifier(ref, _ports);
        return serial;
      }),
      projectProvider.overrideWith((ref) async {
        final dir = ref.watch(fileProvider);
        if (dir == null) return null;
        return contexts[p.normalize(dir.path)];
      }),
      projectDeviceStoreProvider.overrideWithValue(deviceStore),
    ],
  );
  addTearDown(container.dispose);
  container.read(fileProvider.notifier).setDirectory(workspace);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: Scaffold(body: Tools(compact: true))),
    ),
  );
  await tester.pumpAndSettle();
  return _Panel(container, serial, deviceStore);
}

Future<void> _tapConnect(WidgetTester tester, String portPath) async {
  await tester.tap(find.text(portPath));
  await tester.pumpAndSettle();
  await tester.tap(find.text(I18nKey.devicesConnectSerial.fallback));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('扫描到的匹配串口才标注此项目上次使用', (tester) async {
    final dir = _tempDir('project_serial_marker_');
    final store = _FakeDeviceStore(port: '/dev/ttyACM0');
    await _pumpPanel(
      tester,
      workspace: dir,
      contexts: {p.normalize(dir.path): _mpy(dir.path)},
      store: store,
    );

    final badge = find.text(I18nKey.devicesProjectLastUsed.fallback);
    expect(badge, findsOneWidget);
    final tile = find.ancestor(of: badge, matching: find.byType(ExpansionTile));
    expect(
      find.descendant(of: tile, matching: find.text('/dev/ttyACM0')),
      findsOneWidget,
    );
    final otherTile = find.ancestor(
      of: find.text('/dev/ttyS0'),
      matching: find.byType(ExpansionTile),
    );
    expect(find.descendant(of: otherTile, matching: badge), findsNothing);
  });

  testWidgets('记录不在已扫描串口列表中时不标注', (tester) async {
    final dir = _tempDir('project_serial_missing_');
    await _pumpPanel(
      tester,
      workspace: dir,
      contexts: {p.normalize(dir.path): _mpy(dir.path)},
      store: _FakeDeviceStore(port: '/dev/ttyUSB9'),
    );
    expect(find.text(I18nKey.devicesProjectLastUsed.fallback), findsNothing);
  });

  testWidgets('普通项目不读取或标注串口记录', (tester) async {
    final dir = _tempDir('project_serial_plain_');
    await _pumpPanel(
      tester,
      workspace: dir,
      contexts: {p.normalize(dir.path): _plain(dir.path)},
      store: _FakeDeviceStore(port: '/dev/ttyACM0'),
    );
    expect(find.text(I18nKey.devicesProjectLastUsed.fallback), findsNothing);
  });

  testWidgets('手动连接成功后保存到当前 MPy 项目并立即标注', (tester) async {
    final dir = _tempDir('project_serial_connect_');
    final panel = await _pumpPanel(
      tester,
      workspace: dir,
      contexts: {p.normalize(dir.path): _mpy(dir.path)},
    );

    await _tapConnect(tester, '/dev/ttyACM0');

    expect(panel.serial.connectCalls, ['/dev/ttyACM0']);
    expect(panel.store.saveCalls, [(dir.path, '/dev/ttyACM0')]);
    expect(panel.container.read(serialProvider).isConnected, isTrue);
    expect(find.text(I18nKey.devicesProjectLastUsed.fallback), findsOneWidget);
  });

  testWidgets('连接失败不写入记录且显示原有错误', (tester) async {
    final dir = _tempDir('project_serial_fail_');
    final panel = await _pumpPanel(
      tester,
      workspace: dir,
      contexts: {p.normalize(dir.path): _mpy(dir.path)},
    );
    panel.serial.failOpen = true;

    await _tapConnect(tester, '/dev/ttyACM0');

    expect(panel.serial.connectCalls, ['/dev/ttyACM0']);
    expect(panel.store.saveCalls, isEmpty);
    expect(panel.container.read(serialProvider).isConnected, isFalse);
    final messages = panel.container.read(ideMessageProvider);
    expect(messages.single.type, IdeMessageType.error);
    panel.container
        .read(ideMessageProvider.notifier)
        .dismiss(messages.single.id);
    await tester.pump();
  });

  testWidgets('普通项目手动连接成功不写入项目记录', (tester) async {
    final dir = _tempDir('project_serial_plain_connect_');
    final panel = await _pumpPanel(
      tester,
      workspace: dir,
      contexts: {p.normalize(dir.path): _plain(dir.path)},
    );

    await _tapConnect(tester, '/dev/ttyACM0');

    expect(panel.serial.connectCalls, ['/dev/ttyACM0']);
    expect(panel.store.saveCalls, isEmpty);
    expect(panel.container.read(serialProvider).isConnected, isTrue);
  });

  testWidgets('连接期间切换项目后不写入任何项目', (tester) async {
    final dirA = _tempDir('project_serial_switch_a_');
    final dirB = _tempDir('project_serial_switch_b_');
    final panel = await _pumpPanel(
      tester,
      workspace: dirA,
      contexts: {
        p.normalize(dirA.path): _mpy(dirA.path),
        p.normalize(dirB.path): _mpy(dirB.path),
      },
    );

    await tester.tap(find.text('/dev/ttyACM0'));
    await tester.pumpAndSettle();
    panel.serial.gate = Completer<void>();
    await tester.tap(find.text(I18nKey.devicesConnectSerial.fallback));
    await tester.pump();

    panel.container.read(fileProvider.notifier).setDirectory(dirB);
    await tester.pump();
    panel.serial.gate!.complete();
    await tester.pumpAndSettle();

    expect(panel.serial.connectCalls, ['/dev/ttyACM0']);
    expect(panel.store.saveCalls, isEmpty);
  });

  testWidgets('连接途中关闭再重开同一路径也不继承旧请求', (tester) async {
    final dir = _tempDir('project_serial_reopen_');
    final panel = await _pumpPanel(
      tester,
      workspace: dir,
      contexts: {p.normalize(dir.path): _mpy(dir.path)},
    );
    await tester.tap(find.text('/dev/ttyACM0'));
    await tester.pumpAndSettle();
    panel.serial.gate = Completer<void>();
    await tester.tap(find.text(I18nKey.devicesConnectSerial.fallback));
    await tester.pump();
    panel.container.read(fileProvider.notifier)
      ..closeDirectory()
      ..setDirectory(Directory(dir.path));
    await tester.pumpAndSettle();
    panel.serial.gate!.complete();
    await tester.pumpAndSettle();
    expect(panel.store.saveCalls, isEmpty);
  });

  testWidgets('直接重连串口不改写项目记录', (tester) async {
    final dir = _tempDir('project_serial_reconnect_');
    final panel = await _pumpPanel(
      tester,
      workspace: dir,
      contexts: {p.normalize(dir.path): _mpy(dir.path)},
    );
    await _tapConnect(tester, '/dev/ttyACM0');
    expect(panel.store.saveCalls, hasLength(1));

    unawaited(
      panel.container.read(serialProvider.notifier).connectPort('/dev/ttyACM1'),
    );
    await tester.pumpAndSettle();

    expect(panel.serial.connectCalls, ['/dev/ttyACM0', '/dev/ttyACM1']);
    expect(panel.store.saveCalls, [(dir.path, '/dev/ttyACM0')]);
    expect(find.text(I18nKey.devicesProjectLastUsed.fallback), findsOneWidget);
  });

  testWidgets('记录保存抛出异常或失败不影响成功连接', (tester) async {
    final dir = _tempDir('project_serial_save_fail_');
    final store = _FakeDeviceStore()..throwOnSave = true;
    final panel = await _pumpPanel(
      tester,
      workspace: dir,
      contexts: {p.normalize(dir.path): _mpy(dir.path)},
      store: store,
    );

    await _tapConnect(tester, '/dev/ttyACM0');

    expect(panel.serial.connectCalls, ['/dev/ttyACM0']);
    expect(panel.container.read(serialProvider).isConnected, isTrue);
    expect(panel.container.read(ideMessageProvider), isEmpty);
    expect(find.text(I18nKey.devicesProjectLastUsed.fallback), findsNothing);
  });

  testWidgets('只读偏好保存返回 failed 不影响成功连接也不提示', (tester) async {
    final dir = _tempDir('project_serial_readonly_');
    final store = _FakeDeviceStore()
      ..nextResult = ProjectDeviceSaveResult.failed;
    final panel = await _pumpPanel(
      tester,
      workspace: dir,
      contexts: {p.normalize(dir.path): _mpy(dir.path)},
      store: store,
    );

    await _tapConnect(tester, '/dev/ttyACM0');

    expect(panel.store.saveCalls, [(dir.path, '/dev/ttyACM0')]);
    expect(panel.serial.connectCalls, ['/dev/ttyACM0']);
    expect(panel.container.read(serialProvider).isConnected, isTrue);
    expect(panel.container.read(ideMessageProvider), isEmpty);
  });

  for (final (label, result, key) in [
    (
      '记录已被跟踪',
      ProjectDeviceSaveResult.tracked,
      I18nKey.devicesProjectPortTracked,
    ),
    (
      '记录无法安全忽略',
      ProjectDeviceSaveResult.unsafe,
      I18nKey.devicesProjectPortUnsafe,
    ),
  ]) {
    testWidgets('$label 时提示但保持连接', (tester) async {
      final dir = _tempDir('project_serial_warn_');
      final store = _FakeDeviceStore()..nextResult = result;
      final panel = await _pumpPanel(
        tester,
        workspace: dir,
        contexts: {p.normalize(dir.path): _mpy(dir.path)},
        store: store,
      );

      await _tapConnect(tester, '/dev/ttyACM0');

      expect(panel.store.saveCalls, [(dir.path, '/dev/ttyACM0')]);
      expect(panel.container.read(serialProvider).isConnected, isTrue);
      final messages = panel.container.read(ideMessageProvider);
      expect(messages, hasLength(1));
      expect(messages.single.type, IdeMessageType.warning);
      expect(messages.single.message, key.fallback);
      expect(find.text(I18nKey.devicesProjectLastUsed.fallback), findsNothing);
      panel.container
          .read(ideMessageProvider.notifier)
          .dismiss(messages.single.id);
      await tester.pump();
    });
  }
}
