import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../common/widgets/subnet_ui.dart';
import '../../models/platform_model.dart';

bool _showing = false;

Future<void> showNearPaneWebAccess(BuildContext context) async {
  if (_showing) return;
  _showing = true;
  try {
    await showDialog<void>(
      context: context,
      builder: (_) => const _WebAccess(),
    );
  } finally {
    _showing = false;
  }
}

class _WebAccess extends StatefulWidget {
  const _WebAccess();

  @override
  State<_WebAccess> createState() => _WebAccessState();
}

class _WebAccessState extends State<_WebAccess> {
  Map<String, dynamic>? _info;
  late final Timer _timer;
  bool _reading = false;
  bool _changing = false;
  String _error = '';
  String _notice = '';

  String t(String zh, String en) => subnetText(context, zh, en);

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_reading || !mounted) return;
    _reading = true;
    try {
      final info =
          jsonDecode(await bind.mainGetLanServerInfo()) as Map<String, dynamic>;
      if (mounted) setState(() => _info = info);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      _reading = false;
    }
  }

  Future<void> _change(Future<void> Function() change) async {
    if (_changing) return;
    setState(() {
      _changing = true;
      _error = '';
      _notice = '';
    });
    try {
      await change();
      await _refresh();
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _changing = false);
    }
  }

  Future<void> _decide(String action, String id) => _change(() async {
    final error = await bind.mainManageWebTrust(action: action, id: id);
    if (error.isNotEmpty) throw Exception(error);
  });

  Future<void> _exportCertificate(String source) => _change(() async {
    final certificate = await File(source).readAsBytes();
    final destination = await FilePicker.saveFile(
      fileName: 'NearPane-local-CA.cer',
    );
    if (destination == null) return;
    await File(destination).writeAsBytes(certificate, flush: true);
    if (mounted) {
      setState(
        () => _notice = t(
          '已保存证书，可用隔空投送发给 iPad。',
          'Certificate saved. AirDrop it to your iPad.',
        ),
      );
    }
  });

  String _status(bool enabled, Map<dynamic, dynamic> runtime) {
    if (!enabled) return t('网页接入已关闭', 'Browser access is off');
    if (_info?['configured'] != true)
      return t('请先设置访问密码', 'Set an access password first');
    if (_info?['host_permissions_ready'] != true)
      return t('请先完成本机远程权限授权', 'Allow remote desktop permissions first');
    if (_info?['service_stopped'] == true)
      return t('请先打开首页的远程访问', 'Enable incoming access on the home page');
    return switch (runtime['state']) {
      'listening' => t('网页接入已就绪', 'Browser access is ready'),
      'failed' => t('网页服务启动失败', 'Browser listener failed to start'),
      _ => t('网页服务尚未监听', 'Browser listener is not ready'),
    };
  }

  String _accessResult(Object? result) => switch (result) {
    'connected' => t('已连接', 'Connected'),
    'approved_once' => t('仅允许本次', 'Allowed once'),
    'approved_trusted' => t('允许并加入白名单', 'Approved and trusted'),
    'declined' => t('已拒绝', 'Declined'),
    'revoked' => t('已撤销白名单', 'Trust revoked'),
    _ => t('接入记录', 'Browser activity'),
  };

  String _accessTime(Object? seconds) {
    if (seconds is! int) return '';
    final time = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
    final localizations = MaterialLocalizations.of(context);
    final date = localizations.formatShortDate(time);
    final hour = localizations.formatTimeOfDay(
      TimeOfDay.fromDateTime(time),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    return '$date $hour';
  }

  @override
  Widget build(BuildContext context) {
    final enabled = _info?['web_access_enabled'] == true;
    final runtime = _info?['web_runtime'] as Map? ?? const {};
    final trust = _info?['web_trust'] as Map? ?? const {};
    final endpoints = (runtime['endpoints'] as List? ?? const [])
        .whereType<String>();
    final pending = (trust['pending'] as List? ?? const []).whereType<Map>();
    final trusted = (trust['trusted'] as List? ?? const []).whereType<Map>();
    final history = (trust['history'] as List? ?? const []).whereType<Map>();
    final certificate = _info?['web_ca_certificate_path'] as String? ?? '';
    final runtimeError = runtime['last_error'] as String? ?? '';
    final listening = enabled && runtime['state'] == 'listening';
    return AlertDialog(
      title: Text(t('网页接入', 'Browser access')),
      scrollable: true,
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(t('允许局域网网页控制', 'Allow LAN browser control')),
              subtitle: Text(
                _info == null
                    ? t('正在读取…', 'Checking…')
                    : _status(enabled, runtime),
              ),
              value: enabled,
              onChanged: _info == null || _changing
                  ? null
                  : (value) => _change(() async {
                      await bind.mainSetOption(
                        key: 'web-access-enabled',
                        value: value ? 'Y' : 'N',
                      );
                    }),
            ),
            if (enabled && runtimeError.isNotEmpty)
              SelectableText(runtimeError),
            if (listening) ...[
              for (final endpoint in endpoints)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: SelectableText(endpoint),
                  trailing: IconButton(
                    icon: const Icon(Icons.copy_outlined),
                    tooltip: t('复制地址', 'Copy address'),
                    onPressed: () =>
                        Clipboard.setData(ClipboardData(text: endpoint)),
                  ),
                ),
              if (certificate.isNotEmpty)
                TextButton.icon(
                  onPressed: _changing
                      ? null
                      : () => _exportCertificate(certificate),
                  icon: const Icon(Icons.download_outlined),
                  label: Text(
                    t('导出本机 HTTPS 证书', 'Export this host’s HTTPS certificate'),
                  ),
                ),
            ],
            for (final request in pending) ...[
              const Divider(),
              Text(t('待确认的浏览器', 'Browser awaiting approval')),
              SelectableText('${request['name']} · ${request['address']}'),
              Text(
                t(
                  '请核对浏览器上的代码 ${request['code']}。',
                  'Match the code shown in the browser ${request['code']}.',
                ),
              ),
              Wrap(
                spacing: 8,
                children: [
                  FilledButton(
                    onPressed: _changing
                        ? null
                        : () => _decide('allow', request['id'] as String),
                    child: Text(t('允许并加入白名单', 'Approve and trust')),
                  ),
                  OutlinedButton(
                    onPressed: _changing
                        ? null
                        : () => _decide('allow-once', request['id'] as String),
                    child: Text(t('仅允许本次', 'Allow once')),
                  ),
                  TextButton(
                    onPressed: _changing
                        ? null
                        : () => _decide('deny', request['id'] as String),
                    child: Text(t('拒绝', 'Decline')),
                  ),
                ],
              ),
            ],
            const Divider(),
            Text(t('浏览器白名单', 'Trusted browsers')),
            if (trusted.isEmpty)
              Text(t('还没有已信任的浏览器。', 'No browsers have been approved yet.')),
            for (final browser in trusted)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(browser['name'] as String),
                subtitle: Text(
                  '${browser['address']} · ${(browser['id'] as String).characters.take(8)}',
                ),
                trailing: TextButton(
                  onPressed: _changing
                      ? null
                      : () => _decide('revoke', browser['id'] as String),
                  child: Text(t('撤销', 'Revoke')),
                ),
              ),
            const Divider(),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: Text(t('最近的网页接入记录', 'Recent browser activity')),
              children: [
                if (history.isEmpty)
                  Text(t('暂无接入记录。', 'No browser activity yet.')),
                for (final event in history)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      "${event['name']} · ${_accessResult(event['result'])}",
                    ),
                    subtitle: Text(
                      "${event['address']} · ${_accessTime(event['time'])}",
                    ),
                  ),
              ],
            ),
            if (_notice.isNotEmpty) Text(_notice),
            if (_error.isNotEmpty)
              SelectableText(
                _error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t('关闭', 'Close')),
        ),
      ],
    );
  }
}
