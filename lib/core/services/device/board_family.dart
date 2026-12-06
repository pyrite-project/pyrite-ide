import 'package:pyrite_ide/core/models/serial_port_descriptor.dart';
import 'package:pyrite_ide/core/models/settings.dart';
import 'package:pyrite_ide/core/services/data_registry.dart';
import 'package:pyrite_ide/core/services/editor/lsp_stubs_auto_detect.dart';

/// USB vendor ids that identify a board vendor rather than a bridge chip.
const int _espressifVendorId = 0x303A;
const int _raspberryPiVendorId = 0x2E8A;
const int _stMicroVendorId = 0x0483;

/// USB-to-serial bridges used by many boards.
///
/// Their presence says nothing about the MCU behind them: the same CH340 or
/// CP210x can front an ESP32, an STM32 or something else. Returning `unknown`
/// is the only honest answer, and it keeps the auto-detect switch from pointing
/// the language server at stubs for the wrong chip.
const Set<int> _bridgeVendorIds = {0x1A86, 0x10C4, 0x0403};

/// Identifies the board family behind a serial port.
///
/// Vendor ids are the primary evidence because they are assigned per silicon
/// vendor. Espressif reports several products under one vendor id, so the
/// product/manufacturer text selects the exact ESP32 variant. A product name
/// that spells out `k230` wins over the vendor check: those boards appear
/// behind more than one USB bridge and the bridge id alone would hide them.
BoardFamily identifyBoardFamily({
  int? vid,
  int? pid,
  String? product,
  String? manufacturer,
}) {
  final name = '${product ?? ''} ${manufacturer ?? ''}'.toLowerCase();
  if (name.contains('k230')) return BoardFamily.k230;

  if (vid == _espressifVendorId) {
    if (name.contains('s3')) return BoardFamily.esp32s3;
    if (name.contains('c3')) return BoardFamily.esp32c3;
    if (name.contains('c6')) return BoardFamily.esp32c6;
    if (name.contains('s2')) return BoardFamily.esp32s2;
    return BoardFamily.esp32;
  }
  if (vid == _raspberryPiVendorId) return BoardFamily.rp2040;
  if (vid == _stMicroVendorId) return BoardFamily.stm32;
  if (_bridgeVendorIds.contains(vid)) return BoardFamily.unknown;
  return BoardFamily.unknown;
}

/// Applies [identifyBoardFamily] to a scanned port.
///
/// The description is used as a product fallback because Windows exposes the
/// friendly device name there rather than a separate product string, and that
/// name is what carries `ESP32-S3` or `USB-SERIAL CH340`.
BoardFamily identifyBoardFamilyForPort(SerialPortDescriptor? port) {
  if (port == null) return BoardFamily.unknown;
  return identifyBoardFamily(
    vid: port.vid,
    pid: port.pid,
    product: port.product ?? port.description,
    manufacturer: port.manufacturer,
  );
}

/// Flattens every data plugin's profiles into the candidate list the matcher
/// consumes.
Iterable<StubsProfileCandidate> stubsCandidatesFromProviders(
  Iterable<StubsProviderEntry> providers,
) sync* {
  for (final provider in providers) {
    for (final profile in provider.profiles) {
      yield StubsProfileCandidate(
        provider: provider.providerId,
        profile: profile.id,
        label: profile.label ?? '',
        path: profile.path,
        metadata: profile.metadata,
        priority: profile.priority,
      );
    }
  }
}

/// One auto-detection pass that would change the configured stubs layers.
class AutoStubsSelection {
  const AutoStubsSelection({
    required this.family,
    required this.profile,
    required this.layers,
  });

  final BoardFamily family;
  final StubsProfileCandidate profile;
  final List<MicroPythonStubsLayer> layers;
}

/// Decides whether auto-detection should rewrite the stubs layers.
///
/// Returns null — "leave the settings alone" — when the switch is off, no
/// board family could be identified, no contributed profile names that family,
/// or the match is already the configured layer. The caller treats null as a
/// no-op, so the switch being off never clears a layer the user pinned by hand.
AutoStubsSelection? selectAutoStubsLayers({
  required bool enabled,
  required BoardFamily? family,
  required Iterable<StubsProfileCandidate> candidates,
  required List<MicroPythonStubsLayer> configuredLayers,
}) {
  if (!enabled || family == null) return null;
  final profile = selectStubsProfileForFamily(family, candidates);
  if (profile == null) return null;
  final layers = [
    MicroPythonStubsLayer(provider: profile.provider, profile: profile.profile),
  ];
  if (_sameLayers(layers, configuredLayers)) return null;
  return AutoStubsSelection(
    family: family,
    profile: profile,
    layers: List<MicroPythonStubsLayer>.unmodifiable(layers),
  );
}

bool _sameLayers(
  List<MicroPythonStubsLayer> left,
  List<MicroPythonStubsLayer> right,
) {
  if (left.length != right.length) return false;
  for (var i = 0; i < left.length; i++) {
    if (left[i].provider != right[i].provider ||
        left[i].profile != right[i].profile) {
      return false;
    }
  }
  return true;
}
