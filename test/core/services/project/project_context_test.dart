import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pyrite_ide/core/services/device/board_sync_plan.dart';
import 'package:pyrite_ide/core/services/project/project_context.dart';
import 'package:pyrite_ide/core/services/serial/device_run_directory.dart';

void main() {
  late Directory dir;
  late File manifest;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('project_context_');
    manifest = File(p.join(dir.path, 'project.toml'));
  });
  tearDown(() => dir.delete(recursive: true));
  Future<ProjectContext> load([String? text]) async {
    if (text != null) await manifest.writeAsString(text);
    return ProjectContext.load(dir);
  }

  test('只读取工作区根清单，不改写普通目录或旧插件', () async {
    await Directory(p.join(dir.path, '.pyrite')).create();
    await File(
      p.join(dir.path, '.pyrite', 'project.toml'),
    ).writeAsString('kind="exp"');
    expect((await load()).kind, ProjectKind.plain);
    final plugin = File(p.join(dir.path, 'plugin.toml'));
    await plugin.writeAsString('# old');
    final old = await load();
    expect(old.legacyPlugin, isTrue);
    expect(old.kind, ProjectKind.plugin);
    expect(old.canSync, isFalse);
    expect(await manifest.exists(), isFalse);
    expect((await load('kind="mpy"')).kind, ProjectKind.mpy);
    expect(await plugin.readAsString(), '# old');
  });

  test('设备根默认平铺，项目配置不作为板端脚本', () async {
    final project = await load('kind="mpy"');
    expect(project.deviceRoot, dir.path);
    expect(project.entry, 'main.py');
    expect(project.name, p.basename(dir.path));
    expect(project.canSync, isTrue);
    expect(project.canRunLocal(manifest.path), isFalse);
    expect(
      project.canRunLocal(p.join(dir.path, '.pyrite', 'temp.py')),
      isFalse,
    );
    expect(project.canRunLocal(p.join(dir.path, 'main.py')), isTrue);
  });

  test('设备子树映射不改变工作区根，工作区外标签独立', () async {
    final src = await Directory(p.join(dir.path, 'src')).create();
    final project = await load(
      'kind="mpy"\nname="小车"\n[device]\nroot="src"\nentry="app.py"',
    );
    expect(project.root, dir.path);
    expect(project.name, '小车');
    expect(project.entry, 'app.py');
    expect(project.deviceRoot, src.path);
    final script = p.join(src.path, 'lib', 'read.py');
    expect(project.canRunLocal(script), isTrue);
    expect(project.canRunLocal(p.join(dir.path, 'tools', 'build.py')), isFalse);
    expect(project.canRunLocal(p.join(dir.parent.path, 'outside.py')), isTrue);
    expect(
      resolveDeviceRunWorkingDirectory(
        localFilePath: script,
        workspaceRootPath: project.deviceRoot,
      ),
      '/lib',
    );
  });

  test('Plugin 与 Exp 不启用项目同步和设备试跑', () async {
    for (final kind in [ProjectKind.plugin, ProjectKind.exp]) {
      final project = await load('kind="${kind.name}"');
      expect(project.kind, kind);
      expect(project.canSync, isFalse);
      expect(project.canRunLocal(p.join(dir.path, '__main__.py')), isFalse);
    }
  });

  test('无名称或空白名称均使用工作区目录名', () async {
    for (final suffix in ['', '\nname="   "']) {
      final project = await load('kind="plugin"$suffix');
      expect(project.kind, ProjectKind.plugin);
      expect(project.name, p.basename(dir.path));
    }
  });

  test('不安全路径和无效清单按普通目录展示，但禁止同步和试跑', () async {
    for (final text in [
      'kind =',
      'kind=1\nkind=2',
      '',
      'kind="other"',
      'kind="plain"',
      'kind=55',
      'kind="mpy"\nname=4',
      'kind="mpy"\ndevice=false',
      for (final root in [
        '..',
        'src/../.',
        'missing',
        '/',
        'C:/src',
        r'C:\src',
        r'\\host\folder',
        '.pyrite',
        '',
      ])
        "kind='mpy'\n[device]\nroot='$root'",
      "kind='mpy'\n[device]\nentry='../other.py'",
      "kind='mpy'\n[device]\nentry=1",
    ]) {
      final project = await load(text);
      expect(project.kind, ProjectKind.plain, reason: text);
      expect(project.name, p.basename(dir.path));
      expect(allowsSyncPath('a.py', project), isFalse, reason: text);
      expect(project.error, isNotNull, reason: text);
      expect(project.canSync, isFalse, reason: text);
      expect(
        project.canRunLocal(p.join(dir.path, 'a.py')),
        isFalse,
        reason: text,
      );
    }
  });

  test('不能通过选择控制目录为设备根或打开私有目录的别名绕过排除', () async {
    for (final folder in ['.git', '.pyrite']) {
      final child = await Directory(p.join(dir.path, folder)).create();
      expect(
        (await load('kind="mpy"\n[device]\nroot="$folder"')).canSync,
        isFalse,
      );
      if (folder == '.pyrite' && !Platform.isWindows) {
        final alias = await Link(p.join(dir.path, 'alias')).create(child.path);
        expect(
          (await ProjectContext.load(Directory(alias.path))).canSync,
          isFalse,
        );
      }
    }
  });

  test('旧插件清单为目录或断链时不允许设备同步', () async {
    final pluginPath = p.join(dir.path, 'plugin.toml');
    final folder = await Directory(pluginPath).create();
    expect((await load()).canSync, isFalse);
    await folder.delete();
    if (!Platform.isWindows) {
      final link = await Link(pluginPath).create(p.join(dir.path, 'missing'));
      expect((await load()).canSync, isFalse);
      await link.delete();
    }
    final plugin = File(pluginPath);
    await plugin.writeAsString('id =');
    final broken = await load();
    expect(broken.canSync, isFalse);
    expect(broken.error, contains('plugin.toml'));
    expect(broken.manifestPath, pluginPath);
    expect((await load('kind="mpy"')).canSync, isTrue);
  });

  test('拒绝链接形式的设备根、入口和项目清单', () async {
    await Link(p.join(dir.path, 'link')).create(dir.parent.path);
    for (final key in ['root="link"', 'entry="link/app.py"']) {
      expect((await load('kind="mpy"\n[device]\n$key')).canSync, isFalse);
    }
    await manifest.delete();
    await Link(manifest.path).create(p.join(dir.path, 'missing'));
    expect((await load()).canSync, isFalse);
  }, skip: Platform.isWindows);
}
