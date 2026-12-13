import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:pyrite_ide/core/sdk/plugin_advisory_provider.dart';
import 'package:pyrite_ide/core/sdk/plugin_install_link.dart';
import 'package:pyrite_ide/core/sdk/plugin_manager_provider.dart';
import 'package:pyrite_ide/core/sdk/plugin_registry_client.dart';
import 'package:pyrite_ide/core/sdk/plugin_registry_ledger.dart';
import 'package:pyrite_ide/core/sdk/trusted_plugin_origins.dart';

enum PluginInstallPhase { loading, ready, installing, installed, failed }

enum PluginInstallStep { downloading, installing }

class PluginInstallState {
  const PluginInstallState({
    this.phase = PluginInstallPhase.loading,
    this.step,
    this.release,
    this.sourceTrust,
    this.updated = false,
    this.error,
  });

  final PluginInstallPhase phase;
  final PluginInstallStep? step;

  /// What the registry says about the release; null for a local file.
  final PluginRegistryRelease? release;

  /// How far the registry site is trusted; null for a local file, which has
  /// no site and so needs no decision about one.
  final PluginSourceTrust? sourceTrust;

  /// Whether installing needs the user's explicit approval of the site first.
  bool get needsSourceApproval => sourceTrust == PluginSourceTrust.unknown;

  /// Whether the site is blocked, which no approval can override.
  bool get sourceBlocked => sourceTrust == PluginSourceTrust.blocked;

  /// Whether the install replaced an already installed plugin.
  final bool updated;
  final Object? error;

  PluginInstallState copyWith({
    PluginInstallPhase? phase,
    PluginInstallStep? step,
    PluginRegistryRelease? release,
    PluginSourceTrust? sourceTrust,
    bool? updated,
    Object? error,
  }) => PluginInstallState(
    phase: phase ?? this.phase,
    step: step,
    release: release ?? this.release,
    sourceTrust: sourceTrust ?? this.sourceTrust,
    updated: updated ?? this.updated,
    error: error,
  );
}

typedef PluginPackageInstaller = Future<bool> Function(String packagePath);

/// Drives one install tab: describe the release, wait for the user's decision,
/// then download, verify and install.
///
/// The decision rules live here rather than in the widget so they hold for any
/// caller: an unreachable-or-withdrawn release never installs, a high severity
/// advisory needs explicit acknowledgement, a site blocked by the official
/// registry is refused, and a site nobody vouched for needs explicit trust.
class PluginInstallController extends StateNotifier<PluginInstallState> {
  PluginInstallController({
    required this.intent,
    required this.client,
    required this.trustedOrigins,
    required this.installPackage,
    required this.ledger,
    this.onRegistryInstalled,
    Future<Directory> Function()? downloadRoot,
    String? currentPlatform,
  }) : _downloadRoot = downloadRoot ?? _defaultDownloadRoot,
       currentPlatform = currentPlatform ?? Platform.operatingSystem,
       super(const PluginInstallState());

  final PluginInstallIntent intent;
  final PluginRegistryClient client;
  final TrustedPluginOrigins trustedOrigins;
  final PluginPackageInstaller installPackage;
  final PluginRegistryLedger ledger;

  /// Called after a registry install has been recorded in the ledger.
  final VoidCallback? onRegistryInstalled;
  final Future<Directory> Function() _downloadRoot;

  /// The manifest platform name of the system the IDE runs on.
  final String currentPlatform;

  static Future<Directory> _defaultDownloadRoot() async => Directory(
    path.join((await getTemporaryDirectory()).path, 'pyrite_plugin_downloads'),
  );

  Future<void> load() async {
    final target = intent;
    if (target is! RegistryInstallIntent) {
      state = const PluginInstallState(phase: PluginInstallPhase.ready);
      return;
    }
    state = const PluginInstallState();
    try {
      final listsRefreshed = _refreshPublishedOrigins();
      final release = await client.fetchRelease(target);
      await listsRefreshed;
      final trust = await trustedOrigins.trustOf(target.origin);
      if (!mounted) return;
      state = PluginInstallState(
        phase: PluginInstallPhase.ready,
        release: release,
        sourceTrust: trust,
      );
    } on Object catch (error) {
      if (mounted) {
        state = PluginInstallState(
          phase: PluginInstallPhase.failed,
          error: error,
        );
      }
    }
  }

  /// Brings the stored trusted and blocked lists up to date. When the
  /// official registry cannot be reached the stored copy stays in force.
  Future<void> _refreshPublishedOrigins() async {
    try {
      await trustedOrigins.savePublished(await client.fetchPublishedOrigins());
    } on Object catch (error) {
      debugPrint('PluginInstallController: keeping stored site lists: $error');
    }
  }

  Future<void> retry() => load();

  /// Whether the release runs here. One that names no platforms runs anywhere.
  bool get platformSupported {
    final platforms = state.release?.platforms ?? const [];
    return platforms.isEmpty || platforms.contains(currentPlatform);
  }

  bool get canInstall {
    final release = state.release;
    return state.phase == PluginInstallPhase.ready &&
        !state.sourceBlocked &&
        platformSupported &&
        (release == null || release.installable);
  }

  Future<void> install({
    bool trustSource = false,
    bool acknowledged = false,
  }) async {
    if (!canInstall) return;
    final release = state.release;
    if (release != null &&
        release.moderation.requiresAcknowledgement &&
        !acknowledged) {
      return;
    }
    if (state.needsSourceApproval && !trustSource) return;

    final target = intent;
    Directory? workDirectory;
    try {
      if (target is RegistryInstallIntent && release != null) {
        if (state.needsSourceApproval) {
          await trustedOrigins.trust(target.origin);
        }
        state = state.copyWith(
          phase: PluginInstallPhase.installing,
          step: PluginInstallStep.downloading,
          sourceTrust: state.needsSourceApproval
              ? PluginSourceTrust.approved
              : null,
        );
        workDirectory = Directory(
          path.join(
            (await _downloadRoot()).path,
            '${DateTime.now().microsecondsSinceEpoch}',
          ),
        );
        final package = await client.downloadPackage(
          target,
          release,
          workDirectory,
        );
        state = state.copyWith(
          phase: PluginInstallPhase.installing,
          step: PluginInstallStep.installing,
        );
        final updated = await installPackage(package.path);
        await _recordProvenance(target, release);
        _finish(updated);
      } else if (target is LocalInstallIntent) {
        state = state.copyWith(
          phase: PluginInstallPhase.installing,
          step: PluginInstallStep.installing,
        );
        _finish(await installPackage(target.packagePath));
      }
    } on Object catch (error) {
      if (mounted) {
        state = state.copyWith(phase: PluginInstallPhase.failed, error: error);
      }
    } finally {
      await _cleanUp(workDirectory);
    }
  }

  /// Remembers where the plugin came from so the IDE can keep checking on it.
  /// The install has already succeeded, so a ledger problem is only logged.
  Future<void> _recordProvenance(
    RegistryInstallIntent target,
    PluginRegistryRelease release,
  ) async {
    try {
      await ledger.recordInstall(
        RegistrySource(
          pluginId: target.pluginId,
          origin: target.origin,
          version: target.version,
        ),
        advisory: PluginAdvisory(
          pluginId: target.pluginId,
          version: target.version,
          installable: release.installable,
          moderation: release.moderation,
        ),
      );
      onRegistryInstalled?.call();
    } on Object catch (error) {
      debugPrint('PluginInstallController: could not record source: $error');
    }
  }

  void _finish(bool updated) {
    if (!mounted) return;
    state = state.copyWith(
      phase: PluginInstallPhase.installed,
      updated: updated,
    );
  }

  Future<void> _cleanUp(Directory? directory) async {
    if (directory == null) return;
    try {
      if (await directory.exists()) await directory.delete(recursive: true);
    } on FileSystemException {
      // The temp directory is swept by the operating system.
    }
  }
}

final pluginInstallControllerProvider = StateNotifierProvider.autoDispose
    .family<PluginInstallController, PluginInstallState, PluginInstallIntent>((
      ref,
      intent,
    ) {
      final controller = PluginInstallController(
        intent: intent,
        client: PluginRegistryClient(),
        trustedOrigins: TrustedPluginOrigins(),
        installPackage: ref.read(pluginManagerProvider.notifier).install,
        ledger: PluginRegistryLedger(),
        onRegistryInstalled: () =>
            unawaited(ref.read(pluginAdvisoryProvider.notifier).reload()),
      );
      unawaited(controller.load());
      return controller;
    });
