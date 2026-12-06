import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pyrite_ide/core/services/keybindings.dart';
import 'package:pyrite_ide/core/services/shortcut_utils.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('registry defaults', () {
    test('every default parses back into an activator', () {
      for (final action in KeybindingAction.values) {
        expect(
          stringToActivator(action.macDefault),
          isNotNull,
          reason: '${action.id} has an unusable macOS default',
        );
        expect(
          stringToActivator(action.otherDefault),
          isNotNull,
          reason: '${action.id} has an unusable default',
        );
      }
    });

    test('use the platform modifier', () {
      for (final action in KeybindingAction.values) {
        if (usesCommandShortcut) {
          expect(action.defaultValue, action.macDefault);
        } else {
          expect(action.defaultValue, action.otherDefault);
        }
      }
    });

    test('match the combinations the IDE shipped before the registry', () {
      // Pinned on purpose: these are what the hardcoded tables bound, and an
      // upgrade must not move a single one of them.
      expect(
        KeybindingAction.workspaceCommandPalette.macDefault,
        'Command+Shift+P',
      );
      expect(
        KeybindingAction.workspaceCommandPalette.otherDefault,
        'Ctrl+Shift+P',
      );
      expect(KeybindingAction.workspaceQuickOpen.otherDefault, 'Ctrl+P');
      expect(
        KeybindingAction.workspaceReopenClosedTab.otherDefault,
        'Ctrl+Shift+T',
      );
      expect(KeybindingAction.workspaceSplitRight.otherDefault, 'Ctrl+\\');
      expect(KeybindingAction.workspaceSplitDown.otherDefault, 'Ctrl+Shift+\\');
      expect(
        KeybindingAction.workspaceCloseEditorGroup.otherDefault,
        'Ctrl+Alt+W',
      );
      expect(KeybindingAction.editorSave.otherDefault, 'Ctrl+S');
      expect(KeybindingAction.editorSaveAs.otherDefault, 'Ctrl+Shift+S');
      expect(KeybindingAction.editorNewFile.otherDefault, 'Ctrl+N');
      expect(KeybindingAction.editorOpenFile.otherDefault, 'Ctrl+O');
      expect(KeybindingAction.editorUploadFile.otherDefault, 'Ctrl+U');
      expect(KeybindingAction.editorRun.otherDefault, 'Ctrl+R');
      expect(KeybindingAction.editorFind.otherDefault, 'Ctrl+F');
      expect(KeybindingAction.editorFind.macDefault, 'Command+F');
      expect(KeybindingAction.editorReplace.otherDefault, 'Ctrl+H');
      expect(KeybindingAction.editorReplace.macDefault, 'Command+Alt+H');
      expect(KeybindingAction.editorToggleComment.otherDefault, 'Ctrl+/');
      expect(KeybindingAction.dialogConfirm.defaultValue, 'Ctrl+Enter');
      expect(KeybindingAction.dialogCancel.defaultValue, 'Esc');
    });

    test('ids are unique and stable-looking', () {
      final ids = KeybindingAction.values.map((a) => a.id).toSet();
      expect(ids, hasLength(KeybindingAction.values.length));
      for (final id in ids) {
        expect(id, matches(RegExp(r'^[a-z]+\.[a-zA-Z]+$')));
      }
    });

    test('every action is listed under exactly one group', () {
      final grouped = [
        for (final group in KeybindingGroup.values)
          ...keybindingActionsInGroup(group),
      ];
      expect(grouped.toSet(), KeybindingAction.values.toSet());
      expect(grouped, hasLength(KeybindingAction.values.length));
    });
  });

  group('effectiveKeybinding', () {
    test('uses the default when there is no override', () {
      expect(
        effectiveKeybinding(const {}, KeybindingAction.editorSave),
        KeybindingAction.editorSave.defaultValue,
      );
    });

    test('prefers the recorded combination', () {
      expect(
        effectiveKeybinding({
          KeybindingAction.editorSave.id: 'Ctrl+Shift+K',
        }, KeybindingAction.editorSave),
        'Ctrl+Shift+K',
      );
    });

    test('falls back to the default for an unusable recording', () {
      for (final broken in ['', '   ', 'Ctrl+F13', 'Ctrl+']) {
        expect(
          effectiveKeybinding({
            KeybindingAction.editorSave.id: broken,
          }, KeybindingAction.editorSave),
          KeybindingAction.editorSave.defaultValue,
          reason: 'value "$broken" should fall back',
        );
      }
    });
  });

  group('keybindingActivators', () {
    test('keeps the historical Ctrl twin while the action is unset', () {
      final activators = keybindingActivators(
        const {},
        KeybindingAction.editorSave,
      );
      expect(activators, hasLength(2));
      expect(activators.where((a) => a.meta).map((a) => a.trigger), [
        LogicalKeyboardKey.keyS,
      ]);
      expect(activators.where((a) => a.control).map((a) => a.trigger), [
        LogicalKeyboardKey.keyS,
      ]);
    });

    test('drops the twin once the user records a combination', () {
      final activators = keybindingActivators({
        KeybindingAction.editorSave.id: 'Ctrl+Alt+S',
      }, KeybindingAction.editorSave);
      expect(activators, hasLength(1));
      expect(activators.single.alt, isTrue);
      expect(activators.single.control, isTrue);
      expect(activators.single.trigger, LogicalKeyboardKey.keyS);
    });

    test('actions without a twin only ever answer one combination', () {
      expect(
        keybindingActivators(const {}, KeybindingAction.editorFind),
        hasLength(1),
      );
      expect(
        keybindingActivators(const {}, KeybindingAction.dialogCancel),
        hasLength(1),
      );
    });
  });

  group('KeybindingStore', () {
    test('records, resets and clears every override', () {
      final store = KeybindingStore();
      expect(store.state, isEmpty);

      store.set(KeybindingAction.editorSave.id, 'Ctrl+Alt+S');
      expect(store.state, {KeybindingAction.editorSave.id: 'Ctrl+Alt+S'});

      store.set(KeybindingAction.editorFind.id, 'Ctrl+Shift+F');
      expect(store.state, hasLength(2));

      store.reset(KeybindingAction.editorSave.id);
      expect(store.state, {KeybindingAction.editorFind.id: 'Ctrl+Shift+F'});

      store.resetAll();
      expect(store.state, isEmpty);
    });

    test('records a combination for an unknown action as nothing', () {
      final store = KeybindingStore();
      store.set('editor.nope', 'Ctrl+Alt+S');
      expect(store.state, isEmpty);
    });

    test('refuses a recording that cannot be parsed', () {
      final store = KeybindingStore();
      store.set(KeybindingAction.editorSave.id, 'Ctrl+F13');
      expect(store.state, isEmpty);
    });

    test('recording the platform default clears the override', () {
      final store = KeybindingStore({
        KeybindingAction.editorSave.id: 'Ctrl+Alt+S',
      });
      store.set(
        KeybindingAction.editorSave.id,
        KeybindingAction.editorSave.defaultValue,
      );
      expect(store.state, isEmpty);
    });

    test('restoring a session keeps ids this build does not know', () {
      final store = KeybindingStore();
      store.replaceAll({'editor.fromTheFuture': 'Ctrl+Alt+Y'});
      expect(store.state, {'editor.fromTheFuture': 'Ctrl+Alt+Y'});
    });
  });

  group('keybindingConflicts', () {
    test('finds nothing in the shipped defaults', () {
      expect(keybindingConflicts(const {}), isEmpty);
    });

    test('groups two actions recorded on the same combination', () {
      final overrides = {
        KeybindingAction.editorSave.id: 'Ctrl+Alt+K',
        KeybindingAction.editorFind.id: 'Ctrl+Alt+K',
      };
      final conflicts = keybindingConflicts(overrides);
      expect(conflicts, hasLength(1));
      expect(conflicts.values.single, [
        KeybindingAction.editorSave.id,
        KeybindingAction.editorFind.id,
      ]);
      expect(keybindingConflictsFor(overrides, KeybindingAction.editorSave), [
        KeybindingAction.editorFind,
      ]);
    });

    test('normalizes Cmd, Command, Meta, case and modifier order', () {
      for (final spelling in [
        'Cmd+S',
        'Command+S',
        'Meta+S',
        'cmd+s',
        'COMMAND+S',
        'Shift+Ctrl+Alt+S',
        'ctrl+alt+shift+S',
      ]) {
        final canonical = canonicalKeybinding(spelling);
        expect(canonical, isNotNull, reason: '"$spelling" should parse');
      }

      final overrides = {
        KeybindingAction.editorSave.id: 'Command+Alt+S',
        KeybindingAction.editorFind.id: 'Alt+Meta+S',
      };
      expect(keybindingConflicts(overrides), hasLength(1));

      final reordered = {
        KeybindingAction.editorSave.id: 'Shift+Ctrl+S',
        KeybindingAction.editorFind.id: 'ctrl+shift+s',
      };
      expect(keybindingConflicts(reordered), hasLength(1));
    });

    test('keeps Control and Command apart', () {
      final overrides = {
        KeybindingAction.editorSave.id: 'Command+S',
        KeybindingAction.editorFind.id: 'Ctrl+S',
      };
      expect(keybindingConflicts(overrides), isEmpty);
    });

    test('ignores an override that falls back to the default', () {
      // A corrupt recording is dropped by [effectiveKeybinding], so it cannot
      // create a phantom collision with whatever else holds the default.
      final overrides = {
        KeybindingAction.editorSave.id: 'Ctrl+F13',
        KeybindingAction.editorFind.id:
            KeybindingAction.editorFind.defaultValue,
      };
      expect(keybindingConflicts(overrides), isEmpty);
    });
  });

  group('labels', () {
    test('spell the command modifier the way the platform menus do', () {
      final label = keybindingLabel({
        KeybindingAction.editorSave.id: 'Command+Shift+S',
      }, KeybindingAction.editorSave);
      expect(label, usesCommandShortcut ? 'Cmd+Shift+S' : 'Command+Shift+S');
    });

    test('fall back to the default for an unusable recording', () {
      expect(
        keybindingLabel({
          KeybindingAction.editorSave.id: 'Ctrl+F13',
        }, KeybindingAction.editorSave),
        formatKeybindingLabel(KeybindingAction.editorSave.defaultValue),
      );
    });
  });
}
