import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bluesketch/cloud/cloud_sync.dart';
import 'package:bluesketch/cloud/webdav.dart';
import 'package:bluesketch/core/disk_store.dart';
import 'package:bluesketch/core/mock_core.dart';
import 'package:bluesketch/projects/project_library.dart';
import 'package:bluesketch/state/app_settings.dart';
import 'package:flutter_test/flutter_test.dart';

/// Маленький WebDAV-сервер в памяти: PROPFIND, MKCOL, GET, PUT, DELETE.
class FakeDav {
  final files = <String, (Uint8List, DateTime, int)>{};
  bool folder = false;
  var _rev = 0;
  late HttpServer server;
  String get url => 'http://${server.address.host}:${server.port}/dav';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handle);
  }

  Future<void> _handle(HttpRequest rq) async {
    final auth = rq.headers.value(HttpHeaders.authorizationHeader);
    if (auth != 'Basic ${base64Encode(utf8.encode('u:p'))}') {
      rq.response.statusCode = 401;
      await rq.response.close();
      return;
    }
    final body = await rq.fold<BytesBuilder>(BytesBuilder(), (b, d) => b..add(d));
    final parts = rq.uri.pathSegments; // dav / BlueSketch / name
    final name = parts.length > 2 ? parts[2] : '';
    final r = rq.response;
    switch (rq.method) {
      case 'MKCOL':
        folder = true;
        r.statusCode = 201;
      case 'PROPFIND':
        if (!folder) {
          r.statusCode = 404;
          break;
        }
        r.statusCode = 207;
        final sb = StringBuffer('<?xml version="1.0"?><D:multistatus xmlns:D="DAV:">'
            '<D:response><D:href>/dav/BlueSketch/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>');
        if (rq.headers.value('Depth') == '1') {
          files.forEach((n, f) {
            sb.write('<D:response><D:href>/dav/BlueSketch/${Uri.encodeComponent(n)}</D:href><D:propstat><D:prop>'
                '<D:getetag>"e${f.$3}"</D:getetag><D:getlastmodified>${HttpDate.format(f.$2)}</D:getlastmodified>'
                '<D:getcontentlength>${f.$1.length}</D:getcontentlength><D:resourcetype/></D:prop></D:propstat></D:response>');
          });
        }
        sb.write('</D:multistatus>');
        r.write(sb);
      case 'PUT':
        files[name] = (body.takeBytes(), DateTime.now().toUtc(), ++_rev);
        r.statusCode = 201;
      case 'GET':
        final f = files[name];
        if (f == null) {
          r.statusCode = 404;
        } else {
          r.add(f.$1);
        }
      case 'DELETE':
        files.remove(name);
        r.statusCode = 204;
      default:
        r.statusCode = 405;
    }
    await r.close();
  }
}

void main() {
  test('разбор PROPFIND с разными префиксами', () {
    const xml = '<?xml version="1.0"?><d:multistatus xmlns:d="DAV:">'
        '<d:response><d:href>/BlueSketch/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat></d:response>'
        '<d:response><d:href>/BlueSketch/p%201.bsk</d:href><d:propstat><d:prop><d:getetag>"abc"</d:getetag>'
        '<d:getlastmodified>Fri, 11 Dec 2026 10:00:00 GMT</d:getlastmodified><d:getcontentlength>12</d:getcontentlength>'
        '<d:resourcetype/></d:prop></d:propstat></d:response>'
        '<d:response><d:href>/BlueSketch/readme.txt</d:href></d:response></d:multistatus>';
    final l = WebDavClient.parseMultistatus(xml);
    expect(l, hasLength(1));
    expect(l.first.name, 'p 1.bsk');
    expect(l.first.etag, 'abc');
    expect(l.first.size, 12);
    expect(l.first.modified.toUtc().hour, 10);
  });

  test('два устройства: загрузка, скачивание, правка, удаление', () async {
    final dav = FakeDav();
    await dav.start();
    addTearDown(() => dav.server.close(force: true));
    final core = MockCore();
    CloudSync device(String dir) => CloudSync(
          settings: AppSettings.memory(),
          library: ProjectLibrary(core: core, store: DiskStore(), dir: dir),
        );
    final da = Directory.systemTemp.createTempSync('cloud_a').path;
    final db = Directory.systemTemp.createTempSync('cloud_b').path;
    final a = device(da), b = device(db);
    final cfg = CloudConfig(url: dav.url, user: 'u', password: 'p');

    // неверный пароль — понятная ошибка
    expect(await a.connect(CloudConfig(url: dav.url, user: 'u', password: 'x')), contains('пароль'));

    File('$da/p1.bsk').writeAsStringSync('A1');
    expect(await a.connect(cfg), isNull);
    expect(dav.files.keys, ['p1.bsk']);

    expect(await b.connect(cfg), isNull);
    expect(File('$db/p1.bsk').readAsStringSync(), 'A1');

    // правка на B → в облако → на A
    await Future<void>.delayed(const Duration(milliseconds: 20));
    File('$db/p1.bsk').writeAsStringSync('B2');
    await b.pushFile('$db/p1.bsk');
    await a.syncNow();
    expect(File('$da/p1.bsk').readAsStringSync(), 'B2');

    // ничего не менялось — ничего не качается и не грузится
    final before = dav.files['p1.bsk']!.$3;
    await a.syncNow();
    await b.syncNow();
    expect(dav.files['p1.bsk']!.$3, before);

    // открытый в редакторе файл не перезаписывается
    File('$db/p1.bsk').writeAsStringSync('B3');
    await b.pushFile('$db/p1.bsk');
    a.hold('$da/p1.bsk');
    await a.syncNow();
    expect(File('$da/p1.bsk').readAsStringSync(), 'B2');
    a.release('$da/p1.bsk');
    await a.syncNow();
    expect(File('$da/p1.bsk').readAsStringSync(), 'B3');

    // удалили на A → удаляется в облаке и на B
    await b.syncNow();
    File('$da/p1.bsk').deleteSync();
    await a.syncNow();
    expect(dav.files, isEmpty);
    expect(a.status, CloudStatus.ok);
    await b.syncNow();
    expect(File('$db/p1.bsk').existsSync(), isFalse);

    // новый проект на B и одновременно правка — оба доезжают
    File('$db/p2.bsk').writeAsStringSync('new');
    await b.syncNow();
    await a.syncNow();
    expect(File('$da/p2.bsk').readAsStringSync(), 'new');
  });
}
