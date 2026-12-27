/// Агент по ключу API: разговор ведёт само приложение через библиотеку
/// openai_agent_chat, инструменты модели те же, что у агентов ACP.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:openai_agent_chat/openai_agent_chat.dart';

import 'mcp_server.dart';
import 'model_guide.dart';

/// Понятные имена инструментов модели.
const kModelToolTitles = {
  'guide': 'Читает руководство BlueSketch',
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
        title: (a) {
          final base = kModelToolTitles[t.name] ?? t.name;
          final extra = a['name'] ?? a['type'];
          return extra is String && extra.isNotEmpty ? '$base: $extra' : base;
        },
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

/// Чат по ключу для открытого проекта; разговор хранится в папке агента.
AgentChatController makeApiChat({
  required ChatConnection connection,
  required McpEndpoint endpoint,
  required String Function() context,
  required bool autoApprove,
  required void Function(ChatConnection c) onConnection,
  required Future<Directory> Function() dir,
  HttpFactory? http,
}) {
  final folder = dir(); // папка этого проекта, даже если его уже закрыли
  unawaited(folder.then((_) {}, onError: (Object _) {}));
  Future<File> file() async => File('${(await folder).path}${Platform.pathSeparator}api-chat.json');
  final chat = AgentChatController(
    connection: connection,
    tools: chatTools(endpoint),
    systemPrompt: kModelGuide,
    contextProvider: context,
    autoApprove: autoApprove,
    onConnectionChanged: onConnection,
    http: http,
  );
  Future<void> saving = Future.value();
  chat.onHistoryChanged = () {
    final text = jsonEncode(chat.exportHistory());
    saving = saving.then((_) async {
      try {
        final f = await file();
        final tmp = File('${f.path}.tmp');
        await tmp.writeAsString(text, flush: true);
        await tmp.rename(f.path);
      } on Object {
        // разговор не сохранился — работе это не мешает
      }
    });
  };
  unawaited(() async {
    try {
      final f = await file();
      if (!await f.exists()) return;
      final j = jsonDecode(await f.readAsString());
      if (chat.messages.isEmpty) chat.restoreHistory(j);
    } on Object {
      // повреждённая запись — начинаем с чистого листа
    }
  }());
  return chat;
}
