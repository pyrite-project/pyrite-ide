import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pyrite_ide/core/constants/app_version.dart';

/// Guards [kAppVersion] against drifting from the release version.
///
/// The constant is hand-maintained because the app does not read its bundle at
/// runtime; the only thing that keeps it honest is this test comparing it with
/// the `version:` line in `pubspec.yaml`. `flutter test` runs with the package
/// root as the working directory, so the relative path resolves.
void main() {
  group('kAppVersion', () {
    String pubspecVersion() {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      final match = RegExp(
        r'^version:\s*(\S+)\s*$',
        multiLine: true,
      ).firstMatch(pubspec);
      expect(match, isNotNull, reason: 'pubspec.yaml must declare a version');
      return match!.group(1)!;
    }

    test('matches the version declared in pubspec.yaml', () {
      expect(kAppVersion, pubspecVersion());
    });

    test('splits into a name and a build number', () {
      final expected = pubspecVersion();
      final parts = expected.split('+');
      expect(kAppVersionName, parts.first);
      expect(kAppVersionBuild, parts.length > 1 ? parts[1] : '');
    });
  });
}
