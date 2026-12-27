import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:pyrite_ide/core/services/persistence/plugin_persistence.dart';
import 'package:pyrite_ide/core/services/project/private_path.dart';
import 'package:pyrite_ide/core/services/project/project_context.dart';

const String projectConfigFileName = 'project.toml';

const String pluginManifestFileName = 'plugin.toml';

const String pluginEntryFileName = '__main__.py';

const String mpyEntryFileName = 'main.py';

const String mpyLibraryDirName = 'lib';

const String mpyDefaultDeviceRoot = '.';

const String mpySrcDeviceRoot = 'src';

const String projectPrivateDirName = projectPrivateDirectoryName;

const String projectPrivateIgnoreRule = '/$projectPrivateDirName/';

enum ProjectChangeKind { createDirectory, createFile, appendFile }

class ProjectChange {
  const ProjectChange.createDirectory(this.relativePath)
    : kind = ProjectChangeKind.createDirectory,
      content = null,
      previousContent = null;

  const ProjectChange.createFile(this.relativePath, String this.content)
    : kind = ProjectChangeKind.createFile,
      previousContent = null;

  const ProjectChange.appendFile(
    this.relativePath, {
    required String this.previousContent,
    required String this.content,
  }) : kind = ProjectChangeKind.appendFile;

  final ProjectChangeKind kind;

  final String relativePath;

  final String? content;

  final String? previousContent;

  String absolutePath(String rootPath) {
    if (relativePath == '.') return p.normalize(rootPath);
    return p.normalize(p.joinAll([rootPath, ...relativePath.split('/')]));
  }
}

class ProjectCreationPlan {
  const ProjectCreationPlan({
    required this.rootPath,
    required this.kind,
    required this.name,
    required this.deviceRoot,
    required this.changes,
    required this.preserved,
    required this.blockers,
  });

  final String rootPath;
  final ProjectKind kind;
  final String name;

  final String? deviceRoot;

  final List<ProjectChange> changes;

  final List<String> preserved;

  final List<String> blockers;

  bool get canApply => blockers.isEmpty;

  Iterable<String> get writeTargets => [
    for (final change in changes)
      if (change.kind != ProjectChangeKind.createDirectory)
        change.absolutePath(rootPath),
  ];
}

class ProjectCreationException implements Exception {
  const ProjectCreationException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 只生成变更预览。保留现有模板文件，已有项目清单则阻止初始化。
ProjectCreationPlan planProjectCreation({
  required String rootPath,
  required ProjectKind kind,
  required String name,
  String deviceRoot = mpyDefaultDeviceRoot,
}) {
  final trimmedName = name.trim();
  final normalizedRoot = rootPath.trim().isEmpty
      ? ''
      : p.normalize(p.absolute(rootPath));
  final changes = <ProjectChange>[];
  final preserved = <String>[];
  final blockers = <String>[];

  ProjectCreationPlan failed() => ProjectCreationPlan(
    rootPath: normalizedRoot,
    kind: kind,
    name: trimmedName,
    deviceRoot: kind == ProjectKind.mpy ? deviceRoot : null,
    changes: const [],
    preserved: const [],
    blockers: List.unmodifiable(blockers),
  );

  if (trimmedName.isEmpty) {
    blockers.add('项目名称不能为空');
  } else if (trimmedName == '.' ||
      trimmedName == '..' ||
      RegExp(r'[:/\\\x00-\x1f]').hasMatch(trimmedName)) {
    blockers.add('项目名称不能包含冒号、路径分隔符或控制字符');
  }
  if (rootPath.trim().isEmpty) {
    blockers.add('项目路径不能为空');
  } else if (!p.isAbsolute(rootPath.trim())) {
    blockers.add('项目路径必须是绝对路径：$rootPath');
  }
  if (isProjectPrivatePath(normalizedRoot)) blockers.add('不能在项目本地数据目录中创建项目');
  if (kind == ProjectKind.exp) {
    blockers.add('Exp 项目暂未开放');
  }
  if (kind == ProjectKind.mpy &&
      deviceRoot != mpyDefaultDeviceRoot &&
      deviceRoot != mpySrcDeviceRoot) {
    blockers.add('设备源码根仅支持项目根目录 (.) 或 src');
  }
  if (blockers.isNotEmpty) return failed();

  final rawRootType = FileSystemEntity.typeSync(
    normalizedRoot,
    followLinks: false,
  );
  if (rawRootType == FileSystemEntityType.link) {
    blockers.add('目标目录是符号链接，无法安全写入：$normalizedRoot');
    return failed();
  }
  if (rawRootType == FileSystemEntityType.notFound) {
    final parent = p.dirname(normalizedRoot);
    if (!Directory(parent).existsSync()) {
      blockers.add('项目位置不存在或不是文件夹：$parent');
      return failed();
    }
    changes.add(const ProjectChange.createDirectory('.'));
  } else if (!Directory(normalizedRoot).existsSync()) {
    blockers.add('目标路径已存在且不是文件夹：$normalizedRoot');
    return failed();
  }

  String absolute(String relativePath) {
    if (relativePath == '.') return normalizedRoot;
    return p.normalize(p.joinAll([normalizedRoot, ...relativePath.split('/')]));
  }

  void ensureDirectory(String relativePath) {
    final type = FileSystemEntity.typeSync(
      absolute(relativePath),
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound) {
      changes.add(ProjectChange.createDirectory(relativePath));
    } else if (type == FileSystemEntityType.directory) {
      preserved.add(relativePath);
    } else if (type == FileSystemEntityType.link) {
      blockers.add('$relativePath 是符号链接，无法安全写入');
    } else {
      blockers.add('$relativePath 已存在且不是文件夹');
    }
  }

  void addFile(String relativePath, String content) {
    final type = FileSystemEntity.typeSync(
      absolute(relativePath),
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound) {
      changes.add(ProjectChange.createFile(relativePath, content));
    } else if (type == FileSystemEntityType.directory) {
      blockers.add('$relativePath 已存在且不是文件');
    } else if (type == FileSystemEntityType.file) {
      preserved.add(relativePath);
    } else if (type == FileSystemEntityType.link) {
      blockers.add('$relativePath 是符号链接，无法安全初始化');
    } else {
      blockers.add('$relativePath 已存在且不是普通文件');
    }
  }

  final existingProjectConfig = File(absolute(projectConfigFileName));
  if (FileSystemEntity.typeSync(
        existingProjectConfig.path,
        followLinks: false,
      ) !=
      FileSystemEntityType.notFound) {
    blockers.add('已存在 $projectConfigFileName，不会覆盖已有项目清单');
    return failed();
  }

  if (kind != ProjectKind.plugin &&
      FileSystemEntity.typeSync(
            absolute(pluginManifestFileName),
            followLinks: false,
          ) !=
          FileSystemEntityType.notFound) {
    blockers.add('目录中已有 plugin.toml，只能初始化为插件项目');
    return failed();
  }

  switch (kind) {
    case ProjectKind.plain:
      break;
    case ProjectKind.mpy:
      addFile(
        projectConfigFileName,
        buildProjectManifestToml(
          kind: kind,
          name: trimmedName,
          deviceRoot: deviceRoot,
        ),
      );
      final prefix = deviceRoot == mpyDefaultDeviceRoot ? '' : '$deviceRoot/';
      if (prefix.isNotEmpty) ensureDirectory(deviceRoot);
      addFile('$prefix$mpyEntryFileName', buildMpyMainPy());
      ensureDirectory('$prefix$mpyLibraryDirName');
      break;
    case ProjectKind.plugin:
      addFile(
        projectConfigFileName,
        buildProjectManifestToml(kind: kind, name: trimmedName),
      );
      final pluginId = projectPluginId(trimmedName);
      final pluginToml = buildPluginManifestToml(
        name: trimmedName,
        pluginId: pluginId,
      );
      try {
        PluginTomlParser.parse(pluginToml);
      } catch (error) {
        blockers.add('插件模板校验失败：$error');
      }
      addFile(pluginManifestFileName, pluginToml);
      addFile(pluginEntryFileName, buildPluginMainPy());
      break;
    case ProjectKind.exp:
      break;
  }

  if (kind == ProjectKind.mpy || kind == ProjectKind.plugin) {
    final gitignorePath = absolute('.gitignore');
    final gitignoreType = FileSystemEntity.typeSync(
      gitignorePath,
      followLinks: false,
    );
    if (gitignoreType == FileSystemEntityType.notFound) {
      changes.add(
        const ProjectChange.createFile(
          '.gitignore',
          '$projectPrivateIgnoreRule\n',
        ),
      );
    } else if (gitignoreType == FileSystemEntityType.directory) {
      blockers.add('.gitignore 已存在且不是文件');
    } else if (gitignoreType == FileSystemEntityType.link) {
      blockers.add('.gitignore 是符号链接，无法安全写入');
    } else if (gitignoreType == FileSystemEntityType.file) {
      try {
        final existing = File(gitignorePath).readAsStringSync();
        if (!gitIgnoreHasProjectPrivateRule(existing)) {
          changes.add(
            ProjectChange.appendFile(
              '.gitignore',
              previousContent: existing,
              content: appendProjectPrivateIgnoreRule(existing),
            ),
          );
        }
      } catch (error) {
        blockers.add('无法读取 .gitignore：$error');
      }
    } else {
      blockers.add('.gitignore 已存在且不是普通文件');
    }
  }

  return ProjectCreationPlan(
    rootPath: normalizedRoot,
    kind: kind,
    name: trimmedName,
    deviceRoot: kind == ProjectKind.mpy ? deviceRoot : null,
    changes: List.unmodifiable(changes),
    preserved: List.unmodifiable(preserved),
    blockers: List.unmodifiable(blockers),
  );
}

/// 确认时复核文件系统，只允许减少预览中的写入，不能额外创建或改写文件。
Future<ProjectCreationPlan> applyProjectCreation(
  ProjectCreationPlan plan,
) async {
  if (plan.blockers.isNotEmpty) {
    throw ProjectCreationException(plan.blockers.join('\n'));
  }
  final fresh = planProjectCreation(
    rootPath: plan.rootPath,
    kind: plan.kind,
    name: plan.name,
    deviceRoot: plan.deviceRoot ?? mpyDefaultDeviceRoot,
  );
  if (!fresh.canApply) {
    throw ProjectCreationException(fresh.blockers.join('\n'));
  }
  final plannedChanges = {
    for (final change in plan.changes)
      '${change.kind.name}:${change.relativePath}': change,
  };
  for (final change in fresh.changes) {
    final key = '${change.kind.name}:${change.relativePath}';
    if (!plannedChanges.containsKey(key)) {
      throw ProjectCreationException(
        '预览后 ${change.relativePath} 发生变化，不会未经确认地重建或改写，请重新预览后再确认',
      );
    }
  }
  for (final change in fresh.changes) {
    final targetPath = change.absolutePath(fresh.rootPath);
    try {
      switch (change.kind) {
        case ProjectChangeKind.createDirectory:
          Directory(targetPath).createSync(recursive: true);
        case ProjectChangeKind.createFile:
          final file = File(targetPath);
          file.parent.createSync(recursive: true);
          file.createSync(exclusive: true);
          file.writeAsStringSync(change.content ?? '', flush: true);
        case ProjectChangeKind.appendFile:
          _appendProjectPrivateIgnoreRule(File(targetPath));
      }
    } on FileSystemException catch (error) {
      throw ProjectCreationException(
        '无法写入 ${change.relativePath}：${error.message}',
      );
    }
  }
  return fresh;
}

void _appendProjectPrivateIgnoreRule(File file) {
  final existing = file.readAsStringSync();
  final suffix = appendProjectPrivateIgnoreRule(
    existing,
  ).substring(existing.length);
  if (suffix.isNotEmpty) {
    file.writeAsStringSync(suffix, mode: FileMode.append, flush: true);
  }
}

String buildProjectManifestToml({
  required ProjectKind kind,
  required String name,
  String deviceRoot = mpyDefaultDeviceRoot,
}) {
  final buffer = StringBuffer()
    ..writeln('kind = ${_tomlString(kind.name)}')
    ..writeln('name = ${_tomlString(name)}');
  if (kind == ProjectKind.mpy) {
    buffer
      ..writeln()
      ..writeln('[device]')
      ..writeln('root = ${_tomlString(deviceRoot)}')
      ..writeln('entry = ${_tomlString(mpyEntryFileName)}');
  }
  return buffer.toString();
}

String buildPluginManifestToml({
  required String name,
  required String pluginId,
}) {
  final title = _tomlString(name);
  final id = _tomlString(pluginId);
  final viewId = _tomlString('$pluginId.main');
  return '''
manifest_version = 2
id = $id
name = $title
version = "0.1.0"
type = "ui"
protocol_version = 1
activation_events = [${_tomlString('onView:$pluginId.main')}]
permissions = ["ui.view"]
platforms = ["windows", "linux", "macos", "android"]

[[contributes.navigation_containers]]
id = $id
title = $title
icon = { material = "extension_outlined" }

[[contributes.views]]
id = $viewId
container = $id
title = $title
renderer = "native.form"
''';
}

String projectPluginId(String name) {
  var slug = name
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  if (slug.isEmpty) slug = 'my-plugin';
  if (RegExp(
    r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])$',
    caseSensitive: false,
  ).hasMatch(slug)) {
    slug = 'plugin-$slug';
  }
  return 'com.example.$slug';
}

String buildMpyMainPy() => '''
def main():
    print("Hello, MicroPython!")


if __name__ == "__main__":
    main()
''';

String buildPluginMainPy() => '''
def main():
    print("Plugin started.")


if __name__ == "__main__":
    main()
''';

bool gitIgnoreHasProjectPrivateRule(String content) {
  for (final rawLine in content.split(RegExp(r'\r\n|\r|\n')).reversed) {
    final line = rawLine.trimRight();
    if (line.startsWith('!')) return false;
    if (line == projectPrivateIgnoreRule ||
        line == '/$projectPrivateDirName' ||
        line == '$projectPrivateDirName/' ||
        line == projectPrivateDirName) {
      return true;
    }
  }
  return false;
}

String appendProjectPrivateIgnoreRule(String existing) {
  if (gitIgnoreHasProjectPrivateRule(existing)) return existing;
  final newline = existing.contains('\r\n') ? '\r\n' : '\n';
  final buffer = StringBuffer(existing);
  if (existing.isNotEmpty && !existing.endsWith('\n')) {
    buffer.write(newline);
  }
  buffer
    ..write(projectPrivateIgnoreRule)
    ..write(newline);
  return buffer.toString();
}

String _tomlString(String value) {
  final buffer = StringBuffer('"');
  for (final rune in value.runes) {
    switch (rune) {
      case 0x5c:
        buffer.write(r'\\');
      case 0x22:
        buffer.write(r'\"');
      case 0x08:
        buffer.write(r'\b');
      case 0x09:
        buffer.write(r'\t');
      case 0x0a:
        buffer.write(r'\n');
      case 0x0c:
        buffer.write(r'\f');
      case 0x0d:
        buffer.write(r'\r');
      default:
        if (rune < 0x20 || rune == 0x7f) {
          buffer.write('\\u${rune.toRadixString(16).padLeft(4, '0')}');
        } else {
          buffer.writeCharCode(rune);
        }
    }
  }
  buffer.write('"');
  return buffer.toString();
}
