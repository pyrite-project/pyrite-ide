import 'dart:io';

import 'package:code_forge/code_forge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pyrite_ide/core/i18n/i18n_key.dart';
import 'package:pyrite_ide/core/models/editor.dart';
import 'package:pyrite_ide/core/services/editor/editor_split.dart';
import 'package:pyrite_ide/core/services/editor/tabbed_view_controller_provider.dart';
import 'package:pyrite_ide/core/services/file/file_provider.dart';
import 'package:pyrite_ide/core/services/file/local_tree.dart';
import 'package:pyrite_ide/core/services/project/project_creation.dart';
import 'package:pyrite_ide/features/project/project_actions.dart';
import 'package:tabbed_view/tabbed_view.dart' hide TabbedView;

class _FakeController implements CodeForgeController {
  _FakeController(this.text);

  @override
  String text;

  @override
  bool readOnly = false;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('not used: $invocation');
}

class _Harness extends ConsumerWidget {
  const _Harness();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final workspace = ref.watch(fileProvider);
    return Scaffold(
      body: Column(
        children: [
          Text(
            workspace?.path ?? 'no-workspace',
            key: const ValueKey('workspace-path'),
          ),
          TextButton(
            key: const ValueKey('action-new'),
            onPressed: () => createProject(context, ref),
            child: const Text('new project'),
          ),
          TextButton(
            key: const ValueKey('action-init'),
            onPressed: () => createProject(context, ref, initialize: true),
            child: const Text('initialize'),
          ),
          TextButton(
            key: const ValueKey('action-close'),
            onPressed: () => closeProject(ref),
            child: const Text('close project'),
          ),
        ],
      ),
    );
  }
}

Future<void> _settleRealIo(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 50)),
  );
  await tester.pumpAndSettle();
}

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('project_actions_test_');
  });

  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  Future<ProviderContainer> pumpHarness(WidgetTester tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: _Harness()),
      ),
    );
    return container;
  }

  testWidgets('新建项目后切换工作区并刷新文件树，关闭项目保留编辑标签', (tester) async {
    final container = await pumpHarness(tester);

    await tester.tap(find.byKey(const ValueKey('action-new')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('project-creation-dialog')), findsOneWidget);

    await tester.enterText(find.byKey(const Key('project-name-field')), 'car');
    await tester.enterText(
      find.byKey(const Key('project-location-field')),
      temp.path,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('project-confirm-button')));
    await tester.pumpAndSettle();

    final root = p.normalize(p.join(temp.path, 'car'));
    expect(container.read(fileProvider)?.path, root);
    expect(find.text(root), findsOneWidget);
    expect(File(p.join(root, 'project.toml')).existsSync(), isTrue);

    // 文件树使用真实目录，交替推进文件事件和 Widget 帧。
    for (
      var i = 0;
      i < 20 && container.read(localFileItemsProvider).isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    final items = container.read(localFileItemsProvider);
    expect(items.any((node) => node.data.name == 'project.toml'), isTrue);
    expect(items.any((node) => node.data.name == 'main.py'), isTrue);

    final draftPath = p.join(root, 'draft.py');
    final controller = _FakeController('draft content');
    final tab = TabData(
      text: 'draft.py',
      value: TabDataValue(
        type: 'file',
        filePath: draftPath,
        file: File(draftPath),
        editorController: controller,
        isSaved: false,
      ),
    );
    container.read(tabbedViewControllerProvider).addTab(tab);
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('action-close')));
    await tester.pump();
    await _settleRealIo(tester);

    expect(container.read(fileProvider), isNull);
    expect(find.text('no-workspace'), findsOneWidget);
    final openTabs = allEditorTabs(container);
    expect(
      openTabs.where((entry) => editorTabValueOf(entry)?.filePath == draftPath),
      hasLength(1),
    );
    expect(editorTabValueOf(tab)?.isSaved, isFalse);
    expect(controller.text, 'draft content');
    // 让成功提示的关闭定时器在测试结束前触发。
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('初始化当前目录会写入项目清单并保留已有源码', (tester) async {
    final existing = Directory(p.join(temp.path, 'existing'))..createSync();
    final mainPy = File(p.join(existing.path, 'main.py'))
      ..writeAsStringSync('# existing script\n');
    final container = await pumpHarness(tester);
    container.read(fileProvider.notifier).setDirectory(existing);
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('action-init')));
    await tester.pumpAndSettle();
    expect(find.text(I18nKey.fileWorkspaceInit.fallback), findsWidgets);
    await tester.tap(find.byKey(const Key('project-confirm-button')));
    await tester.pumpAndSettle();

    expect(File(p.join(existing.path, 'project.toml')).existsSync(), isTrue);
    expect(mainPy.readAsStringSync(), '# existing script\n');
    expect(container.read(fileProvider)?.path, p.normalize(existing.path));
    for (
      var i = 0;
      i < 20 && container.read(localFileItemsProvider).isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(
      container
          .read(localFileItemsProvider)
          .any((node) => node.data.name == 'project.toml'),
      isTrue,
    );
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('旧插件目录的初始化入口直接进入迁移并刷新项目', (tester) async {
    final legacy = Directory(p.join(temp.path, 'legacy'))..createSync();
    const legacySource = '''
[general]
name = "Legacy"
id = "legacy-plugin-id"
version = "1.0.0"
type = "ui"
''';
    final pluginToml = File(p.join(legacy.path, 'plugin.toml'))
      ..writeAsStringSync(legacySource);
    final container = await pumpHarness(tester);
    container.read(fileProvider.notifier).setDirectory(legacy);
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('action-init')));
    await tester.pumpAndSettle();
    expect(find.text(I18nKey.projectMigrate.fallback), findsOneWidget);
    expect(find.text('Legacy'), findsOneWidget);
    expect(find.text('legacy-plugin-id'), findsOneWidget);
    expect(find.text('1.0.0'), findsOneWidget);
    expect(find.byType(ChoiceChip), findsNothing);

    await tester.tap(find.byKey(const Key('project-confirm-button')));
    await tester.pumpAndSettle();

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
    expect(container.read(fileProvider)?.path, p.normalize(legacy.path));
    for (
      var i = 0;
      i < 20 && container.read(localFileItemsProvider).isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    final names = container
        .read(localFileItemsProvider)
        .map((node) => node.data.name)
        .toSet();
    expect(names, contains('project.toml'));
    expect(names, contains('plugin.toml'));
    expect(names, isNot(contains('__main__.py')));
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('取消旧插件迁移不写入文件', (tester) async {
    final legacy = Directory(p.join(temp.path, 'legacy-cancel'))..createSync();
    const legacySource = '[general]\nname = "Legacy"\n';
    final pluginToml = File(p.join(legacy.path, 'plugin.toml'))
      ..writeAsStringSync(legacySource);
    final container = await pumpHarness(tester);
    container.read(fileProvider.notifier).setDirectory(legacy);
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('action-init')));
    await tester.pumpAndSettle();
    expect(find.text(I18nKey.projectMigrate.fallback), findsOneWidget);
    await tester.tap(find.byKey(const Key('project-cancel-button')));
    await tester.pumpAndSettle();

    expect(pluginToml.readAsStringSync(), legacySource);
    expect(File(p.join(legacy.path, 'project.toml')).existsSync(), isFalse);
    expect(File(p.join(legacy.path, '.gitignore')).existsSync(), isFalse);
    expect(File(p.join(legacy.path, '__main__.py')).existsSync(), isFalse);
    expect(container.read(fileProvider)?.path, p.normalize(legacy.path));
  });
}
