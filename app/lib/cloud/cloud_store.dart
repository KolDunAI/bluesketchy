import 'dart:typed_data';

/// Файл проекта в облаке. [etag] меняется вместе с содержимым.
class RemoteFile {
  const RemoteFile(this.name, this.etag, this.modified, this.size, {this.id = ''});
  final String name;
  final String etag;
  final DateTime modified;
  final int size;

  /// Идентификатор в Google Drive: имена там могут повторяться.
  final String id;
}

class CloudException implements Exception {
  const CloudException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Папка проектов в облаке: Google Drive или WebDAV.
abstract class CloudStore {
  /// Находит папку проектов или создаёт её. true — папки не было.
  Future<bool> ensureFolder();

  /// Файлы .bsk в папке проектов.
  Future<List<RemoteFile>> list();

  Future<Uint8List> download(RemoteFile f);

  /// Загрузить файл: новый или вместо [replace]. Возвращает то, что легло
  /// в облако.
  Future<RemoteFile> upload(String name, List<int> bytes, {RemoteFile? replace});

  Future<void> delete(RemoteFile f);

  void close();
}
