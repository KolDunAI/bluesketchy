import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../projects/project_library.dart';
import '../state/app_settings.dart';
import 'bsk_signature.dart';
import 'cloud_store.dart';
import 'google_auth.dart';
import 'google_drive.dart';
import 'webdav.dart';

enum CloudStatus { off, syncing, ok, error }

/// На другом устройстве есть новая версия проекта, открытого здесь.
/// [conflict] — здесь его тоже правили.
class CloudOutdated {
  const CloudOutdated(this.name, this.etag, {required this.conflict});
  final String name;
  final String etag;
  final bool conflict;
}

/// Синхронизация папки проектов с облаком (Google Drive или WebDAV).
///
/// Для каждого проекта помним, каким он был при прошлой сверке: etag в
/// облаке, время файла и подпись содержания. По ним видно, кто менялся.
/// Правки не теряются: если проект правили на двух устройствах, в нём
/// остаётся версия из облака, а здешняя становится отдельным проектом.
/// Удалённый на одном устройстве проект удаляется и на остальных, если его
/// там с тех пор не правили; здесь он ещё 30 дней лежит в папке .trash.
class CloudSync extends ChangeNotifier {
  CloudSync({required this.settings, required this.library, CloudStore? Function(Object json)? store, String? device})
      : _makeStore = store ?? _defaultStore,
        _device = device ?? (Platform.isAndroid || Platform.isIOS ? 'с телефона или планшета' : 'с ${Platform.localHostname}');

  /// Синхронизация приложения (её создаёт корень); null — в тестах.
  static CloudSync? instance;

  final AppSettings settings;
  final ProjectLibrary library;
  final CloudStore? Function(Object json) _makeStore;
  final String _device;

  CloudStatus status = CloudStatus.off;
  String? error;
  DateTime? lastSync;

  /// Открытый проект устарел (см. [CloudOutdated]).
  CloudOutdated? outdated;

  /// Сообщения для пользователя: проекты, разделённые из-за двойной правки.
  final _notices = <String>[];
  List<String> takeNotices() {
    final n = List.of(_notices);
    _notices.clear();
    return n;
  }

  // ---- подключение --------------------------------------------------------

  Map<String, Object?>? get _json => (settings.json('cloud') as Map?)?.cast<String, Object?>();
  bool get google => _json?['kind'] == 'google';
  String? get googleEmail => google ? _json!['email'] as String? : null;
  CloudConfig? get config => google ? null : CloudConfig.fromJson(_json);
  bool get connected => google || config != null;

  static final _androidAuth = AndroidGoogleAuth();

  static CloudStore? _defaultStore(Object json) {
    final j = json as Map;
    if (j['kind'] != 'google') {
      final c = CloudConfig.fromJson(j);
      return c == null ? null : WebDavClient(c);
    }
    if (Platform.isAndroid) return GoogleDriveStore(_androidAuth);
    final client = GoogleClient.fromJson(j['client']);
    final refresh = j['refresh'];
    if (client == null || refresh is! String) return null;
    return GoogleDriveStore(DesktopGoogleAuth(client: client, refreshToken: refresh));
  }

  /// Войти в Google и подключить Drive. [client] нужен только на ПК.
  /// Возвращает ошибку или null.
  Future<String?> connectGoogle({GoogleClient? client, Future<void>? cancel}) async {
    try {
      final json = <String, Object?>{'kind': 'google'};
      if (Platform.isAndroid) {
        await _androidAuth.signIn();
      } else {
        json['client'] = client!.toJson();
        json['refresh'] = await DesktopGoogleAuth.signIn(client, cancel: cancel);
      }
      final s = _makeStore(json);
      if (s is GoogleDriveStore) {
        try {
          json['email'] = await s.email();
        } finally {
          s.close();
        }
      }
      return await connectJson(json);
    } on CloudException catch (e) {
      return e.message;
    }
  }

  /// Подключить WebDAV: проверить вход и папку, сохранить, сверить.
  Future<String?> connect(CloudConfig c) => connectJson(c.toJson());

  Future<String?> connectJson(Map<String, Object?> json) async {
    final s = _makeStore(json);
    if (s == null) return 'Не хватает данных для входа';
    try {
      await s.ensureFolder();
      await s.list();
    } on CloudException catch (e) {
      return e.message;
    } finally {
      s.close();
    }
    _epoch++;
    settings.setJson('cloud', json);
    settings.setJson('cloudState', null);
    await syncNow();
    return error;
  }

  void disconnect() {
    _epoch++;
    settings.setJson('cloud', null);
    settings.setJson('cloudState', null);
    status = CloudStatus.off;
    error = null;
    outdated = null;
    notifyListeners();
  }

  /// Растёт при смене облака: начатая сверка со старым ничего не запишет.
  int _epoch = 0;

  // ---- открытые проекты ---------------------------------------------------

  final _held = <String, int>{};

  /// Проект открывают: его файл не трогаем, пока не вызван [release].
  /// Вызывать до чтения файла.
  void hold(String path) => _held.update(_name(path), (n) => n + 1, ifAbsent: () => 1);

  /// Проект закрыт, и его последнее сохранение дописано.
  void release(String path) {
    final name = _name(path);
    final n = (_held[name] ?? 0) - 1;
    n > 0 ? _held[name] = n : _held.remove(name);
    if (n <= 0 && outdated?.name == name) outdated = null;
  }

  static String _name(String path) => path.split(RegExp(r'[\\/]')).last;

  // ---- сверка -------------------------------------------------------------

  Future<void> _queue = Future<void>.value();
  Future<void>? _waiting;

  /// Полная сверка папки проектов с облаком. [silent] — фоновая: значок
  /// не мигает, если передавать нечего.
  Future<void> syncNow({bool silent = false}) {
    if (!connected) return Future.value();
    // сверка, которая ещё не началась, увидит и нынешние изменения
    final w = _waiting;
    if (w != null) return w;
    final next = _queue.then((_) {
      _waiting = null;
      return _run(null, silent);
    });
    return _queue = _waiting = next;
  }

  /// После сохранения проекта: сверить только его файл.
  Future<void> pushFile(String path) {
    if (!connected) return Future.value();
    return _queue = _queue.then((_) => _run(_name(path), false));
  }

  Future<void> _run(String? only, bool silent) async {
    final json = _json;
    final store = json == null ? null : _makeStore(json);
    if (store == null) return;
    if (!silent) _setStatus(CloudStatus.syncing);
    final pass = _Pass(store, _epoch, Map.of((settings.json('cloudState') as Map?)?.cast<String, Object?>() ?? {}));
    String? failure;
    try {
      // папку в облаке удалили целиком: это не просьба стереть все проекты
      if (await store.ensureFolder()) {
        pass.state.clear();
        settings.setJson('cloudState', null); // сразу: сверка может оборваться
      }
      final remote = <String, List<RemoteFile>>{};
      for (final r in await store.list()) {
        if (_safe(r.name)) (remote[r.name] ??= []).add(r);
      }
      await Directory(library.dir).create(recursive: true);
      final local = only != null ? {only} : await _localNames();
      final names = only != null ? {only} : {...remote.keys, ...local, ...pass.state.keys};
      for (final name in names) {
        if (pass.epoch != _epoch) break;
        try {
          final same = remote[name] ?? const [];
          if (same.length > 1) await _splitTwins(pass, same);
          await _one(pass, name, same.firstOrNull);
        } on FileSystemException catch (e) {
          // один занятый файл не мешает остальным
          failure = 'Файл $name: ${e.message}';
        }
      }
      // отделённые копии — тоже в облако
      for (final name in pass.created) {
        await _one(pass, name, null);
      }
      if (only == null) await _emptyTrash();
    } on CloudException catch (e) {
      failure = e.message;
    } on FileSystemException catch (e) {
      failure = 'Файл: ${e.message}';
    } finally {
      store.close();
    }
    if (pass.epoch != _epoch) return;
    // записываем и после обрыва: сделанное не повторяется
    if (pass.touched) settings.setJson('cloudState', pass.state);
    error = failure;
    if (failure == null) lastSync = DateTime.now();
    _setStatus(failure == null ? CloudStatus.ok : CloudStatus.error);
    if (pass.changedLocal) await library.refresh();
  }

  void _setStatus(CloudStatus s) {
    status = s;
    notifyListeners();
  }

  /// Имя из облака становится именем файла здесь: без путей наружу.
  static bool _safe(String name) => !name.startsWith('.') && !name.contains(RegExp(r'[\\/:*?"<>|\x00-\x1f]'));

  Future<Set<String>> _localNames() async => {
        await for (final e in Directory(library.dir).list())
          if (e is File && e.path.endsWith('.bsk')) _name(e.path),
      };

  File _file(String name) => File('${library.dir}/$name');

  static Future<int?> _mtime(File f) async =>
      await f.exists() ? (await f.lastModified()).millisecondsSinceEpoch : null;

  /// Один проект: [r] — его файл в облаке, null — там его нет.
  Future<void> _one(_Pass p, String name, RemoteFile? r) async {
    final f = _file(name);
    final open = _held.containsKey(name);
    final lm = await _mtime(f);
    final was = (p.state[name] as Map?)?.cast<String, Object?>();
    final localTouched = lm != null && was?['mtime'] != lm;
    final remoteTouched = r != null && was?['etag'] != r.etag;

    if (lm == null) {
      if (open) return; // новый проект, ещё не сохранён
      if (r == null) {
        p.forget(name);
      } else if (was != null && !remoteTouched) {
        await p.store.delete(r); // удалён здесь
        p.forget(name);
      } else {
        await _pull(p, name, r, await _download(p, r), lm);
      }
      return;
    }

    if (r == null) {
      // удалён на другом устройстве; правки здесь важнее удаления
      if (was != null && (!localTouched || await _sigOf(f) == was['sig'])) {
        if (open) return;
        await _toTrash(f);
        p.forget(name);
        p.changedLocal = true;
      } else {
        await _push(p, name, f, null);
      }
      return;
    }

    if (!remoteTouched) {
      if (localTouched) await _push(p, name, f, r);
      return;
    }
    if (!localTouched && !open) {
      await _pull(p, name, r, await _download(p, r), lm);
      return;
    }

    // Файлы разошлись. Часто это просто открыли и закрыли без правок:
    // сравниваем само содержание.
    if (open && outdated?.name == name && outdated?.etag == r.etag) return; // уже сказали
    final bytes = await _download(p, r);
    final there = bskSignature(bytes), here = await _sigOf(f), base = was?['sig'];
    if (there == here) {
      p.put(name, r.etag, lm, here);
    } else if (there == base) {
      await _push(p, name, f, r);
    } else if (open) {
      outdated = CloudOutdated(name, r.etag, conflict: here != base);
    } else if (here == base) {
      await _pull(p, name, r, bytes, lm);
    } else {
      final copy = await _split(name);
      if (!await _pull(p, name, r, bytes, lm)) {
        await File(copy.$1).delete(); // проект как раз открыли: позже
      } else {
        p.created.add(_name(copy.$1));
        _notices.add('Проект «${copy.$2}» правили на двух устройствах. Здешняя версия сохранена отдельно, с пометкой в названии.');
      }
    }
  }

  static Future<String> _sigOf(File f) async => bskSignature(await f.readAsBytes());

  Future<Uint8List> _download(_Pass p, RemoteFile r) {
    if (status != CloudStatus.syncing) _setStatus(CloudStatus.syncing);
    return p.store.download(r);
  }

  /// Записать версию из облака. false — пока качали, файл здесь изменился
  /// или его открыли: разберёмся при следующей сверке.
  Future<bool> _pull(_Pass p, String name, RemoteFile r, Uint8List bytes, int? seen) async {
    final f = _file(name);
    final tmp = File('${f.path}.download');
    await tmp.writeAsBytes(bytes, flush: true);
    if (_held.containsKey(name) || await _mtime(f) != seen) {
      await tmp.delete();
      return false;
    }
    await tmp.rename(f.path);
    p.put(name, r.etag, (await _mtime(f))!, bskSignature(bytes));
    p.changedLocal = true;
    return true;
  }

  Future<void> _push(_Pass p, String name, File f, RemoteFile? replace) async {
    if (status != CloudStatus.syncing) _setStatus(CloudStatus.syncing);
    final m = (await _mtime(f))!;
    final bytes = await f.readAsBytes();
    // список мог устареть, пока загружались другие проекты
    final now = (await p.store.list()).where((x) => x.name == name).toList();
    final fresh = replace == null
        ? now.firstOrNull
        : now.where((x) => x.id == replace.id).firstOrNull;
    if (fresh?.etag != replace?.etag) return; // изменился: при следующей сверке
    final r = await p.store.upload(name, bytes, replace: replace);
    p.put(name, r.etag, m, bskSignature(bytes));
  }

  /// Здешнюю версию — в отдельный проект. Возвращает путь и имя проекта.
  Future<(String, String)> _split(String name) async {
    final now = DateTime.now();
    String two(int n) => '$n'.padLeft(2, '0');
    final mark = 'правки $_device, ${two(now.day)}.${two(now.month)} ${two(now.hour)}:${two(now.minute)}';
    final to = library.newPath();
    final title = await library.copyFile(_file(name).path, to, (n) => '$n ($mark)');
    return (to, title);
  }

  /// В Google Drive имена могут повторяться (два устройства загрузили один
  /// проект сразу). Свежий файл остаётся, другие содержания — отдельно.
  /// [same] сокращается до одного файла.
  Future<void> _splitTwins(_Pass p, List<RemoteFile> same) async {
    same.sort((a, b) => b.modified.compareTo(a.modified));
    while (same.length > 1) {
      final extra = same.last;
      if (same.take(same.length - 1).every((x) => x.etag != extra.etag)) {
        final to = library.newPath();
        await File(to).writeAsBytes(await _download(p, extra), flush: true);
        p.created.add(_name(to));
        p.changedLocal = true;
      }
      await p.store.delete(extra);
      same.removeLast();
    }
  }

  Directory get _trash => Directory('${library.dir}/.trash');

  Future<void> _toTrash(File f) async {
    await _trash.create(recursive: true);
    await f.rename('${_trash.path}/${DateTime.now().millisecondsSinceEpoch}-${_name(f.path)}');
  }

  Future<void> _emptyTrash() async {
    if (!await _trash.exists()) return;
    final old = DateTime.now().subtract(const Duration(days: 30)).millisecondsSinceEpoch;
    await for (final e in _trash.list()) {
      final at = int.tryParse(_name(e.path).split('-').first);
      if (e is File && at != null && at < old) await e.delete();
    }
  }
}

/// Одна сверка: облако, состояние и что она успела сделать.
class _Pass {
  _Pass(this.store, this.epoch, this.state);
  final CloudStore store;
  final int epoch;
  final Map<String, Object?> state;
  final created = <String>[];
  bool touched = false;
  bool changedLocal = false;

  void put(String name, String etag, int mtime, String sig) {
    state[name] = {'etag': etag, 'mtime': mtime, 'sig': sig};
    touched = true;
  }

  void forget(String name) => touched = state.remove(name) != null || touched;
}
