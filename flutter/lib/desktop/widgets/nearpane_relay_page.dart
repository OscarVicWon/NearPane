import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart' hide Dialog;
import 'package:flutter_hbb/common/widgets/subnet_ui.dart';
import 'package:flutter_hbb/models/platform_model.dart';

const _configKey = 'nearpane-relay-config';
const _statusKey = 'nearpane-relay-status';
final _deviceId = RegExp(r'^[a-f0-9]{64}$');

class NearPaneRelayPage extends StatefulWidget {
  const NearPaneRelayPage({super.key});

  @override
  State<NearPaneRelayPage> createState() => _NearPaneRelayPageState();
}

class _NearPaneRelayPageState extends State<NearPaneRelayPage> {
  final _address = TextEditingController();
  final _peer = TextEditingController();
  var _certificate = '';
  var _token = '';
  var _receive = false;
  var _working = false;
  var _refreshing = false;
  var _fingerprint = '';
  var _status = '';
  var _notice = '';
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    _timer = Timer.periodic(const Duration(seconds: 3), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _address.dispose();
    _peer.dispose();
    super.dispose();
  }

  String t(String zh, String en) => subnetText(context, zh, en);

  Future<void> _load() async {
    try {
      final raw = await bind.mainGetOption(key: _configKey);
      final fingerprint = await bind.mainGetFingerprint();
      if (!mounted) return;
      if (raw.isNotEmpty) {
        final data = jsonDecode(raw) as Map<String, dynamic>;
        _address.text = data['address'] as String? ?? '';
        _certificate = data['ca'] as String? ?? '';
        _token = data['token'] as String? ?? '';
        _receive = data['receive'] == true;
      }
      setState(() => _fingerprint = fingerprint);
    } catch (_) {
      if (mounted) setState(() => _notice = t('无法读取中转设置。', 'Could not read relay settings.'));
    }
    await _refresh();
  }

  Future<void> _refresh() async {
    if (_refreshing || !mounted) return;
    _refreshing = true;
    try {
      final state = await bind.mainGetOption(key: _statusKey);
      if (mounted && state != _status) setState(() => _status = state);
    } catch (_) {
      if (mounted && _status.isNotEmpty) setState(() => _status = '');
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _import() async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    final path = files?.files.single.path;
    if (path == null || !mounted) return;
    final file = File(path);
    try {
      if (await file.length() > 4096) throw const FormatException();
      final data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final address = data['address'] as String;
      final token = data['token'] as String;
      final ca = data['ca'] as String;
      _checkFields(address, token, ca);
      if (!mounted) return;
      setState(() {
        _address.text = address;
        _certificate = ca;
        _token = token;
        _notice = t('已载入配对文件，点击「保存设置」。', 'Pairing file loaded. Save to apply.');
      });
    } catch (_) {
      if (mounted) setState(() => _notice = t('无法读取中转配对文件。', 'Invalid relay pairing file.'));
    }
  }

  void _checkFields(String address, String token, String ca) {
    final endpoint = Uri.tryParse('https://$address');
    if (endpoint == null ||
        endpoint.host.isEmpty ||
        !endpoint.hasPort ||
        endpoint.port < 1 ||
        endpoint.port > 65535 ||
        endpoint.userInfo.isNotEmpty ||
        endpoint.path.isNotEmpty ||
        endpoint.hasQuery ||
        endpoint.hasFragment ||
        !_deviceId.hasMatch(token) ||
        base64Decode(ca).isEmpty) {
      throw const FormatException();
    }
  }

  Future<bool> _save({bool? receive}) async {
    if (_working) return false;
    setState(() => _working = true);
    try {
      final enabled = receive ?? _receive;
      final address = _address.text.trim();
      Map<String, dynamic> config;
      if (receive == false) {
        final saved = await bind.mainGetOption(key: _configKey);
        config = saved.isEmpty
            ? <String, dynamic>{}
            : jsonDecode(saved) as Map<String, dynamic>;
      } else {
        _checkFields(address, _token, _certificate);
        config = {'address': address, 'token': _token, 'ca': _certificate};
      }
      await bind.mainSetOption(
        key: _configKey,
        value: config.isEmpty ? '' : jsonEncode({...config, 'receive': enabled}),
      );
      if (!mounted) return false;
      setState(() {
        _receive = enabled;
        _notice = t('设置已保存。', 'Settings saved.');
      });
      await _refresh();
      return true;
    } catch (_) {
      if (mounted) {
        setState(() => _notice = t(
          '请导入配对文件，并填写有效的服务器地址和端口。',
          'Import a pairing file and enter a valid server address with port.',
        ));
      }
      return false;
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _connect({bool files = false}) async {
    final peer = _peer.text.replaceAll(RegExp(r'[\s:]'), '').toLowerCase();
    if (!_deviceId.hasMatch(peer)) {
      setState(() => _notice = t('请粘贴被控端的设备连接码。', 'Paste the host device code.'));
      return;
    }
    if (!await _save() || !mounted) return;
    final destination = '${peer.substring(0, 32)}.${peer.substring(32)}.relay.nearpane.invalid';
    await connect(context, destination, isFileTransfer: files);
  }

  String get _statusLabel => switch (_status) {
    'online' => t('已连接中转站，等待控制端', 'Online on the relay'),
    'registering' => t('正在连接中转站', 'Connecting to the relay'),
    'busy' => t('已达到并发连接上限', 'All session slots are in use'),
    'needs_host' => t('请在「本机」开启远程访问并设置访问密码', 'Enable remote access and set a password in This device'),
    'unavailable' => t('连不上中转站，正在重试。请核对地址、证书和访问密钥', 'Relay unavailable. Check the address, certificate and access key.'),
    _ => _receive
        ? t('等待被控服务启动', 'Waiting for the host service')
        : t('接受中转连接已关闭', 'Incoming relay connections are off'),
  };

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(32, 12, 32, 30),
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 920),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(t('内网穿透 · 实验', 'Internet relay · Experimental'),
                style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 8),
            Text(t(
              '两端主动连到你的中转服务器。画面和键鼠经加密会话转发，流畅度取决于两端和服务器的网络。',
              'Both devices dial your relay. Screen and input stay in an encrypted session, with performance determined by both links.',
            )),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: _working ? null : _import,
                  icon: const Icon(Icons.file_open_outlined),
                  label: Text(t('导入服务器配对文件', 'Import server pairing file')),
                ),
                FilledButton.tonal(
                  onPressed: _working ? null : () => _save(),
                  child: Text(t('保存设置', 'Save settings')),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _address,
              enabled: !_working,
              decoration: InputDecoration(
                labelText: t('中转服务器地址和端口', 'Relay address and port'),
                hintText: 'relay.example.com:24443',
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 6),
            Text(_token.isEmpty
                ? t('配对文件提供访问密钥和证书。', 'The pairing file supplies the access key and certificate.')
                : t('已载入访问密钥和证书。', 'Access key and certificate loaded.')),
            const Divider(height: 26),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _receive,
              onChanged: _working || bind.isOutgoingOnly() ? null : (value) => _save(receive: value),
              title: Text(t('允许通过中转控制这台电脑', 'Allow incoming relay connections')),
              subtitle: Text(_statusLabel),
            ),
            if (_deviceId.hasMatch(_fingerprint))
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: _fingerprint));
                    if (mounted) setState(() => _notice = t('已复制本机设备连接码。', 'This device code was copied.'));
                  },
                  icon: const Icon(Icons.copy_outlined),
                  label: Text(t('复制本机设备连接码', 'Copy this device code')),
                ),
              ),
            if (!bind.isIncomingOnly()) ...[
              const Divider(height: 26),
              TextField(
                controller: _peer,
                enabled: !_working,
                decoration: InputDecoration(
                  labelText: t('对方设备连接码', 'Remote device code'),
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              Wrap(spacing: 8, children: [
                FilledButton(
                  onPressed: _working ? null : () => _connect(),
                  child: Text(t('通过中转连接', 'Connect via relay')),
                ),
                OutlinedButton(
                  onPressed: _working ? null : () => _connect(files: true),
                  child: Text(t('远程文件', 'Remote files')),
                ),
              ]),
            ],
            if (_notice.isNotEmpty)
              Padding(padding: const EdgeInsets.only(top: 10), child: Text(_notice)),
          ],
        ),
      ),
    ),
  );
}
