import 'package:toml/toml.dart';

/// 工作区中的插件声明。是否有独立的项目清单与声明版本无关。
class PluginDetails {
  const PluginDetails._(
    this.name,
    this.id,
    this.version,
    this.isV2,
    this.inGeneral,
  );

  final String name;
  final String id;
  final String version;
  final bool isV2;
  final bool inGeneral;

  factory PluginDetails.parse(String source) {
    final data = TomlDocument.parse(source).toMap();
    final isV2 = data['manifest_version'] == 2;
    final general = data['general'];
    final inGeneral = !isV2 && general is Map;
    final fields = inGeneral ? general : data;
    String field(String key) =>
        fields[key] is String ? (fields[key] as String).trim() : '';
    return PluginDetails._(
      field('name'),
      field('id'),
      field('version'),
      isV2,
      inGeneral,
    );
  }
}
