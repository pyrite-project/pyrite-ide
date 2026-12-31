enum LspType {
  webSocket,
  stdio;

  /// Python-friendly snake_case name for settings API.
  String get jsonName => switch (this) {
    LspType.webSocket => 'web_socket',
    LspType.stdio => 'stdio',
  };

  static LspType? fromJsonName(String? value) => switch (value) {
    'web_socket' => LspType.webSocket,
    'stdio' => LspType.stdio,
    _ => null,
  };
}

/// How strictly the language server should type-check the workspace.
///
/// The levels are the vocabulary the IDE exposes to language-server plugins:
/// a contributed profile maps them onto whatever its own server understands
/// (`type_checking_mode_values`), so no single server's option set is baked
/// into the settings page. Servers without a strictness ladder ignore it.
enum LspTypeCheckingMode {
  off,
  basic,
  standard,
  strict,
  all;

  String get jsonName => name;

  static LspTypeCheckingMode? fromJsonName(String? value) {
    return switch (value) {
      'off' => LspTypeCheckingMode.off,
      'basic' => LspTypeCheckingMode.basic,
      'standard' => LspTypeCheckingMode.standard,
      'strict' => LspTypeCheckingMode.strict,
      'all' => LspTypeCheckingMode.all,
      _ => null,
    };
  }
}

/// 同一目录下的排序方式。本地文件树始终将文件夹排在文件之前。
enum FileSortMode {
  /// 按名称排序，忽略大小写。板端的文件夹和文件混排。
  byName,

  /// 文件夹优先，文件按扩展名分组，组内按名称排序。
  byType;

  String get jsonName => switch (this) {
    FileSortMode.byName => 'name',
    FileSortMode.byType => 'type',
  };

  static FileSortMode fromJsonName(String? value) => switch (value) {
    'type' => FileSortMode.byType,
    _ => FileSortMode.byName,
  };
}

class MicroPythonStubsLayer {
  const MicroPythonStubsLayer({required this.provider, required this.profile});

  final String provider;
  final String profile;

  Map<String, dynamic> toJson() => {'provider': provider, 'profile': profile};

  factory MicroPythonStubsLayer.fromJson(Map<String, dynamic> json) {
    return MicroPythonStubsLayer(
      provider: json['provider']?.toString() ?? '',
      profile: json['profile']?.toString() ?? '',
    );
  }
}
