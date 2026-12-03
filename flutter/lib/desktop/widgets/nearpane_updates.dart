import 'dart:ffi';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/subnet_ui.dart';
import 'package:flutter_hbb/models/nearpane_release.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

const _checkUpdatesOnStartup = 'nearpane-check-updates-on-startup';
Future<NearPaneRelease?>? _inFlightCheck;
bool _startupCheckStarted = false;
bool _releaseDialogOpen = false;

String? get _updateArchitecture => switch (Abi.current()) {
      Abi.windowsArm64 || Abi.macosArm64 => 'aarch64',
      Abi.windowsX64 || Abi.macosX64 => 'x86_64',
      _ => null,
    };

Future<NearPaneRelease?> _checkForRelease() {
  final macArchitecture = isMacOS ? _updateArchitecture : null;
  if (isMacOS && macArchitecture == null) return Future.value(null);
  return _inFlightCheck ??= (() async {
    final client = http.Client();
    try {
      return await fetchNearPaneRelease(
        client,
        await bind.mainGetVersion(),
        macArchitecture: macArchitecture,
      );
    } finally {
      client.close();
      _inFlightCheck = null;
    }
  })();
}

Future<void> checkNearPaneUpdatesOnStartup(BuildContext context) async {
  if (_startupCheckStarted ||
      bind.mainGetLocalOption(key: _checkUpdatesOnStartup) == 'N') {
    return;
  }
  _startupCheckStarted = true;
  try {
    final release = await _checkForRelease();
    if (context.mounted && release != null) {
      await _showRelease(context, release);
    }
  } catch (error) {
    // An offline LAN session should still start normally.
    debugPrint('NearPane startup update check: $error');
  }
}

Future<void> _showRelease(BuildContext context, NearPaneRelease release) async {
  if (_releaseDialogOpen) return;
  final architecture = _updateArchitecture;
  final installer = architecture == null
      ? null
      : release.installer(
          architecture: architecture,
          windows: isWindows,
          portable: isWindows && !bind.mainIsInstalled(),
        );

  _releaseDialogOpen = true;
  try {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(subnetText(
          dialogContext,
          '邻屏 ${release.tag} 可更新',
          'NearPane ${release.tag} is available',
        )),
        scrollable: true,
        content: SizedBox(
          width: 480,
          child: SelectableText(release.notes.isNotEmpty
              ? release.notes
              : subnetText(dialogContext, '此版本暂无更新说明。', 'No release notes.')),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(subnetText(dialogContext, '稍后', 'Later')),
          ),
          if (installer != null)
            TextButton(
              onPressed: () => _openReleaseLink(dialogContext, release.page),
              child: Text(subnetText(dialogContext, '发布页面', 'Release page')),
            ),
          FilledButton(
            onPressed: () => _openReleaseLink(dialogContext, installer ?? release.page),
            child: Text(installer == null
                ? subnetText(dialogContext, '打开发布页面', 'Open release page')
                : subnetText(dialogContext, '下载新版本', 'Download update')),
          ),
        ],
      ),
    );
  } finally {
    _releaseDialogOpen = false;
  }
}

Future<void> _openReleaseLink(BuildContext context, Uri url) async {
  try {
    if (await launchUrl(url, mode: LaunchMode.externalApplication)) return;
  } catch (error) {
    debugPrint('Could not open the NearPane release: $error');
  }
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(subnetText(dialogContext, '请在浏览器中打开', 'Open in a browser')),
      content: SelectableText(url.toString()),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}

class NearPaneUpdateSection extends StatefulWidget {
  const NearPaneUpdateSection({super.key});

  @override
  State<NearPaneUpdateSection> createState() => _NearPaneUpdateSectionState();
}

class _NearPaneUpdateSectionState extends State<NearPaneUpdateSection> {
  late bool _checkOnStartup =
      bind.mainGetLocalOption(key: _checkUpdatesOnStartup) != 'N';
  bool _checking = false;
  bool _savingPreference = false;
  String? _status;

  Future<void> _savePreference(bool value) async {
    setState(() => _savingPreference = true);
    try {
      await bind.mainSetLocalOption(
        key: _checkUpdatesOnStartup,
        value: value ? 'Y' : 'N',
      );
      if (mounted) setState(() => _checkOnStartup = value);
    } catch (error) {
      debugPrint('Could not save NearPane update preference: $error');
      if (mounted) {
        setState(() => _status = subnetText(
              context, '无法保存更新检查设置。', 'Could not save update preference.'));
      }
    } finally {
      if (mounted) setState(() => _savingPreference = false);
    }
  }

  Future<void> _manualCheck() async {
    if (_checking) return;
    setState(() {
      _checking = true;
      _status = null;
    });
    try {
      final release = await _checkForRelease();
      if (!mounted) return;
      if (release == null) {
        setState(() => _status = subnetText(context, '暂无可用更新。', 'No update available.'));
        return;
      }
      setState(() => _status = subnetText(
            context, '可更新到 ${release.tag}。', '${release.tag} is available.'));
      await _showRelease(context, release);
    } catch (error) {
      debugPrint('NearPane manual update check: $error');
      if (mounted) {
        setState(() => _status = subnetText(
              context,
              '暂时无法获取更新，请检查 GitHub 连接后重试。',
              'Could not check for updates. Check your access to GitHub and try again.',
            ));
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Divider(height: 28),
          Text(subnetText(context, '软件更新', 'Software updates'),
              style: const TextStyle(fontWeight: FontWeight.w600)),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(subnetText(context, '启动时检查更新', 'Check on startup')),
            value: _checkOnStartup,
            onChanged: _savingPreference ? null : _savePreference,
          ),
          Wrap(
            spacing: 8,
            children: [
              FilledButton.tonal(
                onPressed: _checking ? null : _manualCheck,
                child: Text(_checking
                    ? subnetText(context, '正在检查…', 'Checking…')
                    : subnetText(context, '检查更新', 'Check for updates')),
              ),
              TextButton(
                onPressed: () => _openReleaseLink(
                  context,
                  Uri.https('github.com', '/$nearPaneRepository/releases'),
                ),
                child: Text(subnetText(context, '历史版本', 'Release history')),
              ),
            ],
          ),
          if (_status != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_status!),
            ),
        ],
      );
}
