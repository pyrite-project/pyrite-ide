import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pyrite_ide/core/i18n/i18n_key.dart';
import 'package:pyrite_ide/core/services/logging/app_log.dart';
import 'package:pyrite_ide/core/services/shortcut_utils.dart';

/// The section of the settings page an action is listed under.
///
/// Grouping is presentation only; it exists so the settings page can show
/// "workspace" keys apart from "editor" keys without hardcoding a second list
/// of actions next to this one.
enum KeybindingGroup { workspace, editor, dialog }

/// Every keyboard action the user may rebind.
///
/// This enum is the single source of truth: the widgets that bind keys
/// (`FunctionPage`, `EditCore`), the settings page that records them, the
/// command palette rows that advertise them and the labels menus print all
/// read from here. Adding an action in one place is therefore enough, which is
/// what keeps a binding and its label from drifting apart.
///
/// [id] is the persisted identity and must never change: it is the key under
/// `shortcuts` in `settings.json`. [macDefault] / [otherDefault] are the
/// platform defaults and reproduce exactly what the IDE hardcoded before this
/// registry existed, so an upgrade changes nobody's muscle memory.
///
/// [dualModifier] marks the actions that used to answer *both* Ctrl and Cmd on
/// every platform. They still do while the action keeps its default (see
/// [keybindingActivators]); recording a custom combination replaces both.
enum KeybindingAction {
  workspaceCommandPalette(
    'workspace.commandPalette',
    I18nKey.keybindingsActionCommandPalette,
    KeybindingGroup.workspace,
    macDefault: 'Command+Shift+P',
    otherDefault: 'Ctrl+Shift+P',
    dualModifier: true,
  ),
  workspaceQuickOpen(
    'workspace.quickOpen',
    I18nKey.keybindingsActionQuickOpen,
    KeybindingGroup.workspace,
    macDefault: 'Command+P',
    otherDefault: 'Ctrl+P',
    dualModifier: true,
  ),
  workspaceReopenClosedTab(
    'workspace.reopenClosedTab',
    I18nKey.keybindingsActionReopenClosedTab,
    KeybindingGroup.workspace,
    macDefault: 'Command+Shift+T',
    otherDefault: 'Ctrl+Shift+T',
    dualModifier: true,
  ),
  workspaceSplitRight(
    'workspace.splitRight',
    I18nKey.keybindingsActionSplitRight,
    KeybindingGroup.workspace,
    macDefault: 'Command+\\',
    otherDefault: 'Ctrl+\\',
    dualModifier: true,
  ),
  workspaceSplitDown(
    'workspace.splitDown',
    I18nKey.keybindingsActionSplitDown,
    KeybindingGroup.workspace,
    macDefault: 'Command+Shift+\\',
    otherDefault: 'Ctrl+Shift+\\',
    dualModifier: true,
  ),
  workspaceCloseEditorGroup(
    'workspace.closeEditorGroup',
    I18nKey.keybindingsActionCloseEditorGroup,
    KeybindingGroup.workspace,
    macDefault: 'Command+Alt+W',
    otherDefault: 'Ctrl+Alt+W',
    dualModifier: true,
  ),
  editorSave(
    'editor.save',
    I18nKey.keybindingsActionSave,
    KeybindingGroup.editor,
    macDefault: 'Command+S',
    otherDefault: 'Ctrl+S',
    dualModifier: true,
  ),
  editorSaveAs(
    'editor.saveAs',
    I18nKey.keybindingsActionSaveAs,
    KeybindingGroup.editor,
    macDefault: 'Command+Shift+S',
    otherDefault: 'Ctrl+Shift+S',
    dualModifier: true,
  ),
  editorNewFile(
    'editor.newFile',
    I18nKey.keybindingsActionNewFile,
    KeybindingGroup.editor,
    macDefault: 'Command+N',
    otherDefault: 'Ctrl+N',
    dualModifier: true,
  ),
  editorOpenFile(
    'editor.openFile',
    I18nKey.keybindingsActionOpenFile,
    KeybindingGroup.editor,
    macDefault: 'Command+O',
    otherDefault: 'Ctrl+O',
    dualModifier: true,
  ),
  editorUploadFile(
    'editor.uploadFile',
    I18nKey.keybindingsActionUploadFile,
    KeybindingGroup.editor,
    macDefault: 'Command+U',
    otherDefault: 'Ctrl+U',
    dualModifier: true,
  ),
  editorRun(
    'editor.run',
    I18nKey.keybindingsActionRun,
    KeybindingGroup.editor,
    macDefault: 'Command+R',
    otherDefault: 'Ctrl+R',
    dualModifier: true,
  ),
  // Find and replace only ever bound the platform modifier (Cmd+F on Apple
  // platforms, Ctrl+F elsewhere), so they have no Ctrl/Cmd twin.
  editorFind(
    'editor.find',
    I18nKey.keybindingsActionFind,
    KeybindingGroup.editor,
    macDefault: 'Command+F',
    otherDefault: 'Ctrl+F',
  ),
  // Cmd+H is "hide window" on macOS, so the replace binding has always carried
  // Alt there.
  editorReplace(
    'editor.replace',
    I18nKey.keybindingsActionReplace,
    KeybindingGroup.editor,
    macDefault: 'Command+Alt+H',
    otherDefault: 'Ctrl+H',
  ),
  editorToggleComment(
    'editor.toggleComment',
    I18nKey.keybindingsActionToggleComment,
    KeybindingGroup.editor,
    macDefault: 'Command+/',
    otherDefault: 'Ctrl+/',
    dualModifier: true,
  ),
  dialogConfirm(
    'dialog.confirm',
    I18nKey.keybindingsActionConfirm,
    KeybindingGroup.dialog,
    // The confirm shortcut was never platform-specific: Enter is the same
    // physical key everywhere.
    macDefault: 'Ctrl+Enter',
    otherDefault: 'Ctrl+Enter',
  ),
  dialogCancel(
    'dialog.cancel',
    I18nKey.keybindingsActionCancel,
    KeybindingGroup.dialog,
    macDefault: 'Esc',
    otherDefault: 'Esc',
  );

  const KeybindingAction(
    this.id,
    this.labelKey,
    this.group, {
    required this.macDefault,
    required this.otherDefault,
    this.dualModifier = false,
  });

  /// Stable identity, persisted as the key of the `shortcuts` map.
  final String id;

  /// Human-readable name, translated at render time.
  final I18nKey labelKey;

  final KeybindingGroup group;

  /// Default combination on Apple platforms, where the primary modifier is
  /// Command.
  final String macDefault;

  /// Default combination everywhere else.
  final String otherDefault;

  /// Whether this action also answers the other platform modifier while it
  /// keeps its default, matching how it was bound before the registry.
  final bool dualModifier;

  /// The default combination for the platform the app is running on.
  String get defaultValue => usesCommandShortcut ? macDefault : otherDefault;

  /// Whether [overrides] carries a user-recorded combination for this action.
  bool isOverridden(Map<String, String> overrides) => overrides.containsKey(id);
}

/// Looks an action up by its persisted id, or null when the id is unknown.
///
/// Unknown ids are not an error: a `settings.json` written by a newer build can
/// name an action this one does not have, and that entry is simply ignored.
KeybindingAction? keybindingActionById(String id) {
  for (final action in KeybindingAction.values) {
    if (action.id == id) return action;
  }
  return null;
}

/// The actions of [group], in declaration order.
List<KeybindingAction> keybindingActionsInGroup(KeybindingGroup group) => [
  for (final action in KeybindingAction.values)
    if (action.group == group) action,
];

/// The combination in force for [action]: the user's recording, or the
/// platform default.
///
/// A stored value that cannot be parsed falls back to the default instead of
/// dropping the binding, so a hand-edited `settings.json` cannot silently make
/// "save" unreachable.
String effectiveKeybinding(
  Map<String, String> overrides,
  KeybindingAction action,
) {
  final raw = overrides[action.id]?.trim();
  if (raw == null || raw.isEmpty) return action.defaultValue;
  if (stringToActivator(raw) == null) {
    if (AppLog.atMostEvery(
      'keybinding.invalid.${action.id}',
      const Duration(seconds: 5),
    )) {
      AppLog.w(
        'keybinding',
        'ignored unusable binding "${overrides[action.id]}" for '
            '${action.id}; using the default ${action.defaultValue}',
      );
    }
    return action.defaultValue;
  }
  return raw;
}

/// The activator [action] is bound to right now, or null if even its default
/// cannot be parsed (which would be a bug in this file).
SingleActivator? keybindingActivator(
  Map<String, String> overrides,
  KeybindingAction action,
) => stringToActivator(effectiveKeybinding(overrides, action));

/// Every activator [action] should answer.
///
/// Normally one. Actions flagged [KeybindingAction.dualModifier] additionally
/// keep their historical Ctrl/Cmd twin while the user has not recorded a
/// combination of their own: before this registry, `Cmd+S` and `Ctrl+S` both
/// saved on macOS, and dropping one of them on upgrade would break muscle
/// memory. Recording a custom combination clears the override, so only the
/// recorded combination survives.
List<SingleActivator> keybindingActivators(
  Map<String, String> overrides,
  KeybindingAction action,
) {
  final activators = <SingleActivator>[?keybindingActivator(overrides, action)];
  if (!action.dualModifier || overrides.containsKey(action.id)) {
    return activators;
  }
  final twin = stringToActivator(
    usesCommandShortcut ? action.otherDefault : action.macDefault,
  );
  if (twin != null && !activators.contains(twin)) activators.add(twin);
  return activators;
}

/// The spelling to show the user for [binding].
///
/// Recordings store the full `Command` modifier name so they parse on every
/// platform, but Apple platforms label it `Cmd` the way their own menus do.
String formatKeybindingLabel(String binding) {
  if (!usesCommandShortcut) return binding;
  return binding.replaceAll('Command+', 'Cmd+').replaceAll('Meta+', 'Cmd+');
}

/// The display label for [action]'s effective combination.
String keybindingLabel(
  Map<String, String> overrides,
  KeybindingAction action,
) => formatKeybindingLabel(effectiveKeybinding(overrides, action));

/// A canonical spelling of [binding], used to compare two recordings.
///
/// The recorder and hand-edited files both reach this: `Cmd+S`, `Command+S`,
/// `Meta+s` and `ctrl+SHIFT+s` all normalize through
/// [stringToActivator]/[activatorToString], so modifier spelling, modifier
/// order and letter case cannot hide a collision. Control and Command stay
/// distinct — they are different physical keys.
String? canonicalKeybinding(String binding) {
  final activator = stringToActivator(binding);
  if (activator == null) return null;
  return activatorToString(activator).toLowerCase();
}

/// Combinations claimed by more than one action, keyed by canonical
/// combination, in [KeybindingAction] declaration order.
///
/// A conflict is not an error: swapping two actions (A takes B's key, B takes
/// A's) is a legitimate configuration, so the UI only warns. What actually
/// happens at runtime is decided by registration order, which is exactly why
/// the user has to be told.
Map<String, List<String>> keybindingConflicts(Map<String, String> overrides) {
  final byCombination = <String, List<String>>{};
  for (final action in KeybindingAction.values) {
    final canonical = canonicalKeybinding(
      effectiveKeybinding(overrides, action),
    );
    if (canonical == null) continue;
    byCombination.putIfAbsent(canonical, () => <String>[]).add(action.id);
  }
  return {
    for (final entry in byCombination.entries)
      if (entry.value.length > 1) entry.key: List.unmodifiable(entry.value),
  };
}

/// The actions [action] currently collides with, empty when it is alone.
List<KeybindingAction> keybindingConflictsFor(
  Map<String, String> overrides,
  KeybindingAction action,
) {
  for (final ids in keybindingConflicts(overrides).values) {
    if (!ids.contains(action.id)) continue;
    return [
      for (final id in ids)
        if (id != action.id) ?keybindingActionById(id),
    ];
  }
  return const [];
}

/// The user's recorded combinations, keyed by [KeybindingAction.id].
///
/// Only overrides live here; an action without an entry uses its platform
/// default, which means a future change to a default reaches everyone who
/// never recorded that action.
class KeybindingStore extends StateNotifier<Map<String, String>> {
  KeybindingStore([Map<String, String>? overrides])
    : super(Map<String, String>.unmodifiable(overrides ?? const {}));

  /// Records [value] for [id].
  ///
  /// Values that do not parse are refused rather than stored: a binding that
  /// cannot be turned back into an activator would leave the action
  /// unreachable, and the recorder only ever produces parseable strings.
  /// Recording the platform default clears the override instead of storing a
  /// copy of it, so a later change to that default still applies.
  void set(String id, String value) {
    final action = keybindingActionById(id);
    if (action == null) {
      AppLog.w('keybinding', 'ignored a binding for unknown action "$id"');
      return;
    }
    final trimmed = value.trim();
    if (stringToActivator(trimmed) == null) {
      AppLog.w('keybinding', 'ignored unusable binding "$value" for "$id"');
      return;
    }
    if (trimmed == action.defaultValue) {
      reset(id);
      return;
    }
    // Recording the same combination again must not look like a change: the
    // save path subscribes to this provider, and a new map identity would
    // schedule a rewrite of settings.json for nothing.
    if (state[id] == trimmed) return;
    state = Map<String, String>.unmodifiable({...state, id: trimmed});
  }

  void reset(String id) {
    if (!state.containsKey(id)) return;
    state = Map<String, String>.unmodifiable({...state}..remove(id));
  }

  void resetAll() {
    if (state.isEmpty) return;
    state = const <String, String>{};
  }

  /// Replaces every override, used when restoring a session.
  ///
  /// Entries that no longer parse or name an action this build does not know
  /// are kept as they are: [effectiveKeybinding] already falls back to the
  /// default for the former, and dropping the latter would erase a newer
  /// build's settings on a downgrade.
  void replaceAll(Map<String, String> overrides) {
    state = Map<String, String>.unmodifiable(overrides);
  }
}

final StateNotifierProvider<KeybindingStore, Map<String, String>>
keybindingStoreProvider =
    StateNotifierProvider<KeybindingStore, Map<String, String>>(
      (ref) => KeybindingStore(),
    );

/// The activator a widget should bind [id] to, or null for an unknown id.
///
/// Widgets that need every activator (the legacy Ctrl/Cmd twin included) use
/// [activatorsFor] instead.
SingleActivator? activatorFor(WidgetRef ref, String id) {
  final action = keybindingActionById(id);
  if (action == null) return null;
  return keybindingActivator(ref.watch(keybindingStoreProvider), action);
}

/// Every activator a widget should bind [id] to.
List<SingleActivator> activatorsFor(WidgetRef ref, String id) {
  final action = keybindingActionById(id);
  if (action == null) return const [];
  return keybindingActivators(ref.watch(keybindingStoreProvider), action);
}

/// The label a widget should show for [id].
String bindingLabel(WidgetRef ref, String id) {
  final action = keybindingActionById(id);
  if (action == null) return '';
  return keybindingLabel(ref.watch(keybindingStoreProvider), action);
}
