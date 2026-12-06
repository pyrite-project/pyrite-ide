import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pyrite_ide/core/models/board_manager.dart';
import 'package:pyrite_ide/core/models/serial_port_descriptor.dart';
import 'package:pyrite_ide/core/services/data_registry.dart';
import 'package:pyrite_ide/core/services/device/board_family.dart';
import 'package:pyrite_ide/core/services/editor/lsp_stubs_refresh.dart';
import 'package:pyrite_ide/core/services/logging/app_log.dart';
import 'package:pyrite_ide/core/services/serial/serial_provider.dart';
import 'package:pyrite_ide/core/services/settings.dart';

/// Keeps the stubs layers in step with the board on the connected port.
///
/// The settings page has always had an "auto-detect layer" switch, but nothing
/// read it: the switch changed a boolean and stopped there. This service is the
/// application-level consumer — it reacts to the switch, to the connected port
/// and to data-plugin contributions, and only writes when the detected layer
/// actually differs from what is configured.
final autoStubsDetectionProvider = Provider<AutoStubsDetectionService>((ref) {
  final service = AutoStubsDetectionService(ref);
  ref.onDispose(service.dispose);
  service.start();
  return service;
});

class AutoStubsDetectionService {
  AutoStubsDetectionService(this._ref);

  final Ref _ref;
  final List<ProviderSubscription<dynamic>> _subscriptions = [];
  bool _disposed = false;
  bool _applyScheduled = false;

  /// Starts watching every input the decision depends on.
  ///
  /// The initial pass is deferred to a microtask: applying it during the
  /// provider build would write another provider's state before the first frame
  /// and Riverpod rejects that.
  void start() {
    _subscriptions.add(
      _ref.listen(microPythonStubsAutoDetectLayers, (_, _) => _scheduleApply()),
    );
    _subscriptions.add(_ref.listen(serialProvider, (_, _) => _scheduleApply()));
    _subscriptions.add(
      _ref.listen(dataRegistryProvider, (_, _) => _scheduleApply()),
    );
    _scheduleApply();
  }

  void _scheduleApply() {
    if (_disposed || _applyScheduled) return;
    _applyScheduled = true;
    Future<void>.microtask(() {
      _applyScheduled = false;
      _apply();
    });
  }

  void _apply() {
    if (_disposed) return;
    final port = _connectedPort(_ref.read(serialProvider));
    final selection = selectAutoStubsLayers(
      enabled: _ref.read(microPythonStubsAutoDetectLayers),
      family: port == null ? null : identifyBoardFamilyForPort(port),
      candidates: stubsCandidatesFromProviders(
        _ref.read(dataRegistryProvider).allStubsProviders,
      ),
      configuredLayers: _ref.read(microPythonStubsLayers),
    );
    if (selection == null) return;

    _ref.read(microPythonStubsLayers.notifier).state = selection.layers;
    refreshOpenLspStubsConfiguration(_ref.read);
    AppLog.i(
      'lsp',
      'auto-detected stubs family=${selection.family.name} '
          '-> ${selection.profile.provider}/${selection.profile.profile}',
    );
  }

  void dispose() {
    _disposed = true;
    for (final subscription in _subscriptions) {
      subscription.close();
    }
    _subscriptions.clear();
  }
}

/// The descriptor of the port the IDE is currently talking to, if any.
SerialPortDescriptor? _connectedPort(SerialProviderState state) {
  final selected = state.selectedPortName;
  if (!state.isConnected || selected == null) return null;
  for (final port in state.ports) {
    if (port.path == selected) return port;
  }
  return null;
}
