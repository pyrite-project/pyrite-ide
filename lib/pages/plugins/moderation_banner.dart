import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pyrite_ide/core/i18n/i18n_key.dart';
import 'package:pyrite_ide/core/i18n/i18n_provider.dart';
import 'package:pyrite_ide/core/sdk/plugin_registry_client.dart';

/// What a registry says about a plugin release: a notice, a deprecation, a
/// security advisory or a withdrawal, in the colour that matches its weight.
class PluginModerationBanner extends ConsumerWidget {
  const PluginModerationBanner({super.key, required this.moderation});

  final PluginModeration moderation;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final serious = isSeriousModeration(moderation);
    final foreground = serious
        ? scheme.onErrorContainer
        : scheme.onTertiaryContainer;
    final levelKey = _levelKeys[moderation.level];
    final severityKey = _severityKeys[moderation.severity];
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: serious ? scheme.errorContainer : scheme.tertiaryContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            _levelIcons[moderation.level] ?? Icons.info_outline,
            size: 20,
            color: foreground,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      levelKey == null
                          ? moderation.level
                          : translateForWidget(ref, levelKey),
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: foreground,
                      ),
                    ),
                    if (severityKey != null)
                      _SeverityTag(
                        label: translateForWidget(ref, severityKey),
                        color: foreground,
                      ),
                  ],
                ),
                if ((moderation.message ?? '').isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    moderation.message!,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: foreground,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SeverityTag extends StatelessWidget {
  const _SeverityTag({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        border: Border.all(color: color.withValues(alpha: 0.6)),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.priority_high, size: 12, color: color),
          const SizedBox(width: 2),
          Text(
            label,
            style: Theme.of(
              context,
            ).textTheme.labelSmall?.copyWith(color: color),
          ),
        ],
      ),
    );
  }
}

const _levelIcons = {
  'notice': Icons.info_outline,
  'deprecated': Icons.schedule,
  'advisory': Icons.gpp_maybe_outlined,
  'withdrawn': Icons.undo,
  'delisted': Icons.visibility_off_outlined,
  'takedown': Icons.block,
};

const _levelKeys = {
  'notice': I18nKey.pluginInstallLevelNotice,
  'deprecated': I18nKey.pluginInstallLevelDeprecated,
  'advisory': I18nKey.pluginInstallLevelAdvisory,
  'withdrawn': I18nKey.pluginInstallLevelWithdrawn,
  'delisted': I18nKey.pluginInstallLevelDelisted,
  'takedown': I18nKey.pluginInstallLevelTakedown,
};

const _severityKeys = {
  'low': I18nKey.pluginInstallSeverityLow,
  'moderate': I18nKey.pluginInstallSeverityModerate,
  'high': I18nKey.pluginInstallSeverityHigh,
  'critical': I18nKey.pluginInstallSeverityCritical,
};

/// Advisories and removals read as warnings; notices and deprecations as hints.
bool isSeriousModeration(PluginModeration moderation) => const {
  'advisory',
  'withdrawn',
  'delisted',
  'takedown',
}.contains(moderation.level);

/// The notice as one phrase for plain-text places (notifications, tooltips):
/// severity first, then what kind of notice it is, joined by the locale's
/// own wording.
String pluginModerationTitle(WidgetRef ref, PluginModeration moderation) =>
    pluginModerationTitleWith(
      (key) => translateForWidget(ref, key),
      moderation,
    );

/// [pluginModerationTitle] for callers without a widget: [translate] resolves
/// an i18n key to text.
String pluginModerationTitleWith(
  String Function(I18nKey key) translate,
  PluginModeration moderation,
) {
  final levelKey = _levelKeys[moderation.level];
  final severityKey = _severityKeys[moderation.severity];
  final level = levelKey == null ? moderation.level : translate(levelKey);
  if (severityKey == null) return level;
  return translate(I18nKey.pluginModerationTitleWithSeverity)
      .replaceAll('{severity}', translate(severityKey))
      .replaceAll('{level}', level);
}
