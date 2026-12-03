import 'dart:io';

import 'package:path/path.dart' as p;

/// Take a snapshot of the ordinary files explicitly dropped by the user.
Future<List<({String path, String name, int size})>> collectQuickSendFiles(
  Iterable<String> paths,
) async {
  final names = <String>{};
  final files = <({String path, String name, int size})>[];
  for (final source in paths) {
    if (!p.isAbsolute(source)) continue;
    try {
      if (await FileSystemEntity.type(source, followLinks: false) !=
          FileSystemEntityType.file) {
        continue;
      }
      final stat = await FileStat.stat(source);
      if (stat.type != FileSystemEntityType.file) continue;
      final name = p.basename(source);
      if (!names.add(name.toLowerCase())) continue;
      files.add((path: source, name: name, size: stat.size));
    } on FileSystemException {
      // A file may have been moved or permission revoked after being dropped.
    }
  }
  return files;
}
