import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pyrite_ide/core/services/persistence/plugin_persistence.dart';
import 'package:pyrite_ide/core/services/project/project_context.dart';
import 'package:pyrite_ide/core/services/project/project_creation.dart';
import 'package:pyrite_ide/core/services/project/project_settings.dart';
import 'package:toml/toml.dart';

void main() {
  late Directory root;
  late File config;
  late File plugin;
  setUp(() {
    root = Directory.systemTemp.createTempSync('project_settings_');
    config = File(p.join(root.path, 'project.toml'));
    plugin = File(p.join(root.path, 'plugin.toml'));
  });
  tearDown(() => root.deleteSync(recursive: true));
  Future<ProjectSettings> load() async =>
      ProjectSettings.load(await ProjectContext.load(root));
  void allow(Iterable<String> _) {}
  const legacy = '''
[general] # v1
name='旧插件'
id = 'old' # 不删
version = "1.0.0"
[tools]
id = 'old'
''';
  final v2 = buildPluginManifestToml(
    name: '示例',
    pluginId: 'org.example.sample',
  );

  test('插件名称、项目名、版本及 ID 独立修改，同步更新必需的命名空间', () async {
    const source =
        '# 项目\r\nkind = "plugin"\r\nname = "原名" # 标题\r\n[custom]\r\nname = "原名"\r\n';
    config.writeAsStringSync(source);
    plugin.writeAsStringSync(v2);
    final settings = await load();
    final changed = await settings.save(
      name: '工程',
      pluginName: '插件',
      pluginId: 'org.example.renamed',
      version: '2.0.0-beta.1',
      checkBeforeWrite: allow,
    );
    expect(changed.keys, unorderedEquals([config.path, plugin.path]));
    expect(config.readAsStringSync(), source.replaceFirst('"原名"', '"工程"'));
    expect(
      plugin.readAsStringSync(),
      v2
          .replaceAll('org.example.sample', 'org.example.renamed')
          .replaceFirst('示例', '插件')
          .replaceFirst('0.1.0', '2.0.0-beta.1'),
    );
    final reopened = await load();
    expect(reopened.project.name, '工程');
    expect(reopened.plugin!.id, 'org.example.renamed');
    expect(reopened.plugin!.version, '2.0.0-beta.1');
    expect(PluginTomlParser.parse(plugin.readAsStringSync()).name, '插件');
    expect(root.listSync(), hasLength(2));
  });

  test('命名空间只更新标识引用，保留同名文本、注释和语言事件', () async {
    config.writeAsStringSync('kind="plugin"');
    final source = v2.replaceFirst(
      'activation_events = ["onView:org.example.sample.main"]',
      '''
activation_events = [
  "onView:org.example.sample.main", # org.example.sample.main
  "onCommand:org.example.sample.run", "onLanguage:org.example.sample",
]
description = "org.example.sample"
contributes.commands = [ { id = "org.example.sample.run", title = "org.example.sample.run" } ]
contributes.menus = [ { location = "view/title", command = "org.example.sample.run", view = "org.example.sample.main" } ]
''',
    );
    plugin.writeAsStringSync(source);
    await (await load()).save(
      pluginId: 'org.example.next',
      checkBeforeWrite: allow,
    );
    final text = plugin.readAsStringSync();
    final manifest = PluginTomlParser.parse(text).manifest!;
    expect(manifest.contributes.commands.single.id, 'org.example.next.run');
    expect(manifest.contributes.menus.single.view, 'org.example.next.main');
    expect(
      manifest.contributes.commands.single.title,
      'org.example.sample.run',
    );
    expect(manifest.description, 'org.example.sample');
    expect(
      manifest.activationEvents,
      contains('onLanguage:org.example.sample'),
    );
    expect(text, contains('# org.example.sample.main'));
  });

  for (final migrated in [false, true]) {
    test('旧声明编辑保持 [general] 格式，已迁移项目：$migrated', () async {
      if (migrated) config.writeAsStringSync('kind="plugin"');
      plugin.writeAsStringSync(legacy);
      final settings = await load();
      expect(settings.plugin!.isV2, isFalse);
      expect(settings.project.legacyPlugin, !migrated);
      final saved = await settings.save(
        pluginId: 'new-id',
        version: '1.1.0',
        checkBeforeWrite: allow,
      );
      expect(saved.keys, [plugin.path]);
      expect(
        plugin.readAsStringSync(),
        legacy.replaceFirst("'old'", '"new-id"').replaceFirst('1.0.0', '1.1.0'),
      );
      expect(config.existsSync(), migrated);
      expect((await load()).plugin!.id, 'new-id');
    });
  }

  test('插件声明不可读仍可改项目名，不重建或替换插件声明', () async {
    config.writeAsStringSync('kind="plugin"');
    plugin.writeAsStringSync('bad = ');
    final settings = await load();
    expect(settings.plugin, isNull);
    await settings.save(name: '工作区', checkBeforeWrite: allow);
    expect(plugin.readAsStringSync(), 'bad = ');
    expect((await load()).project.name, '工作区');
  });

  test('校验和磁盘冲突发生在任何写入之前', () async {
    const source = 'kind="plugin"';
    config.writeAsStringSync(source);
    plugin.writeAsStringSync(v2);
    final settings = await load();
    for (final id in ['bad id', 'com..bad', '../outside', 'CON', '']) {
      await expectLater(
        settings.save(name: '改名', pluginId: id, checkBeforeWrite: allow),
        throwsFormatException,
      );
    }
    await expectLater(
      settings.save(name: '改名', version: ' ', checkBeforeWrite: allow),
      throwsFormatException,
    );
    await expectLater(
      settings.save(
        name: '改名',
        pluginId: 'ok',
        checkBeforeWrite: (_) => throw StateError('未保存'),
      ),
      throwsStateError,
    );
    expect(config.readAsStringSync(), source);
    expect(plugin.readAsStringSync(), v2);
    plugin.writeAsStringSync('$v2\n# external');
    await expectLater(
      settings.save(name: '改名', version: '2.0.0', checkBeforeWrite: allow),
      throwsFormatException,
    );
    expect(config.readAsStringSync(), source);
    expect(plugin.readAsStringSync(), '$v2\n# external');
  });

  test('只修改插件版本也会复核项目类型，不能写入已切换的项目', () async {
    config.writeAsStringSync('kind="plugin"');
    plugin.writeAsStringSync(v2);
    final settings = await load();
    config.writeAsStringSync('kind="mpy"');
    await expectLater(
      settings.save(version: '2.0.0', checkBeforeWrite: allow),
      throwsFormatException,
    );
    expect(config.readAsStringSync(), 'kind="mpy"');
    expect(plugin.readAsStringSync(), v2);
  });

  test('插件声明只读时也不写入项目名', () async {
    config.writeAsStringSync('kind="plugin"');
    plugin.writeAsStringSync(v2);
    final settings = await load();
    expect(Process.runSync('chmod', ['444', plugin.path]).exitCode, 0);
    try {
      await expectLater(
        settings.save(name: '改名', version: '2.0.0', checkBeforeWrite: allow),
        throwsFormatException,
      );
      expect(config.readAsStringSync(), 'kind="plugin"');
      expect(plugin.readAsStringSync(), v2);
      expect(root.listSync(), hasLength(2));
    } finally {
      Process.runSync('chmod', ['644', plugin.path]);
    }
  }, skip: Platform.isWindows);

  test('旧目录在设置期间迁移时停止保存', () async {
    plugin.writeAsStringSync(legacy);
    final settings = await load();
    config.writeAsStringSync('kind="plugin"');
    await expectLater(
      settings.save(pluginId: 'new', checkBeforeWrite: allow),
      throwsFormatException,
    );
    expect(plugin.readAsStringSync(), legacy);
  });

  test('被换为链接的文件不替换，也不改动另一份清单', () async {
    config.writeAsStringSync('kind="plugin"');
    plugin.writeAsStringSync(v2);
    final settings = await load();
    final other = File(p.join(root.path, 'other'))..writeAsStringSync(v2);
    plugin.deleteSync();
    Link(plugin.path).createSync(other.path);
    await expectLater(
      settings.save(name: '改名', version: '2.0.0', checkBeforeWrite: allow),
      throwsFormatException,
    );
    expect(config.readAsStringSync(), 'kind="plugin"');
    expect(other.readAsStringSync(), v2);
    expect(FileSystemEntity.isLinkSync(plugin.path), isTrue);
  }, skip: Platform.isWindows);

  test('MPy 支持表、点号键、内联表和缺省值，保留多行文本、同名键和行尾注释', () async {
    Directory(p.join(root.path, 'src')).createSync();
    const text = '''
kind="mpy"
notes = """
name="误匹配"
[device]
root="误匹配"
"""
''';
    for (final suffix in [
      '[device]\n  "root" = "." # 根\nentry = "main.py"',
      'device.root="." # 根\n',
      'device = { extra = ["a, b"], root = "." } # 根',
      '[device] # 根',
      '# 根',
    ]) {
      config.writeAsStringSync('$text$suffix');
      final settings = await load();
      await settings.save(
        name: '我的 "车"',
        deviceRoot: 'src',
        entry: 'app.py',
        checkBeforeWrite: allow,
      );
      final updated = config.readAsStringSync();
      expect(updated, contains(text));
      expect(updated, contains('# 根'));
      final project = (await load()).project;
      expect(project.name, '我的 "车"');
      expect(project.deviceFolder, 'src');
      expect(project.entry, 'app.py');
    }
  });

  test('设备根和入口沿用识别保护，拒绝无效映射且不丢失已有配置', () async {
    const source = 'kind="mpy"';
    config.writeAsStringSync(source);
    final settings = await load();
    for (final folder in ['..', 'missing', '/absolute', '.pyrite']) {
      await expectLater(
        settings.save(name: '改名', deviceRoot: folder, checkBeforeWrite: allow),
        throwsFormatException,
      );
    }
    await expectLater(
      settings.save(entry: '../escape.py', checkBeforeWrite: allow),
      throwsFormatException,
    );
    expect(config.readAsStringSync(), source);
  });

  test('Exploration 无名称时采用目录名，不改变类型或其他字段', () async {
    config.writeAsStringSync('kind="exp"\n[custom]\nname="隐藏"');
    final settings = await load();
    expect(settings.project.name, p.basename(root.path));
    await settings.save(name: '探索', checkBeforeWrite: allow);
    expect(TomlDocument.parse(config.readAsStringSync()).toMap(), {
      'kind': 'exp',
      'name': '探索',
      'custom': {'name': '隐藏'},
    });
  });
}
