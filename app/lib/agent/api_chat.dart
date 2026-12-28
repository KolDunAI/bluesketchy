/// Агент по ключу API: разговор ведёт само приложение через библиотеку
/// openai_agent_chat, инструменты модели те же, что у агентов ACP.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:openai_agent_chat/openai_agent_chat.dart';

import 'acp_client.dart' show asJson;
import 'agent_items.dart' show ToolItem, cleanLabel;
import 'chat_history.dart';
import 'mcp_server.dart';

/// Понятные имена инструментов модели.
const kModelToolTitles = {
  'list_projects': 'Ищет проект',
  'project_preview': 'Смотрит на проект',
  'open_project': 'Открывает проект',
  'new_project': 'Создаёт проект',
  'save_project': 'Сохраняет проект',
  'close_project': 'Закрывает проект',
  'guide': 'Читает руководство BlueSketch',
  'plan': 'Составляет план',
  'mistakes': 'Список частых ошибок',
  'describe_model': 'Изучает модель',
  'render_model': 'Смотрит на модель',
  'set_view': 'Поворачивает вид',
  'screenshot': 'Снимает окно программы',
  'render_sketch': 'Смотрит на чертёж',
  'list_geometry': 'Ищет грани и рёбра',
  'create_sketch': 'Рисует чертёж',
  'edit_sketch': 'Правит чертёж',
  'add_feature': 'Добавляет операцию',
  'update_feature': 'Меняет операцию',
  'feature_action': 'Меняет историю',
  'set_parameter': 'Задаёт параметр',
  'delete_parameter': 'Удаляет параметр',
  'undo': 'Отменяет или повторяет шаг',
  'set_rollback': 'Двигает маркер истории',
  'notes': 'Заметки о модели',
  'export_stl': 'Сохраняет STL',
  'paint': 'Красит модель',
  'shadow': 'Считает тень',
  'export_3mf': 'Сохраняет цветной 3MF',
};

/// Название действия с уточнением: имя параметра, вид операции, проект.
String actionTitle(String base, Map<String, Object?> args) {
  final project = args['project'];
  // путь к файлу человеку ничего не говорит
  final extra = args['name'] ?? args['type'] ?? (project is String && !project.contains(RegExp(r'[\\/]')) ? project : null);
  return extra is String && extra.isNotEmpty ? '$base: ${cleanLabel(extra)}' : base;
}

/// Инструменты MCP-сервера приложения для чата. Вызовы идут через [e], то есть
/// в одной очереди с агентами ACP.
List<AgentTool> chatTools(McpEndpoint e) => [
  for (final t in e.tools)
    // руководство целиком уже в системной подсказке
    if (t.name != 'guide')
      AgentTool(
        name: t.name,
        description: t.description,
        readOnly: t.readOnly,
        parameters: {'type': 'object', 'properties': t.properties, if (t.required.isNotEmpty) 'required': t.required},
        title: (a) => actionTitle(kModelToolTitles[t.name] ?? t.name, a),
        run: (args) async {
          final r = await e.handle({
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'tools/call',
            'params': {'name': t.name, 'arguments': args},
          });
          final out = r?['result'];
          if (out is! Map) return ToolOutput('${(r?['error'] as Map?)?['message'] ?? 'Инструмент не ответил'}', isError: true);
          final parts = (out['content'] as List).cast<Map<Object?, Object?>>();
          return ToolOutput(
            [for (final p in parts) if (p['type'] == 'text') '${p['text']}'].join('\n'),
            images: [for (final p in parts) if (p['type'] == 'image') base64Decode('${p['data']}')],
            isError: out['isError'] == true,
          );
        },
      ),
];

/// Разговор по ключу, который сам пишет себя в историю.
class ApiChatLog {
  ApiChatLog(this.chat, this.history, {this.head, required this.newHead, required this.onHead}) {
    chat.onHistoryChanged = save;
    chat.addListener(_onChange);
  }

  final AgentChatController chat;
  final AgentChatHistory history;

  /// Запись этого разговора; null — в нём ещё ничего не сказано.
  SavedChat? head;
  final SavedChat Function() newHead;

  /// Запись появилась или разговор очистили (null).
  final void Function(SavedChat? c) onHead;

  /// Уходит модели вместе с ближайшим сообщением человека.
  String? note;
  Timer? _timer;

  /// Длинный ход пишется и посередине: приложение могут закрыть.
  void _onChange() {
    if (chat.busy) _timer ??= Timer(const Duration(seconds: 2), save);
  }

  void save() {
    _timer?.cancel();
    _timer = null;
    final said = chat.messages.where((m) => m.role == ChatRole.user).firstOrNull;
    if (said == null) {
      if (chat.messages.isEmpty && head != null) onHead(head = null);
      return;
    }
    final fresh = newHead();
    final h = head ??= fresh;
    h
      ..agentName = chat.connection.model
      ..updated = DateTime.now();
    // пусто, когда проект или агент уже другой
    if (fresh.agentId.isNotEmpty) h.agentId = fresh.agentId;
    if (fresh.projectTitle.isNotEmpty) h.projectTitle = fresh.projectTitle;
    if (h.title.isEmpty) h.title = chatTitle(said.text);
    unawaited(history.save(h, chat.exportHistory()));
    onHead(h);
  }
}

/// С чего начать разговор: [head] — продолжить эту запись, null — новая.
typedef ApiChatStart = ({SavedChat? head, List<Object?> messages, String? note, bool old});

ApiChatLog makeApiChat({
  required ChatConnection connection,
  required McpEndpoint endpoint,
  required String systemPrompt,
  required String Function() context,
  required bool autoApprove,
  required void Function(ChatConnection c) onConnection,
  required AgentChatHistory history,
  required SavedChat Function() newHead,
  required void Function(ApiChatLog log, SavedChat? c) onHead,
  required Future<ApiChatStart?> start,
  HttpFactory? http,
}) {
  late final ApiChatLog log;
  final chat = AgentChatController(
    connection: connection,
    tools: chatTools(endpoint),
    systemPrompt: systemPrompt,
    contextProvider: () {
      final parts = [?log.note, context()].where((s) => s.isNotEmpty);
      log.note = null;
      return parts.isEmpty ? null : parts.join('\n\n');
    },
    autoApprove: autoApprove,
    onConnectionChanged: onConnection,
    http: http,
  );
  log = ApiChatLog(chat, history, newHead: newHead, onHead: (c) => onHead(log, c));
  unawaited(() async {
    try {
      final s = await start;
      if (s == null || chat.messages.isNotEmpty) return;
      log
        ..head = s.head
        ..note = s.note;
      chat.restoreHistory(s.messages);
      onHead(log, s.head);
      if (s.old) log.save(); // из прежней версии: сразу в историю
    } on Object {
      // запись не читается — начинаем с чистого листа
    }
  }());
  return log;
}

/// Разговор из прежних версий: лежал в папке проекта и был один. Переносится
/// в историю, файл остаётся рядом под другим именем.
Future<List<Object?>?> takeOldApiChat(Directory folder) async {
  final f = File('${folder.path}${Platform.pathSeparator}api-chat.json');
  if (!await f.exists()) return null;
  final j = jsonDecode(await f.readAsString());
  await f.rename('${folder.path}${Platform.pathSeparator}api-chat.old.json');
  return j is List && j.isNotEmpty ? j.cast<Object?>() : null;
}

/// Понятное имя для инструментов самой модели.
String toolTitle(ToolItem t) {
  final m = RegExp(r'^(?:mcp__)?bluesketch(?:__|[./: ])(\w+)$').firstMatch(t.name);
  final base = m == null ? null : kModelToolTitles[m[1]];
  if (base == null) return t.title.isEmpty ? (t.name.isEmpty ? 'Инструмент' : t.name) : t.title;
  return actionTitle(base, asJson(t.rawInput));
}
