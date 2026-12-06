import 'dart:async';
import 'dart:typed_data';

import 'package:flserial/flserial.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pyrite_ide/core/services/serial/serial_provider.dart';
import 'package:pyrite_ide/core/services/settings.dart';

/// Stand-in for the native port at the OS boundary.
///
/// The notifier only receives line-status reports through the event stream, so
/// the double exposes that stream directly.
class _FakeSerial implements FlSerial {
  final StreamController<SerialEvent> _events =
      StreamController<SerialEvent>.broadcast();

  bool disposed = false;

  @override
  SerialOpenError? lastOpenError;

  @override
  Stream<SerialEvent> get events => _events.stream;

  void emitLineStatus({
    bool cts = false,
    bool dsr = false,
    bool ri = false,
    bool dcd = false,
  }) {
    _events.add(
      SerialEvent(SerialEventType.lineStatusChanged, {
        'CTS': cts,
        'DSR': dsr,
        'RI': ri,
        'DCD': dcd,
      }),
    );
  }

  @override
  Future<bool> open(String path, SerialConfig config) async => true;

  @override
  Future<void> close() async {}

  @override
  Future<void> dispose() async {
    disposed = true;
    await _events.close();
  }

  @override
  void write(Uint8List data) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('signalIndicatesLoss', () {
    test('a first report is never a loss', () {
      expect(
        signalIndicatesLoss(null, {
          'CTS': false,
          'DSR': false,
          'RI': false,
          'DCD': false,
        }),
        isFalse,
      );
    });

    test('DSR falling from high to low is a loss', () {
      expect(
        signalIndicatesLoss(
          {'DSR': true, 'DCD': true},
          {'DSR': false, 'DCD': true},
        ),
        isTrue,
      );
    });

    test('DCD falling from high to low is a loss', () {
      expect(
        signalIndicatesLoss(
          {'DSR': true, 'DCD': true},
          {'DSR': true, 'DCD': false},
        ),
        isTrue,
      );
    });

    test('CTS and RI changes are not a loss', () {
      expect(
        signalIndicatesLoss(
          {'CTS': true, 'RI': true, 'DSR': true, 'DCD': true},
          {'CTS': false, 'RI': false, 'DSR': true, 'DCD': true},
        ),
        isFalse,
      );
    });

    test('a line that went low and comes back can drop again', () {
      final high = {'DSR': true, 'DCD': true};
      final low = {'DSR': false, 'DCD': true};

      expect(signalIndicatesLoss(high, low), isTrue);
      // Back up: rising is not a loss.
      expect(signalIndicatesLoss(low, high), isFalse);
      // ...and the next fall counts again.
      expect(signalIndicatesLoss(high, low), isTrue);
    });
  });

  group('SerialNotifier signal detection', () {
    late List<_FakeSerial> handles;
    late ProviderContainer container;

    ProviderContainer newContainer({bool signalDetection = true}) {
      return ProviderContainer(
        overrides: [
          serialPortFactoryProvider.overrideWithValue(() {
            final handle = _FakeSerial();
            handles.add(handle);
            return handle;
          }),
          enableSignalDetection.overrideWith((ref) => signalDetection),
        ],
      );
    }

    setUp(() {
      handles = <_FakeSerial>[];
      container = newContainer();
    });

    tearDown(() => container.dispose());

    Future<SerialNotifier> connect(String path) async {
      final notifier = container.read(serialProvider.notifier);
      await notifier.connectPort(path);
      return notifier;
    }

    test('a first low report keeps the freshly opened session', () async {
      final notifier = await connect('/dev/ttyACM0');

      handles.single.emitLineStatus(dsr: false, dcd: false);
      await pumpEventQueue();

      expect(notifier.sessions.sessions, hasLength(1));
      expect(notifier.state.isConnected, isTrue);
    });

    test('DSR dropping closes that port only', () async {
      final notifier = await connect('/dev/ttyACM0');
      await notifier.connectPort('/dev/ttyACM1');
      final first = handles[0];
      final second = handles[1];

      first.emitLineStatus(dsr: true, dcd: true);
      await pumpEventQueue();
      first.emitLineStatus(dsr: false, dcd: true);
      await pumpEventQueue();

      expect(notifier.sessions.sessionForPort('/dev/ttyACM0'), isNull);
      expect(notifier.sessions.sessionForPort('/dev/ttyACM1'), isNotNull);
      expect(notifier.sessions.activeSession?.serial, same(second));
      expect(first.disposed, isTrue);
      expect(second.disposed, isFalse);
    });

    test('DCD dropping closes the session', () async {
      final notifier = await connect('/dev/ttyACM0');
      final handle = handles.single;

      handle.emitLineStatus(dsr: true, dcd: true);
      await pumpEventQueue();
      handle.emitLineStatus(dsr: true, dcd: false);
      await pumpEventQueue();

      expect(notifier.sessions.sessions, isEmpty);
      expect(notifier.state.isConnected, isFalse);
    });

    test('CTS and RI transitions do not close the session', () async {
      final notifier = await connect('/dev/ttyACM0');
      final handle = handles.single;

      handle.emitLineStatus(cts: true, ri: true, dsr: true, dcd: true);
      await pumpEventQueue();
      handle.emitLineStatus(cts: false, ri: false, dsr: true, dcd: true);
      await pumpEventQueue();

      expect(notifier.sessions.sessions, hasLength(1));
      expect(notifier.state.isConnected, isTrue);
    });

    test('a reopened port starts from a fresh baseline', () async {
      final notifier = await connect('/dev/ttyACM0');
      handles.single.emitLineStatus(dsr: true, dcd: true);
      await pumpEventQueue();

      await notifier.disconnectPort();
      await notifier.connectPort('/dev/ttyACM0');
      final reopened = handles.last;
      reopened.emitLineStatus(dsr: false, dcd: true);
      await pumpEventQueue();

      expect(notifier.sessions.sessions, hasLength(1));
      expect(notifier.state.isConnected, isTrue);
    });

    test('the switch being off leaves the event unconsumed', () async {
      container.dispose();
      container = newContainer(signalDetection: false);
      final notifier = await connect('/dev/ttyACM0');
      final handle = handles.single;

      handle.emitLineStatus(dsr: true, dcd: true);
      await pumpEventQueue();
      handle.emitLineStatus(dsr: false, dcd: false);
      await pumpEventQueue();

      expect(notifier.sessions.sessions, hasLength(1));
      expect(notifier.state.isConnected, isTrue);
      expect(handle.disposed, isFalse);
    });
  });
}
