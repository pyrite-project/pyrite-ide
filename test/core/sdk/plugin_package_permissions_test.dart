import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pyrite_ide/core/sdk/plugin_package_permissions.dart';

const _legacyToml = '''
[general]
name = "Legacy Plugin"
id = "legacy-plugin"
version = "1.0.0"

[permissions]
ui = ["view", "navigate"]
settings = ["read"]
''';

const _v2Toml = '''
manifest_version = 2
id = "v2-plugin"
name = "V2 Plugin"
version = "1.0.0"
type = "service"
protocol_version = 1
permissions = ["file.read", "ui.view"]
''';

Future<File> _package(Directory directory, String name, String toml) async {
  final archive = Archive()..addFile(ArchiveFile.string('plugin.toml', toml));
  final file = File('${directory.path}${Platform.pathSeparator}$name.pyrix');
  await file.writeAsBytes(ZipEncoder().encode(archive));
  return file;
}

void main() {
  group('normalizePluginPermissions', () {
    test('sorts, trims and deduplicates the list form', () {
      expect(
        normalizePluginPermissions(['ui.view', ' ui.navigate ', 'ui.view']),
        ['ui.navigate', 'ui.view'],
      );
    });

    test('flattens the legacy table form into resource.action', () {
      expect(
        normalizePluginPermissions({
          'ui': ['view', 'navigate'],
          'settings': ['read'],
        }),
        ['settings.read', 'ui.navigate', 'ui.view'],
      );
    });

    test('accepts a single action and a pre-qualified action', () {
      expect(normalizePluginPermissions({'ui': 'view'}), ['ui.view']);
      expect(normalizePluginPermissions({'ui': 'ui.view'}), ['ui.view']);
    });

    test('drops empty entries and junk', () {
      expect(normalizePluginPermissions(null), isEmpty);
      expect(normalizePluginPermissions('ui.view'), isEmpty);
      expect(normalizePluginPermissions(['', '  ']), isEmpty);
      expect(normalizePluginPermissions({'ui': <String>[]}), isEmpty);
      expect(
        normalizePluginPermissions({
          '': ['view'],
        }),
        isEmpty,
      );
    });
  });

  group('inspectPluginPackagePermissions', () {
    late Directory directory;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('pyrite-plugin-package');
    });

    tearDown(() {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });

    test(
      'reads a version 2 manifest list without extracting the package',
      () async {
        final file = await _package(directory, 'v2', _v2Toml);

        final summary = await inspectPluginPackagePermissions(file.path);

        expect(summary, isNotNull);
        expect(summary!.id, 'v2-plugin');
        expect(summary.name, 'V2 Plugin');
        expect(summary.permissions, ['file.read', 'ui.view']);
      },
    );

    test('reads the legacy manifest with identity under [general]', () async {
      final file = await _package(directory, 'legacy', _legacyToml);

      final summary = await inspectPluginPackagePermissions(file.path);

      expect(summary, isNotNull);
      expect(summary!.id, 'legacy-plugin');
      expect(summary.name, 'Legacy Plugin');
      expect(summary.permissions, ['settings.read', 'ui.navigate', 'ui.view']);
    });

    test('a package without a manifest reads as null', () async {
      final archive = Archive()
        ..addFile(ArchiveFile.string('readme.md', '# nothing'));
      final file = File('${directory.path}/empty.pyrix');
      await file.writeAsBytes(ZipEncoder().encode(archive));

      expect(await inspectPluginPackagePermissions(file.path), isNull);
    });

    test('an unreadable package reads as null instead of throwing', () async {
      final file = File('${directory.path}/broken.pyrix');
      await file.writeAsString('not a zip');
      expect(await inspectPluginPackagePermissions(file.path), isNull);
    });

    test('invalid TOML inside the archive reads as null', () async {
      final file = await _package(directory, 'bad', 'this is = not toml [');
      expect(await inspectPluginPackagePermissions(file.path), isNull);
    });
  });
}
