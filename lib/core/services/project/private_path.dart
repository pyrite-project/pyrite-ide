import 'dart:io';

import 'package:path/path.dart' as p;

/// 仅用于设备偏好等不参与版本管理的本地状态。
const String projectPrivateDirectoryName = '.pyrite';

final String _privateSegment = projectPrivateDirectoryName.toLowerCase();

/// 按完整路径段匹配，同时兼容两种分隔符和大小写不敏感的文件系统。
bool isProjectPrivatePath(String path) {
  if (path.isEmpty) return false;
  for (final segment in path.replaceAll('\\', '/').split('/')) {
    if (segment.toLowerCase() == _privateSegment) return true;
  }
  return false;
}

/// 除了显式私有路径，也排除通过链接指向私有目录的本地传输路径。
bool isSafeLocalTransferPath(String path) {
  if (path.isEmpty || isProjectPrivatePath(path)) return false;
  final resolved = _resolveExistingPrefix(path);
  if (resolved == null) return false;
  return !isProjectPrivatePath(resolved);
}

/// 目标可能尚未创建，先解析最深的已有祖先；无法解析时拒绝传输。
String? _resolveExistingPrefix(String path) {
  var current = path;
  final missing = <String>[];
  while (true) {
    final type = FileSystemEntity.typeSync(current, followLinks: false);
    if (type != FileSystemEntityType.notFound) {
      try {
        final resolved = File(current).resolveSymbolicLinksSync();
        if (missing.isEmpty) return resolved;
        return p.joinAll([resolved, ...missing.reversed]);
      } on FileSystemException {
        return null;
      } on UnsupportedError {
        return null;
      }
    }
    final parent = p.dirname(current);
    if (parent == current) return null;
    missing.add(p.basename(current));
    current = parent;
  }
}
