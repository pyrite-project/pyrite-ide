import 'package:flserial/serial_scanner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pyrite_ide/core/models/serial_port_descriptor.dart';

void main() {
  test('fromBasic keeps the USB ids Android already reported', () {
    final descriptor = SerialPortDescriptor.fromBasic(
      SerialPortInfo(
        'usb:/dev/bus/usb/001/002',
        'Espressif USB JTAG/serial debug unit',
        vid: 0x303A,
        pid: 0x1001,
        manufacturer: 'Espressif',
        product: 'USB JTAG/serial debug unit',
      ),
    );

    expect(descriptor.vid, 0x303A);
    expect(descriptor.pid, 0x1001);
    expect(descriptor.isUsb, isTrue);
    expect(descriptor.hwid, 'USB VID:PID=303A:1001');
    // The description is flserial's, not the pyserial-derived one.
    expect(descriptor.description, 'Espressif USB JTAG/serial debug unit');
    expect(descriptor.manufacturer, 'Espressif');
    expect(descriptor.product, 'USB JTAG/serial debug unit');
  });

  test('a port without ids stays non-USB with the placeholder hwid', () {
    final descriptor = SerialPortDescriptor.fromBasic(
      SerialPortInfo('COM3', 'Windows Serial Device'),
    );

    expect(descriptor.vid, isNull);
    expect(descriptor.isUsb, isFalse);
    expect(descriptor.hwid, SerialPortDescriptor.notAvailable);
  });

  test('toBasic round-trips the USB fields', () {
    final basic = SerialPortDescriptor.fromBasic(
      SerialPortInfo(
        'usb:/dev/bus/usb/001/003',
        'Raspberry Pi Pico',
        vid: 0x2E8A,
        pid: 0x0005,
        manufacturer: 'Raspberry Pi',
        product: 'Pico',
      ),
    ).toBasic();

    expect(basic.path, 'usb:/dev/bus/usb/001/003');
    expect(basic.description, 'Raspberry Pi Pico');
    expect(basic.vid, 0x2E8A);
    expect(basic.pid, 0x0005);
    expect(basic.manufacturer, 'Raspberry Pi');
    expect(basic.product, 'Pico');
  });
}
