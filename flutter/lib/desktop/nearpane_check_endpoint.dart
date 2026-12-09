import 'dart:async';
import 'dart:convert';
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

Uri? nearPaneWebCheckUri(String address) {
  final value = address.trim();
  if (value.startsWith('https://')) {
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        (uri.path.isNotEmpty && uri.path != '/') ||
        uri.hasQuery ||
        uri.hasFragment) {
      return null;
    }
    return nearPaneCheckEndpoint(uri.authority, 443) == null
        ? null
        : uri.replace(path: '/api/info');
  }
  final endpoint = nearPaneCheckEndpoint(value, 18123);
  return endpoint == null
      ? null
      : Uri(
          scheme: 'https',
          host: endpoint.$1,
          port: endpoint.$2,
          path: '/api/info',
        );
}

enum NearPaneWebCheck { ready, unreachable, certificate, tls, differentService }

Future<NearPaneWebCheck> nearPaneCheckWeb(Uri address) async {
  const timeout = Duration(seconds: 5);
  final client = HttpClient()..connectionTimeout = timeout;
  Future<NearPaneWebCheck> readInfo() async {
    final request = await client.getUrl(address);
    request.followRedirects = false;
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok)
      return NearPaneWebCheck.differentService;
    final body = <int>[];
    await for (final chunk in response) {
      if (body.length + chunk.length > 32768)
        return NearPaneWebCheck.differentService;
      body.addAll(chunk);
    }
    final info = jsonDecode(utf8.decode(body));
    return info is Map &&
            info['app_name'] == 'NearPane' &&
            info['secure'] == true
        ? NearPaneWebCheck.ready
        : NearPaneWebCheck.differentService;
  }

  try {
    return await readInfo().timeout(timeout);
  } on HandshakeException catch (error) {
    return error.toString().toUpperCase().contains('CERTIFICATE_VERIFY_FAILED')
        ? NearPaneWebCheck.certificate
        : NearPaneWebCheck.tls;
  } on SocketException {
    return NearPaneWebCheck.unreachable;
  } on TimeoutException {
    return NearPaneWebCheck.unreachable;
  } on FormatException {
    return NearPaneWebCheck.differentService;
  } on HttpException {
    return NearPaneWebCheck.differentService;
  } finally {
    client.close(force: true);
  }
}
