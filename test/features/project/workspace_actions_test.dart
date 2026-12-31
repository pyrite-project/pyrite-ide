import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pyrite_ide/core/i18n/i18n_key.dart';
import 'package:pyrite_ide/core/models/editor.dart';
import 'package:pyrite_ide/core/services/editor/tabbed_view_controller_provider.dart';
import 'package:pyrite_ide/core/services/file/file_provider.dart';
import 'package:pyrite_ide/core/services/message/ide_message.dart';
import 'package:pyrite_ide/core/services/project/project_context.dart';
import 'package:pyrite_ide/core/services/project/project_creation.dart';
import 'package:pyrite_ide/core/services/project/project_provider.dart';
import 'package:pyrite_ide/features/project/workspace_actions.dart';
import 'package:tabbed_view/tabbed_view.dart' show TabData;

void main() {
  late Directory root;
  late File config;
  late File plugin;
  late ProviderContainer container;
  final v2 = buildPluginManifestToml(name: '插件名', pluginId: 'com.example.demo');
  setUp(() {
    root = Directory.systemTemp.createTempSync('workspace_actions_');
    config = File(p.join(root.path, 'project.toml'));
    plugin = File(p.join(root.path, 'plugin.toml'));
  });
  tearDown(() => root.deleteSync(recursive: true));

  Future<void> mount(WidgetTester tester, {bool watchErrors = false}) async {
    final project = (await tester.runAsync(() => ProjectContext.load(root)))!;
    container = ProviderContainer(
      overrides: [projectProvider.overrideWith((_) => project)],
    );
    addTearDown(container.dispose);
    container.read(fileProvider.notifier).setDirectory(root);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) {
                if (watchErrors) ref.watch(projectIssueNotificationsProvider);
                return const SizedBox(width: 240, child: WorkspaceActions());
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> menu(WidgetTester tester) async {
    await tester.tap(find.byTooltip('项目操作'));
    await tester.pumpAndSettle();
  }

  Future<void> openSettings(WidgetTester tester) async {
    await menu(tester);
    await tester.tap(find.text('项目设置'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('project-settings-dialog')), findsOneWidget);
  }

  Future<void> edit(WidgetTester tester, I18nKey key, String text) async {
    final field = find.byKey(ValueKey(key));
    await tester.ensureVisible(field);
    await tester.enterText(field, text);
    await tester.pumpAndSettle();
  }

  Future<void> save(WidgetTester tester) async {
    await tester.tap(find.text('保存设置'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
    expect(tester.takeException(), isNull);
  }

  testWidgets('普通目录名称无悬浮提示或重复图标，点击可复制完整根路径', (tester) async {
    await mount(tester);
    final label = find.text(p.basename(root.path));
    expect(label, findsOneWidget);
    expect(find.byIcon(Icons.folder_outlined), findsNothing);
    expect(
      find.ancestor(of: label, matching: find.byType(Tooltip)),
      findsNothing,
    );
    expect(find.text(root.path), findsNothing);
    await tester.tap(label);
    await tester.pumpAndSettle();
    expect(find.text(root.path), findsOneWidget);
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = call.arguments['text'] as String;
        }
        return null;
      },
    );
    await tester.tap(find.text('复制项目路径'));
    await tester.pumpAndSettle();
    expect(copied, root.path);
    await tester.pump(const Duration(seconds: 3));
    await menu(tester);
    expect(find.text(I18nKey.fileWorkspaceInit.fallback), findsOneWidget);
    expect(find.text('项目设置'), findsNothing);
  });

  testWidgets('已损坏的项目启动时通过统一通道提示，栏中只保留目录名', (tester) async {
    config.writeAsStringSync('kind=');
    await mount(tester, watchErrors: true);
    expect(tester.takeException(), isNull);
    expect(
      container.read(ideMessageProvider).single.type,
      IdeMessageType.error,
    );
    await tester.pump(const Duration(seconds: 8));
    expect(container.read(ideMessageProvider), isEmpty);
    expect(find.textContaining('TOML'), findsNothing);
    expect(find.text(p.basename(root.path)), findsOneWidget);
    await menu(tester);
    expect(find.text('项目设置'), findsNothing);
    expect(find.text('初始化当前目录'), findsNothing);
    await tester.tap(find.text('修复项目配置'));
    await tester.pumpAndSettle();
    expect(find.textContaining('TOML'), findsOneWidget);
    expect(find.text('在编辑器中修复'), findsOneWidget);
  });

  testWidgets('Exploration 长项目名只占一行，保留专属图标，不提示未开放', (tester) async {
    final name = '探索项目' * 40;
    config.writeAsStringSync('kind="exp"\nname="$name"');
    await mount(tester);
    final label = tester.widget<Text>(find.text(name));
    expect(label.maxLines, 1);
    expect(label.overflow, TextOverflow.ellipsis);
    expect(find.byIcon(Icons.explore_outlined), findsOneWidget);
    await openSettings(tester);
    expect(find.text('Exploration'), findsOneWidget);
    expect(find.textContaining('暂未开放'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏编辑插件 ID 和版本，先阻止非法 ID，再保存并重新打开', (tester) async {
    tester.view.physicalSize = const Size(320, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    config.writeAsStringSync('kind="plugin"\nname="项目名"');
    plugin.writeAsStringSync(v2);
    await mount(tester);
    expect(find.text('项目名'), findsOneWidget);
    await openSettings(tester);
    await edit(tester, I18nKey.projectPluginId, '../bad');
    await save(tester);
    expect(find.textContaining('插件 ID 无效'), findsOneWidget);
    expect(plugin.readAsStringSync(), v2);
    await edit(tester, I18nKey.projectPluginId, 'org.example.updated');
    await edit(tester, I18nKey.pluginsDetailVersion, '1.3.1');
    await save(tester);
    expect(find.text('保存设置'), findsNothing);
    await openSettings(tester);
    expect(find.text('org.example.updated'), findsOneWidget);
    expect(find.text('1.3.1'), findsOneWidget);
    expect(find.text('插件名'), findsOneWidget);
    expect(config.readAsStringSync(), 'kind="plugin"\nname="项目名"');
    expect(tester.takeException(), isNull);
  });

  testWidgets('旧插件可修改原格式 ID 和版本，但不隐式迁移', (tester) async {
    plugin.writeAsStringSync(
      '[general]\nname="旧插件"\nid="legacy"\nversion="1.0.0"',
    );
    await mount(tester);
    expect(find.text(p.basename(root.path)), findsOneWidget);
    await menu(tester);
    expect(find.text(I18nKey.projectMigrate.fallback), findsOneWidget);
    expect(find.text('plugin.toml'), findsNothing);
    await tester.tap(find.text('项目设置'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey(I18nKey.projectNameLabel)), findsNothing);
    await edit(tester, I18nKey.projectPluginId, 'updated');
    await edit(tester, I18nKey.pluginsDetailVersion, '1.1.0');
    await save(tester);
    expect(
      plugin.readAsStringSync(),
      contains('id="updated"\nversion="1.1.0"'),
    );
    expect(config.existsSync(), isFalse);
  });

  testWidgets('未保存的清单阻止设置更新，取消不改文件', (tester) async {
    config.writeAsStringSync('kind="plugin"');
    plugin.writeAsStringSync(v2);
    await mount(tester);
    await openSettings(tester);
    await edit(tester, I18nKey.pluginsDetailVersion, '2.0.0');
    container
        .read(tabbedViewControllerProvider)
        .addTab(
          TabData(
            text: 'plugin.toml',
            value: TabDataValue(
              type: 'file',
              filePath: plugin.path,
              file: plugin,
              isSaved: false,
            ),
          ),
        );
    await save(tester);
    expect(find.textContaining('未保存'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(plugin.readAsStringSync(), v2);
    expect(config.readAsStringSync(), 'kind="plugin"');
  });
}
