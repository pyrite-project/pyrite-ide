import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;
import 'package:pyrite_ide/app/routes.dart';
import 'package:pyrite_ide/core/i18n/i18n_key.dart';
import 'package:pyrite_ide/core/i18n/i18n_provider.dart';
import 'package:pyrite_ide/core/services/file/file_provider.dart';
import 'package:pyrite_ide/core/services/file/local_tree.dart';
import 'package:pyrite_ide/core/services/message/ide_message.dart';
import 'package:pyrite_ide/core/services/project/project_context.dart';
import 'package:pyrite_ide/core/services/project/project_creation.dart';
import 'package:pyrite_ide/core/services/project/project_provider.dart';
import 'package:pyrite_ide/features/project/project_creation_dialog.dart';

String _defaultParentPath(Directory? workspace) {
  if (workspace != null) return p.dirname(workspace.path);
  final env = Platform.environment;
  return env['HOME'] ?? env['USERPROFILE'] ?? '';
}

bool canInitializeProject(WidgetRef ref) {
  final hasWorkspace = ref.watch(fileProvider) != null;
  if (!hasWorkspace) return false;
  final project = ref.watch(projectProvider).asData?.value;
  return project != null &&
      project.error == null &&
      (project.kind == ProjectKind.plain || project.legacyPlugin);
}

I18nKey initializeProjectLabel(WidgetRef ref) {
  final project = ref.watch(projectProvider).asData?.value;
  return project != null && project.error == null && project.legacyPlugin
      ? I18nKey.projectMigrate
      : I18nKey.fileWorkspaceInit;
}

Future<void> createProject(
  BuildContext context,
  WidgetRef ref, {
  bool initialize = false,
}) async {
  final workspace = ref.read(fileProvider);
  if (initialize && workspace == null) {
    if (context.mounted) {
      showIdeError(
        context,
        translateInContext(context, I18nKey.projectBlockerNoWorkspace),
      );
    }
    return;
  }
  final result = await showDialog<ProjectCreationPlan>(
    context: context,
    barrierDismissible: false,
    builder: (_) => ProjectCreationDialog(
      initialize: initialize,
      workspacePath: workspace?.path,
      initialParentPath: _defaultParentPath(workspace),
    ),
  );
  if (result == null || !context.mounted) return;

  ref.read(fileProvider.notifier).setDirectory(Directory(result.rootPath));
  unawaited(ref.read(localFileItemsProvider.notifier).buildRootFileListItems());
  ref.invalidate(projectProvider);
  if (!context.mounted) return;
  ref
      .read(ideMessageProvider.notifier)
      .success(
        translateInContextWithReplacements(
          context,
          result.migration
              ? I18nKey.projectMigrated
              : initialize
              ? I18nKey.projectInitialized
              : I18nKey.projectCreated,
          {'path': result.rootPath},
        ),
      );
  if (!initialize) {
    GoRouter.maybeOf(context)?.go(file);
  }
}

/// 只关闭工作区，保留所有标签及未保存的缓冲区。
void closeProject(WidgetRef ref) {
  ref.read(fileProvider.notifier).closeDirectory();
}
