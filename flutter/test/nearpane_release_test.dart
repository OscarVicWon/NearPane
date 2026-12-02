import 'dart:convert';

import 'package:flutter_hbb/models/nearpane_release.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('compares stable versions numerically and rejects pre-releases', () {
    expect(isNewerNearPaneVersion('v2.10.0', '2.9.9'), isTrue);
    expect(isNewerNearPaneVersion('v2.1.0', '2.1.0'), isFalse);
    expect(isNewerNearPaneVersion('v2.0.9', '2.1.0'), isFalse);
    expect(isNewerNearPaneVersion('v2.2.0-rc.1', '2.1.0'), isFalse);
  });

  test('reads UTF-8 notes and constructs trusted platform links', () async {
    final client = MockClient((request) async {
      expect(request.url.host, 'api.github.com');
      expect(request.url.path, '/repos/OscarVicWon/NearPane/releases/latest');
      return http.Response.bytes(
        utf8.encode(jsonEncode({
          'tag_name': 'v2.2.0',
          'draft': false,
          'prerelease': false,
          'body': '改善中文显示',
          'html_url': 'https://example.org/not-the-update-source',
          'assets': [
            {
              'name': 'nearpane-2.2.0-x86_64.msi',
              'state': 'uploaded',
              'size': 100,
              'browser_download_url': 'https://example.org/installer',
            },
            {
              'name': 'nearpane-2.2.0-x86_64-portable.zip',
              'state': 'uploaded',
              'size': 120,
            },
            {
              'name': 'nearpane-2.2.0-aarch64.dmg',
              'state': 'uploaded',
              'size': 140,
            },
            {
              'name': 'nearpane-2.2.0-x86_64.dmg',
              'state': 'new',
              'size': 0,
            },
          ],
        })),
        200,
      );
    });
    addTearDown(client.close);
    final release = (await fetchNearPaneRelease(client, '2.1.0'))!;
    expect(release.notes, '改善中文显示');
    expect(release.page.toString(),
        'https://github.com/OscarVicWon/NearPane/releases/tag/v2.2.0');
    expect(
      release.installer(architecture: 'x86_64', windows: true).toString(),
      'https://github.com/OscarVicWon/NearPane/releases/download/v2.2.0/nearpane-2.2.0-x86_64.msi',
    );
    expect(
      release
          .installer(architecture: 'x86_64', windows: true, portable: true)
          ?.pathSegments
          .last,
      'nearpane-2.2.0-x86_64-portable.zip',
    );
    expect(release.installer(architecture: 'x86_64', windows: false), isNull);
    expect(
      release.installer(architecture: 'aarch64', windows: false)?.pathSegments.last,
      'nearpane-2.2.0-aarch64.dmg',
    );
  });

  test('empty and draft release channels produce no update', () async {
    final empty = MockClient((_) async => http.Response('', 404));
    final draft = MockClient((_) async => http.Response(
          '{"tag_name":"v2.2.0","draft":true}',
          200,
        ));
    addTearDown(empty.close);
    addTearDown(draft.close);
    expect(await fetchNearPaneRelease(empty, '2.1.0'), isNull);
    expect(await fetchNearPaneRelease(draft, '2.1.0'), isNull);
  });

  test('network and API errors remain distinguishable from no update', () async {
    final client = MockClient((_) async => http.Response('', 429));
    addTearDown(client.close);
    await expectLater(fetchNearPaneRelease(client, '2.1.0'),
        throwsA(isA<http.ClientException>()));
  });
}
