import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bluesketch/cloud/bsk_signature.dart';
import 'package:bluesketch/cloud/cloud_dialog.dart';
import 'package:bluesketch/cloud/cloud_store.dart';
import 'package:bluesketch/cloud/cloud_sync.dart';
import 'package:bluesketch/cloud/google_auth.dart';
import 'package:bluesketch/cloud/google_drive.dart';
import 'package:bluesketch/core/disk_store.dart';
import 'package:bluesketch/core/ffi_core.dart';
import 'package:bluesketch/core/mock_core.dart';
import 'package:bluesketch/projects/project_library.dart';
import 'package:bluesketch/state/app_settings.dart';
import 'package:bluesketch/theme/app_theme.dart';
import 'package:bluesketch/theme/palette.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Item {
  _Item(this.id, this.name, this.parent, this.bytes, this.modified);
  final String id, name;
  final String? parent; // null — папка
  Uint8List bytes;
  DateTime modified;
  bool trashed = false;
}

/// Google Drive в памяти: files.list/create/update/get, загрузка частями.
class FakeDrive {
  final items = <String, _Item>{};
  final log = <String>[];
  int _n = 0;
  int failNext = 0; // столько ответов 503 подряд
  String token = 't1';
  late HttpServer server;
  final _uploads = <String, Map<String, Object?>>{};
  String get url => 'http://127.0.0.1:${server.port}';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handle);
  }

  _Item put(String name, String? parent, List<int> bytes) {
    final id = 'id${++_n}';
    // время с шагом в секунду: порядок версий однозначен
    return items[id] = _Item(id, name, parent, Uint8List.fromList(bytes), DateTime.utc(2026).add(Duration(seconds: _n)));
  }

  String? get folder => items.values.where((i) => i.parent == null && !i.trashed).firstOrNull?.id;
  List<_Item> get files => items.values.where((i) => i.parent != null && !i.trashed).toList();
  String text(String name) => utf8.decode(files.singleWhere((f) => f.name == name).bytes);

  Map<String, Object?> _json(_Item i) => {
        'id': i.id,
        'name': i.name,
        if (i.parent != null) 'md5Checksum': '${md5.convert(i.bytes)}',
        'modifiedTime': i.modified.toIso8601String(),
        'size': '${i.bytes.length}',
      };

  Future<void> _handle(HttpRequest rq) async {
    final body = (await rq.fold<BytesBuilder>(BytesBuilder(), (b, d) => b..add(d))).takeBytes();
    final r = rq.response, path = rq.uri.path, q = rq.uri.queryParameters;
    log.add('${rq.method} $path');
    Object? out;
    if (failNext > 0) {
      failNext--;
      r.statusCode = 503;
    } else if (rq.headers.value('authorization') != 'Bearer $token') {
      r.statusCode = 401;
    } else if (rq.method == 'GET' && path == '/drive/v3/files') {
      final query = q['q']!;
      expect(query, contains('trashed=false'));
      final all = query.contains('mimeType=')
          ? items.values.where((i) => i.parent == null && !i.trashed && query.contains("name='${i.name}'"))
          : files.where((i) => query.contains("'${i.parent}' in parents"));
      // страницы по два файла
      final from = int.parse(q['pageToken'] ?? '0');
      out = {
        'files': [for (final i in all.skip(from).take(2)) _json(i)],
        if (all.length > from + 2) 'nextPageToken': '${from + 2}',
      };
    } else if (rq.method == 'POST' && path == '/drive/v3/files') {
      out = {'id': put((jsonDecode(utf8.decode(body)) as Map)['name'] as String, null, const []).id};
    } else if (path.startsWith('/upload/')) {
      final key = 'u${++_n}';
      _uploads[key] = {
        ...(jsonDecode(utf8.decode(body)) as Map).cast<String, Object?>(),
        if (rq.method == 'PATCH') 'id': path.split('/').last,
      };
      r.headers.set('location', '$url/session/$key');
    } else if (path.startsWith('/session/')) {
      final u = _uploads.remove(path.split('/').last)!;
      var i = items[u['id']];
      if (i == null) {
        i = put(u['name'] as String, (u['parents'] as List).single as String, body);
      } else {
        i.bytes = body;
        i.modified = DateTime.utc(2026).add(Duration(seconds: ++_n));
      }
      out = _json(i);
    } else {
      final i = items[path.split('/').last];
      if (i == null || i.trashed) {
        r.statusCode = 404;
      } else if (rq.method == 'PATCH') {
        i.trashed = (jsonDecode(utf8.decode(body)) as Map)['trashed'] == true;
        out = {'id': i.id};
      } else if (q['alt'] == 'media') {
        r.add(i.bytes);
      }
    }
    if (out != null) r.write(jsonEncode(out));
    await r.close();
  }
}

class _Auth implements GoogleAuth {
  _Auth(this.drive);
  final FakeDrive drive;
  String _t = 'old';
  @override
  Future<String> token({bool renew = false}) async => renew ? _t = drive.token : _t;
}

class _Device {
  _Device(FakeDrive drive, String name)
      : dir = Directory.systemTemp.createTempSync('gd_$name').path.replaceAll(r'\', '/') {
    core = MockCore(io: DiskStore());
    library = ProjectLibrary(core: core, store: DiskStore(), dir: dir);
    sync = CloudSync(
      settings: AppSettings.memory(),
      library: library,
      device: name,
      store: (_) => GoogleDriveStore(_Auth(drive), base: drive.url, retryDelay: Duration.zero),
    );
  }
  final String dir;
  late final MockCore core;
  late final ProjectLibrary library;
  late final CloudSync sync;

  Future<void> connect() async => expect(await sync.connectJson({'kind': 'google'}), isNull);

  // время файла — с шагом, чтобы две правки подряд не совпали
  static var _clock = DateTime(2026, 5);
  void write(String name, String text) => File('$dir/$name')
    ..writeAsStringSync(text)
    ..setLastModifiedSync(_clock = _clock.add(const Duration(seconds: 1)));
  String read(String name) => File('$dir/$name').readAsStringSync();
  Map<String, String> get all => {
        for (final f in Directory(dir).listSync().whereType<File>()) f.uri.pathSegments.last: f.readAsStringSync(),
      };
}

void main() {
  late FakeDrive drive;
  setUp(() async {
    HttpOverrides.global = null; // testWidgets подменяет HttpClient заглушкой
    drive = FakeDrive();
    await drive.start();
  });
  tearDown(() => drive.server.close(force: true));

  Future<(_Device, _Device)> pair() async {
    final a = _Device(drive, 'A'), b = _Device(drive, 'B');
    a.write('p1.bsk', 'v1');
    await a.connect();
    await b.connect();
    expect(b.read('p1.bsk'), 'v1');
    return (a, b);
  }

  test('проекты, правки и удаление доходят до другого устройства', () async {
    final (a, b) = await pair();
    for (var i = 2; i < 7; i++) {
      a.write('p$i.bsk', 'x$i'); // больше страницы списка
    }
    await a.sync.syncNow();
    b.write('p1.bsk', 'v2');
    await b.sync.pushFile('${b.dir}/p1.bsk');
    await b.sync.syncNow();
    await a.sync.syncNow();
    expect(b.all.length, 6);
    expect(a.read('p1.bsk'), 'v2');

    // без изменений — только чтение списка
    drive.log.clear();
    await a.sync.syncNow();
    expect(drive.log.where((l) => !l.startsWith('GET /drive/v3/files')), isEmpty);

    File('${a.dir}/p2.bsk').deleteSync();
    await a.sync.syncNow();
    await b.sync.syncNow();
    expect(b.all.keys, isNot(contains('p2.bsk')));
    // удалённое чужой командой лежит в корзине
    expect(Directory('${b.dir}/.trash').listSync().single.path, endsWith('p2.bsk'));
  });

  test('правки на двух устройствах: остаются обе версии на обоих', () async {
    final (a, b) = await pair();
    a.write('p1.bsk', 'от A');
    b.write('p1.bsk', 'от B');
    await a.sync.syncNow();
    // даже отправка после закрытия проекта не затирает чужую правку
    await b.sync.pushFile('${b.dir}/p1.bsk');
    expect(b.sync.takeNotices(), hasLength(1));
    await a.sync.syncNow();
    for (final d in [a, b]) {
      expect(d.read('p1.bsk'), 'от A');
      expect(d.all.values, unorderedEquals(['от A', 'от B']));
    }
  });

  test('копия получает название с пометкой', () async {
    final a = _Device(drive, 'A'), b = _Device(drive, 'B');
    Future<void> save(_Device d, String name) async {
      final doc = d.core.newDocument(name: name);
      await doc.save('${d.dir}/p1.bsk');
      doc.close();
    }

    await save(a, 'Лампа');
    await a.connect();
    await save(b, 'Лампа 2'); // подключение: одинаковые имена файлов, разное содержание
    await b.connect();
    expect(b.library.entries.map((e) => e.info.name), unorderedEquals(['Лампа', startsWith('Лампа 2 (правки B, ')]));
  });

  test('правка важнее удаления', () async {
    final (a, b) = await pair();
    File('${a.dir}/p1.bsk').deleteSync();
    b.write('p1.bsk', 'v2');
    await a.sync.syncNow();
    await b.sync.syncNow();
    await a.sync.syncNow();
    expect(a.read('p1.bsk'), 'v2');
  });

  test('открытый проект не меняется, о новой версии сообщаем', () async {
    final (a, b) = await pair();
    a.sync.hold('${a.dir}/p1.bsk');
    b.write('p1.bsk', 'v2');
    await b.sync.syncNow();
    await a.sync.syncNow();
    expect(a.read('p1.bsk'), 'v1');
    expect(a.sync.outdated!.conflict, isFalse);

    // продолжили править старую версию: после закрытия есть обе
    a.write('p1.bsk', 'v1+A');
    a.sync.release('${a.dir}/p1.bsk');
    await a.sync.pushFile('${a.dir}/p1.bsk');
    expect(a.sync.outdated, isNull);
    expect(a.all.values, unorderedEquals(['v2', 'v1+A']));
    expect(drive.files.map((f) => utf8.decode(f.bytes)), unorderedEquals(['v2', 'v1+A']));
  });

  test('папку на Диске удалили: проекты загружаются снова, а не стираются', () async {
    final (a, b) = await pair();
    drive.items[drive.folder]!.trashed = true;
    for (final f in drive.files) {
      f.trashed = true;
    }
    await a.sync.syncNow();
    await b.sync.syncNow();
    expect(drive.text('p1.bsk'), 'v1');
    expect(a.read('p1.bsk'), 'v1');
    expect(b.read('p1.bsk'), 'v1');
  });

  test('два файла с одним именем на Диске', () async {
    final a = _Device(drive, 'A');
    final folder = drive.put('BlueSketch', null, const []).id;
    drive.put('p1.bsk', folder, utf8.encode('старый'));
    drive.put('p1.bsk', folder, utf8.encode('новый'));
    drive.put('p1.bsk', folder, utf8.encode('новый'));
    await a.connect();
    expect(a.read('p1.bsk'), 'новый');
    expect(a.all.values, unorderedEquals(['старый', 'новый']));
    expect(drive.files, hasLength(2));
  });

  test('имя с путём из облака не пишет мимо папки', () async {
    final a = _Device(drive, 'A');
    final folder = drive.put('BlueSketch', null, const []).id;
    drive.put('../evil.bsk', folder, utf8.encode('x'));
    await a.connect();
    expect(File('${a.dir}/../evil.bsk').existsSync(), isFalse);
  });

  test('сбой сервера повторяется, обрыв не портит состояние', () async {
    final (a, b) = await pair();
    drive.failNext = 2;
    a.write('p1.bsk', 'v2');
    await a.sync.syncNow();
    expect(a.sync.status, CloudStatus.ok);
    drive.failNext = 100;
    await b.sync.syncNow();
    expect(b.sync.status, CloudStatus.error);
    expect(b.read('p1.bsk'), 'v1');
    drive.failNext = 0;
    await b.sync.syncNow();
    expect(b.read('p1.bsk'), 'v2');
  });

  group('вход на ПК', () {
    late HttpServer google;
    final forms = <Map<String, String>>[];
    setUp(() async {
      forms.clear();
      google = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      google.listen((rq) async {
        final f = Uri.splitQueryString(await utf8.decodeStream(rq));
        forms.add(f);
        final bad = f['refresh_token'] == 'revoked';
        rq.response.statusCode = bad ? 400 : 200;
        rq.response.write(jsonEncode(bad
            ? {'error': 'invalid_grant'}
            : {'access_token': 'acc', 'expires_in': 3600, 'scope': driveFileScope, 'refresh_token': 'ref'}));
        await rq.response.close();
      });
    });
    tearDown(() => google.close(force: true));
    Uri endpoint() => Uri.parse('http://127.0.0.1:${google.port}/token');
    const client = GoogleClient('cid', 'sec');

    Future<int> visit(Uri u) async {
      final http = HttpClient();
      final rs = await (await http.getUrl(u)).close();
      await rs.drain<void>();
      http.close();
      return rs.statusCode;
    }

    test('браузер возвращает код, PKCE сходится, чужой ответ не принят', () async {
      late Uri asked;
      final refresh = await DesktopGoogleAuth.signIn(client, tokenEndpoint: endpoint(), open: (u) async {
        asked = u;
        final back = Uri.parse(u.queryParameters['redirect_uri']!);
        expect(await visit(back.replace(queryParameters: {'code': 'evil', 'state': 'other'})), 404);
        unawaited(visit(back.replace(queryParameters: {'code': 'c&1', 'state': u.queryParameters['state']})));
        return true;
      });
      expect(refresh, 'ref');
      expect(asked.queryParameters['scope'], driveFileScope);
      expect(forms.single['code'], 'c&1');
      expect(base64Url.encode(sha256.convert(ascii.encode(forms.single['code_verifier']!)).bytes).replaceAll('=', ''),
          asked.queryParameters['code_challenge']);
    });

    test('отмена и устаревший вход', () async {
      await expectLater(
        DesktopGoogleAuth.signIn(client, cancel: Future.value(), open: (_) async => true),
        throwsA(isA<CloudException>().having((e) => e.message, 'message', contains('отменён'))),
      );
      final old = DesktopGoogleAuth(client: client, refreshToken: 'revoked', tokenEndpoint: endpoint());
      await expectLater(old.token(), throwsA(isA<CloudException>()));
    });
  });

  test('файл клиента Google', () {
    final c = GoogleClient.parseFile('{"installed":{"client_id":"i","client_secret":"s"}}');
    expect((c.id, c.secret), ('i', 's'));
    expect(() => GoogleClient.parseFile('{"web":{"client_id":"i"}}'), throwsA(isA<CloudException>()));
    expect(() => GoogleClient.parseFile('нет'), throwsA(isA<CloudException>()));
  });

  testWidgets('окно «Облако»: Google Drive и WebDAV', (t) async {
    final d = _Device(drive, 'A');
    for (final size in const [Size(360, 640), Size(1280, 800)]) {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(
        key: ValueKey(size),
        theme: buildTheme(GlassPalette.light),
        home: Builder(
          builder: (c) => TextButton(onPressed: () => showCloudDialog(c, d.sync), child: const Text('open')),
        ),
      ));
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      expect(find.text('Выбрать файл клиента…'), findsOneWidget);
      expect(find.text('Адрес WebDAV'), findsNothing);
      await t.tap(find.text('Koofr'));
      await t.pumpAndSettle();
      expect(find.text('Адрес WebDAV'), findsOneWidget);
      expect(t.takeException(), isNull);
    }
  });

  final lib = Platform.environment['BLUESKETCH_LIB'];
  test('подпись настоящего .bsk: пересохранение без правок её не меняет', () async {
    final core = FfiCore.open(lib!);
    await core.init();
    final dir = Directory.systemTemp.createTempSync('sig').path;
    for (final src in ['../models/guitar-zipper-pull.bsk', 'test/fixtures/join_volume.bsk']) {
      // первое сохранение может обновить формат, дальше он постоянен
      Future<Uint8List> resave(String from, String to, {String? rename}) async {
        final (doc, _) = await core.open(from);
        if (rename != null) doc.rename(rename);
        await doc.save(to);
        doc.close();
        return File(to).readAsBytes();
      }

      final a = await resave(src, '$dir/a.bsk');
      await Future<void>.delayed(const Duration(milliseconds: 1100)); // другое время в манифесте
      final b = await resave('$dir/a.bsk', '$dir/b.bsk');
      final c = await resave('$dir/a.bsk', '$dir/c.bsk', rename: 'Другое имя');
      expect(md5.convert(a), isNot(md5.convert(b)));
      expect(bskSignature(b), bskSignature(a));
      expect(bskSignature(c), isNot(bskSignature(a)));
      expect(bskSignature(a), isNot(startsWith('raw:')));
      // исходный файл без правок — та же подпись, что после пересохранения?
      printOnFailure('$src: ${bskSignature(File(src).readAsBytesSync()) == bskSignature(a)}');
    }
  }, skip: lib == null ? 'BLUESKETCH_LIB не задан' : null);
}
