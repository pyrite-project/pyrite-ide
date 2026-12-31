import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:toml/toml.dart';

import 'private_path.dart';

enum ProjectKind { plain, mpy, plugin, exp }

/// 目录是工作区身份；设备映射只在设备操作中使用。
class ProjectContext {
  const ProjectContext({
    required this.root,
    required this.kind,
    required this.name,
    this.deviceRoot,
    this.entry,
    this.legacyPlugin = false,
    this.error,
  });

  final String root;
  final ProjectKind kind;
  final String name;
  final String? deviceRoot;
  final String? entry;
  final bool legacyPlugin;
  final String? error;

  bool get canSync =>
      error == null && (kind == ProjectKind.plain || kind == ProjectKind.mpy);
  String get manifestPath =>
      p.join(root, legacyPlugin ? 'plugin.toml' : 'project.toml');
  String get syncRoot => deviceRoot ?? root;
  String get deviceFolder => p.relative(syncRoot, from: root);

  bool canRunLocal(String file) {
    if (isProjectPrivatePath(file)) return false;
    if (!p.isWithin(root, file)) return true;
    if (!canSync) return false;
    if (kind == ProjectKind.plain) return true;
    return p.isWithin(syncRoot, file) &&
        p.extension(file).toLowerCase() == '.py';
  }

  bool isSafeScript(String file) =>
      canRunLocal(file) &&
      (kind != ProjectKind.mpy ||
          !p.isWithin(root, file) ||
          isUnlinkedChild(root, file));

  bool sameMapping(ProjectContext other) =>
      canSync &&
      other.canSync &&
      kind == other.kind &&
      p.equals(root, other.root) &&
      p.equals(syncRoot, other.syncRoot);

  static Future<ProjectContext> load(Directory directory) async {
    final root = p.normalize(directory.absolute.path);
    final fallback = p.basename(root);
    var legacy = false;
    ProjectContext invalid(String message) => ProjectContext(
      root: root,
      kind: ProjectKind.plain,
      name: fallback,
      error: message,
      legacyPlugin: legacy,
    );
    String manifestName() => legacy ? 'plugin.toml' : 'project.toml';
    try {
      if (!await directory.exists()) return invalid('工作区目录不可用');
      if (!isSafeLocalTransferPath(root)) return invalid('项目本地数据目录不支持设备操作');
      final file = File(p.join(root, 'project.toml'));
      final type = await FileSystemEntity.type(file.path, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        final plugin = File(p.join(root, 'plugin.toml'));
        final pluginType = await FileSystemEntity.type(
          plugin.path,
          followLinks: false,
        );
        legacy = pluginType != FileSystemEntityType.notFound;
        if (legacy) {
          if (pluginType != FileSystemEntityType.file) {
            return invalid('plugin.toml 必须是普通文件');
          }
          // 此处只检查 TOML 语法，插件字段和协议仍由安装器校验。
          TomlDocument.parse(await plugin.readAsString()).toMap();
        }
        return ProjectContext(
          root: root,
          name: fallback,
          kind: legacy ? ProjectKind.plugin : ProjectKind.plain,
          legacyPlugin: legacy,
        );
      }
      if (type != FileSystemEntityType.file) {
        return invalid('project.toml 必须是普通文件');
      }
      return await fromManifest(root, await file.readAsString());
    } on FileSystemException {
      return invalid('无法读取项目目录或 ${manifestName()}');
    } on TomlException {
      return invalid('${manifestName()} 格式错误，请检查 TOML 语法与重复字段');
    } on FormatException {
      return invalid('${manifestName()} 格式错误，请检查 TOML 语法');
    }
  }

  /// 保存设置前也按实际打开项目的规则校验，避免写入无效的设备映射。
  static Future<ProjectContext> fromManifest(
    String root,
    String sourceText,
  ) async {
    final fallback = p.basename(root);
    ProjectContext invalid(String message) => ProjectContext(
      root: root,
      kind: ProjectKind.plain,
      name: fallback,
      error: message,
    );
    final data = TomlDocument.parse(sourceText).toMap();
    final kind = switch (data['kind']) {
      'mpy' => ProjectKind.mpy,
      'plugin' => ProjectKind.plugin,
      'exp' => ProjectKind.exp,
      _ => null,
    };
    if (kind == null) return invalid('kind 必须是 mpy、plugin 或 exp');
    final name = data['name'] ?? fallback;
    if (name is! String) {
      return invalid('name 必须是字符串');
    }
    final displayName = name.trim().isEmpty ? fallback : name.trim();
    if (kind != ProjectKind.mpy) {
      return ProjectContext(root: root, kind: kind, name: displayName);
    }
    final device = data['device'] ?? const {};
    if (device is! Map) return invalid('device 必须是配置表');
    final folder = _relativePath(device['root'] ?? '.', allowRoot: true);
    final entry = _relativePath(device['entry'] ?? 'main.py');
    if (folder == null) return invalid('device.root 必须是工作区内的相对目录');
    if (entry == null) return invalid('device.entry 必须是设备目录内的相对文件路径');
    final source = p.normalize(p.join(root, folder));
    if (!await Directory(source).exists() || !isUnlinkedChild(root, source)) {
      return invalid('device.root 目录不存在或包含链接');
    }
    final script = p.join(source, entry);
    if (!isUnlinkedChild(source, script) || await Directory(script).exists()) {
      return invalid('device.entry 不是有效的设备文件路径');
    }
    return ProjectContext(
      root: root,
      kind: kind,
      name: displayName,
      deviceRoot: source,
      entry: entry,
    );
  }
}

String? _relativePath(Object? raw, {bool allowRoot = false}) {
  if (raw is! String ||
      raw.trim().isEmpty ||
      raw.contains(RegExp(r'[:\x00-\x1f]'))) {
    return null;
  }
  final path = raw.replaceAll('\\', '/');
  if (path.startsWith('/') ||
      path
          .toLowerCase()
          .split('/')
          .any((part) => part == '..' || part == '.git') ||
      isProjectPrivatePath(path)) {
    return null;
  }
  final normalized = p.normalize(p.joinAll(path.split('/')));
  return !allowRoot && (normalized == '.' || path.endsWith('/'))
      ? null
      : normalized;
}

/// 也检查不存在的下载目标的父目录，避免写入经过链接的路径。
bool isUnlinkedChild(String root, String target) {
  if (p.equals(root, target)) return true;
  if (!p.isWithin(root, target)) return false;
  var current = root;
  for (final component in p.split(p.relative(target, from: root))) {
    current = p.join(current, component);
    if (FileSystemEntity.isLinkSync(current)) return false;
  }
  return true;
}
