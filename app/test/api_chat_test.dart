import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:bluesketch/agent/agent_config.dart';
import 'package:bluesketch/agent/agent_controller.dart';
import 'package:bluesketch/agent/mcp_server.dart';
import 'package:bluesketch/core/mock_core.dart';
import 'package:bluesketch/editor/editor_screen.dart';
import 'package:bluesketch/state/app_settings.dart';
import 'package:bluesketch/state/editor_controller.dart';
import 'package:bluesketch/theme/app_theme.dart';
import 'package:bluesketch/theme/palette.dart';
import 'package:bluesketch/widgets/glass.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openai_agent_chat/openai_agent_chat.dart';

/// Сервис: каталог из двух моделей; на первый запрос — правка параметра.
http.Client server(List<Map<String, Object?>> seen) => MockClient((r) async {
  http.Response json(Object o) =>
      http.Response.bytes(utf8.encode(jsonEncode(o)), 200, headers: {'content-type': 'application/json'});
  if (r.url.path.endsWith('/models')) {
    return json({
      'data': [
        {'id': 'z/free:free', 'name': 'Бесплатная', 'context_length': 200000, 'supported_parameters': ['tools']},
        {'id': 'z/paid', 'name': 'Платная', 'pricing': {'prompt': '0.000001', 'completion': '0.000002'}},
      ],
    });
  }
  final q = (jsonDecode(r.body) as Map).cast<String, Object?>();
  seen.add(q);
  final last = (q['messages']! as List).last as Map;
  return json({
    'choices': [
      {
        'message': last['role'] == 'tool'
            ? {'content': 'Параметр **задан**.'}
            : {
                'content': 'Сейчас.',
                'tool_calls': [
                  {
                    'id': 'c1',
                    'function': {'name': 'set_parameter', 'arguments': '{"name":"width","expr":"80 mm"}'},
                  },
                ],
              },
      },
    ],
  });
});

void main() {
  setUp(() {
    ModelCatalog.clear();
    McpEndpoint.resetQueue();
  });

  test('агент по ключу хранится в списке и не мешает мосту', () {
    final s = AppSettings.memory();
    final a = AgentController(settings: s, core: MockCore());
    final x = AgentConfig.byKey('k', const ChatConnection(apiKey: 'sk-1', model: 'm/x', vision: true));
    a.saveAgent(x);
    a.select(x);
    final y = AgentConfig.fromJson(jsonDecode(jsonEncode(a.selected!.toJson())))!;
    expect((y.kind, y.name, y.api!.apiKey, y.api!.vision), (AgentKind.api, 'm/x', 'sk-1', true));
    expect(y.subtitle, isNot(contains('sk-1')));
    expect(a.bridgeAgent?.kind, canRunLocalAgents ? AgentKind.local : null);
    a.dispose();
  });

  for (final size in const [Size(1280, 800), Size(400, 800)]) {
    testWidgets('подключение по ключу и правка модели $size', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final dir = Directory.systemTemp.createTempSync('bs_chat');
      final seen = <Map<String, Object?>>[];
      final settings = AppSettings.memory();
      final core = MockCore();
      final a = AgentController(
        settings: settings,
        core: core,
        workspace: (_, _) async => dir,
        chatHttp: () => server(seen),
      );
      final c = EditorController(core: core, doc: core.newDocument(name: 'Т'), path: 'mem.bsk');
      a.attach(c);
      final key = GlobalKey();
      await t.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MaterialApp(
            theme: buildTheme(GlassPalette.light),
            home: GlassScope(
              palette: GlassPalette.light,
              light: true,
              child: EditorScreen(controller: c, settings: settings, agent: a, onClose: () {}, onExport: (_) {}),
            ),
          ),
        ),
      );
      Future<void> beat([int n = 1]) async {
        for (var i = 0; i < n; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
          await t.pump();
          await t.pump(const Duration(milliseconds: 400));
        }
      }

      Future<void> shot(String name) async {
        final out = Platform.environment['AGENT_TEST_OUT'];
        if (out == null) return;
        await t.runAsync(() async {
          final im = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
          final d = await im.toByteData(format: ui.ImageByteFormat.png);
          File('$out/api_${name}_${size.width.round()}.png').writeAsBytesSync(d!.buffer.asUint8List());
        });
      }

      await beat();
      await t.tap(find.byWidgetPredicate((w) => w is GlassButton && w.tooltip.startsWith('Агент')));
      await beat();
      await t.ensureVisible(find.text('По ключу API'));
      await t.tap(find.text('По ключу API'));
      await beat();
      await t.enterText(find.byKey(const ValueKey('chatKey')), 'sk-1');
      await shot('form');
      await t.tap(find.text('Выбрать'));
      await beat(2);
      await shot('picker');
      await t.tap(find.text('Бесплатная'));
      await beat(2);
      await t.ensureVisible(find.text('Подключить'));
      await t.tap(find.text('Подключить'));
      await beat(2);
      expect(a.selected!.api!.model, 'z/free:free');
      expect(a.chat, isNotNull);

      await t.enterText(find.byKey(const ValueKey('chatInput')), 'ширина 80');
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      for (var i = 0; i < 40 && (seen.length < 2 || a.chat!.busy); i++) {
        await beat();
      }
      await beat(2);
      await shot('chat');
      expect(a.chat!.error, isNull);
      expect(a.chat!.messages.last.text, 'Параметр **задан**.');
      expect(find.text('Задаёт параметр: width'), findsOneWidget);
      expect(find.textContaining('задан', findRichText: true), findsWidgets);
      expect([for (final p in c.doc.params()) p.name], contains('width'));
      final first = seen.first;
      expect((first['tools']! as List).length, a.modelTools.tools.length - 1);
      expect(jsonEncode(first['messages']), contains('Проект: Т'));
      expect(t.takeException(), isNull);

      // разговор переживает закрытие проекта
      await t.pumpWidget(const SizedBox());
      unawaited(a.detach(c));
      expect(a.chat, isNull);
      await beat(3);
      final saved = (await a.history.list()).single;
      expect((saved.title, saved.project, saved.api), ('ширина 80', 'mem.bsk', true));
      expect(jsonEncode([saved.toJson(), (await a.history.load(saved.id))!.$2]), isNot(contains('sk-1')));
      a.attach(c);
      for (var i = 0; i < 40 && a.chat!.messages.isEmpty; i++) {
        await beat();
      }
      expect(a.chat!.messages.first.text, 'ширина 80');
      unawaited(a.detach(c));
      await beat(3);
      a.dispose();
      c.dispose();
      await t.runAsync(() => dir.delete(recursive: true));
    });
  }
}
