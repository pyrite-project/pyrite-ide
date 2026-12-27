import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:pyrite_ide/core/sdk/plugin_manifest.dart';
import 'package:pyrite_ide/core/services/persistence/plugin_persistence.dart';
import 'package:toml/toml.dart';

import 'plugin_details.dart';
import 'project_context.dart';
import 'project_creation.dart';
import 'toml_settings.dart';

/// 保留弹窗打开时的文件快照，不把表单当成整份清单的来源。
class ProjectSettings {
  ProjectSettings._(this.project, this.plugin, this._sources, this._directory);

  final ProjectContext project;
  final PluginDetails? plugin;
  final Map<String, String> _sources;
  final String _directory;

  factory ProjectSettings.load(ProjectContext project) {
    if (project.error != null || project.kind == ProjectKind.plain) {
      throw const FormatException('当前目录没有可编辑的项目配置');
    }
    final directory = Directory(project.root).resolveSymbolicLinksSync();
    final sources = <String, String>{};
    if (!project.legacyPlugin) {
      final source = _readFile(project.manifestPath);
      final data = TomlDocument.parse(source).toMap();
      final name = data['name'];
      final title = name is String && name.trim().isNotEmpty
          ? name.trim()
          : p.basename(project.root);
      if (data['kind'] != project.kind.name || title != project.name) {
        throw const FormatException('项目配置已更改，请重新打开设置');
      }
      sources[projectConfigFileName] = source;
    }
    PluginDetails? plugin;
    if (project.kind == ProjectKind.plugin) {
      try {
        final text = _readFile(p.join(project.root, pluginManifestFileName));
        plugin = PluginDetails.parse(text);
        sources[pluginManifestFileName] = text;
      } on Exception {
        // 有独立项目清单时，插件声明缺失或损坏不应妨碍更改项目名。
        if (project.legacyPlugin) rethrow;
      }
    }
    return ProjectSettings._(project, plugin, sources, directory);
  }

  /// 旧式目录没有项目名，只有迁移才会创建独立的项目清单。
  Future<Map<String, String>> save({
    String? name,
    String? deviceRoot,
    String? entry,
    String? pluginName,
    String? pluginId,
    String? version,
    required void Function(Iterable<String> paths) checkBeforeWrite,
  }) async {
    final updates = <String, String>{};
    void update(String file, String key, String? input, String? previous) {
      if (input == null || input.trim() == previous) return;
      final value = input.trim();
      if (value.isEmpty || RegExp(r'[\x00-\x1f\x7f]').hasMatch(value)) {
        throw FormatException('$key 不能为空或包含控制字符');
      }
      final source = updates[file] ?? _sources[file];
      if (source == null) throw FormatException('无法读取 $file');
      updates[file] = updateTomlString(source, key, value);
    }

    if (!project.legacyPlugin) {
      update(projectConfigFileName, 'name', name, project.name);
    }
    if (project.kind == ProjectKind.mpy) {
      update(
        projectConfigFileName,
        'device.root',
        deviceRoot,
        project.deviceFolder,
      );
      update(projectConfigFileName, 'device.entry', entry, project.entry);
    }
    final details = plugin;
    if (details != null) {
      final prefix = details.inGeneral ? 'general.' : '';
      if (pluginId != null &&
          pluginId.trim() != details.id &&
          !PluginManifestValidator.isValidPluginId(pluginId.trim())) {
        throw const FormatException(
          '插件 ID 无效，请使用字母或数字开头的标识，例如 com.example.demo',
        );
      }
      update(pluginManifestFileName, '${prefix}name', pluginName, details.name);
      update(pluginManifestFileName, '${prefix}id', pluginId, details.id);
      if (details.isV2 &&
          pluginId != null &&
          pluginId.trim() != details.id &&
          details.id.isNotEmpty) {
        updates[pluginManifestFileName] = renamePluginNamespace(
          updates[pluginManifestFileName]!,
          details.id,
          pluginId.trim(),
        );
      }
      update(
        pluginManifestFileName,
        '${prefix}version',
        version,
        details.version,
      );
    }
    if (updates.isEmpty) return const {};
    final config = updates[projectConfigFileName];
    if (config != null) {
      final candidate = await ProjectContext.fromManifest(project.root, config);
      if (candidate.error != null) throw FormatException(candidate.error!);
      if (candidate.kind != project.kind) {
        throw const FormatException('项目类型已更改，请重新打开设置');
      }
    }
    final manifest = updates[pluginManifestFileName];
    if (manifest != null) {
      if (details!.isV2) {
        PluginTomlParser.parse(manifest);
      } else {
        // 旧声明只验证原有格式，不能把编辑元信息变成隐式升级。
        final parsed = PluginDetails.parse(manifest);
        if (parsed.id.isEmpty || parsed.version.isEmpty) {
          throw const FormatException('请填写插件 ID 和版本');
        }
      }
    }
    final writes = {
      for (final item in updates.entries)
        p.join(project.root, item.key): item.value,
    };
    checkBeforeWrite(writes.keys);
    if (Directory(project.root).resolveSymbolicLinksSync() != _directory ||
        (project.legacyPlugin &&
            FileSystemEntity.typeSync(
                  p.join(project.root, projectConfigFileName),
                  followLinks: false,
                ) !=
                FileSystemEntityType.notFound)) {
      throw const FormatException('项目目录已更改，请重新打开设置');
    }
    // 即使只编辑插件信息，项目类型和归属也取决于打开设置时的项目清单。
    if (config == null &&
        !project.legacyPlugin &&
        _readFile(project.manifestPath) != _sources[projectConfigFileName]) {
      throw const FormatException('项目配置已更改，请重新打开设置');
    }
    final originals = {
      for (final path in writes.keys) path: _sources[p.basename(path)]!,
    };
    _replaceFiles(project.root, originals, writes);
    return writes;
  }
}

String _readFile(String path) {
  if (FileSystemEntity.typeSync(path, followLinks: false) !=
      FileSystemEntityType.file) {
    throw FormatException('${p.basename(path)} 不存在或不是普通文件');
  }
  return File(path).readAsStringSync();
}

/// 两份清单先一起校验并暂存。单文件通过同盘重命名替换；若第二份替换失败，
/// 只撤回本次仍未被外部改动的第一份。不同文件之间没有系统级原子提交。
void _replaceFiles(
  String root,
  Map<String, String> originals,
  Map<String, String> writes,
) {
  void check(String path) {
    if (_readFile(path) != originals[path]) {
      throw FormatException('${p.basename(path)} 已在外部更改，请重新打开设置');
    }
  }

  for (final path in writes.keys) {
    check(path);
    if (!Platform.isWindows && (File(path).statSync().mode & 0x92) == 0) {
      throw FormatException('${p.basename(path)} 是只读文件');
    }
  }
  final temp = Directory(root).createTempSync('.project-settings-');
  final staged = <String, File>{};
  final replaced = <String>[];
  try {
    for (final item in writes.entries) {
      final file = File(
        item.key,
      ).copySync(p.join(temp.path, p.basename(item.key)));
      file.writeAsStringSync(item.value, flush: true);
      staged[item.key] = file;
    }
    for (final path in writes.keys) {
      check(path);
      staged[path]!.renameSync(path);
      replaced.add(path);
    }
  } on Object {
    for (final path in replaced) {
      if (_readFile(path) == writes[path]) {
        final restore = File(
          path,
        ).copySync(p.join(temp.path, p.basename(path)));
        restore.writeAsStringSync(originals[path]!, flush: true);
        restore.renameSync(path);
      }
    }
    rethrow;
  } finally {
    temp.deleteSync(recursive: true);
  }
}
