// Инструменты агента на настоящем ядре и MCP-сервер поверх HTTP.
//   BLUESKETCH_LIB=/path/to/bluesketch.dll flutter test test/agent_tools_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bluesketch/agent/mcp_server.dart';
import 'package:bluesketch/agent/model_guide.dart';
import 'package:bluesketch/agent/model_tools.dart';
import 'package:bluesketch/core/core_api.dart';
import 'package:bluesketch/core/ffi_core.dart';
import 'package:flutter_test/flutter_test.dart';

class _Host implements ModelToolHost {
  _Host(this.core, this.doc, this.dir);
  @override
  final FfiCore core;
  @override
  CoreDocument? doc;
  final Directory dir;
  int before = 0;
  @override
  bool get has3d => core.has3d;
  @override
  Stream<CoreEvent> get events => core.events;
  @override
  void beforeEdit() => before++;
  @override
  void afterEdit() {}
  @override
  Future<String> outputDir() async => dir.path;
  @override
  Future<Uint8List> readPicture(String path) => File(path).readAsBytes();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  final lib = Platform.environment['BLUESKETCH_LIB'];
  final skip = lib == null ? 'BLUESKETCH_LIB не задан' : null;
  late FfiCore core;
  late CoreDocument doc;
  late _Host host;
  late McpEndpoint ep;
  late Directory dir;
  final out = Platform.environment['AGENT_TEST_OUT'];

  setUpAll(() async {
    if (lib == null) return;
    core = FfiCore.open(lib);
    await core.init();
  });
  setUp(() {
    if (lib == null) return;
    dir = Directory.systemTemp.createTempSync('bs_agent');
    doc = core.newDocument(name: 'Агент');
    host = _Host(core, doc, dir);
    ep = McpEndpoint(tools: ModelTools(host).tools, instructions: kModelGuide, errorText: agentErrorText);
  });
  tearDown(() {
    if (lib == null) return;
    doc.close();
    dir.deleteSync(recursive: true);
  });

  Future<(Object?, List<String>, bool)> call(String name, Map<String, Object?> args) async {
    final r = await ep.handle({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/call',
      'params': {'name': name, 'arguments': args},
    });
    final res = (r!['result'] ?? r['error'])! as Map;
    final c = (res['content'] as List).cast<Map<String, Object?>>();
    final text = c.first['text']! as String;
    Object? data;
    try {
      data = jsonDecode(text);
    } on FormatException {
      data = text;
    }
    final imgs = [for (final x in c.skip(1)) x['data']! as String];
    if (out != null) {
      for (final (i, x) in imgs.indexed) {
        File('$out/${name}_${DateTime.now().microsecondsSinceEpoch}_$i.png').writeAsBytesSync(base64Decode(x));
      }
    }
    return (data, imgs, res['isError'] == true);
  }

  testWidgets('модель от параметра до STL', (t) async {
    await t.runAsync(() async {
      var (d, _, err) = await call('set_parameter', {'name': 'width', 'expr': '60 mm'});
      expect(err, isFalse, reason: '$d');
      List<String> imgs;
      (d, imgs, err) = await call('create_sketch', {
        'plane': 'origin/xy',
        'name': 'Контур',
        'render': true,
        'ops': [
          {'op': 'rect_center', 'center': [0, 0], 'w': 50, 'h': 30, 'as': 'r'},
          {'op': 'dimension', 'type': 'distance', 'refs': ['@r.bottom'], 'value': 'width'},
          {'op': 'circle', 'center': [15, 0], 'r': 4, 'as': 'c'},
          {'op': 'dimension', 'type': 'diameter', 'refs': ['@c'], 'value': 8},
          {'op': 'constraint', 'type': 'point_on_curve', 'refs': ['@c.center', 'h_axis']},
        ],
      });
      expect(err, isFalse, reason: '$d');
      expect(imgs, hasLength(1));
      final sk = d! as Map;
      final profiles = (sk['profiles'] as List).cast<Map<Object?, Object?>>();
      expect(profiles, hasLength(2));
      final plate = profiles.firstWhere((p) => p['holes'] == 1);
      (d, imgs, err) = await call('add_feature', {
        'type': 'extrude',
        'params': {'profiles': [plate['id']], 'distance': '8 mm'},
        'render': true,
      });
      expect(err, isFalse, reason: '$d');
      expect(((d! as Map)['feature'] as Map)['status'], 'ok');
      final body = ((d as Map)['bodies'] as List).single as Map;
      expect((body['size_xyz'] as List).first, closeTo(60, 1e-3));

      (d, imgs, err) = await call('render_model', {
        'views': ['iso', 'top'],
        'labels': 'all',
      });
      expect(err, isFalse, reason: '$d');
      expect(imgs, hasLength(2));
      final leg = ((d! as Map)['legend'] as List).first as Map;
      expect(leg['faces'], isNotEmpty);

      (d, _, err) = await call('list_geometry', {'kinds': ['faces', 'edges', 'vertices']});
    });
  }, skip: skip != null);

  testWidgets('ошибки, отмена и HTTP', (t) async {
    await t.runAsync(() async {
      // плохой пакет не оставляет пустого чертежа
      var (d, _, err) = await call('create_sketch', {
        'plane': 'origin/xy',
        'ops': [
          {'op': 'line', 'p1': [0, 0], 'p2': [10, 0]},
          {'op': 'nope'},
        ],
      });
      expect(err, isTrue);
      expect('$d', contains('nope'));
      expect(doc.timeline().features, isEmpty);
      (d, _, err) = await call('add_feature', {'type': 'nope', 'params': <String, Object?>{}});
      expect(err, isTrue);
      (d, _, err) = await call('add_feature', {'type': 'extrude'});
      expect(err, isTrue);

      (d, _, err) = await call('add_feature', {
        'type': 'primitive',
        'params': {'shape': 'box', 'plane': 'origin/xy', 'width': '20 mm', 'length': '10 mm', 'height': '5 mm'},
      });
      expect(err, isFalse, reason: '$d');
      (d, _, err) = await call('list_geometry', {'kinds': ['faces', 'edges', 'vertices']});
      expect(err, isFalse, reason: '$d');
      final b = (d! as List).single as Map;
      expect(b['faces'], hasLength(6));
      expect(b['edges'], hasLength(12));
      expect(b['vertices'], hasLength(8));
      expect((b['edges'] as List).every((e) => (e as Map)['kind'] == 'line'), isTrue);
      (d, _, err) = await call('add_feature', {
        'type': 'fillet',
        'params': {'edges': [((b['edges'] as List).first as Map)['ref']], 'radius': '1 mm'},
      });
      expect(((d! as Map)['feature'] as Map)['status'], 'ok');
      (d, _, err) = await call('export_stl', {'name': '../../evil:name'});
      expect(err, isFalse, reason: '$d');
      expect(File((d! as Map)['stl'] as String).parent.path, dir.path);
      expect((d as Map)['bytes'], greaterThan(84));
      (d, _, err) = await call('undo', {'steps': 2});
      expect((d! as Map)['done_steps'], 2);
      expect(doc.timeline().features, isEmpty);
      (d, _, err) = await call('notes', {'text': 'Замысел'});
      (d, _, err) = await call('describe_model', {'detail': 'full'});
      expect((d! as Map)['notes'], 'Замысел');

      final srv = await McpHttpServer.start(ep.handle);
      final cl = HttpClient();
      Future<(int, String)> post(Object body, {String? token, String? origin}) async {
        final q = await cl.postUrl(Uri.parse(srv.url));
        q.headers.contentType = ContentType.json;
        if (token != null) q.headers.set('authorization', 'Bearer $token');
        if (origin != null) q.headers.set('origin', origin);
        q.add(utf8.encode(jsonEncode(body)));
        final r = await q.close();
        return (r.statusCode, await utf8.decodeStream(r));
      }

      final list = {'jsonrpc': '2.0', 'id': 7, 'method': 'tools/list'};
      expect((await post(list)).$1, 401);
      expect((await post(list, token: 'x')).$1, 401);
      expect((await post(list, token: srv.token, origin: 'http://evil')).$1, 403);
      final (code, text) = await post(list, token: srv.token);
      expect(code, 200);
      expect(((jsonDecode(text) as Map)['result'] as Map)['tools'], hasLength(19));
      expect((await post({'jsonrpc': '2.0', 'method': 'notifications/initialized'}, token: srv.token)).$1, 202);
      cl.close(force: true);
      await srv.close();
    });
  }, skip: skip != null);

  testWidgets('точки по ссылкам, формулы в скруглении и отступе, привязка к рёбрам', (t) async {
    await t.runAsync(() async {
      await call('set_parameter', {'name': 'r1', 'expr': '2 mm'});
      await call('set_parameter', {'name': 'gap', 'expr': '1 mm'});
      var (d, _, err) = await call('create_sketch', {
        'plane': 'origin/xy',
        'name': 'Уголок',
        'ops': [
          {'op': 'line', 'p1': [0, 0], 'p2': [20, 0], 'as': 'a'},
          {'op': 'line', 'p1': '@a.end', 'p2': [20, 15], 'as': 'b'},
          {'op': 'line', 'p1': '@b.end', 'p2': '@a.start', 'as': 'c'},
          {'op': 'fillet', 'a': '@a', 'b': '@b', 'r': 'r1', 'as': 'f'},
          {'op': 'offset', 'ids': ['@a'], 'distance': 'gap', 'side': [10, -5]},
        ],
      });
      expect(err, isFalse, reason: '$d');
      final sk = d! as Map;
      expect(sk['profiles'], hasLength(1), reason: 'контур должен замкнуться');
      // формулы живые: меняем параметр, размеры идут за ним
      expect(jsonEncode(sk), allOf(contains('r1'), contains('gap')));
      (d, _, err) = await call('set_parameter', {'name': 'r1', 'expr': '3 mm'});
      expect(err, isFalse, reason: '$d');
      expect(doc.timeline().features.single.status.name, 'ok');

      (d, _, err) = await call('add_feature', {
        'type': 'extrude',
        'params': {'profiles': [((sk['profiles'] as List).single as Map)['id']], 'distance': '4 mm'},
      });
      expect(err, isFalse, reason: '$d');
      expect(((d! as Map)['feature'] as Map)['status'], 'ok');
      // чертёж, ушедший в операцию, скрыт
      expect(doc.timeline().features.first.hidden, isTrue);
      (d, _, err) = await call('list_geometry', {'kinds': ['edges']});
      final e = (((d! as List).single as Map)['edges'] as List).first as Map;
      (d, _, err) = await call('create_sketch', {
        'plane': 'origin/xy',
        'ops': [
          {'op': 'project_edges', 'refs': [e['ref']], 'passive': true},
        ],
      });
      expect(err, isFalse, reason: '$d');
      expect((d! as Map)['profiles'], isEmpty);
    });
  }, skip: skip != null);
}
