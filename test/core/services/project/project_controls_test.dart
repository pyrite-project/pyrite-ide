import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pyrite_ide/core/models/editor.dart';
import 'package:pyrite_ide/core/services/editor/editor_split.dart';
import 'package:pyrite_ide/core/services/file/file_provider.dart';
import 'package:pyrite_ide/core/services/project/project_context.dart';
import 'package:pyrite_ide/core/services/project/project_provider.dart';
import 'package:pyrite_ide/core/services/serial/active_device_provider.dart';
import 'package:pyrite_ide/pages/file/file_page.dart';
import 'package:tabbed_view/tabbed_view.dart'
    show TabData, TabbedViewController;

void main() {
  final root = Directory('car').absolute;
  final deviceRoot = p.join(root.path, 'src');
  final mpy = ProjectContext(
    root: root.path,
    kind: ProjectKind.mpy,
    name: '小车',
    deviceRoot: deviceRoot,
    entry: 'main.py',
  );
  final plugin = ProjectContext(
    root: root.path,
    kind: ProjectKind.plugin,
    name: '扩展',
  );

  test('试跑只允许设备子树、板端文件及外部独立文件', () async {
    for (final (file, board, project, allowed) in [
      ('src/main.py', false, mpy, true),
      ('tools/build.py', false, mpy, false),
      ('src/main.py', false, plugin, false),
      ('src/main.py', true, plugin, true),
      ('../standalone.py', false, plugin, true),
      ('src/.pyrite/main.py', false, mpy, false),
    ]) {
      final tab = TabData(
        text: file,
        value: TabDataValue(
          type: 'file',
          filePath: p.normalize(p.join(root.path, file)),
          isBoardFile: board,
        ),
      );
      final group = TabbedViewController([tab]);
      final container = ProviderContainer(
        overrides: [
          activeEditorTabProvider.overrideWithValue(
            ActiveEditorTab(group, tab),
          ),
          projectProvider.overrideWith((_) => project),
        ],
      );
      addTearDown(group.dispose);
      addTearDown(container.dispose);
      container.read(fileProvider.notifier).setDirectory(root);
      await container.read(projectProvider.future);
      expect(container.read(canRunActiveScriptProvider), allowed, reason: file);
    }
  });

  for (final project in [mpy, plugin]) {
    testWidgets('窄屏项目菜单与同步权限：${project.kind}', (tester) async {
      final container = ProviderContainer(
        overrides: [
          deviceConnectedProvider.overrideWithValue(true),
          projectProvider.overrideWith((_) => project),
        ],
      );
      addTearDown(container.dispose);
      final files = container.read(fileProvider.notifier);
      files.setDirectory(root);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 300,
                child: Consumer(
                  builder: (context, ref, _) =>
                      const ProjectFiles().buildLocalFiles(context, ref),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(project.name), findsOneWidget);
      expect(find.byTooltip(project.name), findsNothing);
      expect(
        find.byIcon(
          project.kind == ProjectKind.mpy
              ? Icons.memory_outlined
              : Icons.extension_outlined,
        ),
        findsOneWidget,
      );
      final button = tester.widget<IconButton>(
        find.widgetWithIcon(IconButton, Icons.sync_alt),
      );
      expect(button.onPressed != null, project.canSync);
      await tester.tap(find.byTooltip('项目操作'));
      await tester.pumpAndSettle();
      expect(find.text('项目设置'), findsOneWidget);
      expect(find.text('复制项目路径'), findsOneWidget);
      expect(find.text('project.toml'), findsNothing);
      await tester.tap(find.text('关闭项目'));
      await tester.pumpAndSettle();
      expect(container.read(fileProvider), isNull);
      expect(find.text('新建项目'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
