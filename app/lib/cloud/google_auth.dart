import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'cloud_store.dart';

/// Доступ только к файлам, которые создало само приложение: остальной Диск
/// оно не видит, и проверка приложения в Google для этого не нужна.
const driveFileScope = 'https://www.googleapis.com/auth/drive.file';

/// OAuth-клиент типа «Компьютерное приложение» из Google Cloud. Репозиторий
/// публичный, поэтому клиента в коде нет: его дают при сборке
/// (--dart-define) или выбирают файлом в окне «Облако».
class GoogleClient {
  const GoogleClient(this.id, this.secret);
  final String id;
  final String secret;

  static const _id = String.fromEnvironment('GOOGLE_CLIENT_ID');
  static const _secret = String.fromEnvironment('GOOGLE_CLIENT_SECRET');
  static GoogleClient? get builtIn => _id.isEmpty ? null : const GoogleClient(_id, _secret);

  Map<String, Object?> toJson() => {'id': id, 'secret': secret};

  static GoogleClient? fromJson(Object? j) {
    if (j is! Map || j['id'] is! String) return null;
    return GoogleClient(j['id'] as String, j['secret'] as String? ?? '');
  }

  /// Файл client_secret_….json, который отдаёт Google Cloud.
  static GoogleClient parseFile(String text) {
    Object? j;
    try {
      j = jsonDecode(text);
    } on FormatException {
      throw const CloudException('Это не файл клиента Google (JSON)');
    }
    final c = j is Map ? j['installed'] : null;
    if (c is! Map || c['client_id'] is! String) {
      throw const CloudException('Нужен клиент типа «Компьютерное приложение» (Desktop app)');
    }
    return GoogleClient(c['client_id'] as String, c['client_secret'] as String? ?? '');
  }
}

/// Источник токенов доступа к Google Drive.
abstract class GoogleAuth {
  /// Токен без участия пользователя. [renew] — прежний токен не подошёл.
  Future<String> token({bool renew = false});
}

/// Android: вход через сервисы Google Play. Клиента Google узнаёт по имени
/// пакета и подписи приложения, поэтому в коде его нет.
class AndroidGoogleAuth implements GoogleAuth {
  static const _channel = MethodChannel('bluesketch/google');
  String? _last;

  /// Вход с окном выбора аккаунта и согласия.
  Future<void> signIn() async => _last = await _ask({'interactive': true});

  @override
  Future<String> token({bool renew = false}) async =>
      _last = await _ask({'interactive': false, if (renew) 'stale': _last});

  Future<String> _ask(Map<String, Object?> args) async {
    try {
      return (await _channel.invokeMethod<String>('token', args))!;
    } on PlatformException catch (e) {
      throw CloudException(switch (e.code) {
        'consent' => 'Войдите в Google ещё раз',
        'cancelled' => 'Вход отменён',
        // DEVELOPER_ERROR: в Google Cloud нет клиента с этой подписью
        'developer' => 'Google не узнал приложение: проверьте пакет и SHA-1 Android-клиента в Google Cloud',
        'network' => 'Нет связи с Google',
        _ => 'Вход в Google не удался: ${e.message ?? e.code}',
      });
    } on MissingPluginException {
      throw const CloudException('Вход в Google на этом устройстве не поддерживается');
    }
  }
}

/// Windows (и другие ПК): вход в браузере, ответ приходит на 127.0.0.1
/// (OAuth 2.0 для настольных приложений, PKCE).
class DesktopGoogleAuth implements GoogleAuth {
  DesktopGoogleAuth({
    required this.client,
    required this.refreshToken,
    Uri? tokenEndpoint,
  }) : _tokenUri = tokenEndpoint ?? _google;

  static final _google = Uri.parse('https://oauth2.googleapis.com/token');

  final GoogleClient client;
  final String refreshToken;
  final Uri _tokenUri;
  String? _access;
  DateTime _until = DateTime(0);

  @override
  Future<String> token({bool renew = false}) async {
    if (!renew && _access != null && DateTime.now().isBefore(_until)) return _access!;
    final j = await _post(_tokenUri, {
      'grant_type': 'refresh_token',
      'refresh_token': refreshToken,
      'client_id': client.id,
      if (client.secret.isNotEmpty) 'client_secret': client.secret,
    });
    _until = DateTime.now().add(Duration(seconds: ((j['expires_in'] as num?)?.toInt() ?? 3600) - 60));
    return _access = j['access_token'] as String;
  }

  /// Вход в браузере. Возвращает refresh token. [cancel] прерывает ожидание.
  static Future<String> signIn(
    GoogleClient client, {
    Future<void>? cancel,
    Future<bool> Function(Uri)? open,
    Uri? tokenEndpoint,
    Duration timeout = const Duration(minutes: 5),
  }) async {
    final rnd = Random.secure();
    String random() => base64Url.encode(List.generate(48, (_) => rnd.nextInt(256))).replaceAll('=', '');
    final verifier = random(), state = random();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    try {
      final redirect = 'http://127.0.0.1:${server.port}';
      final answer = _waitAnswer(server, state);
      final opened = await (open ?? (u) => launchUrl(u, mode: LaunchMode.externalApplication))(
        Uri.https('accounts.google.com', '/o/oauth2/v2/auth', {
          'client_id': client.id,
          'redirect_uri': redirect,
          'response_type': 'code',
          'scope': driveFileScope,
          'state': state,
          'code_challenge': base64Url.encode(sha256.convert(ascii.encode(verifier)).bytes).replaceAll('=', ''),
          'code_challenge_method': 'S256',
          'access_type': 'offline',
          'prompt': 'consent select_account',
        }),
      );
      if (!opened) throw const CloudException('Не удалось открыть браузер для входа');
      final q = await Future.any([
        answer,
        if (cancel != null) cancel.then((_) => throw const CloudException('Вход отменён')),
      ]).timeout(timeout, onTimeout: () => throw const CloudException('Вход не завершён: время вышло'));
      final code = q['code'];
      if (code == null) {
        throw CloudException(q['error'] == 'access_denied' ? 'Вход отменён' : 'Google отказал во входе: ${q['error']}');
      }
      final j = await _post(tokenEndpoint ?? _google, {
        'grant_type': 'authorization_code',
        'code': code,
        'code_verifier': verifier,
        'redirect_uri': redirect,
        'client_id': client.id,
        if (client.secret.isNotEmpty) 'client_secret': client.secret,
      });
      if (!'${j['scope']}'.split(' ').contains(driveFileScope)) {
        throw const CloudException('Нет доступа к Google Drive: разрешите его на странице входа');
      }
      final refresh = j['refresh_token'];
      if (refresh is! String) throw const CloudException('Google не выдал постоянный доступ, войдите ещё раз');
      return refresh;
    } finally {
      await server.close(force: true);
    }
  }

  static Future<Map<String, String>> _waitAnswer(HttpServer server, String state) {
    final done = Completer<Map<String, String>>();
    server.listen((rq) async {
      final q = rq.uri.queryParameters;
      // чужие запросы (favicon, другая страница) не считаем ответом
      final ours = q['state'] == state && (q.containsKey('code') || q.containsKey('error'));
      rq.response.statusCode = ours ? 200 : 404;
      rq.response.headers.contentType = ContentType.html;
      if (ours) {
        rq.response.write('<!doctype html><meta charset="utf-8"><title>BlueSketch</title>'
            '<body style="font:18px system-ui;text-align:center;padding:20vh 24px;background:#1E4E8C;color:#fff">'
            '${q.containsKey('code') ? 'Готово. Вернитесь в BlueSketch.' : 'Вход отменён. Вернитесь в BlueSketch.'}');
      }
      await rq.response.close();
      if (ours && !done.isCompleted) done.complete(q);
    });
    return done.future;
  }

  static Future<Map<String, Object?>> _post(Uri uri, Map<String, String> form) async {
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final rq = await http.postUrl(uri);
      rq.headers.contentType = ContentType('application', 'x-www-form-urlencoded');
      rq.add(utf8.encode(Uri(queryParameters: form).query));
      final rs = await rq.close().timeout(const Duration(seconds: 30));
      final text = await utf8.decodeStream(rs).timeout(const Duration(seconds: 30));
      Object? j;
      try {
        j = jsonDecode(text);
      } on FormatException {
        j = null;
      }
      if (rs.statusCode == 200 && j is Map && j['access_token'] is String) return j.cast<String, Object?>();
      final error = j is Map ? j['error'] : null;
      throw CloudException(switch (error) {
        'invalid_grant' => 'Вход в Google устарел, войдите ещё раз',
        'invalid_client' || 'unauthorized_client' => 'Google не принял файл клиента, выберите его заново',
        _ => 'Google ответил ${rs.statusCode}${error == null ? '' : ' ($error)'} на вход',
      });
    } on TimeoutException {
      throw const CloudException('Google не ответил вовремя');
    } on IOException {
      throw const CloudException('Нет связи с Google');
    } finally {
      http.close(force: true);
    }
  }
}
