import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pyrite_ide/core/i18n/i18n_key.dart';
import 'package:pyrite_ide/core/models/editor.dart';
import 'package:pyrite_ide/core/services/editor/tabbed_view_controller_provider.dart';
import 'package:pyrite_ide/core/services/persistence/plugin_persistence.dart';
import 'package:pyrite_ide/core/services/project/project_context.dart';
import 'package:pyrite_ide/core/services/project/project_creation.dart';
import 'package:pyrite_ide/features/project/project_creation_dialog.dart';
import 'package:tabbed_view/tabbed_view.dart' hide TabbedView;

String _tr(I18nKey key, [Map<String, String> values = const {}]) {
  var text = key.fallback;
  for (final entry in values.entries) {
    text = text.replaceAll('{${entry.key}}', entry.value);
  }
  return text;
}

bool _cannotSimulateReadOnly() {
  if (Platform.isWindows) return true;
  return Process.runSync('id', ['-u']).stdout.toString().trim() == '0';
}

class _DialogResult {
  ProjectCreationPlan? value;
  bool closed = false;
}

Future<_DialogResult> _openDialog(
  WidgetTester tester, {
  required ProjectCreationDialog dialog,
  ProviderContainer? container,
}) async {
  final owned = container == null;
  final scope = container ?? ProviderContainer();
  if (owned) {
    addTearDown(scope.dispose);
  }
  final result = _DialogResult();
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () async {
                  result.value = await showDialog<ProjectCreationPlan>(
                    context: context,
                    barrierDismissible: false,
                    builder: (_) => dialog,
                  );
                  result.closed = true;
                },
                child: const Text('open dialog'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open dialog'));
  await tester.pumpAndSettle();
  expect(find.byKey(const Key('project-creation-dialog')), findsOneWidget);
  return result;
}

String _legacyPluginToml({
  String name = 'Legacy',
  String id = 'legacy-plugin-id',
  String version = '1.2.3',
}) =>
    '''
[general]
name = "$name"
id = "$id"
version = "$version"
type = "ui"
''';

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('project_dialog_test_');
  });

  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  testWidgets('新建项目对话框不展示预览并在确认后写入', (tester) async {
    final result = await _openDialog(
      tester,
      dialog: ProjectCreationDialog(
        initialize: false,
        initialParentPath: temp.path,
      ),
    );

    expect(find.text(_tr(I18nKey.fileWorkspaceNew)), findsOneWidget);
    expect(find.text(_tr(I18nKey.projectNameLabel)), findsOneWidget);
    expect(find.text(_tr(I18nKey.projectLocationLabel)), findsOneWidget);
    expect(find.text(_tr(I18nKey.fileWorkspacePlain)), findsOneWidget);
    expect(find.text(_tr(I18nKey.projectKindMpy)), findsOneWidget);
    expect(find.text(_tr(I18nKey.projectKindPlugin)), findsOneWidget);
    expect(find.text(_tr(I18nKey.fileWorkspaceExp)), findsOneWidget);
    expect(find.byKey(const Key('project-preview')), findsNothing);
    expect(find.textContaining('预览'), findsNothing);

    await tester.enterText(find.byKey(const Key('project-name-field')), 'car');
    await tester.pumpAndSettle();

    expect(find.textContaining('project.toml'), findsNothing);
    expect(find.textContaining('main.py'), findsNothing);
    expect(find.textContaining('.gitignore'), findsNothing);

    await tester.tap(find.byKey(const Key('project-device-root-src')));
    await tester.pumpAndSettle();
    expect(
      find.text(_tr(I18nKey.projectDeviceRootHint, {'path': 'src/'})),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('project-device-root-.')));
    await tester.pumpAndSettle();
    expect(
      find.text(_tr(I18nKey.projectDeviceRootHint, {'path': '.'})),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('project-confirm-button')));
    await tester.pumpAndSettle();

    expect(result.closed, isTrue);
    expect(result.value, isNotNull);
    final root = p.join(temp.path, 'car');
    expect(result.value!.rootPath, p.normalize(root));
    expect(File(p.join(root, 'project.toml')).existsSync(), isTrue);
    expect(File(p.join(root, 'main.py')).existsSync(), isTrue);
    expect(Directory(p.join(root, 'lib')).existsSync(), isTrue);
    expect(
      File(p.join(root, '.gitignore')).readAsStringSync(),
      '/$projectPrivateDirName/\n',
    );
  });

  testWidgets('切换到 Plugin 类型会在确认后生成经解析器校验的模板', (tester) async {
    final result = await _openDialog(
      tester,
      dialog: ProjectCreationDialog(
        initialize: false,
        initialParentPath: temp.path,
      ),
    );

    await tester.enterText(
      find.byKey(const Key('project-name-field')),
      'hello-plugin',
    );
    await tester.tap(find.byKey(const Key('project-kind-plugin')));
    await tester.pumpAndSettle();

    expect(find.textContaining('plugin.toml'), findsNothing);
    expect(find.textContaining('__main__.py'), findsNothing);
    expect(find.textContaining('project.toml'), findsNothing);

    await tester.tap(find.byKey(const Key('project-confirm-button')));
    await tester.pumpAndSettle();

    final root = p.join(temp.path, 'hello-plugin');
    expect(result.value?.rootPath, p.normalize(root));
    final parsed = PluginTomlParser.parse(
      File(p.join(root, 'plugin.toml')).readAsStringSync(),
    );
    expect(parsed.manifest, isNotNull);
    expect(parsed.id, 'com.example.hello-plugin');
    expect(File(p.join(root, '__main__.py')).existsSync(), isTrue);
    final project = await tester.runAsync(
      () => ProjectContext.load(Directory(root)),
    );
    expect(project!.kind, ProjectKind.plugin);
    expect(project.error, isNull);
  });

  testWidgets('取消新建项目不写入任何文件', (tester) async {
    final result = await _openDialog(
      tester,
      dialog: ProjectCreationDialog(
        initialize: false,
        initialParentPath: temp.path,
      ),
    );

    await tester.enterText(
      find.byKey(const Key('project-name-field')),
      'cancel_me',
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('project.toml'), findsNothing);

    await tester.tap(find.byKey(const Key('project-cancel-button')));
    await tester.pumpAndSettle();

    expect(result.closed, isTrue);
    expect(result.value, isNull);
    expect(Directory(p.join(temp.path, 'cancel_me')).existsSync(), isFalse);
  });

  testWidgets('初始化已有目录保留源码与已有清单并阻止覆盖', (tester) async {
    final existing = Directory(p.join(temp.path, 'existing'))..createSync();
    File(p.join(existing.path, 'main.py')).writeAsStringSync('# user code\n');

    final result = await _openDialog(
      tester,
      dialog: ProjectCreationDialog(
        initialize: true,
        workspacePath: existing.path,
      ),
    );

    expect(find.text(_tr(I18nKey.fileWorkspaceInit)), findsOneWidget);
    expect(find.textContaining('保留已有'), findsNothing);
    expect(find.textContaining('project.toml'), findsNothing);
    expect(find.textContaining('预览'), findsNothing);

    await tester.tap(find.byKey(const Key('project-confirm-button')));
    await tester.pumpAndSettle();

    expect(result.value?.rootPath, p.normalize(existing.path));
    expect(
      File(p.join(existing.path, 'main.py')).readAsStringSync(),
      '# user code\n',
    );
    expect(File(p.join(existing.path, 'project.toml')).existsSync(), isTrue);
    expect(
      File(p.join(existing.path, '.gitignore')).readAsStringSync(),
      '/$projectPrivateDirName/\n',
    );

    final occupied = Directory(p.join(temp.path, 'occupied'))..createSync();
    final manifest = File(p.join(occupied.path, 'project.toml'))
      ..writeAsStringSync('kind = "plugin"');
    final blocked = await _openDialog(
      tester,
      dialog: ProjectCreationDialog(
        initialize: true,
        workspacePath: occupied.path,
      ),
    );
    expect(find.textContaining('project.toml'), findsWidgets);
    final confirm = tester.widget<FilledButton>(
      find.byKey(const Key('project-confirm-button')),
    );
    expect(confirm.onPressed, isNull);
    await tester.tap(find.byKey(const Key('project-cancel-button')));
    await tester.pumpAndSettle();
    expect(blocked.closed, isTrue);
    expect(blocked.value, isNull);
    expect(manifest.readAsStringSync(), 'kind = "plugin"');
  });

  testWidgets('确认时复核：确认前已有文件被删除时拒绝写入并保持弹窗', (tester) async {
    final entry = File(p.join(temp.path, 'main.py'))
      ..writeAsStringSync('original');
    final result = await _openDialog(
      tester,
      dialog: ProjectCreationDialog(initialize: true, workspacePath: temp.path),
    );
    entry.renameSync(p.join(temp.path, 'moved.py'));
    await tester.tap(find.byKey(const Key('project-confirm-button')));
    await tester.pumpAndSettle();
    expect(result.closed, isFalse);
    expect(entry.existsSync(), isFalse);
    expect(File(p.join(temp.path, 'project.toml')).existsSync(), isFalse);
    expect(find.textContaining('重新打开'), findsOneWidget);
    await tester.tap(find.byKey(const Key('project-cancel-button')));
    await tester.pumpAndSettle();
    expect(result.closed, isTrue);
    expect(result.value, isNull);
  });

  testWidgets('新建普通项目只创建目录，不生成文件和忽略规则', (tester) async {
    final result = await _openDialog(
      tester,
      dialog: ProjectCreationDialog(
        initialize: false,
        initialParentPath: temp.path,
      ),
    );

    await tester.enterText(
      find.byKey(const Key('project-name-field')),
      'plain-only',
    );
    await tester.tap(find.byKey(const Key('project-kind-plain')));
    await tester.pumpAndSettle();

    expect(find.textContaining('project.toml'), findsNothing);
    expect(find.textContaining('.gitignore'), findsNothing);
    expect(find.textContaining('main.py'), findsNothing);

    await tester.tap(find.byKey(const Key('project-confirm-button')));
    await tester.pumpAndSettle();

    final root = p.join(temp.path, 'plain-only');
    expect(result.value?.rootPath, p.normalize(root));
    expect(Directory(root).existsSync(), isTrue);
    expect(Directory(root).listSync(), isEmpty);
  });

  testWidgets('旧插件目录初始化进入专用迁移弹窗并只补充项目清单', (tester) async {
    final legacy = Directory(p.join(temp.path, 'legacy'))..createSync();
    final legacySource = _legacyPluginToml();
    final pluginToml = File(p.join(legacy.path, 'plugin.toml'))
      ..writeAsStringSync(legacySource);

    final result = await _openDialog(
      tester,
      dialog: ProjectCreationDialog(
        initialize: true,
        workspacePath: legacy.path,
      ),
    );

    expect(find.text(_tr(I18nKey.projectMigrate)), findsOneWidget);
    expect(find.text(_tr(I18nKey.projectMigrateSubtitle)), findsOneWidget);
    expect(find.byType(ChoiceChip), findsNothing);
    expect(find.byKey(const Key('project-preview')), findsNothing);
    expect(find.textContaining('预览'), findsNothing);
    expect(find.textContaining('暂未开放'), findsNothing);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('project-name-field')))
          .controller!
          .text,
      'Legacy',
    );
    expect(find.text('legacy-plugin-id'), findsOneWidget);
    expect(find.text('1.2.3'), findsOneWidget);
    expect(find.text(legacy.path), findsOneWidget);
    expect(
      find.textContaining(_tr(I18nKey.projectMigrateNotice)),
      findsOneWidget,
    );
    expect(find.textContaining(_tr(I18nKey.projectLegacyHint)), findsOneWidget);

    await tester.tap(find.byKey(const Key('project-confirm-button')));
    await tester.pumpAndSettle();

    expect(result.value?.rootPath, p.normalize(legacy.path));
    expect(pluginToml.readAsStringSync(), legacySource);
    expect(
      File(p.join(legacy.path, 'project.toml')).readAsStringSync(),
      'kind = "plugin"\nname = "Legacy"\n',
    );
    expect(
      File(p.join(legacy.path, '.gitignore')).readAsStringSync(),
      '/$projectPrivateDirName/\n',
    );
    expect(File(p.join(legacy.path, '__main__.py')).existsSync(), isFalse);
    final project = await tester.runAsync(() => ProjectContext.load(legacy));
    expect(project!.kind, ProjectKind.plugin);
    expect(project.legacyPlugin, isFalse);
    expect(project.error, isNull);
  });

  testWidgets('旧插件迁移默认名称支持 v2 顶层名称与根目录回退', (tester) async {
    final v2 = Directory(p.join(temp.path, 'v2'))..createSync();
    File(p.join(v2.path, 'plugin.toml')).writeAsStringSync('''
manifest_version = 2
id = "com.example.v2"
name = "V2 Plugin"
version = "2.0.0"
type = "ui"
protocol_version = 1
activation_events = []
permissions = []
platforms = ["linux"]
''');
    final v2Dialog = await _openDialog(
      tester,
      dialog: ProjectCreationDialog(initialize: true, workspacePath: v2.path),
    );
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('project-name-field')))
          .controller!
          .text,
      'V2 Plugin',
    );
    expect(find.text('com.example.v2'), findsOneWidget);
    expect(find.text('2.0.0'), findsOneWidget);
    expect(find.text(v2.path), findsOneWidget);
    expect(find.text(_tr(I18nKey.projectMigrateNotice)), findsOneWidget);
    expect(find.textContaining('升级'), findsNothing);
    await tester.tap(find.byKey(const Key('project-cancel-button')));
    await tester.pumpAndSettle();
    expect(v2Dialog.closed, isTrue);
    expect(v2Dialog.value, isNull);

    final fallback = Directory(p.join(temp.path, 'fallback-dir'))..createSync();
    File(
      p.join(fallback.path, 'plugin.toml'),
    ).writeAsStringSync('version = "1.0.0"\n');
    final fallbackDialog = await _openDialog(
      tester,
      dialog: ProjectCreationDialog(
        initialize: true,
        workspacePath: fallback.path,
      ),
    );
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('project-name-field')))
          .controller!
          .text,
      'fallback-dir',
    );
    await tester.tap(find.byKey(const Key('project-cancel-button')));
    await tester.pumpAndSettle();
    expect(fallbackDialog.closed, isTrue);
    expect(fallbackDialog.value, isNull);
  });

  testWidgets('旧插件迁移取消时不写入任何文件', (tester) async {
    final legacy = Directory(p.join(temp.path, 'legacy-cancel'))..createSync();
    final legacySource = _legacyPluginToml();
    final pluginToml = File(p.join(legacy.path, 'plugin.toml'))
      ..writeAsStringSync(legacySource);

    final result = await _openDialog(
      tester,
      dialog: ProjectCreationDialog(
        initialize: true,
        workspacePath: legacy.path,
      ),
    );
    await tester.tap(find.byKey(const Key('project-cancel-button')));
    await tester.pumpAndSettle();

    expect(result.closed, isTrue);
    expect(result.value, isNull);
    expect(pluginToml.readAsStringSync(), legacySource);
    expect(File(p.join(legacy.path, 'project.toml')).existsSync(), isFalse);
    expect(File(p.join(legacy.path, '.gitignore')).existsSync(), isFalse);
  });

  testWidgets('旧插件迁移确认前出现同名 project.toml 时拒绝且不覆盖', (tester) async {
    final legacy = Directory(p.join(temp.path, 'legacy-race'))..createSync();
    final legacySource = _legacyPluginToml();
    final pluginToml = File(p.join(legacy.path, 'plugin.toml'))
      ..writeAsStringSync(legacySource);

    final result = await _openDialog(
      tester,
      dialog: ProjectCreationDialog(
        initialize: true,
        workspacePath: legacy.path,
      ),
    );
    final appeared = File(p.join(legacy.path, 'project.toml'))
      ..writeAsStringSync('kind = "mpy"\n');
    await tester.tap(find.byKey(const Key('project-confirm-button')));
    await tester.pumpAndSettle();

    expect(result.closed, isFalse);
    expect(appeared.readAsStringSync(), 'kind = "mpy"\n');
    expect(File(p.join(legacy.path, '.gitignore')).existsSync(), isFalse);
    expect(pluginToml.readAsStringSync(), legacySource);
    expect(find.textContaining('project.toml'), findsWidgets);
    await tester.tap(find.byKey(const Key('project-cancel-button')));
    await tester.pumpAndSettle();
    expect(result.closed, isTrue);
    expect(result.value, isNull);
  });

  testWidgets('旧插件迁移确认前 plugin.toml 被替换时拒绝且保留新声明', (tester) async {
    final legacy = Directory(p.join(temp.path, 'legacy-replaced'))
      ..createSync();
    final pluginToml = File(p.join(legacy.path, 'plugin.toml'))
      ..writeAsStringSync(_legacyPluginToml());

    final result = await _openDialog(
      tester,
      dialog: ProjectCreationDialog(
        initialize: true,
        workspacePath: legacy.path,
      ),
    );
    const replaced = '[general]\nname = "Replaced"\nid = "replaced-id"\n';
    pluginToml.writeAsStringSync(replaced);
    await tester.tap(find.byKey(const Key('project-confirm-button')));
    await tester.pumpAndSettle();

    expect(result.closed, isFalse);
    expect(find.textContaining('plugin.toml 发生变化'), findsOneWidget);
    expect(pluginToml.readAsStringSync(), replaced);
    expect(File(p.join(legacy.path, 'project.toml')).existsSync(), isFalse);
    expect(File(p.join(legacy.path, '.gitignore')).existsSync(), isFalse);
    await tester.tap(find.byKey(const Key('project-cancel-button')));
    await tester.pumpAndSettle();
    expect(result.closed, isTrue);
    expect(result.value, isNull);
  });

  testWidgets('迁移时编辑项目名不能让新声明替代弹窗打开时的插件信息', (tester) async {
    final manifest = File(p.join(temp.path, 'plugin.toml'))
      ..writeAsStringSync(_legacyPluginToml());
    final result = await _openDialog(
      tester,
      dialog: ProjectCreationDialog(initialize: true, workspacePath: temp.path),
    );
    final replaced = _legacyPluginToml(id: 'changed');
    manifest.writeAsStringSync(replaced);
    await tester.enterText(find.byKey(const Key('project-name-field')), '新名称');
    await tester.pumpAndSettle();
    expect(find.text('legacy-plugin-id'), findsOneWidget);
    expect(
      find.textContaining(_tr(I18nKey.projectMigrateChanged)),
      findsOneWidget,
    );
    final confirm = tester.widget<FilledButton>(
      find.byKey(const Key('project-confirm-button')),
    );
    expect(confirm.onPressed, isNull);
    expect(result.closed, isFalse);
    expect(manifest.readAsStringSync(), replaced);
    expect(temp.listSync(), hasLength(1));
    await tester.tap(find.byKey(const Key('project-cancel-button')));
    await tester.pumpAndSettle();
  });

  testWidgets('旧插件迁移确认前 plugin.toml 被删除时拒绝且不写入', (tester) async {
    final legacy = Directory(p.join(temp.path, 'legacy-deleted'))..createSync();
    final pluginToml = File(p.join(legacy.path, 'plugin.toml'))
      ..writeAsStringSync(_legacyPluginToml());

    final result = await _openDialog(
      tester,
      dialog: ProjectCreationDialog(
        initialize: true,
        workspacePath: legacy.path,
      ),
    );
    pluginToml.deleteSync();
    await tester.tap(find.byKey(const Key('project-confirm-button')));
    await tester.pumpAndSettle();

    expect(result.closed, isFalse);
    expect(find.textContaining('未找到'), findsOneWidget);
    expect(File(p.join(legacy.path, 'project.toml')).existsSync(), isFalse);
    expect(File(p.join(legacy.path, '.gitignore')).existsSync(), isFalse);
    await tester.tap(find.byKey(const Key('project-cancel-button')));
    await tester.pumpAndSettle();
    expect(result.closed, isTrue);
    expect(result.value, isNull);
  });

  testWidgets('旧插件迁移遇到未保存编辑时阻止写入', (tester) async {
    final legacy = Directory(p.join(temp.path, 'legacy-dirty'))..createSync();
    File(
      p.join(legacy.path, 'plugin.toml'),
    ).writeAsStringSync(_legacyPluginToml());
    final projectTomlPath = p.join(legacy.path, 'project.toml');
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container
        .read(tabbedViewControllerProvider)
        .addTab(
          TabData(
            text: 'project.toml',
            value: TabDataValue(
              type: 'file',
              filePath: projectTomlPath,
              file: File(projectTomlPath),
              isSaved: false,
            ),
          ),
        );

    final result = await _openDialog(
      tester,
      container: container,
      dialog: ProjectCreationDialog(
        initialize: true,
        workspacePath: legacy.path,
      ),
    );

    expect(
      find.textContaining(
        _tr(I18nKey.projectBlockerUnsavedEdit, {'path': 'project.toml'}),
      ),
      findsOneWidget,
    );
    final confirm = tester.widget<FilledButton>(
      find.byKey(const Key('project-confirm-button')),
    );
    expect(confirm.onPressed, isNull);

    await tester.tap(find.byKey(const Key('project-cancel-button')));
    await tester.pumpAndSettle();

    expect(result.closed, isTrue);
    expect(result.value, isNull);
    expect(File(projectTomlPath).existsSync(), isFalse);
    expect(File(p.join(legacy.path, '.gitignore')).existsSync(), isFalse);
  });

  for (final alias in [false, true]) {
    testWidgets('迁移不写入也要检查未保存的插件声明，别名：$alias', (tester) async {
      final plugin = File(p.join(temp.path, 'plugin.toml'))
        ..writeAsStringSync(_legacyPluginToml());
      final path = alias ? p.join(temp.path, 'alias.toml') : plugin.path;
      if (alias) Link(path).createSync(plugin.path);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container
          .read(tabbedViewControllerProvider)
          .addTab(
            TabData(
              text: p.basename(path),
              value: TabDataValue(
                type: 'file',
                filePath: path,
                file: File(path),
                isSaved: false,
              ),
            ),
          );
      final plan = planProjectMigration(rootPath: temp.path);
      expect(plan.writeTargets, isNot(contains(plugin.path)));
      await _openDialog(
        tester,
        container: container,
        dialog: ProjectCreationDialog(
          initialize: true,
          workspacePath: temp.path,
        ),
      );
      expect(
        find.textContaining(
          _tr(I18nKey.projectBlockerUnsavedEdit, {'path': p.basename(path)}),
        ),
        findsOneWidget,
      );
      final confirm = tester.widget<FilledButton>(
        find.byKey(const Key('project-confirm-button')),
      );
      expect(confirm.onPressed, isNull);
      await tester.tap(find.byKey(const Key('project-cancel-button')));
      await tester.pumpAndSettle();
      expect(plugin.readAsStringSync(), _legacyPluginToml());
      expect(File(p.join(temp.path, 'project.toml')).existsSync(), isFalse);
      expect(File(p.join(temp.path, '.gitignore')).existsSync(), isFalse);
    }, skip: alias && Platform.isWindows);
  }

  testWidgets('旧插件迁移写入权限失败时保持弹窗并显示错误', (tester) async {
    if (_cannotSimulateReadOnly()) {
      markTestSkipped('无法通过 chmod 模拟只读目录');
      return;
    }
    final legacy = Directory(p.join(temp.path, 'legacy-readonly'))
      ..createSync();
    final legacySource = _legacyPluginToml();
    final pluginToml = File(p.join(legacy.path, 'plugin.toml'))
      ..writeAsStringSync(legacySource);

    final result = await _openDialog(
      tester,
      dialog: ProjectCreationDialog(
        initialize: true,
        workspacePath: legacy.path,
      ),
    );
    final chmod = Process.runSync('chmod', ['555', legacy.path]);
    expect(chmod.exitCode, 0);
    try {
      await tester.tap(find.byKey(const Key('project-confirm-button')));
      await tester.pumpAndSettle();

      expect(result.closed, isFalse);
      expect(find.textContaining('无法写入'), findsOneWidget);
      expect(File(p.join(legacy.path, 'project.toml')).existsSync(), isFalse);
      expect(File(p.join(legacy.path, '.gitignore')).existsSync(), isFalse);
      expect(pluginToml.readAsStringSync(), legacySource);
      expect(File(p.join(legacy.path, '__main__.py')).existsSync(), isFalse);
      await tester.tap(find.byKey(const Key('project-cancel-button')));
      await tester.pumpAndSettle();
      expect(result.closed, isTrue);
      expect(result.value, isNull);
    } finally {
      Process.runSync('chmod', ['755', legacy.path]);
    }
  });

  testWidgets('旧插件 plugin.toml 语法错误时显示阻塞且不能提交', (tester) async {
    final legacy = Directory(p.join(temp.path, 'legacy-broken'))..createSync();
    final broken = File(p.join(legacy.path, 'plugin.toml'))
      ..writeAsStringSync('[general\nname = "Broken"');

    final result = await _openDialog(
      tester,
      dialog: ProjectCreationDialog(
        initialize: true,
        workspacePath: legacy.path,
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.text(_tr(I18nKey.projectMigrate)), findsOneWidget);
    expect(find.textContaining('plugin.toml'), findsWidgets);
    final confirm = tester.widget<FilledButton>(
      find.byKey(const Key('project-confirm-button')),
    );
    expect(confirm.onPressed, isNull);
    await tester.tap(find.byKey(const Key('project-cancel-button')));
    await tester.pumpAndSettle();
    expect(result.closed, isTrue);
    expect(result.value, isNull);
    expect(broken.readAsStringSync(), '[general\nname = "Broken"');
    expect(File(p.join(legacy.path, 'project.toml')).existsSync(), isFalse);
  });

  testWidgets('未保存的编辑会阻止写入对应文件', (tester) async {
    final existing = Directory(p.join(temp.path, 'dirty'))..createSync();
    final gitignore = File(p.join(existing.path, '.gitignore'))
      ..writeAsStringSync('*.pyc\n');
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container
        .read(tabbedViewControllerProvider)
        .addTab(
          TabData(
            text: '.gitignore',
            value: TabDataValue(
              type: 'file',
              filePath: gitignore.path,
              file: gitignore,
              isSaved: false,
            ),
          ),
        );

    final result = await _openDialog(
      tester,
      container: container,
      dialog: ProjectCreationDialog(
        initialize: true,
        workspacePath: existing.path,
      ),
    );

    expect(
      find.textContaining(
        _tr(I18nKey.projectBlockerUnsavedEdit, {'path': '.gitignore'}),
      ),
      findsOneWidget,
    );
    final confirm = tester.widget<FilledButton>(
      find.byKey(const Key('project-confirm-button')),
    );
    expect(confirm.onPressed, isNull);

    await tester.tap(find.byKey(const Key('project-cancel-button')));
    await tester.pumpAndSettle();

    expect(result.closed, isTrue);
    expect(result.value, isNull);
    expect(gitignore.readAsStringSync(), '*.pyc\n');
    expect(File(p.join(existing.path, 'project.toml')).existsSync(), isFalse);
  });

  testWidgets('Exploration 仅新建入口，灰色可点且悬浮提示精确', (tester) async {
    await _openDialog(
      tester,
      dialog: ProjectCreationDialog(
        initialize: false,
        initialParentPath: temp.path,
      ),
    );

    final expChipFinder = find.byKey(const Key('project-kind-exp'));
    expect(expChipFinder, findsOneWidget);
    expect(find.text(_tr(I18nKey.fileWorkspaceExp)), findsOneWidget);
    expect(find.textContaining('暂未开放'), findsNothing);
    expect(find.text('Work In Progress...'), findsNothing);
    expect(find.byTooltip('Work In Progress...'), findsOneWidget);

    final expChip = tester.widget<ChoiceChip>(expChipFinder);
    expect(expChip.onSelected, isNotNull);
    expect(expChip.selected, isFalse);
    expect(expChip.labelStyle?.color, isNotNull);

    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await tester.pump();
    await gesture.moveTo(tester.getCenter(expChipFinder));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.text('Work In Progress...'), findsOneWidget);
    await gesture.moveTo(const Offset(1, 1));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('project-cancel-button')));
    await tester.pumpAndSettle();

    final existing = Directory(p.join(temp.path, 'plain-init'))..createSync();
    await _openDialog(
      tester,
      dialog: ProjectCreationDialog(
        initialize: true,
        workspacePath: existing.path,
      ),
    );
    expect(find.byKey(const Key('project-kind-exp')), findsNothing);
    expect(find.byTooltip('Work In Progress...'), findsNothing);
    expect(find.textContaining('暂未开放'), findsNothing);
    await tester.tap(find.byKey(const Key('project-cancel-button')));
    await tester.pumpAndSettle();
  });

  testWidgets('Exploration 解锁前切换项目类型会重新计数', (tester) async {
    await _openDialog(
      tester,
      dialog: ProjectCreationDialog(initialParentPath: temp.path),
    );
    final exp = find.byKey(const Key('project-kind-exp'));
    final plugin = find.byKey(const Key('project-kind-plugin'));
    for (var i = 0; i < 4; i++) {
      await tester.tap(exp);
      await tester.pump();
    }
    await tester.tap(plugin);
    await tester.pumpAndSettle();
    await tester.tap(exp);
    await tester.pump();
    expect(tester.widget<ChoiceChip>(exp).selected, isFalse);
    expect(tester.widget<ChoiceChip>(plugin).selected, isTrue);
    expect(find.byTooltip('Work In Progress...'), findsOneWidget);
    await tester.tap(find.byKey(const Key('project-cancel-button')));
    await tester.pumpAndSettle();
  });

  testWidgets('Exploration 第5击选中并仅创建最小 project.toml，重开恢复锁定', (tester) async {
    final result = await _openDialog(
      tester,
      dialog: ProjectCreationDialog(
        initialize: false,
        initialParentPath: temp.path,
      ),
    );
    await tester.enterText(
      find.byKey(const Key('project-name-field')),
      'secret-exp',
    );
    await tester.pumpAndSettle();

    final expChipFinder = find.byKey(const Key('project-kind-exp'));
    for (var i = 0; i < 4; i++) {
      await tester.tap(expChipFinder);
      await tester.pump();
    }
    expect(tester.widget<ChoiceChip>(expChipFinder).selected, isFalse);
    expect(find.byKey(const Key('project-device-root-.')), findsOneWidget);
    expect(find.text(_tr(I18nKey.projectKindHintMpy)), findsOneWidget);
    expect(find.byTooltip('Work In Progress...'), findsOneWidget);

    await tester.tap(expChipFinder);
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(expChipFinder).selected, isTrue);
    expect(find.byKey(const Key('project-device-root-.')), findsNothing);
    expect(find.text(_tr(I18nKey.projectKindHintExp)), findsOneWidget);
    expect(find.byTooltip('Work In Progress...'), findsNothing);

    await tester.tap(find.byKey(const Key('project-kind-plain')));
    await tester.pump();
    expect(tester.widget<ChoiceChip>(expChipFinder).selected, isFalse);
    await tester.tap(expChipFinder);
    await tester.pump();
    expect(tester.widget<ChoiceChip>(expChipFinder).selected, isTrue);

    await tester.tap(find.byKey(const Key('project-confirm-button')));
    await tester.pumpAndSettle();

    expect(result.closed, isTrue);
    final root = p.join(temp.path, 'secret-exp');
    expect(result.value?.rootPath, p.normalize(root));
    expect(result.value?.kind, ProjectKind.exp);
    expect(
      File(p.join(root, 'project.toml')).readAsStringSync(),
      'kind = "exp"\n',
    );
    expect(Directory(root).listSync().map((entry) => p.basename(entry.path)), [
      'project.toml',
    ]);
    expect(File(p.join(root, 'main.py')).existsSync(), isFalse);
    expect(Directory(p.join(root, 'lib')).existsSync(), isFalse);
    expect(File(p.join(root, '.gitignore')).existsSync(), isFalse);
    expect(File(p.join(root, '__main__.py')).existsSync(), isFalse);
    final project = await tester.runAsync(
      () => ProjectContext.load(Directory(root)),
    );
    expect(project!.kind, ProjectKind.exp);
    expect(project.error, isNull);

    final reopened = await _openDialog(
      tester,
      dialog: ProjectCreationDialog(
        initialize: false,
        initialParentPath: temp.path,
      ),
    );
    final reopenedChip = tester.widget<ChoiceChip>(expChipFinder);
    expect(reopenedChip.selected, isFalse);
    expect(reopenedChip.onSelected, isNotNull);
    expect(find.byTooltip('Work In Progress...'), findsOneWidget);
    await tester.tap(expChipFinder);
    await tester.pump();
    expect(tester.widget<ChoiceChip>(expChipFinder).selected, isFalse);
    await tester.tap(find.byKey(const Key('project-cancel-button')));
    await tester.pumpAndSettle();
    expect(reopened.closed, isTrue);
    expect(reopened.value, isNull);
  });

  testWidgets('窄屏下新建与初始化对话框不溢出并可操作', (tester) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final result = await _openDialog(
      tester,
      dialog: ProjectCreationDialog(
        initialize: false,
        initialParentPath: temp.path,
      ),
    );
    expect(tester.takeException(), isNull);

    await tester.enterText(
      find.byKey(const Key('project-name-field')),
      'narrow',
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.ensureVisible(find.byKey(const Key('project-confirm-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('project-confirm-button')), findsOneWidget);
    await tester.tap(find.byKey(const Key('project-confirm-button')));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(result.value?.rootPath, p.normalize(p.join(temp.path, 'narrow')));
    expect(
      File(p.join(temp.path, 'narrow', 'project.toml')).existsSync(),
      isTrue,
    );

    final legacy = Directory(p.join(temp.path, 'legacy-narrow'))..createSync();
    File(
      p.join(legacy.path, 'plugin.toml'),
    ).writeAsStringSync(_legacyPluginToml());
    final migrate = await _openDialog(
      tester,
      dialog: ProjectCreationDialog(
        initialize: true,
        workspacePath: legacy.path,
      ),
    );
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.byKey(const Key('project-confirm-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('project-confirm-button')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(migrate.value?.rootPath, p.normalize(legacy.path));
  });

  testWidgets('没有工作区时初始化对话框给出原因且不能提交', (tester) async {
    final result = await _openDialog(
      tester,
      dialog: const ProjectCreationDialog(initialize: true),
    );

    expect(
      find.textContaining(_tr(I18nKey.projectBlockerNoWorkspace)),
      findsOneWidget,
    );
    expect(find.byKey(const Key('project-kind-exp')), findsNothing);
    final confirm = tester.widget<FilledButton>(
      find.byKey(const Key('project-confirm-button')),
    );
    expect(confirm.onPressed, isNull);
    await tester.tap(find.byKey(const Key('project-cancel-button')));
    await tester.pumpAndSettle();
    expect(result.value, isNull);
  });
}
