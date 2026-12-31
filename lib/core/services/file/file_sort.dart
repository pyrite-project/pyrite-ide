/// `Directory.list` 和板端 `os.listdir` 都不保证顺序。
/// 文件树初次加载和增量更新时使用相同的排序规则。
library;

import 'package:path/path.dart' as path;
import 'package:pyrite_ide/core/models/settings.dart';

/// 板端按名称时混排文件夹与文件；按类型时文件夹优先，文件按扩展名分组。
int compareFileTreeEntries({
  required bool firstIsFolder,
  required String firstName,
  required bool secondIsFolder,
  required String secondName,
  FileSortMode mode = FileSortMode.byName,
}) {
  switch (mode) {
    case FileSortMode.byName:
      return _compareNames(firstName, secondName);
    case FileSortMode.byType:
      if (firstIsFolder != secondIsFolder) return firstIsFolder ? -1 : 1;
      if (firstIsFolder) return _compareNames(firstName, secondName);
      final byType = _extension(firstName).compareTo(_extension(secondName));
      if (byType != 0) return byType;
      return _compareNames(firstName, secondName);
  }
}

/// 本地每一级都先列文件夹，组内再按用户选择的 [mode] 排序。
int compareLocalFileTreeEntries({
  required bool firstIsFolder,
  required String firstName,
  required bool secondIsFolder,
  required String secondName,
  FileSortMode mode = FileSortMode.byName,
}) {
  if (firstIsFolder != secondIsFolder) return firstIsFolder ? -1 : 1;
  return compareFileTreeEntries(
    firstIsFolder: firstIsFolder,
    firstName: firstName,
    secondIsFolder: secondIsFolder,
    secondName: secondName,
    mode: mode,
  );
}

/// Names compare case-insensitively first so `Apple` and `apple` sit next to
/// each other on every platform; the case-sensitive comparison is only a
/// tie-breaker, which keeps the order stable for names that differ solely by
/// case.
int _compareNames(String first, String second) {
  final folded = first.toLowerCase().compareTo(second.toLowerCase());
  if (folded != 0) return folded;
  return first.compareTo(second);
}

/// The lowercase extension including its dot, or an empty string.
///
/// Extensionless files therefore sort before `.py`/`.txt`, which keeps the
/// `README`-style files at the head of the file group instead of scattering
/// them between extensions.
String _extension(String name) => path.extension(name).toLowerCase();
