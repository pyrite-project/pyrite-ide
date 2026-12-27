import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:pyrite_ide/core/i18n/i18n_key.dart';
import 'package:pyrite_ide/core/i18n/i18n_provider.dart';
import 'package:pyrite_ide/core/models/editor.dart';
import 'package:pyrite_ide/core/services/editor/editor_split.dart';
import 'package:pyrite_ide/core/services/editor/tabbed_view_controller_provider.dart';
import 'package:pyrite_ide/core/services/file/canonical_path.dart';
import 'package:pyrite_ide/core/services/file/file_provider.dart';
import 'package:pyrite_ide/core/services/message/ide_message.dart';
import 'package:pyrite_ide/core/services/project/project_context.dart';
import 'package:pyrite_ide/core/services/project/project_provider.dart';
import 'package:pyrite_ide/core/services/project/project_settings.dart';
import 'package:pyrite_ide/shared/tabbed_view/unsaved_tab_guard.dart';
import 'package:toml/toml.dart';

Future<void> showProjectSettings(
  BuildContext context,
  ProjectContext project,
) async {
  final ProjectSettings settings;
  try {
    settings = ProjectSettings.load(project);
  } on Exception {
    showIdeError(
      context,
      translateInContext(context, I18nKey.projectSettingsChanged),
    );
    return;
  }
  final saved = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ProjectSettingsDialog(settings),
  );
  if (saved == true && context.mounted) {
    showIdeSuccess(
      context,
      translateInContext(context, I18nKey.projectSettingsSaved),
    );
  }
}

class _ProjectSettingsDialog extends ConsumerStatefulWidget {
  const _ProjectSettingsDialog(this.settings);
  final ProjectSettings settings;

  @override
  ConsumerState<_ProjectSettingsDialog> createState() =>
      _ProjectSettingsDialogState();
}

class _ProjectSettingsDialogState
    extends ConsumerState<_ProjectSettingsDialog> {
  late final Directory? _workspace;
  late final Map<I18nKey, String> _initial;
  final _values = <I18nKey, String>{};
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _workspace = ref.read(fileProvider);
    final project = widget.settings.project;
    final plugin = widget.settings.plugin;
    _initial = {
      if (!project.legacyPlugin) I18nKey.projectNameLabel: project.name,
      if (project.kind == ProjectKind.mpy) ...{
        I18nKey.projectDeviceRootLabel: project.deviceFolder,
        I18nKey.projectDeviceEntry: project.entry ?? 'main.py',
      },
      if (plugin != null) ...{
        I18nKey.projectPluginName: plugin.name,
        I18nKey.projectPluginId: plugin.id,
        I18nKey.pluginsDetailVersion: plugin.version,
      },
    };
    _values.addAll(_initial);
  }

  void _checkBeforeWrite(Iterable<String> paths) {
    if (!mounted) throw const FormatException('设置已关闭');
    if (!identical(_workspace, ref.read(fileProvider)) ||
        _workspace == null ||
        !p.equals(_workspace.absolute.path, widget.settings.project.root)) {
      throw FormatException(
        translateInContext(context, I18nKey.projectSettingsChanged),
      );
    }
    final targets = paths.map(openFileIdentity).toSet();
    for (final tab in allEditorTabs(
      ProviderScope.containerOf(context, listen: false),
    )) {
      final value = editorTabValueOf(tab);
      if (value == null || value.isBoardFile == true || !isTabUnsaved(tab)) {
        continue;
      }
      if (targets.contains(openFileIdentity(value.filePath))) {
        throw FormatException(
          translateInContextWithReplacements(
            context,
            I18nKey.projectBlockerUnsavedEdit,
            {'path': p.basename(value.filePath)},
          ),
        );
      }
    }
  }

  void _updateOpenTabs(Map<String, String> writes) {
    final identities = writes.map(
      (path, text) => MapEntry(openFileIdentity(path), text),
    );
    for (final tab in allEditorTabs(
      ProviderScope.containerOf(context, listen: false),
    )) {
      final value = editorTabValueOf(tab);
      if (value == null ||
          value.type != 'file' ||
          value.isBoardFile == true ||
          isTabUnsaved(tab)) {
        continue;
      }
      final text = identities[openFileIdentity(value.filePath)];
      if (text == null) continue;
      value.editorController?.text = text;
      value.undoRedoController?.clear();
      ref.read(tabbedViewControllerProvider.notifier).afterFileSave(tab, text);
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    String? error;
    try {
      final writes = await widget.settings.save(
        name: _values[I18nKey.projectNameLabel],
        deviceRoot: _values[I18nKey.projectDeviceRootLabel],
        entry: _values[I18nKey.projectDeviceEntry],
        pluginName: _values[I18nKey.projectPluginName],
        pluginId: _values[I18nKey.projectPluginId],
        version: _values[I18nKey.pluginsDetailVersion],
        checkBeforeWrite: _checkBeforeWrite,
      );
      if (!mounted) return;
      _updateOpenTabs(writes);
      ref.invalidate(projectProvider);
      Navigator.pop(context, writes.isNotEmpty);
      return;
    } on TomlException {
      error = '清单格式有误，请检查 TOML 语法';
    } on FormatException catch (e) {
      error = e.message;
    } on FileSystemException catch (e) {
      error = '无法保存配置，请检查目录和写入权限：${e.message}';
    }
    if (mounted) {
      setState(() {
        _saving = false;
        _error = error;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = widget.settings;
    final project = settings.project;
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    String tr(I18nKey key) => translateForWidget(ref, key);
    final kind = switch (project.kind) {
      ProjectKind.mpy => I18nKey.projectKindMpy,
      ProjectKind.plugin => I18nKey.projectKindPlugin,
      ProjectKind.exp => I18nKey.fileWorkspaceExp,
      ProjectKind.plain => I18nKey.fileWorkspacePlain,
    };
    final modified = _initial.keys.any(
      (key) => _initial[key] != _values[key]?.trim(),
    );
    final compact = MediaQuery.sizeOf(context).width < 460;
    final padding = compact ? 16.0 : 24.0;
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        key: const Key('project-settings-dialog'),
        insetPadding: EdgeInsets.symmetric(
          horizontal: compact ? 12 : 32,
          vertical: 16,
        ),
        titlePadding: EdgeInsets.fromLTRB(padding, 20, padding, 0),
        contentPadding: EdgeInsets.fromLTRB(padding, 12, padding, 4),
        actionsPadding: EdgeInsets.fromLTRB(padding, 12, padding, 16),
        title: Text(tr(I18nKey.projectSettings)),
        scrollable: true,
        content: SizedBox(
          width: 472,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(tr(kind), style: theme.textTheme.labelLarge),
              const SizedBox(height: 4),
              SelectableText(project.root, style: muted),
              for (final key in _initial.keys) ...[
                const SizedBox(height: 16),
                TextFormField(
                  key: ValueKey(key),
                  initialValue: _initial[key],
                  enabled: !_saving,
                  autocorrect: false,
                  decoration: InputDecoration(
                    labelText: tr(key),
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (value) => setState(() {
                    _values[key] = value;
                    _error = null;
                  }),
                ),
                if (key == I18nKey.projectDeviceRootLabel) ...[
                  const SizedBox(height: 6),
                  Text(
                    translateForWidgetWithReplacements(
                      ref,
                      I18nKey.projectDeviceRootHint,
                      {'path': _values[key]!.trim()},
                    ),
                    style: muted,
                  ),
                ],
                if (key == I18nKey.projectPluginId &&
                    _values[key]?.trim() != _initial[key]) ...[
                  const SizedBox(height: 6),
                  Text(tr(I18nKey.projectPluginIdHint), style: muted),
                ],
              ],
              if (project.kind == ProjectKind.plugin &&
                  settings.plugin?.isV2 != true) ...[
                const SizedBox(height: 12),
                Text(
                  tr(
                    settings.plugin == null
                        ? I18nKey.projectPluginUnavailable
                        : I18nKey.projectLegacyHint,
                  ),
                  style: muted,
                ),
              ],
            ],
          ),
        ),
        actions: [
          if (_error != null)
            SizedBox(
              width: 472,
              child: Text(
                _error!,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context),
            child: Text(tr(I18nKey.commonCancel)),
          ),
          FilledButton(
            onPressed: modified && !_saving ? _save : null,
            child: Text(tr(I18nKey.projectSaveSettings)),
          ),
        ],
      ),
    );
  }
}
