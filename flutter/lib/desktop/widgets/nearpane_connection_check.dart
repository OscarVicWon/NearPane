import 'dart:convert';

import 'package:flutter/material.dart';
import '../../common.dart' show isMacOS;
import '../../common/widgets/subnet_ui.dart';
import '../../models/platform_model.dart';
import '../nearpane_check_endpoint.dart';
import '../nearpane_usb.dart';

void showNearPaneConnectionCheck(
  BuildContext context, {
  String? peerName,
  String? address,
  required VoidCallback onThisDevice,
  required VoidCallback onRelay,
  VoidCallback? onUsb,
}) {
  showDialog<VoidCallback>(
    context: context,
    builder: (_) => _ConnectionCheck(
      peerName: peerName,
      address: address,
      onThisDevice: onThisDevice,
      onRelay: onRelay,
      onUsb: onUsb,
    ),
  ).then((action) {
    if (context.mounted) action?.call();
  });
}

class _ConnectionCheck extends StatefulWidget {
  const _ConnectionCheck({
    this.peerName,
    this.address,
    required this.onThisDevice,
    required this.onRelay,
    this.onUsb,
  });

  final String? peerName, address;
  final VoidCallback onThisDevice, onRelay;
  final VoidCallback? onUsb;

  @override
  State<_ConnectionCheck> createState() => _ConnectionCheckState();
}

class _ConnectionCheckState extends State<_ConnectionCheck> {
  late Future<List<List<_Check>>> _checks;
  bool _running = true;
  final _webAddress = TextEditingController();
  bool _webChecking = false;
  String? _webStatus;

  String t(String zh, String en) => subnetText(context, zh, en);

  @override
  void initState() {
    super.initState();
    _checks = Future.microtask(_runChecks);
  }

  @override
  void dispose() {
    _webAddress.dispose();
    super.dispose();
  }

  Future<void> _checkWeb() async {
    final address = nearPaneWebCheckUri(_webAddress.text);
    if (address == null) {
      setState(
        () => _webStatus = t('请输入有效的网页地址。', 'Enter a valid browser address.'),
      );
      return;
    }
    setState(() {
      _webChecking = true;
      _webStatus = null;
    });
    try {
      final result = await nearPaneCheckWeb(address);
      if (!mounted) return;
      setState(
        () => _webStatus = switch (result) {
          NearPaneWebCheck.ready => t(
            '网页服务可达，登录仍需验证。',
            'Browser access is reachable. Sign-in is still required.',
          ),
          NearPaneWebCheck.unreachable => t(
            '端口无回应，请检查对方的网页接入开关和地址。',
            'Port did not respond. Check browser access and the address on the host.',
          ),
          NearPaneWebCheck.certificate => t(
            '这台电脑不信任对方的 HTTPS 证书。',
            'This computer does not trust the host’s HTTPS certificate.',
          ),
          NearPaneWebCheck.tls => t(
            '已到达该端口，HTTPS 握手失败。',
            'The port responded, but the HTTPS handshake failed.',
          ),
          NearPaneWebCheck.differentService => t(
            '地址有回应，但未提供邻屏网页接入。',
            'The address responded without serving NearPane browser access.',
          ),
        },
      );
    } catch (_) {
      if (mounted)
        setState(
          () => _webStatus = t('网页接入检测失败。', 'Browser access check failed.'),
        );
    } finally {
      if (mounted) setState(() => _webChecking = false);
    }
  }

  _Check get _unavailable => _Check(
    t('无法读取状态', 'Status unavailable'),
    t('稍后重试。', 'Try again.'),
    false,
  );

  Future<List<List<_Check>>> _runChecks() async {
    if (!mounted) return [];
    try {
      return await Future.wait([
        _checkLocal(),
        if (widget.peerName != null) _checkPeer(),
        _checkRelay(),
        if (widget.onUsb != null) _checkUsb(),
      ]);
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Future<List<_Check>> _checkLocal() async {
    try {
      final info = jsonDecode(await bind.mainGetLanServerInfo()) as Map;
      if (!mounted) return [];
      final credentials = info['configured'] == true;
      final listening = info['running'] == true;
      final off = info['service_stopped'] == true;
      final capture = !isMacOS || bind.mainIsCanScreenRecording(prompt: false);
      final input = !isMacOS || bind.mainIsProcessTrusted(prompt: false);
      final webEnabled = info['web_access_enabled'] == true;
      final web = info['web_runtime'] as Map? ?? const {};
      final webListening = webEnabled && web['state'] == 'listening';
      final webError = web['last_error'] as String? ?? '';
      return [
        _Check(
          t('本机远程访问', 'Incoming access'),
          listening
              ? t('已就绪', 'Ready')
              : off
              ? t('远程访问已关闭', 'Remote access is off')
              : !credentials
              ? t('请先设置访问密码', 'Set an access password')
              : t('接入服务尚未就绪', 'The listener is not ready'),
          listening,
          widget.onThisDevice,
        ),
        _Check(
          t('本机网页接入', 'Incoming browser access'),
          webListening
              ? t('已监听', 'Listening')
              : !webEnabled
              ? t('已关闭', 'Off')
              : webError.isNotEmpty
              ? webError
              : t('尚未监听', 'Listener not ready'),
          webEnabled ? webListening : null,
          widget.onThisDevice,
        ),
        if (isMacOS) ...[
          _Check(
            t('屏幕录制权限', 'Screen recording'),
            capture ? t('已授权', 'Allowed') : t('请在本机授权', 'Allow on this Mac'),
            capture,
            widget.onThisDevice,
          ),
          _Check(
            t('辅助功能权限', 'Accessibility'),
            input ? t('已授权', 'Allowed') : t('请在本机授权', 'Allow on this Mac'),
            input,
            widget.onThisDevice,
          ),
        ] else if (!off && info['host_permissions_ready'] != true)
          _Check(
            t('本机接入权限', 'Host permissions'),
            t('本机需要进一步授权', 'This device needs additional access'),
            false,
            widget.onThisDevice,
          ),
      ];
    } catch (_) {
      return mounted ? [_unavailable] : [];
    }
  }

  Future<List<_Check>> _checkPeer() async {
    final title = widget.peerName!;
    final address = widget.address;
    final endpoint = address == null
        ? null
        : nearPaneCheckEndpoint(address, 21118);
    if (endpoint == null) {
      return [
        _Check(title, t('没有可检测的直连地址', 'No direct address to check'), null),
      ];
    }
    try {
      final responds = await nearPanePortResponds(endpoint.$1, endpoint.$2);
      if (!mounted) return [];
      return [
        _Check(
          title,
          responds
              ? t(
                  '$address 的端口有回应，连接时仍会验证身份。',
                  '$address responds. Identity is checked on connection.',
                )
              : t(
                  '$address 的端口无回应，请检查对方邻屏和网络。',
                  '$address did not respond. Check the peer app and network.',
                ),
          responds,
        ),
      ];
    } catch (_) {
      return mounted ? [_unavailable] : [];
    }
  }

  Future<List<_Check>> _checkRelay() async {
    try {
      final raw = await bind.mainGetOption(key: 'nearpane-relay-config');
      if (!mounted) return [];
      final title = t('中转服务器', 'Relay server');
      if (raw.isEmpty) {
        return [
          _Check(title, t('尚未配置', 'Not configured'), null, widget.onRelay),
        ];
      }
      final data = jsonDecode(raw) as Map;
      final endpoint = nearPaneCheckEndpoint(data['address'] as String, 24443);
      if (endpoint == null)
        return [
          _Check(title, t('地址无效', 'Invalid address'), false, widget.onRelay),
        ];
      final status = await bind.mainGetOption(key: 'nearpane-relay-status');
      final responds = await nearPanePortResponds(endpoint.$1, endpoint.$2);
      if (!mounted) return [];
      final registered = status == 'online' || status == 'busy';
      final details = !responds
          ? t('端口无回应', 'Port did not respond')
          : registered
          ? t('端口可达，本机已注册', 'Port reachable, device registered')
          : data['receive'] != true
          ? t('端口可达，本机未开启中转接入', 'Port reachable, incoming relay access is off')
          : status == 'needs_host'
          ? t('端口可达，请先开启本机远程访问', 'Port reachable, enable incoming access first')
          : t('端口可达，本机尚未注册', 'Port reachable, device not registered');
      return [
        _Check(
          title,
          details,
          !responds
              ? false
              : registered
              ? true
              : null,
          widget.onRelay,
        ),
      ];
    } catch (_) {
      return mounted ? [_unavailable] : [];
    }
  }

  Future<List<_Check>> _checkUsb() async {
    var app = bind.mainGetLocalOption(key: 'nearpane-usb-client');
    if (isMacOS) app = findInstalledMacUsbApp(app, sharing: false);
    final hub = bind.mainGetLocalOption(key: 'nearpane-usb-hub').trim();
    bool? clientOnline;
    if (app.isNotEmpty) {
      try {
        await UsbClient(app).command('GET CLIENT STATE');
        clientOnline = true;
      } catch (_) {
        clientOnline = false;
      }
    }
    bool? hubOnline;
    if (isPrivateUsbAddress(hub)) {
      try {
        hubOnline = await nearPanePortResponds(hub, usbPort);
      } catch (_) {
        hubOnline = false;
      }
    }
    if (!mounted) return [];
    return [
      _Check(
        t('VirtualHere 客户端', 'VirtualHere client'),
        clientOnline == null
            ? t('尚未找到客户端', 'Client not configured')
            : clientOnline
            ? t('客户端有回应', 'Client responded')
            : t('客户端无回应，请先打开 VirtualHere', 'No reply. Open VirtualHere first.'),
        clientOnline,
        widget.onUsb,
      ),
      if (hubOnline != null)
        _Check(
          t('USB 共享端', 'USB hub'),
          hubOnline
              ? t('$hub:$usbPort 有回应', '$hub:$usbPort responds')
              : t('$hub:$usbPort 无回应', '$hub:$usbPort did not respond'),
          hubOnline,
          widget.onUsb,
        ),
    ];
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(t('连接自检', 'Connection check')),
    content: SizedBox(
      width: 540,
      child: FutureBuilder<List<List<_Check>>>(
        future: _checks,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const LinearProgressIndicator();
          }
          final rows =
              snapshot.data?.expand((group) => group) ?? [_unavailable];
          return SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final row in rows)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      row.ok == true
                          ? Icons.check_circle_outline
                          : row.ok == false
                          ? Icons.error_outline
                          : Icons.info_outline,
                    ),
                    title: Text(row.title),
                    subtitle: Text(row.detail),
                    trailing: row.action == null
                        ? null
                        : TextButton(
                            onPressed: () => Navigator.pop(context, row.action),
                            child: Text(t('打开', 'Open')),
                          ),
                  ),
                const Divider(),
                TextField(
                  controller: _webAddress,
                  enabled: !_webChecking,
                  decoration: InputDecoration(
                    labelText: t('远端网页地址', 'Remote browser address'),
                    hintText: '192.168.1.20:18123',
                  ),
                  onSubmitted: (_) => _checkWeb(),
                ),
                TextButton(
                  onPressed: _webChecking ? null : _checkWeb,
                  child: Text(
                    _webChecking
                        ? t('检测中…', 'Checking…')
                        : t('检测网页接入', 'Check browser access'),
                  ),
                ),
                if (_webStatus != null) Text(_webStatus!),
              ],
            ),
          );
        },
      ),
    ),
    actions: [
      TextButton(
        onPressed: _running
            ? null
            : () => setState(() {
                _running = true;
                _checks = _runChecks();
              }),
        child: Text(t('重新检查', 'Check again')),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(t('关闭', 'Close')),
      ),
    ],
  );
}

class _Check {
  const _Check(this.title, this.detail, this.ok, [this.action]);
  final String title, detail;
  final bool? ok;
  final VoidCallback? action;
}
