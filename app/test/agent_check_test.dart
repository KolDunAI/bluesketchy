// План, проверка объёма и список частых ошибок агентов.
//   BLUESKETCH_LIB=/path/to/bluesketch.dll flutter test test/agent_check_test.dart
import 'package:bluesketch/widgets/bs_icons.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bluesketch/agent/agent_mistakes.dart';
import 'package:bluesketch/agent/agent_settings.dart';
import 'package:bluesketch/agent/mcp_server.dart';
import 'package:bluesketch/agent/model_tools.dart';
import 'package:bluesketch/core/core_api.dart';
import 'package:bluesketch/core/ffi_core.dart';
import 'package:bluesketch/theme/app_theme.dart';
import 'package:bluesketch/theme/palette.dart';
import 'package:bluesketch/widgets/glass.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'icon_finder.dart';

class _Host implements ModelToolHost {
  _Host(this.core, this.doc);
  @override
  final FfiCore core;
  @override
  CoreDocument? doc;
  @override
  bool get has3d => core.has3d;
  @override
  Stream<CoreEvent> get events => core.events;
  @override
  void beforeEdit() {}
  @override
  void afterEdit() {}
  @override
  Future<String> outputDir() async => Directory.systemTemp.path;
  @override
  Future<Uint8List> readPicture(String path) => File(path).readAsBytes();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('проверка на настоящем ядре', () {
    final lib = Platform.environment['BLUESKETCH_LIB'];
    late FfiCore core;
    late CoreDocument doc;
    late McpEndpoint ep;
    late AgentMistakes mistakes;
    var images = 0;
    final out = Platform.environment['AGENT_TEST_OUT'];

    setUpAll(() async {
      if (lib == null) return;
      core = FfiCore.open(lib);
      await core.init();
    });
    setUp(() {
      if (lib == null) return;
      doc = core.newDocument(name: 'Проверка');
      mistakes = AgentMistakes.memory();
      ep = McpEndpoint(tools: ModelTools(_Host(core, doc), mistakes: mistakes).tools, instructions: '', errorText: agentErrorText);
    });
    tearDown(() {
      if (lib != null) doc.close();
    });

    /// Ответ инструмента; ошибка — строкой.
    Future<Object?> call(String name, [Map<String, Object?> args = const {}]) async {
      final r = await ep.handle({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {'name': name, 'arguments': args},
      });
      final c = ((r!['result']! as Map)['content'] as List).cast<Map<Object?, Object?>>();
      images = c.length - 1;
      if (out != null) {
        for (final x in c.skip(1)) {
          File('$out/${DateTime.now().microsecondsSinceEpoch}.png').writeAsBytesSync(base64Decode('${x['data']}'));
        }
      }
      final text = c.first['text']! as String;
      try {
        return jsonDecode(text);
      } on FormatException {
        return text;
      }
    }

    Future<Map<Object?, Object?>> ok(String name, [Map<String, Object?> args = const {}]) async {
      final r = await call(name, args);
      if (r is! Map) fail('$name: $r');
      return r;
    }

    Future<String> rect(double x1, double y1, double x2, double y2, {String plane = 'origin/xy'}) async {
      final r = await ok('create_sketch', {
        'plane': plane,
        'ops': [
          {'op': 'rect', 'p1': [x1, y1], 'p2': [x2, y2]},
        ],
      });
      return ((r['profiles']! as List).single as Map)['id'] as String;
    }

    Future<Object?> extrude(String profile, String distance, String operation, {bool flip = false, Map<String, Object?> more = const {}}) =>
        call('add_feature', {
          'type': 'extrude',
          'params': {'profiles': [profile], 'distance': distance, 'operation': operation, 'flip': flip},
          ...more,
        });
    Map<Object?, Object?> check(Object? r) => r is Map ? r['check']! as Map<Object?, Object?> : fail('$r');

    void real(String name, Future<void> Function() body) =>
        testWidgets(name, (t) => t.runAsync(body), skip: lib == null);

    real('утонувшая накладка: замечание, запрет строить дальше, исправление', () async {
      await ok('plan', {'steps': [{'what': 'всё'}]});
      var r = await extrude(await rect(-20, -10, 20, 10, plane: 'origin/xz'), '4 mm', 'new');
      expect(check(r)['ok'], isTrue, reason: '$r');
      expect(images, 1, reason: 'картинка приходит без просьбы');
      expect((check(r)['place']! as Map)['y'], [-4, 0]);

      r = await extrude(await rect(-5, -5, 5, 5, plane: 'origin/xz'), '0.6 mm', 'join');
      expect((r! as Map)['feature'], containsPair('status', 'ok'));
      expect(check(r)['ok'], isFalse);
      expect('${check(r)['problems']}', contains('объём не изменился'));
      final id = (r as Map)['id'];

      final next = await rect(6, -5, 8, 5, plane: 'origin/xz');
      final n = doc.timeline().features.length;
      expect(await extrude(next, '0.6 mm', 'join', flip: true), contains('не прошла проверку'));
      expect(doc.timeline().features, hasLength(n));

      r = await call('update_feature', {'id': id, 'params': {'flip': true}});
      expect(check(r)['ok'], isTrue, reason: '$r');
      expect(check(r)['lesson'], contains('mistakes'));
      expect((check(r)['place']! as Map)['y'], [0, closeTo(0.6, 1e-3)]);
      expect(check(await extrude(next, '0.6 mm', 'join', flip: true))['ok'], isTrue);
    });

    real('замечание снимают удалением или объяснением', () async {
      await ok('plan', {'steps': [{'what': 'всё'}]});
      await extrude(await rect(0, 0, 20, 20), '10 mm', 'new');
      final inner = await rect(5, 5, 8, 8);
      var r = await extrude(inner, '2 mm', 'join');
      expect(check(r)['ok'], isFalse);
      await ok('feature_action', {'id': (r! as Map)['id'], 'action': 'delete'});
      r = await extrude(inner, '2 mm', 'join');
      expect(check(r)['ok'], isFalse, reason: 'после удаления добавить можно, но ошибка та же');
      await call('undo', {'steps': 1});
      r = await extrude(inner, '2 mm', 'join', more: {'accept_check': 'так задумано'});
      expect(check(r)['ok'], isFalse);
      expect(check(r).containsKey('todo'), isFalse);
      expect((await ok('add_feature', {'type': 'primitive', 'params': {'shape': 'box', 'plane': 'origin/xy', 'position': [40, 0], 'width': '5 mm', 'length': '5 mm', 'height': '5 mm', 'operation': 'new'}}))['id'], isNotNull);
    });

    real('вырез мимо, отдельный кусок, разрез, деталь внутри, полость', () async {
      await ok('plan', {'steps': [{'what': 'всё'}]});
      await extrude(await rect(0, 0, 20, 20), '10 mm', 'new');
      Future<Map<Object?, Object?>> tried(String profile, String d, String op, {bool flip = false}) async {
        final r = await extrude(profile, d, op, flip: flip);
        await ok('feature_action', {'id': (r! as Map)['id'], 'action': 'delete'});
        return check(r);
      }

      final hole = await rect(5, 5, 8, 8);
      expect('${(await tried(hole, '3 mm', 'cut', flip: true))['problems']}', contains('не задел'));
      expect((await tried(hole, '3 mm', 'cut'))['ok'], isTrue);
      final apart = await tried(await rect(30, 0, 35, 5), '3 mm', 'join');
      expect('${apart['problems']}', contains('не касается тела'), reason: '$apart');
      expect('${(await tried(await rect(9, -1, 11, 21), '10 mm', 'cut'))['problems']}', contains('распалось на части: 2'));
      expect('${(await tried(hole, '3 mm', 'new'))['problems']}', contains('целиком внутри'));
      expect((await tried(hole, '3 mm', 'new', flip: true))['ok'], isTrue, reason: 'касается снизу');
      final half = await tried(await rect(15, 5, 25, 8), '3 mm', 'new');
      expect(half['ok'], isTrue);
      expect('${half['notes']}', contains('частично внутри'));
      // закрытая полость — тоже отдельная оболочка, но тело остаётся одним куском
      final plane = await ok('add_feature', {'type': 'plane', 'params': {'mode': 'offset', 'refs': ['origin/xy'], 'offset': '3 mm'}});
      final inside = await rect(5, 5, 15, 15, plane: 'feature:${plane['id']}');
      final hollow = check(await extrude(inside, '4 mm', 'cut'));
      expect(hollow['ok'], isTrue, reason: '$hollow');
      // а деталь в полости не спрятана в материале
      final free = await tried(await rect(8, 8, 12, 12, plane: 'feature:${plane['id']}'), '2 mm', 'new');
      expect(free['ok'], isTrue, reason: '$free');
    });

    real('план: просьба на третьей детали, сверка места, шаги', () async {
      await extrude(await rect(0, 0, 20, 20), '4 mm', 'new');
      await extrude(await rect(0, 0, 5, 5), '6 mm', 'join');
      final third = await rect(10, 10, 15, 15);
      expect(await extrude(third, '5 mm', 'join'), contains('плана нет'));
      final p = await ok('plan', {
        'steps': [
          {'what': 'пластина', 'z': [0, 4], 'done': true},
          {'what': 'кнопка', 'x': [10, 15], 'z': [4, '4 mm + 1 mm']},
          {'what': 'фаска'},
        ],
      });
      expect(p['next'], '2. кнопка');
      expect(await extrude(third, '5 mm', 'join', more: {'step': 9}), contains('шагов 3'));
      final wrong = await extrude(third, '9 mm', 'join', more: {'step': 2});
      expect('${check(wrong)['problems']}', contains('z 4.0…9.0 вместо 4.0…5.0'));
      final r = await call('update_feature', {'id': (wrong! as Map)['id'], 'params': {'distance': '5 mm'}});
      expect(check(r)['ok'], isTrue, reason: '$r');
      expect(check(r)['next_step'], '3. фаска');
      expect((await ok('plan', {'done': 3}))['next'], contains('все шаги'));
      expect((await ok('describe_model'))['plan'], hasLength(3));
    });

    real('направление выдавливания совпадает с руководством', () async {
      for (final (plane, axis, range) in [('origin/xy', 'z', [0, 5]), ('origin/xz', 'y', [-5, 0]), ('origin/yz', 'x', [0, 5])]) {
        final r = await extrude(await rect(0, 0, 10, 10, plane: plane), '5 mm', 'new');
        expect((check(r)['place']! as Map)[axis], range, reason: plane);
        if (plane == 'origin/xy') {
          final top = 'face:${(r! as Map)['id']}/f${(r as Map)['id']}.end';
          final up = await extrude(await rect(2, 2, 4, 4, plane: top), '1 mm', 'join');
          expect((check(up)['place']! as Map)['z'], [5, 6]);
          await call('undo', {'steps': 2});
        }
        await call('undo', {'steps': 2});
      }
    });

    real('сплайн замыкается сам, незамкнутый контур называет концы', () async {
      final pts = [[0, 0], [10, 2], [12, 9], [3, 8]];
      final open = await ok('create_sketch', {'plane': 'origin/xy', 'ops': [{'op': 'spline', 'points': pts}]});
      expect(open['profiles'], isEmpty);
      expect(open['open_ends'], hasLength(2));
      final closed = await ok('create_sketch', {'plane': 'origin/xy', 'ops': [{'op': 'spline', 'points': pts, 'closed': true}]});
      expect(closed['profiles'], hasLength(1));
      expect(closed.containsKey('open_ends'), isFalse);
    });

    real('список ошибок: руководство, запись, подсказка после неудач', () async {
      for (var i = 0; i < 2; i++) {
        expect(await call('create_sketch', {'plane': 'origin/xy', 'ops': [{'op': 'нет такой'}]}), contains('неизвестная операция'));
      }
      final r = await ok('create_sketch', {'plane': 'origin/xy', 'ops': <Object?>[]});
      expect(r['lesson'], contains('mistakes'));
      expect(await call('mistakes', {'problem': 'Скругление падает на острой вершине', 'fix': 'Уменьши радиус'}), contains('Записано'));
      expect(await call('guide'), allOf(contains('Скругление падает'), contains('выдавлена внутрь тела')));
      expect((await ok('mistakes'))['mistakes'], hasLength(kKnownMistakes.length + 1));
      expect(await call('mistakes', {'problem': 'Скругление падает'}), contains('оба поля'));
    });
  });

  group('хранение списка', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('bs_mistakes'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('записи видны другому окну, похожие складываются', () async {
      final a = AgentMistakes(() => dir), b = AgentMistakes(() => dir);
      await Future.wait([
        a.add('Скругление падает на острой вершине', 'Уменьши радиус'),
        a.add('Массив копий не соединён с телом', 'operation: join'),
      ]);
      final again = await b.add('скругление упало на острой вершине', 'другое');
      expect(again.added, isFalse);
      expect(again.item.count, 2);
      expect(again.item.fix, 'Уменьши радиус');
      await a.load();
      expect([for (final m in a.own) m.count], [2, 1]);
      await a.remove(a.own.first.id);
      await b.load();
      expect(b.own.single.problem, startsWith('Массив'));
    });

    test('известная ошибка второй раз не пишется', () async {
      final a = AgentMistakes(() => dir);
      expect((await a.add(kKnownMistakes.first.problem, 'flip: true')).added, isFalse);
      expect(File('${dir.path}/mistakes.json').existsSync(), isFalse);
    });

    test('границы: длина, строки, число записей, подсказка', () async {
      final a = AgentMistakes(() => dir);
      expect(() => a.add('x' * 201, 'исправить'), throwsArgumentError);
      expect(() => a.add('коротко', ''), throwsArgumentError);
      await a.add('Первая строка\n## Заголовок\u202e', 'делай\nтак');
      expect(a.own.single.problem, 'Первая строка ## Заголовок');
      for (var i = 0; i < AgentMistakes.maxItems + 3; i++) {
        await a.add('ошибка${i}a слово${i}b другое${i}c'.replaceAllMapped(RegExp(r'[^ ]+'), (m) => '$i${m[0]}'), 'исправить');
      }
      expect(a.own, hasLength(AgentMistakes.maxItems));
      expect('\n- '.allMatches(a.guide), hasLength(kKnownMistakes.length + AgentMistakes.maxInGuide));
    });

    test('испорченный файл не мешает и не теряется', () async {
      File('${dir.path}/mistakes.json').writeAsStringSync('{оборвано');
      final a = AgentMistakes(() => dir);
      await a.load();
      expect(a.own, isEmpty);
      await a.add('Скругление падает на острой вершине', 'Уменьши радиус');
      expect(File('${dir.path}/mistakes.json.bad').readAsStringSync(), '{оборвано');
      expect(a.own, hasLength(1));
    });
  });

  testWidgets('окно списка: запись агента можно убрать', (t) async {
    final list = AgentMistakes.memory();
    await list.add('Скругление падает на острой вершине', 'Уменьши радиус');
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(GlassPalette.light),
        home: GlassScope(
          palette: GlassPalette.light,
          light: true,
          child: Builder(
            builder: (c) => TextButton(onPressed: () => showAgentMistakes(c, list), child: const Text('открыть')),
          ),
        ),
      ),
    );
    await t.tap(find.text('открыть'));
    await t.pumpAndSettle();
    expect(find.text('Скругление падает на острой вершине'), findsOneWidget);
    expect(find.text(kKnownMistakes.first.problem), findsOneWidget);
    await t.tap(findBsIcon(BsIcons.delete));
    await t.pumpAndSettle();
    expect(find.text('Скругление падает на острой вершине'), findsNothing);
    expect(list.own, isEmpty);
  });
}
