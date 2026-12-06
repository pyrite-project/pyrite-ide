import 'dart:convert';

import 'package:archive/archive_io.dart';
import 'package:toml/toml.dart';

/// What a plugin package says about itself before it is installed.
///
/// Only the fields the install confirmation needs: the name to show, the id to
/// tell an update from a fresh install, and the permission list to show in
/// full. Reading them from the archive means a plugin is never unzipped into
/// the plugin directory before the user has seen what it asks for.
class PluginPackageManifestSummary {
  const PluginPackageManifestSummary({
    this.id,
    this.name,
    this.permissions = const [],
  });

  final String? id;
  final String? name;

  /// Normalized `resource.action` permissions, sorted and deduplicated.
  final List<String> permissions;
}

/// Reads the manifest inside a `.pyrix` package without extracting it.
///
/// Returns null when the archive cannot be read as a plugin package at all;
/// the installer then reports the real packaging error, which is more useful
/// than an empty permission dialog.
Future<PluginPackageManifestSummary?> inspectPluginPackagePermissions(
  String packagePath,
) async {
  final stream = InputFileStream(packagePath);
  try {
    final archive = ZipDecoder().decodeStream(stream);
    for (final entry in archive.files) {
      if (entry.name != 'plugin.toml') continue;
      return _summaryFromManifest(entry.content);
    }
    return null;
  } catch (_) {
    // Unreadable packages are rejected by the install flow itself.
    return null;
  } finally {
    stream.close();
  }
}

PluginPackageManifestSummary? _summaryFromManifest(List<int> bytes) {
  final map = TomlDocument.parse(utf8.decode(bytes)).toMap();
  // Legacy manifests nest identity under `[general]`; version 2 manifests put
  // it at the top level. Reading both keeps the dialog working for packages
  // built before the manifest split, which are still installable.
  final general = map['general'];
  final generalMap = general is Map ? general : const <dynamic, dynamic>{};
  return PluginPackageManifestSummary(
    id: _text(map['id'] ?? generalMap['id']),
    name: _text(map['name'] ?? generalMap['name']),
    permissions: normalizePluginPermissions(map['permissions']),
  );
}

/// Turns either supported `permissions` spelling into `resource.action` ids.
///
/// A manifest may declare the list form:
///
/// ```toml
/// permissions = ["ui.view", "file.read"]
/// ```
///
/// or the legacy table form:
///
/// ```toml
/// [permissions]
/// ui = ["view", "navigate"]
/// settings = ["read"]
/// ```
///
/// Both normalize to the same sorted, deduplicated strings so the confirmation
/// dialog and the installed manifest can be compared directly.
List<String> normalizePluginPermissions(Object? raw) {
  final normalized = <String>{};

  void add(String candidate) {
    final trimmed = candidate.trim();
    if (trimmed.isNotEmpty) normalized.add(trimmed);
  }

  if (raw is List) {
    for (final item in raw) {
      if (item != null) add('$item');
    }
  } else if (raw is Map) {
    for (final entry in raw.entries) {
      final resource = '${entry.key}'.trim();
      if (resource.isEmpty) continue;
      final actions = entry.value;
      final values = actions is List ? actions : [actions];
      for (final action in values) {
        if (action == null) continue;
        final text = '$action';
        // A table value that already carries its resource (`ui.view`) is not
        // prefixed twice; TOML has no opinion about which spelling a packager
        // chose.
        add(text.contains('.') ? text : '$resource.$text');
      }
    }
  }

  return normalized.toList()..sort();
}

String? _text(Object? value) {
  if (value == null) return null;
  final text = '$value'.trim();
  return text.isEmpty ? null : text;
}
