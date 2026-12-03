import 'dart:io';

import 'package:flutter_hbb/desktop/nearpane_check_endpoint.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('accepts a single direct endpoint with default or explicit ports', () {
    expect(nearPaneCheckEndpoint('192.168.2.20', 21118), (
      '192.168.2.20',
      21118,
    ));
    expect(nearPaneCheckEndpoint('mac.local:1234', 21118), ('mac.local', 1234));
    expect(nearPaneCheckEndpoint('[fd00::2]:1234', 21118), ('fd00::2', 1234));
    expect(nearPaneCheckEndpoint('fd00::2', 21118), ('fd00::2', 21118));
    expect(nearPaneCheckEndpoint('[fe80::2%en0]', 21118), (
      'fe80::2%en0',
      21118,
    ));
    expect(nearPaneCheckEndpoint('https://example.com', 21118), isNull);
    expect(nearPaneCheckEndpoint('mac.local:99999', 21118), isNull);
    expect(nearPaneCheckEndpoint('[not-an-address]', 21118), isNull);
  });

  test(
    'reports TCP listener presence with no pairing or authentication',
    () async {
      final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = listener.port;
      final accepted = listener.listen((socket) => socket.destroy());
      try {
        expect(await nearPanePortResponds('127.0.0.1', port), isTrue);
      } finally {
        await accepted.cancel();
        await listener.close();
      }
      expect(await nearPanePortResponds('127.0.0.1', port), isFalse);
    },
  );
}
