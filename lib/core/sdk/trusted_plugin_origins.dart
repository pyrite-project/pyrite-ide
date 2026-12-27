import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

/// The project's own registry. It is trusted without asking and is the only
/// site whose list of other trusted and blocked sites the IDE accepts.
const officialRegistryOrigin = 'https://meow.flowecho.org';

const _approvedFileName = 'trusted_plugin_origins.json';
const _publishedFileName = 'published_plugin_origins.json';

/// How far the IDE trusts a registry site to install plugins from.
enum PluginSourceTrust {
  /// The project's own registry.
  official,

  /// Listed as trusted by the official registry.
  recognized,

  /// The user chose to trust it on an earlier install.
  approved,

  /// Nobody has vouched for it yet; installing needs the user's approval.
  unknown,

  /// Listed as blocked by the official registry; never installed from.
  blocked;

  /// Whether an install may go ahead without asking the user about the site.
  bool get isTrusted =>
      this == official || this == recognized || this == approved;
}

/// The trusted and blocked sites the official registry last published.
@immutable
class PublishedPluginOrigins {
  const PublishedPluginOrigins({
    this.trusted = const {},
    this.blocked = const {},
  });

  final Set<String> trusted;
  final Set<String> blocked;

  Map<String, Object?> toJson() => {
    'trusted': trusted.toList()..sort(),
    'blocked': blocked.toList()..sort(),
  };

  static PublishedPluginOrigins fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return const PublishedPluginOrigins();
    Set<String> strings(Object? value) =>
        value is List ? value.whereType<String>().toSet() : const {};
    return PublishedPluginOrigins(
      trusted: strings(json['trusted']),
      blocked: strings(json['blocked']),
    );
  }
}

/// Which registry sites plugins may be installed from.
///
/// Two lists live side by side in the app support directory: the sites the
/// user approved, and the last lists the official registry published. The
/// published copy is what keeps the decision working while that registry is
/// offline. Neither goes through the general settings pipeline: they are read
/// only when an install tab opens, and a corrupt file must never block the IDE
/// from starting.
class TrustedPluginOrigins {
  TrustedPluginOrigins({Future<Directory> Function()? supportDirectory})
    : _supportDirectory = supportDirectory ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _supportDirectory;

  Future<File> _file(String name) async =>
      File(path.join((await _supportDirectory()).path, name));

  Future<Object?> _readJson(String name) async {
    try {
      final file = await _file(name);
      if (!await file.exists()) return null;
      return jsonDecode(await file.readAsString());
    } on FormatException {
      return null;
    } on FileSystemException catch (error) {
      debugPrint('TrustedPluginOrigins: cannot read $name: $error');
      return null;
    }
  }

  Future<void> _writeJson(String name, Object json) async {
    final file = await _file(name);
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(jsonEncode(json));
    await temp.rename(file.path);
  }

  /// Sites the user chose to trust.
  Future<Set<String>> load() async {
    final json = await _readJson(_approvedFileName);
    return json is List ? json.whereType<String>().toSet() : {};
  }

  Future<void> trust(String origin) async {
    final origins = await load()
      ..add(origin);
    await _writeJson(_approvedFileName, origins.toList()..sort());
  }

  /// The lists the official registry published last time it was reached.
  Future<PublishedPluginOrigins> loadPublished() async =>
      PublishedPluginOrigins.fromJson(await _readJson(_publishedFileName));

  /// Replaces the stored lists with what the official registry publishes now,
  /// so a site it stops vouching for loses that standing here too.
  Future<void> savePublished(PublishedPluginOrigins published) =>
      _writeJson(_publishedFileName, published.toJson());

  /// The standing of [origin]. A published block outranks everything, even
  /// the user's own earlier approval.
  Future<PluginSourceTrust> trustOf(String origin) async {
    final published = await loadPublished();
    if (published.blocked.contains(origin)) return PluginSourceTrust.blocked;
    if (origin == officialRegistryOrigin) return PluginSourceTrust.official;
    if (published.trusted.contains(origin)) {
      return PluginSourceTrust.recognized;
    }
    if ((await load()).contains(origin)) return PluginSourceTrust.approved;
    return PluginSourceTrust.unknown;
  }
}
