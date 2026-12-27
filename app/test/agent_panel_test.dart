import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:bluesketch/agent/agent_controller.dart';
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
import 'package:material_ui/material_ui.dart';

import 'agent_client_test.dart' show FakeAgent, Pipe;

void main() {
  for (final size in const [Size(1280, 800), Size(400, 800)]) {
    testWidgets('панель агента $size', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final settings = AppSettings.memory();
      final core = MockCore();
      late FakeAgent far;
      final a = AgentController(
        settings: settings,
        core: core,
        workspace: (_, _) async => Directory.systemTemp,
        channelFactory: (_, _) async {
          final (x, y) = Pipe.pair();
          far = FakeAgent(y);
          return x;
        },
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
      Future<void> beat() async {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
        await t.pump();
        await t.pump(const Duration(milliseconds: 400));
      }

      await beat();
      await t.tap(find.byWidgetPredicate((w) => w is GlassButton && w.tooltip.startsWith('Агент')));
      await beat();
      await t.tap(find.text('Claude Agent'));
      for (var i = 0; i < 10 && a.state != AgentState.ready; i++) {
        await beat();
      }
      expect(a.state, AgentState.ready, reason: '${a.error}');
      await beat();
      final go = Completer<String>();
      far.onPrompt = (f, p) async {
        f.update({
          'sessionUpdate': 'tool_call',
          'toolCallId': '1',
          'title': 'mcp',
          'name': 'mcp__bluesketch__describe_model',
          'status': 'completed',
          'content': [
            {'type': 'content', 'content': {'type': 'text', 'text': 'ok'}},
          ],
        });
        f.say('## Готово\n\n- **Скруглил** `edge:1`\n- ещё\n\n```\nкод\n```\n| a | b |');
        unawaited(
          f.ask('session/request_permission', {
            'toolCall': {'toolCallId': '2', 'title': 'Запуск', 'rawInput': {'command': 'del /q *'}},
            'options': [
              {'optionId': 'y', 'name': 'Разрешить раз', 'kind': 'allow_once'},
              {'optionId': 'n', 'name': 'Нет', 'kind': 'reject_once'},
            ],
          }).then((r) => go.complete('${r['outcome']}')),
        );
        await go.future;
        return 'end_turn';
      };
      await t.enterText(find.byKey(const ValueKey('agentInput')), 'привет');
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await beat();
      await beat();
      expect(find.text('del /q *'), findsOneWidget);
      expect(t.takeException(), isNull);
      final out = Platform.environment['AGENT_TEST_OUT'];
      if (out != null) {
        await t.runAsync(() async {
          final im = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
          final d = await im.toByteData(format: ui.ImageByteFormat.png);
          File('$out/panel_${size.width.round()}.png').writeAsBytesSync(d!.buffer.asUint8List());
        });
      }
      // начало разговора при невысоком окне уехало вверх
      final list = find.byType(ListView).hitTestable().first;
      await t.drag(list, const Offset(0, 300));
      await beat();
      expect(find.text('привет'), findsNWidgets(2), reason: 'сообщение и название разговора');
      expect(find.text('Изучает модель'), findsOneWidget);
      await t.tap(find.text('Разрешить раз'));
      await beat();
      await beat();
      expect(await go.future, contains('y'));
      expect(a.running, isFalse);
      await t.pumpWidget(const SizedBox());
      unawaited(a.detach(c));
      await beat();
      await beat();
      a.dispose();
      c.dispose();
    });
  }
}
