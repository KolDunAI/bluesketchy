import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../core/core_api.dart';
import '../core/mock_core.dart' show FileStore;

class ProjectEntry {
  ProjectEntry(this.path, this.info, this.thumbnail);
  final String path;
  final FileInfo info;
  final Uint8List? thumbnail;
}

/// Один ли это файл. На Windows `/` и `\` в пути равны, а регистр не важен;
/// остальные написания (`.`, `..`, короткие имена, ссылки) сверяет система.
bool sameProjectFile(String a, String b, {bool? windows}) {
  if (a == b) return true;
  if (windows ?? Platform.isWindows) {
    String plain(String s) => s.replaceAll('/', r'\').toLowerCase();
    if (plain(a) == plain(b)) return true;
  }
  try {
    return File(a).existsSync() && File(b).existsSync() && FileSystemEntity.identicalSync(a, b);
  } on FileSystemException {
    return false;
  }
}

/// Библиотека проектов: файлы .bsk во внутренней папке приложения.
/// Список читает bs_file_peek_json без открытия документа.
class ProjectLibrary extends ChangeNotifier {
  ProjectLibrary({required this.core, required this.store, required this.dir});

  final BlueSketchCore core;
  final FileStore store;
  final String dir;

  List<ProjectEntry> entries = const [];
  bool loading = false;

  Future<void> refresh() async {
    loading = true;
    notifyListeners();
    final out = <ProjectEntry>[];
    for (final path in await store.list(dir)) {
      if (!path.endsWith('.bsk')) continue;
      try {
        final info = await core.peek(path);
        final thumb = info.hasThumbnail ? await core.thumbnail(path) : null;
        out.add(ProjectEntry(path, info, thumb));
      } on Object {
        // повреждённый (или недокачанный) файл не валит список
      }
    }
    out.sort((a, b) => b.info.modified.compareTo(a.info.modified));
    entries = out;
    loading = false;
    notifyListeners();
  }

  String newPath() => '$dir/p${DateTime.now().microsecondsSinceEpoch}.bsk';

  /// Имя по умолчанию: «Чертёж 8 дек 2026».
  static String defaultName(DateTime d) {
    const m = ['янв', 'фев', 'мар', 'апр', 'мая', 'июн', 'июл', 'авг', 'сен', 'окт', 'ноя', 'дек'];
    return 'Чертёж ${d.day} ${m[d.month - 1]} ${d.year}';
  }

  Future<void> delete(ProjectEntry e) async {
    await store.delete(e.path);
    await refresh();
  }

  /// Импорт файла проекта .bsk (из «Загрузок», от ИИ через MCP, с другого
  /// устройства): копия в библиотеку под новым именем файла. Если ядро не
  /// может прочитать файл, копия удаляется и летит [CoreException].
  /// Возвращает путь нового проекта.
  Future<String> importBytes(List<int> bytes) async {
    if (bytes.length < 4 || bytes[0] != 0x50 || bytes[1] != 0x4B) {
      throw const FormatException('Это не файл проекта BlueSketch (.bsk)');
    }
    final path = newPath();
    await store.write(path, bytes);
    try {
      await core.peek(path);
    } on Object {
      await store.delete(path);
      rethrow;
    }
    await refresh();
    return path;
  }

  Future<void> rename(ProjectEntry e, String name) async {
    final (doc, _) = await core.open(e.path);
    doc.rename(name);
    await doc.save(e.path);
    doc.close();
    await refresh();
  }

  Future<void> duplicate(ProjectEntry e) async {
    final (doc, _) = await core.open(e.path);
    doc.rename('${e.info.name} (копия)');
    await doc.save(newPath());
    doc.close();
    await refresh();
  }

  /// Копия файла проекта [from] в [to] под именем [rename]. Файл, который
  /// ядро не открыло, копируется как есть. Возвращает прежнее имя проекта.
  Future<String> copyFile(String from, String to, String Function(String name) rename) async {
    try {
      final (doc, _) = await core.open(from);
      try {
        final name = doc.name;
        doc.rename(rename(name));
        await doc.save(to);
        return name;
      } finally {
        doc.close();
      }
    } on CoreException {
      await store.write(to, await store.read(from));
      return from.split(RegExp(r'[\\/]')).last;
    }
  }
}
