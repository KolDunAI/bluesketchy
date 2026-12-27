/// Чат с ИИ-агентом по OpenAI-совместимому API.
///
/// Логика — [AgentChatController], интерфейс — [AgentChatView],
/// подключение — [ConnectionForm], выбор модели — [ModelPicker].
library;

export 'src/api.dart';
export 'src/chat_view.dart' show AgentChatView, ChatAttachment;
export 'src/connection.dart';
export 'src/connection_form.dart';
export 'src/controller.dart';
export 'src/dialogs.dart' show ChatDialogBuilder, showChatDialog;
export 'src/markdown.dart' show ChatMarkdown, ChatCode;
export 'src/message.dart';
export 'src/model_picker.dart';
export 'src/models.dart';
