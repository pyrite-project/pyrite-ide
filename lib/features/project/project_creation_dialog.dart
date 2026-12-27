import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:pyrite_ide/core/i18n/i18n_key.dart';
import 'package:pyrite_ide/core/i18n/i18n_provider.dart';
import 'package:pyrite_ide/core/models/editor.dart';
import 'package:pyrite_ide/core/services/editor/editor_split.dart';
import 'package:pyrite_ide/core/services/file/canonical_path.dart';
import 'package:pyrite_ide/core/services/project/project_context.dart';
import 'package:pyrite_ide/core/services/project/project_creation.dart';
import 'package:pyrite_ide/shared/tabbed_view/unsaved_tab_guard.dart';

typedef _ProjectTranslate =
    String Function(I18nKey key, [Map<String, String> values]);

class ProjectCreationDialog extends ConsumerStatefulWidget {
  const ProjectCreationDialog({
    super.key,
    this.initialize = false,
    this.workspacePath,
    this.initialParentPath = '',
    this.pickDirectory,
  });

  final bool initialize;
  final String? workspacePath;
  final String initialParentPath;
  final Future<String?> Function()? pickDirectory;

  @override
  ConsumerState<ProjectCreationDialog> createState() =>
      _ProjectCreationDialogState();
}

class _ProjectCreationDialogState extends ConsumerState<ProjectCreationDialog> {
  late final TextEditingController _nameController;
  late final TextEditingController _locationController;
  ProjectKind _kind = ProjectKind.mpy;
  String _deviceRoot = mpyDefaultDeviceRoot;
  bool _submitting = false;
  bool _legacyPluginOnly = false;
  String? _applyError;

  @override
  void initState() {
    super.initState();
    final workspace = widget.workspacePath;
    _nameController = TextEditingController(
      text: widget.initialize && workspace != null
          ? p.basename(p.normalize(workspace))
          : '',
    );
    _locationController = TextEditingController(text: widget.initialParentPath);
    _nameController.addListener(_handleFieldChanged);
    _locationController.addListener(_handleFieldChanged);
    if (widget.initialize && workspace != null) {
      final hasPluginManifest = File(
        p.join(workspace, pluginManifestFileName),
      ).existsSync();
      final hasProjectManifest = File(
        p.join(workspace, projectConfigFileName),
      ).existsSync();
      if (hasPluginManifest && !hasProjectManifest) {
        _legacyPluginOnly = true;
        _kind = ProjectKind.plugin;
      }
    }
  }

  @override
  void dispose() {
    _nameController
      ..removeListener(_handleFieldChanged)
      ..dispose();
    _locationController
      ..removeListener(_handleFieldChanged)
      ..dispose();
    super.dispose();
  }

  void _handleFieldChanged() {
    if (!mounted) return;
    setState(() {
      _applyError = null;
    });
  }

  ProjectCreationPlan _planBlocker(String message) {
    final workspace = widget.workspacePath?.trim() ?? '';
    return ProjectCreationPlan(
      rootPath: '',
      kind: _kind,
      name: widget.initialize
          ? (workspace.isEmpty ? '' : p.basename(p.normalize(workspace)))
          : _nameController.text.trim(),
      deviceRoot: _kind == ProjectKind.mpy ? _deviceRoot : null,
      changes: const [],
      preserved: const [],
      blockers: [message],
    );
  }

  ProjectCreationPlan _buildPlan(_ProjectTranslate t) {
    if (widget.initialize) {
      final workspace = widget.workspacePath?.trim() ?? '';
      if (workspace.isEmpty) {
        return _planBlocker(t(I18nKey.projectBlockerNoWorkspace));
      }
      return planProjectCreation(
        rootPath: workspace,
        kind: _kind,
        name: p.basename(p.normalize(workspace)),
        deviceRoot: _deviceRoot,
      );
    }
    final location = _locationController.text.trim();
    if (location.isEmpty) {
      return _planBlocker(t(I18nKey.projectBlockerLocationEmpty));
    }
    final name = _nameController.text.trim();
    return planProjectCreation(
      rootPath: p.join(location, name),
      kind: _kind,
      name: name,
      deviceRoot: _deviceRoot,
    );
  }

  List<String> _collectUnsavedBlockers(
    ProjectCreationPlan plan, {
    required String Function(I18nKey key, Map<String, String> values) translate,
  }) {
    if (plan.changes.isEmpty) return const [];
    final targets = {
      for (final path in plan.writeTargets) canonicalLocalPath(path),
    };
    if (targets.isEmpty) return const [];
    final container = ProviderScope.containerOf(context, listen: false);
    final blockers = <String>[];
    for (final tab in allEditorTabs(container)) {
      if (!isTabUnsaved(tab)) continue;
      final value = editorTabValueOf(tab);
      if (value == null || value.isBoardFile == true) continue;
      final filePath = value.filePath;
      if (filePath.isEmpty) continue;
      if (!targets.contains(canonicalLocalPath(filePath))) continue;
      final displayPath =
          plan.rootPath.isNotEmpty && p.isWithin(plan.rootPath, filePath)
          ? p.relative(filePath, from: plan.rootPath)
          : filePath;
      blockers.add(
        translate(I18nKey.projectBlockerUnsavedEdit, {'path': displayPath}),
      );
    }
    return blockers;
  }

  Future<void> _pickLocation() async {
    final picker = widget.pickDirectory ?? getDirectoryPath;
    try {
      final picked = await picker();
      if (picked == null || picked.trim().isEmpty || !mounted) return;
      _locationController.text = picked;
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _applyError = translateInContextWithReplacements(
          context,
          I18nKey.projectPickFailed,
          {'error': '$error'},
        );
      });
    }
  }

  // 提交界面已展示的预览，避免重新生成计划导致额外写入。
  Future<void> _submit(ProjectCreationPlan plan) async {
    if (_submitting) return;
    String t(I18nKey key, [Map<String, String> values = const {}]) =>
        translateInContextWithReplacements(context, key, values);
    final unsaved = _collectUnsavedBlockers(plan, translate: t);
    if (!plan.canApply || unsaved.isNotEmpty) {
      setState(() {
        _applyError = null;
      });
      return;
    }
    setState(() {
      _submitting = true;
      _applyError = null;
    });
    try {
      final applied = await applyProjectCreation(plan);
      if (!mounted) return;
      Navigator.of(context).pop(applied);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _applyError = translateInContextWithReplacements(
          context,
          I18nKey.projectApplyFailed,
          {'error': '$error'},
        );
      });
    }
  }

  String _kindLabel(ProjectKind kind, _ProjectTranslate t) {
    return switch (kind) {
      ProjectKind.plain => t(I18nKey.fileWorkspacePlain),
      ProjectKind.mpy => t(I18nKey.projectKindMpy),
      ProjectKind.plugin => t(I18nKey.projectKindPlugin),
      ProjectKind.exp => t(I18nKey.fileWorkspaceExp),
    };
  }

  String _kindHint(ProjectKind kind, _ProjectTranslate t) {
    return switch (kind) {
      ProjectKind.plain => t(I18nKey.projectKindHintPlain),
      ProjectKind.mpy => t(I18nKey.projectKindHintMpy),
      ProjectKind.plugin => t(I18nKey.projectKindHintPlugin),
      ProjectKind.exp => t(I18nKey.projectKindHintExp),
    };
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final compact = MediaQuery.sizeOf(context).width < 420;
    final horizontal = compact ? 14.0 : 20.0;
    String t(I18nKey key, [Map<String, String> values = const {}]) =>
        translateForWidgetWithReplacements(ref, key, values);

    final plan = _buildPlan(t);
    final blockers = [
      ...plan.blockers,
      ..._collectUnsavedBlockers(plan, translate: t),
    ];
    final title = widget.initialize
        ? t(I18nKey.fileWorkspaceInit)
        : t(I18nKey.fileWorkspaceNew);
    final subtitle = widget.initialize
        ? t(I18nKey.projectInitializeSubtitle)
        : t(I18nKey.projectNewSubtitle);

    return PopScope(
      canPop: !_submitting,
      child: Dialog(
        key: const Key('project-creation-dialog'),
        insetPadding: EdgeInsets.all(compact ? 12 : 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(horizontal, 18, horizontal, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: Theme.of(context).textTheme.titleLarge),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(horizontal, 4, horizontal, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildKindSelector(t, scheme),
                      if (_kind == ProjectKind.mpy) ...[
                        const SizedBox(height: 12),
                        _buildDeviceRootSelector(t, scheme),
                      ],
                      const SizedBox(height: 12),
                      if (widget.initialize)
                        _buildDirectoryInfo(t, scheme)
                      else
                        _buildCreateFields(t),
                      const SizedBox(height: 14),
                      _buildPreview(plan, t, scheme),
                      if (blockers.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        _buildIssues(blockers, scheme),
                      ],
                      if (_applyError != null) ...[
                        const SizedBox(height: 10),
                        _buildIssues([_applyError!], scheme),
                      ],
                    ],
                  ),
                ),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(horizontal, 8, horizontal, 14),
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    TextButton(
                      key: const Key('project-cancel-button'),
                      onPressed: _submitting
                          ? null
                          : () => Navigator.of(context).pop(),
                      child: Text(t(I18nKey.projectCancel)),
                    ),
                    FilledButton(
                      key: const Key('project-confirm-button'),
                      onPressed: _submitting || blockers.isNotEmpty
                          ? null
                          : () => _submit(plan),
                      child: Text(
                        widget.initialize
                            ? t(I18nKey.projectConfirmInitialize)
                            : t(I18nKey.projectConfirmCreate),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildKindSelector(_ProjectTranslate t, ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final kind in const [
              ProjectKind.plain,
              ProjectKind.mpy,
              ProjectKind.plugin,
              ProjectKind.exp,
            ])
              ChoiceChip(
                key: Key('project-kind-${kind.name}'),
                label: Text(_kindLabel(kind, t)),
                selected: kind != ProjectKind.exp && _kind == kind,
                onSelected:
                    kind == ProjectKind.exp ||
                        (widget.initialize && kind == ProjectKind.plain) ||
                        _submitting ||
                        (_legacyPluginOnly && kind != ProjectKind.plugin)
                    ? null
                    : (_) {
                        setState(() {
                          _kind = kind;
                          _applyError = null;
                        });
                      },
              ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          _kindHint(_kind, t),
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }

  Widget _buildDeviceRootSelector(_ProjectTranslate t, ColorScheme scheme) {
    final isSrc = _deviceRoot == mpySrcDeviceRoot;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          t(I18nKey.projectDeviceRootLabel),
          style: Theme.of(context).textTheme.labelLarge,
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            ChoiceChip(
              key: const Key('project-device-root-.'),
              label: Text(t(I18nKey.projectDeviceRootDot)),
              selected: !isSrc,
              onSelected: _submitting
                  ? null
                  : (_) {
                      setState(() {
                        _deviceRoot = mpyDefaultDeviceRoot;
                        _applyError = null;
                      });
                    },
            ),
            ChoiceChip(
              key: const Key('project-device-root-src'),
              label: Text(t(I18nKey.projectDeviceRootSrc)),
              selected: isSrc,
              onSelected: _submitting
                  ? null
                  : (_) {
                      setState(() {
                        _deviceRoot = mpySrcDeviceRoot;
                        _applyError = null;
                      });
                    },
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          t(I18nKey.projectDeviceRootHint, {
            'path': isSrc ? '$mpySrcDeviceRoot/' : '.',
          }),
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }

  Widget _buildCreateFields(_ProjectTranslate t) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const Key('project-name-field'),
          controller: _nameController,
          enabled: !_submitting,
          decoration: InputDecoration(
            labelText: t(I18nKey.projectNameLabel),
            hintText: t(I18nKey.projectNameHint),
            border: const OutlineInputBorder(),
            isDense: true,
          ),
        ),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                key: const Key('project-location-field'),
                controller: _locationController,
                enabled: !_submitting,
                decoration: InputDecoration(
                  labelText: t(I18nKey.projectLocationLabel),
                  hintText: t(I18nKey.projectLocationHint),
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(width: 4),
            IconButton(
              key: const Key('project-pick-location'),
              tooltip: t(I18nKey.projectPickLocation),
              onPressed: _submitting ? null : _pickLocation,
              icon: const Icon(Icons.folder_open_outlined),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildDirectoryInfo(_ProjectTranslate t, ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          t(I18nKey.projectDirectoryLabel),
          style: Theme.of(context).textTheme.labelLarge,
        ),
        const SizedBox(height: 4),
        Text(
          widget.workspacePath ?? '',
          style: Theme.of(
            context,
          ).textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }

  Widget _buildPreview(
    ProjectCreationPlan plan,
    _ProjectTranslate t,
    ColorScheme scheme,
  ) {
    final rows = <Widget>[];
    for (final change in plan.changes) {
      final IconData iconData;
      final String text;
      switch (change.kind) {
        case ProjectChangeKind.createDirectory:
          iconData = Icons.create_new_folder_outlined;
          text = t(I18nKey.projectPreviewCreateDir, {
            'path': change.relativePath == '.'
                ? plan.rootPath
                : '${change.relativePath}/',
          });
        case ProjectChangeKind.createFile:
          iconData = Icons.note_add_outlined;
          text = t(I18nKey.projectPreviewCreateFile, {
            'path': change.relativePath,
          });
        case ProjectChangeKind.appendFile:
          iconData = Icons.edit_note_outlined;
          text = t(I18nKey.projectPreviewAppendFile, {
            'path': change.relativePath,
            'rule': projectPrivateIgnoreRule,
          });
      }
      rows.add(
        _previewRow(
          key: ValueKey('preview-${change.kind.name}-${change.relativePath}'),
          icon: iconData,
          color: scheme.primary,
          text: text,
        ),
      );
    }
    for (final preservedPath in plan.preserved) {
      rows.add(
        _previewRow(
          key: ValueKey('preview-keep-$preservedPath'),
          icon: Icons.push_pin_outlined,
          color: scheme.onSurfaceVariant,
          text: t(I18nKey.projectPreviewKeep, {'path': preservedPath}),
        ),
      );
    }
    return Container(
      key: const Key('project-preview'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            t(I18nKey.projectPreviewTitle),
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: 6),
          if (rows.isEmpty)
            Text(
              t(I18nKey.projectPreviewNoChanges),
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            )
          else
            ...rows,
        ],
      ),
    );
  }

  Widget _previewRow({
    required Key key,
    required IconData icon,
    required Color color,
    required String text,
  }) {
    return Padding(
      key: key,
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text, style: Theme.of(context).textTheme.bodySmall),
          ),
        ],
      ),
    );
  }

  Widget _buildIssues(List<String> messages, ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final message in messages)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.error_outline, size: 16, color: scheme.error),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    message,
                    style: Theme.of(
                      context,
                    ).textTheme.bodySmall?.copyWith(color: scheme.error),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
