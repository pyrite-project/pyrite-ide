import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:pyrite_ide/core/services/editor/editor_split.dart';
import 'package:pyrite_ide/core/services/file/file_provider.dart';
import 'package:pyrite_ide/core/services/logging/app_log.dart';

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
