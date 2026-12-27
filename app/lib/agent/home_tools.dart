/// Разговор вне проекта: агент в списке проектов ищет, создаёт и открывает
/// проекты. Проект, который создан не в этом разговоре, он правит только с
/// разрешения человека; проверяет это само приложение, а не агент.
library;

import 'app_control.dart';
import 'mcp_server.dart';

const kHomeGuide = '''
# Разговор в списке проектов BlueSketch

Разговор начат вне проекта. Инструменты list_projects, project_preview, open_project, new_project, save_project и
close_project работают со списком проектов, остальные — с проектом, который сейчас открыт.
- Нужно найти проект: list_projects, а если по названию не понять — project_preview (картинка проекта).
  Подходящих несколько — спроси, какой нужен. Подошёл один — открой его через open_project.
- Нужна новая модель: new_project с понятным названием, потом строй её. Разрешение на это не нужно.
- Искать, открывать, смотреть и создавать можно сразу. Правка проекта, который создан не в этом разговоре, начинается с
  вопроса пользователю: его показывает само приложение при первой правке. Если он отказал, не повторяй правку,
  а спроси, что делать дальше.
- Файлы проектов (.bsk) напрямую не меняй и не удаляй.
''';

const kHomeGuideShort =
    'Разговор идёт в списке проектов BlueSketch: сначала list_projects, open_project или new_project, затем инструменты модели. '
    'Правку уже существующего проекта пользователь подтверждает в приложении. ';

/// Меняет ли вызов сам проект. Экспорт пишет в папку агента, notes и paint
/// без новых данных только читают.
bool changesProject(McpTool t, Map<String, Object?> args) => switch (t.name) {
  _ when t.readOnly => false,
  'export_stl' || 'export_3mf' => false,
  'notes' => args['text'] != null,
  'paint' => args['clear'] == true || args['rules'] is List && (args['rules']! as List).isNotEmpty,
  _ => true,
};

/// Инструменты разговора вне проекта. [guard] вызывается перед каждым
/// действием и бросает, если разговор уже закрыт; [allowEdit] — перед правкой и
/// бросает, если человек не разрешил; [created] — сразу после создания проекта.
List<McpTool> homeTools({
  required AppControlHost app,
  required List<McpTool> model,
  required void Function() guard,
  required Future<void> Function(McpTool t, Map<String, Object?> args) allowEdit,
  required void Function() created,
}) {
  McpTool wrap(McpTool t, Future<McpResult> Function(Map<String, Object?> a) run) => McpTool(
    t.name,
    t.description,
    t.properties,
    (a) {
      guard();
      return run(a);
    },
    required: t.required,
    readOnly: t.readOnly,
  );
  return [
    for (final t in appTools(app))
      wrap(t, (a) async {
        final r = await t.run(a);
        if (t.name == 'new_project') created();
        return r;
      }),
    for (final t in model)
      wrap(t, (a) async {
        if (changesProject(t, a)) await allowEdit(t, a);
        return t.run(a);
      }),
  ];
}
