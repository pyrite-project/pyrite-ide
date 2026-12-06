import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pyrite_ide/core/services/persistence/app_persistence.dart';
import 'package:pyrite_ide/core/services/persistence/data_contributions_persistence.dart';
import 'package:pyrite_ide/core/services/persistence/editor/tabs_persistence.dart';
import 'package:pyrite_ide/core/services/persistence/file/project_persistence.dart';
import 'package:pyrite_ide/core/services/persistence/function_page_persistence.dart';
import 'package:pyrite_ide/core/services/persistence/persistence_manager.dart';
import 'package:pyrite_ide/core/services/persistence/persistence_models.dart';
import 'package:pyrite_ide/core/services/persistence/settings_persistence.dart';
import 'package:pyrite_ide/core/services/security/secret_store.dart';
import 'package:pyrite_ide/core/services/settings.dart';

class _NoopAppPersistence extends AppPersistence {
  @override
  Future<bool> save(AppPersistedData data, {String? encoded}) async => true;
}

class _NoopFunctionPagePersistence extends FunctionPagePersistence {
  @override
  Future<bool> save(FunctionPagePersistedData data, {String? encoded}) async =>
      true;
}

class _NoopProjectPersistence extends ProjectPersistence {
  @override
  Future<bool> save(ProjectPersistedData data, {String? encoded}) async => true;
}

class _NoopTabsPersistence extends TabsPersistence {
  @override
  Future<bool> save(TabsPersistedData data, {String? encoded}) async => true;
}

class _NoopDataContributionsPersistence extends DataContributionsPersistence {
  @override
  Future<bool> save(
    List<DataContributionRecord> records, {
    String? encoded,
  }) async => true;
}

/// Counts writes so a test can prove the migration runs once.
class _CountingSecretStore extends InMemorySecretStore {
  int writes = 0;

  @override
  Future<void> write(String key, String? value) async {
    writes++;
    await super.write(key, value);
  }
}

PersistenceManager _manager({
  required SettingsPersistence settings,
  required SecretStore secretStore,
}) => PersistenceManager(
  appPersistence: _NoopAppPersistence(),
  settingsPersistence: settings,
  functionPagePersistence: _NoopFunctionPagePersistence(),
  projectPersistence: _NoopProjectPersistence(),
  tabsPersistence: _NoopTabsPersistence(),
  dataContributionsPersistence: _NoopDataContributionsPersistence(),
  secretStore: secretStore,
);

void main() {
  late Directory directory;
  late File settingsFile;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('pyrite-settings');
    settingsFile = File('${directory.path}/settings.json');
  });

  tearDown(() {
    if (directory.existsSync()) directory.deleteSync(recursive: true);
  });

  SettingsPersistence settingsPersistence() =>
      SettingsPersistence(fileResolver: () async => settingsFile);

  test(
    'saving settings keeps the WebREPL password out of settings.json',
    () async {
      final store = InMemorySecretStore();
      final manager = _manager(
        settings: settingsPersistence(),
        secretStore: store,
      );
      final container = ProviderContainer();
      addTearDown(container.dispose);

      container.read(webReplHost.notifier).state = '10.0.0.42';
      container.read(webReplPassword.notifier).state = 'board-password-123';
      await manager.saveFromContainer(container);

      final raw = await settingsFile.readAsString();
      expect(raw, isNot(contains('board-password-123')));
      expect((jsonDecode(raw) as Map).containsKey('webReplPassword'), isFalse);
      // The endpoint itself is not a secret and stays in the file.
      expect((jsonDecode(raw) as Map)['webReplHost'], '10.0.0.42');

      expect(
        await store.read(PersistenceManager.webReplSecretKey),
        'board-password-123',
      );
    },
  );

  test('clearing the password deletes the stored secret', () async {
    final store = InMemorySecretStore({
      PersistenceManager.webReplSecretKey: 'old-password',
    });
    final manager = _manager(
      settings: settingsPersistence(),
      secretStore: store,
    );
    final container = ProviderContainer();
    addTearDown(container.dispose);

    container.read(webReplPassword.notifier).state = 'new-password';
    await manager.saveFromContainer(container);
    expect(
      await store.read(PersistenceManager.webReplSecretKey),
      'new-password',
    );

    container.read(webReplPassword.notifier).state = '';
    await manager.saveFromContainer(container);
    expect(await store.read(PersistenceManager.webReplSecretKey), isNull);
  });

  test(
    'migrates a legacy plaintext password into the secret store once',
    () async {
      await settingsFile.writeAsString(
        jsonEncode({
          'webReplHost': '10.0.0.7',
          'webReplPassword': 'legacy-pass',
        }),
      );
      final store = _CountingSecretStore();
      final manager = _manager(
        settings: settingsPersistence(),
        secretStore: store,
      );

      final restored = await manager.loadAll();
      expect(restored.webReplPassword, 'legacy-pass');
      expect(
        await store.read(PersistenceManager.webReplSecretKey),
        'legacy-pass',
      );
      expect(store.writes, 1);

      // The store now has a value, so a second load has nothing to migrate even
      // though the legacy key is still sitting in the file.
      final again = await manager.loadAll();
      expect(again.webReplPassword, 'legacy-pass');
      expect(store.writes, 1);
    },
  );

  test('the first save after the migration drops the legacy key', () async {
    await settingsFile.writeAsString(
      jsonEncode({'webReplPassword': 'legacy-pass'}),
    );
    final store = InMemorySecretStore();
    final manager = _manager(
      settings: settingsPersistence(),
      secretStore: store,
    );
    final data = await manager.loadAll();

    final container = ProviderContainer();
    addTearDown(container.dispose);
    manager.applyTo(container, data);
    expect(container.read(webReplPassword), 'legacy-pass');

    await manager.saveFromContainer(container);

    final raw = await settingsFile.readAsString();
    expect((jsonDecode(raw) as Map).containsKey('webReplPassword'), isFalse);
    expect(raw, isNot(contains('legacy-pass')));
    expect(
      await store.read(PersistenceManager.webReplSecretKey),
      'legacy-pass',
    );
  });

  test(
    'settings.json written by this build has no password key at all',
    () async {
      // Guards the schema itself, without going through a save: an older key
      // reappearing in toJson would silently put the password back on disk.
      final json = SettingsPersistedData(
        editorTextFont: 'JetBrains Mono',
        editorFontSize: 15,
        editorWordWrap: false,
        editorLineNumber: true,
        useLsp: true,
        lspWebSocketPath: '127.0.0.1:2026',
        disableWarning: false,
        disableError: false,
        legacyWebReplPassword: 'should-not-be-written',
      ).toJson();

      expect(json.containsKey('webReplPassword'), isFalse);
      expect(jsonEncode(json), isNot(contains('should-not-be-written')));
    },
  );
}
