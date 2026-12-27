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

void main() {
  testWidgets('命令面板提供项目操作并按工作区启用', (tester) async {
    final temp = Directory.systemTemp.createTempSync('project_palette_test_');
    addTearDown(() {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });
    final container = ProviderContainer(
      overrides: [
        projectProvider.overrideWith(
          (_) => ProjectContext(
            root: temp.path,
            kind: ProjectKind.plain,
            name: 'plain',
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    late List<PaletteEntry> entries;

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          builder: (context, child) => ResponsiveBreakpoints.builder(
            child: child ?? const SizedBox.shrink(),
            breakpoints: const [
              Breakpoint(start: 0, end: 599, name: MOBILE),
              Breakpoint(start: 600, end: 839, name: TABLET),
              Breakpoint(start: 840, end: double.infinity, name: DESKTOP),
            ],
          ),
          home: Consumer(
            builder: (context, ref, _) {
              entries = buildBuiltinPaletteEntries(context, ref);
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    PaletteEntry byId(String id) =>
        entries.singleWhere((entry) => entry.id == id);

    expect(
      byId('builtin.project.new').title,
      I18nKey.fileWorkspaceNew.fallback,
    );
    expect(byId('builtin.project.new').enabled, isTrue);
    expect(
      byId('builtin.project.initialize').title,
      I18nKey.fileWorkspaceInit.fallback,
    );
    expect(byId('builtin.project.initialize').enabled, isFalse);
    expect(
      byId('builtin.project.close').title,
      I18nKey.fileWorkspaceClose.fallback,
    );
    expect(byId('builtin.project.close').enabled, isFalse);

    container.read(fileProvider.notifier).setDirectory(temp);
    await tester.pump();

    expect(byId('builtin.project.initialize').enabled, isTrue);
    expect(byId('builtin.project.close').enabled, isTrue);
  });

  testWidgets('欢迎页窄屏显示新建项目与初始化入口且不溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final container = ProviderContainer();
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: EditorWelcome())),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final newProject = find.text(I18nKey.fileWorkspaceNew.fallback);
    final initialize = find.text(I18nKey.fileWorkspaceInit.fallback);
    expect(newProject, findsOneWidget);
    expect(initialize, findsOneWidget);
    final initButton = tester.widget<OutlinedButton>(
      find.ancestor(
        of: initialize,
        matching: find.byWidgetPredicate((widget) => widget is OutlinedButton),
      ),
    );
    expect(initButton.onPressed, isNull);

    await tester.ensureVisible(newProject);
    await tester.tap(newProject);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('project-creation-dialog')), findsOneWidget);
    await tester.tap(find.byKey(const Key('project-cancel-button')));
    await tester.pumpAndSettle();
  });

  testWidgets('欢迎页有工作区时初始化入口可用', (tester) async {
    final temp = Directory.systemTemp.createTempSync('project_welcome_test_');
    addTearDown(() {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });
    final container = ProviderContainer(
      overrides: [
        projectProvider.overrideWith(
          (_) => ProjectContext(
            root: temp.path,
            kind: ProjectKind.plain,
            name: 'plain',
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    container.read(fileProvider.notifier).setDirectory(temp);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: EditorWelcome())),
      ),
    );
    await tester.pumpAndSettle();

    final initialize = find.text(I18nKey.fileWorkspaceInit.fallback);
    await tester.ensureVisible(initialize);
    final initButton = tester.widget<OutlinedButton>(
      find.ancestor(
        of: initialize,
        matching: find.byWidgetPredicate((widget) => widget is OutlinedButton),
      ),
    );
    expect(initButton.onPressed, isNotNull);

    await tester.tap(initialize);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('project-creation-dialog')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('project-creation-dialog')),
        matching: find.text(I18nKey.fileWorkspaceInit.fallback),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('project-cancel-button')));
    await tester.pumpAndSettle();
  });

  testWidgets('文件菜单包含项目操作并在无工作区时禁用初始化与关闭', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: AppActionBar())),
      ),
    );
    await tester.tap(find.text(I18nKey.menuFile.fallback));
    await tester.pumpAndSettle();

    final newItem = tester.widget<MenuItemButton>(
      find.ancestor(
        of: find.text(I18nKey.fileWorkspaceNew.fallback),
        matching: find.byType(MenuItemButton),
      ),
    );
    final initItem = tester.widget<MenuItemButton>(
      find.ancestor(
        of: find.text(I18nKey.fileWorkspaceInit.fallback),
        matching: find.byType(MenuItemButton),
      ),
    );
    final closeItem = tester.widget<MenuItemButton>(
      find.ancestor(
        of: find.text(I18nKey.fileWorkspaceClose.fallback),
        matching: find.byType(MenuItemButton),
      ),
    );
    expect(newItem.onPressed, isNotNull);
    expect(initItem.onPressed, isNull);
    expect(closeItem.onPressed, isNull);
  });

  testWidgets('标题栏 Ctrl+Shift+N 打开新建项目对话框', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: UseTitleBar())),
      ),
    );
    await tester.pump();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('project-creation-dialog')), findsOneWidget);
    await tester.tap(find.byKey(const Key('project-cancel-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('project-creation-dialog')), findsNothing);
  }, skip: Platform.isMacOS);

  testWidgets('旧插件目录在欢迎页、菜单与命令面板提供迁移', (tester) async {
    final temp = Directory.systemTemp.createTempSync('project_legacy_test_');
    addTearDown(() {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });
    final container = ProviderContainer(
      overrides: [
        projectProvider.overrideWith(
          (_) => ProjectContext(
            root: temp.path,
            kind: ProjectKind.plugin,
            name: 'legacy',
            legacyPlugin: true,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    container.read(fileProvider.notifier).setDirectory(temp);

    late List<PaletteEntry> entries;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          builder: (context, child) => ResponsiveBreakpoints.builder(
            child: child ?? const SizedBox.shrink(),
            breakpoints: const [
              Breakpoint(start: 0, end: 599, name: MOBILE),
              Breakpoint(start: 600, end: 839, name: TABLET),
              Breakpoint(start: 840, end: double.infinity, name: DESKTOP),
            ],
          ),
          home: Consumer(
            builder: (context, ref, _) {
              entries = buildBuiltinPaletteEntries(context, ref);
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    expect(
      entries
          .singleWhere((entry) => entry.id == 'builtin.project.initialize')
          .enabled,
      isTrue,
    );

    expect(
      entries.singleWhere((e) => e.id == 'builtin.project.initialize').title,
      I18nKey.projectMigrate.fallback,
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: EditorWelcome())),
      ),
    );
    await tester.pumpAndSettle();
    final initialize = find.text(I18nKey.projectMigrate.fallback);
    await tester.ensureVisible(initialize);
    final initButton = tester.widget<OutlinedButton>(
      find.ancestor(
        of: initialize,
        matching: find.byWidgetPredicate((widget) => widget is OutlinedButton),
      ),
    );
    expect(initButton.onPressed, isNotNull);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: AppActionBar())),
      ),
    );
    await tester.tap(find.text(I18nKey.menuFile.fallback));
    await tester.pumpAndSettle();
    final initItem = tester.widget<MenuItemButton>(
      find.ancestor(
        of: find.text(I18nKey.projectMigrate.fallback),
        matching: find.byType(MenuItemButton),
      ),
    );
    expect(initItem.onPressed, isNotNull);
  });

  testWidgets('已初始化的 MPy 项目在欢迎页、菜单与命令面板禁用初始化', (tester) async {
    final temp = Directory.systemTemp.createTempSync('project_mpy_test_');
    addTearDown(() {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });
    final container = ProviderContainer(
      overrides: [
        projectProvider.overrideWith(
          (_) => ProjectContext(
            root: temp.path,
            kind: ProjectKind.mpy,
            name: 'car',
            deviceRoot: temp.path,
            entry: 'main.py',
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    container.read(fileProvider.notifier).setDirectory(temp);

    late List<PaletteEntry> entries;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          builder: (context, child) => ResponsiveBreakpoints.builder(
            child: child ?? const SizedBox.shrink(),
            breakpoints: const [
              Breakpoint(start: 0, end: 599, name: MOBILE),
              Breakpoint(start: 600, end: 839, name: TABLET),
              Breakpoint(start: 840, end: double.infinity, name: DESKTOP),
            ],
          ),
          home: Consumer(
            builder: (context, ref, _) {
              entries = buildBuiltinPaletteEntries(context, ref);
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    PaletteEntry byId(String id) =>
        entries.singleWhere((entry) => entry.id == id);
    expect(byId('builtin.project.initialize').enabled, isFalse);
    expect(byId('builtin.project.close').enabled, isTrue);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: EditorWelcome())),
      ),
    );
    await tester.pumpAndSettle();
    final initialize = find.text(I18nKey.fileWorkspaceInit.fallback);
    await tester.ensureVisible(initialize);
    final initButton = tester.widget<OutlinedButton>(
      find.ancestor(
        of: initialize,
        matching: find.byWidgetPredicate((widget) => widget is OutlinedButton),
      ),
    );
    expect(initButton.onPressed, isNull);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: AppActionBar())),
      ),
    );
    await tester.tap(find.text(I18nKey.menuFile.fallback));
    await tester.pumpAndSettle();
    final initItem = tester.widget<MenuItemButton>(
      find.ancestor(
        of: find.text(I18nKey.fileWorkspaceInit.fallback),
        matching: find.byType(MenuItemButton),
      ),
    );
    final closeItem = tester.widget<MenuItemButton>(
      find.ancestor(
        of: find.text(I18nKey.fileWorkspaceClose.fallback),
        matching: find.byType(MenuItemButton),
      ),
    );
    expect(initItem.onPressed, isNull);
    expect(closeItem.onPressed, isNotNull);
  });
}
