import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pyrite_ide/core/i18n/i18n_key.dart';
import 'package:pyrite_ide/core/models/editor.dart';
import 'package:pyrite_ide/core/services/editor/tabbed_view_controller_provider.dart';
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

const _legacyPlugin = '''
[general]
name = "Legacy"
id = "legacy-plugin-id"
version = "1.2.3"
type = "ui"
''';

void main() {
  late Directory temp;
  late ProviderContainer container;
  final nameField = find.byKey(const Key('project-name-field'));
  final confirmButton = find.byKey(const Key('project-confirm-button'));
  final expChip = find.byKey(const Key('project-kind-exp'));
  final expTooltip = find.byTooltip('Work In Progress...');

  setUp(() {
    temp = Directory.systemTemp.createTempSync('project_dialog_test_');
    container = ProviderContainer();
  });

  tearDown(() {
    container.dispose();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  File file(String name) => File(p.join(temp.path, name));

  File writePlugin([String source = _legacyPlugin]) =>
      file('plugin.toml')..writeAsStringSync(source);

  Future<_DialogResult> openDialog(
    WidgetTester tester, {
    bool initialize = false,
    bool hasWorkspace = true,
  }) async {
    final result = _DialogResult();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result.value = await showDialog<ProjectCreationPlan>(
                    context: context,
                    barrierDismissible: false,
                    builder: (_) => ProjectCreationDialog(
                      initialize: initialize,
                      workspacePath: initialize && hasWorkspace
                          ? temp.path
                          : null,
                      initialParentPath: temp.path,
                    ),
                  );
                  result.closed = true;
                },
                child: const Text('open dialog'),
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

  Future<void> confirm(WidgetTester tester) async {
    await tester.ensureVisible(confirmButton);
    await tester.pumpAndSettle();
    await tester.tap(confirmButton);
    await tester.pumpAndSettle();
  }

  Future<void> cancel(WidgetTester tester, _DialogResult result) async {
    await tester.tap(find.byKey(const Key('project-cancel-button')));
    await tester.pumpAndSettle();
    expect(result.closed, isTrue);
    expect(result.value, isNull);
  }

  void expectBlocked(WidgetTester tester) {
    expect(tester.widget<FilledButton>(confirmButton).onPressed, isNull);
  }

  testWidgets('新建项目不展示预览，确认时使用选定的设备根', (tester) async {
    final result = await openDialog(tester);
    expect(find.text(_tr(I18nKey.fileWorkspaceNew)), findsOneWidget);
    expect(find.text(_tr(I18nKey.projectNameLabel)), findsOneWidget);
    expect(find.text(_tr(I18nKey.projectLocationLabel)), findsOneWidget);
    expect(find.text(_tr(I18nKey.projectKindMpy)), findsOneWidget);
    expect(
      find.text(_tr(I18nKey.projectDeviceRootHint, {'path': '.'})),
      findsOneWidget,
    );

    await tester.enterText(nameField, 'car');
    await tester.tap(find.byKey(const Key('project-device-root-src')));
    await tester.pumpAndSettle();
    expect(
      find.text(_tr(I18nKey.projectDeviceRootHint, {'path': 'src/'})),
      findsOneWidget,
    );
    expect(find.byKey(const Key('project-preview')), findsNothing);
    expect(find.textContaining('预览'), findsNothing);
    expect(find.textContaining(projectConfigFileName), findsNothing);
    expect(find.textContaining('main.py'), findsNothing);
    expect(find.textContaining('.gitignore'), findsNothing);

    await confirm(tester);
    expect(result.value?.rootPath, p.join(temp.path, 'car'));
    expect(result.value?.deviceRoot, 'src');
  });

  for (final kind in [ProjectKind.plain, ProjectKind.plugin]) {
    testWidgets('切换项目类型后按 ${kind.name} 提交', (tester) async {
      final result = await openDialog(tester);
      await tester.enterText(nameField, 'demo');
      await tester.tap(find.byKey(Key('project-kind-${kind.name}')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('project-device-root-.')), findsNothing);
      await confirm(tester);
      expect(result.value?.kind, kind);
      expect(result.value?.rootPath, p.join(temp.path, 'demo'));
    });
  }

  testWidgets('取消新建项目不写入任何文件', (tester) async {
    final result = await openDialog(tester);
    await tester.enterText(nameField, 'cancel_me');
    await tester.pumpAndSettle();
    await cancel(tester, result);
    expect(temp.listSync(), isEmpty);
  });

  testWidgets('当前目录已有项目清单时阻止再次初始化', (tester) async {
    final manifest = file(projectConfigFileName)
      ..writeAsStringSync('kind = "plugin"');
    final result = await openDialog(tester, initialize: true);
    expect(find.text(_tr(I18nKey.fileWorkspaceInit)), findsOneWidget);
    expect(find.textContaining(projectConfigFileName), findsWidgets);
    expectBlocked(tester);
    await cancel(tester, result);
    expect(manifest.readAsStringSync(), 'kind = "plugin"');
  });

  testWidgets('确认前已有文件被删除时拒绝初始化并保持弹窗', (tester) async {
    final entry = file('main.py')..writeAsStringSync('original');
    final result = await openDialog(tester, initialize: true);
    entry.renameSync(file('moved.py').path);
    await confirm(tester);
    expect(result.closed, isFalse);
    expect(find.textContaining('重新打开'), findsOneWidget);
    expect(entry.existsSync(), isFalse);
    expect(file(projectConfigFileName).existsSync(), isFalse);
    await cancel(tester, result);
  });

  testWidgets('旧插件目录展示迁移信息，确认时使用编辑后的名称', (tester) async {
    writePlugin();
    final result = await openDialog(tester, initialize: true);
    expect(find.text(_tr(I18nKey.projectMigrate)), findsOneWidget);
    expect(find.text(_tr(I18nKey.projectMigrateSubtitle)), findsOneWidget);
    expect(find.byType(ChoiceChip), findsNothing);
    expect(find.textContaining('预览'), findsNothing);
    expect(tester.widget<TextField>(nameField).controller!.text, 'Legacy');
    expect(find.text('legacy-plugin-id'), findsOneWidget);
    expect(find.text('1.2.3'), findsOneWidget);
    expect(find.text(temp.path), findsOneWidget);
    expect(
      find.textContaining(_tr(I18nKey.projectMigrateNotice)),
      findsOneWidget,
    );
    expect(find.textContaining(_tr(I18nKey.projectLegacyHint)), findsOneWidget);
    await tester.enterText(nameField, '新名称');
    await tester.pumpAndSettle();
    await confirm(tester);
    expect(result.value?.rootPath, temp.path);
    expect(result.value?.name, '新名称');
  });

  testWidgets('无名称的插件默认使用目录名，取消迁移不写入', (tester) async {
    const source = 'version = "1.0.0"\n';
    final plugin = writePlugin(source);
    final result = await openDialog(tester, initialize: true);
    expect(
      tester.widget<TextField>(nameField).controller!.text,
      p.basename(temp.path),
    );
    await cancel(tester, result);
    expect(plugin.readAsStringSync(), source);
    expect(temp.listSync(), hasLength(1));
  });

  testWidgets('迁移时编辑项目名不能让新声明替代弹窗打开时的插件信息', (tester) async {
    final plugin = writePlugin();
    final result = await openDialog(tester, initialize: true);
    final replaced = _legacyPlugin.replaceFirst('legacy-plugin-id', 'changed');
    plugin.writeAsStringSync(replaced);
    await tester.enterText(nameField, '新名称');
    await tester.pumpAndSettle();
    expect(find.text('legacy-plugin-id'), findsOneWidget);
    expect(
      find.textContaining(_tr(I18nKey.projectMigrateChanged)),
      findsOneWidget,
    );
    expectBlocked(tester);
    expect(result.closed, isFalse);
    expect(plugin.readAsStringSync(), replaced);
    expect(temp.listSync(), hasLength(1));
    await cancel(tester, result);
  });

  void testMigrationConflict(
    String change,
    void Function(File) changeFiles,
    String message,
  ) {
    testWidgets('旧插件迁移确认前$change时保持弹窗并提示原因', (tester) async {
      final plugin = writePlugin();
      final result = await openDialog(tester, initialize: true);
      changeFiles(plugin);
      await confirm(tester);
      expect(result.closed, isFalse);
      expect(find.textContaining(message), findsWidgets);
      await cancel(tester, result);
    });
  }

  testMigrationConflict(
    '出现同名清单',
    (_) => file(projectConfigFileName).writeAsStringSync('kind = "mpy"\n'),
    projectConfigFileName,
  );
  testMigrationConflict(
    '替换插件声明',
    (plugin) => plugin.writeAsStringSync('[general]\nname = "Replaced"\n'),
    'plugin.toml 发生变化',
  );
  testMigrationConflict('删除插件声明', (plugin) => plugin.deleteSync(), '未找到');

  for (final dirtyName in [
    projectConfigFileName,
    'plugin.toml',
    'alias.toml',
    '.gitignore',
  ]) {
    final alias = dirtyName == 'alias.toml';
    testWidgets('未保存的 $dirtyName 会阻止初始化或迁移', (tester) async {
      final dirty = file(dirtyName);
      final gitignore = file('.gitignore');
      if (dirtyName == '.gitignore') {
        gitignore.writeAsStringSync('*.pyc\n');
      } else {
        final plugin = writePlugin();
        if (alias) Link(dirty.path).createSync(plugin.path);
      }
      container
          .read(tabbedViewControllerProvider)
          .addTab(
            TabData(
              text: dirtyName,
              value: TabDataValue(
                type: 'file',
                filePath: dirty.path,
                file: dirty,
                isSaved: false,
              ),
            ),
          );
      final result = await openDialog(tester, initialize: true);
      expect(
        find.textContaining(
          _tr(I18nKey.projectBlockerUnsavedEdit, {'path': dirtyName}),
        ),
        findsOneWidget,
      );
      expectBlocked(tester);
      await cancel(tester, result);
      expect(file(projectConfigFileName).existsSync(), isFalse);
      if (dirtyName == '.gitignore') {
        expect(gitignore.readAsStringSync(), '*.pyc\n');
      } else {
        expect(gitignore.existsSync(), isFalse);
        expect(file('plugin.toml').readAsStringSync(), _legacyPlugin);
      }
    }, skip: alias && Platform.isWindows);
  }

  testWidgets('旧插件迁移写入权限失败时保持弹窗并显示错误', (tester) async {
    if (Platform.isWindows ||
        Process.runSync('id', ['-u']).stdout.toString().trim() == '0') {
      markTestSkipped('无法通过 chmod 模拟只读目录');
      return;
    }
    writePlugin();
    final result = await openDialog(tester, initialize: true);
    expect(Process.runSync('chmod', ['555', temp.path]).exitCode, 0);
    try {
      await confirm(tester);
      expect(result.closed, isFalse);
      expect(find.textContaining('无法写入'), findsOneWidget);
      await cancel(tester, result);
    } finally {
      Process.runSync('chmod', ['755', temp.path]);
    }
  });

  testWidgets('旧插件 plugin.toml 语法错误时显示阻塞且不能提交', (tester) async {
    writePlugin('[general\nname = "Broken"');
    final result = await openDialog(tester, initialize: true);
    expect(find.text(_tr(I18nKey.projectMigrate)), findsOneWidget);
    expect(find.textContaining('plugin.toml'), findsWidgets);
    expectBlocked(tester);
    await cancel(tester, result);
  });

  testWidgets('Exploration 仅在新建时可见，悬浮显示开发中提示', (tester) async {
    final result = await openDialog(tester);
    expect(find.text(_tr(I18nKey.fileWorkspaceExp)), findsOneWidget);
    expect(find.textContaining('暂未开放'), findsNothing);
    expect(find.text('Work In Progress...'), findsNothing);
    expect(expTooltip, findsOneWidget);
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await tester.pump();
    await gesture.moveTo(tester.getCenter(expChip));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.text('Work In Progress...'), findsOneWidget);
    await gesture.moveTo(const Offset(1, 1));
    await tester.pumpAndSettle();
    await cancel(tester, result);

    final init = await openDialog(tester, initialize: true);
    expect(expChip, findsNothing);
    expect(expTooltip, findsNothing);
    await cancel(tester, init);
  });

  testWidgets('Exploration 切换类型重新计数，五击解锁，重开恢复锁定', (tester) async {
    final result = await openDialog(tester);
    await tester.enterText(nameField, 'secret-exp');
    await tester.pumpAndSettle();

    Future<void> tapFourTimesWhileLocked() async {
      for (var i = 0; i < 4; i++) {
        await tester.tap(expChip);
        await tester.pump();
        expect(tester.widget<ChoiceChip>(expChip).selected, isFalse);
      }
      expect(expTooltip, findsOneWidget);
    }

    await tapFourTimesWhileLocked();
    expect(find.byKey(const Key('project-device-root-.')), findsOneWidget);
    expect(find.text(_tr(I18nKey.projectKindHintMpy)), findsOneWidget);
    final pluginChip = find.byKey(const Key('project-kind-plugin'));
    await tester.tap(pluginChip);
    await tester.pumpAndSettle();
    await tapFourTimesWhileLocked();
    expect(tester.widget<ChoiceChip>(pluginChip).selected, isTrue);
    await tester.tap(expChip);
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(expChip).selected, isTrue);
    expect(find.byKey(const Key('project-device-root-.')), findsNothing);
    expect(find.text(_tr(I18nKey.projectKindHintExp)), findsOneWidget);
    expect(expTooltip, findsNothing);

    await tester.tap(find.byKey(const Key('project-kind-plain')));
    await tester.pump();
    expect(tester.widget<ChoiceChip>(expChip).selected, isFalse);
    await tester.tap(expChip);
    await tester.pump();
    expect(tester.widget<ChoiceChip>(expChip).selected, isTrue);
    await confirm(tester);
    expect(result.value?.kind, ProjectKind.exp);

    final reopened = await openDialog(tester);
    expect(expTooltip, findsOneWidget);
    await tester.tap(expChip);
    await tester.pump();
    expect(tester.widget<ChoiceChip>(expChip).selected, isFalse);
    await cancel(tester, reopened);
  });

  testWidgets('窄屏下新建与迁移对话框不溢出并可操作', (tester) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final result = await openDialog(tester);
    await tester.enterText(nameField, 'narrow');
    await tester.pumpAndSettle();
    await confirm(tester);
    expect(tester.takeException(), isNull);
    expect(result.value?.rootPath, p.join(temp.path, 'narrow'));

    writePlugin(
      'manifest_version = 2\nname = "V2 Plugin"\nid = "com.example.v2"\nversion = "2.0.0"\n',
    );
    final migrate = await openDialog(tester, initialize: true);
    expect(tester.widget<TextField>(nameField).controller!.text, 'V2 Plugin');
    expect(find.text('com.example.v2'), findsOneWidget);
    expect(find.text('2.0.0'), findsOneWidget);
    await confirm(tester);
    expect(tester.takeException(), isNull);
    expect(migrate.value?.rootPath, temp.path);
  });

  testWidgets('没有工作区时初始化对话框给出原因且不能提交', (tester) async {
    final result = await openDialog(
      tester,
      initialize: true,
      hasWorkspace: false,
    );
    expect(
      find.textContaining(_tr(I18nKey.projectBlockerNoWorkspace)),
      findsOneWidget,
    );
    expectBlocked(tester);
    await cancel(tester, result);
  });
}
