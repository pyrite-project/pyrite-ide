import 'package:flutter/material.dart';
import 'package:pyrite_ide/core/sdk/types.dart';

/// One fact about a plugin (author, version, type...) as a small icon and its
/// text. Facts sit side by side without separator characters.
class PluginMetaItem extends StatelessWidget {
  const PluginMetaItem({
    super.key,
    required this.icon,
    required this.text,
    this.monospace = false,
  });

  final IconData icon;
  final String text;
  final bool monospace;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: color),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: color,
              fontFamily: monospace ? 'monospace' : null,
            ),
          ),
        ),
      ],
    );
  }
}

/// A row of [PluginMetaItem]s that wraps when space runs out.
class PluginMetaLine extends StatelessWidget {
  const PluginMetaLine({super.key, required this.items});

  final List<Widget> items;

  @override
  Widget build(BuildContext context) =>
      Wrap(spacing: 12, runSpacing: 4, children: items);
}

IconData pluginTypeIcon(PluginType type) => switch (type) {
  PluginType.ui => Icons.web_asset,
  PluginType.service => Icons.settings_suggest_outlined,
  PluginType.data => Icons.dataset_outlined,
};

IconData pluginStatusIcon(PluginStatus status, {bool running = false}) =>
    switch (status) {
      PluginStatus.usable when running => Icons.bolt,
      PluginStatus.usable => Icons.check_circle_outline,
      PluginStatus.installing => Icons.downloading,
      PluginStatus.disabled => Icons.pause_circle_outline,
      PluginStatus.uninstalled => Icons.remove_circle_outline,
    };
