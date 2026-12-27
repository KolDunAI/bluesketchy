import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'cloud_store.dart';
import 'google_auth.dart';

/// Папка проектов в Google Drive (Drive API v3).
class GoogleDriveStore implements CloudStore {
  GoogleDriveStore(this.auth, {this.folder = 'BlueSketch', String? base, this.retryDelay = const Duration(seconds: 1)})
      : _base = base ?? 'https://www.googleapis.com';

  final GoogleAuth auth;
  final String folder;
  final Duration retryDelay;
  final String _base;
  final _http = HttpClient()..connectionTimeout = const Duration(seconds: 15);

  static const _folderMime = 'application/vnd.google-apps.folder';
  static const _fields = 'id,name,md5Checksum,modifiedTime,size';

  /// Папки с нашим именем, старейшая первой. Больше одной бывает, если два
  /// устройства подключились одновременно: читаем все, пишем в первую.
  List<String> _folders = const [];

  Uri _uri(String path, Map<String, String> q) => Uri.parse('$_base$path').replace(queryParameters: q);

  Future<(HttpClientResponse, Uint8List)> _send(
    String method,
    Uri uri, {
    Map<String, String> headers = const {},
    List<int>? body,
  }) async {
    var renewed = false;
    for (var attempt = 0;; attempt++) {
      final token = await auth.token(renew: renewed);
      final (rs, bytes) = await _once(method, uri, token, headers, body);
      final code = rs.statusCode;
      if (code < 400) return (rs, bytes);
      if (code == 401 && !renewed) {
        renewed = true;
        continue;
      }
      final reason = _reason(bytes);
      final busy = code == 429 || code >= 500 || reason == 'rateLimitExceeded' || reason == 'userRateLimitExceeded';
      if (busy && attempt < 3) {
        await Future<void>.delayed(retryDelay * (1 << attempt));
        continue;
      }
      if (code == 404) throw const _NotFound();
      throw CloudException(switch (reason) {
        'storageQuotaExceeded' => 'В Google Drive закончилось место',
        'accessNotConfigured' || 'SERVICE_DISABLED' => 'В проекте Google Cloud не включён Google Drive API',
        _ when code == 401 || reason == 'insufficientPermissions' => 'Войдите в Google ещё раз',
        _ => 'Google Drive ответил $code${reason == null ? '' : ' ($reason)'}',
      });
    }
  }

  Future<(HttpClientResponse, Uint8List)> _once(
    String method,
    Uri uri,
    String token,
    Map<String, String> headers,
    List<int>? body,
  ) async {
    try {
      final rq = await _http.openUrl(method, uri);
      rq.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      headers.forEach(rq.headers.set);
      if (body != null) {
        rq.contentLength = body.length;
        rq.add(body);
      }
      // большой проект по мобильной сети загружается не быстро
      final rs = await rq.close().timeout(const Duration(minutes: 5));
      final b = await rs
          .timeout(const Duration(seconds: 60))
          .fold<BytesBuilder>(BytesBuilder(copy: false), (b, d) => b..add(d));
      return (rs, b.takeBytes());
    } on TimeoutException {
      throw const CloudException('Google Drive не ответил вовремя');
    } on IOException {
      throw const CloudException('Нет связи с Google Drive');
    }
  }

  static String? _reason(Uint8List body) {
    try {
      final e = (jsonDecode(utf8.decode(body)) as Map)['error'] as Map;
      return ((e['errors'] as List?)?.firstOrNull as Map?)?['reason'] as String? ?? e['status'] as String?;
    } on Object {
      return null;
    }
  }

  Future<Map<String, Object?>> _json(String method, Uri uri, {Object? body}) async {
    final (_, bytes) = await _send(
      method,
      uri,
      headers: {if (body != null) 'Content-Type': 'application/json; charset=utf-8'},
      body: body == null ? null : utf8.encode(jsonEncode(body)),
    );
    return (jsonDecode(utf8.decode(bytes)) as Map).cast<String, Object?>();
  }

  Future<List<Map<String, Object?>>> _query(String q, {String? orderBy}) async {
    final out = <Map<String, Object?>>[];
    String? page;
    do {
      final j = await _json(
        'GET',
        _uri('/drive/v3/files', {
          'q': q,
          'fields': 'nextPageToken,files($_fields)',
          'pageSize': '1000',
          'orderBy': ?orderBy,
          'pageToken': ?page,
        }),
      );
      out.addAll([for (final f in j['files'] as List? ?? const []) (f as Map).cast<String, Object?>()]);
      page = j['nextPageToken'] as String?;
    } while (page != null);
    return out;
  }

  /// Почта вошедшего аккаунта (показываем в окне «Облако»).
  Future<String?> email() async {
    final j = await _json('GET', _uri('/drive/v3/about', {'fields': 'user(emailAddress)'}));
    return (j['user'] as Map?)?['emailAddress'] as String?;
  }

  @override
  Future<bool> ensureFolder() async {
    final name = folder.replaceAll(r'\', r'\\').replaceAll("'", r"\'");
    final found = await _query("mimeType='$_folderMime' and name='$name' and trashed=false", orderBy: 'createdTime');
    if (found.isNotEmpty) {
      _folders = [for (final f in found) f['id'] as String];
      return false;
    }
    final j = await _json('POST', _uri('/drive/v3/files', {'fields': 'id'}), body: {
      'name': folder,
      'mimeType': _folderMime,
    });
    _folders = [j['id'] as String];
    return true;
  }

  @override
  Future<List<RemoteFile>> list() async {
    final parents = _folders.map((id) => "'$id' in parents").join(' or ');
    return [
      for (final f in await _query('($parents) and trashed=false'))
        if ('${f['name']}'.toLowerCase().endsWith('.bsk')) _file(f),
    ];
  }

  static RemoteFile _file(Map<String, Object?> f) => RemoteFile(
        f['name'] as String,
        f['md5Checksum'] as String? ?? '',
        DateTime.tryParse('${f['modifiedTime']}') ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        int.tryParse('${f['size']}') ?? 0,
        id: f['id'] as String,
      );

  @override
  Future<Uint8List> download(RemoteFile f) async {
    try {
      final (_, bytes) = await _send('GET', _uri('/drive/v3/files/${f.id}', {'alt': 'media'}));
      return bytes;
    } on _NotFound {
      throw CloudException('Файл ${f.name} пропал из Google Drive во время синхронизации');
    }
  }

  /// Возобновляемая загрузка: у неё нет предела в 5 МБ, как у простой.
  @override
  Future<RemoteFile> upload(String name, List<int> bytes, {RemoteFile? replace}) async {
    try {
      final path = replace == null ? '/upload/drive/v3/files' : '/upload/drive/v3/files/${replace.id}';
      final (start, _) = await _send(
        replace == null ? 'POST' : 'PATCH',
        _uri(path, {'uploadType': 'resumable', 'fields': _fields}),
        headers: {
          'Content-Type': 'application/json; charset=utf-8',
          'X-Upload-Content-Type': 'application/octet-stream',
          'X-Upload-Content-Length': '${bytes.length}',
        },
        body: utf8.encode(jsonEncode({
          if (replace == null) ...{
            'name': name,
            'parents': [_folders.first],
          },
        })),
      );
      final to = start.headers.value(HttpHeaders.locationHeader);
      if (to == null) throw const CloudException('Google Drive не принял загрузку');
      final (_, body) = await _send('PUT', Uri.parse(to), headers: {'Content-Type': 'application/octet-stream'}, body: bytes);
      final r = _file((jsonDecode(utf8.decode(body)) as Map).cast<String, Object?>());
      if (r.etag != '${md5.convert(bytes)}') throw CloudException('Файл $name загрузился с ошибкой, повторим позже');
      return r;
    } on _NotFound {
      throw CloudException('Файл $name пропал из Google Drive во время загрузки');
    }
  }

  /// В корзину Диска: оттуда проект можно вернуть 30 дней.
  @override
  Future<void> delete(RemoteFile f) async {
    try {
      await _json('PATCH', _uri('/drive/v3/files/${f.id}', {'fields': 'id'}), body: {'trashed': true});
    } on _NotFound {
      // уже удалён
    }
  }

  @override
  void close() => _http.close(force: true);
}

class _NotFound extends CloudException {
  const _NotFound() : super('Не найдено в Google Drive');
}
