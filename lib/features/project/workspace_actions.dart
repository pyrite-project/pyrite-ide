import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:pyrite_ide/core/i18n/i18n_key.dart';
import 'package:pyrite_ide/core/i18n/i18n_provider.dart';
import 'package:pyrite_ide/core/services/editor/tabbed_view_controller_provider.dart';
import 'package:pyrite_ide/core/services/file/file_provider.dart';
import 'package:pyrite_ide/core/services/file/local_tree.dart';
import 'package:pyrite_ide/core/services/message/ide_message.dart';
import 'package:pyrite_ide/core/services/project/project_context.dart';
import 'package:pyrite_ide/core/services/project/project_provider.dart';

import 'project_actions.dart';
import 'project_settings_dialog.dart';

enum _Action { settings, repair, initialize, copy, create, open, close }

class WorkspaceActions extends ConsumerWidget {
  const WorkspaceActions({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final workspace = ref.watch(fileProvider);
    if (workspace == null) return const SizedBox.shrink();
    final root = p.normalize(workspace.absolute.path);
    final project = ref.watch(projectProvider).asData?.value;
    final canInitialize = canInitializeProject(ref);
    final initializeLabel = initializeProjectLabel(ref);
    String tr(I18nKey key) => translateForWidget(ref, key);
    final title = project?.name.trim();
    final label = title == null || title.isEmpty ? p.basename(root) : title;
    final icon = switch (project?.kind) {
      ProjectKind.mpy => (
        Icons.memory_outlined,
        Colors.blue,
        I18nKey.projectKindMpy,
      ),
      ProjectKind.plugin => (
        Icons.extension_outlined,
        Colors.deepPurple,
        I18nKey.projectKindPlugin,
      ),
      ProjectKind.exp => (
        Icons.explore_outlined,
        Colors.teal,
        I18nKey.fileWorkspaceExp,
      ),
      ProjectKind.plain || null => null,
    };
    final theme = Theme.of(context);
    final actions = {
      if (project?.error != null) _Action.repair: tr(I18nKey.projectRepair),
      if (icon != null) _Action.settings: tr(I18nKey.projectSettings),
      if (canInitialize) _Action.initialize: tr(initializeLabel),
      _Action.copy: tr(I18nKey.projectCopyPath),
      _Action.create: tr(I18nKey.fileWorkspaceNew),
      _Action.open: tr(I18nKey.menuOpenFolder),
      _Action.close: tr(I18nKey.fileWorkspaceClose),
    };
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 12, end: 4),
      child: Row(
        children: [
          if (icon != null) ...[
            Icon(
              icon.$1,
              size: 18,
              semanticLabel: tr(icon.$3),
              color: theme.brightness == Brightness.dark
                  ? icon.$2.shade200
                  : icon.$2.shade700,
            ),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: InkWell(
              onTap: () => _showLocation(context, root, label),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 7),
                child: Text(
                  label,
                  key: const Key('workspace-name'),
                  style: theme.textTheme.labelLarge,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),
          PopupMenuButton<_Action>(
            tooltip: tr(I18nKey.fileWorkspaceMenu),
            iconSize: 18,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 168, maxWidth: 300),
            onSelected: (action) {
              if (!identical(workspace, ref.read(fileProvider))) return;
              if (action == _Action.settings ||
                  action == _Action.repair ||
                  action == _Action.initialize) {
                if (!identical(
                  project,
                  ref.read(projectProvider).asData?.value,
                )) {
                  showIdeWarning(
                    context,
                    translateInContext(context, I18nKey.projectSettingsChanged),
                  );
                  return;
                }
              }
              switch (action) {
                case _Action.settings:
                  showProjectSettings(context, project!);
                case _Action.repair:
                  _showRepair(context, ref, project!);
                case _Action.initialize:
                  createProject(context, ref, initialize: true);
                case _Action.copy:
                  _copyPath(context, root);
                case _Action.create:
                  createProject(context, ref);
                case _Action.open:
                  ref.read(localFileItemsProvider.notifier).openFolder();
                case _Action.close:
                  closeProject(ref);
              }
            },
            itemBuilder: (_) => [
              for (final item in actions.entries) ...[
                if (item.key == _Action.create) const PopupMenuDivider(),
                PopupMenuItem(value: item.key, child: Text(item.value)),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

Future<void> _copyPath(BuildContext context, String root) async {
  try {
    await Clipboard.setData(ClipboardData(text: root));
    if (context.mounted) {
      showIdeSuccess(
        context,
        translateInContext(context, I18nKey.projectPathCopied),
      );
    }
  } on Exception {
    if (context.mounted) {
      showIdeError(
        context,
        translateInContext(context, I18nKey.projectPathCopyFailed),
      );
    }
  }
}

Future<void> _showLocation(BuildContext context, String root, String label) =>
    showDialog<void>(
      context: context,
      builder: (dialog) => AlertDialog(
        scrollable: true,
        title: Text(label),
        content: SelectableText(root),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text(translateInContext(context, I18nKey.commonClose)),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(dialog);
              _copyPath(context, root);
            },
            child: Text(translateInContext(context, I18nKey.projectCopyPath)),
          ),
        ],
      ),
    );

Future<void> _showRepair(
  BuildContext context,
  WidgetRef ref,
  ProjectContext project,
) async {
  final path = project.manifestPath;
  bool canEdit() =>
      FileSystemEntity.typeSync(path, followLinks: false) ==
      FileSystemEntityType.file;
  String tr(I18nKey key) => translateInContext(context, key);
  final open = await showDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      scrollable: true,
      title: Text(tr(I18nKey.projectRepair)),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(project.error!),
          const SizedBox(height: 12),
          SelectableText(path),
          const SizedBox(height: 12),
          Text(tr(I18nKey.projectRepairHint)),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialog),
          child: Text(tr(I18nKey.commonClose)),
        ),
        if (canEdit())
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(tr(I18nKey.projectRepairInEditor)),
          ),
      ],
    ),
  );
  if (open == true &&
      context.mounted &&
      canEdit() &&
      identical(project, ref.read(projectProvider).asData?.value)) {
    await ref
        .read(tabbedViewControllerProvider.notifier)
        .openFile(context, file: File(path));
  }
}
