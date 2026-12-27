import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:pyrite_ide/core/services/project/project_context.dart';
import 'package:pyrite_ide/core/services/project/project_device_store.dart';
import 'package:pyrite_ide/core/services/project/project_provider.dart';

/// 读取和写入当前项目的串口偏好；测试可覆盖以避免真实文件。
final projectDeviceStoreProvider = Provider<ProjectDeviceStore>(
  (ref) => const ProjectDeviceStore(),
);

/// 有效的 MPy 项目才记住串口；plain 也会 `canSync`，但不是设备项目。
bool isMpyProjectContext(ProjectContext? project) =>
    project != null &&
    project.kind == ProjectKind.mpy &&
    project.error == null &&
    project.canSync;

/// 两个工作区路径是否指向同一项目目录（兼容尾部分隔符、大小写与链接）。
bool isSameProjectRoot(String? first, String? second) {
  if (first == null || second == null) return false;
  final a = p.normalize(first);
  final b = p.normalize(second);
  if (p.equals(a, b)) return true;
  try {
    return p.equals(
      Directory(a).resolveSymbolicLinksSync(),
      Directory(b).resolveSymbolicLinksSync(),
    );
  } on FileSystemException {
    return false;
  }
}

/// 当前 MPy 项目上次手动连接的串口；非 MPy 或没有可用记录时为 null。
final projectLastSerialPortProvider = Provider<String?>((ref) {
  final project = ref.watch(projectProvider).asData?.value;
  if (project == null || !isMpyProjectContext(project)) return null;
  return ref.watch(projectDeviceStoreProvider).readLastSerialPort(project.root);
});
