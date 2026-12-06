import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pyrite_ide/core/models/settings.dart';
import 'package:pyrite_ide/core/models/terminal_appearance.dart';
import 'package:pyrite_ide/core/sdk/api/sdk_response.dart';
import 'package:pyrite_ide/core/sdk/plugin_run_manager.dart';
import 'package:pyrite_ide/core/services/app.dart';
import 'package:pyrite_ide/core/services/data_registry.dart';
import 'package:pyrite_ide/core/services/editor/editor_controller_provider.dart';
import 'package:pyrite_ide/core/services/editor/lsp_stubs_refresh.dart';
import 'package:pyrite_ide/core/services/file/file_transfer_mode_provider.dart';
import 'package:pyrite_ide/core/services/keybindings.dart';
import 'package:pyrite_ide/core/services/serial/hardware_reset_provider.dart';
import 'package:pyrite_ide/core/services/serial/repl_mode_provider.dart';
import 'package:pyrite_ide/core/services/serial/serial_provider.dart';
import 'package:pyrite_ide/core/services/settings.dart';

abstract class SdkSettingsCommands {
  static const String get = 'sdk.settings.get';
  static const String set = 'sdk.settings.set';
  static const String list = 'sdk.settings.list';
}

class _SettingEntry {
  final String name;
  final String type;
  final ProviderBase provider;
  final dynamic Function(Ref) getter;
  final void Function(Ref, dynamic) setter;

  const _SettingEntry({
    required this.name,
    required this.type,
    required this.provider,
    required this.getter,
    required this.setter,
  });
}

/// Evicts the pooled workspace language servers after a launch setting moved.
///
/// The editor keeps one server per workspace root; its transport, executable
/// and arguments are frozen at spawn time, so a changed setting can only take
/// effect on a fresh start. Called by every launch-related setter below.
void evictLspLaunchConfigs(Ref ref) {
  ref.read(editorControllerMapProvider.notifier).evictLspConfigs();
}

class SettingsRegistry {
  static final List<_SettingEntry> _settings = [
    _SettingEntry(
      name: 'theme.mode',
      type: 'string',
      provider: themeMode,
      getter: (ref) => ref.read(themeMode).name,
      setter: (ref, v) {
        final value = v?.toString();
        final parsed = switch (value) {
          'system' => ThemeMode.system,
          'light' => ThemeMode.light,
          'dark' => ThemeMode.dark,
          _ => null,
        };
        if (parsed == null) {
          throw ArgumentError.value(
            v,
            'value',
            'Expected system, light, or dark',
          );
        }
        ref.read(themeMode.notifier).state = parsed;
      },
    ),
    _SettingEntry(
      name: 'theme.style',
      type: 'string',
      provider: themeStyle,
      getter: (ref) => ref.read(themeStyle).value,
      setter: (ref, v) {
        final value = v?.toString();
        final parsed = switch (value) {
          'standard' => ThemeStyle.standard,
          'compact' => ThemeStyle.compact,
          'comfortable' => ThemeStyle.comfortable,
          _ => null,
        };
        if (parsed == null) {
          throw ArgumentError.value(
            v,
            'value',
            'Expected standard, compact, or comfortable',
          );
        }
        ref.read(themeStyle.notifier).state = parsed;
      },
    ),
    _SettingEntry(
      name: 'theme.color',
      type: 'int',
      provider: themeColor,
      getter: (ref) => ref.read(themeColor)?.toARGB32(),
      setter: (ref, v) {
        if (v == null) {
          ref.read(themeColor.notifier).state = null;
          return;
        }
        if (v is! int || v < 0 || v > 0xFFFFFFFF) {
          throw ArgumentError.value(
            v,
            'value',
            'Expected an ARGB32 integer between 0 and 0xFFFFFFFF, or null',
          );
        }
        ref.read(themeColor.notifier).state = Color(v);
      },
    ),
    _SettingEntry(
      name: 'theme.active_plugin_theme_id',
      type: 'string',
      provider: activePluginThemeId,
      getter: (ref) => ref.read(activePluginThemeId),
      setter: (ref, v) {
        if (v == null) {
          ref.read(activePluginThemeId.notifier).state = null;
          return;
        }
        if (v is! String ||
            ref.read(dataRegistryProvider).getThemeById(v) == null) {
          throw ArgumentError.value(v, 'value', 'Unknown plugin theme');
        }
        ref.read(activePluginThemeId.notifier).state = v;
      },
    ),
    _SettingEntry(
      name: 'theme.use_material_context_menu',
      type: 'bool',
      provider: useMaterialContextMenu,
      getter: (ref) => ref.read(useMaterialContextMenu),
      setter: (ref, v) {
        if (v is! bool) {
          throw ArgumentError.value(v, 'value', 'Expected a boolean');
        }
        ref.read(useMaterialContextMenu.notifier).state = v;
      },
    ),
    _SettingEntry(
      name: 'editor.font_family',
      type: 'string',
      provider: editorTextFontProvider,
      getter: (ref) => ref.read(editorTextFontProvider),
      setter: (ref, v) =>
          ref.read(editorTextFontProvider.notifier).state = v.toString(),
    ),
    _SettingEntry(
      name: 'editor.font_size',
      type: 'double',
      provider: editorFontSize,
      getter: (ref) => ref.read(editorFontSize),
      setter: (ref, v) =>
          ref.read(editorFontSize.notifier).state = (v as num).toDouble(),
    ),
    _SettingEntry(
      name: 'editor.word_wrap',
      type: 'bool',
      provider: editorWordWrap,
      getter: (ref) => ref.read(editorWordWrap),
      setter: (ref, v) => ref.read(editorWordWrap.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'editor.line_number',
      type: 'bool',
      provider: editorLineNumber,
      getter: (ref) => ref.read(editorLineNumber),
      setter: (ref, v) => ref.read(editorLineNumber.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'editor.code_folding',
      type: 'bool',
      provider: editorCodeFolding,
      getter: (ref) => ref.read(editorCodeFolding),
      setter: (ref, v) =>
          ref.read(editorCodeFolding.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'editor.guide_lines',
      type: 'bool',
      provider: editorGuideLines,
      getter: (ref) => ref.read(editorGuideLines),
      setter: (ref, v) => ref.read(editorGuideLines.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'editor.local_suggestions',
      type: 'bool',
      provider: editorLocalSuggestions,
      getter: (ref) => ref.read(editorLocalSuggestions),
      setter: (ref, v) =>
          ref.read(editorLocalSuggestions.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'editor.keyboard_suggestions',
      type: 'bool',
      provider: editorKeyboardSuggestions,
      getter: (ref) => ref.read(editorKeyboardSuggestions),
      setter: (ref, v) =>
          ref.read(editorKeyboardSuggestions.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'editor.use_space_as_tab',
      type: 'bool',
      provider: editorUseSpaceAsTab,
      getter: (ref) => ref.read(editorUseSpaceAsTab),
      setter: (ref, v) =>
          ref.read(editorUseSpaceAsTab.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'editor.tab_size',
      type: 'int',
      provider: editorTabSize,
      getter: (ref) => ref.read(editorTabSize),
      setter: (ref, v) =>
          ref.read(editorTabSize.notifier).state = (v as num).toInt(),
    ),
    _SettingEntry(
      name: 'editor.gutter_divider',
      type: 'bool',
      provider: editorGutterDivider,
      getter: (ref) => ref.read(editorGutterDivider),
      setter: (ref, v) =>
          ref.read(editorGutterDivider.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'editor.smooth_cursor',
      type: 'bool',
      provider: editorSmoothCursor,
      getter: (ref) => ref.read(editorSmoothCursor),
      setter: (ref, v) =>
          ref.read(editorSmoothCursor.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'lsp.enabled',
      type: 'bool',
      provider: useLsp,
      getter: (ref) => ref.read(useLsp),
      setter: (ref, v) => ref.read(useLsp.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'lsp.type',
      type: 'string',
      provider: lspType,
      getter: (ref) => ref.read(lspType).jsonName,
      setter: (ref, v) {
        final parsed = LspType.fromJsonName(v.toString());
        if (parsed != null) ref.read(lspType.notifier).state = parsed;
        evictLspLaunchConfigs(ref);
      },
    ),
    _SettingEntry(
      name: 'lsp.websocket_path',
      type: 'string',
      provider: lspWebSocketPath,
      getter: (ref) => ref.read(lspWebSocketPath),
      setter: (ref, v) {
        ref.read(lspWebSocketPath.notifier).state = v.toString();
        evictLspLaunchConfigs(ref);
      },
    ),
    _SettingEntry(
      name: 'lsp.stdio_executable',
      type: 'string',
      provider: lspStdioExecutable,
      getter: (ref) => ref.read(lspStdioExecutable),
      setter: (ref, v) {
        ref.read(lspStdioExecutable.notifier).state = v.toString();
        evictLspLaunchConfigs(ref);
      },
    ),
    _SettingEntry(
      name: 'lsp.stdio_args',
      type: 'string',
      provider: lspStdioArgs,
      getter: (ref) => ref.read(lspStdioArgs),
      setter: (ref, v) {
        ref.read(lspStdioArgs.notifier).state = v.toString();
        evictLspLaunchConfigs(ref);
      },
    ),
    _SettingEntry(
      name: 'lsp.virtual_environment',
      type: 'string',
      provider: lspVirtualEnvironment,
      getter: (ref) => ref.read(lspVirtualEnvironment),
      setter: (ref, v) {
        ref.read(lspVirtualEnvironment.notifier).state = v.toString().trim();
        refreshOpenLspConfiguration(ref.read);
      },
    ),
    _SettingEntry(
      name: 'lsp.plugin_server_id',
      type: 'string',
      provider: lspPluginServerId,
      getter: (ref) => ref.read(lspPluginServerId) ?? '',
      setter: (ref, v) {
        final value = v?.toString().trim() ?? '';
        final previous = ref.read(lspPluginServerId) ?? '';
        ref.read(lspPluginServerId.notifier).state = value.isEmpty
            ? null
            : value;
        if (previous != value) evictLspLaunchConfigs(ref);
      },
    ),
    _SettingEntry(
      name: 'lsp.type_checking_mode',
      type: 'string',
      provider: lspTypeCheckingMode,
      getter: (ref) => ref.read(lspTypeCheckingMode).jsonName,
      setter: (ref, v) {
        final parsed = LspTypeCheckingMode.fromJsonName(v?.toString());
        if (parsed == null) {
          throw ArgumentError.value(
            v,
            'value',
            'Expected off, basic, standard, strict, or all',
          );
        }
        ref.read(lspTypeCheckingMode.notifier).state = parsed;
        refreshOpenLspConfiguration(ref.read);
      },
    ),
    _SettingEntry(
      name: 'lsp.disable_warning',
      type: 'bool',
      provider: disableWarning,
      getter: (ref) => ref.read(disableWarning),
      setter: (ref, v) => ref.read(disableWarning.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'lsp.disable_error',
      type: 'bool',
      provider: disableError,
      getter: (ref) => ref.read(disableError),
      setter: (ref, v) => ref.read(disableError.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'lsp.semantic_highlighting',
      type: 'bool',
      provider: lspSemanticHighlighting,
      getter: (ref) => ref.read(lspSemanticHighlighting),
      setter: (ref, v) =>
          ref.read(lspSemanticHighlighting.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'lsp.code_completion',
      type: 'bool',
      provider: lspCodeCompletion,
      getter: (ref) => ref.read(lspCodeCompletion),
      setter: (ref, v) =>
          ref.read(lspCodeCompletion.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'lsp.hover_info',
      type: 'bool',
      provider: lspHoverInfo,
      getter: (ref) => ref.read(lspHoverInfo),
      setter: (ref, v) => ref.read(lspHoverInfo.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'lsp.code_action',
      type: 'bool',
      provider: lspCodeAction,
      getter: (ref) => ref.read(lspCodeAction),
      setter: (ref, v) => ref.read(lspCodeAction.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'lsp.signature_help',
      type: 'bool',
      provider: lspSignatureHelp,
      getter: (ref) => ref.read(lspSignatureHelp),
      setter: (ref, v) => ref.read(lspSignatureHelp.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'lsp.document_color',
      type: 'bool',
      provider: lspDocumentColor,
      getter: (ref) => ref.read(lspDocumentColor),
      setter: (ref, v) => ref.read(lspDocumentColor.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'lsp.document_highlight',
      type: 'bool',
      provider: lspDocumentHighlight,
      getter: (ref) => ref.read(lspDocumentHighlight),
      setter: (ref, v) =>
          ref.read(lspDocumentHighlight.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'lsp.code_folding',
      type: 'bool',
      provider: lspCodeFolding,
      getter: (ref) => ref.read(lspCodeFolding),
      setter: (ref, v) => ref.read(lspCodeFolding.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'lsp.show_inlay_hints',
      type: 'bool',
      provider: lspShowInlayHints,
      getter: (ref) => ref.read(lspShowInlayHints),
      setter: (ref, v) =>
          ref.read(lspShowInlayHints.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'lsp.go_to_definition',
      type: 'bool',
      provider: lspGoToDefinition,
      getter: (ref) => ref.read(lspGoToDefinition),
      setter: (ref, v) =>
          ref.read(lspGoToDefinition.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'lsp.rename',
      type: 'bool',
      provider: lspRename,
      getter: (ref) => ref.read(lspRename),
      setter: (ref, v) => ref.read(lspRename.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'lsp.always_start',
      type: 'bool',
      provider: lspAlwaysStart,
      getter: (ref) => ref.read(lspAlwaysStart),
      setter: (ref, v) => ref.read(lspAlwaysStart.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'editor.chinese_to_unicode',
      type: 'bool',
      provider: chineseToUnicodeConversion,
      getter: (ref) => ref.read(chineseToUnicodeConversion),
      setter: (ref, v) =>
          ref.read(chineseToUnicodeConversion.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'editor.enable_signal_detection',
      type: 'bool',
      provider: enableSignalDetection,
      getter: (ref) => ref.read(enableSignalDetection),
      setter: (ref, v) =>
          ref.read(enableSignalDetection.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'editor.upload_confirm_style',
      type: 'string',
      provider: uploadConfirmStyleProvider,
      getter: (ref) => ref.read(uploadConfirmStyleProvider),
      setter: (ref, v) =>
          ref.read(uploadConfirmStyleProvider.notifier).state = v.toString(),
    ),
    // The two dialog shortcuts predate the keybinding registry. They stay
    // readable and writable under their published names so existing plugins
    // keep working, but they now read and write the registry, which is what
    // the editor actually binds.
    _SettingEntry(
      name: 'editor.confirm_shortcut',
      type: 'string',
      provider: keybindingStoreProvider,
      getter: (ref) => effectiveKeybinding(
        ref.read(keybindingStoreProvider),
        KeybindingAction.dialogConfirm,
      ),
      setter: (ref, v) => ref
          .read(keybindingStoreProvider.notifier)
          .set(KeybindingAction.dialogConfirm.id, v.toString()),
    ),
    _SettingEntry(
      name: 'editor.cancel_shortcut',
      type: 'string',
      provider: keybindingStoreProvider,
      getter: (ref) => effectiveKeybinding(
        ref.read(keybindingStoreProvider),
        KeybindingAction.dialogCancel,
      ),
      setter: (ref, v) => ref
          .read(keybindingStoreProvider.notifier)
          .set(KeybindingAction.dialogCancel.id, v.toString()),
    ),
    _SettingEntry(
      name: 'webrepl.host',
      type: 'string',
      provider: webReplHost,
      getter: (ref) => ref.read(webReplHost),
      setter: (ref, v) => ref.read(webReplHost.notifier).state = v.toString(),
    ),
    _SettingEntry(
      name: 'webrepl.port',
      type: 'int',
      provider: webReplPort,
      getter: (ref) => ref.read(webReplPort),
      setter: (ref, v) =>
          ref.read(webReplPort.notifier).state = (v as num).toInt(),
    ),
    // `webrepl.password` used to be readable and writable here. It was removed
    // because it handed the board's password to every installed plugin,
    // including ones that never declared a permission for it: the settings API
    // has no per-setting permission check. The host and port stay available so
    // a plugin can show or configure the endpoint; the password now lives in
    // the OS secret store and only the settings page can read it.
    _SettingEntry(
      name: 'serial.default_baud_rate',
      type: 'int',
      provider: serialDefaultBaudRate,
      getter: (ref) => ref.read(serialDefaultBaudRate),
      setter: (ref, v) {
        final value = (v as num).toInt();
        ref.read(serialDefaultBaudRate.notifier).state = value;
        ref.read(serialProvider.notifier).setBaudRate(value);
      },
    ),
    _SettingEntry(
      name: 'serial.auto_reconnect',
      type: 'bool',
      provider: serialAutoReconnect,
      getter: (ref) => ref.read(serialAutoReconnect),
      setter: (ref, v) {
        final value = v == true;
        ref.read(serialAutoReconnect.notifier).state = value;
        ref.read(serialProvider.notifier).setAutoReconnect(value);
      },
    ),
    _SettingEntry(
      name: 'serial.repl_mode',
      type: 'string',
      provider: replModeProvider,
      getter: (ref) => ref.read(replModeProvider).name,
      setter: (ref, v) {
        final parsed = switch (v?.toString()) {
          'rawRepl' => ReplMode.rawRepl,
          'paste' => ReplMode.paste,
          _ => null,
        };
        if (parsed == null) {
          throw ArgumentError.value(v, 'value', 'Expected rawRepl or paste');
        }
        ref.read(replModeProvider.notifier).state = parsed;
      },
    ),
    _SettingEntry(
      name: 'serial.file_transfer_mode',
      type: 'string',
      provider: fileTransferModeProvider,
      getter: (ref) => ref.read(fileTransferModeProvider).name,
      setter: (ref, v) {
        final parsed = switch (v?.toString()) {
          'streaming' => FileTransferMode.streaming,
          'chunked' => FileTransferMode.chunked,
          _ => null,
        };
        if (parsed == null) {
          throw ArgumentError.value(
            v,
            'value',
            'Expected streaming or chunked',
          );
        }
        ref.read(fileTransferModeProvider.notifier).state = parsed;
      },
    ),
    _SettingEntry(
      name: 'serial.hardware_reset_strategy',
      type: 'string',
      provider: hardwareResetStrategyProvider,
      getter: (ref) => ref.read(hardwareResetStrategyProvider).name,
      setter: (ref, v) {
        final parsed = switch (v?.toString()) {
          'disabled' => HardwareResetStrategy.disabled,
          'dtrPulse' => HardwareResetStrategy.dtrPulse,
          'rtsPulse' => HardwareResetStrategy.rtsPulse,
          'esp32' => HardwareResetStrategy.esp32,
          _ => null,
        };
        if (parsed == null) {
          throw ArgumentError.value(
            v,
            'value',
            'Expected disabled, dtrPulse, rtsPulse, or esp32',
          );
        }
        ref.read(hardwareResetStrategyProvider.notifier).state = parsed;
      },
    ),
    _SettingEntry(
      name: 'terminal.font_family',
      type: 'string',
      provider: terminalFontFamily,
      getter: (ref) => ref.read(terminalFontFamily),
      setter: (ref, v) =>
          ref.read(terminalFontFamily.notifier).state = v.toString(),
    ),
    _SettingEntry(
      name: 'terminal.font_size',
      type: 'double',
      provider: terminalFontSize,
      getter: (ref) => ref.read(terminalFontSize),
      setter: (ref, v) =>
          ref.read(terminalFontSize.notifier).state = (v as num).toDouble(),
    ),
    _SettingEntry(
      name: 'terminal.line_height',
      type: 'double',
      provider: terminalLineHeight,
      getter: (ref) => ref.read(terminalLineHeight),
      setter: (ref, v) =>
          ref.read(terminalLineHeight.notifier).state = (v as num).toDouble(),
    ),
    _SettingEntry(
      name: 'terminal.ligatures',
      type: 'bool',
      provider: terminalLigatures,
      getter: (ref) => ref.read(terminalLigatures),
      setter: (ref, v) =>
          ref.read(terminalLigatures.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'terminal.appearance',
      type: 'string',
      provider: terminalAppearance,
      getter: (ref) => ref.read(terminalAppearance).name,
      setter: (ref, v) {
        final parsed = TerminalAppearance.values.asNameMap()[v?.toString()];
        if (parsed == null) {
          throw ArgumentError.value(
            v,
            'value',
            'Expected followIde, light, dark, or custom',
          );
        }
        ref.read(terminalAppearance.notifier).state = parsed;
      },
    ),
    _SettingEntry(
      name: 'terminal.minimum_contrast',
      type: 'bool',
      provider: terminalMinimumContrast,
      getter: (ref) => ref.read(terminalMinimumContrast),
      setter: (ref, v) =>
          ref.read(terminalMinimumContrast.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'terminal.custom_foreground',
      type: 'int',
      provider: terminalCustomForeground,
      getter: (ref) => ref.read(terminalCustomForeground),
      setter: (ref, v) => ref.read(terminalCustomForeground.notifier).state =
          _requireArgbColor(v),
    ),
    _SettingEntry(
      name: 'terminal.custom_background',
      type: 'int',
      provider: terminalCustomBackground,
      getter: (ref) => ref.read(terminalCustomBackground),
      setter: (ref, v) => ref.read(terminalCustomBackground.notifier).state =
          _requireArgbColor(v),
    ),
    _SettingEntry(
      name: 'micropython.stubs.enabled',
      type: 'bool',
      provider: microPythonStubsEnabled,
      getter: (ref) => ref.read(microPythonStubsEnabled),
      setter: (ref, v) =>
          ref.read(microPythonStubsEnabled.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'micropython.stubs.auto_detect_layers',
      type: 'bool',
      provider: microPythonStubsAutoDetectLayers,
      getter: (ref) => ref.read(microPythonStubsAutoDetectLayers),
      setter: (ref, v) =>
          ref.read(microPythonStubsAutoDetectLayers.notifier).state = v == true,
    ),
    _SettingEntry(
      name: 'micropython.stubs.layers',
      type: 'list',
      provider: microPythonStubsLayers,
      getter: (ref) => ref
          .read(microPythonStubsLayers)
          .map((layer) => layer.toJson())
          .toList(),
      setter: (ref, v) {
        final list = v is List ? v : const [];
        ref.read(microPythonStubsLayers.notifier).state = list
            .whereType<Map>()
            .map(
              (item) => MicroPythonStubsLayer.fromJson(
                Map<String, dynamic>.from(item),
              ),
            )
            .where(
              (layer) => layer.provider.isNotEmpty && layer.profile.isNotEmpty,
            )
            .toList();
        refreshOpenLspStubsConfiguration(ref.read);
      },
    ),
    _SettingEntry(
      name: 'micropython.stubs.extra_paths',
      type: 'list',
      provider: microPythonStubsExtraPaths,
      getter: (ref) => ref.read(microPythonStubsExtraPaths),
      setter: (ref, v) {
        final list = v is List ? v : const [];
        ref.read(microPythonStubsExtraPaths.notifier).state = list
            .map((item) => item.toString())
            .toList();
      },
    ),
  ];

  static final Map<String, _SettingEntry> _byName = {
    for (final e in _settings) e.name: e,
  };

  static _SettingEntry? _find(String name) => _byName[name];
  static List<Map<String, String>> listAll() =>
      _settings.map((e) => {'name': e.name, 'type': e.type}).toList();
}

int _requireArgbColor(dynamic value) {
  if (value is! int || value < 0 || value > 0xFFFFFFFF) {
    throw ArgumentError.value(
      value,
      'value',
      'Expected an ARGB32 integer between 0 and 0xFFFFFFFF',
    );
  }
  return value;
}

class SdkSettings {
  final Ref ref;
  SdkSettings(this.ref);

  void bind(PluginRunManager runManager) {
    runManager.registerHandler(SdkSettingsCommands.get, _handleGet);
    runManager.registerHandler(SdkSettingsCommands.set, _handleSet);
    runManager.registerHandler(SdkSettingsCommands.list, _handleList);
  }

  void _handleGet(
    Map<String, dynamic> envelope,
    void Function(Map<String, dynamic>) respond,
  ) {
    final payload = envelope['payload'] as Map<String, dynamic>? ?? {};
    final name = payload['name']?.toString();

    if (name == null || name.isEmpty) {
      respondError(envelope, respond, '缺少 name');
      return;
    }

    final entry = SettingsRegistry._find(name);
    if (entry == null) {
      respondError(envelope, respond, '未知设置: $name');
      return;
    }

    final value = entry.getter(ref);
    respondOk(envelope, respond, data: {'name': name, 'value': value});
  }

  void _handleSet(
    Map<String, dynamic> envelope,
    void Function(Map<String, dynamic>) respond,
  ) {
    final payload = envelope['payload'] as Map<String, dynamic>? ?? {};
    final name = payload['name']?.toString();
    final value = payload['value'];

    if (name == null || name.isEmpty) {
      respondError(envelope, respond, '缺少 name');
      return;
    }

    final entry = SettingsRegistry._find(name);
    if (entry == null) {
      respondError(envelope, respond, '未知设置: $name');
      return;
    }

    try {
      entry.setter(ref, value);
      respondOk(envelope, respond, data: true);
    } catch (e) {
      respondError(envelope, respond, '设置失败: $e');
    }
  }

  void _handleList(
    Map<String, dynamic> envelope,
    void Function(Map<String, dynamic>) respond,
  ) {
    final settings = SettingsRegistry.listAll();
    respondOk(envelope, respond, data: settings);
  }
}

final Provider<SdkSettings> sdkSettingsProvider = Provider(SdkSettings.new);
