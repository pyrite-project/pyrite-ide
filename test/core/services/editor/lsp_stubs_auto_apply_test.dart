import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pyrite_ide/core/models/board_manager.dart';
import 'package:pyrite_ide/core/models/serial_port_descriptor.dart';
import 'package:pyrite_ide/core/models/settings.dart';
import 'package:pyrite_ide/core/services/data_registry.dart';
import 'package:pyrite_ide/core/services/device/auto_stubs_detection.dart';
import 'package:pyrite_ide/core/services/device/board_family.dart';
import 'package:pyrite_ide/core/services/editor/lsp_stubs_auto_detect.dart';
import 'package:pyrite_ide/core/services/serial/serial_provider.dart';
import 'package:pyrite_ide/core/services/settings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('identifyBoardFamily', () {
    test('reads the ESP32 variant out of the product name', () {
      expect(
        identifyBoardFamily(vid: 0x303A, product: 'ESP32-S3 USB JTAG'),
        BoardFamily.esp32s3,
      );
      expect(
        identifyBoardFamily(vid: 0x303A, product: 'ESP32-C3'),
        BoardFamily.esp32c3,
      );
      expect(
        identifyBoardFamily(vid: 0x303A, product: 'ESP32-C6'),
        BoardFamily.esp32c6,
      );
      expect(
        identifyBoardFamily(vid: 0x303A, product: 'ESP32-S2'),
        BoardFamily.esp32s2,
      );
      expect(
        identifyBoardFamily(vid: 0x303A, product: 'USB JTAG/serial debug unit'),
        BoardFamily.esp32,
      );
    });

    test('uses the board vendor ids for Raspberry Pi and STMicro', () {
      expect(identifyBoardFamily(vid: 0x2E8A), BoardFamily.rp2040);
      expect(identifyBoardFamily(vid: 0x0483), BoardFamily.stm32);
    });

    test('recognizes K230 from the product name', () {
      expect(
        identifyBoardFamily(vid: 0x1234, product: 'CanMV K230'),
        BoardFamily.k230,
      );
    });

    test('bridge chips stay unknown because they name no MCU', () {
      for (final vid in [0x1A86, 0x10C4, 0x0403]) {
        expect(
          identifyBoardFamily(vid: vid, product: 'USB-SERIAL CH340'),
          BoardFamily.unknown,
        );
      }
    });

    test('other or missing ids stay unknown', () {
      expect(
        identifyBoardFamily(vid: 0x9999, product: 'Mystery'),
        BoardFamily.unknown,
      );
      expect(identifyBoardFamily(), BoardFamily.unknown);
    });

    test('falls back to the description of a scanned port', () {
      const port = SerialPortDescriptor(
        path: 'COM3',
        description: 'ESP32-S3 USB JTAG/serial debug unit',
        vid: 0x303A,
      );

      expect(identifyBoardFamilyForPort(port), BoardFamily.esp32s3);
      expect(identifyBoardFamilyForPort(null), BoardFamily.unknown);
    });
  });

  group('stubsCandidatesFromProviders', () {
    test('flattens every profile into a matcher candidate', () {
      const provider = StubsProviderEntry(
        pluginId: 'stubs-fixture',
        providerId: 'micropython',
        kind: 'micropython',
        version: '1.0.0',
        profiles: [
          StubsProfileEntry(
            id: 'esp32s3',
            path: '/stubs/esp32s3',
            label: 'ESP32-S3',
            priority: 10,
            metadata: {'family': 'esp32s3'},
          ),
          StubsProfileEntry(id: 'rp2', path: '/stubs/rp2'),
        ],
      );

      final candidates = stubsCandidatesFromProviders([provider]).toList();

      expect(candidates, hasLength(2));
      expect(candidates.first.provider, 'micropython');
      expect(candidates.first.profile, 'esp32s3');
      expect(candidates.first.label, 'ESP32-S3');
      expect(candidates.first.path, '/stubs/esp32s3');
      expect(candidates.first.priority, 10);
      expect(candidates.first.metadata, {'family': 'esp32s3'});
      expect(candidates.last.label, '');
    });
  });

  group('selectAutoStubsLayers', () {
    final candidates = [
      const StubsProfileCandidate(
        provider: 'micropython',
        profile: 'esp32s3',
        label: 'ESP32-S3',
      ),
    ];

    test('selects the matching profile as a single layer', () {
      final selection = selectAutoStubsLayers(
        enabled: true,
        family: BoardFamily.esp32s3,
        candidates: candidates,
        configuredLayers: const [],
      );

      expect(selection?.family, BoardFamily.esp32s3);
      expect(selection?.profile.profile, 'esp32s3');
      expect(selection?.layers, hasLength(1));
      expect(selection?.layers.single.provider, 'micropython');
      expect(selection?.layers.single.profile, 'esp32s3');
    });

    test('does nothing when the switch is off', () {
      expect(
        selectAutoStubsLayers(
          enabled: false,
          family: BoardFamily.esp32s3,
          candidates: candidates,
          configuredLayers: const [],
        ),
        isNull,
      );
    });

    test('does nothing for an unknown family', () {
      expect(
        selectAutoStubsLayers(
          enabled: true,
          family: BoardFamily.unknown,
          candidates: candidates,
          configuredLayers: const [],
        ),
        isNull,
      );
    });

    test('does nothing when no profile names the family', () {
      expect(
        selectAutoStubsLayers(
          enabled: true,
          family: BoardFamily.stm32,
          candidates: candidates,
          configuredLayers: const [],
        ),
        isNull,
      );
    });

    test('does not rewrite an identical layer', () {
      expect(
        selectAutoStubsLayers(
          enabled: true,
          family: BoardFamily.esp32s3,
          candidates: candidates,
          configuredLayers: const [
            MicroPythonStubsLayer(provider: 'micropython', profile: 'esp32s3'),
          ],
        ),
        isNull,
      );
    });
  });

  group('AutoStubsDetectionService', () {
    const esp32s3Port = SerialPortDescriptor(
      path: 'usb:/dev/bus/usb/001/002',
      description: 'ESP32-S3 USB JTAG/serial debug unit',
      vid: 0x303A,
      pid: 0x1001,
    );

    void registerEsp32S3Provider(ProviderContainer container) {
      container
          .read(dataRegistryProvider)
          .registerStubsProvider(
            const StubsProviderEntry(
              pluginId: 'stubs-fixture',
              providerId: 'micropython',
              kind: 'micropython',
              version: '1.0.0',
              profiles: [
                StubsProfileEntry(id: 'esp32s3', path: '/stubs/esp32s3'),
              ],
            ),
          );
    }

    test('writes the detected layer when the switch is on', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(autoStubsDetectionProvider);
      registerEsp32S3Provider(container);
      container.read(microPythonStubsAutoDetectLayers.notifier).state = true;
      container.read(serialProvider.notifier).state = const SerialProviderState(
        ports: [esp32s3Port],
        selectedPortName: 'usb:/dev/bus/usb/001/002',
        isConnected: true,
      );

      await pumpEventQueue();

      final layers = container.read(microPythonStubsLayers);
      expect(layers, hasLength(1));
      expect(layers.single.provider, 'micropython');
      expect(layers.single.profile, 'esp32s3');
    });

    test('leaves the configured layers alone when the switch is off', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(autoStubsDetectionProvider);
      registerEsp32S3Provider(container);
      container.read(serialProvider.notifier).state = const SerialProviderState(
        ports: [esp32s3Port],
        selectedPortName: 'usb:/dev/bus/usb/001/002',
        isConnected: true,
      );

      await pumpEventQueue();

      expect(container.read(microPythonStubsLayers), isEmpty);
    });
  });
}
