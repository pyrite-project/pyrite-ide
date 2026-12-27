import 'dart:convert';
import 'dart:io';

import 'package:git2dart/git2dart.dart';
import 'package:path/path.dart' as p;
import 'package:pyrite_ide/core/services/logging/app_log.dart';

import 'private_path.dart';
import 'project_context.dart' show isUnlinkedChild;

/// 项目私有目录里的串口偏好文件。
const String projectDeviceFileName = 'device.json';

const int _maxPreferenceBytes = 64 * 1024;
const String _selfIgnoreRule = '*';
int _tempFileCounter = 0;

/// 保存串口偏好的结果。
enum ProjectDeviceSaveResult {
  /// 已原子写入并确认不被版本控制跟踪。
  saved,

  /// 记录或目录内忽略规则已被 Git 跟踪，未写入。
  tracked,

  /// 路径含链接、条目异常或无法确认忽略，未写入。
  unsafe,

  /// 本地偏好损坏、只读或目录缺失，未写入且不影响连接。
  failed,
}

/// 读写 `.pyrite/device.json` 中当前项目的 `lastSerialPort`。
///
/// 只更新 `lastSerialPort` 并保留已有 JSON 的其他字段；写入使用同目录临时
/// 文件加 rename；不修改 Git 索引，也不替调用方连接串口。
class ProjectDeviceStore {
  const ProjectDeviceStore();

  /// 读取记录的端口；无记录、格式损坏或路径不安全时返回 null，不创建文件。
  String? readLastSerialPort(String projectRoot) {
    try {
      final root = _normalizedRoot(projectRoot);
      if (root == null) return null;
      final dataDir = _dataDirectory(root);
      final devicePath = p.join(dataDir, projectDeviceFileName);
      if (!_isSafeDataDirectory(root, dataDir) ||
          !isUnlinkedChild(root, devicePath) ||
          !_isPlainFileOrMissing(devicePath)) {
        return null;
      }
      final file = File(devicePath);
      if (!file.existsSync() || file.lengthSync() > _maxPreferenceBytes) {
        return null;
      }
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return null;
      final value = decoded['lastSerialPort'];
      return value is String && value.isNotEmpty ? value : null;
    } catch (error) {
      AppLog.d('project', '读取串口偏好失败 root=$projectRoot', error: error);
      return null;
    }
  }

  /// 为 [projectRoot] 原子记录 [portPath]；保留已有 JSON 的其他字段，
  /// 文件损坏时保持原样。
  Future<ProjectDeviceSaveResult> saveLastSerialPort(
    String projectRoot,
    String portPath,
  ) async {
    try {
      final root = _normalizedRoot(projectRoot);
      if (root == null || portPath.isEmpty) {
        return ProjectDeviceSaveResult.failed;
      }
      if (!Directory(root).existsSync()) {
        return ProjectDeviceSaveResult.failed;
      }
      final dataDir = _dataDirectory(root);
      final devicePath = p.join(dataDir, projectDeviceFileName);
      final ignorePath = p.join(dataDir, '.gitignore');
      if (!_isSafeDataDirectory(root, dataDir) ||
          !_isPlainFileOrMissing(devicePath) ||
          !isUnlinkedChild(root, devicePath)) {
        return ProjectDeviceSaveResult.unsafe;
      }

      // 先合并出要写的内容；损坏的记录不能被覆盖。
      final encoded = _updatedPreferenceJson(devicePath, portPath);
      if (encoded == null) return ProjectDeviceSaveResult.failed;

      final gitRefusal = _ensureGitProtected(
        root: root,
        dataDir: dataDir,
        ignorePath: ignorePath,
      );
      if (gitRefusal != null) return gitRefusal;

      if (!_ensureDataDirectory(root, dataDir)) {
        return ProjectDeviceSaveResult.failed;
      }
      if (!_isSafeDataDirectory(root, dataDir) ||
          !isUnlinkedChild(root, devicePath) ||
          !_isPlainFileOrMissing(devicePath)) {
        return ProjectDeviceSaveResult.unsafe;
      }
      return _atomicWrite(File(devicePath), encoded)
          ? ProjectDeviceSaveResult.saved
          : ProjectDeviceSaveResult.failed;
    } catch (error) {
      AppLog.d('project', '保存串口偏好失败 root=$projectRoot', error: error);
      return ProjectDeviceSaveResult.failed;
    }
  }

  /// 合并 `lastSerialPort` 并序列化；已有文件损坏或不是 JSON 对象时返回 null。
  String? _updatedPreferenceJson(String devicePath, String portPath) {
    final type = FileSystemEntity.typeSync(devicePath, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      return jsonEncode({'lastSerialPort': portPath});
    }
    if (type != FileSystemEntityType.file) return null;
    final file = File(devicePath);
    if (file.lengthSync() > _maxPreferenceBytes) return null;
    final decoded = jsonDecode(file.readAsStringSync());
    if (decoded is! Map<String, dynamic>) return null;
    decoded['lastSerialPort'] = portPath;
    return jsonEncode(decoded);
  }

  /// 保证 Git 不会跟踪记录；不写根 `.gitignore`，也不改索引。
  ProjectDeviceSaveResult? _ensureGitProtected({
    required String root,
    required String dataDir,
    required String ignorePath,
  }) {
    final git = _discoverGit(root);
    if (git == null) {
      // 非 Git 项目也预置目录内规则，日后 git init 不会带上记录。
      if (_hasGitAncestor(root)) return ProjectDeviceSaveResult.unsafe;
      return _writeSelfIgnore(root, dataDir, ignorePath);
    }

    Repository? repo;
    Index? index;
    try {
      repo = Repository.open(git.gitDir);
      final relativeRoot = _relativeToWorkdir(repo.workdir, git.lookupRoot);
      if (relativeRoot == null) return ProjectDeviceSaveResult.unsafe;
      final relDir = _joinGitPath(relativeRoot, projectPrivateDirectoryName);
      final relDevice = _joinGitPath(relDir, projectDeviceFileName);
      final relIgnore = _joinGitPath(relDir, '.gitignore');
      index = repo.index;

      bool? isIgnored() {
        try {
          // 只查实际记录路径，不凭父目录被忽略来推断。
          return Ignore.pathIsIgnored(repo: repo!, path: relDevice);
        } catch (error) {
          AppLog.d('project', '无法检查 Git 忽略规则 $relDevice', error: error);
          return null;
        }
      }

      bool? isTracked(String path) {
        try {
          return index!.find(path);
        } catch (error) {
          AppLog.d('project', '无法检查 Git 索引 $path', error: error);
          return null;
        }
      }

      final ignored = isIgnored();
      if (ignored == null) return ProjectDeviceSaveResult.unsafe;
      final trackedDevice = isTracked(relDevice);
      if (trackedDevice == null) return ProjectDeviceSaveResult.unsafe;
      if (trackedDevice) return ProjectDeviceSaveResult.tracked;
      if (ignored) return null;

      final trackedIgnore = isTracked(relIgnore);
      if (trackedIgnore == null) return ProjectDeviceSaveResult.unsafe;
      if (trackedIgnore) return ProjectDeviceSaveResult.tracked;

      final writeResult = _writeSelfIgnore(root, dataDir, ignorePath);
      if (writeResult != null) return writeResult;
      return isIgnored() == true ? null : ProjectDeviceSaveResult.unsafe;
    } catch (error) {
      AppLog.d('project', '无法检查 Git 保护 $root', error: error);
      return ProjectDeviceSaveResult.unsafe;
    } finally {
      index?.free();
      repo?.free();
    }
  }

  /// 写入或补充 `.pyrite/.gitignore` 的自忽略规则；成功返回 null。
  ProjectDeviceSaveResult? _writeSelfIgnore(
    String root,
    String dataDir,
    String ignorePath,
  ) {
    if (!isUnlinkedChild(root, dataDir) ||
        !isUnlinkedChild(root, ignorePath) ||
        !_isPlainDirectoryOrMissing(dataDir) ||
        !_isPlainFileOrMissing(ignorePath)) {
      return ProjectDeviceSaveResult.unsafe;
    }
    if (!_ensureDataDirectory(root, dataDir)) {
      return ProjectDeviceSaveResult.failed;
    }
    if (!isUnlinkedChild(root, ignorePath) ||
        !_isPlainFileOrMissing(ignorePath)) {
      return ProjectDeviceSaveResult.unsafe;
    }
    try {
      final file = File(ignorePath);
      var content = '';
      if (FileSystemEntity.typeSync(ignorePath, followLinks: false) ==
          FileSystemEntityType.file) {
        content = file.readAsStringSync();
        if (_endsWithSelfIgnoreRule(content)) return null;
      }
      final buffer = StringBuffer(content);
      if (content.isNotEmpty && !content.endsWith('\n')) buffer.writeln();
      buffer.writeln(_selfIgnoreRule);
      return _atomicWrite(file, buffer.toString())
          ? null
          : ProjectDeviceSaveResult.failed;
    } catch (error) {
      AppLog.d('project', '无法写入目录内忽略规则 $ignorePath', error: error);
      return ProjectDeviceSaveResult.failed;
    }
  }

  bool _ensureDataDirectory(String root, String dataDir) {
    try {
      if (!Directory(dataDir).existsSync()) {
        Directory(dataDir).createSync(recursive: true);
      }
      return _isSafeDataDirectory(root, dataDir);
    } catch (error) {
      AppLog.d('project', '无法创建项目本地数据目录 $dataDir', error: error);
      return false;
    }
  }

  String? _normalizedRoot(String projectRoot) {
    if (projectRoot.trim().isEmpty) return null;
    return p.normalize(projectRoot);
  }

  String _dataDirectory(String root) =>
      p.join(root, projectPrivateDirectoryName);

  bool _isSafeDataDirectory(String root, String dataDir) =>
      isUnlinkedChild(root, dataDir) && _isPlainDirectoryOrMissing(dataDir);

  bool _isPlainDirectoryOrMissing(String path) {
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    return type == FileSystemEntityType.directory ||
        type == FileSystemEntityType.notFound;
  }

  bool _isPlainFileOrMissing(String path) {
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    return type == FileSystemEntityType.file ||
        type == FileSystemEntityType.notFound;
  }

  _GitLocation? _discoverGit(String root) {
    try {
      return _GitLocation(Repository.discover(startPath: root), root);
    } catch (_) {
      // 通过链接打开的项目从真实路径再找一次。
    }
    final resolved = _resolvedDirectory(root);
    if (resolved != null && !p.equals(resolved, root)) {
      try {
        return _GitLocation(Repository.discover(startPath: resolved), resolved);
      } catch (_) {
        // 由下面的祖先检查兜底。
      }
    }
    return null;
  }

  bool _hasGitAncestor(String root) {
    var current = _resolvedDirectory(root) ?? p.normalize(root);
    while (true) {
      final type = FileSystemEntity.typeSync(
        p.join(current, '.git'),
        followLinks: false,
      );
      if (type != FileSystemEntityType.notFound) return true;
      final parentDir = p.dirname(current);
      if (parentDir == current) return false;
      current = parentDir;
    }
  }

  String? _resolvedDirectory(String path) {
    try {
      final resolved = Directory(path).resolveSymbolicLinksSync();
      return p.normalize(resolved);
    } on FileSystemException {
      return null;
    }
  }

  /// 项目根相对仓库 workdir 的 `/` 路径；项目根即 workdir 时为空。
  String? _relativeToWorkdir(String rawWorkdir, String root) {
    if (rawWorkdir.isEmpty) return null;
    final workdir = p.normalize(rawWorkdir);
    final relative = _relativeWithin(workdir, root);
    if (relative != null) return relative;
    final resolvedWorkdir = _resolvedDirectory(workdir);
    final resolvedRoot = _resolvedDirectory(root);
    if (resolvedWorkdir == null || resolvedRoot == null) return null;
    return _relativeWithin(resolvedWorkdir, resolvedRoot);
  }

  String? _relativeWithin(String workdir, String root) {
    String? relative;
    if (p.equals(workdir, root)) {
      relative = '';
    } else if (p.isWithin(workdir, root)) {
      relative = p.relative(root, from: workdir);
    }
    if (relative == null) return null;
    return relative.replaceAll('\\', '/');
  }

  String _joinGitPath(String relativeRoot, String name) =>
      relativeRoot.isEmpty ? name : '$relativeRoot/$name';

  bool _endsWithSelfIgnoreRule(String content) {
    for (final line in const LineSplitter().convert(content).reversed) {
      final trimmed = line.trim();
      if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
      return trimmed == _selfIgnoreRule;
    }
    return false;
  }

  /// 同目录独占创建临时文件，写完 flush 后 rename 覆盖目标。
  bool _atomicWrite(File target, String contents) {
    final directory = target.parent;
    final base = p.basename(target.path);
    File? temp;
    for (var attempt = 0; attempt < 4; attempt++) {
      final candidate = File(
        p.join(directory.path, '.$base.$pid.${_tempFileCounter++}.tmp'),
      );
      try {
        candidate.createSync(exclusive: true);
        temp = candidate;
        break;
      } on FileSystemException catch (error) {
        if (attempt == 3) {
          AppLog.d('project', '无法创建临时文件 ${candidate.path}', error: error);
          return false;
        }
      }
    }
    if (temp == null) return false;
    try {
      temp.writeAsStringSync(contents, flush: true);
      temp.renameSync(target.path);
      return true;
    } catch (error) {
      AppLog.d('project', '写入 ${target.path} 失败', error: error);
      try {
        if (temp.existsSync()) temp.deleteSync();
      } on FileSystemException {
        // 原文件尚未被替换。
      }
      return false;
    }
  }
}

class _GitLocation {
  const _GitLocation(this.gitDir, this.lookupRoot);

  final String gitDir;
  final String lookupRoot;
}
