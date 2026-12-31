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
import 'package:pyrite_ide/core/services/project/plugin_details.dart';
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
  bool _migrating = false;
  PluginDetails? _pluginDetails;
  String? _initialPluginSource;
  int _expLockedTaps = 0;
  bool get _expUnlocked => _expLockedTaps >= 5;
  String? _applyError;

  @override
  void initState() {
    super.initState();
    final workspace = widget.workspacePath?.trim() ?? '';
    final normalizedWorkspace = workspace.isEmpty
        ? null
        : p.normalize(workspace);
    if (widget.initialize && normalizedWorkspace != null) {
      final projectType = FileSystemEntity.typeSync(
        p.join(normalizedWorkspace, projectConfigFileName),
        followLinks: false,
      );
      final pluginType = FileSystemEntity.typeSync(
        p.join(normalizedWorkspace, pluginManifestFileName),
        followLinks: false,
      );
      if (projectType == FileSystemEntityType.notFound &&
          pluginType != FileSystemEntityType.notFound) {
        _migrating = true;
        _kind = ProjectKind.plugin;
        if (pluginType == FileSystemEntityType.file) {
          try {
            final source = File(
              p.join(normalizedWorkspace, pluginManifestFileName),
            ).readAsStringSync();
            _pluginDetails = PluginDetails.parse(source);
            _initialPluginSource = source;
          } on Exception {
            // 迁移计划会给出读取或解析失败的具体原因。
          }
        }
      }
    }
    final defaultName = _migrating
        ? _migrationDefaultName(normalizedWorkspace!)
        : widget.initialize && normalizedWorkspace != null
        ? p.basename(normalizedWorkspace)
        : '';
    _nameController = TextEditingController(text: defaultName);
    _locationController = TextEditingController(text: widget.initialParentPath);
    _nameController.addListener(_handleFieldChanged);
    _locationController.addListener(_handleFieldChanged);
  }

  String _migrationDefaultName(String workspacePath) {
    final manifestName = _pluginDetails?.name.trim() ?? '';
    if (manifestName.isNotEmpty) return manifestName;
    return p.basename(workspacePath);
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
      name: _migrating
          ? _nameController.text.trim()
          : widget.initialize
          ? (workspace.isEmpty ? '' : p.basename(p.normalize(workspace)))
          : _nameController.text.trim(),
      deviceRoot: _kind == ProjectKind.mpy ? _deviceRoot : null,
      changes: const [],
      preserved: const [],
      blockers: [message],
      migration: _migrating,
    );
  }

  ProjectCreationPlan _buildPlan(_ProjectTranslate t) {
    if (widget.initialize) {
      final workspace = widget.workspacePath?.trim() ?? '';
      if (workspace.isEmpty) {
        return _planBlocker(t(I18nKey.projectBlockerNoWorkspace));
      }
      if (_migrating) {
        final plan = planProjectMigration(
          rootPath: workspace,
          name: _nameController.text,
        );
        if (plan.canApply &&
            plan.pluginManifestSource != _initialPluginSource) {
          return _planBlocker(t(I18nKey.projectMigrateChanged));
        }
        return plan;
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
      for (final path in plan.writeTargets) openFileIdentity(path),
      if (plan.migration)
        openFileIdentity(p.join(plan.rootPath, pluginManifestFileName)),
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
      if (!targets.contains(openFileIdentity(filePath))) continue;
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

  // 提交当前计划，写入前由 applyProjectCreation 再次复核文件系统。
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

  void _handleExpTap() {
    if (!_expUnlocked) _expLockedTaps++;
    if (!_expUnlocked) return;
    setState(() {
      _kind = ProjectKind.exp;
      _applyError = null;
    });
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
    final title = _migrating
        ? t(I18nKey.projectMigrate)
        : widget.initialize
        ? t(I18nKey.fileWorkspaceInit)
        : t(I18nKey.fileWorkspaceNew);
    final subtitle = _migrating
        ? t(I18nKey.projectMigrateSubtitle)
        : widget.initialize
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
                      if (_migrating)
                        ..._buildMigrationBody(t, scheme)
                      else ...[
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
                      ],
                      if (blockers.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        _buildIssues(blockers, scheme),
                      ],
                      if (_applyError != null && blockers.isEmpty) ...[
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
                        _migrating
                            ? t(I18nKey.projectConfirmMigrate)
                            : widget.initialize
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
    final kinds = widget.initialize
        ? const [ProjectKind.plain, ProjectKind.mpy, ProjectKind.plugin]
        : const [
            ProjectKind.plain,
            ProjectKind.mpy,
            ProjectKind.plugin,
            ProjectKind.exp,
          ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final kind in kinds)
              if (kind == ProjectKind.exp)
                _buildExpChip(t, scheme)
              else
                ChoiceChip(
                  key: Key('project-kind-${kind.name}'),
                  label: Text(_kindLabel(kind, t)),
                  selected: _kind == kind,
                  onSelected:
                      (widget.initialize && kind == ProjectKind.plain) ||
                          _submitting
                      ? null
                      : (_) {
                          setState(() {
                            if (!_expUnlocked) _expLockedTaps = 0;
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

  Widget _buildExpChip(_ProjectTranslate t, ColorScheme scheme) {
    final chip = ChoiceChip(
      key: const Key('project-kind-exp'),
      label: Text(_kindLabel(ProjectKind.exp, t)),
      selected: _expUnlocked && _kind == ProjectKind.exp,
      labelStyle: _expUnlocked
          ? null
          : TextStyle(color: scheme.onSurfaceVariant.withValues(alpha: 0.7)),
      backgroundColor: _expUnlocked ? null : scheme.surfaceContainerHighest,
      side: _expUnlocked ? null : BorderSide(color: scheme.outlineVariant),
      onSelected: _submitting ? null : (_) => _handleExpTap(),
    );
    if (_expUnlocked) return chip;
    return Tooltip(
      message: 'Work In Progress...',
      waitDuration: Duration.zero,
      child: chip,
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

  List<Widget> _buildMigrationBody(_ProjectTranslate t, ColorScheme scheme) {
    final details = _pluginDetails;
    final id = details?.id.trim() ?? '';
    final version = details?.version.trim() ?? '';
    return [
      TextField(
        key: const Key('project-name-field'),
        controller: _nameController,
        enabled: !_submitting,
        decoration: InputDecoration(
          labelText: t(I18nKey.projectNameLabel),
          border: const OutlineInputBorder(),
          isDense: true,
        ),
      ),
      const SizedBox(height: 12),
      Container(
        key: const Key('project-migrate-details'),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _detailRow(
              key: const Key('project-migrate-id'),
              label: t(I18nKey.projectMigrateIdLabel),
              value: id.isEmpty ? '—' : id,
              scheme: scheme,
            ),
            _detailRow(
              key: const Key('project-migrate-version'),
              label: t(I18nKey.projectMigrateVersionLabel),
              value: version.isEmpty ? '—' : version,
              scheme: scheme,
            ),
            _detailRow(
              key: const Key('project-migrate-location'),
              label: t(I18nKey.projectLocationLabel),
              value: widget.workspacePath?.trim() ?? '',
              scheme: scheme,
            ),
          ],
        ),
      ),
      const SizedBox(height: 12),
      Container(
        key: const Key('project-migrate-notice'),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: scheme.secondaryContainer.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.info_outline, size: 18, color: scheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                [
                  t(I18nKey.projectMigrateNotice),
                  if (details?.isV2 == false) t(I18nKey.projectLegacyHint),
                ].join('\n'),
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ),
    ];
  }

  Widget _detailRow({
    required Key key,
    required String label,
    required String value,
    required ColorScheme scheme,
  }) {
    return Padding(
      key: key,
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 88,
            child: Text(
              label,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
          Expanded(
            child: Text(value, style: Theme.of(context).textTheme.bodyMedium),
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
