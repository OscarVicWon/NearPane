import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

const usbPort = 7575;
final _addressPattern = RegExp(r'^[a-zA-Z0-9_.:-]{1,200}$');
final _vidPid = RegExp(r'^([0-9a-f]{1,4})/([0-9a-f]{1,4})$', caseSensitive: false);
final _macExecutableName = RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9_.-]*$');

String findInstalledMacUsbApp(String stored, {required bool sharing}) {
  if (stored.isNotEmpty && Directory(stored).existsSync()) return stored;
  final names = sharing
      ? const ['VirtualHereServerUniversal.app', 'VirtualHereServer.app']
      : const ['VirtualHereUniversal.app', 'VirtualHere.app', 'VirtualHere/VirtualHere.app'];
  final home = Platform.environment['HOME'];
  for (final directory in ['/Applications', if (home != null) p.join(home, 'Applications')]) {
    for (final name in names) {
      final path = p.join(directory, name);
      if (Directory(path).existsSync()) return path;
    }
  }
  return '';
}

bool isPrivateUsbAddress(String value) {
  final ip = InternetAddress.tryParse(value);
  if (ip == null || ip.type != InternetAddressType.IPv4) return false;
  final bytes = ip.rawAddress;
  return bytes[0] == 10 ||
      (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
      (bytes[0] == 192 && bytes[1] == 168) ||
      (bytes[0] == 100 && bytes[1] >= 64 && bytes[1] <= 127);
}

String usbAllowedDevices(String values) {
  final items = <String>{};
  for (final value in values.split(RegExp(r'[,，\n]'))) {
    final match = _vidPid.firstMatch(value.trim());
    if (match == null) throw const FormatException('Use VID/PID, for example 10c4/ea60.');
    final vid = int.parse(match[1]!, radix: 16);
    final pid = int.parse(match[2]!, radix: 16);
    if (vid == 0) throw const FormatException('USB vendor ID cannot be zero.');
    items.add('${vid.toRadixString(16)}/${pid.toRadixString(16)}');
  }
  return items.join(',');
}

class UsbDevice {
  const UsbDevice(this.id, this.name, this.bound, this.mine);

  final String id;
  final String name;
  final bool bound;
  final bool mine;
}

class UsbHub {
  const UsbHub(this.connected, this.devices);

  final bool connected;
  final List<UsbDevice> devices;
}

UsbHub readUsbHub(String content, String host, String localHostname) {
  final root = XmlDocument.parse(content).rootElement;
  if (root.name.local != 'state') {
    throw const FormatException('Unexpected VirtualHere device list.');
  }
  final devices = <UsbDevice>[];
  var connected = false;
  for (final server in root.findElements('server')) {
    final connection = server.findElements('connection').firstOrNull;
    if (connection == null ||
        connection.getAttribute('port') != '$usbPort' ||
        ((int.tryParse(connection.getAttribute('state') ?? '') ?? 0) & 3) != 3 ||
        !const ['host', 'hostname', 'ip', 'ipAddress'].any(
          (name) => connection.getAttribute(name) == host,
        )) {
      continue;
    }
    connected = true;
    final hub = connection.getAttribute('hostname') ?? '';
    if (hub.isEmpty) continue;
    for (final device in server.findElements('device')) {
      final address = device.getAttribute('address') ?? '';
      final id = '$hub.$address';
      final state = int.tryParse(device.getAttribute('state') ?? '') ?? 0;
      if (address.isEmpty || !_addressPattern.hasMatch(id) || (state & 1) == 0) continue;
      final name = device.getAttribute('nickname');
      final owner = device.getAttribute('boundClientHostname') ?? '';
      final mine = owner.isNotEmpty &&
          owner.split('.').first.toLowerCase() == localHostname.split('.').first.toLowerCase();
      devices.add(UsbDevice(
        id,
        name != null && name.isNotEmpty ? name : device.getAttribute('product') ?? id,
        (state & 2) != 0,
        mine,
      ));
    }
  }
  return UsbHub(connected, devices);
}

String readMacUsbExecutableName(String content, {required bool sharing}) {
  final dict = XmlDocument.parse(content).rootElement.getElement('dict');
  final fields = dict?.childElements.toList() ?? const <XmlElement>[];
  final values = <String, String>{};
  for (var i = 0; i + 1 < fields.length; i += 2) {
    if (fields[i].name.local == 'key' && fields[i + 1].name.local == 'string') {
      values[fields[i].innerText] = fields[i + 1].innerText;
    }
  }
  final expectedId = sharing ? 'com.virtualhere.vhusbd' : 'com.virtualhere.client';
  if (values['CFBundleIdentifier'] != expectedId) {
    throw FormatException(sharing
        ? 'Choose the VirtualHere USB Server application.'
        : 'Choose the VirtualHere USB Client application.');
  }
  final name = values['CFBundleExecutable'] ?? '';
  if (!_macExecutableName.hasMatch(name)) {
    throw const FormatException('The VirtualHere bundle has no valid executable.');
  }
  return name;
}

Future<String> usbExecutable(String path, {bool sharing = false}) async {
  var exe = path;
  if (Platform.isMacOS && p.extension(path).toLowerCase() == '.app') {
    final result = await Process.run('/usr/bin/plutil', [
      '-convert', 'xml1', '-o', '-',
      p.join(path, 'Contents', 'Info.plist'),
    ]);
    if (result.exitCode != 0) {
      throw const FormatException('Could not read the VirtualHere app bundle.');
    }
    final name = readMacUsbExecutableName(
      result.stdout as String,
      sharing: sharing,
    );
    exe = p.join(path, 'Contents', 'MacOS', name);
  } else if (!Platform.isWindows || !path.toLowerCase().endsWith('.exe')) {
    throw const FormatException('Choose the official VirtualHere app.');
  }
  if (!await File(exe).exists()) {
    throw const FileSystemException('The VirtualHere executable was not found.');
  }
  return exe;
}

Future<void> openUsbApp(
  String path, {
  bool sharing = false,
  List<String> arguments = const [],
}) async {
  final exe = await usbExecutable(path, sharing: sharing);
  if (Platform.isMacOS) {
    final result = await Process.run('/usr/bin/open', [
      '-a',
      path,
      if (arguments.isNotEmpty) '--args',
      ...arguments,
    ]);
    if (result.exitCode != 0) {
      final detail = result.stderr.toString().trim();
      throw ProcessException(
        'open',
        const [],
        detail.isEmpty ? 'Could not open VirtualHere.' : detail,
        result.exitCode,
      );
    }
  } else {
    await Process.start(exe, arguments, mode: ProcessStartMode.detached);
  }
}

Future<void> checkUsbHub(String address) async {
  if (!isPrivateUsbAddress(address)) {
    throw const FormatException('Enter a private LAN or VPN IPv4 address.');
  }
  final socket = await Socket.connect(address, usbPort, timeout: const Duration(seconds: 3));
  socket.destroy();
}

class UsbClient {
  const UsbClient(this.path);

  final String path;

  Future<String> command(String value) async {
    final exe = await usbExecutable(path);
    final directory = Platform.isWindows ? await Directory.systemTemp.createTemp('nearpane-usb-') : null;
    final output = directory == null ? null : File(p.join(directory.path, 'reply.txt'));
    try {
      final child = await Process.start(exe, ['-t', value, if (output != null) '-r=${output.path}']);
      final stdout = child.stdout.expand((chunk) => chunk).toList();
      final stderr = child.stderr.expand((chunk) => chunk).toList();
      final exit = await child.exitCode.timeout(
        const Duration(seconds: 7),
        onTimeout: () {
          child.kill();
          throw TimeoutException('The VirtualHere client did not reply.');
        },
      );
      final console = await stdout;
      final diagnostic = _decode(await stderr).trim();
      final bytes = output != null && await output.exists() ? await output.readAsBytes() : console;
      final reply = _decode(bytes).replaceAll('\u0000', '').trim();
      if (exit != 0 || reply.isEmpty || RegExp(r'^(IPC ERROR|ERROR|FAILED)', caseSensitive: false).hasMatch(reply)) {
        final message = diagnostic.isNotEmpty ? diagnostic : reply;
        final detail = message.split('\n').first.trim();
        throw ProcessException(
          'VirtualHere',
          const [],
          detail.isEmpty
              ? 'No reply. Open the VirtualHere USB Client and complete its setup.'
              : detail.substring(0, detail.length > 200 ? 200 : detail.length),
          exit,
        );
      }
      return reply;
    } finally {
      if (output != null && await output.exists()) await output.delete();
      if (directory != null) await directory.delete();
    }
  }

  static String _decode(List<int> bytes) {
    if (bytes.length >= 2 && bytes[0] == 0xff && bytes[1] == 0xfe) {
      final data = ByteData.sublistView(Uint8List.fromList(bytes));
      return String.fromCharCodes([
        for (int index = 2; index + 1 < data.lengthInBytes; index += 2)
          data.getUint16(index, Endian.little),
      ]);
    }
    return utf8.decode(bytes, allowMalformed: true).replaceFirst('\ufeff', '');
  }

  Future<UsbHub> devices(String address) async => readUsbHub(
    await command('GET CLIENT STATE'), address, Platform.localHostname,
  );

  Future<void> addHub(String address) async {
    await checkUsbHub(address);
    if ((await devices(address)).connected) return;
    final endpoint = '$address:$usbPort';
    try {
      await command('MANUAL HUB ADD,$endpoint');
    } on ProcessException {
      final entries = (await command('MANUAL HUB LIST')).split('\n').map((line) => line.trim());
      if (!entries.contains(endpoint) && !entries.contains(address)) rethrow;
    }
  }

  Future<void> mount(String address, UsbDevice item, {required bool release}) async {
    if (!isPrivateUsbAddress(address)) throw const FormatException('Invalid USB hub address.');
    final fresh = (await devices(address)).devices.where((device) => device.id == item.id).firstOrNull;
    if (fresh == null || (release && !fresh.mine) || (!release && fresh.bound)) {
      throw const FormatException('The USB device state changed. Refresh and try again.');
    }
    await command('${release ? 'STOP USING' : 'USE'},${fresh.id}');
  }
}
