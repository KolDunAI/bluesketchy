// Разговор с агентом в списке проектов: агент создаёт, ищет и открывает
// проекты сам, а существующий правит только с разрешения человека.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:bluesketch/agent/agent_config.dart';
import 'package:bluesketch/agent/agent_controller.dart';
import 'package:bluesketch/agent/agent_items.dart';
import 'package:bluesketch/agent/agent_panel.dart';
import 'package:bluesketch/agent/app_control.dart';
import 'package:bluesketch/agent/mcp_server.dart';
import 'package:bluesketch/app.dart';
import 'package:bluesketch/core/mock_core.dart';
import 'package:bluesketch/editor/editor_screen.dart';
import 'package:bluesketch/projects/project_library.dart';
import 'package:bluesketch/state/app_settings.dart';
import 'package:bluesketch/state/editor_controller.dart';
import 'package:bluesketch/widgets/glass.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openai_agent_chat/openai_agent_chat.dart' show ChatConnection;

import 'agent_client_test.dart' show FakeAgent, Pipe;

typedef Call = (String, Map<String, Object?>);

/// Список проектов в памяти; открывает их так же, как приложение.
class _App implements AppControlHost {
  _App(this.core);
  final MockCore core;
  late AgentController agent;
  EditorController? open;
  final names = <String, String>{'/p/1.bsk': 'Лампа', '/p/2.bsk': 'Кот'};

  Future<void> show(String path) async {
    if (open != null) await closeProject();
    agent.attach(open = EditorController(core: core, doc: core.newDocument(name: names[path]!), path: path));
  }

  @override
  Map<String, Object?>? currentProject() => open == null ? null : {'name': open!.doc.name, 'path': open!.path};
  @override
  Future<List<Map<String, Object?>>> listProjects() async => [
    for (final e in names.entries) {'name': e.value, 'path': e.key},
  ];
  @override
  Future<List<int>?> projectPreview(String p) async => null;
  @override
  Future<void> openProject(String p) => show(p);
  @override
  Future<void> newProject(String n) {
    final path = '/p/${names.length + 1}.bsk';
    names[path] = n;
    return show(path);
  }

  @override
  Future<void> closeProject() async {
    final e = open!;
    open = null;
    unawaited(agent.detach(e));
  }

  @override
  Future<void> saveProject() async {}
}

void main() {
  setUp(() {
    HttpOverrides.global = null;
    McpEndpoint.resetQueue();
  });

  group('агент ACP', () {
    late Directory dir;
    late MockCore core;
    late _App app;
    late AgentController a;
    late FakeAgent agent;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('bs_home');
      core = MockCore();
      app = _App(core);
      a = app.agent = AgentController(
        settings: AppSettings.memory(),
        core: core,
        app: app,
        workspace: (_, _) async => dir,
        channelFactory: (_, _) async {
          final (x, y) = Pipe.pair();
          agent = FakeAgent(y);
          return x;
        },
      );
    });
    tearDown(() async {
      if (app.open != null) await app.closeProject();
      await a.disconnect();
      a.dispose();
      dir.deleteSync(recursive: true);
    });

    /// Вызов инструмента по адресу, который агент получил при подключении.
    Future<(String, bool)> tool(String name, [Map<String, Object?> args = const {}]) async {
      final srv = (agent.last('session/new')['mcpServers']! as List).single as Map;
      final http = HttpClient();
      final q = await http.postUrl(Uri.parse('${srv['url']}'));
      q.headers
        ..set('authorization', ((srv['headers'] as List).single as Map)['value'] as String)
        ..contentType = ContentType.json;
      q.add(
        utf8.encode(
          jsonEncode({
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'tools/call',
            'params': {'name': name, 'arguments': args},
          }),
        ),
      );
      final r = jsonDecode(await utf8.decodeStream(await q.close())) as Map;
      http.close();
      final out = r['result'] as Map;
      return ('${((out['content'] as List).first as Map)['text']}', out['isError'] != true);
    }

    Future<bool> edit(String name) async => (await tool('set_parameter', {'name': name, 'expr': '5 mm'})).$2;
    List<String> params() => [for (final p in app.open!.doc.params()) p.name];

    /// Один ответ агента, в котором он выполняет [work].
    Future<void> turn(Future<void> Function() work) async {
      Object? error;
      agent.onPrompt = (_, _) async {
        try {
          await work();
        } on Object catch (e) {
          error = e;
        }
        return 'end_turn';
      };
      await a.send('давай');
      if (error != null) throw error!;
    }

    Future<PermissionAsk> ask() async {
      for (var i = 0; i < 300 && a.asks.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      return a.asks.single as PermissionAsk;
    }

    test('новый проект правится без вопросов, разговор не рвётся', () async {
      await a.connect();
      expect(a.state, AgentState.ready, reason: '${a.error}');
      expect((await tool('describe_model')).$2, isFalse, reason: 'проект не открыт');
      final session = a.sessionId;
      await turn(() async {
        expect((await tool('list_projects')).$1, contains('Лампа'));
        expect((await tool('new_project', {'name': 'Коробка'})).$2, isTrue);
        expect(await edit('w'), isTrue);
      });
      expect((app.open!.doc.name, a.asks.length), ('Коробка', 0));
      expect(params(), contains('w'));
      expect((a.sessionId, a.state, a.atHome), (session, AgentState.ready, true));
      expect(jsonEncode(agent.last('session/prompt')['prompt']), contains('Проект не открыт'));
      // проект закрыли — разговор идёт дальше в списке
      await app.closeProject();
      expect((a.state, a.items.isEmpty), (AgentState.ready, false));
      final saved = (await a.history.list()).single;
      expect((saved.project, saved.projectTitle), ('', ''));
      expect((await a.chatHistory()).single.title, 'Без проекта');
    });

    test('существующий проект правится только с разрешения', () async {
      await a.connect();
      await turn(() async {
        expect((await tool('open_project', {'project': '/p/1.bsk'})).$2, isTrue);
        expect((await tool('describe_model')).$2, isTrue);
        expect((await tool('notes')).$2, isTrue, reason: 'чтение не спрашивает');
        expect(a.asks, isEmpty);
        // отказ действует до конца ответа и второй раз не спрашивает
        final no = edit('a1');
        expect((await ask()).title, contains('Лампа'));
        expect(params(), isNot(contains('a1')));
        (await ask()).reply('no');
        expect(await no, isFalse);
        expect(await edit('a1'), isFalse);
        expect((await tool('notes', {'text': 'x'})).$2, isFalse);
        expect(params(), isNot(contains('a1')));
      });
      // «на этот ответ» хватает на все правки ответа, но не на следующий
      await turn(() async {
        final yes = edit('b1');
        (await ask()).reply('once');
        expect(await yes, isTrue);
        expect(await edit('b2'), isTrue);
      });
      await turn(() async {
        final yes = edit('c1');
        (await ask()).reply('always');
        expect(await yes, isTrue);
      });
      await turn(() async {
        expect(await edit('c2'), isTrue);
        // разрешение — на один проект
        expect((await tool('open_project', {'project': '/p/2.bsk'})).$2, isTrue);
        final other = edit('d1');
        expect((await ask()).title, contains('Кот'));
        (await ask()).reply(null);
        expect(await other, isFalse);
      });
      expect(params(), isNot(contains('d1')));
    });

    test('остановка закрывает вопрос отказом', () async {
      await a.connect();
      bool? done;
      final t = turn(() async {
        await tool('open_project', {'project': '/p/1.bsk'});
        done = await edit('w');
      });
      await ask();
      await a.stop();
      await t;
      expect((done, a.asks.length, params().contains('w')), (false, 0, false));
    });

    test('проект открыл человек: у проекта свой разговор', () async {
      await a.connect();
      await turn(() async {});
      await app.show('/p/1.bsk');
      expect((a.atHome, a.state, a.items.length), (false, AgentState.off, 0));
      await a.connect();
      expect(a.state, AgentState.ready);
      final (list, ok) = await tool('describe_model');
      expect(ok, isTrue, reason: list);
      // в проекте действует прежнее правило: правки отменяются, вопросов нет
      expect(await edit('w'), isTrue);
      await app.closeProject();
      await a.connect();
      // в списке снова открывается разговор вне проекта
      expect(a.atHome, isTrue);
      expect(a.items.whereType<MessageItem>(), isNotEmpty);
    });

    test('новый разговор поверх открытого проекта — уже разговор проекта', () async {
      await a.connect();
      await turn(() async => tool('open_project', {'project': '/p/1.bsk'}));
      expect(a.atHome, isTrue);
      await a.newChat();
      expect((a.atHome, a.state, a.items.length), (false, AgentState.ready, 0));
      await turn(() async {});
      final g = await a.chatHistory();
      expect([for (final x in g) (x.title, x.current)], [('Лампа', true), ('Без проекта', false)]);
    });
  });

  for (final size in const [Size(1280, 800), Size(400, 800)]) {
    testWidgets('приложение целиком $size', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final dir = Directory.systemTemp.createTempSync('bs_home_app');
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => dir.path,
      );
      // модель на своём адресе: на каждый запрос — следующий шаг
      final steps = <Object>[];
      final seen = <Map<String, Object?>>[];
      late final HttpServer server;
      await t.runAsync(() async {
        server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((q) async {
          final body = await utf8.decodeStream(q);
          Object out = {'data': <Object?>[]};
          if (q.method == 'POST') {
            seen.add((jsonDecode(body) as Map).cast());
            final s = steps.isEmpty ? 'Готово.' : steps.removeAt(0);
            out = {
              'choices': [
                {
                  'message': s is Call
                      ? {
                          'content': '',
                          'tool_calls': [
                            {
                              'id': 'c${seen.length}',
                              'function': {'name': s.$1, 'arguments': jsonEncode(s.$2)},
                            },
                          ],
                        }
                      : {'content': s},
                },
              ],
            };
          }
          q.response.headers.contentType = ContentType('application', 'json', charset: 'utf-8');
          q.response.write(jsonEncode(out));
          await q.response.close();
        });
      });

      final settings = AppSettings.memory()..setJson('agentControl', false);
      final api = AgentConfig.byKey(
        'k',
        ChatConnection(baseUrl: 'http://127.0.0.1:${server.port}/v1', apiKey: 'sk-1', model: 'm/x', tools: true),
      );
      settings
        ..setJson('agents', [api.toJson()])
        ..setJson('agentSelected', 'k');
      final core = MockCore();
      final library = ProjectLibrary(core: core, store: core.io, dir: 'mem');
      for (final (i, n) in ['Лампа с котом', 'Коробка для винтов'].indexed) {
        final d = core.newDocument(name: n);
        await d.save('mem/p$i.bsk');
        d.close();
      }
      final key = GlobalKey();
      await t.pumpWidget(RepaintBoundary(key: key, child: BlueSketchApp(core: core, settings: settings, library: library)));
      Future<void> beat([int n = 1]) async {
        for (var i = 0; i < n; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
          await t.pump();
          await t.pump(const Duration(milliseconds: 300));
        }
      }

      Future<void> until(bool Function() ok, String what) async {
        for (var i = 0; i < 60 && !ok(); i++) {
          await beat();
        }
        expect(ok(), isTrue, reason: what);
      }

      Future<void> shot(String name) async {
        final out = Platform.environment['AGENT_TEST_OUT'];
        if (out == null) return;
        await t.runAsync(() async {
          final im = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: 2);
          final d = await im.toByteData(format: ui.ImageByteFormat.png);
          File('$out/home_${name}_${size.width.round()}.png').writeAsBytesSync(d!.buffer.asUint8List());
        });
      }

      Finder button(String s) =>
          find.byWidgetPredicate((w) => w is GlassButton && w.tooltip.startsWith(s)).hitTestable();
      Future<void> say(String s) async {
        await t.enterText(find.byKey(const ValueKey('chatInput')).hitTestable(), s);
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
      }

      Future<void> close() async {
        await t.tap(button('Закрыть панель').first);
        await beat(2);
        await t.tap(button('К проектам'));
        await until(() => find.byType(EditorScreen).evaluate().isEmpty, 'проект закрыт');
      }

      await beat(4);
      expect(find.byType(AgentPanel), findsNothing);
      await t.tap(button('Агент'));
      await beat(2);
      await shot('empty');
      expect(find.text('Какие у меня есть проекты?').hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
      if (size.width < 600) {
        await t.tap(button('Импорт и настройки'));
        await beat();
        expect(find.text('Настройки'), findsOneWidget);
        await t.tapAt(const Offset(200, 700));
        await beat();
      }

      // агент сам находит и открывает проект; правка ждёт человека
      steps.addAll([
        ('list_projects', <String, Object?>{}),
        ('open_project', {'project': 'Лампа с котом'}),
        ('set_parameter', {'name': 'wall', 'expr': '2 mm'}),
        'Стенка теперь 2 мм.',
      ]);
      await say('Открой лампу и сделай стенку 2 мм');
      final yes = find.text('На этот ответ').hitTestable();
      await until(() => yes.evaluate().isNotEmpty, 'вопрос перед правкой');
      await beat(3);
      expect(find.byType(EditorScreen), findsOneWidget);
      final c = t.widget<EditorScreen>(find.byType(EditorScreen)).controller;
      expect(c.doc.name, 'Лампа с котом');
      expect([for (final p in c.doc.params()) p.name], isNot(contains('wall')));
      await shot('ask');
      await t.tap(yes);
      await until(() => seen.length == 4, 'агент закончил');
      await beat(3);
      expect([for (final p in c.doc.params()) p.name], contains('wall'));
      expect(find.textContaining('Стенка теперь', findRichText: true).hitTestable(), findsWidgets);
      await shot('done');
      final first = jsonEncode(seen.first);
      expect(first, allOf(contains('Проект не открыт'), contains('new_project'), contains('Разговор в списке проектов')));

      // проект закрыт — разговор на месте, следующий проект создаётся без вопросов
      await close();
      await beat(2);
      expect(find.textContaining('Стенка теперь', findRichText: true).hitTestable(), findsWidgets);
      await shot('back');
      steps.addAll([
        ('new_project', {'name': 'Подставка'}),
        ('set_parameter', {'name': 'w', 'expr': '80 mm'}),
        'Создал.',
      ]);
      await say('Создай подставку');
      await until(() => seen.length == 7, 'создал проект');
      await beat(3);
      final n = t.widget<EditorScreen>(find.byType(EditorScreen)).controller;
      expect(n.doc.name, 'Подставка');
      expect([for (final p in n.doc.params()) p.name], contains('w'));
      expect(yes, findsNothing);
      expect(t.takeException(), isNull);
      await close();
      await beat(4);
      await t.pumpWidget(const SizedBox());
      await beat(3);
      await t.runAsync(() async {
        await server.close(force: true);
        await dir.delete(recursive: true);
      });
    });
  }
}
