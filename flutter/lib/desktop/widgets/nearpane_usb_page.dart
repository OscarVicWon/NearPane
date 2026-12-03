import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/widgets/subnet_ui.dart';
import 'package:flutter_hbb/desktop/nearpane_usb.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/utils/platform_channel.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

class NearPaneUsbPage extends StatefulWidget {
  const NearPaneUsbPage({super.key});

  @override
  State<NearPaneUsbPage> createState() => _NearPaneUsbPageState();
}

class _NearPaneUsbPageState extends State<NearPaneUsbPage> {
  final _hub = TextEditingController(text: bind.mainGetLocalOption(key: 'nearpane-usb-hub'));
  final _shareIp = TextEditingController(text: bind.mainGetLocalOption(key: 'nearpane-usb-share-ip'));
  final _allowed = TextEditingController(text: bind.mainGetLocalOption(key: 'nearpane-usb-allowed'));
  var _client = bind.mainGetLocalOption(key: 'nearpane-usb-client');
  var _server = bind.mainGetLocalOption(key: 'nearpane-usb-server');
  var _working = false;
  var _sharing = false;
  var _notice = '';
  var _visibleHub = '';
  var _devices = const <UsbDevice>[];

  @override
  void initState() {
    super.initState();
    if (Platform.isMacOS) {
      _client = _installedMacApp(_client, const [
        'VirtualHereUniversal.app', 'VirtualHere.app', 'VirtualHere/VirtualHere.app',
      ]);
      _server = _installedMacApp(_server, const [
        'VirtualHereServerUniversal.app', 'VirtualHereServer.app',
      ]);
    }
  }

  String _installedMacApp(String stored, List<String> names) {
    if (stored.isNotEmpty && Directory(stored).existsSync()) return stored;
    final home = Platform.environment['HOME'];
    for (final directory in ['/Applications', if (home != null) p.join(home, 'Applications')]) {
      for (final name in names) {
        final path = p.join(directory, name);
        if (Directory(path).existsSync()) return path;
      }
    }
    return '';
  }

  @override
  void dispose() {
    _hub.dispose();
    _shareIp.dispose();
    _allowed.dispose();
    super.dispose();
  }

  String t(String zh, String en) => subnetText(context, zh, en);

  Future<void> _run(Future<void> Function() action) async {
    if (_working) return;
    setState(() {
      _working = true;
      _notice = '';
    });
    try {
      await action();
    } catch (error) {
      if (mounted) setState(() => _notice = error.toString());
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _chooseApp() async {
    final sharing = _sharing;
    final path = Platform.isMacOS
        ? await RdPlatformChannel.instance.pickUsbApplication(
            sharing
                ? t('选择 VirtualHere USB 共享端', 'Select the VirtualHere USB Server')
                : t('选择 VirtualHere USB 客户端', 'Select the VirtualHere USB Client'),
          )
        : (await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: ['exe']))
            ?.files.single.path;
    if (path == null || !mounted) return;
    await usbExecutable(path, sharing: sharing);
    if (!mounted) return;
    await bind.mainSetLocalOption(
      key: sharing ? 'nearpane-usb-server' : 'nearpane-usb-client',
      value: path,
    );
    if (!mounted) return;
    setState(() {
      if (sharing) {
        _server = path;
      } else {
        _client = path;
        _visibleHub = '';
        _devices = const [];
      }
    });
  }

  Future<void> _vendorDownload() async {
    final page = !_sharing
        ? 'usb_client_software'
        : Platform.isMacOS ? 'osx_server_software' : 'windows_server_software';
    final ok = await launchUrl(Uri.https('www.virtualhere.com', '/$page'),
        mode: LaunchMode.externalApplication);
    if (!ok) throw const FormatException('Could not open the VirtualHere download page.');
  }

  Future<void> _startSharing() async {
    final address = _shareIp.text.trim();
    final allow = usbAllowedDevices(_allowed.text);
    final interfaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
    if (!isPrivateUsbAddress(address) ||
        !interfaces.any((item) => item.addresses.any((ip) => ip.address == address))) {
      throw const FormatException('Enter an IPv4 address assigned to this PC on your LAN or VPN.');
    }
    try {
      await checkUsbHub(address);
      throw const FormatException('Port 7575 is already in use. Stop the existing USB server first.');
    } on SocketException {
      // A configured share is launched only after the user starts it explicitly.
    }
    final appData = await getApplicationSupportDirectory();
    final folder = await Directory(p.join(appData.path, 'usb-advanced')).create(recursive: true);
    final ini = File(p.join(folder.path, 'server.ini'));
    final lines = await ini.exists() ? await ini.readAsLines() : <String>[];
    final managed = RegExp(r'^\s*(ServerName|AllowedDevices|NetworkInterface|UseAVAHI|TCPPort)\s*=', caseSensitive: false);
    await ini.writeAsString([
      ...lines.where((line) => !managed.hasMatch(line)),
      'ServerName=NearPane USB',
      'AllowedDevices=$allow',
      'NetworkInterface=$address',
      'UseAVAHI=0',
      'TCPPort=$usbPort',
      '',
    ].join('\n'), flush: true);
    await openUsbApp(_server, sharing: true, arguments: ['-c', ini.path]);
    await bind.mainSetLocalOption(key: 'nearpane-usb-share-ip', value: address);
    await bind.mainSetLocalOption(key: 'nearpane-usb-allowed', value: allow);
    if (mounted) setState(() => _notice = t(
      '已启动共享端，请处理 VirtualHere 的授权提示。结束共享时关闭 VirtualHere 服务端。',
      'Sharing was started. Complete VirtualHere permissions. Quit its server to end sharing.',
    ));
  }

  Future<void> _readDevices({bool connect = false}) async {
    final address = _hub.text.trim();
    if (!isPrivateUsbAddress(address)) throw const FormatException('Enter a private LAN or VPN IPv4 address.');
    final client = UsbClient(_client);
    if (connect) {
      await checkUsbHub(address);
      try {
        await client.command('GET CLIENT STATE');
      } on ProcessException {
        await openUsbApp(_client);
        await Future<void>.delayed(const Duration(seconds: 2));
      }
      await client.addHub(address);
      await bind.mainSetLocalOption(key: 'nearpane-usb-hub', value: address);
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    final state = await client.devices(address);
    if (mounted) setState(() {
      _visibleHub = address;
      _devices = state.devices;
      _notice = state.connected
          ? t('已连接 USB 共享端', 'USB hub connected')
          : t('共享端尚未就绪，打开 VirtualHere 后点刷新。', 'USB hub is not ready. Open VirtualHere and refresh.');
    });
  }

  Future<void> _mount(UsbDevice device, bool release) async {
    final address = _hub.text.trim();
    if (address != _visibleHub) throw const FormatException('Refresh the device list for the selected hub.');
    await UsbClient(_client).mount(address, device, release: release);
    await _readDevices();
    if (mounted) setState(() => _notice = release
        ? t('已发送释放请求。', 'Release requested.')
        : t('已发送挂载请求，请等待系统识别设备。', 'Mount requested. Wait for your OS to detect the device.'));
  }

  InputDecoration _field(String label, [String? hint]) => InputDecoration(
    labelText: label,
    hintText: hint,
    border: const OutlineInputBorder(),
  );

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(32, 12, 32, 30),
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 920),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(t('USB over IP · 高级', 'USB over IP · Advanced'),
                style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 8),
            Text(t(
              '使用 VirtualHere 的官方客户端和驱动，让远程 USB 设备像插在本机上一样使用。适用可信局域网和 OpenVPN。',
              'Use the official VirtualHere apps and drivers to mount USB devices over a trusted LAN or OpenVPN.',
            )),
            const SizedBox(height: 14),
            Align(
              alignment: Alignment.centerLeft,
              child: SegmentedButton<bool>(
                segments: [
                  ButtonSegment(value: false, label: Text(t('挂载远程 USB', 'Mount a remote USB device'))),
                  ButtonSegment(value: true, label: Text(t('共享本机 USB', 'Share local USB'))),
                ],
                selected: {_sharing},
                onSelectionChanged: _working ? null : (selection) => setState(() {
                  _sharing = selection.first;
                  _notice = '';
                }),
              ),
            ),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              OutlinedButton(
                onPressed: _working ? null : () => _run(_chooseApp),
                child: Text(_sharing
                    ? t('选择共享端', 'Choose USB server')
                    : t('选择客户端', 'Choose USB client')),
              ),
              if (!_sharing && _client.isNotEmpty)
                TextButton(
                  onPressed: _working ? null : () => _run(() => openUsbApp(_client)),
                  child: Text(t('打开 VirtualHere 客户端', 'Open VirtualHere Client')),
                ),
              TextButton(
                onPressed: _working ? null : () => _run(_vendorDownload),
                child: Text(_sharing
                    ? t('下载共享端（插 USB 的电脑）', 'Download the USB server')
                    : t('下载客户端（使用远程 USB 的电脑）', 'Download the USB client')),
              ),
            ]),
            if ((_sharing ? _server : _client).isNotEmpty)
              Text(_sharing ? _server : _client)
            else if (Platform.isMacOS)
              Text(_sharing
                  ? t('在「应用程序」中安装 VirtualHereServerUniversal.app',
                      'Install VirtualHereServerUniversal.app in Applications')
                  : t('在「应用程序」中安装 VirtualHereUniversal.app',
                      'Install VirtualHereUniversal.app in Applications'))
            else
              Text(t('尚未选择 VirtualHere 程序', 'Choose the VirtualHere app')),
            const SizedBox(height: 14),
            if (_sharing) ...[
              TextField(
                enabled: !_working,
                controller: _shareIp,
                decoration: _field(t('本机局域网或 VPN IPv4', 'Local LAN or VPN IPv4')),
              ),
              const SizedBox(height: 10),
              TextField(
                enabled: !_working,
                controller: _allowed,
                decoration: _field(t('允许共享的 VID/PID', 'Allowed USB VID/PID'), '10c4/ea60,303a/1001'),
              ),
              const SizedBox(height: 8),
              Text(t(
                '试用版的网卡绑定取决于厂商授权。请在可信网络使用 TCP 7575，路由器保持该端口无公网映射。',
                'Interface binding depends on your VirtualHere license. Use TCP 7575 on trusted networks and leave it unmapped on your router.',
              )),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton(
                  onPressed: _working || _server.isEmpty ? null : () => _run(_startSharing),
                  child: Text(t('启动共享端', 'Start sharing')),
                ),
              ),
            ] else ...[
              TextField(
                controller: _hub,
                enabled: !_working,
                onChanged: (_) => setState(() => _devices = const []),
                decoration: _field(t('共享端局域网或 VPN IPv4', 'USB hub LAN or VPN IPv4'), '192.168.1.20'),
              ),
              const SizedBox(height: 10),
              Wrap(spacing: 8, children: [
                FilledButton(
                  onPressed: _working || _client.isEmpty ? null : () => _run(() => _readDevices(connect: true)),
                  child: Text(t('连接共享端', 'Connect to USB hub')),
                ),
                OutlinedButton(
                  onPressed: _working || _client.isEmpty ? null : () => _run(_readDevices),
                  child: Text(t('刷新设备', 'Refresh devices')),
                ),
              ]),
              for (final device in _devices)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.usb),
                  title: Text(device.name),
                  subtitle: Text(device.id),
                  trailing: TextButton(
                    onPressed: _working || (device.bound && !device.mine)
                        ? null
                        : () => _run(() => _mount(device, device.mine)),
                    child: Text(device.mine
                        ? t('释放', 'Release')
                        : device.bound ? t('使用中', 'In use') : t('挂载', 'Mount')),
                  ),
                ),
            ],
            if (_working) const LinearProgressIndicator(),
            if (_notice.isNotEmpty) Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(_notice),
            ),
          ],
        ),
      ),
    ),
  );
}
