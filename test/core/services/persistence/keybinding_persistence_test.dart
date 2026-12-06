import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pyrite_ide/core/services/keybindings.dart';
import 'package:pyrite_ide/core/services/persistence/app_persistence.dart';
import 'package:pyrite_ide/core/services/persistence/data_contributions_persistence.dart';
import 'package:pyrite_ide/core/services/persistence/editor/tabs_persistence.dart';
import 'package:pyrite_ide/core/services/persistence/file/project_persistence.dart';
import 'package:pyrite_ide/core/services/persistence/function_page_persistence.dart';
import 'package:pyrite_ide/core/services/persistence/persistence_manager.dart';
import 'package:pyrite_ide/core/services/persistence/persistence_models.dart';
import 'package:pyrite_ide/core/services/persistence/settings_persistence.dart';

class _CapturingSettingsPersistence extends SettingsPersistence {
  SettingsPersistedData? saved;

  @override
  Future<bool> save(SettingsPersistedData data, {String? encoded}) async {
    saved = data;
    return true;
  }
}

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

void main() {
  group('settings.json shortcuts', () {
    test('default to an empty override map', () {
      final data = SettingsPersistedData.fromJson(const {});
      expect(data.shortcuts, isEmpty);
      expect(PersistedData().shortcuts, isEmpty);
    });

    test('round-trip through JSON', () {
      final data = SettingsPersistedData.fromJson({
        'shortcuts': {'editor.save': 'Ctrl+Alt+S', 'editor.find': 'Ctrl+K'},
      });
      expect(data.shortcuts, {
        'editor.save': 'Ctrl+Alt+S',
        'editor.find': 'Ctrl+K',
      });
      expect(data.toJson()['shortcuts'], {
        'editor.save': 'Ctrl+Alt+S',
        'editor.find': 'Ctrl+K',
      });
    });

    test('drop entries that carry no id or no value', () {
      final data = SettingsPersistedData.fromJson({
        'shortcuts': {'': 'Ctrl+K', 'editor.save': '', 'editor.find': 'Ctrl+K'},
      });
      expect(data.shortcuts, {'editor.find': 'Ctrl+K'});
    });

    test('migrate the pre-registry confirm and cancel fields', () {
      final data = SettingsPersistedData.fromJson({
        'confirmShortcut': 'Ctrl+Shift+Enter',
        'cancelShortcut': 'Shift+Esc',
      });
      expect(data.shortcuts, {
        KeybindingAction.dialogConfirm.id: 'Ctrl+Shift+Enter',
        KeybindingAction.dialogCancel.id: 'Shift+Esc',
      });
    });

    test('do not turn an untouched legacy field into an override', () {
      // Every settings.json written before the registry carries both fields,
      // including the ones the user never changed.
      final data = SettingsPersistedData.fromJson({
        'confirmShortcut': KeybindingAction.dialogConfirm.defaultValue,
        'cancelShortcut': KeybindingAction.dialogCancel.defaultValue,
      });
      expect(data.shortcuts, isEmpty);
    });

    test('prefer the new map over a stale legacy field', () {
      final data = SettingsPersistedData.fromJson({
        'confirmShortcut': 'Ctrl+Shift+Enter',
        'shortcuts': {KeybindingAction.dialogConfirm.id: 'Ctrl+Enter'},
      });
      expect(data.shortcuts, {KeybindingAction.dialogConfirm.id: 'Ctrl+Enter'});
    });
  });

  group('PersistenceManager', () {
    test('restores recorded keybindings into the store', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      PersistenceManager().applyTo(
        container,
        PersistedData(
          shortcuts: {KeybindingAction.editorSave.id: 'Ctrl+Alt+S'},
        ),
      );

      expect(container.read(keybindingStoreProvider), {
        KeybindingAction.editorSave.id: 'Ctrl+Alt+S',
      });
    });

    test(
      'writes the registry map and keeps the legacy fields in step',
      () async {
        final container = ProviderContainer();
        addTearDown(container.dispose);
        container
            .read(keybindingStoreProvider.notifier)
            .set(KeybindingAction.dialogConfirm.id, 'Ctrl+Shift+Enter');

        final settings = _CapturingSettingsPersistence();
        final manager = PersistenceManager(
          appPersistence: _NoopAppPersistence(),
          settingsPersistence: settings,
          functionPagePersistence: _NoopFunctionPagePersistence(),
          projectPersistence: _NoopProjectPersistence(),
          tabsPersistence: _NoopTabsPersistence(),
          dataContributionsPersistence: _NoopDataContributionsPersistence(),
        );
        await manager.saveFromContainer(container);

        final saved = settings.saved!;
        expect(saved.shortcuts, {
          KeybindingAction.dialogConfirm.id: 'Ctrl+Shift+Enter',
        });
        // A build that predates the registry reads only these two, so they have
        // to describe what is bound now rather than the old default.
        expect(saved.confirmShortcut, 'Ctrl+Shift+Enter');
        expect(
          saved.cancelShortcut,
          KeybindingAction.dialogCancel.defaultValue,
        );
      },
    );
  });
}
