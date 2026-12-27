import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pyrite_ide/core/services/persistence/plugin_persistence.dart';
import 'package:pyrite_ide/core/services/project/project_context.dart';
import 'package:pyrite_ide/core/services/project/project_creation.dart';

bool _cannotSimulateReadOnly() {
  if (Platform.isWindows) return true;
  return Process.runSync('id', ['-u']).stdout.toString().trim() == '0';
}

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('project_creation_test_');
  });

  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  String inside(String name) => p.join(temp.path, name);

  test('新建 MPy 项目默认在项目根创建设备源码并生成有效清单', () async {
    final root = inside('car');
    final plan = planProjectCreation(
      rootPath: root,
      kind: ProjectKind.mpy,
      name: 'car',
    );

    expect(Directory(root).existsSync(), isFalse);
    await applyProjectCreation(plan);

    final manifest = File(
      p.join(root, projectConfigFileName),
    ).readAsStringSync();
    expect(manifest, contains('root = "."'));
    expect(manifest, contains('entry = "main.py"'));
    expect(File(p.join(root, 'main.py')).existsSync(), isTrue);
    expect(Directory(p.join(root, 'lib')).existsSync(), isTrue);
    expect(
      File(p.join(root, '.gitignore')).readAsStringSync(),
      '/$projectPrivateDirName/\n',
    );

    final project = await ProjectContext.load(Directory(root));
    expect(project.error, isNull);
    expect(project.kind, ProjectKind.mpy);
    expect(project.name, 'car');
    expect(project.canSync, isTrue);
    expect(project.deviceRoot, p.normalize(root));
    expect(project.entry, 'main.py');
  });

  test('新建 MPy 可选择 src 作为设备根', () async {
    final root = inside('car-src');
    final plan = planProjectCreation(
      rootPath: root,
      kind: ProjectKind.mpy,
      name: 'car-src',
      deviceRoot: 'src',
    );
    expect(plan.blockers, isEmpty);

    await applyProjectCreation(plan);

    expect(
      File(p.join(root, 'project.toml')).readAsStringSync(),
      contains('root = "src"'),
    );
    expect(File(p.join(root, 'src', 'main.py')).existsSync(), isTrue);
    expect(Directory(p.join(root, 'src', 'lib')).existsSync(), isTrue);
    expect(File(p.join(root, 'main.py')).existsSync(), isFalse);

    final project = await ProjectContext.load(Directory(root));
    expect(project.error, isNull);
    expect(project.deviceRoot, p.join(root, 'src'));
    expect(project.canSync, isTrue);
    expect(project.canRunLocal(p.join(root, 'src', 'main.py')), isTrue);
    expect(project.canRunLocal(p.join(root, 'tools', 'build.py')), isFalse);
  });

  test('初始化已有目录不覆盖源码与清单，只幂等补充 .gitignore', () async {
    final root = inside('existing');
    Directory(root).createSync();
    File(p.join(root, 'main.py')).writeAsStringSync('# user code\n');
    File(p.join(root, '.gitignore')).writeAsStringSync('*.pyc');

    final plan = planProjectCreation(
      rootPath: root,
      kind: ProjectKind.mpy,
      name: 'existing',
    );
    await applyProjectCreation(plan);

    expect(File(p.join(root, 'main.py')).readAsStringSync(), '# user code\n');
    expect(
      File(p.join(root, '.gitignore')).readAsStringSync(),
      '*.pyc\n/$projectPrivateDirName/\n',
    );
    expect(File(p.join(root, 'project.toml')).existsSync(), isTrue);

    final again = planProjectCreation(
      rootPath: root,
      kind: ProjectKind.mpy,
      name: 'existing',
    );
    expect(again.blockers, isNotEmpty);
    expect(again.blockers.join('\n'), contains('project.toml'));
    expect(again.changes, isEmpty);
    await expectLater(
      applyProjectCreation(again),
      throwsA(isA<ProjectCreationException>()),
    );
    expect(
      File(p.join(root, 'project.toml')).readAsStringSync(),
      contains('kind = "mpy"'),
    );
  });

  test('.gitignore 幂等写入并保留原有换行与内容', () async {
    final root = inside('crlf');
    Directory(root).createSync();
    final gitignore = File(p.join(root, '.gitignore'));
    gitignore.writeAsStringSync('dist/\r\n*.pyc\r\n');

    Future<void> initialize() async {
      await applyProjectCreation(
        planProjectCreation(
          rootPath: root,
          kind: ProjectKind.mpy,
          name: 'crlf',
        ),
      );
      expect(
        gitignore.readAsStringSync(),
        'dist/\r\n*.pyc\r\n/$projectPrivateDirName/\r\n',
      );
    }

    await initialize();
    File(p.join(root, projectConfigFileName)).deleteSync();
    await initialize();
  });

  for (final (name, id) in [
    ('Hello "World"', 'com.example.hello-world'),
    ('小车插件', 'com.example.my-plugin'),
  ]) {
    test('新建 Plugin 模板保留名称 $name 并生成合法 ID', () async {
      final root = inside('plugin');
      final plan = planProjectCreation(
        rootPath: root,
        kind: ProjectKind.plugin,
        name: name,
      );
      await applyProjectCreation(plan);

      final parsed = PluginTomlParser.parse(
        File(p.join(root, 'plugin.toml')).readAsStringSync(),
      );
      expect(parsed.manifest, isNotNull);
      expect(parsed.id, id);
      expect(parsed.name, name);
      expect(parsed.type, 'ui');
      expect(File(p.join(root, '__main__.py')).existsSync(), isTrue);

      final project = await ProjectContext.load(Directory(root));
      expect(project.error, isNull);
      expect(project.name, name);
      expect(project.kind, ProjectKind.plugin);
      expect(project.canSync, isFalse);
      expect(project.legacyPlugin, isFalse);
    });
  }

  test('迁移旧插件目录只补充 project.toml 与忽略规则，保留 plugin.toml', () async {
    final root = inside('legacy-plugin');
    Directory(root).createSync();
    const legacy = '''
[general]
name = "Legacy"
id = "legacy-plugin"
version = "1.0.0"
type = "ui"
''';
    final pluginToml = File(p.join(root, 'plugin.toml'))
      ..writeAsStringSync(legacy);

    final before = await ProjectContext.load(Directory(root));
    expect(before.kind, ProjectKind.plugin);
    expect(before.legacyPlugin, isTrue);

    final plan = planProjectMigration(rootPath: root);
    expect(plan.migration, isTrue);
    expect(plan.kind, ProjectKind.plugin);
    expect(plan.name, 'Legacy');
    expect(plan.blockers, isEmpty);
    expect(plan.preserved, contains('plugin.toml'));

    await applyProjectCreation(plan);
    expect(pluginToml.readAsStringSync(), legacy);
    expect(
      File(p.join(root, 'project.toml')).readAsStringSync(),
      'kind = "plugin"\nname = "Legacy"\n',
    );
    expect(File(p.join(root, '__main__.py')).existsSync(), isFalse);
    expect(
      File(p.join(root, '.gitignore')).readAsStringSync(),
      '/$projectPrivateDirName/\n',
    );

    final after = await ProjectContext.load(Directory(root));
    expect(after.kind, ProjectKind.plugin);
    expect(after.name, 'Legacy');
    expect(after.legacyPlugin, isFalse);
    expect(after.error, isNull);
  });

  test('迁移默认项目名取 v2 顶层或旧 [general] 名称，否则回退目录名', () {
    final v2 = Directory(inside('v2-plugin'))..createSync();
    File(p.join(v2.path, 'plugin.toml')).writeAsStringSync('''
manifest_version = 2
id = "com.example.v2"
name = "V2 Name"
version = "2.1.0"
type = "ui"
protocol_version = 1
activation_events = []
permissions = []
platforms = ["linux"]
''');
    final v2Plan = planProjectMigration(rootPath: v2.path);
    expect(v2Plan.blockers, isEmpty);
    expect(v2Plan.name, 'V2 Name');

    final generalOnly = Directory(inside('general-only'))..createSync();
    File(
      p.join(generalOnly.path, 'plugin.toml'),
    ).writeAsStringSync('[general]\nname = "General Name"\n');
    expect(
      planProjectMigration(rootPath: generalOnly.path).name,
      'General Name',
    );

    final topLevel = Directory(inside('top-level'))..createSync();
    File(
      p.join(topLevel.path, 'plugin.toml'),
    ).writeAsStringSync('name = "Top Name"\n');
    expect(planProjectMigration(rootPath: topLevel.path).name, 'Top Name');

    final unnamed = Directory(inside('unnamed-dir'))..createSync();
    File(
      p.join(unnamed.path, 'plugin.toml'),
    ).writeAsStringSync('version = "1.0.0"\n');
    final unnamedPlan = planProjectMigration(rootPath: unnamed.path);
    expect(unnamedPlan.blockers, isEmpty);
    expect(unnamedPlan.name, 'unnamed-dir');
  });

  test('迁移可按传入名称写入并校验名称', () async {
    final root = Directory(inside('custom-name'))..createSync();
    File(
      p.join(root.path, 'plugin.toml'),
    ).writeAsStringSync('[general]\nname = "Old"\n');

    final custom = planProjectMigration(rootPath: root.path, name: '新名称');
    expect(custom.blockers, isEmpty);
    expect(custom.name, '新名称');
    await applyProjectCreation(custom);
    expect(
      File(p.join(root.path, 'project.toml')).readAsStringSync(),
      'kind = "plugin"\nname = "新名称"\n',
    );

    final another = Directory(inside('bad-name-target'))..createSync();
    File(
      p.join(another.path, 'plugin.toml'),
    ).writeAsStringSync('[general]\nname = "Old"\n');
    for (final bad in ['', '   ', 'a/b', r'a\b', '..', '.']) {
      final plan = planProjectMigration(rootPath: another.path, name: bad);
      expect(plan.canApply, isFalse, reason: bad);
      expect(plan.blockers, isNotEmpty, reason: bad);
    }
  });

  for (final (description, initial, expected) in [
    ('补充缺失的规则', '*.pyc', '*.pyc\n/$projectPrivateDirName/\n'),
    ('保留已有的根规则', '/$projectPrivateDirName/\n', '/$projectPrivateDirName/\n'),
    ('识别无前导斜杠的规则', '$projectPrivateDirName/\n', '$projectPrivateDirName/\n'),
  ]) {
    test('迁移时 .gitignore $description', () async {
      File(
        inside('plugin.toml'),
      ).writeAsStringSync('[general]\nname = "Legacy"\n');
      final gitignore = File(inside('.gitignore'))..writeAsStringSync(initial);
      await applyProjectCreation(planProjectMigration(rootPath: temp.path));
      expect(gitignore.readAsStringSync(), expected);
      expect(File(inside(projectConfigFileName)).existsSync(), isTrue);
    });
  }

  test('迁移遇到同名清单、缺失或格式错误 plugin.toml 时阻止', () async {
    final conflicted = Directory(inside('conflict'))..createSync();
    File(
      p.join(conflicted.path, 'plugin.toml'),
    ).writeAsStringSync('[general]\nname = "Old"\n');
    final existingManifest = File(p.join(conflicted.path, 'project.toml'))
      ..writeAsStringSync('kind = "mpy"\n');
    final conflictPlan = planProjectMigration(rootPath: conflicted.path);
    expect(conflictPlan.canApply, isFalse);
    expect(conflictPlan.blockers.join('\n'), contains('project.toml'));
    expect(conflictPlan.changes, isEmpty);
    await expectLater(
      applyProjectCreation(conflictPlan),
      throwsA(isA<ProjectCreationException>()),
    );
    expect(existingManifest.readAsStringSync(), 'kind = "mpy"\n');

    final noPlugin = Directory(inside('no-plugin'))..createSync();
    final missingPlan = planProjectMigration(rootPath: noPlugin.path);
    expect(missingPlan.canApply, isFalse);
    expect(missingPlan.blockers.join('\n'), contains('plugin.toml'));
    await expectLater(
      applyProjectCreation(missingPlan),
      throwsA(isA<ProjectCreationException>()),
    );
    expect(noPlugin.listSync(), isEmpty);

    final invalid = Directory(inside('invalid'))..createSync();
    final invalidToml = File(p.join(invalid.path, 'plugin.toml'))
      ..writeAsStringSync('[general\nname = "broken"');
    final invalidPlan = planProjectMigration(rootPath: invalid.path);
    expect(invalidPlan.canApply, isFalse);
    expect(invalidPlan.blockers.join('\n'), contains('plugin.toml'));
    await expectLater(
      applyProjectCreation(invalidPlan),
      throwsA(isA<ProjectCreationException>()),
    );
    expect(invalidToml.readAsStringSync(), '[general\nname = "broken"');
    expect(
      Directory(invalid.path).listSync().map((entry) => p.basename(entry.path)),
      ['plugin.toml'],
    );

    final directoryPlugin = Directory(inside('directory-plugin'))..createSync();
    Directory(p.join(directoryPlugin.path, 'plugin.toml')).createSync();
    final directoryPlan = planProjectMigration(rootPath: directoryPlugin.path);
    expect(directoryPlan.canApply, isFalse);
    expect(directoryPlan.blockers.join('\n'), contains('plugin.toml'));

    final badRoot = planProjectMigration(rootPath: inside('missing-root'));
    expect(badRoot.canApply, isFalse);
    final relativeRoot = planProjectMigration(rootPath: 'relative/root');
    expect(relativeRoot.canApply, isFalse);
  });

  test('迁移确认前出现同名 project.toml 时拒绝且不覆盖', () async {
    final root = Directory(inside('migrate-race'))..createSync();
    File(
      p.join(root.path, 'plugin.toml'),
    ).writeAsStringSync('[general]\nname = "Legacy"\n');
    final plan = planProjectMigration(rootPath: root.path);
    expect(plan.canApply, isTrue);

    final appeared = File(p.join(root.path, 'project.toml'))
      ..writeAsStringSync('kind = "exp"\n');
    await expectLater(
      applyProjectCreation(plan),
      throwsA(isA<ProjectCreationException>()),
    );
    expect(appeared.readAsStringSync(), 'kind = "exp"\n');
    expect(File(p.join(root.path, '.gitignore')).existsSync(), isFalse);
  });

  test('迁移确认前新出现 .gitignore 时不会覆盖原文件', () async {
    final root = Directory(inside('migrate-gitignore-race'))..createSync();
    File(
      p.join(root.path, 'plugin.toml'),
    ).writeAsStringSync('[general]\nname = "Legacy"\n');
    final plan = planProjectMigration(rootPath: root.path);
    expect(plan.canApply, isTrue);

    final appeared = File(p.join(root.path, '.gitignore'))
      ..writeAsStringSync('custom\n');
    await expectLater(
      applyProjectCreation(plan),
      throwsA(isA<ProjectCreationException>()),
    );
    expect(appeared.readAsStringSync(), 'custom\n');
    expect(File(p.join(root.path, 'project.toml')).existsSync(), isFalse);
  });

  test('迁移确认前 plugin.toml 被替换时拒绝且保留新声明', () async {
    final root = Directory(inside('migrate-replace-plugin'))..createSync();
    final pluginToml = File(p.join(root.path, 'plugin.toml'))
      ..writeAsStringSync('[general]\nname = "Old Name"\n');
    final plan = planProjectMigration(rootPath: root.path);
    expect(plan.canApply, isTrue);

    const replaced = '[general]\nname = "New Name"\nid = "new-id"\n';
    pluginToml.writeAsStringSync(replaced);
    await expectLater(
      applyProjectCreation(plan),
      throwsA(
        isA<ProjectCreationException>().having(
          (error) => error.message,
          'message',
          contains('plugin.toml'),
        ),
      ),
    );
    expect(pluginToml.readAsStringSync(), replaced);
    expect(File(p.join(root.path, 'project.toml')).existsSync(), isFalse);
    expect(File(p.join(root.path, '.gitignore')).existsSync(), isFalse);
  });

  test('迁移确认前删除 plugin.toml 或工作区时拒绝且不写入', () async {
    final root = Directory(inside('migrate-delete-plugin'))..createSync();
    final pluginToml = File(p.join(root.path, 'plugin.toml'))
      ..writeAsStringSync('[general]\nname = "Legacy"\n');
    final plan = planProjectMigration(rootPath: root.path);
    pluginToml.deleteSync();
    await expectLater(
      applyProjectCreation(plan),
      throwsA(isA<ProjectCreationException>()),
    );
    expect(File(p.join(root.path, 'project.toml')).existsSync(), isFalse);
    expect(File(p.join(root.path, '.gitignore')).existsSync(), isFalse);

    final vanished = Directory(inside('migrate-vanished'))..createSync();
    File(
      p.join(vanished.path, 'plugin.toml'),
    ).writeAsStringSync('[general]\nname = "Vanished"\n');
    final vanishedPlan = planProjectMigration(rootPath: vanished.path);
    vanished.deleteSync(recursive: true);
    await expectLater(
      applyProjectCreation(vanishedPlan),
      throwsA(isA<ProjectCreationException>()),
    );
    expect(vanished.existsSync(), isFalse);
  });

  test('迁移确认前已有 .gitignore 被删除时拒绝未经确认的重建', () async {
    final root = Directory(inside('migrate-delete-gitignore'))..createSync();
    File(
      p.join(root.path, 'plugin.toml'),
    ).writeAsStringSync('[general]\nname = "Legacy"\n');
    final gitignore = File(p.join(root.path, '.gitignore'))
      ..writeAsStringSync('/$projectPrivateDirName/\n');
    final plan = planProjectMigration(rootPath: root.path);
    expect(plan.canApply, isTrue);

    gitignore.deleteSync();
    await expectLater(
      applyProjectCreation(plan),
      throwsA(isA<ProjectCreationException>()),
    );
    expect(gitignore.existsSync(), isFalse);
    expect(File(p.join(root.path, 'project.toml')).existsSync(), isFalse);
  });

  test('迁移目录不可写时失败且不留下半成品', () async {
    if (_cannotSimulateReadOnly()) {
      markTestSkipped('无法通过 chmod 模拟只读目录');
      return;
    }
    final root = Directory(inside('migrate-readonly'))..createSync();
    final pluginToml = File(p.join(root.path, 'plugin.toml'))
      ..writeAsStringSync('[general]\nname = "Legacy"\n');
    final plan = planProjectMigration(rootPath: root.path);
    final chmod = Process.runSync('chmod', ['555', root.path]);
    expect(chmod.exitCode, 0);
    try {
      await expectLater(
        applyProjectCreation(plan),
        throwsA(isA<ProjectCreationException>()),
      );
      expect(root.listSync().map((entry) => p.basename(entry.path)), [
        'plugin.toml',
      ]);
    } finally {
      Process.runSync('chmod', ['755', root.path]);
    }
    expect(pluginToml.readAsStringSync(), '[general]\nname = "Legacy"\n');
  });

  test('迁移追加 .gitignore 失败时回滚已创建的 project.toml', () async {
    if (_cannotSimulateReadOnly()) {
      markTestSkipped('无法通过 chmod 模拟只读文件');
      return;
    }
    final root = Directory(inside('migrate-readonly-gitignore'))..createSync();
    File(
      p.join(root.path, 'plugin.toml'),
    ).writeAsStringSync('[general]\nname = "Legacy"\n');
    final gitignore = File(p.join(root.path, '.gitignore'))
      ..writeAsStringSync('*.pyc\n');
    final plan = planProjectMigration(rootPath: root.path);
    final chmod = Process.runSync('chmod', ['444', gitignore.path]);
    expect(chmod.exitCode, 0);
    try {
      await expectLater(
        applyProjectCreation(plan),
        throwsA(isA<ProjectCreationException>()),
      );
      expect(File(p.join(root.path, 'project.toml')).existsSync(), isFalse);
      expect(gitignore.readAsStringSync(), '*.pyc\n');
    } finally {
      Process.runSync('chmod', ['644', gitignore.path]);
    }
  });

  test('新建 Plugin 确认前出现 plugin.toml 时保留已有声明', () async {
    final root = inside('plugin-appeared');
    final plan = planProjectCreation(
      rootPath: root,
      kind: ProjectKind.plugin,
      name: 'demo',
    );
    expect(plan.canApply, isTrue);
    Directory(root).createSync();
    final appeared = File(p.join(root, 'plugin.toml'))
      ..writeAsStringSync('custom = "keep"\n');

    await applyProjectCreation(plan);
    expect(appeared.readAsStringSync(), 'custom = "keep"\n');
    expect(File(p.join(root, 'project.toml')).existsSync(), isTrue);
    expect(File(p.join(root, '__main__.py')).existsSync(), isTrue);
    expect(
      File(p.join(root, '.gitignore')).readAsStringSync(),
      '/$projectPrivateDirName/\n',
    );
  });

  test('新建时同名目录已有插件清单，不能按设备项目初始化', () {
    File(p.join(temp.path, 'plugin.toml')).writeAsStringSync('# plugin');
    final plan = planProjectCreation(
      rootPath: temp.path,
      kind: ProjectKind.mpy,
      name: 'demo',
    );
    expect(plan.canApply, isFalse);
    expect(plan.changes, isEmpty);
  });

  test('后置反向规则不得抵消项目本地数据目录保护', () {
    final previous = '/$projectPrivateDirName/\n!/$projectPrivateDirName/\n';
    final updated = appendProjectPrivateIgnoreRule(previous);
    expect(updated, '$previous/$projectPrivateDirName/\n');
    expect(appendProjectPrivateIgnoreRule(updated), updated);
  });

  test('新建普通文件夹只创建目录，不写清单与忽略规则', () async {
    final root = inside('plain');
    final plan = planProjectCreation(
      rootPath: root,
      kind: ProjectKind.plain,
      name: 'plain',
    );
    await applyProjectCreation(plan);
    expect(Directory(root).listSync(), isEmpty);

    final existing = File(p.join(root, 'keep.txt'))..writeAsStringSync('keep');
    final again = planProjectCreation(
      rootPath: root,
      kind: ProjectKind.plain,
      name: 'plain',
    );
    await applyProjectCreation(again);
    expect(Directory(root).listSync().single.path, existing.path);
    expect(existing.readAsStringSync(), 'keep');
  });

  test('Exp 项目只创建仅含 kind=exp 的最小 project.toml', () async {
    final root = inside('exp');
    final plan = planProjectCreation(
      rootPath: root,
      kind: ProjectKind.exp,
      name: 'exp',
    );
    await applyProjectCreation(plan);
    final manifest = Directory(root).listSync().single;
    expect(p.basename(manifest.path), projectConfigFileName);
    expect(File(manifest.path).readAsStringSync(), 'kind = "exp"\n');

    final project = await ProjectContext.load(Directory(root));
    expect(project.error, isNull);
    expect(project.kind, ProjectKind.exp);
    expect(project.name, 'exp');
    expect(project.canSync, isFalse);
  });

  test('无效名称、越界设备根与冲突路径被拦截', () async {
    for (final name in ['', '   ', 'a/b', r'a\b', '..', '.']) {
      final plan = planProjectCreation(
        rootPath: inside('bad-name'),
        kind: ProjectKind.mpy,
        name: name,
      );
      expect(plan.canApply, isFalse, reason: name);
      expect(plan.blockers, isNotEmpty, reason: name);
    }

    final badRoot = planProjectCreation(
      rootPath: inside('bad-root'),
      kind: ProjectKind.mpy,
      name: 'bad-root',
      deviceRoot: 'src/../escape',
    );
    expect(badRoot.canApply, isFalse);
    expect(badRoot.blockers.join('\n'), contains('设备源码根'));
    expect(Directory(inside('bad-root')).existsSync(), isFalse);

    final missingParent = planProjectCreation(
      rootPath: p.join(inside('missing'), 'child'),
      kind: ProjectKind.mpy,
      name: 'child',
    );
    expect(missingParent.canApply, isFalse);
    expect(Directory(inside('missing')).existsSync(), isFalse);

    final fileAsRoot = File(inside('occupied'))..writeAsStringSync('x');
    final blocked = planProjectCreation(
      rootPath: fileAsRoot.path,
      kind: ProjectKind.plain,
      name: 'occupied',
    );
    expect(blocked.canApply, isFalse);
    expect(fileAsRoot.readAsStringSync(), 'x');
  });

  test('目录在规划后发生变化时应用会重新校验且不覆盖新文件', () async {
    final root = inside('race');
    Directory(root).createSync();
    final plan = planProjectCreation(
      rootPath: root,
      kind: ProjectKind.mpy,
      name: 'race',
    );
    expect(plan.canApply, isTrue);
    File(p.join(root, 'project.toml')).writeAsStringSync('kind = "plugin"');

    await expectLater(
      applyProjectCreation(plan),
      throwsA(isA<ProjectCreationException>()),
    );
    expect(
      File(p.join(root, 'project.toml')).readAsStringSync(),
      'kind = "plugin"',
    );
    expect(File(p.join(root, 'main.py')).existsSync(), isFalse);
  });

  test('应用到工作的 .gitignore 只追加规则，保留原有与后来写入的内容', () async {
    final root = inside('append-only');
    Directory(root).createSync();
    final gitignore = File(p.join(root, '.gitignore'))
      ..writeAsStringSync('*.pyc\n');
    final plan = planProjectCreation(
      rootPath: root,
      kind: ProjectKind.mpy,
      name: 'append-only',
    );
    expect(plan.canApply, isTrue);

    gitignore.writeAsStringSync('*.pyc\n# added after preview\n');
    await applyProjectCreation(plan);
    expect(
      gitignore.readAsStringSync(),
      '*.pyc\n# added after preview\n/$projectPrivateDirName/\n',
    );
  });

  test('确认前已有文件被删除时拒绝未经确认的重建', () async {
    final root = inside('removed');
    Directory(root).createSync();
    final mainPy = File(p.join(root, 'main.py'))..writeAsStringSync('# user\n');
    final plan = planProjectCreation(
      rootPath: root,
      kind: ProjectKind.mpy,
      name: 'removed',
    );
    expect(plan.preserved, contains('main.py'));

    mainPy.deleteSync();
    await expectLater(
      applyProjectCreation(plan),
      throwsA(isA<ProjectCreationException>()),
    );
    expect(mainPy.existsSync(), isFalse);
    expect(File(p.join(root, 'project.toml')).existsSync(), isFalse);
    expect(Directory(p.join(root, 'lib')).existsSync(), isFalse);
    expect(File(p.join(root, '.gitignore')).existsSync(), isFalse);
  });

  test('确认前已有 .gitignore 被删除时不重建也不写成新内容', () async {
    final root = inside('removed-gitignore');
    Directory(root).createSync();
    final gitignore = File(p.join(root, '.gitignore'))
      ..writeAsStringSync('*.pyc\n');
    final plan = planProjectCreation(
      rootPath: root,
      kind: ProjectKind.mpy,
      name: 'removed-gitignore',
    );
    expect(plan.canApply, isTrue);

    gitignore.deleteSync();
    await expectLater(
      applyProjectCreation(plan),
      throwsA(isA<ProjectCreationException>()),
    );
    expect(gitignore.existsSync(), isFalse);
    expect(File(p.join(root, 'project.toml')).existsSync(), isFalse);
  });

  test('目标是符号链接时拒绝初始化且不写出工作区', () async {
    final real = Directory(inside('real'))..createSync();
    final linkPath = inside('linked');
    await Link(linkPath).create(real.path);

    for (final kind in [
      ProjectKind.plain,
      ProjectKind.mpy,
      ProjectKind.plugin,
      ProjectKind.exp,
    ]) {
      final plan = planProjectCreation(
        rootPath: linkPath,
        kind: kind,
        name: 'linked',
      );
      expect(plan.canApply, isFalse, reason: kind.name);
      expect(plan.blockers.join('\n'), contains('符号链接'));
      await expectLater(
        applyProjectCreation(plan),
        throwsA(isA<ProjectCreationException>()),
      );
    }
    expect(real.listSync(), isEmpty);
  }, skip: Platform.isWindows);

  test('设备源目录是符号链接时拒绝写入且不触碰链接目标', () async {
    final root = Directory(inside('linked-src'))..createSync();
    final outside = Directory(inside('outside-src'))..createSync();
    await Link(p.join(root.path, 'src')).create(outside.path);

    final plan = planProjectCreation(
      rootPath: root.path,
      kind: ProjectKind.mpy,
      name: 'linked-src',
      deviceRoot: 'src',
    );
    expect(plan.canApply, isFalse);
    expect(plan.blockers.join('\n'), contains('符号链接'));
    await expectLater(
      applyProjectCreation(plan),
      throwsA(isA<ProjectCreationException>()),
    );
    expect(outside.listSync(), isEmpty);
    expect(File(p.join(root.path, 'project.toml')).existsSync(), isFalse);
  }, skip: Platform.isWindows);

  test('迁移插件声明是符号链接时拒绝写入且不触碰链接目标', () async {
    final root = Directory(inside('linked-plugin'))..createSync();
    final outside = Directory(inside('outside-plugin'))..createSync();
    final target = File(p.join(outside.path, 'plugin.toml'))
      ..writeAsStringSync('[general]\nname = "Linked"\n');
    await Link(p.join(root.path, 'plugin.toml')).create(target.path);

    final plan = planProjectMigration(rootPath: root.path);
    expect(plan.canApply, isFalse);
    expect(plan.blockers.join('\n'), contains('符号链接'));
    await expectLater(
      applyProjectCreation(plan),
      throwsA(isA<ProjectCreationException>()),
    );
    expect(outside.listSync().map((entry) => p.basename(entry.path)), [
      'plugin.toml',
    ]);
    expect(target.readAsStringSync(), '[general]\nname = "Linked"\n');
    expect(File(p.join(root.path, 'project.toml')).existsSync(), isFalse);
  }, skip: Platform.isWindows);

  test('确认前已有工作区目录被删除时不会未经确认重建', () async {
    final root = Directory(inside('vanished'))..createSync();
    final plan = planProjectCreation(
      rootPath: root.path,
      kind: ProjectKind.mpy,
      name: 'vanished',
    );
    expect(plan.canApply, isTrue);

    root.deleteSync();
    await expectLater(
      applyProjectCreation(plan),
      throwsA(isA<ProjectCreationException>()),
    );
    expect(root.existsSync(), isFalse);
  });
}
