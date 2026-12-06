import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pyrite_ide/core/services/logging/app_log.dart';
import 'package:pyrite_ide/core/services/security/secret_store.dart';

/// Resolves the directory a file-backed store keeps its entries in.
///
/// Tests inject a temporary directory so they never touch the real profile;
/// production resolves `<application support>/secrets`.
typedef SecretDirectoryResolver = Future<Directory> Function();

Future<Directory> applicationSecretsDirectory() async {
  final support = await getApplicationSupportDirectory();
  final dir = Directory(p.join(support.path, 'secrets'));
  if (!await dir.exists()) await dir.create(recursive: true);
  return dir;
}

/// The name a key gets on disk.
///
/// Keys are dotted application identifiers (`webrepl.password`), not file
/// names: base64url makes any key a legal, collision-free file stem without
/// leaking what it names.
String secretFileStem(String key) =>
    base64Url.encode(utf8.encode(key)).replaceAll('=', '');

/// Stores secrets as one file per key under a per-user directory.
///
/// This is the last-resort backend: on Android the application support
/// directory is already private to the app's UID, so a second layer of
/// encryption would only protect against an attacker who can already read the
/// app's own data files. The POSIX fallback restricts the file to the owner
/// with `chmod 600` for the same reason. Windows and macOS use DPAPI and the
/// Keychain instead, where the OS can bind the secret to the login session.
class FileSecretStore implements SecretStore {
  FileSecretStore({SecretDirectoryResolver? directory})
    : _resolveDirectory = directory ?? applicationSecretsDirectory;

  final SecretDirectoryResolver _resolveDirectory;

  @override
  Future<String?> read(String key) async {
    try {
      final file = await _fileFor(key);
      if (!await file.exists()) return null;
      final content = (await file.readAsString()).trim();
      if (content.isEmpty) return null;
      return decodeValue(content);
    } catch (error) {
      AppLog.w('security', 'failed to read secret $key', error: error);
      return null;
    }
  }

  @override
  Future<void> write(String key, String? value) async {
    if (value == null) {
      await delete(key);
      return;
    }
    try {
      final file = await _fileFor(key);
      // Temp file + rename keeps a crash mid-write from leaving a truncated
      // entry that reads back as garbage.
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(encodeValue(value), flush: true);
      await temp.rename(file.path);
      await _restrictPermissions(file);
    } catch (error) {
      AppLog.w('security', 'failed to write secret $key', error: error);
    }
  }

  @override
  Future<void> delete(String key) async {
    try {
      final file = await _fileFor(key);
      if (await file.exists()) await file.delete();
    } catch (error) {
      AppLog.w('security', 'failed to delete secret $key', error: error);
    }
  }

  /// Base64 keeps arbitrary text (newlines included) on a single file line.
  String encodeValue(String value) => base64.encode(utf8.encode(value));

  String decodeValue(String content) => utf8.decode(base64.decode(content));

  Future<File> _fileFor(String key) async {
    final dir = await _resolveDirectory();
    if (!await dir.exists()) await dir.create(recursive: true);
    return File(p.join(dir.path, '${secretFileStem(key)}.secret'));
  }

  /// Owner-only access on the platforms that have POSIX modes.
  ///
  /// Android reports as Linux for [Platform.isLinux], but its app directory is
  /// already fenced off from other apps, and `chmod` is not always permitted
  /// there; skipping it avoids a warning on every save.
  Future<void> _restrictPermissions(File file) async {
    if (Platform.isWindows || Platform.isAndroid) return;
    try {
      final result = await Process.run('chmod', ['600', file.path]);
      if (result.exitCode != 0) {
        AppLog.w(
          'security',
          'chmod 600 failed for a secret file (exit ${result.exitCode})',
        );
      }
    } catch (error) {
      AppLog.w('security', 'chmod 600 could not be run', error: error);
    }
  }
}
