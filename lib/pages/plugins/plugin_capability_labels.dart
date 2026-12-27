import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:iconify_flutter_plus/iconify_flutter_plus.dart';
import 'package:iconify_flutter_plus/icons/mdi.dart';
import 'package:pyrite_ide/core/i18n/i18n_key.dart';
import 'package:pyrite_ide/core/i18n/i18n_provider.dart';

/// How a manifest permission is shown to people: an icon and a plain phrase
/// instead of the `resource.action` id.
typedef PermissionLabel = ({IconData icon, I18nKey text});

const _permissionLabels = <String, PermissionLabel>{
  'ui.view': (icon: Icons.web_asset, text: I18nKey.pluginPermissionUiView),
  'ui.navigate': (
    icon: Icons.alt_route,
    text: I18nKey.pluginPermissionUiNavigate,
  ),
  'ui.notify': (
    icon: Icons.notifications_none,
    text: I18nKey.pluginPermissionUiNotify,
  ),
  'file.read': (
    icon: Icons.description_outlined,
    text: I18nKey.pluginPermissionFileRead,
  ),
  'file.write': (
    icon: Icons.edit_document,
    text: I18nKey.pluginPermissionFileWrite,
  ),
  'board.read': (
    icon: Icons.developer_board,
    text: I18nKey.pluginPermissionBoardRead,
  ),
  'board.write': (
    icon: Icons.drive_folder_upload_outlined,
    text: I18nKey.pluginPermissionBoardWrite,
  ),
  'editor.read': (
    icon: Icons.article_outlined,
    text: I18nKey.pluginPermissionEditorRead,
  ),
  'editor.write': (
    icon: Icons.edit_note,
    text: I18nKey.pluginPermissionEditorWrite,
  ),
  'editor.keys': (
    icon: Icons.keyboard_outlined,
    text: I18nKey.pluginPermissionEditorKeys,
  ),
  'persistence.read': (
    icon: Icons.inventory_2_outlined,
    text: I18nKey.pluginPermissionPersistenceRead,
  ),
  'persistence.write': (
    icon: Icons.save_outlined,
    text: I18nKey.pluginPermissionPersistenceWrite,
  ),
  'tab.create': (icon: Icons.tab, text: I18nKey.pluginPermissionTabCreate),
  'tab.manage': (
    icon: Icons.tab_unselected,
    text: I18nKey.pluginPermissionTabManage,
  ),
  'settings.read': (
    icon: Icons.settings_outlined,
    text: I18nKey.pluginPermissionSettingsRead,
  ),
  'settings.write': (
    icon: Icons.tune,
    text: I18nKey.pluginPermissionSettingsWrite,
  ),
  'serial.read': (icon: Icons.cable, text: I18nKey.pluginPermissionSerialRead),
  'serial.write': (
    icon: Icons.send_outlined,
    text: I18nKey.pluginPermissionSerialWrite,
  ),
  'data.read': (
    icon: Icons.palette_outlined,
    text: I18nKey.pluginPermissionDataRead,
  ),
  'data.write': (
    icon: Icons.library_add_outlined,
    text: I18nKey.pluginPermissionDataWrite,
  ),
  'dialog.show': (
    icon: Icons.folder_open_outlined,
    text: I18nKey.pluginPermissionDialogShow,
  ),
  'runtime.inspect': (
    icon: Icons.memory,
    text: I18nKey.pluginPermissionRuntimeInspect,
  ),
};

/// The label for [permission], or null for an id this IDE does not know
/// (for instance one added by a newer IDE); such ids are shown as they are.
PermissionLabel? permissionLabelFor(String permission) =>
    _permissionLabels[permission];

/// A plugin's permissions as icon and phrase rows, in a stable order.
class PluginPermissionList extends ConsumerWidget {
  const PluginPermissionList({super.key, required this.permissions});

  final Iterable<String> permissions;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodyMedium;
    final iconColor = theme.colorScheme.onSurfaceVariant;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final permission in permissions.toSet().toList()..sort())
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                Icon(
                  permissionLabelFor(permission)?.icon ?? Icons.help_outline,
                  size: 18,
                  color: iconColor,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Tooltip(
                    message: permission,
                    child: Text(switch (permissionLabelFor(permission)) {
                      final label? => translateForWidget(ref, label.text),
                      null => permission,
                    }, style: style),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// How a manifest platform is shown: the system's own mark and name.
typedef PlatformLabel = ({String icon, String name});

const _platformLabels = <String, PlatformLabel>{
  'windows': (icon: Mdi.microsoft_windows, name: 'Windows'),
  'macos': (icon: Mdi.apple, name: 'macOS'),
  'linux': (icon: Mdi.linux, name: 'Linux'),
  'android': (icon: Mdi.android, name: 'Android'),
};

/// The platforms a plugin runs on, each as its mark and name.
class PluginPlatformList extends StatelessWidget {
  const PluginPlatformList({super.key, required this.platforms});

  final Iterable<String> platforms;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall;
    final color = theme.colorScheme.onSurfaceVariant;
    return Wrap(
      spacing: 12,
      runSpacing: 4,
      children: [
        for (final platform in platforms)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_platformLabels[platform] case final label?)
                Iconify(label.icon, size: 14, color: color)
              else
                Icon(Icons.devices_other, size: 14, color: color),
              const SizedBox(width: 4),
              Text(_platformLabels[platform]?.name ?? platform, style: style),
            ],
          ),
      ],
    );
  }
}
