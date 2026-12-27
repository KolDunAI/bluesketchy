# Агент в BlueSketch (Agent Client Protocol)

Приложение — клиент [ACP](https://agentclientprotocol.com) версии 1. Код: `app/lib/agent/`.
Открыть: кнопка с роботом слева в шапке редактора или Ctrl+Shift+A.

## Как устроено
- `transports.dart` — запуск агента (JSON-RPC построчно через stdin/stdout) и WebSocket.
- `acp_client.dart` — протокол; `agent_controller.dart` — разговор, вход, разрешения, привязка к открытому проекту.
- `model_tools.dart` — 20 инструментов модели (среди них `shadow` — тень от источника света на его экране, `insert_picture` — SVG или фото в чертёж; файл вне папки агента открывается с разрешения, `paint` — покраска и подсчёт смен материала, `export_3mf` — цветной 3MF). Агент получает их как MCP-сервер `bluesketch`
  (127.0.0.1, случайный порт и ключ). Правки идут в открытый документ и отменяются как обычные шаги.
- `agent_bridge.dart` — доступ с планшета: ПК слушает порт 8790, путь `/acp`, вход по ключу из ссылки.
- `agent_panel.dart`, `agent_settings.dart` — интерфейс.

## Агенты
Готовые: Claude Agent, Codex, Gemini CLI (запускаются через `npx`, нужен Node.js). Ещё — из реестра ACP
(только пакеты npx), своей командой или по ссылке ws://. Вход в аккаунт делает человек в окне самого агента.

## Агент по ключу API
Работает без ACP и без ПК, в том числе прямо на планшете: приложение само обращается к OpenAI-совместимому API.
Агент → «По ключу API»: сервис (OpenRouter, OpenAI или свой адрес), ключ, название модели. Список моделей разделён на
бесплатные и платные, как в Agent Hub, и берётся из живого каталога OpenRouter.
- `packages/openai_agent_chat` — отдельная библиотека (клиент, разговор, интерфейс), описание в её README.
- `app/lib/agent/api_chat.dart` — связка с приложением: те же инструменты модели, что у агентов ACP (кроме `guide`:
  руководство уходит в системной подсказке). Разговор хранится в папке агента проекта, `api-chat.json`, без картинок и ключа.
- Ключ лежит в настройках приложения без шифрования, как и ссылки подключения.
- Мосту для планшета такой агент не отдаётся.

## Ограничения
- ACP v2 пока Preview и не поддержан; удалённое подключение сделано по черновику транспорта WebSocket.
- Связь планшет — ПК не шифруется: только для домашней сети. Кто знает ссылку, запускает агента на ПК.
- На Android агент сам не запускается, только через ПК.
- Чужому серверу ACP по ссылке инструменты модели не передаются.

## Тесты
`flutter test test/agent_client_test.dart test/agent_panel_test.dart`; для `test/agent_tools_test.dart` нужен
`BLUESKETCH_LIB` и папка с OCCT (TK*.dll) в PATH, например `app/build/windows/x64/runner/Release`.

## Окно: снимок и вид
Доступны агенту в приложении, агенту с планшета и Claude Code.

`screenshot` — PNG окна как его видит пользователь (`app/lib/agent/window_shot.dart`). Снимается дерево виджетов, поэтому
другие программы поверх окна не мешают; свёрнутое окно не снимается. Поля: `region` {x, y, width, height} в точках
интерфейса, `max_size` 200–4000 (1600). В ответе размер окна, снятая часть и `pixels_per_point`. Всё, где видны ключи,
пароли и ссылки доступа, оборачивать в `HiddenOnShot`: на снимке оно серое.

`set_view` — камера и отображение в открытом окне (`app/lib/agent/view_tool.dart`). Поля: `view` (front, back, left, right,
top, bottom, iso, iso_back, iso_left, iso_right_back, iso_bottom) или `direction` [x, y, z]; `fit` (при смене вида true),
`center` [x, y, z], `zoom`; `display` (shaded, hidden_edges, drawing, no_edges, light — свет и тени). Без полей — текущий вид.
Ответ приходит, когда камера доехала.

## Управление из Claude Code
Claude Code на этом же ПК правит модель, открытую в окне BlueSketch. Код: `app/lib/agent/app_control.dart` (сервер в
приложении) и `mcp/bluesketch_app.mjs` (прокладка stdio, запись `bluesketch-app` в `.mcp.json`, нужен Node.js).
Приложение должно быть запущено: оно пишет адрес и ключ в `~/.bluesketch/control-<pid>.json`. Кроме инструментов агента
есть `app_status`, `list_projects`, `open_project`, `new_project`, `save_project`, `close_project`.
Без Claude Code: `node mcp/bluesketch_app.mjs call describe_model "{}"` (третьим аргументом — папка для картинок).
Выключается в настройках агента. Слушает только 127.0.0.1, вход по ключу, ключ новый при каждом запуске.
Прежний `mcp/bluesketch_mcp.py` работает с файлами и не видит открытое окно.
