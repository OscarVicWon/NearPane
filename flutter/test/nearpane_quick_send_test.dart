import 'dart:io';

import 'package:flutter_hbb/desktop/nearpane_quick_send.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test(
    'keeps accessible files and skips directories, links and name collisions',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'nearpane-quick-send-',
      );
      addTearDown(() async => root.delete(recursive: true));
      final subdir = await Directory(p.join(root.path, 'another')).create();
      final one = await File(
        p.join(root.path, 'file.txt'),
      ).writeAsString('data');
      final duplicate = await File(
        p.join(subdir.path, 'FILE.txt'),
      ).writeAsString('other');
      final two = await File(
        p.join(root.path, 'test.zip'),
      ).writeAsBytes([1, 2]);
      final paths = [
        root.path,
        'relative.txt',
        p.join(root.path, 'missing'),
        one.path,
        duplicate.path,
      ];
      if (!Platform.isWindows) {
        final alias = await Link(p.join(root.path, 'alias')).create(one.path);
        paths.add(alias.path);
      }
      paths.add(two.path);
      expect(await collectQuickSendFiles(paths), [
        (path: one.path, name: 'file.txt', size: 4),
        (path: two.path, name: 'test.zip', size: 2),
      ]);
    },
  );
}
