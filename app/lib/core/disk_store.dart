import 'dart:io';

import 'mock_core.dart';

/// Файлы проекта на диске (для мока ядра; FFI-ядро пишет файлы само).
class DiskStore implements FileStore {
  @override
  Future<void> write(String path, List<int> bytes) async {
    final f = File(path);
    await f.parent.create(recursive: true);
    final tmp = File('$path.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(path);
  }

  @override
  Future<List<int>> read(String path) => File(path).readAsBytes();

  @override
  Future<List<String>> list(String dir) async {
    final d = Directory(dir);
    if (!await d.exists()) return [];
    return [
      await for (final e in d.list())
        if (e is File && e.path.endsWith('.bsk')) e.path
    ];
  }

  @override
  Future<void> delete(String path) async {
    final f = File(path);
    if (await f.exists()) await f.delete();
  }
}
