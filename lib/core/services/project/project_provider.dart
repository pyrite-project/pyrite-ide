import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:pyrite_ide/core/i18n/i18n_key.dart';
import 'package:pyrite_ide/core/i18n/i18n_provider.dart';
import 'package:pyrite_ide/core/services/editor/editor_split.dart';
import 'package:pyrite_ide/core/services/file/file_provider.dart';
import 'package:pyrite_ide/core/services/logging/app_log.dart';
import 'package:pyrite_ide/core/services/message/ide_message.dart';

import 'private_path.dart';
import 'project_context.dart';

final projectProvider = FutureProvider<ProjectContext?>((ref) {
  final dir = ref.watch(fileProvider);
  if (dir == null) return null;
  // 监听根目录而不是文件本身，原子保存会替换文件。
  if (FileSystemEntity.isWatchSupported) {
    Timer? debounce;
    const manifests = {'project.toml', 'plugin.toml'};
    void onError(Object error) =>
        AppLog.d('project', '工作区无法监听，可手动刷新', error: error);
    try {
      final subscription = dir.watch().listen((event) {
        final destination = event is FileSystemMoveEvent
            ? event.destination
            : null;
        if (!manifests.contains(p.basename(event.path)) &&
            (destination == null ||
                !manifests.contains(p.basename(destination))) &&
            !event.isDirectory) {
          return;
        }
        debounce?.cancel();
        debounce = Timer(const Duration(milliseconds: 100), ref.invalidateSelf);
      }, onError: onError);
      ref.onDispose(() {
        debounce?.cancel();
        unawaited(subscription.cancel());
      });
    } on FileSystemException catch (error) {
      onError(error);
    }
  }
  return ProjectContext.load(dir);
});

/// 按打开的工作区去重。重新加载同一个错误不延长提示，修复后复发则重新提示。
final projectIssueNotificationsProvider = Provider<void>((ref) {
  (String, String)? lastIssue;
  ref.onDispose(() => lastIssue = null);
  ref.listen(projectProvider, (_, next) {
    if (next.isLoading) return;
    final project = next.asData?.value;
    final error = project?.error;
    if (project == null || error == null) {
      lastIssue = null;
      return;
    }
    final issue = (project.root, error);
    if (lastIssue == issue) return;
    lastIssue = issue;
    // 启动恢复时，项目结果可能在消息监听器首次构建前就已缓存。
    scheduleMicrotask(() {
      if (lastIssue != issue) return;
      ref
          .read(ideMessageProvider.notifier)
          .error(
            translateWithReplacements(ref, I18nKey.fileWorkspaceInvalid, {
              'reason': error,
            }),
          );
    });
  }, fireImmediately: true);
});

/// 工具栏和快捷键共用同一项能力判断，加载中不沿用上个项目的权限。
final canRunActiveScriptProvider = Provider<bool>((ref) {
  final tab = ref.watch(activeEditorTabProvider).value;
  if (tab == null || tab.type != 'file') return false;
  if (tab.isBoardFile == true) return true;
  if (isProjectPrivatePath(tab.filePath)) return false;
  final workspace = ref.watch(fileProvider);
  if (workspace == null || !p.isWithin(workspace.path, tab.filePath)) {
    return true;
  }
  return ref.watch(projectProvider).asData?.value?.canRunLocal(tab.filePath) ??
      false;
});
