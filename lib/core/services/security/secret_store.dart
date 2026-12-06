/// Storage for the handful of values that must never end up in a plain JSON
/// settings file: passwords and credentials.
///
/// Implementations never throw. A secret store is an OS service (DPAPI,
/// Keychain, libsecret, a file behind a sandbox) and all of them can be
/// unavailable — a locked keyring, a stripped-down Linux image, a missing
/// DLL. Losing a stored secret may cost the user a retype of a password, so
/// every failure is logged and degraded to "no secret" instead of breaking
/// the feature that needed it.
abstract class SecretStore {
  Future<String?> read(String key);

  /// Writes [value], or deletes the entry when [value] is null.
  Future<void> write(String key, String? value);

  Future<void> delete(String key);
}

/// In-memory store for tests and for a platform that has no backing store.
///
/// Values live only as long as the process; nothing is persisted, which is
/// exactly what a test wants to assert against.
class InMemorySecretStore implements SecretStore {
  InMemorySecretStore([Map<String, String>? initial]) : values = {...?initial};

  final Map<String, String> values;

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String? value) async {
    if (value == null) {
      values.remove(key);
      return;
    }
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}
