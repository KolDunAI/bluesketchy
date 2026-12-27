import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'cloud_store.dart';

/// Подключение к облаку по WebDAV: Яндекс Диск, Koofr, Nextcloud, Box…
/// Одинаково на всех платформах (обычный HTTPS).
class CloudConfig {
  const CloudConfig({required this.url, required this.user, required this.password, this.folder = 'BlueSketch'});
  final String url;
  final String user;
  final String password;
  final String folder;

  static const presets = <(String, String)>[
    ('Яндекс Диск', 'https://webdav.yandex.ru'),
    ('Koofr', 'https://app.koofr.net/dav/Koofr'),
  ];

  Map<String, Object?> toJson() => {'url': url, 'user': user, 'password': password, 'folder': folder};

  static CloudConfig? fromJson(Object? j) {
    if (j is! Map) return null;
    final url = j['url'], user = j['user'], pw = j['password'];
    if (url is! String || user is! String || pw is! String) return null;
    return CloudConfig(url: url, user: user, password: pw, folder: j['folder'] as String? ?? 'BlueSketch');
  }
}

class WebDavClient implements CloudStore {
  WebDavClient(this.config, {HttpClient? http}) : _http = http ?? (HttpClient()..connectionTimeout = const Duration(seconds: 15));
  final CloudConfig config;
  final HttpClient _http;

  String get _base => config.url.endsWith('/') ? config.url.substring(0, config.url.length - 1) : config.url;
  Uri _uri([String name = '']) =>
      Uri.parse('$_base/${Uri.encodeComponent(config.folder)}/${name.isEmpty ? '' : Uri.encodeComponent(name)}');

  String get _auth => 'Basic ${base64Encode(utf8.encode('${config.user}:${config.password}'))}';

  Future<(int, Uint8List)> _send(String method, Uri uri, {Map<String, String> headers = const {}, List<int>? body}) async {
    try {
      final rq = await _http.openUrl(method, uri);
      rq.headers.set(HttpHeaders.authorizationHeader, _auth);
      headers.forEach(rq.headers.set);
      if (body != null) {
        rq.contentLength = body.length;
        rq.add(body);
      }
      final rs = await rq.close().timeout(const Duration(seconds: 60));
      final bytes = await rs.fold<BytesBuilder>(BytesBuilder(copy: false), (b, d) => b..add(d));
      final code = rs.statusCode;
      if (code == 401 || code == 403) {
        throw const CloudException('Облако не приняло логин или пароль приложения');
      }
      return (code, bytes.takeBytes());
    } on TimeoutException {
      throw const CloudException('Облако не ответило вовремя');
    } on SocketException catch (e) {
      throw CloudException('Нет связи с облаком: ${e.message}');
    } on HandshakeException {
      throw const CloudException('Не удалось установить защищённое соединение с облаком');
    } on HttpException catch (e) {
      throw CloudException('Ошибка связи с облаком: ${e.message}');
    }
  }

  @override
  Future<bool> ensureFolder() async {
    final (code, _) = await _send('PROPFIND', _uri(), headers: {'Depth': '0'});
    if (code == 207 || code == 200) return false;
    if (code != 404) throw CloudException('Облако ответило $code на проверку папки');
    final (mk, _) = await _send('MKCOL', _uri());
    if (mk != 201 && mk != 405) throw CloudException('Не удалось создать папку «${config.folder}» ($mk)');
    return true;
  }

  @override
  Future<List<RemoteFile>> list() async {
    final (code, body) = await _send('PROPFIND', _uri(),
        headers: {'Depth': '1', 'Content-Type': 'application/xml; charset=utf-8'},
        body: utf8.encode('<?xml version="1.0" encoding="utf-8"?><d:propfind xmlns:d="DAV:"><d:prop>'
            '<d:getetag/><d:getlastmodified/><d:getcontentlength/><d:resourcetype/></d:prop></d:propfind>'));
    if (code == 404) return const [];
    if (code != 207) throw CloudException('Облако ответило $code на список файлов');
    return parseMultistatus(utf8.decode(body, allowMalformed: true));
  }

  @override
  Future<Uint8List> download(RemoteFile f) async {
    final (code, body) = await _send('GET', _uri(f.name));
    if (code != 200) throw CloudException('Не удалось скачать ${f.name} ($code)');
    return body;
  }

  @override
  Future<RemoteFile> upload(String name, List<int> bytes, {RemoteFile? replace}) async {
    final (code, _) = await _send('PUT', _uri(name), headers: {'Content-Type': 'application/octet-stream'}, body: bytes);
    if (code != 200 && code != 201 && code != 204) throw CloudException('Не удалось загрузить $name ($code)');
    // etag сервер назначает сам: узнаём его из списка
    final r = (await list()).where((x) => x.name == name).firstOrNull;
    if (r == null) throw CloudException('Файл $name не появился в облаке после загрузки');
    return r;
  }

  @override
  Future<void> delete(RemoteFile f) async {
    final (code, _) = await _send('DELETE', _uri(f.name));
    if (code != 200 && code != 204 && code != 404) throw CloudException('Не удалось удалить ${f.name} ($code)');
  }

  @override
  void close() => _http.close(force: true);

  /// Ответ PROPFIND → файлы .bsk (префиксы пространств имён у серверов разные).
  static List<RemoteFile> parseMultistatus(String xml) {
    String? tag(String block, String name) {
      final m = RegExp('<(?:[\\w-]+:)?$name(?:\\s[^>]*)?>([\\s\\S]*?)</(?:[\\w-]+:)?$name>', caseSensitive: false)
          .firstMatch(block);
      return m?.group(1)?.trim();
    }

    final out = <RemoteFile>[];
    final responses = RegExp(r'<(?:[\w-]+:)?response(?:\s[^>]*)?>([\s\S]*?)</(?:[\w-]+:)?response>', caseSensitive: false);
    for (final m in responses.allMatches(xml)) {
      final b = m.group(1)!;
      if (RegExp(r'<(?:[\w-]+:)?collection\s*/?>', caseSensitive: false).hasMatch(b)) continue;
      final href = tag(b, 'href');
      if (href == null) continue;
      final raw = Uri.decodeComponent(href.split('/').where((s) => s.isNotEmpty).lastOrNull ?? '');
      if (!raw.toLowerCase().endsWith('.bsk')) continue;
      DateTime modified;
      try {
        modified = HttpDate.parse(tag(b, 'getlastmodified') ?? '');
      } on Object {
        modified = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      }
      final etag = (tag(b, 'getetag') ?? '').replaceAll('&quot;', '"').replaceAll('"', '');
      final size = int.tryParse(tag(b, 'getcontentlength') ?? '') ?? 0;
      out.add(RemoteFile(raw, etag.isEmpty ? '${modified.millisecondsSinceEpoch}-$size' : etag, modified, size));
    }
    return out;
  }
}
