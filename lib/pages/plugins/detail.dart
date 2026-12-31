import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:pyrite_ide/core/constants/corner_radius.dart';
import 'package:pyrite_ide/core/i18n/i18n_key.dart';
import 'package:pyrite_ide/core/i18n/i18n_provider.dart';
import 'package:pyrite_ide/core/sdk/activation_manager.dart';
import 'package:pyrite_ide/core/sdk/contribution_registry.dart';
import 'package:pyrite_ide/core/sdk/plugin_config_store.dart';
import 'package:pyrite_ide/core/sdk/plugin_manager_provider.dart';
import 'package:pyrite_ide/core/sdk/plugin_metrics.dart';
import 'package:pyrite_ide/core/sdk/plugin_resources.dart';
import 'package:pyrite_ide/core/sdk/plugin_run_manager_provider.dart';
import 'package:pyrite_ide/core/sdk/types.dart';
import 'package:pyrite_ide/core/services/message/ide_message.dart';
import 'package:pyrite_ide/shared/dialog_form_fields.dart';
import 'package:pyrite_ide/shared/md3_widgets.dart';
import 'package:pyrite_ide/shared/studio_text.dart';

/// Monospace style for identifiers, versions and raw setting values.
///
/// Uses the bundled face so glyph widths line metrics are identical on every
/// platform, with the theme's own family behind it: JetBrainsMono has no CJK
/// glyphs, and values such as contribution titles may contain Chinese.
TextStyle _mono(ThemeData theme, [TextStyle? style]) {
  final family = theme.textTheme.bodyLarge?.fontFamily;
  return (style ?? const TextStyle()).copyWith(
    fontFamily: 'JetBrainsMono',
    fontFamilyFallback: [family ?? 'monospace'],
  );
}

/// Row width at which a setting row switches to its compact form.
const double _compactRowWidth = 600;

/// Full plugin detail page reached from the plugin center list.
class PluginDetailPage extends ConsumerWidget {
  const PluginDetailPage({super.key, required this.pluginId});

  final String pluginId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final plugin = ref.watch(pluginManagerProvider)[pluginId];
    if (plugin == null) {
      return Scaffold(
        appBar: AppBar(),
        body: Center(child: UseText(I18nKey.pluginsDetailMissing)),
      );
    }

    final isRunning = ref.watch(pluginRunManagerProvider)[plugin] != null;
    final activation = ref.watch(activationManagerProvider)[pluginId];
    final manifest = plugin.manifest;

    return Scaffold(
      appBar: AppBar(
        title: Text("插件详情")
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 880),
          child: ListView(
            padding: const EdgeInsets.all(12),
            children: [
              _PluginHeader(plugin: plugin, isRunning: isRunning),
              if (manifest == null) const _InvalidManifestBanner(),
              _MetadataSection(
                plugin: plugin,
                isRunning: isRunning,
                activation: activation,
              ),
              _PermissionsSection(plugin: plugin),
              if (manifest != null) _ContributionsSection(pluginId: pluginId),
              _MetricsSection(pluginId: pluginId),
              if (manifest != null) _ConfigurationSection(pluginId: pluginId),
            ],
          ),
        ),
      ),
    );
  }
}

String pluginStatusText(WidgetRef ref, PluginStatus status) {
  final key = switch (status) {
    PluginStatus.usable => I18nKey.pluginsStatusUsable,
    PluginStatus.installing => I18nKey.pluginsStatusInstalling,
    PluginStatus.disabled => I18nKey.pluginsStatusDisabled,
    PluginStatus.uninstalled => I18nKey.pluginsStatusUninstalled,
  };
  return translateForWidget(ref, key);
}

String pluginTypeText(WidgetRef ref, PluginType type) {
  final key = switch (type) {
    PluginType.ui => I18nKey.pluginsTypeUi,
    PluginType.service => I18nKey.pluginsTypeService,
    PluginType.data => I18nKey.pluginsTypeData,
  };
  return translateForWidget(ref, key);
}

/// Read-only label/value row shared by the overview, permissions, contributions
/// and diagnostics sections. On a narrow row the value moves under its label.
class _InfoRow extends StatelessWidget {
  const _InfoRow(this.label, this.value, {this.mono = true, this.labelStyle});

  final Object label;
  final String value;
  final bool mono;
  final TextStyle? labelStyle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final valueStyle = theme.textTheme.bodySmall?.copyWith(
      color: scheme.onSurface,
    );
    final labelText = UseText(
      label,
      style:
          labelStyle ??
          theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
    );
    final valueText = Text(
      value,
      style: mono ? _mono(theme, valueStyle) : valueStyle,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
      // The section lays its children out with a loose cross axis, so the row
      // claims the full width itself; otherwise the stacked layout shrinks to
      // its text and gets centred in the section.
      child: SizedBox(
        width: double.infinity,
        child: LayoutBuilder(
          builder: (context, constraints) => constraints.maxWidth < 420
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [labelText, const SizedBox(height: 2), valueText],
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    SizedBox(width: 128, child: labelText),
                    const SizedBox(width: 12),
                    Expanded(child: valueText),
                  ],
                ),
        ),
      ),
    );
  }
}

/// Muted placeholder row for a section with nothing to list.
class _EmptyRow extends StatelessWidget {
  const _EmptyRow(this.label);

  final Object label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: SizedBox(
        width: double.infinity,
        child: UseText(
          label,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

/// Full-width, selectable error text shown under the section rows.
class _ErrorBlock extends StatelessWidget {
  const _ErrorBlock(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: SizedBox(
        width: double.infinity,
        child: SelectableText(
          text,
          style: _mono(
            theme,
            theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
          ),
        ),
      ),
    );
  }
}

class _PluginIcon extends StatelessWidget {
  const _PluginIcon({required this.plugin, required this.size});

  final Plugin plugin;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = context.innerCorners;
    final icons = plugin.manifest?.icons;
    if (icons == null) return _placeholder(scheme, radius);
    return ClipRRect(
      borderRadius: radius,
      child: PluginAssetImage(
        pluginId: plugin.id,
        assetPath: icons.full,
        revision: plugin.version,
        width: size,
        height: size,
        fallback: _placeholder(scheme, radius),
      ),
    );
  }

  Widget _placeholder(ColorScheme scheme, BorderRadius radius) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: scheme.surfaceContainerHighest,
      borderRadius: radius,
    ),
    child: Icon(
      Icons.extension_outlined,
      size: size * 0.55,
      color: scheme.onSurfaceVariant,
    ),
  );
}

/// Extension-page style header: icon, name, status, publisher line and the
/// lifecycle actions.
class _PluginHeader extends ConsumerWidget {
  const _PluginHeader({required this.plugin, required this.isRunning});

  final Plugin plugin;
  final bool isRunning;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _PluginIcon(plugin: plugin, size: 56),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        Text(
                          plugin.name,
                          style: theme.textTheme.titleLarge
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      [
                        if (plugin.author.isNotEmpty) plugin.author,
                        plugin.version,
                      ].join(' - '),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    if (plugin.description.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Text(
                        plugin.description,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _Actions(plugin: plugin, isRunning: isRunning),
        ],
      ),
    );
  }
}

class _InvalidManifestBanner extends StatelessWidget {
  const _InvalidManifestBanner();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: scheme.errorContainer,
          borderRadius: context.outerCorners,
        ),
        child: Row(
          children: [
            Icon(Icons.error_outline, size: 20, color: scheme.onErrorContainer),
            const SizedBox(width: 12),
            Expanded(
              child: UseText(
                I18nKey.pluginsDetailManifestInvalid,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onErrorContainer,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MetadataSection extends ConsumerWidget {
  const _MetadataSection({
    required this.plugin,
    required this.isRunning,
    required this.activation,
  });

  final Plugin plugin;
  final bool isRunning;
  final ActivationRecord? activation;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final error = activation?.error;
    return SettingsSection(
      title: I18nKey.pluginsDetailOverview,
      children: [
        _InfoRow(I18nKey.pluginsDetailId, plugin.id),
        _InfoRow(I18nKey.pluginsDetailVersion, plugin.version),
        if (plugin.author.isNotEmpty)
          _InfoRow(I18nKey.pluginsDetailAuthor, plugin.author, mono: false),
        _InfoRow(
          I18nKey.pluginsDetailType,
          pluginTypeText(ref, plugin.type),
          mono: false,
        ),
        _InfoRow(
          I18nKey.pluginsDetailStatus,
          pluginStatusText(ref, plugin.status),
          mono: false,
        ),
        _InfoRow(
          I18nKey.pluginsDetailRunning,
          translateForWidget(
            ref,
            isRunning ? I18nKey.commonYes : I18nKey.commonNo,
          ),
          mono: false,
        ),
        if (activation != null)
          _InfoRow(I18nKey.pluginsDetailActivation, activation!.state.name),
        if (plugin.description.isNotEmpty)
          _InfoRow(
            I18nKey.pluginsDetailDescription,
            plugin.description,
            mono: false,
          ),
        if (error != null) _ErrorBlock('$error'),
      ],
    );
  }
}

class _PermissionsSection extends ConsumerWidget {
  const _PermissionsSection({required this.plugin});

  final Plugin plugin;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final declared = plugin.declaredPermissions;
    return SettingsSection(
      title: I18nKey.pluginsDetailPermissions,
      children: declared.isEmpty
          ? const [_EmptyRow(I18nKey.pluginsDetailPermissionsNone)]
          : [
              for (final resource in declared.keys.toList()..sort())
                _InfoRow(
                  resource,
                  (declared[resource]!.toList()..sort()).join(', '),
                  labelStyle: _mono(
                    theme,
                    theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
    );
  }
}

class _ContributionsSection extends ConsumerWidget {
  const _ContributionsSection({required this.pluginId});

  final String pluginId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final registry = ref.watch(contributionRegistryProvider);
    final rows = <Widget>[];
    void add<T>(
      I18nKey label,
      List<RegisteredContribution<T>> entries,
      String Function(T) describe,
    ) {
      for (final entry in entries) {
        if (entry.pluginId == pluginId) {
          rows.add(_InfoRow(label, describe(entry.value)));
        }
      }
    }

    String describe(Object value) {
      final typed = value as dynamic;
      return '${typed.title} (${typed.id})';
    }

    add(I18nKey.pluginsDetailNavigation, registry.navigation.all, describe);
    add(I18nKey.pluginsDetailViews, registry.views.all, describe);
    add(I18nKey.pluginsDetailCommands, registry.commands.all, describe);
    return SettingsSection(
      title: I18nKey.pluginsDetailContributions,
      children: rows.isEmpty
          ? const [_EmptyRow(I18nKey.pluginsDetailContributionsNone)]
          : rows,
    );
  }
}

class _MetricsSection extends ConsumerWidget {
  const _MetricsSection({required this.pluginId});

  final String pluginId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final metrics = ref.watch(pluginMetricsProvider).forPlugin(pluginId);
    return SettingsSection(
      title: I18nKey.pluginsDiagnostics,
      children: metrics == null
          ? const [_EmptyRow(I18nKey.pluginsDiagnosticsEmpty)]
          : [
              _InfoRow(I18nKey.pluginsMetricState, metrics.state),
              _InfoRow('Session', metrics.sessionId),
              _InfoRow('Generation', '${metrics.generation}'),
              _InfoRow(
                I18nKey.pluginsMetricActivation,
                '${metrics.activationDuration?.inMilliseconds ?? '-'} ms',
              ),
              _InfoRow(
                I18nKey.pluginsMetricMessages,
                translateForWidgetWithReplacements(
                  ref,
                  I18nKey.pluginsMetricMessagesValue,
                  {
                    'sent': '${metrics.messagesSent}',
                    'received': '${metrics.messagesReceived}',
                  },
                ),
                mono: false,
              ),
              _InfoRow(
                'RPC p50 / p95',
                '${metrics.rpcP50Ms ?? '-'} / ${metrics.rpcP95Ms ?? '-'} ms',
              ),
              _InfoRow(
                I18nKey.pluginsMetricQueue,
                'event ${metrics.eventQueueDepth}/${metrics.eventQueueHighWater}, '
                'control ${metrics.controlQueueDepth}/${metrics.controlQueueHighWater}, '
                'patch ${metrics.patchQueueDepth}/${metrics.patchQueueHighWater}',
              ),
              _InfoRow(
                I18nKey.pluginsMetricFailures,
                'timeout ${metrics.timeouts}, cancel ${metrics.cancellations}, '
                'drop ${metrics.drops}, error ${metrics.errors}',
              ),
              if (metrics.lastError != null)
                _ErrorBlock(
                  '${metrics.lastError}\n${metrics.lastTraceback ?? ''}',
                ),
            ],
    );
  }
}

/// The plugin's own settings: filter bar, then one row per setting.
///
/// Rows narrow themselves down below [_compactRowWidth], where the control
/// moves under the title and scalar values are edited through a dialog.
class _ConfigurationSection extends ConsumerStatefulWidget {
  const _ConfigurationSection({required this.pluginId});

  final String pluginId;

  @override
  ConsumerState<_ConfigurationSection> createState() =>
      _ConfigurationSectionState();
}

class _ConfigurationSectionState extends ConsumerState<_ConfigurationSection> {
  final TextEditingController _search = TextEditingController();

  List<Map<String, dynamic>> _items = const [];
  var _loading = true;
  var _onlyModified = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _ConfigurationSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pluginId != widget.pluginId) {
      _search.clear();
      _onlyModified = false;
      _items = const [];
      _loading = true;
      _load();
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    List<Map<String, dynamic>> items;
    try {
      items = await ref.read(pluginConfigStoreProvider).list(widget.pluginId);
    } catch (_) {
      // A failed read leaves the section empty instead of blocking the page.
      items = const [];
    }
    if (!mounted) return;
    setState(() {
      _items = items;
      _loading = false;
    });
  }

  Future<void> _set(String id, Object? value) async {
    try {
      await ref.read(pluginConfigStoreProvider).set(widget.pluginId, id, value);
    } catch (error) {
      if (!mounted) return;
      showIdeError(
        context,
        translateInContextWithReplacements(
          context,
          I18nKey.pluginsDetailSaveFailed,
          {'error': '$error'},
        ),
      );
    }
    await _load();
  }

  List<Map<String, dynamic>> get _visible {
    final query = _search.text.trim().toLowerCase();
    return [
      for (final item in _items)
        if (!_onlyModified || _isModified(item))
          if (query.isEmpty || _matches(item, query)) item,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visible;
    final modifiedCount = _items.where(_isModified).length;
    return SettingsSection(
      title: I18nKey.pluginsDetailConfiguration,
      children: [
        if (_items.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: _filterBar(modifiedCount),
          ),
          const SectionDivider(),
        ],
        // A static placeholder rather than a spinner: settings load from a
        // local file and an indeterminate indicator would keep scheduling
        // frames for as long as it stays mounted.
        if (_loading)
          const _EmptyRow(I18nKey.pluginsDetailLoading)
        else if (_items.isEmpty)
          const _EmptyRow(I18nKey.pluginsDetailConfigurationNone)
        else if (visible.isEmpty)
          _noMatch(Theme.of(context))
        else
          ..._rows(visible),
      ],
    );
  }

  /// One row per visible setting, separated by a hairline. Each row closes
  /// over its own id and default so callbacks stay bound to their setting when
  /// the visible list changes.
  List<Widget> _rows(List<Map<String, dynamic>> items) {
    final rows = <Widget>[];
    for (final item in items) {
      final id = item['id']?.toString() ?? '';
      final fallback = item['default'];
      if (rows.isNotEmpty) rows.add(const SectionDivider());
      rows.add(
        _SettingRow(
          item: item,
          onChanged: (value) => _set(id, value),
          onReset: fallback == null ? null : () => _set(id, fallback),
        ),
      );
    }
    return rows;
  }

  /// The settings search box. The clear button keeps its decoration slot in
  /// every state -- only its visibility flips -- so the box never resizes
  /// while typing.
  Widget _searchField() {
    return TextField(
      controller: _search,
      decoration: InputDecoration(
        prefixIcon: const Icon(Icons.search),
        hintText: translateForWidget(ref, I18nKey.pluginsDetailSearchSettings),
        suffixIcon: IgnorePointer(
          ignoring: _search.text.isEmpty,
          child: AnimatedOpacity(
            opacity: _search.text.isEmpty ? 0.0 : 1.0,
            duration: const Duration(milliseconds: 120),
            child: TooltipAnchor(
              message: translateForWidget(ref, I18nKey.commonClose),
              child: IconButton(
                icon: const Icon(Icons.close),
                onPressed: () {
                  _search.clear();
                  setState(() {});
                },
              ),
            ),
          ),
        ),
      ),
      onChanged: (_) => setState(() {}),
    );
  }

  Widget _filterBar(int modifiedCount) {
    final filter = SegmentedButton<bool>(
      showSelectedIcon: false,
      segments: [
        ButtonSegment<bool>(
          value: false,
          label: UseText(I18nKey.pluginsDetailFilterAll),
        ),
        ButtonSegment<bool>(
          value: true,
          label: Text(
            '${translateForWidget(ref, I18nKey.pluginsDetailFilterModified)}'
            '($modifiedCount)',
          ),
        ),
      ],
      selected: {_onlyModified},
      onSelectionChanged: (next) => setState(() => _onlyModified = next.first),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= _compactRowWidth) {
          return Row(
            children: [
              Expanded(child: _searchField()),
              const SizedBox(width: 10),
              filter,
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _searchField(),
            const SizedBox(height: 8),
            Align(alignment: AlignmentDirectional.centerEnd, child: filter),
          ],
        );
      },
    );
  }

  Widget _noMatch(ThemeData theme) {
    final scheme = theme.colorScheme;
    return SizedBox(
      width: double.infinity,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 28, 16, 28),
        child: Column(
          children: [
            Icon(
              Icons.filter_alt_off_outlined,
              size: 28,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: 10),
            UseText(
              I18nKey.pluginsDetailNoMatch,
              style: theme.textTheme.bodyMedium
            ),
            const SizedBox(height: 4),
            UseText(
              I18nKey.pluginsDetailNoMatchHint,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  static bool _isModified(Map<String, dynamic> item) =>
      jsonEncode(item['value']) != jsonEncode(item['default']);

  static bool _matches(Map<String, dynamic> item, String query) {
    for (final key in const ['title', 'id', 'description', 'type']) {
      if ((item[key]?.toString().toLowerCase() ?? '').contains(query)) {
        return true;
      }
    }
    return false;
  }
}

/// Uniform placeholder shown instead of a stored password. A fixed length so
/// even the value's length is not revealed.
const String _passwordMask = '••••••••';

/// One setting: title, description, id, then the control for its type.
///
/// A wide row edits the value in place; a narrow row stacks the value and a
/// small edit button that opens the editor dialog.
class _SettingRow extends StatelessWidget {
  const _SettingRow({
    required this.item,
    required this.onChanged,
    required this.onReset,
  });

  final Map<String, dynamic> item;
  final ValueChanged<Object?> onChanged;
  final VoidCallback? onReset;

  String get _id => item['id']?.toString() ?? '';
  String get _title => (item['title']?.toString() ?? '').isEmpty
      ? _id
      : item['title']!.toString();
  String get _type => item['type']?.toString() ?? 'string';
  String get _description => item['description']?.toString() ?? '';
  Object? get _value => item['value'];
  Object? get _default => item['default'];
  bool get _isPassword => _type == 'password';
  bool get _isStructured => _type == 'array' || _type == 'object';
  bool get _isNumeric => _type == 'integer' || _type == 'number';

  List<Object?> get _enumValues =>
      (item['enum'] as List<dynamic>?)?.cast<Object?>() ?? const [];

  bool get _modified => jsonEncode(_value) != jsonEncode(_default);

  /// Whether the setting holds nothing at all. A password counts as unset only
  /// when its string is empty.
  bool get _isEmpty =>
      _value == null || (_isPassword && (_value?.toString() ?? '').isEmpty);

  /// Text the row shows for its value. Passwords never render their string.
  String get _valueText {
    if (!_isPassword) return _display(_value);
    return (_value?.toString() ?? '').isEmpty ? '' : _passwordMask;
  }

  /// Text an editable control starts from, including a password's real value.
  String get _editableText {
    final value = _value;
    if (value == null) return '';
    return value is String ? value : jsonEncode(value);
  }

  I18nKey get _editLabel {
    if (_isPassword) return I18nKey.pluginsDetailEditPassword;
    if (_isStructured) return I18nKey.pluginsDetailEditJson;
    return I18nKey.pluginsDetailEditValue;
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= _compactRowWidth;
          final controlWidth = (constraints.maxWidth * 0.42).clamp(
            200.0,
            360.0,
          );
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: wide
                ? _wideLayout(context, controlWidth)
                : _compactLayout(context),
          );
        },
      ),
    );
  }

  /// Label block: title, description, setting id.
  Widget _label(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          _title,
          style: theme.textTheme.titleSmall
        ),
        if (_description.isNotEmpty) ...[
          const SizedBox(height: 3),
          Text(
            _description,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: 5),
        Text(
          _id,
          style: _mono(
            theme,
            theme.textTheme.labelSmall?.copyWith(color: scheme.outline),
          ),
        ),
      ],
    );
  }

  /// Label on the left, control in a fixed column on the right.
  Widget _wideLayout(BuildContext context, double controlWidth) {
    return Row(
      children: [
        Expanded(child: _label(context)),
        const SizedBox(width: 12),
        // The reset slot keeps its width whether or not the button is shown so
        // a newly modified row never shifts its control.
        SizedBox(
          width: 36,
          child: _modified && onReset != null
              ? _resetButton(context, onReset!)
              : null,
        ),
        SizedBox(width: controlWidth, child: _wideControl(context)),
      ],
    );
  }

  /// Label above the control, because a field wide enough to type into would
  /// leave nothing for the title.
  Widget _compactLayout(BuildContext context) {
    if (_type == 'boolean') {
      return Row(
        children: [
          Expanded(child: _label(context)),
          const SizedBox(width: 12),
          Switch(value: _value == true, onChanged: onChanged),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _label(context),
        const SizedBox(height: 8),
        if (_enumValues.isNotEmpty)
          _enumControl(context)
        else
          _compactValueRow(context),
      ],
    );
  }

  Widget _wideControl(BuildContext context) {
    if (_type == 'boolean') {
      return Align(
        alignment: AlignmentDirectional.centerEnd,
        child: Switch(value: _value == true, onChanged: onChanged),
      );
    }
    if (_enumValues.isNotEmpty) return _enumControl(context);
    return _inlineField(context);
  }

  /// Value plus a small edit button, which opens the editor dialog.
  Widget _compactValueRow(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final empty = _isEmpty;
    return Row(
      children: [
        Expanded(
          child: Text(
            empty
                ? translateInContext(context, I18nKey.pluginsDetailUnset)
                : _valueText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.end,
            // "Not set" is prose, so it keeps the UI font.
            style: empty
                ? theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  )
                : _mono(
                    theme,
                    theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurface,
                    ),
                  ),
          ),
        ),
        if (_modified && onReset != null) _resetButton(context, onReset!),
        TooltipAnchor(
          message: translateInContext(context, _editLabel),
          child: IconButton(
            icon: Icon(_isPassword ? Icons.key_outlined : Icons.edit_outlined),
            onPressed: () => _openEditor(context),
            visualDensity: VisualDensity.compact,
          ),
        ),
      ],
    );
  }

  Widget _resetButton(BuildContext context, VoidCallback onReset) {
    return TooltipAnchor(
      message: translateInContext(context, I18nKey.pluginsDetailResetToDefault),
      child: IconButton(
        icon: const Icon(Icons.restart_alt),
        onPressed: onReset,
        color: Theme.of(context).colorScheme.primary,
        visualDensity: VisualDensity.compact,
      ),
    );
  }

  /// The value, edited in place. Keyed by setting id so the text follows its
  /// own setting when the search filter reorders or drops rows around it.
  Widget _inlineField(BuildContext context) {
    return _SettingField(
      key: ValueKey(_id),
      text: _editableText,
      hintText: translateInContext(context, I18nKey.pluginsDetailUnset),
      obscure: _isPassword,
      multiline: _isStructured,
      numeric: _isNumeric,
      onCommit: (text) => _applyText(context, text),
    );
  }

  bool _differs(Object? value) => jsonEncode(value) != jsonEncode(_value);

  /// Parses and applies [text] for this setting's type, returning the error
  /// message when it is rejected. Used by both the inline field and the editor
  /// dialog, so validation lives in one place.
  ///
  /// An unchanged value is dropped here rather than written back, because
  /// every write persists the whole configuration file and notifies the
  /// plugin.
  String? _applyText(BuildContext context, String text) {
    Object? parsed;
    switch (_type) {
      case 'integer':
        parsed = int.tryParse(text.trim());
        if (parsed == null) {
          return translateInContext(
            context,
            I18nKey.pluginsDetailInvalidInteger,
          );
        }
        break;
      case 'number':
        parsed = num.tryParse(text.trim());
        if (parsed == null) {
          return translateInContext(
            context,
            I18nKey.pluginsDetailInvalidNumber,
          );
        }
        break;
      case 'array':
      case 'object':
        try {
          parsed = jsonDecode(text);
        } catch (error) {
          return translateInContextWithReplacements(
            context,
            I18nKey.pluginsDetailInvalidJson,
            {'error': '$error'},
          );
        }
        final wrongShape =
            (_type == 'array' && parsed is! List) ||
            (_type == 'object' && parsed is! Map);
        if (wrongShape) {
          return translateInContextWithReplacements(
            context,
            I18nKey.pluginsDetailInvalidJson,
            {'error': _type},
          );
        }
        break;
      default:
        parsed = text;
    }
    if (_differs(parsed)) onChanged(parsed);
    return null;
  }

  /// A select box for a declared `enum`, matching the values the store will
  /// accept.
  Widget _enumControl(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final encoded = jsonEncode(_value);
    final selected = _enumValues
        .where((candidate) => jsonEncode(candidate) == encoded)
        .firstOrNull;
    return DropdownButtonFormField<Object?>(
      initialValue: selected,
      isExpanded: true,
      style: _mono(theme, theme.textTheme.bodySmall),
      hint: Text(
        translateInContext(context, I18nKey.pluginsDetailUnset),
        style: theme.textTheme.bodySmall?.copyWith(
          color: scheme.onSurfaceVariant,
        ),
      ),
      items: [
        for (final candidate in _enumValues)
          DropdownMenuItem<Object?>(
            value: candidate,
            child: Text(
              _display(candidate),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      onChanged: onChanged,
    );
  }

  /// Opens the editor dialog for this setting, used by narrow rows.
  Future<void> _openEditor(BuildContext context) async {
    final structured = _isStructured;
    const encoder = JsonEncoder.withIndent('  ');
    final seed =
        _value ?? (_type == 'array' ? <Object?>[] : <String, Object?>{});
    // The reveal toggle lives in this closure so the dialog can flip it
    // without the row holding dialog-only state.
    var reveal = false;
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => DialogFormFields(
        initialValues: [
          structured ? encoder.convert(seed) : _value?.toString() ?? '',
        ],
        selectAll: !structured,
        builder: (context, controllers) => StatefulBuilder(
          builder: (context, setDialogState) {
            final theme = Theme.of(context);
            final scheme = theme.colorScheme;
            return AlertDialog(
              title: UseText(_editLabel),
              content: SizedBox(
                width: structured ? 520 : 440,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _label(context),
                    const SizedBox(height: 12),
                    SizedBox(
                      height: structured ? 260 : null,
                      child: TextField(
                        controller: controllers[0],
                        autofocus: true,
                        expands: structured,
                        maxLines: structured ? null : 1,
                        textAlignVertical: structured
                            ? TextAlignVertical.top
                            : null,
                        style: _mono(theme, theme.textTheme.bodySmall),
                        obscureText: _isPassword && !reveal,
                        autocorrect: false,
                        enableSuggestions: !_isPassword,
                        keyboardType: _isNumeric
                            ? TextInputType.number
                            : (structured ? TextInputType.multiline : null),
                        decoration: InputDecoration(
                          suffixIcon: _isPassword
                              ? TooltipAnchor(
                                  message: translateInContext(
                                    context,
                                    reveal
                                        ? I18nKey.pluginsDetailHidePassword
                                        : I18nKey.pluginsDetailShowPassword,
                                  ),
                                  child: IconButton(
                                    icon: Icon(
                                      reveal
                                          ? Icons.visibility_off_outlined
                                          : Icons.visibility_outlined,
                                      size: 18,
                                    ),
                                    onPressed: () =>
                                        setDialogState(() => reveal = !reveal),
                                  ),
                                )
                              : null,
                        ),
                        onSubmitted: structured
                            ? null
                            : (text) => Navigator.of(context).pop(text),
                      ),
                    ),
                    if (!structured && _default != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        translateInContextWithReplacements(
                          context,
                          I18nKey.pluginsDetailDefaultValue,
                          {
                            'value': _isPassword
                                ? _passwordMask
                                : _display(_default),
                          },
                        ),
                        style: _mono(
                          theme,
                          theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: UseText(I18nKey.commonCancel),
                ),
                FilledButton(
                  onPressed: () =>
                      Navigator.of(context).pop(controllers[0].text),
                  child: UseText(I18nKey.pluginsDetailSave),
                ),
              ],
            );
          },
        ),
      ),
    );
    if (result == null || !context.mounted) return;
    final error = _applyText(context, result);
    if (error != null) showIdeError(context, error);
  }

  String _display(Object? value) {
    if (value == null) return 'null';
    if (value is String) return value;
    return jsonEncode(value);
  }
}

/// An MD3 text field that edits one setting in place. Values commit on focus
/// loss or Enter, never per keystroke.
class _SettingField extends StatefulWidget {
  const _SettingField({
    super.key,
    required this.text,
    required this.hintText,
    required this.onCommit,
    this.obscure = false,
    this.multiline = false,
    this.numeric = false,
  });

  final String text;
  final String hintText;
  final String? Function(String text) onCommit;
  final bool obscure;
  final bool multiline;
  final bool numeric;

  @override
  State<_SettingField> createState() => _SettingFieldState();
}

class _SettingFieldState extends State<_SettingField> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.text,
  );
  final FocusNode _focus = FocusNode();

  /// The text last handed to [widget.onCommit], so leaving a field that was
  /// never edited writes nothing back.
  late String _committed = widget.text;

  String? _error;
  var _revealed = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_handleFocusChange);
  }

  @override
  void didUpdateWidget(covariant _SettingField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text == oldWidget.text) return;
    _committed = widget.text;
    // A focused field is left alone: whatever is in it is still being edited.
    if (!_focus.hasFocus && _controller.text != widget.text) {
      _controller.text = widget.text;
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_handleFocusChange);
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _handleFocusChange() {
    if (!_focus.hasFocus) _commit();
  }

  void _commit() {
    final text = _controller.text;
    if (text == _committed) {
      if (_error != null) setState(() => _error = null);
      return;
    }
    final error = widget.onCommit(text);
    if (!mounted) return;
    if (error == null) _committed = text;
    setState(() => _error = error);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return TextField(
      controller: _controller,
      focusNode: _focus,
      style: _mono(theme, theme.textTheme.bodySmall),
      obscureText: widget.obscure && !_revealed,
      autocorrect: false,
      enableSuggestions: !widget.obscure,
      keyboardType: widget.numeric
          ? TextInputType.number
          : (widget.multiline ? TextInputType.multiline : null),
      minLines: widget.multiline ? 1 : null,
      maxLines: widget.multiline ? 4 : 1,
      textInputAction: widget.multiline
          ? TextInputAction.newline
          : TextInputAction.done,
      onSubmitted: widget.multiline ? null : (_) => _commit(),
      // A click elsewhere commits; desktop fields do not drop focus on their
      // own, and a value that only lands on Enter reads as unsaved.
      onTapOutside: (_) => _focus.unfocus(),
      decoration: InputDecoration(
        hintText: widget.hintText,
        errorText: _error,
        errorMaxLines: 3,
        suffixIcon: widget.obscure ? _revealButton(context) : null,
      ),
    );
  }

  Widget _revealButton(BuildContext context) {
    return TooltipAnchor(
      message: translateInContext(
        context,
        _revealed
            ? I18nKey.pluginsDetailHidePassword
            : I18nKey.pluginsDetailShowPassword,
      ),
      child: IconButton(
        icon: Icon(
          _revealed ? Icons.visibility_off_outlined : Icons.visibility_outlined,
        ),
        onPressed: () => setState(() => _revealed = !_revealed),
        visualDensity: VisualDensity.compact,
      ),
    );
  }
}

class _Actions extends ConsumerWidget {
  const _Actions({required this.plugin, required this.isRunning});

  final Plugin plugin;
  final bool isRunning;

  /// Only UI plugins have a navigation container to open.
  bool get _canOpen =>
      plugin.type == PluginType.ui &&
      plugin.status == PluginStatus.usable &&
      plugin.manifest != null &&
      plugin.manifest!.contributes.navigationContainers.isNotEmpty;

  Future<void> _open(BuildContext context, WidgetRef ref) async {
    final container = plugin.manifest!.contributes.navigationContainers.first;
    final view = plugin.manifest!.contributes.views
        .where((entry) => entry.container == container.id)
        .firstOrNull;
    await ref
        .read(activationManagerProvider.notifier)
        .activateForView(plugin, view?.id ?? container.id);
    if (!context.mounted) return;
    context.push(
      Uri(
        path: '/plugin-view',
        queryParameters: {
          'plugin': plugin.id,
          'container': container.id,
          if (view != null) 'view': view.id,
        },
      ).toString(),
    );
  }

  /// Enabling revalidates the manifest, so it can fail with a conflict or a
  /// schema error. Surface that instead of dropping it into an async gap.
  Future<void> _changeStatus(
    BuildContext context,
    WidgetRef ref,
    PluginStatus status,
  ) async {
    try {
      await ref
          .read(pluginManagerProvider.notifier)
          .changeStatus(plugin.id, status);
    } catch (error) {
      if (context.mounted) showIdeError(context, '$error');
    }
  }

  Future<void> _confirmDelete(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: UseText(I18nKey.pluginsConfirmDeleteTitle),
        content: Text(
          translateForWidget(
            ref,
            I18nKey.pluginsConfirmDeleteMessage,
          ).replaceAll('{name}', plugin.name),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: UseText(I18nKey.commonCancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: UseText(I18nKey.pluginsActionDelete),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    try {
      await ref.read(pluginManagerProvider.notifier).uninstall(plugin.id);
      if (context.mounted) context.pop();
    } catch (error) {
      if (context.mounted) {
        showIdeError(
          context,
          '${translateForWidget(ref, I18nKey.pluginsUninstallFailed)}: $error',
        );
      }
    }
  }

  Widget _outlined(
    IconData icon,
    Object label,
    VoidCallback onPressed, {
    Color? color,
  }) {
    return OutlinedButton.icon(
      onPressed: onPressed,
      style: color == null
          ? null
          : OutlinedButton.styleFrom(foregroundColor: color),
      icon: Icon(icon, size: 18),
      label: UseText(label),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isUsable = plugin.status == PluginStatus.usable;
    final isService = plugin.type == PluginType.service;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        if (_canOpen)
          FilledButton.icon(
            onPressed: () => unawaited(_open(context, ref)),
            icon: const Icon(Icons.open_in_new, size: 18),
            label: UseText(I18nKey.pluginsActionOpen),
          ),
        if (isUsable)
          _outlined(
            Icons.pause_circle_outline,
            I18nKey.pluginsActionDisable,
            () => unawaited(_changeStatus(context, ref, PluginStatus.disabled)),
          ),
        if (plugin.status == PluginStatus.disabled)
          _outlined(
            Icons.play_circle_outline,
            I18nKey.pluginsActionEnable,
            () => unawaited(_changeStatus(context, ref, PluginStatus.usable)),
          ),
        if (isUsable && isService && !isRunning)
          _outlined(
            Icons.play_arrow,
            I18nKey.pluginsActionStart,
            () => ref.read(pluginRunManagerProvider.notifier).start(plugin),
          ),
        if (isUsable && isService && isRunning)
          _outlined(
            Icons.stop,
            I18nKey.pluginsActionStop,
            () => unawaited(
              ref.read(pluginRunManagerProvider.notifier).stop(plugin),
            ),
          ),
        if (isUsable)
          _outlined(
            Icons.refresh,
            I18nKey.pluginsActionRestart,
            () => ref.read(pluginManagerProvider.notifier).restart(plugin),
          ),
        _outlined(
          Icons.delete_outline,
          I18nKey.pluginsActionDelete,
          () => unawaited(_confirmDelete(context, ref)),
          color: Theme.of(context).colorScheme.error,
        ),
      ],
    );
  }
}
