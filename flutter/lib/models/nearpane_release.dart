import 'dart:convert';

import 'package:http/http.dart' as http;

const nearPaneRepository = 'OscarVicWon/NearPane';
final nearPaneSourcePage = Uri.https('github.com', '/$nearPaneRepository');

final _stableVersion = RegExp(r'^v?(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})$');
final _macSigningAsset = RegExp(r'^nearpane-macos-team-[A-Z0-9]{10}\.txt$');

List<int>? _versionParts(String value) {
  final match = _stableVersion.firstMatch(value);
  if (match == null || match.end != value.length) return null;
  return [for (var i = 1; i <= 3; i++) int.parse(match[i]!)];
}

bool isNewerNearPaneVersion(String available, String installed) {
  final next = _versionParts(available);
  final current = _versionParts(installed);
  if (next == null || current == null) return false;
  for (var i = 0; i < current.length; i++) {
    if (next[i] != current[i]) return next[i] > current[i];
  }
  return false;
}

class NearPaneRelease {
  const NearPaneRelease({
    required this.tag,
    required this.notes,
    required this.assetNames,
  });

  final String tag;
  final String notes;
  final Set<String> assetNames;

  Uri get page => Uri.https('github.com', '/$nearPaneRepository/releases/tag/$tag');

  Uri? installer({
    required String architecture,
    required bool windows,
    bool portable = false,
  }) {
    final version = tag.substring(1);
    final suffix = windows ? (portable ? '-portable.zip' : '.msi') : '.dmg';
    final name = 'nearpane-$version-$architecture$suffix';
    if (!assetNames.contains(name)) return null;
    return Uri.https(
      'github.com',
      '/$nearPaneRepository/releases/download/$tag/$name',
    );
  }
}

/// Queries public release metadata only. Installers are opened by the user in
/// their browser, which keeps the OS installer and trust prompts in charge.
Future<NearPaneRelease?> fetchNearPaneRelease(
  http.Client client,
  String installedVersion, {
  String? macArchitecture,
}) async {
  const releasesPath = '/repos/$nearPaneRepository/releases';
  Future<http.Response> fetch(Uri url) async {
    final response = await client.get(url, headers: {
      'Accept': 'application/vnd.github+json',
      'User-Agent': 'NearPane/$installedVersion',
      'X-GitHub-Api-Version': '2022-11-28',
    }).timeout(const Duration(seconds: 8));
    if (response.statusCode != 200 && response.statusCode != 404) {
      throw http.ClientException('GitHub returned HTTP ${response.statusCode}');
    }
    return response;
  }

  if (macArchitecture == null) {
    final response = await fetch(
      Uri.https('api.github.com', '$releasesPath/latest'),
    );
    if (response.statusCode == 404) return null;
    final release = _parseRelease(jsonDecode(utf8.decode(response.bodyBytes)));
    return release != null &&
            isNewerNearPaneVersion(release.tag, installedVersion)
        ? release
        : null;
  }

  for (var page = 1; ; page++) {
    final response = await fetch(Uri.https('api.github.com', releasesPath, {
      'per_page': '100',
      'page': '$page',
    }));
    if (response.statusCode == 404) return null;
    final data = jsonDecode(utf8.decode(response.bodyBytes));
    if (data is! List) throw const FormatException('Invalid GitHub release list');

    NearPaneRelease? candidate;
    for (final item in data) {
      final release = _parseRelease(item);
      if (release == null ||
          !isNewerNearPaneVersion(
            release.tag,
            candidate?.tag ?? installedVersion,
          ) ||
          !release.assetNames.any(_macSigningAsset.hasMatch) ||
          release.installer(architecture: macArchitecture, windows: false) ==
              null) {
        continue;
      }
      candidate = release;
    }
    if (candidate != null) return candidate;
    if (response.headers['link']?.contains('rel="next"') != true) return null;
  }
}

NearPaneRelease? _parseRelease(Object? data) {
  if (data is! Map<String, dynamic> || data['tag_name'] is! String) {
    throw const FormatException('Invalid GitHub release metadata');
  }
  final tag = data['tag_name'] as String;
  if (data['draft'] == true ||
      data['prerelease'] == true ||
      !tag.startsWith('v') ||
      _versionParts(tag) == null) {
    return null;
  }

  final assets = data['assets'];
  final names = <String>{};
  if (assets is List) {
    for (final asset in assets) {
      if (asset is Map &&
          asset['name'] is String &&
          asset['state'] == 'uploaded' &&
          asset['size'] is int &&
          (asset['size'] as int) > 0) {
        names.add(asset['name'] as String);
      }
    }
  }
  return NearPaneRelease(
    tag: tag,
    notes: data['body'] is String ? (data['body'] as String).trim() : '',
    assetNames: names,
  );
}
