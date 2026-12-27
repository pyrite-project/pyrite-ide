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

Future<void> _expectWorkspace(
  WidgetTester tester,
  ProviderContainer container,
  String root,
  String source,
) async {
  expect(container.read(fileProvider)?.path, root);
  // 文件树异步刷新，已有工作区的旧列表可能非空。
  Set<String> fileNames() => container
      .read(localFileItemsProvider)
      .map((node) => node.data.name)
      .toSet();
  for (
    var i = 0;
    i < 100 && !fileNames().contains(projectConfigFileName);
    i++
  ) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(fileNames(), containsAll([projectConfigFileName, source]));
  // 等待成功提示消失。
  await tester.pump(const Duration(seconds: 4));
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
    await _expectWorkspace(tester, container, root, 'main.py');
    expect(find.text(root), findsOneWidget);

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
    await tester.pumpAndSettle();

    expect(container.read(fileProvider), isNull);
    expect(find.text('no-workspace'), findsOneWidget);
    final openTabs = allEditorTabs(container);
    expect(
      openTabs.where((entry) => editorTabValueOf(entry)?.filePath == draftPath),
      hasLength(1),
    );
    expect(editorTabValueOf(tab)?.isSaved, isFalse);
    expect(controller.text, 'draft content');
  });

  for (final (source, contents, title) in [
    ('main.py', '# existing script\n', I18nKey.fileWorkspaceInit),
    ('plugin.toml', '[general]\nname = "Legacy"\n', I18nKey.projectMigrate),
  ]) {
    testWidgets('含 $source 的目录进入${title.fallback}，确认后刷新当前文件树', (tester) async {
      File(p.join(temp.path, source)).writeAsStringSync(contents);
      final container = await pumpHarness(tester);
      container.read(fileProvider.notifier).setDirectory(temp);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('action-init')));
      await tester.pumpAndSettle();
      expect(find.text(title.fallback), findsWidgets);
      await tester.tap(find.byKey(const Key('project-confirm-button')));
      await tester.pumpAndSettle();
      await _expectWorkspace(tester, container, temp.path, source);
    });
  }
}
