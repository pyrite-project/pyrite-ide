/// Application version, mirrored from the `version:` line in `pubspec.yaml`.
///
/// The build does not ship `package_info_plus` (or any other way to read the
/// bundle at runtime), so the version is a plain constant that has to be kept
/// in sync with `pubspec.yaml` by hand. `test/core/constants/app_version_test.dart`
/// reads `pubspec.yaml` and fails when the two drift apart, which is what keeps
/// this from becoming stale the next time the release build is bumped.
const String kAppVersion = '1.3.0+20261128';

/// Semantic version without the build number, e.g. `1.3.0`.
///
/// Used where a short label reads better than the full `name+build` string,
/// such as the badge under the app name on the about page.
String get kAppVersionName => kAppVersion.split('+').first;

/// Build number after the `+`, e.g. `20261128`.
///
/// Returns an empty string for a version without a build suffix so callers can
/// append it without guarding against null.
String get kAppVersionBuild {
  final parts = kAppVersion.split('+');
  return parts.length > 1 ? parts[1] : '';
}
