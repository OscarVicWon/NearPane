import 'package:flutter_hbb/desktop/nearpane_usb.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('accepts only private USB endpoints and an explicit device allowlist', () {
    expect(isPrivateUsbAddress('10.7.0.8'), isTrue);
    expect(isPrivateUsbAddress('192.168.10.2'), isTrue);
    expect(isPrivateUsbAddress('172.16.30.2'), isTrue);
    expect(isPrivateUsbAddress('8.8.8.8'), isFalse);
    expect(isPrivateUsbAddress('127.0.0.1'), isFalse);
    expect(usbAllowedDevices('0403/6001, 403/6001，303A/1001'), '403/6001,303a/1001');
    expect(() => usbAllowedDevices(''), throwsFormatException);
    expect(() => usbAllowedDevices('1234/*'), throwsFormatException);
  });

  test('loads USB state only from the requested ready hub', () {
    const xml = '''
<state><server>
<connection hostname="bench" ipAddress="10.7.0.8" port="7575" state="3"/>
<device address="28" state="1" product="CP2102 &amp; UART"/>
<device address="29" state="3" product="JTAG" boundClientHostname="desktop.local"/>
<device address="30" state="3" product="Storage" boundClientHostname="someone"/>
<device address="ignored" state="0"/>
</server><server>
<connection hostname="other" host="10.7.0.9" port="7575" state="3"/>
<device address="10" state="1" product="Other"/>
</server></state>
''';
    final hub = readUsbHub(xml, '10.7.0.8', 'DESKTOP');
    expect(hub.connected, isTrue);
    expect(hub.devices.map((device) => device.id), ['bench.28', 'bench.29', 'bench.30']);
    expect(hub.devices[0].name, 'CP2102 & UART');
    expect(hub.devices[1].mine, isTrue);
    expect(hub.devices[2].bound, isTrue);
    expect(hub.devices[2].mine, isFalse);
    expect(readUsbHub(xml, '10.7.0.10', 'DESKTOP').connected, isFalse);
  });
}
