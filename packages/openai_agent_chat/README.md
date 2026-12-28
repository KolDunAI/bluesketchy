# openai_agent_chat

Подключаемый чат с ИИ-агентом для Flutter. Работает с любым сервисом, у которого есть OpenAI-совместимый
`/chat/completions`: OpenRouter, OpenAI, Ollama, LM Studio, vLLM, DeepSeek и другие.

- подключение по ключу и названию модели, свой адрес API;
- выбор модели: бесплатные и платные отдельно, поиск, цена, контекст, видит ли картинки (живой каталог OpenRouter);
- ответ потоком, размышления, картинки, остановка, повтор при лимите и обрыве связи;
- инструменты приложения: модель вызывает функции, изменения — с разрешения человека;
- сохранение разговора.

## Подключить

```yaml
dependencies:
  openai_agent_chat:
    path: ../packages/openai_agent_chat
```

```dart
final chat = AgentChatController(
  connection: ChatConnection.fromJson(saved) ?? const ChatConnection(),
  onConnectionChanged: (c) => save(c.toJson()),
  systemPrompt: 'Ты помогаешь в приложении …',
  tools: [
    AgentTool(
      name: 'add_note',
      description: 'Добавить заметку.',
      parameters: {
        'type': 'object',
        'properties': {'text': {'type': 'string'}},
        'required': ['text'],
      },
      run: (args) async => ToolOutput('ok'),
    ),
  ],
);

AgentChatView(controller: chat);                 // разговор
ConnectionForm(onSubmit: (c) => chat.connection = c); // ключ и модель
```

Рабочий пример — `example/main.dart`. Контроллер держите выше дерева виджетов и закройте `dispose()`.

## Что решает приложение

- **Где хранить ключ.** `ChatConnection.toJson()` содержит ключ; `toJson(includeKey: false)` — нет.
- **Вид.** Цвета берутся из `Theme.of(context).colorScheme`; окна можно завернуть в свои через `dialogBuilder`.
- **Ссылки и картинки.** `onLink` открывает ссылку, `attachments` добавляет источники картинок.

Нужен пакет `material_ui`: приложения на старом `package:flutter/material.dart` увидят чат в стандартных цветах.
Строки интерфейса — на русском.

## Проверка

`flutter test`. Живой каталог: `flutter test test/live_test.dart --dart-define=LIVE=true` (ключ не нужен).
