// История разговоров: сохраняются по проектам, продолжаются в другом проекте.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:bluesketch/agent/agent_controller.dart';
import 'package:bluesketch/agent/agent_items.dart';
import 'package:bluesketch/agent/chat_history.dart';
import 'package:bluesketch/core/mock_core.dart';
import 'package:bluesketch/editor/editor_screen.dart';
import 'package:bluesketch/projects/project_library.dart';
import 'package:bluesketch/state/app_settings.dart';
import 'package:bluesketch/state/editor_controller.dart';
import 'package:bluesketch/theme/app_theme.dart';
import 'package:bluesketch/theme/palette.dart';
import 'package:bluesketch/widgets/glass.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'agent_client_test.dart' show FakeAgent, Pipe;

void main() {
  late Directory dir;
  late AppSettings settings;
  late MockCore core;
  late FakeAgent agent;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('bs_history');
    settings = AppSettings.memory();
    core = MockCore();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  AgentController start({AgentChatHistory? history, Map<String, String> titles = const {}}) => AgentController(
    settings: settings,
    core: core,
    history: history ?? AgentChatHistory(() => Directory('${dir.path}/chats')),
    projectTitles: () => titles,
    workspace: (_, _) async => dir,
    channelFactory: (_, _) async {
      final (a, b) = Pipe.pair();
      agent = FakeAgent(b)
        ..onPrompt = (a, p) async {
          a.say('готово');
          return 'end_turn';
        };
      return a;
    },
  );
  EditorController open(String name, String path) =>
      EditorController(core: core, doc: core.newDocument(name: name), path: path);
  List<String> said(AgentController a) => [for (final m in a.items.whereType<MessageItem>()) m.text];

  test('разговор переживает закрытие проекта и продолжается в другом', () async {
    var a = start();
    final lamp = open('Лампа', '/p/1.bsk'), cat = open('Кот', '/p/2.bsk');
    a.attach(lamp);
    await a.send('сделай лампу');
    await a.newChat();
    await a.send('второй');
    await a.detach(lamp);
    a.dispose();

    a = start(titles: {'/p/1.bsk': 'Лампа настольная'})..attach(cat);
    final g = (await a.chatHistory()).single;
    expect((g.title, g.current), ('Лампа настольная', false));
    expect([for (final c in g.chats) c.title], ['второй', 'сделай лампу']);
    expect(await a.openChat(g.chats.last), isNull);
    expect(said(a), ['сделай лампу', 'готово']);
    await a.send('теперь кота');
    expect(
      jsonEncode(agent.last('session/prompt')['prompt']),
      allOf(contains('Пользователь: сделай лампу'), contains('другом проекте («Лампа»)'), contains('Проект: Кот')),
    );
    final all = await a.history.list();
    expect([for (final c in all) c.project], ['/p/2.bsk', '/p/1.bsk', '/p/1.bsk'].map(projectKeyOf));
    await a.detach(cat);
    a.dispose();
    lamp.dispose();
    cat.dispose();
  });

  test('разговор из версии без истории попадает в неё', () async {
    settings.setJson('agentSessions', {'${start().selected!.id}|/p/1.bsk': 's9'});
    final a = start();
    final lamp = open('Лампа', '/p/1.bsk');
    a.attach(lamp);
    await a.connect();
    expect(agent.last('session/load')['sessionId'], 's9');
    final c = (await a.history.list()).single;
    expect((c.title, c.sessionId, c.project), ('раньше', 's9', projectKeyOf('/p/1.bsk')));
    await a.detach(lamp);
    a.dispose();
    lamp.dispose();
  });

  test('один файл проекта узнаётся в любом написании пути', () {
    const listed = r'C:\d\bluesketch/Projects\p1.bsk';
    for (final p in [r'C:\d\bluesketch\Projects\p1.bsk', 'C:/d/bluesketch/Projects/p1.bsk', r'c:\D\bluesketch\projects\P1.bsk']) {
      expect(sameProjectFile(listed, p, windows: true), isTrue, reason: p);
    }
    expect(sameProjectFile(listed, r'C:\d\bluesketch\Projects\p2.bsk', windows: true), isFalse);
    expect(sameProjectFile('/d/a.bsk', '/d/A.bsk', windows: false), isFalse);
  });

  test('папка и ключ проекта не зависят от черты в пути и названия', () {
    const slash = r'C:\d\projects/p1.bsk', back = r'C:\d\projects\p1.bsk';
    expect(projectPathsOf(slash, windows: true).first, back);
    expect(projectPathsOf(back, windows: true), [back, slash]);
    expect(projectPathsOf('/a/b', windows: false), ['/a/b']);
    // папка, созданная прежней версией по пути с другой чертой
    final old = agentWorkspaceIn(dir.path, 'Лампа', slash, windows: false)..createSync(recursive: true);
    expect(agentWorkspaceIn(dir.path, 'Лампа', back, windows: true).path, old.path);
    expect(agentWorkspaceIn(dir.path, 'Другое имя', slash, windows: true).path, old.path);
    expect(agentWorkspaceIn(dir.path, 'Лампа', r'C:\d\projects\p2.bsk', windows: true).path, isNot(old.path));
  });

  for (final size in const [Size(1280, 800), Size(400, 800)]) {
    testWidgets('окно истории $size', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final history = AgentChatHistory.memory();
      final id = start().selected!.id;
      Future<void> add(String project, String name, String title, DateTime at) => history.save(
        SavedChat(
          id: SavedChat.newId(),
          project: project,
          projectTitle: name,
          agentId: id,
          agentName: 'Claude Agent',
          title: title,
          updated: at,
        ),
        [
          {'t': 'user', 'parts': [{'text': title}]},
          {'t': 'tool', 'id': '1', 'name': 'mcp__bluesketch__describe_model', 'status': 'completed'},
          {'t': 'agent', 'parts': [{'text': 'Сделал.'}]},
        ],
      );
      await add('mem.bsk', 'Лампа с котом', 'Сделай стенку 2 мм', DateTime(2026, 12, 27, 15, 10));
      await add('mem.bsk', 'Лампа с котом', 'Проверь опоры для печати', DateTime(2026, 12, 26, 20, 4));
      await add('g.bsk', 'Бегунок-гитара', 'Скругли края деки', DateTime(2026, 12, 26, 18, 31));
      await add('b.bsk', 'Коробка для винтов', 'Крышка на защёлке', DateTime(2026, 12, 20, 11, 2));
      final a = start(history: history);
      final c = open('Лампа с котом', 'mem.bsk');
      a.attach(c);
      final key = GlobalKey();
      await t.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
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
          final im = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: 2);
          final d = await im.toByteData(format: ui.ImageByteFormat.png);
          File('$out/history_${name}_${size.width.round()}.png').writeAsBytesSync(d!.buffer.asUint8List());
        });
      }

      Finder button(String s) => find.byWidgetPredicate((w) => w is GlassButton && w.tooltip.startsWith(s));
      await beat();
      await t.tap(button('Агент'));
      await beat();
      // история видна до подключения
      await t.tap(button('История разговоров'));
      await beat(2);
      expect(find.text('Сделай стенку 2 мм'), findsOneWidget);
      expect(find.text('Скругли края деки'), findsNothing);
      await t.tap(find.text('Бегунок-гитара'));
      await beat();
      expect(find.text('Скругли края деки'), findsOneWidget);
      await shot('list');
      await t.enterText(find.byKey(const ValueKey('historySearch')), 'защёл');
      await beat();
      expect(find.text('Скругли края деки'), findsNothing);
      await t.tap(button('Действия с разговором'));
      await beat();
      await t.tap(find.text('Прочитать'));
      await beat(2);
      expect(find.text('Изучает модель'), findsOneWidget);
      await shot('read');
      await t.tap(find.text('Продолжить здесь'));
      for (var i = 0; i < 20 && a.state != AgentState.ready; i++) {
        await beat();
      }
      await beat(2);
      expect(said(a), ['Крышка на защёлке', 'Сделал.']);
      expect(find.textContaining('Продолжение разговора из проекта «Коробка для винтов»'), findsOneWidget);
      await shot('open');
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      unawaited(a.detach(c));
      await beat(2);
      a.dispose();
      c.dispose();
    });
  }
}
