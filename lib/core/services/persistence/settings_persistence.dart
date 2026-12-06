import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pyrite_ide/core/models/settings.dart';
import 'package:pyrite_ide/core/models/terminal_appearance.dart';
import 'package:pyrite_ide/core/services/keybindings.dart';

class SettingsPersistedData {
  final String editorTextFont;
  final double editorFontSize;
  final bool editorWordWrap;
  final bool editorLineNumber;
  final bool editorCodeFolding;
  final bool editorGuideLines;
  final bool editorLocalSuggestions;
  final bool editorKeyboardSuggestions;
  final bool editorUseSpaceAsTab;
  final int editorTabSize;
  final bool editorGutterDivider;
  final bool editorSmoothCursor;
  final bool editorMinimap;
  final bool editorFormatOnSave;
  final bool useLsp;
  final String lspType;
  final String lspWebSocketPath;
  final String lspStdioExecutable;
  final String lspStdioArgs;

  /// Plugin-provided language server in use, or null for the manual setup.
  final String? lspPluginServerId;

  /// JSON snapshot of the manual launch settings, kept while a plugin server
  /// owns the slot so handing it back restores the user's own configuration.
  final String? lspManualLaunch;
  final String lspVirtualEnvironment;
  final String lspTypeCheckingMode;
  final bool disableWarning;
  final bool disableError;
  final bool lspSemanticHighlighting;
  final bool lspCodeCompletion;
  final bool lspHoverInfo;
  final bool lspCodeAction;
  final bool lspSignatureHelp;
  final bool lspDocumentColor;
  final bool lspDocumentHighlight;
  final bool lspCodeFolding;
  final bool lspShowInlayHints;
  final bool lspGoToDefinition;
  final bool lspRename;
  final bool lspAlwaysStart;
  final bool chineseToUnicodeConversion;
  final bool enableSignalDetection;
  final bool ensureBoardFilesystemOnConnect;
  final bool deviceRunChdirToScriptDir;
  final int serialDefaultBaudRate;
  final bool serialAutoReconnect;

  /// Port the IDE was talking to when it last closed.
  ///
  /// Persisted so a user with several boards does not have to pick the same
  /// port again on every launch. Empty means "no previous device", which is
  /// the state a fresh install starts in.
  final String serialActivePortPath;
  final String terminalFontFamily;
  final double terminalFontSize;
  final double terminalLineHeight;
  final bool terminalLigatures;
  final String terminalAppearance;
  final bool terminalMinimumContrast;
  final int terminalCustomForeground;
  final int terminalCustomBackground;
  final List<int> terminalCustomPalette;
  final bool useMaterialContextMenu;
  final String uploadConfirmStyle;

  /// Ordering of both file trees: `name` or `type`.
  final String fileSortMode;

  /// User-recorded keyboard combinations, keyed by `KeybindingAction.id`.
  final Map<String, String> shortcuts;

  /// The pre-registry spelling of the confirm / cancel keys.
  ///
  /// Still written so rolling back to an older build keeps the user's two
  /// shortcuts, and still read on the way in (see [SettingsPersistedData.
  /// fromJson]) so upgrading from an older build keeps them too.
  final String confirmShortcut;
  final String cancelShortcut;
  final String webReplHost;
  final int webReplPort;

  /// The plaintext WebREPL password an older build wrote into this file.
  ///
  /// Read only for the one-time migration into the OS secret store; it is
  /// deliberately absent from [toJson], because a file every process running
  /// as the user can read is the wrong place for a password. The first save
  /// after the upgrade drops the key for good.
  final String legacyWebReplPassword;
  final bool microPythonStubsEnabled;
  final bool microPythonStubsAutoDetectLayers;
  final List<MicroPythonStubsLayer> microPythonStubsLayers;
  final List<String> microPythonStubsExtraPaths;
  final String replMode;
  final String fileTransferMode;
  final String hardwareResetStrategy;

  SettingsPersistedData({
    required this.editorTextFont,
    required this.editorFontSize,
    required this.editorWordWrap,
    required this.editorLineNumber,
    this.editorCodeFolding = true,
    this.editorGuideLines = true,
    this.editorLocalSuggestions = false,
    this.editorKeyboardSuggestions = true,
    this.editorUseSpaceAsTab = true,
    this.editorTabSize = 4,
    this.editorGutterDivider = false,
    this.editorSmoothCursor = false,
    this.editorMinimap = true,
    this.editorFormatOnSave = false,
    required this.useLsp,
    this.lspType = 'web_socket',
    required this.lspWebSocketPath,
    this.lspStdioExecutable = '',
    this.lspStdioArgs = '',
    this.lspPluginServerId,
    this.lspManualLaunch,
    this.lspVirtualEnvironment = '',
    this.lspTypeCheckingMode = 'standard',
    required this.disableWarning,
    required this.disableError,
    this.lspSemanticHighlighting = true,
    this.lspCodeCompletion = true,
    this.lspHoverInfo = true,
    this.lspCodeAction = true,
    this.lspSignatureHelp = true,
    this.lspDocumentColor = true,
    this.lspDocumentHighlight = true,
    this.lspCodeFolding = true,
    this.lspShowInlayHints = true,
    this.lspGoToDefinition = true,
    this.lspRename = true,
    this.lspAlwaysStart = false,
    this.chineseToUnicodeConversion = true,
    this.enableSignalDetection = true,
    this.ensureBoardFilesystemOnConnect = false,
    this.deviceRunChdirToScriptDir = false,
    this.serialDefaultBaudRate = 115200,
    this.serialAutoReconnect = false,
    this.serialActivePortPath = '',
    this.terminalFontFamily = 'JetBrains Maple Mono',
    this.terminalFontSize = 13,
    this.terminalLineHeight = 1.2,
    this.terminalLigatures = true,
    this.terminalAppearance = 'dark',
    this.terminalMinimumContrast = false,
    this.terminalCustomForeground = kDefaultTerminalCustomForeground,
    this.terminalCustomBackground = kDefaultTerminalCustomBackground,
    this.terminalCustomPalette = kDefaultTerminalCustomPalette,
    this.useMaterialContextMenu = true,
    this.uploadConfirmStyle = 'toolbar',
    this.fileSortMode = 'name',
    this.shortcuts = const {},
    this.confirmShortcut = 'Ctrl+Enter',
    this.cancelShortcut = 'Esc',
    this.webReplHost = '',
    this.webReplPort = 8266,
    this.legacyWebReplPassword = '',
    this.microPythonStubsEnabled = false,
    this.microPythonStubsAutoDetectLayers = false,
    this.microPythonStubsLayers = const [],
    this.microPythonStubsExtraPaths = const [],
    this.replMode = 'rawRepl',
    this.fileTransferMode = 'streaming',
    this.hardwareResetStrategy = 'disabled',
  });

  Map<String, dynamic> toJson() => {
    'editorTextFont': editorTextFont,
    'editorFontSize': editorFontSize,
    'editorWordWrap': editorWordWrap,
    'editorLineNumber': editorLineNumber,
    'editorCodeFolding': editorCodeFolding,
    'editorGuideLines': editorGuideLines,
    'editorLocalSuggestions': editorLocalSuggestions,
    'editorKeyboardSuggestions': editorKeyboardSuggestions,
    'editorUseSpaceAsTab': editorUseSpaceAsTab,
    'editorTabSize': editorTabSize,
    'editorGutterDivider': editorGutterDivider,
    'editorSmoothCursor': editorSmoothCursor,
    'editorMinimap': editorMinimap,
    'editorFormatOnSave': editorFormatOnSave,
    'useLsp': useLsp,
    'lspType': lspType,
    'lspWebSocketPath': lspWebSocketPath,
    'lspStdioExecutable': lspStdioExecutable,
    'lspStdioArgs': lspStdioArgs,
    'lspPluginServerId': lspPluginServerId,
    'lspManualLaunch': lspManualLaunch,
    'lspVirtualEnvironment': lspVirtualEnvironment,
    'lspTypeCheckingMode': lspTypeCheckingMode,
    'disableWarning': disableWarning,
    'disableError': disableError,
    'lspSemanticHighlighting': lspSemanticHighlighting,
    'lspCodeCompletion': lspCodeCompletion,
    'lspHoverInfo': lspHoverInfo,
    'lspCodeAction': lspCodeAction,
    'lspSignatureHelp': lspSignatureHelp,
    'lspDocumentColor': lspDocumentColor,
    'lspDocumentHighlight': lspDocumentHighlight,
    'lspCodeFolding': lspCodeFolding,
    'lspShowInlayHints': lspShowInlayHints,
    'lspGoToDefinition': lspGoToDefinition,
    'lspRename': lspRename,
    'lspAlwaysStart': lspAlwaysStart,
    'chineseToUnicodeConversion': chineseToUnicodeConversion,
    'enableSignalDetection': enableSignalDetection,
    'ensureBoardFilesystemOnConnect': ensureBoardFilesystemOnConnect,
    'deviceRunChdirToScriptDir': deviceRunChdirToScriptDir,
    'serialDefaultBaudRate': serialDefaultBaudRate,
    'serialAutoReconnect': serialAutoReconnect,
    'serialActivePortPath': serialActivePortPath,
    'terminalFontFamily': terminalFontFamily,
    'terminalFontSize': terminalFontSize,
    'terminalLineHeight': terminalLineHeight,
    'terminalLigatures': terminalLigatures,
    'terminalAppearance': terminalAppearance,
    'terminalMinimumContrast': terminalMinimumContrast,
    'terminalCustomForeground': terminalCustomForeground,
    'terminalCustomBackground': terminalCustomBackground,
    'terminalCustomPalette': terminalCustomPalette,
    'useMaterialContextMenu': useMaterialContextMenu,
    'uploadConfirmStyle': uploadConfirmStyle,
    'fileSortMode': fileSortMode,
    'shortcuts': shortcuts,
    'confirmShortcut': confirmShortcut,
    'cancelShortcut': cancelShortcut,
    'webReplHost': webReplHost,
    'webReplPort': webReplPort,
    'microPythonStubsEnabled': microPythonStubsEnabled,
    'microPythonStubsAutoDetectLayers': microPythonStubsAutoDetectLayers,
    'microPythonStubsLayers': microPythonStubsLayers
        .map((layer) => layer.toJson())
        .toList(),
    'microPythonStubsExtraPaths': microPythonStubsExtraPaths,
    'replMode': replMode,
    'fileTransferMode': fileTransferMode,
    'hardwareResetStrategy': hardwareResetStrategy,
  };

  factory SettingsPersistedData.fromJson(
    Map<String, dynamic> json,
  ) => SettingsPersistedData(
    editorTextFont: json['editorTextFont'] as String? ?? 'JetBrains Mono',
    editorFontSize: (json['editorFontSize'] as num?)?.toDouble() ?? 15,
    editorWordWrap: json['editorWordWrap'] as bool? ?? false,
    editorLineNumber: json['editorLineNumber'] as bool? ?? true,
    editorCodeFolding: json['editorCodeFolding'] as bool? ?? true,
    editorGuideLines: json['editorGuideLines'] as bool? ?? true,
    editorLocalSuggestions: json['editorLocalSuggestions'] as bool? ?? false,
    editorKeyboardSuggestions:
        json['editorKeyboardSuggestions'] as bool? ?? true,
    editorUseSpaceAsTab: json['editorUseSpaceAsTab'] as bool? ?? true,
    editorTabSize: json['editorTabSize'] as int? ?? 4,
    editorGutterDivider: json['editorGutterDivider'] as bool? ?? false,
    editorSmoothCursor: json['editorSmoothCursor'] as bool? ?? false,
    editorMinimap: json['editorMinimap'] as bool? ?? true,
    editorFormatOnSave: json['editorFormatOnSave'] as bool? ?? false,
    useLsp: json['useLsp'] as bool? ?? true,
    lspType: json['lspType'] as String? ?? 'web_socket',
    lspWebSocketPath: json['lspWebSocketPath'] as String? ?? '127.0.0.1:2026',
    lspStdioExecutable: json['lspStdioExecutable'] as String? ?? '',
    lspStdioArgs: json['lspStdioArgs'] as String? ?? '',
    lspPluginServerId: json['lspPluginServerId'] as String?,
    lspManualLaunch: json['lspManualLaunch'] as String?,
    lspVirtualEnvironment:
        json['lspVirtualEnvironment'] as String? ??
        _legacyInterpreterVirtualEnvironment(
          json['lspPythonInterpreter'] as String? ?? '',
        ),
    // The setting was published as a BasedPyright-specific one before language
    // servers moved to plugins; keep reading the old key so an upgrade does not
    // silently reset the level the user picked.
    lspTypeCheckingMode:
        json['lspTypeCheckingMode'] as String? ??
        json['lspBasedPyrightTypeCheckingMode'] as String? ??
        'standard',
    disableWarning: json['disableWarning'] as bool? ?? false,
    disableError: json['disableError'] as bool? ?? false,
    lspSemanticHighlighting: json['lspSemanticHighlighting'] as bool? ?? true,
    lspCodeCompletion: json['lspCodeCompletion'] as bool? ?? true,
    lspHoverInfo: json['lspHoverInfo'] as bool? ?? true,
    lspCodeAction: json['lspCodeAction'] as bool? ?? true,
    lspSignatureHelp: json['lspSignatureHelp'] as bool? ?? true,
    lspDocumentColor: json['lspDocumentColor'] as bool? ?? true,
    lspDocumentHighlight: json['lspDocumentHighlight'] as bool? ?? true,
    lspCodeFolding: json['lspCodeFolding'] as bool? ?? true,
    lspShowInlayHints: json['lspShowInlayHints'] as bool? ?? true,
    lspGoToDefinition: json['lspGoToDefinition'] as bool? ?? true,
    lspRename: json['lspRename'] as bool? ?? true,
    lspAlwaysStart: json['lspAlwaysStart'] as bool? ?? false,
    chineseToUnicodeConversion:
        json['chineseToUnicodeConversion'] as bool? ?? true,
    enableSignalDetection: json['enableSignalDetection'] as bool? ?? true,
    ensureBoardFilesystemOnConnect:
        json['ensureBoardFilesystemOnConnect'] as bool? ?? false,
    deviceRunChdirToScriptDir:
        json['deviceRunChdirToScriptDir'] as bool? ?? false,
    serialDefaultBaudRate: json['serialDefaultBaudRate'] as int? ?? 115200,
    serialAutoReconnect: json['serialAutoReconnect'] as bool? ?? false,
    serialActivePortPath: json['serialActivePortPath'] as String? ?? '',
    terminalFontFamily:
        json['terminalFontFamily'] as String? ?? 'JetBrains Maple Mono',
    terminalFontSize: (json['terminalFontSize'] as num?)?.toDouble() ?? 13,
    terminalLineHeight: (json['terminalLineHeight'] as num?)?.toDouble() ?? 1.2,
    terminalLigatures: json['terminalLigatures'] as bool? ?? true,
    terminalAppearance: json['terminalAppearance'] as String? ?? 'dark',
    terminalMinimumContrast: json['terminalMinimumContrast'] as bool? ?? false,
    terminalCustomForeground:
        json['terminalCustomForeground'] as int? ??
        kDefaultTerminalCustomForeground,
    terminalCustomBackground:
        json['terminalCustomBackground'] as int? ??
        kDefaultTerminalCustomBackground,
    terminalCustomPalette:
        (json['terminalCustomPalette'] as List?)
            ?.whereType<num>()
            .map((value) => value.toInt())
            .toList() ??
        kDefaultTerminalCustomPalette,
    useMaterialContextMenu: json['useMaterialContextMenu'] as bool? ?? true,
    uploadConfirmStyle: json['uploadConfirmStyle'] as String? ?? 'toolbar',
    fileSortMode: json['fileSortMode'] as String? ?? 'name',
    shortcuts: _keybindingOverrides(json),
    confirmShortcut: json['confirmShortcut'] as String? ?? 'Ctrl+Enter',
    cancelShortcut: json['cancelShortcut'] as String? ?? 'Esc',
    webReplHost: json['webReplHost'] as String? ?? '',
    webReplPort: json['webReplPort'] as int? ?? 8266,
    // Never written again; kept as an input so the upgrade path can move the
    // value into the secret store instead of losing it.
    legacyWebReplPassword: json['webReplPassword'] as String? ?? '',
    microPythonStubsEnabled: json['microPythonStubsEnabled'] as bool? ?? false,
    microPythonStubsAutoDetectLayers:
        json['microPythonStubsAutoDetectLayers'] as bool? ?? false,
    microPythonStubsLayers: (json['microPythonStubsLayers'] as List? ?? [])
        .whereType<Map>()
        .map(
          (item) =>
              MicroPythonStubsLayer.fromJson(Map<String, dynamic>.from(item)),
        )
        .toList(),
    microPythonStubsExtraPaths:
        (json['microPythonStubsExtraPaths'] as List? ?? [])
            .map((item) => item.toString())
            .toList(),
    replMode: json['replMode'] as String? ?? 'rawRepl',
    fileTransferMode: json['fileTransferMode'] as String? ?? 'streaming',
    hardwareResetStrategy:
        json['hardwareResetStrategy'] as String? ?? 'disabled',
  );

  /// Reads the recorded keybindings, folding in the pre-registry fields.
  ///
  /// Builds before the registry stored exactly two shortcuts as
  /// `confirmShortcut` / `cancelShortcut`. Those become overrides for
  /// `dialog.confirm` / `dialog.cancel`, but only when they actually differ
  /// from the default: every settings.json written by an older build carries
  /// both fields, and promoting a default to an explicit override would make
  /// "restore defaults" look like it did nothing. The `shortcuts` map wins
  /// when it already names the action, which is what a build writing both
  /// fields produces.
  static Map<String, String> _keybindingOverrides(Map<String, dynamic> json) {
    final overrides = <String, String>{};
    final stored = json['shortcuts'];
    if (stored is Map) {
      for (final entry in stored.entries) {
        final id = entry.key?.toString();
        final value = entry.value?.toString();
        if (id == null || id.isEmpty || value == null || value.isEmpty) {
          continue;
        }
        overrides[id] = value;
      }
    }
    void migrate(String jsonKey, KeybindingAction action) {
      if (overrides.containsKey(action.id)) return;
      final legacy = json[jsonKey] as String?;
      if (legacy == null || legacy.trim().isEmpty) return;
      if (legacy.trim() == action.defaultValue) return;
      overrides[action.id] = legacy.trim();
    }

    migrate('confirmShortcut', KeybindingAction.dialogConfirm);
    migrate('cancelShortcut', KeybindingAction.dialogCancel);
    return overrides;
  }

  static String _legacyInterpreterVirtualEnvironment(String interpreter) {
    final match = RegExp(
      r'^(.*)[/\\](?:bin|Scripts)[/\\]python(?:3|\.exe)?$',
      caseSensitive: false,
    ).firstMatch(interpreter.trim());
    return match?.group(1) ?? '';
  }
}

class SettingsPersistence {
  SettingsPersistence({Future<File> Function()? fileResolver})
    : _fileResolver = fileResolver;

  static const _fileName = 'settings.json';

  /// Overridable so a test can point the store at a temporary directory; the
  /// default resolves the real profile's application support directory.
  final Future<File> Function()? _fileResolver;

  Future<File> get _file async {
    final resolver = _fileResolver;
    if (resolver != null) return resolver();
    final dir = await getApplicationSupportDirectory();
    final subDir = Directory('${dir.path}/data');
    if (!await subDir.exists()) await subDir.create(recursive: true);
    return File('${subDir.path}/$_fileName');
  }

  Future<SettingsPersistedData?> load() async {
    try {
      final file = await _file;
      if (!await file.exists()) return null;
      final json =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      return SettingsPersistedData.fromJson(json);
    } catch (e) {
      debugPrint('SettingsPersistence: Failed to load: $e');
      return null;
    }
  }

  /// Returns whether the bytes reached disk.
  ///
  /// [encoded] lets the save scheduler reuse a payload it already serialized
  /// to decide whether the store changed.
  Future<bool> save(SettingsPersistedData data, {String? encoded}) async {
    try {
      final file = await _file;
      // Temp file + rename, matching TabsPersistence and PluginPersistence.
      // A partial write here used to produce truncated JSON that `load` then
      // swallowed into `null`, silently resetting every user setting.
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(
        encoded ?? jsonEncode(data.toJson()),
        flush: true,
      );
      await temp.rename(file.path);
      return true;
    } catch (e) {
      debugPrint('SettingsPersistence: Failed to save: $e');
      return false;
    }
  }
}
