import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pyrite_ide/core/services/security/cli_secret_stores.dart';
import 'package:pyrite_ide/core/services/security/file_secret_store.dart';
import 'package:pyrite_ide/core/services/security/secret_store.dart';
import 'package:pyrite_ide/core/services/security/windows_dpapi_secret_store.dart';

/// Picks the strongest store the running platform can offer.
///
///  * Windows: DPAPI, so the secret is bound to the logged-in user profile.
///  * macOS: the login Keychain through the `security` tool.
///  * Linux: the Secret Service through `secret-tool`, falling back to a
///    `chmod 600` file on images that do not ship libsecret.
///  * Android and anything else: an app-private support-directory file. The
///    app's data directory is itself the sandbox boundary there — another app
///    cannot read it without root — so a second layer of encryption would only
///    protect against an attacker who already owns the app's files.
SecretStore createPlatformSecretStore({SecretDirectoryResolver? directory}) {
  if (Platform.isWindows) {
    return WindowsDpapiSecretStore(directory: directory);
  }
  if (Platform.isMacOS) {
    return MacOsKeychainSecretStore();
  }
  if (Platform.isLinux) {
    return LinuxSecretToolSecretStore(directory: directory);
  }
  return FileSecretStore(directory: directory);
}

/// The store the UI and the notifiers share.
///
/// Tests override this with [InMemorySecretStore] so nothing reaches the real
/// profile.
final secretStoreProvider = Provider<SecretStore>(
  (ref) => createPlatformSecretStore(),
);
