import 'dart:io';

/// Probe a single configured endpoint. IPv6 may be bare or bracketed.
(String, int)? nearPaneCheckEndpoint(String address, int defaultPort) {
  final value = address.trim();
  String host;
  int? port;
  if (value.startsWith('[')) {
    final match = RegExp(r'^\[([^\]]+)\](?::(\d+))?$').firstMatch(value);
    if (match == null || !_validIpv6(match.group(1)!)) return null;
    host = match.group(1)!;
    port = match.group(2) == null ? defaultPort : int.tryParse(match.group(2)!);
  } else if (value.indexOf(':') != value.lastIndexOf(':')) {
    if (!_validIpv6(value)) return null;
    host = value;
    port = defaultPort;
  } else {
    final parts = value.split(':');
    host = parts.first;
    if (!RegExp(r'^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$').hasMatch(host)) return null;
    port = parts.length == 1 ? defaultPort : int.tryParse(parts.last);
  }
  if (port == null || port < 1 || port > 65535) return null;
  return (host, port);
}

bool _validIpv6(String host) {
  final parts = host.split('%');
  if (parts.length > 2 ||
      (parts.length == 2 &&
          !RegExp(r'^[a-zA-Z0-9_.-]+$').hasMatch(parts.last))) {
    return false;
  }
  return InternetAddress.tryParse(parts.first)?.type ==
      InternetAddressType.IPv6;
}

Future<bool> nearPanePortResponds(String host, int port) async {
  try {
    final socket = await Socket.connect(
      host,
      port,
      timeout: const Duration(seconds: 3),
    );
    socket.destroy();
    return true;
  } on SocketException {
    return false;
  }
}
