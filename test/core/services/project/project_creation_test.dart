import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pyrite_ide/core/services/persistence/plugin_persistence.dart';
import 'package:pyrite_ide/core/services/project/project_context.dart';
import 'package:pyrite_ide/core/services/project/project_creation.dart';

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

    expect(plan.blockers, isEmpty);
    expect(plan.canApply, isTrue);
    expect(
      plan.changes
          .where((change) => change.kind != ProjectChangeKind.createDirectory)
          .map((change) => change.relativePath),
      ['project.toml', 'main.py', '.gitignore'],
    );
    expect(
      plan.changes
          .where((change) => change.kind == ProjectChangeKind.createDirectory)
          .map((change) => change.relativePath),
      containsAll(['.', 'lib']),
    );
    expect(Directory(root).existsSync(), isFalse);

    await applyProjectCreation(plan);

    expect(
      File(p.join(root, 'project.toml')).readAsStringSync(),
      contains('kind = "mpy"'),
    );
    expect(
      File(p.join(root, 'project.toml')).readAsStringSync(),
      contains('root = "."'),
    );
    expect(
      File(p.join(root, 'project.toml')).readAsStringSync(),
      contains('entry = "main.py"'),
    );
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
    expect(plan.blockers, isEmpty);
    expect(plan.preserved, contains('main.py'));
    expect(
      plan.changes.any((change) => change.relativePath == 'main.py'),
      isFalse,
    );
    final gitignoreChange = plan.changes.singleWhere(
      (change) => change.relativePath == '.gitignore',
    );
    expect(gitignoreChange.kind, ProjectChangeKind.appendFile);
    expect(gitignoreChange.content, '*.pyc\n/$projectPrivateDirName/\n');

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

    final first = planProjectCreation(
      rootPath: root,
      kind: ProjectKind.mpy,
      name: 'crlf',
    );
    final change = first.changes.singleWhere(
      (entry) => entry.relativePath == '.gitignore',
    );
    expect(change.kind, ProjectChangeKind.appendFile);
    expect(change.content, 'dist/\r\n*.pyc\r\n/$projectPrivateDirName/\r\n');

    await applyProjectCreation(first);
    expect(
      gitignore.readAsStringSync(),
      'dist/\r\n*.pyc\r\n/$projectPrivateDirName/\r\n',
    );

    File(p.join(root, 'project.toml')).deleteSync();
    final second = planProjectCreation(
      rootPath: root,
      kind: ProjectKind.mpy,
      name: 'crlf',
    );
    expect(second.blockers, isEmpty);
    expect(second.preserved, containsAll(['main.py', 'lib']));
    expect(
      second.changes.where((entry) => entry.relativePath == '.gitignore'),
      isEmpty,
    );
    await applyProjectCreation(second);
    expect(
      gitignore.readAsStringSync(),
      'dist/\r\n*.pyc\r\n/$projectPrivateDirName/\r\n',
    );

    expect(
      gitIgnoreHasProjectPrivateRule('/$projectPrivateDirName/\n'),
      isTrue,
    );
    expect(gitIgnoreHasProjectPrivateRule('$projectPrivateDirName/\n'), isTrue);
    expect(gitIgnoreHasProjectPrivateRule('*.pyc\n'), isFalse);
    expect(
      appendProjectPrivateIgnoreRule('*.pyc'),
      '*.pyc\n/$projectPrivateDirName/\n',
    );
    expect(appendProjectPrivateIgnoreRule(''), '/$projectPrivateDirName/\n');
    expect(
      appendProjectPrivateIgnoreRule('/$projectPrivateDirName/\n'),
      '/$projectPrivateDirName/\n',
    );
  });

  test('新建 Plugin 项目模板通过插件解析器校验', () async {
    final root = inside('hello-plugin');
    final plan = planProjectCreation(
      rootPath: root,
      kind: ProjectKind.plugin,
      name: 'Hello World',
    );
    expect(plan.blockers, isEmpty);

    await applyProjectCreation(plan);

    final toml = File(p.join(root, 'plugin.toml')).readAsStringSync();
    final parsed = PluginTomlParser.parse(toml);
    expect(parsed.manifest, isNotNull);
    expect(parsed.id, 'com.example.hello-world');
    expect(parsed.name, 'Hello World');
    expect(parsed.type, 'ui');
    expect(File(p.join(root, '__main__.py')).existsSync(), isTrue);
    expect(
      File(p.join(root, 'project.toml')).readAsStringSync(),
      contains('kind = "plugin"'),
    );

    final project = await ProjectContext.load(Directory(root));
    expect(project.error, isNull);
    expect(project.kind, ProjectKind.plugin);
    expect(project.canSync, isFalse);
    expect(project.legacyPlugin, isFalse);
  });

  test('Plugin 模板对非 ASCII 名称也能生成合法 ID', () async {
    final root = inside('chinese-plugin');
    final plan = planProjectCreation(
      rootPath: root,
      kind: ProjectKind.plugin,
      name: '小车插件',
    );
    expect(plan.blockers, isEmpty);
    await applyProjectCreation(plan);

    final parsed = PluginTomlParser.parse(
      File(p.join(root, 'plugin.toml')).readAsStringSync(),
    );
    expect(parsed.id, 'com.example.my-plugin');
    expect(parsed.name, '小车插件');
    expect(parsed.manifest, isNotNull);
  });

  test('初始化旧插件目录保留已有 plugin.toml 并补充项目清单', () async {
    final root = inside('legacy-plugin');
    Directory(root).createSync();
    const legacy = '''
[general]
name = "Legacy"
id = "legacy-plugin"
version = "1.0.0"
type = "ui"
''';
    File(p.join(root, 'plugin.toml')).writeAsStringSync(legacy);

    final before = await ProjectContext.load(Directory(root));
    expect(before.kind, ProjectKind.plugin);
    expect(before.legacyPlugin, isTrue);

    final plan = planProjectCreation(
      rootPath: root,
      kind: ProjectKind.plugin,
      name: 'legacy-plugin',
    );
    expect(plan.blockers, isEmpty);
    expect(plan.preserved, contains('plugin.toml'));
    expect(
      plan.changes.any((change) => change.relativePath == 'plugin.toml'),
      isFalse,
    );

    await applyProjectCreation(plan);
    expect(File(p.join(root, 'plugin.toml')).readAsStringSync(), legacy);
    expect(File(p.join(root, 'project.toml')).existsSync(), isTrue);
    expect(File(p.join(root, '__main__.py')).existsSync(), isTrue);

    final after = await ProjectContext.load(Directory(root));
    expect(after.kind, ProjectKind.plugin);
    expect(after.legacyPlugin, isFalse);
    expect(after.error, isNull);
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
    expect(plan.blockers, isEmpty);
    expect(plan.changes.map((entry) => entry.relativePath), ['.']);
    expect(plan.changes.single.kind, ProjectChangeKind.createDirectory);
    await applyProjectCreation(plan);

    expect(Directory(root).existsSync(), isTrue);
    expect(Directory(root).listSync(), isEmpty);
    expect(File(p.join(root, 'project.toml')).existsSync(), isFalse);
    expect(File(p.join(root, 'plugin.toml')).existsSync(), isFalse);
    expect(File(p.join(root, '.gitignore')).existsSync(), isFalse);
    final project = await ProjectContext.load(Directory(root));
    expect(project.kind, ProjectKind.plain);
    expect(project.error, isNull);

    final existing = inside('plain-existing');
    Directory(existing).createSync();
    final existingPlan = planProjectCreation(
      rootPath: existing,
      kind: ProjectKind.plain,
      name: 'plain-existing',
    );
    expect(existingPlan.blockers, isEmpty);
    expect(existingPlan.changes, isEmpty);
    await applyProjectCreation(existingPlan);
    expect(Directory(existing).listSync(), isEmpty);
  });

  test('Exp 项目、无效名称与越界设备根被拦截', () async {
    final expRoot = inside('exp');
    final expPlan = planProjectCreation(
      rootPath: expRoot,
      kind: ProjectKind.exp,
      name: 'exp',
    );
    expect(expPlan.canApply, isFalse);
    expect(expPlan.blockers.join('\n'), contains('Exp'));
    await expectLater(
      applyProjectCreation(expPlan),
      throwsA(isA<ProjectCreationException>()),
    );
    expect(Directory(expRoot).existsSync(), isFalse);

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

  test('目录在预览后发生变化时应用会重新校验且不覆盖新文件', () async {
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
    expect(
      plan.changes
          .singleWhere((entry) => entry.relativePath == '.gitignore')
          .kind,
      ProjectChangeKind.appendFile,
    );

    gitignore.writeAsStringSync('*.pyc\n# added after preview\n');
    await applyProjectCreation(plan);
    expect(
      gitignore.readAsStringSync(),
      '*.pyc\n# added after preview\n/$projectPrivateDirName/\n',
    );
  });

  test('预览后已有文件被删除时拒绝未经确认的重建', () async {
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

  test('预览后已有 .gitignore 被删除时不重建也不写成新内容', () async {
    final root = inside('removed-gitignore');
    Directory(root).createSync();
    final gitignore = File(p.join(root, '.gitignore'))
      ..writeAsStringSync('*.pyc\n');
    final plan = planProjectCreation(
      rootPath: root,
      kind: ProjectKind.mpy,
      name: 'removed-gitignore',
    );
    expect(
      plan.changes
          .singleWhere((entry) => entry.relativePath == '.gitignore')
          .kind,
      ProjectChangeKind.appendFile,
    );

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

  test('预览后已有工作区目录被删除时不会未经确认重建', () async {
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
