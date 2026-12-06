import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:pyrite_ide/core/constants/corner_radius.dart';
import 'package:pyrite_ide/core/constants/editor_themes.dart';
import 'package:pyrite_ide/core/i18n/i18n_key.dart';
import 'package:pyrite_ide/core/i18n/i18n_provider.dart';
import 'package:pyrite_ide/core/services/app.dart';
import 'package:pyrite_ide/core/services/data_registry.dart';
import 'package:pyrite_ide/core/services/keybindings.dart';
import 'package:pyrite_ide/core/services/settings.dart';
import 'package:pyrite_ide/core/services/shortcut_utils.dart';
import 'package:pyrite_ide/shared/md3_widgets.dart';
import 'package:pyrite_ide/shared/studio_text.dart';

class EditorSettings extends ConsumerWidget {
  const EditorSettings({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activeThemeId = ref.watch(activePluginThemeId);
    final pluginTheme = activeThemeId == null
        ? null
        : ref.watch(dataRegistryProvider).getThemeById(activeThemeId);
    final editorThemeLocked = pluginTheme?.hasEditorStyles ?? false;
    final body = ListView(
      padding: EdgeInsets.all(12),
      children: [
        SettingsSection(
          title: I18nKey.settingsEditorFontSection,
          children: [
            ListTile(
              title: const UseText(I18nKey.settingsTerminalFont),
              subtitle: Text(ref.watch(editorTextFontProvider)),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showTextFontDialog(context, ref),
            ),

            ListTile(
              title: const UseText(I18nKey.settingsTerminalFontSize),
              subtitle: Text(
                "${ref.watch(editorFontSize).toStringAsFixed(0)} px",
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showFontSizeDialog(context),
            ),
          ],
        ),
        SettingsSection(
          title: I18nKey.settingsEditorThemeSection,
          description: I18nKey.settingsEditorThemeDescription,
          children: [
            ListTile(
              key: const Key('editor-theme-selector'),
              enabled: !editorThemeLocked,
              title: const UseText(I18nKey.settingsEditorColorScheme),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    editorThemeLocked
                        ? pluginTheme!.name
                        : findEditorThemeByKey(
                                ref.watch(editorThemeKey),
                              )?.label ??
                              "Atom One",
                  ),
                  if (editorThemeLocked)
                    const UseText(
                      I18nKey.settingsEditorThemePluginLocked,
                      maxLines: 2,
                    ),
                ],
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: editorThemeLocked
                  ? null
                  : () => showThemePickerDialog(context, ref),
            ),
          ],
        ),
        SettingsSection(
          title: I18nKey.settingsEditorUploadConfirmSection,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: SegmentedButton<String>(
                segments: const [
                  ButtonSegment(
                    value: 'toolbar',
                    icon: Icon(Icons.open_in_full),
                    label: UseText(I18nKey.settingsEditorFloatingToolbar),
                  ),
                  ButtonSegment(
                    value: 'dialog',
                    icon: Icon(Icons.chat_bubble_outline),
                    label: UseText(I18nKey.settingsEditorConfirmDialog),
                  ),
                ],
                selected: {ref.watch(uploadConfirmStyleProvider)},
                onSelectionChanged: (value) {
                  ref.read(uploadConfirmStyleProvider.notifier).state =
                      value.first;
                },
              ),
            ),
          ],
        ),
        const _KeybindingSettings(),
        SettingsSection(
          title: I18nKey.settingsEditorBehaviorSection,
          children: [
            SwitchListTile(
              title: const UseText(I18nKey.settingsEditorWordWrap),
              value: ref.watch(editorWordWrap),
              onChanged: (value) {
                ref.read(editorWordWrap.notifier).state = value;
              },
            ),

            SwitchListTile(
              title: const UseText(I18nKey.settingsEditorLineNumber),
              value: ref.watch(editorLineNumber),
              onChanged: (value) =>
                  ref.read(editorLineNumber.notifier).state = value,
            ),

            SwitchListTile(
              title: const UseText(I18nKey.settingsEditorGutterDivider),
              value: ref.watch(editorGutterDivider),
              onChanged: (value) =>
                  ref.read(editorGutterDivider.notifier).state = value,
            ),

            SwitchListTile(
              title: const UseText(I18nKey.settingsEditorSmoothCursor),
              value: ref.watch(editorSmoothCursor),
              onChanged: (value) =>
                  ref.read(editorSmoothCursor.notifier).state = value,
            ),

            SwitchListTile(
              title: const UseText(I18nKey.settingsEditorMinimap),
              subtitle: const UseText(I18nKey.settingsEditorMinimapSubtitle),
              value: ref.watch(editorMinimap),
              onChanged: (value) =>
                  ref.read(editorMinimap.notifier).state = value,
            ),

            SwitchListTile(
              title: const UseText(I18nKey.settingsEditorCodeFolding),
              value: ref.watch(editorCodeFolding),
              onChanged: (value) =>
                  ref.read(editorCodeFolding.notifier).state = value,
            ),

            SwitchListTile(
              title: const UseText(I18nKey.settingsEditorGuideLines),
              value: ref.watch(editorGuideLines),
              onChanged: (value) =>
                  ref.read(editorGuideLines.notifier).state = value,
            ),

            SwitchListTile(
              title: const UseText(I18nKey.settingsEditorLocalSuggestions),
              subtitle: const UseText(
                I18nKey.settingsEditorLocalSuggestionsSubtitle,
              ),
              value: ref.watch(editorLocalSuggestions),
              onChanged: (value) =>
                  ref.read(editorLocalSuggestions.notifier).state = value,
            ),

            SwitchListTile(
              title: const UseText(I18nKey.settingsEditorKeyboardSuggestions),
              value: ref.watch(editorKeyboardSuggestions),
              onChanged: (value) =>
                  ref.read(editorKeyboardSuggestions.notifier).state = value,
            ),

            SwitchListTile(
              title: const UseText(I18nKey.settingsEditorSpaceAsTab),
              value: ref.watch(editorUseSpaceAsTab),
              onChanged: (value) =>
                  ref.read(editorUseSpaceAsTab.notifier).state = value,
            ),

            ListTile(
              leading: const Icon(Icons.keyboard_tab),
              title: const UseText(I18nKey.settingsEditorTabSize),
              subtitle: Text(
                translateForWidgetWithReplacements(
                  ref,
                  I18nKey.settingsEditorTabSizeValue,
                  {'count': ref.watch(editorTabSize).toString()},
                ),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showIntSliderDialog(
                context,
                title: I18nKey.settingsEditorTabSize,
                value: ref.read(editorTabSize),
                min: 1,
                max: 8,
                onChanged: (value) =>
                    ref.read(editorTabSize.notifier).state = value,
              ),
            ),

            SwitchListTile(
              title: const UseText(I18nKey.settingsEditorFormatOnSave),
              value: ref.watch(editorFormatOnSave),
              onChanged: (value) =>
                  ref.read(editorFormatOnSave.notifier).state = value,
            ),
          ],
        ),
      ],
    );

    return Scaffold(
      appBar: AppBar(title: const UseText(I18nKey.settingsEditorTitle)),
      body: body,
    );
  }

  void showIntSliderDialog(
    BuildContext context, {
    required Object title,
    required int value,
    required int min,
    required int max,
    required ValueChanged<int> onChanged,
  }) async {
    var current = value;
    await showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) {
          return SimpleDialog(
            title: UseText(title),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
                child: Slider(
                  min: min.toDouble(),
                  max: max.toDouble(),
                  divisions: max - min,
                  // Same reason as the font-size slider: the value comes from
                  // persisted settings and may predate the current range.
                  value: current.clamp(min, max).toDouble(),
                  label: current.toString(),
                  onChanged: (next) {
                    setState(() => current = next.round());
                    onChanged(current);
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  void showTextFontDialog(BuildContext context, WidgetRef ref) async {
    final List<SimpleDialogOption> children = [];
    editorTextFonts.forEach((name, value) {
      final selected = ref.read(editorTextFontProvider) == name;
      children.add(
        SimpleDialogOption(
          child: ListTile(
            title: Text(
              getFontDisplayName(
                name,
                translate: (key, [replacements = const {}]) =>
                    translateInContextWithReplacements(
                      context,
                      key,
                      replacements,
                    ),
              ),
            ),
            subtitle: Text(
              "print('Pyrite IDE')",
              style: TextStyle(fontFamily: value.isEmpty ? null : value),
            ),
            trailing: selected ? const Icon(Icons.check) : null,
            minTileHeight: 0,
            onTap: (name == "custom")
                ? () {
                    customizationEditorTextFont();
                    context.pop(name);
                  }
                : () {
                    ref.read(editorTextFontProvider.notifier).state = name;
                    context.pop(name);
                  },
          ),
        ),
      );
    });
    await showDialog(
      context: context,
      builder: (context) => SimpleDialog(
        title: const UseText(I18nKey.settingsEditorSelectFont),
        children: children,
      ),
    );
  }

  void showFontSizeDialog(BuildContext context) async {
    await showDialog(
      context: context,
      builder: (context) => Consumer(
        builder: (context, ref, _) {
          final size = ref.watch(editorFontSize);
          return SimpleDialog(
            title: const UseText(I18nKey.settingsTerminalFontSize),
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(24, 0, 24, 12),
                child: Text(
                  "print('Pyrite IDE')",
                  style: TextStyle(
                    fontFamily:
                        editorTextFonts[ref.watch(editorTextFontProvider)],
                    fontSize: size,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Slider(
                  min: 10,
                  max: 28,
                  divisions: 18,
                  // A size saved by an older build (or hand-edited in
                  // settings.json) can sit outside the range; Slider asserts on
                  // that instead of clamping for us.
                  value: size.clamp(10.0, 28.0),
                  label: size.toStringAsFixed(0),
                  onChanged: (value) =>
                      ref.read(editorFontSize.notifier).state = value,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  void showThemePickerDialog(BuildContext context, WidgetRef ref) async {
    final currentKey = ref.read(editorThemeKey);
    final brightness = Theme.of(context).brightness;
    await showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const UseText(I18nKey.settingsEditorSelectTheme),
        content: SizedBox(
          width: 360,
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: editorThemes.length,
            itemBuilder: (context, index) {
              final entry = editorThemes[index];
              final selected = entry.key == currentKey;
              final previewTheme = resolveEditorTheme(entry, brightness);
              final bgColor =
                  previewTheme['root']?.backgroundColor ?? Colors.grey[900];
              final sampleStyle =
                  previewTheme['keyword'] ??
                  previewTheme['title'] ??
                  const TextStyle(color: Colors.blue);
              return ListTile(
                leading: Container(
                  width: 48,
                  height: 32,
                  decoration: BoxDecoration(
                    color: bgColor,
                    borderRadius: context.innerCorners,
                    border: Border.all(
                      color: Theme.of(context).colorScheme.outlineVariant,
                    ),
                  ),
                  child: Center(
                    child: Text(
                      "fn",
                      style: sampleStyle.copyWith(fontSize: 13),
                    ),
                  ),
                ),
                title: Text(entry.label),
                trailing: selected ? const Icon(Icons.check) : null,
                onTap: () {
                  ref.read(editorThemeKey.notifier).state = entry.key;
                  context.pop();
                },
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => context.pop(),
            child: const UseText(I18nKey.commonCancel),
          ),
        ],
      ),
    );
  }
}

/// The keybinding section: every rebindable action, grouped, plus a reset.
///
/// Driven by [KeybindingAction] rather than a hand-written list, so an action
/// added to the registry shows up here (and in the menus that read it) without
/// a second edit. Conflicts are recomputed from the whole map on every build,
/// which is what makes the warning follow an edit made two rows further up.
class _KeybindingSettings extends ConsumerWidget {
  const _KeybindingSettings();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final overrides = ref.watch(keybindingStoreProvider);
    return Column(
      children: [
        for (final group in KeybindingGroup.values)
          SettingsSection(
            title: _groupTitle(group),
            description: group == KeybindingGroup.workspace
                ? I18nKey.settingsEditorShortcutsDescription
                : null,
            children: [
              for (final action in keybindingActionsInGroup(group))
                ShortcutRecorderTile(
                  key: ValueKey('keybinding-${action.id}'),
                  title: action.labelKey,
                  value: keybindingLabel(overrides, action),
                  conflictLabels: [
                    for (final other in keybindingConflictsFor(
                      overrides,
                      action,
                    ))
                      translateForWidget(ref, other.labelKey),
                  ],
                  onChanged: (value) => ref
                      .read(keybindingStoreProvider.notifier)
                      .set(action.id, value),
                ),
              if (group == KeybindingGroup.dialog)
                ListTile(
                  leading: const Icon(Icons.settings_backup_restore),
                  title: const UseText(I18nKey.keybindingsResetAll),
                  onTap: () => _confirmResetAll(context, ref),
                ),
            ],
          ),
      ],
    );
  }

  I18nKey _groupTitle(KeybindingGroup group) => switch (group) {
    KeybindingGroup.workspace => I18nKey.keybindingsGroupWorkspace,
    KeybindingGroup.editor => I18nKey.keybindingsGroupEditor,
    KeybindingGroup.dialog => I18nKey.keybindingsGroupDialog,
  };

  /// Clears every override, behind a confirmation: the list has no undo, and a
  /// user who spent ten minutes rebinding keys would not expect one stray tap
  /// to throw that away.
  Future<void> _confirmResetAll(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const UseText(I18nKey.keybindingsResetAllConfirmTitle),
        content: const UseText(I18nKey.keybindingsResetAllConfirmBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const UseText(I18nKey.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const UseText(I18nKey.commonConfirm),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      ref.read(keybindingStoreProvider.notifier).resetAll();
    }
  }
}

class ShortcutRecorderTile extends StatefulWidget {
  const ShortcutRecorderTile({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.conflictLabels = const <String>[],
  });

  final Object title;
  final String value;
  final ValueChanged<String> onChanged;

  /// Translated names of the other actions bound to the same combination.
  ///
  /// Shown in the warning colour instead of refusing the recording: swapping
  /// two actions (A takes B's key, B takes A's) is a legitimate configuration,
  /// and only the user knows which of the two is meant to win.
  final List<String> conflictLabels;

  @override
  State<ShortcutRecorderTile> createState() => _ShortcutRecorderTileState();
}

class _ShortcutRecorderTileState extends State<ShortcutRecorderTile> {
  bool _recording = false;
  final _focusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocusChange);
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChange);
    _focusNode.dispose();
    super.dispose();
  }

  void _onFocusChange() {
    if (!_focusNode.hasFocus) {
      setState(() => _recording = false);
    }
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (!_recording || event is KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) {
      final key = event.logicalKey;
      final physicalKey = event.physicalKey;
      final isModifier =
          physicalKey == PhysicalKeyboardKey.controlLeft ||
          physicalKey == PhysicalKeyboardKey.controlRight ||
          physicalKey == PhysicalKeyboardKey.shiftLeft ||
          physicalKey == PhysicalKeyboardKey.shiftRight ||
          physicalKey == PhysicalKeyboardKey.altLeft ||
          physicalKey == PhysicalKeyboardKey.altRight ||
          physicalKey == PhysicalKeyboardKey.metaLeft ||
          physicalKey == PhysicalKeyboardKey.metaRight;
      if (isModifier) return KeyEventResult.ignored;

      final hardwareKeyboard = HardwareKeyboard.instance;
      final control = hardwareKeyboard.isControlPressed;
      final shift = hardwareKeyboard.isShiftPressed;
      final alt = hardwareKeyboard.isAltPressed;
      final meta = hardwareKeyboard.isMetaPressed;

      // Printable keys need a modifier: recording a bare "S" would make the
      // app swallow every "s" typed anywhere. Keys that stand on their own
      // (F5, arrows, Tab, Esc, ...) are recorded as they are, which is the
      // only way to bind them at all.
      if (!control && !shift && !alt && !meta && !_isStandaloneKey(key)) {
        return KeyEventResult.ignored;
      }

      final activator = SingleActivator(
        key,
        control: control,
        shift: shift,
        alt: alt,
        meta: meta,
      );
      widget.onChanged(activatorToString(activator));
      setState(() => _recording = false);
      _focusNode.unfocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Focus(
      focusNode: _focusNode,
      onKeyEvent: _onKeyEvent,
      child: ListTile(
        leading: Icon(_recording ? Icons.keyboard : Icons.keyboard_command_key),
        title: UseText(widget.title),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            UseText(
              _recording ? I18nKey.keybindingsRecordingHint : widget.value,
              style: TextStyle(
                fontFamily: 'monospace',
                color: _recording ? scheme.primary : null,
              ),
            ),
            if (!_recording && widget.conflictLabels.isNotEmpty)
              Text(
                translateInContextWithReplacements(
                  context,
                  I18nKey.keybindingsConflict,
                  {'names': widget.conflictLabels.join('、')},
                ),
                style: TextStyle(fontSize: 12, color: scheme.error),
              ),
          ],
        ),
        trailing: _recording
            // Recording used to be cancelled with Esc, which left Esc itself
            // unbindable. The button (and losing focus) replaces it.
            ? IconButton(
                icon: const Icon(Icons.close),
                tooltip: translateInContext(context, I18nKey.commonCancel),
                onPressed: () {
                  setState(() => _recording = false);
                  _focusNode.unfocus();
                },
              )
            : null,
        onTap: () {
          setState(() => _recording = true);
          _focusNode.requestFocus();
        },
      ),
    );
  }
}

/// Keys that carry a meaning of their own, so they can be recorded without a
/// modifier.
///
/// Enter, Space and Backspace are deliberately absent: a bare Enter would fire
/// the confirm action everywhere the recorder left it bound, and Space is the
/// key people press to scroll. Letters, digits and punctuation are excluded for
/// the same reason — a bare "S" would be swallowed in every text field.
///
/// A `final` set rather than `const`: `LogicalKeyboardKey` overrides `==`, and
/// a const collection may not hold such keys.
final Set<LogicalKeyboardKey> _standaloneKeys = {
  LogicalKeyboardKey.escape,
  LogicalKeyboardKey.tab,
  LogicalKeyboardKey.arrowUp,
  LogicalKeyboardKey.arrowDown,
  LogicalKeyboardKey.arrowLeft,
  LogicalKeyboardKey.arrowRight,
  LogicalKeyboardKey.home,
  LogicalKeyboardKey.end,
  LogicalKeyboardKey.pageUp,
  LogicalKeyboardKey.pageDown,
  LogicalKeyboardKey.insert,
  LogicalKeyboardKey.delete,
};

final RegExp _functionKeyLabel = RegExp(r'^F([1-9]|1[0-9]|2[0-4])$');

bool _isStandaloneKey(LogicalKeyboardKey key) =>
    _standaloneKeys.contains(key) || _functionKeyLabel.hasMatch(key.keyLabel);
