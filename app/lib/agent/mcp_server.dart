/// Маленький MCP-сервер (Streamable HTTP) внутри приложения: через него
/// агент ACP видит и правит открытую модель. Слушает только 127.0.0.1 и
/// пускает только с ключом сеанса.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

typedef McpHandler = Future<Map<String, Object?>?> Function(Map<String, Object?> message);

String randomToken([int bytes = 24]) {
  final r = Random.secure();
  return base64Url.encode([for (var i = 0; i < bytes; i++) r.nextInt(256)]).replaceAll('=', '');
}

/// Сравнение ключей за постоянное время.
bool sameToken(String a, String b) {
  if (a.length != b.length) return false;
  var d = 0;
  for (var i = 0; i < a.length; i++) {
    d |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return d == 0;
}

class McpHttpServer {
  McpHttpServer._(this._http, this.handler) {
    _http.listen(_serve, onError: (Object _) {});
  }

  static Future<McpHttpServer> start(McpHandler handler) async =>
      McpHttpServer._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0), handler);

  final HttpServer _http;
  final McpHandler handler;
  final String token = randomToken();

  String get url => 'http://127.0.0.1:${_http.port}/mcp';

  Future<void> close() => _http.close(force: true);

  static const _maxBody = 8 << 20;

  Future<void> _serve(HttpRequest q) async {
    final res = q.response;
    Future<void> end(int code, [Object? body]) async {
      res.statusCode = code;
      if (body != null) {
        res.headers.contentType = ContentType('application', 'json', charset: 'utf-8');
        res.write(jsonEncode(body));
      }
      await res.close();
    }

    try {
      // страницы в браузере сюда не допускаются (подмена DNS)
      if (q.headers.value('origin') != null) return await end(403);
      final auth = q.headers.value('authorization') ?? '';
      if (!sameToken(auth, 'Bearer $token')) return await end(401);
      if (q.uri.path != '/mcp') return await end(404);
      if (q.method != 'POST') return await end(405);
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in q) {
        bytes.add(chunk);
        if (bytes.length > _maxBody) return await end(413);
      }
      Object? m;
      try {
        m = jsonDecode(utf8.decode(bytes.takeBytes()));
      } on FormatException {
        return await end(400, {
          'jsonrpc': '2.0',
          'id': null,
          'error': {'code': -32700, 'message': 'Parse error'},
        });
      }
      if (m is! Map) return await end(400);
      final out = await handler(m.cast<String, Object?>());
      await (out == null ? end(202) : end(200, out));
    } on Object {
      try {
        await end(500);
      } on Object {
        // соединение уже закрыто
      }
    }
  }
}

/// Инструмент MCP.
class McpTool {
  const McpTool(this.name, this.description, this.properties, this.run, {this.required = const [], this.readOnly = false});
  final String name;
  final String description;
  final Map<String, Object?> properties;
  final List<String> required;
  final bool readOnly;
  final Future<McpResult> Function(Map<String, Object?> args) run;

  Map<String, Object?> toJson() => {
    'name': name,
    'description': description,
    'inputSchema': {'type': 'object', 'properties': properties, 'required': required},
    'annotations': {'readOnlyHint': readOnly, 'destructiveHint': false, 'openWorldHint': false},
  };
}

class McpResult {
  const McpResult(this.data, {this.images = const []});
  final Object? data;
  final List<List<int>> images;

  Map<String, Object?> toJson() => {
    'content': [
      {'type': 'text', 'text': data is String ? data : const JsonEncoder.withIndent(' ').convert(data)},
      for (final i in images) {'type': 'image', 'data': base64Encode(i), 'mimeType': 'image/png'},
    ],
  };
}

/// Ответы на сообщения MCP для набора инструментов; вызовы идут строго по
/// очереди — модель одна.
class McpEndpoint {
  McpEndpoint({required this.tools, required this.instructions, required this.errorText});
  final List<McpTool> tools;
  final String instructions;
  final String Function(Object error) errorText;

  /// Общая для всех серверов: агент в приложении и Claude Code снаружи
  /// правят одну модель.
  static Future<void> _queue = Future.value();

  /// Очередь общая на всё приложение, а у каждого теста свои часы.
  @visibleForTesting
  static void resetQueue() => _queue = Future.value();

  static const _versions = ['2025-11-25', '2025-06-18', '2025-03-26', '2024-11-05'];

  Future<Map<String, Object?>?> handle(Map<String, Object?> m) async {
    final id = m['id'];
    if (id == null || m['method'] is! String) return null; // уведомление или ответ
    final p = m['params'] is Map ? (m['params'] as Map).cast<String, Object?>() : <String, Object?>{};
    Map<String, Object?> ok(Object? r) => {'jsonrpc': '2.0', 'id': id, 'result': r};
    Map<String, Object?> fail(int code, String msg) => {
      'jsonrpc': '2.0',
      'id': id,
      'error': {'code': code, 'message': msg},
    };
    switch (m['method']) {
      case 'initialize':
        final v = p['protocolVersion'];
        return ok({
          'protocolVersion': _versions.contains(v) ? v : _versions[1],
          'capabilities': {'tools': <String, Object?>{}},
          'serverInfo': {'name': 'bluesketch', 'title': 'BlueSketch', 'version': '1.0.0'},
          'instructions': instructions,
        });
      case 'ping':
        return ok(<String, Object?>{});
      case 'tools/list':
        return ok({'tools': [for (final t in tools) t.toJson()]});
      case 'tools/call':
        final tool = tools.where((t) => t.name == p['name']).firstOrNull;
        if (tool == null) return fail(-32602, 'Нет инструмента ${p['name']}');
        final args = p['arguments'] is Map ? (p['arguments'] as Map).cast<String, Object?>() : <String, Object?>{};
        final done = Completer<Map<String, Object?>>();
        _queue = _queue.then((_) async {
          try {
            for (final r in tool.required) {
              if (args[r] == null) throw ArgumentError('нет обязательного поля "$r"');
            }
            done.complete(ok((await tool.run(args)).toJson()));
          } on Object catch (e) {
            done.complete(ok({...McpResult(errorText(e)).toJson(), 'isError': true}));
          }
        });
        return done.future;
    }
    return fail(-32601, 'Метод ${m['method']} не поддерживается');
  }
}

/// Прокладка stdio → HTTP для агентов без поддержки HTTP MCP (нужен Node).
const kMcpStdioShim = r'''
const rl=require('readline').createInterface({input:process.stdin});let q=Promise.resolve();
rl.on('line',l=>{if(!l.trim())return;q=q.then(async()=>{try{const r=await fetch(process.env.BS_URL,{method:'POST',headers:{'Content-Type':'application/json',Accept:'application/json, text/event-stream',Authorization:'Bearer '+process.env.BS_TOKEN},body:l});const t=await r.text();if(r.status===200&&t)process.stdout.write(t+'\n')}catch(e){let id=null;try{id=JSON.parse(l).id}catch{}if(id!=null)process.stdout.write(JSON.stringify({jsonrpc:'2.0',id,error:{code:-32603,message:String(e)}})+'\n')}})});
rl.on('close',()=>q.then(()=>process.exit(0)));
''';
