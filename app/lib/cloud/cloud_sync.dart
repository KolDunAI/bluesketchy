import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../projects/project_library.dart';
import '../state/app_settings.dart';
import 'webdav.dart';

enum CloudStatus { off, syncing, ok, error }

/// Синхронизация папки проектов с облаком (WebDAV). При запуске и при
/// возвращении в приложение — полная сверка; после сохранения проекта —
/// загрузка его файла. Кто менялся с прошлой сверки, тот и прав; если
/// менялись оба — новее по времени. Удалённый на одном устройстве проект
/// удаляется в облаке и на остальных (если его там с тех пор не меняли).
class CloudSync extends ChangeNotifier {
  CloudSync({required this.settings, required this.library, WebDavClient Function(CloudConfig)? client})
      : _makeClient = client ?? WebDavClient.new;

  /// Синхронизация приложения (её создаёт корень); null — в тестах.
  static CloudSync? instance;

  final AppSettings settings;
  final ProjectLibrary library;
  final WebDavClient Function(CloudConfig) _makeClient;

  CloudStatus status = CloudStatus.off;
  String? error;
  DateTime? lastSync;
  bool _busy = false;

  /// Проект, открытый в редакторе: его файл не перезаписываем.
  String? openPath;

  CloudConfig? get config => CloudConfig.fromJson(settings.json('cloud'));
  bool get connected => config != null;

  /// Что было при прошлой сверке: имя → etag в облаке и время файла здесь.
  Map<String, Object?> get _state => (settings.json('cloudState') as Map?)?.cast<String, Object?>() ?? {};

  /// Подключить: проверить вход и папку, сохранить, сверить.
  Future<String?> connect(CloudConfig c) async {
    final cl = _makeClient(c);
    try {
      await cl.ensureFolder();
      await cl.list();
    } on CloudException catch (e) {
      return e.message;
    } finally {
      cl.close();
    }
    settings.setJson('cloud', c.toJson());
    settings.setJson('cloudState', null);
    await syncNow();
    return error;
  }

  void disconnect() {
    settings.setJson('cloud', null);
    settings.setJson('cloudState', null);
    status = CloudStatus.off;
    error = null;
    notifyListeners();
  }

  String _name(String path) => path.split(RegExp(r'[\\/]')).last;

  /// Полная сверка папки проектов с облаком.
  Future<void> syncNow() async {
    final c = config;
    if (c == null || _busy) return;
    _busy = true;
    status = CloudStatus.syncing;
    error = null;
    notifyListeners();
    final cl = _makeClient(c);
    var changed = false;
    try {
      await cl.ensureFolder();
      final remote = {for (final r in await cl.list()) r.name: r};
      final dir = Directory(library.dir);
      await dir.create(recursive: true);
      final local = <String, File>{
        await for (final e in dir.list())
          if (e is File && e.path.endsWith('.bsk')) _name(e.path): e,
      };
      final st = Map<String, Object?>.of(_state);
      for (final name in {...remote.keys, ...local.keys, ...st.keys}) {
        final r = remote[name];
        final l = local[name];
        final was = (st[name] as Map?)?.cast<String, Object?>();
        if (l != null && '${library.dir}/$name' == openPath) continue;
        final lm = l == null ? null : (await l.lastModified()).millisecondsSinceEpoch;
        final localChanged = l != null && (was == null || was['mtime'] != lm);
        final remoteChanged = r != null && (was == null || was['etag'] != r.etag);

        if (r != null && l == null) {
          if (was != null && !remoteChanged) {
            await cl.delete(name); // удалён здесь
            st.remove(name);
          } else {
            st[name] = await _download(cl, r);
            changed = true;
          }
        } else if (l != null && r == null) {
          if (was != null && !localChanged) {
            await l.delete(); // удалён на другом устройстве
            st.remove(name);
            changed = true;
          } else {
            st[name] = await _upload(cl, name, l);
          }
        } else if (l != null && r != null) {
          final pull = remoteChanged && (!localChanged || r.modified.millisecondsSinceEpoch > (lm ?? 0));
          if (pull) {
            st[name] = await _download(cl, r);
            changed = true;
          } else if (localChanged) {
            st[name] = await _upload(cl, name, l);
          } else {
            st[name] = {'etag': r.etag, 'mtime': lm};
          }
        } else {
          st.remove(name);
        }
      }
      settings.setJson('cloudState', st);
      status = CloudStatus.ok;
      lastSync = DateTime.now();
    } on CloudException catch (e) {
      status = CloudStatus.error;
      error = e.message;
    } on FileSystemException catch (e) {
      status = CloudStatus.error;
      error = 'Файл: ${e.message}';
    } finally {
      cl.close();
      _busy = false;
      notifyListeners();
    }
    if (changed) await library.refresh();
  }

  /// После сохранения проекта: загрузить его файл.
  Future<void> pushFile(String path) async {
    final c = config;
    if (c == null) return;
    final f = File(path);
    if (!await f.exists()) return;
    final cl = _makeClient(c);
    status = CloudStatus.syncing;
    notifyListeners();
    try {
      await cl.ensureFolder();
      final st = Map<String, Object?>.of(_state);
      st[_name(path)] = await _upload(cl, _name(path), f);
      settings.setJson('cloudState', st);
      status = CloudStatus.ok;
      lastSync = DateTime.now();
      error = null;
    } on CloudException catch (e) {
      status = CloudStatus.error;
      error = e.message;
    } finally {
      cl.close();
      notifyListeners();
    }
  }

  Future<Map<String, Object?>> _download(WebDavClient cl, RemoteFile r) async {
    final bytes = await cl.download(r.name);
    final f = File('${library.dir}/${r.name}');
    final tmp = File('${f.path}.download');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(f.path);
    return {'etag': r.etag, 'mtime': (await f.lastModified()).millisecondsSinceEpoch};
  }

  Future<Map<String, Object?>> _upload(WebDavClient cl, String name, File f) async {
    final m = (await f.lastModified()).millisecondsSinceEpoch;
    await cl.upload(name, await f.readAsBytes());
    final r = (await cl.list()).where((x) => x.name == name).firstOrNull;
    return {'etag': r?.etag ?? '', 'mtime': m};
  }
}
