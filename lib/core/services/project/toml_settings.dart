import 'package:flutter/foundation.dart' show listEquals;
import 'package:toml/toml.dart';

import 'project_creation.dart' show tomlString;

/// 对已经通过 TOML 解析的清单做局部替换，保留注释、换行和其他字段。
/// 路径按键名逐段对比：`"device".root` 等于 `device.root`，但 `"device.root"` 不等于它。
String updateTomlString(String source, String path, String value) {
  final target = path.split('.');
  final parent = target.sublist(0, target.length - 1);
  final newline = source.contains('\r\n') ? '\r\n' : '\n';
  final replacement = tomlString(value);
  var insertAt = 0;
  var insertKey = path;
  String replace(_Item item) {
    if (item.value is! TomlString) throw FormatException('$path 必须是字符串');
    return source.replaceRange(item.start, item.end, replacement);
  }

  for (final item in _expressions(source)) {
    if (item.value == null) {
      if (listEquals(item.path, parent)) {
        insertAt = item.end;
        insertKey = target.last;
      }
    } else if (listEquals(item.path, target)) {
      return replace(item);
    } else if (item.value is TomlInlineTable && listEquals(item.path, parent)) {
      for (final field in _children(source, item)) {
        if (listEquals(field.path, target)) return replace(field);
      }
      final comma = (item.value as TomlInlineTable).pairs.isEmpty ? '' : ', ';
      return source.replaceRange(
        item.end - 1,
        item.end - 1,
        '$comma${target.last} = $replacement',
      );
    }
  }
  final prefix = insertAt > 0 && source[insertAt - 1] != '\n' ? newline : '';
  return source.replaceRange(
    insertAt,
    insertAt,
    '$prefix$insertKey = $replacement$newline',
  );
}

/// v2 中贡献项必须使用插件 ID 作为命名空间。只改声明和显式引用，
/// 不对标题、描述、配置默认值、语言事件或源码做文本替换。
String renamePluginNamespace(String source, String oldId, String newId) {
  String rename(String id) => id == oldId || id.startsWith('$oldId.')
      ? '$newId${id.substring(oldId.length)}'
      : id;
  final result = StringBuffer();
  var offset = 0;
  void visit(_Item item) {
    final value = item.value;
    if (value is TomlString) {
      final text = value.value;
      final updated = switch (item.path) {
        [
          'contributes',
          'navigation_containers' || 'views' || 'commands' || 'configuration',
          'id',
        ] ||
        ['contributes', 'views', 'container'] ||
        ['contributes', 'menus', 'command' || 'view'] => rename(text),
        ['activation_events']
            when text.startsWith('onView:') || text.startsWith('onCommand:') =>
          '${text.split(':').first}:${rename(text.substring(text.indexOf(':') + 1))}',
        _ => text,
      };
      if (updated != text) {
        result
          ..write(source.substring(offset, item.start))
          ..write(tomlString(updated));
        offset = item.end;
      }
    } else if (value is TomlArray || value is TomlInlineTable) {
      for (final child in _children(source, item)) {
        visit(child);
      }
    }
  }

  for (final item in _expressions(source)) {
    if (item.path.first == 'contributes' ||
        item.path.first == 'activation_events') {
      visit(item);
    }
  }
  result.write(source.substring(offset));
  return result.toString();
}

/// 表头的 value 为空，end 指向下一行；其他条目只覆盖值本身。
typedef _Item = ({List<String> path, int start, int end, TomlValue? value});

Iterable<_Item> _expressions(String source) sync* {
  var table = <String>[];
  var offset = 0;
  while (offset < source.length) {
    final parsed = TomlExpression.parser.parse(source, start: offset);
    final expression = parsed.value;
    final next = parsed.position == source.length
        ? source.length
        : parsed.position + (source[parsed.position] == '\r' ? 2 : 1);
    if (expression is TomlTable) {
      table = expression.name.parts.map((key) => key.name).toList();
      yield (path: table, start: offset, end: next, value: null);
    } else if (expression is TomlKeyValuePair) {
      yield _pair(source, table, offset, expression);
    }
    offset = next;
  }
}

final _space = RegExp(r'[ \t]*');
final _arraySeparator = RegExp(r'(?:[ \t,\r\n]|#[^\n]*\n)*');
_Item _pair(
  String source,
  List<String> parent,
  int offset,
  TomlKeyValuePair pair,
) {
  int skipSpace(int start) => _space.matchAsPrefix(source, start)!.end;
  final key = TomlKey.parser.parse(source, start: skipSpace(offset));
  final start = skipSpace(skipSpace(key.position) + 1);
  final end = TomlValue.parser.parse(source, start: start).position;
  return (
    path: [...parent, ...pair.key.parts.map((part) => part.name)],
    start: start,
    end: end,
    value: pair.value,
  );
}

Iterable<_Item> _children(String source, _Item item) sync* {
  var cursor = item.start + 1;
  final value = item.value;
  if (value is TomlInlineTable) {
    for (final pair in value.pairs) {
      final child = _pair(source, item.path, cursor, pair);
      yield child;
      cursor = _space.matchAsPrefix(source, child.end)!.end + 1;
    }
  } else if (value is TomlArray) {
    for (final element in value.items) {
      cursor = _arraySeparator.matchAsPrefix(source, cursor)!.end;
      final end = TomlValue.parser.parse(source, start: cursor).position;
      yield (path: item.path, start: cursor, end: end, value: element);
      cursor = end;
    }
  }
}
