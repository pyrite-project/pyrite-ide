import 'dart:io';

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

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('project_dialog_test_');
  });

  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  testWidgets('新建项目对话框预览变更并在确认后写入', (tester) async {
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

    await tester.enterText(find.byKey(const Key('project-name-field')), 'car');
    await tester.pumpAndSettle();

    expect(find.textContaining('project.toml'), findsOneWidget);
    expect(find.textContaining('main.py'), findsOneWidget);
    expect(find.textContaining('lib'), findsOneWidget);
    expect(find.textContaining('.gitignore'), findsOneWidget);

    await tester.tap(find.byKey(const Key('project-device-root-src')));
    await tester.pumpAndSettle();
    expect(find.textContaining('src/main.py'), findsOneWidget);

    await tester.tap(find.byKey(const Key('project-device-root-.')));
    await tester.pumpAndSettle();
    expect(find.textContaining('main.py'), findsOneWidget);
    expect(find.textContaining('src/main.py'), findsNothing);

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

  testWidgets('切换到 Plugin 类型会生成经解析器校验的模板', (tester) async {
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

    expect(find.textContaining('plugin.toml'), findsOneWidget);
    expect(find.textContaining('__main__.py'), findsOneWidget);
    expect(find.textContaining('project.toml'), findsOneWidget);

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
    expect(find.textContaining('project.toml'), findsOneWidget);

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
    expect(find.textContaining('保留已有'), findsOneWidget);
    expect(find.textContaining('main.py'), findsWidgets);
    expect(find.textContaining('project.toml'), findsOneWidget);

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

  testWidgets('点击确认时不能在用户所见的预览之外新增写入', (tester) async {
    final entry = File(p.join(temp.path, 'main.py'))
      ..writeAsStringSync('original');
    final result = await _openDialog(
      tester,
      dialog: ProjectCreationDialog(initialize: true, workspacePath: temp.path),
    );
    expect(find.textContaining('保留已有 main.py'), findsOneWidget);
    entry.renameSync(p.join(temp.path, 'moved.py'));
    await tester.tap(find.byKey(const Key('project-confirm-button')));
    await tester.pumpAndSettle();
    expect(result.closed, isFalse);
    expect(entry.existsSync(), isFalse);
    expect(File(p.join(temp.path, 'project.toml')).existsSync(), isFalse);
    expect(find.textContaining('重新预览'), findsOneWidget);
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
    expect(find.textContaining('lib'), findsNothing);

    await tester.tap(find.byKey(const Key('project-confirm-button')));
    await tester.pumpAndSettle();

    final root = p.join(temp.path, 'plain-only');
    expect(result.value?.rootPath, p.normalize(root));
    expect(Directory(root).existsSync(), isTrue);
    expect(Directory(root).listSync(), isEmpty);
  });

  testWidgets('旧插件目录初始化默认选择插件模板并保留已有清单', (tester) async {
    final legacy = Directory(p.join(temp.path, 'legacy'))..createSync();
    final pluginToml = File(p.join(legacy.path, 'plugin.toml'))
      ..writeAsStringSync('[general]\nname = "Legacy"\n');

    final result = await _openDialog(
      tester,
      dialog: ProjectCreationDialog(
        initialize: true,
        workspacePath: legacy.path,
      ),
    );

    expect(
      tester
          .widget<ChoiceChip>(find.byKey(const Key('project-kind-plugin')))
          .selected,
      isTrue,
    );
    expect(
      tester
          .widget<ChoiceChip>(find.byKey(const Key('project-kind-mpy')))
          .onSelected,
      isNull,
    );
    expect(
      tester
          .widget<ChoiceChip>(find.byKey(const Key('project-kind-plain')))
          .onSelected,
      isNull,
    );
    await tester.tap(find.byKey(const Key('project-kind-mpy')));
    await tester.pump();
    expect(
      tester
          .widget<ChoiceChip>(find.byKey(const Key('project-kind-mpy')))
          .selected,
      isFalse,
    );
    expect(find.textContaining('plugin.toml'), findsOneWidget);
    await tester.tap(find.byKey(const Key('project-confirm-button')));
    await tester.pumpAndSettle();

    expect(result.value?.rootPath, p.normalize(legacy.path));
    expect(pluginToml.readAsStringSync(), '[general]\nname = "Legacy"\n');
    expect(File(p.join(legacy.path, 'project.toml')).existsSync(), isTrue);
    expect(File(p.join(legacy.path, '__main__.py')).existsSync(), isTrue);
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

  testWidgets('Exp 入口标注暂未开放且无法选择', (tester) async {
    await _openDialog(
      tester,
      dialog: ProjectCreationDialog(
        initialize: false,
        initialParentPath: temp.path,
      ),
    );

    final expChip = tester.widget<ChoiceChip>(
      find.byKey(const Key('project-kind-exp')),
    );
    expect(expChip.onSelected, isNull);
    expect(expChip.selected, isFalse);

    await tester.tap(find.byKey(const Key('project-kind-exp')));
    await tester.pump();
    expect(
      tester
          .widget<ChoiceChip>(find.byKey(const Key('project-kind-exp')))
          .selected,
      isFalse,
    );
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
    final confirm = tester.widget<FilledButton>(
      find.byKey(const Key('project-confirm-button')),
    );
    expect(confirm.onPressed, isNull);
    await tester.tap(find.byKey(const Key('project-cancel-button')));
    await tester.pumpAndSettle();
    expect(result.value, isNull);
  });
}
