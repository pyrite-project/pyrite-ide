import 'dart:convert';
import 'dart:io';

import 'package:pyrite_ide/core/services/logging/app_log.dart';
import 'package:pyrite_ide/core/services/security/file_secret_store.dart';
import 'package:pyrite_ide/core/services/security/secret_store.dart';

/// Account name every entry is filed under, so a user browsing Keychain
/// Access or Seahorse can see at a glance that PyriteIDE owns it.
const _accountName = 'pyrite';

String _serviceName(String key) => 'PyriteIDE.$key';

/// Runs a CLI tool with optional stdin, collecting both output streams.
///
/// [Process.run] cannot feed stdin, and `security` / `secret-tool` read the
/// secret from stdin on Linux so it never appears in the process list there.
Future<ProcessResult> _runWithInput(
  String executable,
  List<String> arguments, {
  String? input,
}) async {
  final process = await Process.start(executable, arguments);
  // Draining both pipes before awaiting the exit code keeps a chatty tool from
  // filling the pipe buffer and deadlocking on its own output.
  final stdoutFuture = process.stdout.transform(utf8.decoder).join();
  final stderrFuture = process.stderr.transform(utf8.decoder).join();
  if (input != null) process.stdin.write(input);
  await process.stdin.close();
  final exitCode = await process.exitCode;
  return ProcessResult(
    process.pid,
    exitCode,
    await stdoutFuture,
    await stderrFuture,
  );
}

String _stripTrailingNewline(String value) {
  if (value.endsWith('\r\n')) return value.substring(0, value.length - 2);
  if (value.endsWith('\n')) return value.substring(0, value.length - 1);
  return value;
}

/// macOS Keychain through the `security` command line tool.
///
/// The generic-password item is user-scoped and encrypted by the login
/// keychain; the tool is the same one the OS ships, so no entitlement or
/// native plugin is needed. The password is passed as an argument here
/// (Keychain has no stdin form), which makes it briefly visible to `ps` on a
/// machine where another local user is already able to run `ps`.
class MacOsKeychainSecretStore implements SecretStore {
  static const _security = 'security';

  @override
  Future<String?> read(String key) async {
    try {
      final result = await _runWithInput(_security, [
        'find-generic-password',
        '-a',
        _accountName,
        '-s',
        _serviceName(key),
        '-w',
      ]);
      if (result.exitCode != 0) {
        // 44 is errSecItemNotFound: a key that was never stored, not a fault.
        if (result.exitCode == 44) return null;
        AppLog.w(
          'security',
          'keychain lookup for $key failed (exit ${result.exitCode})',
        );
        return null;
      }
      return _stripTrailingNewline(result.stdout as String);
    } catch (error) {
      AppLog.w(
        'security',
        'keychain lookup for $key could not run',
        error: error,
      );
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
      final result = await _runWithInput(_security, [
        'add-generic-password',
        // -U replaces an existing item instead of failing on duplicate.
        '-U',
        '-a',
        _accountName,
        '-s',
        _serviceName(key),
        '-w',
        value,
      ]);
      if (result.exitCode != 0) {
        AppLog.w(
          'security',
          'keychain save for $key failed (exit ${result.exitCode})',
        );
      }
    } catch (error) {
      AppLog.w(
        'security',
        'keychain save for $key could not run',
        error: error,
      );
    }
  }

  @override
  Future<void> delete(String key) async {
    try {
      final result = await _runWithInput(_security, [
        'delete-generic-password',
        '-a',
        _accountName,
        '-s',
        _serviceName(key),
      ]);
      if (result.exitCode != 0 && result.exitCode != 44) {
        AppLog.w(
          'security',
          'keychain delete for $key failed (exit ${result.exitCode})',
        );
      }
    } catch (error) {
      AppLog.w(
        'security',
        'keychain delete for $key could not run',
        error: error,
      );
    }
  }
}

/// Linux Secret Service through `secret-tool` (libsecret).
///
/// The value is written to stdin so it stays out of the process list, unlike
/// macOS. When `secret-tool` is not installed (minimal distros, containers)
/// the store falls back to a `chmod 600` file: losing the keyring is common
/// enough that failing the feature outright would be worse than a weaker
/// file.
class LinuxSecretToolSecretStore implements SecretStore {
  LinuxSecretToolSecretStore({SecretDirectoryResolver? directory})
    : _fallback = FileSecretStore(directory: directory);

  static const _secretTool = 'secret-tool';

  final FileSecretStore _fallback;
  bool? _available;

  Future<bool> _hasSecretTool() async {
    final cached = _available;
    if (cached != null) return cached;
    try {
      final result = await _runWithInput(_secretTool, ['--help']);
      // libsecret prints usage and exits 0; 1 is still "the binary is here".
      _available = result.exitCode == 0 || result.exitCode == 1;
      if (_available == false) {
        AppLog.w(
          'security',
          'secret-tool is present but unusable, falling back',
        );
      }
    } on ProcessException {
      _available = false;
      AppLog.w('security', 'secret-tool not installed, using a chmod 600 file');
    } catch (error) {
      _available = false;
      AppLog.w(
        'security',
        'secret-tool check failed, using a file',
        error: error,
      );
    }
    return _available!;
  }

  @override
  Future<String?> read(String key) async {
    if (!await _hasSecretTool()) return _fallback.read(key);
    try {
      final result = await _runWithInput(_secretTool, [
        'lookup',
        'service',
        _serviceName(key),
        'account',
        _accountName,
      ]);
      if (result.exitCode != 0) {
        // secret-tool exits 1 when no item matches; that is "unset", not an
        // error worth a file record.
        return null;
      }
      return _stripTrailingNewline(result.stdout as String);
    } catch (error) {
      AppLog.w('security', 'secret-tool lookup for $key failed', error: error);
      return _fallback.read(key);
    }
  }

  @override
  Future<void> write(String key, String? value) async {
    if (value == null) {
      await delete(key);
      return;
    }
    if (!await _hasSecretTool()) return _fallback.write(key, value);
    try {
      final result = await _runWithInput(_secretTool, [
        'store',
        '--label=${_serviceName(key)}',
        'service',
        _serviceName(key),
        'account',
        _accountName,
      ], input: value);
      if (result.exitCode != 0) {
        AppLog.w(
          'security',
          'secret-tool save for $key failed (exit ${result.exitCode})',
        );
        await _fallback.write(key, value);
      }
    } catch (error) {
      AppLog.w('security', 'secret-tool save for $key failed', error: error);
      await _fallback.write(key, value);
    }
  }

  @override
  Future<void> delete(String key) async {
    if (!await _hasSecretTool()) return _fallback.delete(key);
    try {
      final result = await _runWithInput(_secretTool, [
        'clear',
        'service',
        _serviceName(key),
        'account',
        _accountName,
      ]);
      if (result.exitCode != 0) {
        AppLog.w(
          'security',
          'secret-tool clear for $key failed (exit ${result.exitCode})',
        );
      }
    } catch (error) {
      AppLog.w('security', 'secret-tool clear for $key failed', error: error);
    }
    // Also clear the fallback so a key stored while secret-tool was missing
    // cannot come back after it is installed.
    await _fallback.delete(key);
  }
}
