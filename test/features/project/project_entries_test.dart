import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pyrite_ide/core/i18n/i18n_key.dart';
import 'package:pyrite_ide/core/services/file/file_provider.dart';
import 'package:pyrite_ide/core/services/project/project_context.dart';
import 'package:pyrite_ide/core/services/project/project_provider.dart';
import 'package:pyrite_ide/features/command_palette/builtin_entries.dart';
import 'package:pyrite_ide/features/command_palette/palette_entry.dart';
import 'package:pyrite_ide/features/window.dart';
import 'package:pyrite_ide/pages/editor/welcome.dart';
import 'package:responsive_framework/responsive_framework.dart';

ProviderContainer _workspace([ProjectKind? kind]) {
  if (kind == null) {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    return container;
  }
  final temp = Directory.systemTemp.createTempSync('project_entry_');
  addTearDown(() => temp.deleteSync(recursive: true));
  final container = ProviderContainer(
    overrides: [
      projectProvider.overrideWith(
        (_) => ProjectContext(
          root: temp.path,
          kind: kind,
          name: 'demo',
          legacyPlugin: kind == ProjectKind.plugin,
          deviceRoot: kind == ProjectKind.mpy ? temp.path : null,
          entry: kind == ProjectKind.mpy ? 'main.py' : null,
        ),
      ),
    ],
  );
  addTearDown(container.dispose);
  container.read(fileProvider.notifier).setDirectory(temp);
  return container;
}

Future<void> _pump(
  WidgetTester tester,
  ProviderContainer container,
  Widget body,
) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(home: Scaffold(body: body)),
    ),
  );
  await tester.pumpAndSettle();
}

Future<PaletteEntry Function(String)> _pumpPalette(
  WidgetTester tester,
  ProviderContainer container,
) async {
  late List<PaletteEntry> entries;
  await _pump(
    tester,
    container,
    ResponsiveBreakpoints.builder(
      breakpoints: const [
        Breakpoint(start: 0, end: 599, name: MOBILE),
        Breakpoint(start: 600, end: 839, name: TABLET),
        Breakpoint(start: 840, end: double.infinity, name: DESKTOP),
      ],
      child: Consumer(
        builder: (context, ref, _) {
          entries = buildBuiltinPaletteEntries(context, ref);
          return const SizedBox.shrink();
        },
      ),
    ),
  );
  return (id) => entries.singleWhere((e) => e.id == 'builtin.project.$id');
}

void main() {
  final dialog = find.byKey(const Key('project-creation-dialog'));
  final cancel = find.byKey(const Key('project-cancel-button'));
  final newProject = I18nKey.fileWorkspaceNew.fallback;
  final close = I18nKey.fileWorkspaceClose.fallback;

  testWidgets('项目上下文未更新时，命令面板仍随工作区关闭和重开切换可用性', (tester) async {
    final container = _workspace(ProjectKind.plain);
    final root = container.read(fileProvider)!;
    final files = container.read(fileProvider.notifier);
    final action = await _pumpPalette(tester, container);
    files.closeDirectory();
    await tester.pump();
    expect(action('initialize').enabled, isFalse);
    expect(action('close').enabled, isFalse);
    files.setDirectory(root);
    await tester.pump();
    expect(action('initialize').enabled, isTrue);
    expect(action('close').enabled, isTrue);
  });

  for (final (name, kind, initLabel, enabled) in [
    ('无工作区', null, I18nKey.fileWorkspaceInit, false),
    ('普通目录', ProjectKind.plain, I18nKey.fileWorkspaceInit, true),
    ('旧插件', ProjectKind.plugin, I18nKey.projectMigrate, true),
    ('MPy 项目', ProjectKind.mpy, I18nKey.fileWorkspaceInit, false),
  ]) {
    testWidgets('$name：欢迎页、文件菜单和命令面板显示对应的项目操作', (tester) async {
      final container = _workspace(kind);
      final action = await _pumpPalette(tester, container);
      expect(action('new').title, newProject);
      expect(action('new').enabled, isTrue);
      expect(action('initialize').title, initLabel.fallback);
      expect(action('initialize').enabled, enabled);
      expect(action('close').title, close);
      expect(action('close').enabled, kind != null);

      await _pump(tester, container, const EditorWelcome());
      final init = find.text(initLabel.fallback);
      await tester.ensureVisible(init);
      final button = tester.widget<OutlinedButton>(
        find.ancestor(
          of: init,
          matching: find.byWidgetPredicate(
            (widget) => widget is OutlinedButton,
          ),
        ),
      );
      expect(button.onPressed != null, enabled);

      await _pump(tester, container, const AppActionBar());
      await tester.tap(find.text(I18nKey.menuFile.fallback));
      await tester.pumpAndSettle();
      MenuItemButton item(String label) => tester.widget<MenuItemButton>(
        find.ancestor(
          of: find.text(label),
          matching: find.byType(MenuItemButton),
        ),
      );
      expect(item(newProject).onPressed, isNotNull);
      expect(item(initLabel.fallback).onPressed != null, enabled);
      expect(item(close).onPressed != null, kind != null);
    });
  }

  testWidgets('欢迎页窄屏显示项目入口且能打开新建对话框', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _pump(tester, _workspace(), const EditorWelcome());
    expect(tester.takeException(), isNull);
    expect(find.text(I18nKey.fileWorkspaceInit.fallback), findsOneWidget);
    await tester.ensureVisible(find.text(newProject));
    await tester.tap(find.text(newProject));
    await tester.pumpAndSettle();
    expect(dialog, findsOneWidget);
    await tester.tap(cancel);
    await tester.pumpAndSettle();
  });

  testWidgets('欢迎页能打开当前目录的初始化对话框', (tester) async {
    await _pump(tester, _workspace(ProjectKind.plain), const EditorWelcome());
    final initialize = find.text(I18nKey.fileWorkspaceInit.fallback);
    await tester.ensureVisible(initialize);
    await tester.tap(initialize);
    await tester.pumpAndSettle();
    expect(find.descendant(of: dialog, matching: initialize), findsOneWidget);
    await tester.tap(cancel);
    await tester.pumpAndSettle();
  });

  testWidgets('标题栏 Ctrl+Shift+N 打开新建项目对话框', (tester) async {
    await _pump(tester, _workspace(), const UseTitleBar());
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(dialog, findsOneWidget);
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
  }, skip: Platform.isMacOS);
}
