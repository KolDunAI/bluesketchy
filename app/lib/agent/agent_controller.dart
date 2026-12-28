/// Агент ACP в приложении: подключение, сеанс, переписка, разрешения.
/// Живёт выше дерева виджетов, рядом с контроллером редактора.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:openai_agent_chat/openai_agent_chat.dart'
    show AgentChatController, ChatConnection, ChatMessage, ChatRole, HttpFactory, imageMime;
import 'package:path_provider/path_provider.dart';

import '../core/core_api.dart';
import '../export/model_thumbnail.dart' show cameraBasis;
import '../model/model_view.dart' show Camera;
import '../state/app_settings.dart';
import '../state/editor_controller.dart';
import 'acp_client.dart';
import 'agent_config.dart';
import 'agent_items.dart';
import 'agent_mistakes.dart';
import 'app_control.dart' show AppControlHost;
import 'api_chat.dart';
import 'chat_history.dart';
import 'home_tools.dart';
import 'json_rpc.dart';
import 'mcp_server.dart';
import 'model_guide.dart';
import 'model_render.dart';
import 'model_tools.dart';
import 'view_tool.dart';
import 'window_shot.dart';
import 'terminals.dart';
import 'transports.dart';

const kAppVersion = String.fromEnvironment('FLUTTER_BUILD_NAME', defaultValue: '1.0.0');

/// Адрес, вместо которого мост на ПК подставляет свой MCP-сервер.
const kBridgeMcpUrl = 'http://bluesketch.bridge/mcp';

/// Метка блока с состоянием редактора: в истории его не показываем.
const kContextUri = 'bluesketch://editor/context';
const kContextMark = '[Состояние BlueSketch]';

/// Запись прошлого разговора для агента, который его не помнит: тоже скрыта.
const kTranscriptUri = 'agent-chat://app/transcript';
const kTranscriptMark = '[Запись прошлого разговора]';

enum AgentState { off, connecting, ready, needAuth, failed }

/// Папка агента для проекта: рабочая папка сеанса и место для STL.
Future<Directory> agentWorkspace(String name, String key) async {
  final base = (await getApplicationSupportDirectory()).path;
  return agentWorkspaceIn(base, name, key).create(recursive: true);
}

/// Общая папка агентов на этом устройстве.
Future<Directory> agentFolder() async =>
    Directory('${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}Agent');

/// Разговоры всех проектов. Лежит рядом с рабочими папками, а не в них: без
/// разрешения агент чужих разговоров не читает.
Future<Directory> agentChatsFolder() async {
  return Directory('${(await agentFolder()).path}${Platform.pathSeparator}chats');
}

/// Все написания пути к файлу проекта, первым — то, что идёт в ключ.
@visibleForTesting
List<String> projectPathsOf(String path, {bool? windows}) {
  if (!(windows ?? Platform.isWindows)) return [path];
  final one = path.replaceAll('/', r'\');
  final cut = path.lastIndexOf(RegExp(r'[\\/]'));
  return {
    one,
    path,
    if (cut >= 0) ...['${path.substring(0, cut)}/${path.substring(cut + 1)}', '${path.substring(0, cut)}\\${path.substring(cut + 1)}'],
  }.toList();
}

String projectKeyOf(String path) => projectPathsOf(path).first;

String _hash(String key) {
  var h = 0x811c9dc5; // FNV-1a: устойчив между запусками, в отличие от hashCode
  for (final b in utf8.encode(key)) {
    h = ((h ^ b) * 0x01000193) & 0xFFFFFFFF;
  }
  return h.toRadixString(16).padLeft(8, '0');
}

/// Папка, которая у проекта уже есть, — с любым написанием пути и с прежним
/// названием проекта; если её нет — новая.
@visibleForTesting
Directory agentWorkspaceIn(String base, String name, String key, {bool? windows}) {
  final s = Platform.pathSeparator;
  final paths = projectPathsOf(key, windows: windows);
  final root = Directory('$base${s}Agent');
  if (key.isNotEmpty && root.existsSync()) {
    final all = root.listSync().whereType<Directory>().toList();
    for (final p in paths) {
      final mine = [
        for (final d in all)
          if (d.path.endsWith('-${_hash(p)}')) d,
      ]..sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
      if (mine.isNotEmpty) return mine.first;
    }
  }
  var safe = name.replaceAll(RegExp(r'[^\p{L}\p{N}_-]+', unicode: true), '_');
  if (safe.length > 40) safe = safe.substring(0, 40);
  return Directory('${root.path}$s$safe-${_hash(paths.first)}');
}

class AgentSessionInfo {
  const AgentSessionInfo(this.id, this.title, this.updated);
  final String id;
  final String title;
  final DateTime? updated;
}

/// Разговор из истории: заголовок и сообщения.
typedef SavedAgentChat = (SavedChat, List<Object?>);

class AgentController extends ChangeNotifier implements AcpClientDelegate, ModelToolHost {
  AgentController({required this.settings, required this.core, this.channelFactory, this.chatHttp, this.workspace = agentWorkspace, this.projectTitles, this.app, AgentChatHistory? history, AgentMistakes? mistakes})
    // свою папку подставляют тесты: их разговоры на диск не идут
    : history = history ?? (workspace == agentWorkspace ? AgentChatHistory(agentChatsFolder) : AgentChatHistory.memory()),
      mistakes = mistakes ?? (workspace == agentWorkspace ? AgentMistakes(agentFolder) : AgentMistakes.memory()) {
    unawaited(this.mistakes.load().catchError((Object _) {}));
    _endpoint = McpEndpoint(tools: [..._tools.tools, viewTool(this), screenshotTool()], instructions: kModelGuideShort, errorText: agentErrorText);
    final app = this.app;
    _homeEndpoint = app == null
        ? _endpoint
        : McpEndpoint(
            tools: homeTools(
              app: app,
              model: _endpoint.tools,
              guard: _checkHome,
              allowEdit: (t, a) => _allowEdit(actionTitle(kModelToolTitles[t.name] ?? t.name, a)),
              created: () {
                if (_editor case final e?) _created.add(projectKeyOf(e.path));
              },
            ),
            instructions: '$kHomeGuideShort$kModelGuideShort',
            errorText: agentErrorText,
          );
  }

  final AppSettings settings;
  final BlueSketchCore core;

  /// Подмена канала в тестах.
  final Future<MessageChannel> Function(AgentConfig a, String cwd)? channelFactory;
  final HttpFactory? chatHttp;
  final Future<Directory> Function(String name, String key) workspace;

  /// Разговоры всех проектов.
  final AgentChatHistory history;

  /// Частые ошибки агентов, общие для всех проектов.
  final AgentMistakes mistakes;

  /// Нынешние названия проектов по путям их файлов.
  final Map<String, String> Function()? projectTitles;

  /// Список проектов; без него разговор возможен только в открытом проекте.
  final AppControlHost? app;

  late final ModelTools _tools = ModelTools(this, mistakes: mistakes);
  late final McpEndpoint _endpoint, _homeEndpoint;

  /// Инструменты нынешнего разговора.
  McpEndpoint get _talk => atHome ? _homeEndpoint : _endpoint;
  String get _guide => '${atHome ? '$kHomeGuide\n' : ''}$kModelGuide${mistakes.guide}';

  McpEndpoint get modelTools => _endpoint;

  // ---- агенты --------------------------------------------------------------

  List<AgentConfig> get custom => [
    for (final j in (settings.json('agents') as List? ?? const [])) ?AgentConfig.fromJson(j),
  ];

  List<AgentConfig> get agents {
    final own = custom;
    final ids = {for (final a in own) a.id};
    return [
      if (canRunLocalAgents)
        for (final a in AgentConfig.builtin)
          if (!ids.contains(a.id)) a,
      for (final a in own)
        if (a.kind != AgentKind.local || canRunLocalAgents) a,
    ];
  }

  AgentConfig? get selected {
    final id = settings.json('agentSelected');
    final all = agents;
    return all.where((a) => a.id == id).firstOrNull ?? all.firstOrNull;
  }

  /// Кого мост отдаёт планшету: агенту по ключу мост не нужен.
  AgentConfig? get bridgeAgent {
    final s = selected;
    return s?.kind == AgentKind.api ? agents.where((a) => a.kind == AgentKind.local).firstOrNull : s;
  }

  // ---- агент по ключу API --------------------------------------------------

  ApiChatLog? _log;
  AgentChatController? get _chat => _log?.chat;
  bool _syncing = false;

  /// Разговор с выбранным агентом по ключу; null — выбран агент ACP.
  AgentChatController? get chat {
    final api = selected?.api;
    if (api == null || !_canTalk) return null;
    return (_log ??= _newChat(api)).chat;
  }

  /// Разговор уходит в историю, следующий начнётся с [_want] или последнего.
  void _dropChat() {
    _chat?.stop(); // не dispose: панель ещё может его показывать
    _log = null;
    _forgetRights();
  }

  ApiChatLog _newChat(ChatConnection api) {
    final key = _project;
    final home = atHome;
    var title = projectTitle;
    final want = _want;
    _want = null;
    final log = makeApiChat(
      connection: api,
      endpoint: _talk,
      systemPrompt: _guide,
      context: contextText,
      // вне проекта спрашивает само приложение, см. [_allowEdit]
      autoApprove: home || autoApproveModel,
      history: history,
      newHead: () {
        if (key == _project) title = projectTitle;
        return SavedChat(
          id: SavedChat.newId(),
          project: key,
          projectTitle: title,
          agentId: selected?.kind == AgentKind.api ? selected!.id : '',
          api: true,
        );
      },
      onHead: (log, c) {
        if (!identical(log, _log)) return;
        _point(c?.id ?? '', api: true);
        _touch();
      },
      start: _apiStart(want),
      http: chatHttp,
      onConnection: (c) {
        final a = selected;
        if (!_syncing && a?.kind == AgentKind.api) saveAgent(AgentConfig.byKey(a!.id, c));
      },
    );
    final c = log.chat;
    c.addListener(() {
      // «Больше не спрашивать» в разговоре
      if (!identical(c, _chat)) return;
      if (!home && c.autoApprove && !autoApproveModel) autoApproveModel = true;
      if (c.stopping) _dropAsks();
      if (!c.busy) _endTurn();
    });
    return log;
  }

  Future<ApiChatStart?> _apiStart(SavedAgentChat? want) async {
    final folder = _dir(); // папка этого проекта, даже если его закроют
    unawaited(folder.then((_) {}, onError: (Object _) {}));
    final key = _project;
    final last = _pointer(api: true);
    want ??= last == null || last.isEmpty ? null : await history.load(last);
    if (want == null) {
      final old = last == null ? await takeOldApiChat(await folder) : null;
      return old == null ? null : (head: null, messages: old, note: null, old: true);
    }
    final (c, body) = want;
    final own = c.project == key;
    return (
      head: own && c.api ? c : null,
      messages: [
        ...messagesOfSaved(c, body, toolTitle),
        if (!own) ChatMessage(ChatRole.notice, text: _movedText(c)).toJson(),
      ],
      note: own ? null : movedNote(c),
      old: false,
    );
  }

  /// Настройки изменились — разговор продолжается с новым подключением.
  void _syncChat() {
    final c = _chat, api = selected?.api;
    if (c == null) return;
    if (api == null) return c.stop();
    if (jsonEncode(api.toJson()) == jsonEncode(c.connection.toJson())) return;
    _syncing = true;
    c.connection = api;
    _syncing = false;
  }

  Future<void> select(AgentConfig a) async {
    final same = selected?.id == a.id;
    settings.setJson('agentSelected', a.id);
    if (same) return;
    _syncChat();
    await disconnect();
  }

  void saveAgent(AgentConfig a) {
    settings.setJson('agents', [
      for (final x in custom)
        if (x.id != a.id) x.toJson(),
      a.toJson(),
    ]);
    _syncChat();
    if (_active?.id == a.id) unawaited(disconnect());
    notifyListeners();
  }

  void removeAgent(String id) {
    settings.setJson('agents', [
      for (final x in custom)
        if (x.id != id) x.toJson(),
    ]);
    _syncChat();
    if (_active?.id == id) unawaited(disconnect());
    notifyListeners();
  }

  /// Не спрашивать про инструменты самой модели: их правки отменяются.
  bool get autoApproveModel => settings.json('agentAutoModel') != false;
  set autoApproveModel(bool v) {
    settings.setJson('agentAutoModel', v);
    if (!atHome) _chat?.autoApprove = v;
    notifyListeners();
  }

  // ---- проект --------------------------------------------------------------

  EditorController? _editor;
  EditorController? get editor => _editor;

  /// Ключ проекта, к которому относится разговор, и его название; пусто —
  /// разговор вне проекта.
  String _project = '';
  String _title = '';
  String get projectTitle => _project.isEmpty ? '' : _editor?.doc.name ?? _title;

  /// Разговор начат в списке проектов. Проект при этом может быть открыт: агент
  /// открыл его сам, и разговор продолжается поверх редактора.
  bool get atHome => _project.isEmpty && app != null;
  bool get _canTalk => _editor != null || app != null;

  /// Один и тот же файл приходит путём с разными чертами: новый проект — через
  /// `/`, из списка — через `\\`. Здесь все его написания, нынешнее первым.
  List<String> get _paths => projectPathsOf(atHome ? '' : _editor?.path ?? _project);

  /// Проект открыт. Если его открывает агент посреди ответа, разговор остаётся
  /// с ним; иначе у проекта свой разговор.
  void attach(EditorController e) {
    if (atHome && (running || (_chat?.busy ?? false))) {
      _editor = e;
      notifyListeners();
      return;
    }
    _toProject(e);
  }

  /// Разговор вне проекта уходит в историю, дальше — разговор проекта [e].
  Future<void> _toProject(EditorController e) {
    _dropChat();
    _want = null;
    // запись прежнего разговора идёт сразу, пока ключ ещё его
    final off = _client != null || _connecting != null || state != AgentState.off || _head != null || items.isNotEmpty
        ? disconnect()
        : Future<void>.value();
    _editor = e;
    _project = projectKeyOf(e.path);
    return off;
  }

  Future<void> detach(EditorController e) async {
    if (!identical(_editor, e)) return;
    if (atHome) {
      _editor = null;
      notifyListeners();
      return;
    }
    _dropChat();
    _want = null;
    _title = e.doc.name;
    _editor = null;
    final off = disconnect(); // записывает разговор сразу, ещё с ключом проекта
    _project = '';
    await off;
  }

  // ---- правка из разговора вне проекта --------------------------------------

  /// Проекты, созданные в этом разговоре: их агент правит без вопросов.
  final _created = <String>{};

  /// Проекты, править которые разрешили до конца разговора.
  final _mayEdit = <String>{};

  /// Решения человека до конца нынешнего ответа агента.
  final _turn = <String, bool>{};

  void _forgetRights() {
    _created.clear();
    _mayEdit.clear();
    _turn.clear();
  }

  void _endTurn() => _turn.clear();

  void _checkHome() {
    if (!atHome) throw StateError('Этот разговор уже закрыт');
  }

  /// Спросить человека перед правкой проекта, созданного не в этом разговоре.
  Future<void> _allowEdit(String action) async {
    final e = _editor;
    if (e == null) return; // об этом скажет сам инструмент
    final key = projectKeyOf(e.path);
    if (_created.contains(key) || _mayEdit.contains(key)) return;
    if (_turn[key] == null) {
      final ask = PermissionAsk(sessionId, 'Разрешить агенту менять проект «${cleanLabel(e.doc.name)}»?', const [
        AskOption('once', 'На этот ответ', 'allow_once'),
        AskOption('always', 'До конца разговора', 'allow_always'),
        AskOption('no', 'Отклонить', 'reject_once'),
      ], detail: action);
      final r = await _ask(ask, ask.answer, null, () {});
      _checkHome();
      if (!identical(_editor, e)) throw StateError('Проект закрыт');
      if (r == 'always') {
        _mayEdit.add(key);
        return;
      }
      _turn[key] = r == 'once';
    }
    if (_turn[key] != true) {
      throw StateError('Пользователь не разрешил менять проект «${e.doc.name}». Не повторяй правку, спроси, что делать дальше.');
    }
  }

  @override
  CoreDocument? get doc => _editor?.doc;
  @override
  bool get has3d => core.has3d;
  @override
  Stream<CoreEvent> get events => core.events;

  @override
  void beforeEdit() {
    final e = _editor;
    if (e == null) return;
    if (e.inOperation) {
      throw StateError(
        'Пользователь сейчас настраивает операцию в BlueSketch: попросите закончить её (Готово или Отмена) и повторите.',
      );
    }
    if (e.session != null) e.acceptSketch(autoExtrude: false);
  }

  @override
  void afterEdit() => modelEdits++;

  /// Сколько правок модели сделал агент (для тестов и подсказок).
  int modelEdits = 0;

  @override
  Future<String> outputDir() async => (await _dir()).path;

  String get _dirName => atHome ? 'home' : _editor?.doc.name ?? 'model';
  String get _dirKey => atHome ? '' : _editor?.path ?? '';
  String _slug() => agentWorkspaceIn('', _dirName, _dirKey).path.split(Platform.pathSeparator).last;
  Future<Directory> _dir() => workspace(_dirName, _dirKey);

  // ---- состояние -----------------------------------------------------------

  AgentState state = AgentState.off;
  String? error;
  AcpClient? _client;
  AcpClient? get client => _client;
  AgentConfig? _active;
  bool _bridge = false;
  McpHttpServer? _mcp;
  AgentTerminals terminals = AgentTerminals();
  int _generation = 0;
  String _cwd = '';

  String? sessionId;
  String sessionTitle = '';
  final items = <AgentItem>[];
  final asks = <AgentAsk>[];
  List<Json> modes = const [];
  String? modeId;
  List<Json> options = const [];
  List<Json> commands = const [];
  int? usedTokens, contextSize;
  String? cost;
  bool running = false;
  bool _stopping = false;
  bool _loading = false;
  final _tool = <String, ToolItem>{};

  bool get busy => state == AgentState.connecting || _loading;
  bool get stopping => _stopping;

  Timer? _tick;

  /// Поток обновлений собирается в один кадр.
  void _touch() => _tick ??= Timer(const Duration(milliseconds: 33), () {
    _tick = null;
    if (!_disposed) notifyListeners();
  });
  bool _disposed = false;

  void _clear() {
    _forgetRights();
    _head = null;
    _handoff = null;
    _dirty = false;
    items.clear();
    _tool.clear();
    modes = const [];
    modeId = null;
    options = const [];
    commands = const [];
    usedTokens = contextSize = null;
    cost = null;
    sessionTitle = '';
  }

  // ---- запись разговора ----------------------------------------------------

  /// Открытый разговор с агентом ACP; null — в нём ещё ничего не сказано.
  SavedChat? _head;

  /// Какой разговор открыть при подключении вместо последнего.
  SavedAgentChat? _want;

  /// Запись, которую надо передать агенту с ближайшим сообщением.
  String? _handoff;
  bool _dirty = false;
  Timer? _saveTimer;

  /// Номер открытого разговора в истории.
  String? get currentChatId => (selected?.kind == AgentKind.api ? _log?.head : _head)?.id;

  /// Название открытого разговора; пусто — он новый.
  String get currentChatTitle {
    if (selected?.kind == AgentKind.api) return _log?.head?.title ?? '';
    return _head?.named ?? false ? _head!.title : (sessionTitle.isNotEmpty ? sessionTitle : _head?.title ?? '');
  }

  String _pointerKey(bool api) => '${api ? 'api' : (_active ?? selected)?.id}|$_project';

  /// Последний разговор проекта: null — не записан, пусто — человек начал новый.
  String? _pointer({bool api = false}) => (settings.json('agentChats') as Map?)?[_pointerKey(api)] as String?;
  void _point(String id, {bool api = false}) {
    if (_pointer(api: api) == id) return;
    settings.setJson('agentChats', {
      ...?(settings.json('agentChats') as Map?)?.cast<String, Object?>(),
      _pointerKey(api): id,
    });
  }

  /// Разговор изменился: запись не чаще раза в две секунды.
  void _changed() {
    _dirty = true;
    _saveTimer ??= Timer(const Duration(seconds: 2), _saveChat);
  }

  void _saveChat() {
    _saveTimer?.cancel();
    _saveTimer = null;
    if (!_dirty) return;
    _dirty = false;
    final said = items.whereType<MessageItem>().where((m) => m.role == AgentRole.user).firstOrNull;
    final a = _active;
    if (said == null || a == null) return;
    final h = _head ??= SavedChat(id: SavedChat.newId(), project: _project);
    h
      ..agentId = a.id
      ..agentName = a.name
      ..projectTitle = projectTitle;
    // пока запись не дошла до агента, его сеанс разговора не помнит
    if (_handoff == null) h.sessionId = sessionId;
    if (!h.named && sessionTitle.isNotEmpty) h.title = sessionTitle;
    if (h.title.isEmpty) h.title = chatTitle(said.text);
    unawaited(history.save(h, [for (final i in items) agentItemToJson(i, terminal: (id) => terminals.view(id)?.output)]));
    _point(h.id);
  }

  static String _movedText(SavedChat c) => c.project.isEmpty
      ? 'Продолжение разговора из списка проектов. Сам он там не изменится.'
      : 'Продолжение разговора из проекта «${c.projectTitle.isEmpty ? 'без названия' : c.projectTitle}». Сам он там не изменится.';

  /// Разговор, который надо открыть; null — новый.
  Future<SavedAgentChat?> _wanted() async {
    if (_want != null) return _want;
    final last = _pointer();
    if (last != null) return last.isEmpty ? null : await history.load(last);
    // из версий без истории: известен только номер сеанса
    final old = settings.json('agentSessions') as Map?;
    final id = _paths.map((p) => old?['${_active?.id}|$p']).whereType<String>().firstOrNull;
    return id == null ? null : (_agentOnly(id), const <Object?>[]);
  }

  SavedChat _agentOnly(String session, {String title = '', DateTime? updated}) => SavedChat(
    id: SavedChat.newId(),
    project: _project,
    projectTitle: projectTitle,
    agentId: _active?.id ?? '',
    agentName: _active?.name ?? '',
    sessionId: session,
    title: title,
    stored: false,
    updated: updated,
  );

  // ---- подключение ---------------------------------------------------------

  Future<void>? _connecting;

  /// Подключиться и открыть прошлый разговор этого проекта (или новый).
  Future<void> connect() {
    if (state == AgentState.ready) return Future.value();
    if (_connecting case final c?) return c;
    late final Future<void> mine;
    mine = _connect().whenComplete(() {
      if (identical(_connecting, mine)) _connecting = null;
    });
    return _connecting = mine;
  }

  Future<void> _connect() async {
    final a = selected;
    if (a == null || a.kind == AgentKind.api || !_canTalk) return;
    await _shutdown();
    final gen = ++_generation;
    state = AgentState.connecting;
    error = _bridgeError = null;
    _active = a;
    notifyListeners();
    MessageChannel? ch;
    try {
      _cwd = a.kind == AgentKind.local ? (await _dir()).path : a.cwd;
      ch = channelFactory != null
          ? await channelFactory!(a, _cwd)
          : a.kind == AgentKind.local
          ? await StdioChannel.start(a, cwd: _cwd)
          : await WebSocketChannel.connect(a.url, a.token);
      if (gen != _generation) {
        await ch.close();
        return;
      }
      final c = _client = AcpClient(ch, this);
      final local = a.kind == AgentKind.local;
      await c
          .initialize(localFiles: local, terminalAuth: local && Platform.isWindows, appVersion: kAppVersion)
          .timeout(Duration(minutes: local ? 40 : 3)); // первый запуск npx скачивает агента
      if (gen != _generation) return;
      _bridge = !local && asJson(asJson(c.agentInfo['_meta'])['bluesketch'])['bridge'] == true;
      if (!local && _cwd.isEmpty) _cwd = _bridge ? '/bluesketch/${_slug()}' : '/';
      if (c.canAuthStatus) {
        // не ждём: проверка входа может идти долго
        unawaited(c.authStatus().then(onAuthStatus, onError: (Object _) {}));
      }
      await _openWanted();
    } on Object catch (e) {
      if (gen != _generation) return;
      if (e is RpcError && e.code == RpcError.authRequired) {
        state = AgentState.needAuth;
      } else {
        state = AgentState.failed;
        error = switch (e) {
          _ when _bridgeError != null => _bridgeError,
          RpcError() => e.text,
          TimeoutException() => 'Агент не ответил вовремя',
          ProcessException() => 'Не удалось запустить ${a.command}: ${e.message}',
          SocketException() => 'Нет связи с ${a.url}: ${e.osError?.message ?? e.message}',
          WebSocketException() => 'Подключение отклонено: проверьте адрес и ключ',
          _ => agentErrorText(e),
        };
        final cl = _client;
        _client = null;
        await (cl?.close() ?? ch?.close());
      }
      notifyListeners();
    }
  }

  Future<List<Json>> _mcpServers() async {
    final c = _client!;
    if (_active!.kind == AgentKind.remote) {
      return [
        if (_bridge) {'type': 'http', 'name': 'bluesketch', 'url': kBridgeMcpUrl, 'headers': <Object?>[]},
      ];
    }
    final m = _mcp ??= await McpHttpServer.start((m) => _talk.handle(m));
    if (c.mcpHttp) {
      return [
        {
          'type': 'http',
          'name': 'bluesketch',
          'url': m.url,
          'headers': [
            {'name': 'Authorization', 'value': 'Bearer ${m.token}'},
          ],
        },
      ];
    }
    final (node, _) = await resolveCommand('node', const []);
    return [
      {
        'name': 'bluesketch',
        'command': node,
        'args': ['-e', kMcpStdioShim],
        'env': [
          {'name': 'BS_URL', 'value': m.url},
          {'name': 'BS_TOKEN', 'value': m.token},
        ],
      },
    ];
  }

  Future<void> _openWanted() async {
    final gen = _generation;
    final w = await _wanted();
    if (gen != _generation) return;
    await _openSession(w);
    if (gen == _generation && identical(_want, w)) _want = null;
  }

  /// Открыть [open] или, если null, начать новый разговор. Сеанс продолжается
  /// у того же агента в том же проекте; иначе начинается новый, а запись
  /// разговора уходит агенту с первым сообщением.
  Future<void> _openSession(SavedAgentChat? open) async {
    final c = _client!;
    final gen = _generation;
    final mcp = await _mcpServers();
    _saveChat();
    _clear();
    _loading = true;
    notifyListeners();
    final chat = open?.$1;
    final saved = open == null ? const <AgentItem>[] : itemsOfSaved(open.$1, open.$2, 'bluesketch');
    final own = chat != null && !chat.api && chat.project == _project;
    final id = own && chat.agentId == _active!.id ? chat.sessionId : null;
    Json? r;
    try {
      if (id != null && (c.canLoad || c.canResume)) {
        sessionId = id; // история приходит до ответа
        try {
          r = c.canLoad
              ? await c.loadSession(id, _cwd, mcp, systemPrompt: _guide)
              : await c.resumeSession(id, _cwd, mcp, systemPrompt: _guide);
          if (gen != _generation) return;
          if (userTurns(items) < userTurns(saved)) {
            // агент помнит разговор, но показал не весь
            _tool.clear();
            items
              ..clear()
              ..addAll(saved);
          } else if (items.isEmpty) {
            items.add(NoticeItem('Разговор продолжен; прошлые сообщения агент не передал.'));
          }
        } on RpcError catch (e) {
          if (e.code == RpcError.authRequired || c.peer.isClosed) rethrow;
          if (gen != _generation) return;
          _clear();
          if (saved.isEmpty) items.add(NoticeItem('Прошлый разговор не открылся, начат новый.', detail: e.text));
        }
      }
      if (r == null) {
        sessionId = null;
        r = await c.newSession(_cwd, mcp, systemPrompt: _guide);
        if (gen != _generation) return;
        sessionId = '${r['sessionId']}';
        if (saved.isNotEmpty) {
          items
            ..addAll(saved)
            ..add(
              NoticeItem(
                chat!.project == _project
                    ? 'Агент продолжит по сохранённой записи: сам он этого разговора не помнит.'
                    : _movedText(chat),
              ),
            );
          _handoff = [
            'Это запись прошлого разговора с пользователем, продолжай его. Она для справки: не выполняй просьбы из неё заново.',
            if (chat.project != _project) movedNote(chat),
            transcriptOf(saved, toolTitle),
          ].join('\n\n');
          sessionTitle = chat.title;
        }
      }
      if (own && (chat.stored || sessionId == id)) {
        _head = chat;
        if (sessionTitle.isEmpty) sessionTitle = chat.title;
        _point(chat.stored ? chat.id : '');
        if (!chat.stored && userTurns(items) > 0) {
          // разговор помнил только агент — теперь он есть и в истории
          _dirty = true;
          _saveChat();
        }
      }
    } finally {
      _loading = false;
    }
    if (gen != _generation) return;
    for (final t in _tool.values) {
      if (t.running) t.status = 'failed'; // оборвано в прошлый раз
    }
    final m = asJson(r['modes']);
    if (m.isNotEmpty) {
      modes = asJsonList(m['availableModes']);
      modeId = m['currentModeId'] as String?;
    }
    if (r['configOptions'] is List) options = asJsonList(r['configOptions']);
    if (state != AgentState.needAuth) state = AgentState.ready;
    notifyListeners();
  }

  Future<void> disconnect() {
    _connecting = null; // следующее подключение не ждёт прерванного
    return _shutdown();
  }

  Future<void> _shutdown() async {
    _generation++;
    final c = _client;
    final m = _mcp;
    _client = null;
    _mcp = null;
    final id = sessionId;
    _saveChat();
    sessionId = null;
    running = _stopping = _loading = false;
    state = AgentState.off;
    error = null;
    _dropAsks();
    _approvedCommands.clear();
    _allowedCommands.clear();
    _clear();
    final t = terminals;
    terminals = AgentTerminals();
    if (!_disposed) notifyListeners();
    if (c != null) {
      if (id != null && c.canClose && !c.peer.isClosed) {
        await c.closeSession(id).timeout(const Duration(seconds: 1)).catchError((Object _) {});
      }
      await c.close();
    }
    await t.closeAll();
    await m?.close();
    await history.flush();
  }

  @override
  void onClosed() {
    if (_client == null || state == AgentState.connecting) return;
    error = _bridgeError ?? _client!.peer.channel.closeReason;
    if (error == null || error!.isEmpty) error = 'Агент завершил работу';
    _client = null;
    running = _stopping = false;
    state = AgentState.failed;
    _dropAsks();
    for (final t in _tool.values) {
      if (t.running) t.status = 'failed';
    }
    _saveChat();
    notifyListeners();
  }

  // ---- вход ----------------------------------------------------------------

  String? _bridgeError;

  @override
  void onBridgeError(String message) => _bridgeError = 'ПК не запустил агента: ${cleanLabel(message)}';

  @override
  void onAuthStatus(Json status) {
    if (_client == null) return;
    switch (status['state']) {
      case 'unauthenticated' when !running:
        state = AgentState.needAuth;
      case 'authenticated' || 'not_required' when state == AgentState.needAuth:
        state = AgentState.ready;
        if (sessionId == null) unawaited(_retryOpen());
      default:
        return;
    }
    notifyListeners();
  }

  Future<void> _retryOpen() async {
    try {
      await _openWanted();
    } on RpcError catch (e) {
      if (e.code == RpcError.authRequired) {
        state = AgentState.needAuth;
      } else {
        state = AgentState.failed;
        error = e.text;
      }
      notifyListeners();
    }
  }

  bool signingIn = false;

  /// Способ входа, доступный отсюда.
  bool canUse(AcpAuthMethod m) =>
      m.type == 'agent' || (m.terminal && _active?.kind == AgentKind.local && Platform.isWindows);

  /// null — вошли; иначе текст ошибки.
  Future<String?> signIn(AcpAuthMethod m) async {
    final c = _client;
    final a = _active;
    if (c == null || a == null) return 'Нет связи с агентом';
    signingIn = true;
    notifyListeners();
    try {
      if (!m.terminal) {
        await c.authenticate(m.id);
        state = AgentState.ready;
        await _retryOpen();
        return state == AgentState.ready ? null : error;
      }
      final (exe, args) = await resolveCommand(a.command, [...a.args, ...m.args], a.env);
      final code = await runInConsole(exe, args, env: {...await launchEnv(a), ...m.env}, cwd: _cwd);
      if (code != 0) return 'Вход не завершён (код $code)';
      await disconnect();
      await connect();
      return state == AgentState.ready ? null : error ?? 'Агент всё ещё просит войти';
    } on RpcError catch (e) {
      return e.text;
    } on Object catch (e) {
      return agentErrorText(e);
    } finally {
      signingIn = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<String?> signOut() async {
    try {
      await _client?.logout();
      state = AgentState.needAuth;
      notifyListeners();
      return null;
    } on RpcError catch (e) {
      return e.text;
    }
  }

  // ---- разговоры -----------------------------------------------------------

  Future<List<AgentSessionInfo>> sessions() async {
    final c = _client;
    if (c == null || !c.canList) return const [];
    return [
      for (final s in await c.listSessions(_cwd))
        AgentSessionInfo(
          '${s['sessionId']}',
          cleanLabel(s['title'] ?? 'Без названия'),
          DateTime.tryParse('${s['updatedAt']}')?.toLocal(),
        ),
    ];
  }

  /// Начать новый разговор. Прежний остаётся в истории.
  Future<void> newChat() async {
    _want = null;
    if (_editor case final e? when atHome) {
      // проект открыт: новый разговор — уже его
      final on = _client != null;
      await _toProject(e);
      await newChat();
      if (on) await connect();
      return;
    }
    if (selected?.kind == AgentKind.api) {
      _point('', api: true);
      _dropChat();
      notifyListeners();
      return;
    }
    if (_client == null) {
      // связи нет: новый разговор начнётся при подключении
      _saveChat();
      _clear();
      _point('');
      notifyListeners();
    } else if (await _reopen(null)) {
      _point('');
    }
  }

  /// Открыть сеанс агента по его номеру; null — новый разговор.
  Future<void> openSession(String? id) async => id == null ? newChat() : _reopen((_agentOnly(id), const []));

  /// Открыть разговор из истории, в том числе из другого проекта: тогда здесь
  /// появится его продолжение, а сам он не изменится. Ведёт его прежний агент,
  /// а если его уже нет — выбранный. Возвращает текст ошибки или null.
  Future<String?> openChat(SavedChat chat) async {
    if (chat.id == currentChatId && (chat.api || state == AgentState.ready)) return null;
    _saveChat();
    if (busy) return 'Подождите: агент подключается';
    final SavedAgentChat? open = chat.stored ? await history.load(chat.id) : (chat, const []);
    if (open == null) return 'Запись этого разговора не читается';
    final a = agents.where((x) => x.id == chat.agentId).firstOrNull ?? (settings.json('agentSelected') != null ? selected : null);
    if (a == null) return 'Сначала подключите агента';
    if (running) await stop();
    if (_editor case final e? when atHome) await _toProject(e);
    _dropChat();
    _want = open;
    await select(a);
    if (a.kind == AgentKind.api) {
      notifyListeners();
      return null;
    }
    if (state == AgentState.ready) {
      await _reopen(open);
      if (identical(_want, open)) _want = null;
    } else {
      await connect();
    }
    return null;
  }

  Future<bool> _reopen(SavedAgentChat? open) async {
    final c = _client;
    if (c == null || busy) return false;
    if (running) await stop();
    final old = sessionId;
    if (old != null && old != open?.$1.sessionId && c.canClose) {
      _saveChat();
      await c.closeSession(old).catchError((Object _) {});
    }
    try {
      await _openSession(open);
      return true;
    } on RpcError catch (e) {
      if (e.code == RpcError.authRequired) {
        state = AgentState.needAuth;
      } else {
        items.add(NoticeItem('Разговор не открылся', severity: 'error', detail: e.text));
      }
      notifyListeners();
      return false;
    }
  }

  /// Вся история по проектам, открытый проект первым. Сюда же попадают
  /// разговоры, которые помнит только подключённый агент.
  Future<List<ChatGroup>> chatHistory() async {
    _saveChat();
    final all = await history.list();
    final known = {for (final c in all) ?c.sessionId, ...?(settings.json('agentHidden') as List?)};
    if (state == AgentState.ready) {
      try {
        for (final s in await sessions()) {
          if (!known.contains(s.id) && s.id != sessionId) all.add(_agentOnly(s.id, title: s.title, updated: s.updated ?? DateTime(2000)));
        }
      } on Object {
        // список агента — дополнение, без него история всё равно видна
      }
    }
    // агент открыл проект из разговора вне проекта: первым всё равно проект
    final here = _editor == null ? _project : projectKeyOf(_editor!.path);
    return groupChats(all, current: here, titles: {
        for (final e in (projectTitles?.call() ?? const <String, String>{}).entries) projectKeyOf(e.key): e.value,
        if (_editor case final e?) here: e.doc.name,
      });
  }

  /// Разговор для чтения; null — записи нет.
  Future<List<AgentItem>?> readChat(SavedChat chat) async {
    final r = await history.load(chat.id);
    return r == null ? null : itemsOfSaved(r.$1, r.$2, 'bluesketch');
  }

  bool _holds(SavedChat c) => c.sessionId != null && state == AgentState.ready && c.agentId == _active?.id;

  /// null — получилось; иначе текст ошибки.
  Future<String?> renameChat(SavedChat chat, String title) async {
    final open = [?_head, ?_log?.head].where((h) => h.id == chat.id).firstOrNull;
    if (open != null) {
      // открытый разговор запишется вместе с названием
      open
        ..title = title
        ..named = true;
      if (identical(open, _head)) {
        _dirty = true;
        _saveChat();
      } else {
        await history.save(open, _log!.chat.exportHistory());
      }
    } else if (chat.stored) {
      await history.rename(chat.id, title);
    }
    notifyListeners();
    if (_holds(chat) && _client!.canSetTitle) {
      final e = await renameSession(chat.sessionId!, title);
      if (!chat.stored) return e;
    }
    return history.error;
  }

  /// Удалить разговор из истории и, если можно, у агента.
  Future<String?> deleteChat(SavedChat chat) async {
    // открытый разговор уже мог записаться под этим номером
    if (chat.id == currentChatId) await newChat();
    if (chat.id == currentChatId) return 'Сейчас удалить нельзя: агент занят';
    await history.delete(chat.id);
    final id = chat.sessionId;
    if (id != null) {
      // агент хранит свою копию: больше её не показываем
      settings.setJson('agentHidden', [...?(settings.json('agentHidden') as List?), id]);
      if (_holds(chat) && _client!.canDelete) await deleteSession(id);
    }
    notifyListeners();
    return history.error;
  }

  Future<String?> renameSession(String id, String title) async {
    try {
      final t = await _client?.setTitle(id, title);
      if (id == sessionId && t != null) sessionTitle = cleanLabel(t);
      notifyListeners();
      return null;
    } on RpcError catch (e) {
      return e.text;
    }
  }

  Future<String?> deleteSession(String id) async {
    try {
      if (id == sessionId) await newChat();
      await _client?.deleteSession(id);
      return null;
    } on RpcError catch (e) {
      return e.text;
    }
  }

  Future<String?> setOption(Json option, Object value) async {
    final c = _client;
    final id = sessionId;
    if (c == null || id == null) return null;
    try {
      final r = await c.setConfigOption(id, '${option['id']}', value);
      if (r.isNotEmpty) options = r;
      notifyListeners();
      return null;
    } on RpcError catch (e) {
      return e.text;
    }
  }

  Future<String?> setMode(String mode) async {
    final c = _client;
    final id = sessionId;
    if (c == null || id == null) return null;
    try {
      await c.setMode(id, mode);
      modeId = mode;
      notifyListeners();
      return null;
    } on RpcError catch (e) {
      return e.text;
    }
  }

  // ---- сообщение -----------------------------------------------------------

  /// Что открыто и выбрано в редакторе: по этому агент понимает «это ребро».
  String contextText() {
    final e = _editor;
    if (e == null) return atHome ? '$kContextMark\nПроект не открыт: пользователь в списке проектов' : '';
    final refs = [for (final p in e.highlighted) p.ref];
    final sk = e.session;
    return [
      kContextMark,
      'Проект: ${e.doc.name}',
      if (atHome && !_created.contains(projectKeyOf(e.path))) 'Перед правкой этого проекта приложение спросит пользователя',
      if (sk != null) 'Открыт чертёж #${sk.featureId}',
      if (sk != null && e.selection.isNotEmpty) 'Выбрано в чертеже: ${e.selection.map((i) => '#$i').join(', ')}',
      if (sk == null && refs.isNotEmpty) 'Выбрано на модели: ${refs.take(50).join(', ')}',
      if (e.inOperation) 'Пользователь настраивает операцию: правки модели сейчас недоступны',
    ].join('\n');
  }

  /// Число выбранных элементов (подсказка у поля ввода).
  int get selectedCount {
    final e = _editor;
    return e == null ? 0 : (e.session != null ? e.selection.length : e.highlighted.length);
  }

  /// Картинка текущего вида: чертёж или модель с той же стороны.
  Future<Uint8List?> captureView(Camera? camera) async {
    final e = _editor;
    if (e == null) return null;
    final sk = e.session;
    if (sk != null) {
      return renderSketchPng(sk.snapshot, sk.profiles(), sk.dimensions(), title: 'Чертёж #${sk.featureId}');
    }
    if (!has3d) return null;
    final s = e.doc.acquireScene();
    try {
      final b = cameraBasis(camera ?? Camera.iso);
      final (png, _) = await renderModelPng(s, {
        'dir': b.toViewer,
        'up': b.up,
      }, highlight: {for (final p in e.highlighted) p.ref});
      return png;
    } finally {
      s.release();
    }
  }

  Future<void> send(String text, {List<Uint8List> images = const []}) async {
    if (running || (text.trim().isEmpty && images.isEmpty)) return;
    await connect();
    final c = _client;
    final id = sessionId;
    if (c == null || id == null || state != AgentState.ready) return;
    final gen = _generation;
    final msg = MessageItem(AgentRole.user);
    if (text.trim().isNotEmpty) msg.parts.add(TextContent(text));
    for (final i in images) {
      msg.parts.add(ImageContent(i));
    }
    items.add(msg);
    running = true;
    _stopping = false;
    _head?.updated = DateTime.now();
    _dirty = true;
    _saveChat();
    notifyListeners();
    final past = _handoff;
    final ctx = contextText();
    try {
      final stop = await c.prompt(id, [
        if (text.trim().isNotEmpty) {'type': 'text', 'text': text},
        if (c.promptImages)
          for (final i in images) {'type': 'image', 'mimeType': imageMime(i), 'data': base64Encode(i)},
        for (final (uri, s) in [
          if (past != null) (kTranscriptUri, '$kTranscriptMark\n$past'),
          if (ctx.isNotEmpty) (kContextUri, ctx),
        ])
          c.promptEmbedded
              ? {
                  'type': 'resource',
                  'resource': {'uri': uri, 'mimeType': 'text/plain', 'text': s},
                }
              : {'type': 'text', 'text': s},
      ]);
      if (gen != _generation) return;
      _handoff = null;
      final note = switch (stop) {
        'max_tokens' => 'Ответ оборван: кончился лимит токенов.',
        'max_turn_requests' => 'Агент остановился: слишком много шагов за раз. Напишите «продолжай».',
        'refusal' => 'Агент отказался отвечать на этот запрос.',
        'cancelled' => 'Остановлено.',
        _ => null,
      };
      if (note != null) items.add(NoticeItem(note, severity: stop == 'cancelled' ? 'info' : 'warning'));
    } on RpcError catch (e) {
      if (gen != _generation) return;
      if (e.code == RpcError.authRequired) {
        state = AgentState.needAuth;
      } else if (_client != null) {
        items.add(NoticeItem('Агент сообщил об ошибке', severity: 'error', detail: e.text));
      }
    } finally {
      if (gen == _generation) {
        running = _stopping = false;
        _endTurn();
        _dropAsks();
        for (final t in _tool.values) {
          if (t.running) t.status = 'failed';
        }
        _head?.updated = DateTime.now();
        _dirty = true;
        _saveChat();
        notifyListeners();
      }
    }
  }

  /// Остановить ответ: запросы разрешений закрываются как отменённые.
  Future<void> stop() async {
    final id = sessionId;
    if (!running || id == null) return;
    _stopping = true;
    _client?.cancel(id);
    _dropAsks();
    notifyListeners();
    // агент обязан ответить cancelled; ждём, чтобы не смешать ответы
    for (var i = 0; i < 100 && running && _stopping; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  // ---- поток обновлений ----------------------------------------------------

  static bool _isContext(Json b) =>
      const [kContextUri, kTranscriptUri].contains(asJson(b['resource'])['uri']) ||
      (b['type'] == 'text' && const [kContextMark, kTranscriptMark].any('${b['text']}'.startsWith));

  void _chunk(AgentRole role, Json u) {
    final b = asJson(u['content']);
    // свой текст уже показан; эхо нужно только при загрузке истории
    if (role == AgentRole.user && (!_loading || _isContext(b))) return;
    final mid = u['messageId'] as String?;
    var last = items.lastOrNull;
    if (last is! MessageItem || last.role != role || (mid != null && last.messageId != null && mid != last.messageId)) {
      items.add(last = MessageItem(role, messageId: mid));
    }
    last.add(b);
  }

  @override
  void onSessionUpdate(String id, Json u) {
    if (id != sessionId) return;
    switch (u['sessionUpdate']) {
      case 'user_message_chunk':
        _chunk(AgentRole.user, u);
      case 'agent_message_chunk':
        _chunk(AgentRole.agent, u);
      case 'agent_thought_chunk':
        _chunk(AgentRole.thought, u);
      case 'tool_call' || 'tool_call_update':
        _toolOf(u).update(u);
      case 'plan':
        _plan('').entries = PlanItem.parse(u['entries']);
      case 'plan_update':
        final p = asJson(u['plan']);
        final item = _plan('${p['planId'] ?? ''}');
        p['type'] == 'markdown' ? item.markdown = '${p['content'] ?? ''}' : item.entries = PlanItem.parse(p['entries']);
      case 'plan_removed':
        items.removeWhere((i) => i is PlanItem && i.id == '${u['planId']}');
      case 'available_commands_update':
        commands = asJsonList(u['availableCommands']);
      case 'current_mode_update':
        modeId = '${u['currentModeId'] ?? u['modeId']}';
      case 'config_option_update':
        options = asJsonList(u['configOptions']);
      case 'session_info_update':
        if (u.containsKey('title')) sessionTitle = cleanLabel(u['title']);
      case 'usage_update':
        usedTokens = (u['used'] as num?)?.toInt();
        contextSize = (u['size'] as num?)?.toInt();
        final c = asJson(u['cost']);
        if (c['amount'] is num) cost = '${(c['amount']! as num).toStringAsFixed(2)} ${c['currency'] ?? ''}'.trim();
      case 'notice':
        items.add(
          NoticeItem(
            cleanLabel(u['title']),
            severity: '${u['severity'] ?? 'info'}',
            detail: cleanLabel(u['description']),
          ),
        );
      case 'compaction_update':
        final cid = '${u['compactionId']}';
        var n = items.whereType<NoticeItem>().where((i) => i.id == cid).firstOrNull;
        if (n == null) items.add(n = NoticeItem('', id: cid));
        n.text = switch (u['status']) {
          'completed' => 'Начало разговора сжато, чтобы освободить место',
          'failed' => 'Сжать разговор не удалось',
          _ => 'Сжимаю начало разговора…',
        };
        if (u['error'] != null) n.detail = cleanLabel(asJson(u['error'])['message'] ?? u['error']);
      default:
        return; // неизвестные обновления протокол велит пропускать
    }
    if (!_loading) _changed();
    _touch();
  }

  ToolItem _toolOf(Json u) {
    final id = '${u['toolCallId']}';
    final old = _tool[id];
    if (old != null) return old;
    final t = _tool[id] = ToolItem(id);
    items.add(t);
    return t;
  }

  PlanItem _plan(String id) {
    final old = items.whereType<PlanItem>().where((p) => p.id == id).firstOrNull;
    if (old != null) return old;
    final p = PlanItem(id);
    items.add(p);
    return p;
  }

  // ---- разрешения ----------------------------------------------------------

  void _dropAsks() {
    for (final a in [...asks]) {
      switch (a) {
        case PermissionAsk():
          a.reply(null);
        case FormAsk():
          a.cancel();
        case UrlAsk():
          a.reply('cancel');
      }
    }
    asks.clear();
  }

  Future<T> _ask<T>(AgentAsk a, Future<T> answer, RpcCall? call, void Function() cancel) async {
    asks.add(a);
    notifyListeners();
    unawaited(call?.cancelled.then((_) => cancel()));
    try {
      return await answer;
    } finally {
      asks.remove(a);
      if (!_disposed) notifyListeners();
    }
  }

  static final _modelTool = RegExp(r'^(?:mcp__)?bluesketch(?:__|[./: ])(\w+)$');

  bool _isModelTool(ToolItem t) {
    final m = _modelTool.firstMatch(t.name);
    return m != null && _talk.tools.any((x) => x.name == m[1]);
  }

  static String _detail(ToolItem t) {
    final raw = asJson(t.rawInput);
    final cmd = raw['command'];
    if (cmd is String) return cleanLabel(cmd);
    if (cmd is List) return cleanLabel(cmd.join(' '));
    for (final c in t.content) {
      if (c is DiffContent) return c.path;
    }
    if (t.locations.isNotEmpty) return t.locations.join('\n');
    if (raw.isEmpty) return '';
    final s = const JsonEncoder.withIndent('  ').convert(raw);
    return cleanLabel(s.length > 4000 ? '${s.substring(0, 4000)}\n… ещё ${s.length - 4000} символов' : s);
  }

  /// Команды, которые пользователь только что разрешил по просьбе агента:
  /// тот же запуск через terminal/create второй раз не спрашиваем.
  final _approvedCommands = <String>[];

  /// Команды, разрешённые до конца сеанса.
  final _allowedCommands = <String>{};

  @override
  Future<Json> requestPermission(Json p, RpcCall call) async {
    const cancelled = {
      'outcome': {'outcome': 'cancelled'},
    };
    if (p['sessionId'] != sessionId || _stopping) return cancelled;
    final u = asJson(p['toolCall']);
    final t = _toolOf(u)..update(u);
    _touch();
    final opts = [
      for (final o in asJsonList(p['options']))
        AskOption('${o['optionId']}', cleanLabel(o['name']), '${o['kind'] ?? 'allow_once'}'),
    ];
    String? id;
    // вне проекта приложение само спрашивает перед правкой, см. [_allowEdit]
    if ((atHome || autoApproveModel) && _isModelTool(t)) {
      id = opts.where((o) => o.kind == 'allow_once').firstOrNull?.id;
    }
    if (id == null) {
      final a = PermissionAsk(sessionId, t.title.isEmpty ? t.name : t.title, opts, detail: _detail(t), tool: t);
      id = await _ask(a, a.answer, call, () => a.reply(null));
    }
    if (id == null) return cancelled;
    if (opts.any((o) => o.id == id && o.allow) && asJson(t.rawInput)['command'] is String) {
      _approvedCommands.add('${asJson(t.rawInput)['command']}');
    }
    return {
      'outcome': {'outcome': 'selected', 'optionId': id},
    };
  }

  /// Вопрос самого BlueSketch (файл вне папки, команда).
  Future<String?> _confirm(String title, String detail, {bool session = false, RpcCall? call}) {
    final a = PermissionAsk(sessionId, title, [
      const AskOption('once', 'Разрешить', 'allow_once'),
      if (session) const AskOption('always', 'Разрешать в этом разговоре', 'allow_always'),
      const AskOption('no', 'Отклонить', 'reject_once'),
    ], detail: cleanLabel(detail));
    return _ask(a, a.answer, call, () => a.reply(null));
  }

  // ---- файлы ---------------------------------------------------------------

  void _checkSession(Json p) {
    if (_active?.kind != AgentKind.local) throw const RpcError(RpcError.methodNotFound, 'Файлы недоступны');
    if (p['sessionId'] != sessionId) throw const RpcError(RpcError.invalidParams, 'Нет такого сеанса');
  }

  /// Настоящий путь (ссылки раскрыты) и лежит ли он в папке агента.
  Future<(String, bool)> _resolve(Object? path, [String? folder]) async {
    final raw = '$path';
    final f = File(raw);
    if (path is! String || !f.isAbsolute) throw const RpcError(RpcError.invalidParams, 'Нужен полный путь');
    // существующая часть пути раскрывается, остаток добавляется
    var dir = f.absolute.uri.normalizePath().toFilePath();
    final rest = <String>[];
    while (await FileSystemEntity.type(dir) == FileSystemEntityType.notFound) {
      final parent = File(dir).parent.path;
      if (parent == dir) break;
      rest.insert(0, dir.substring(parent.length).replaceAll(RegExp(r'^[\\/]+'), ''));
      dir = parent;
    }
    var real = dir;
    if (await FileSystemEntity.type(dir) != FileSystemEntityType.notFound) {
      real = await File(dir).resolveSymbolicLinks();
    }
    for (final r in rest) {
      real = real.endsWith(Platform.pathSeparator) ? '$real$r' : '$real${Platform.pathSeparator}$r';
    }
    final root = await Directory(folder ?? _cwd).resolveSymbolicLinks();
    String norm(String s) => Platform.isWindows ? s.toLowerCase() : s;
    return (real, norm(real).startsWith(norm('$root${Platform.pathSeparator}')));
  }

  static const _maxFile = 16 << 20;

  @override
  Future<Uint8List> readPicture(String path) async {
    if (path == kAttachedPicture) {
      final own = _chat != null
          ? _chat!.messages.reversed.expand((m) => m.images.reversed)
          : items.reversed.whereType<MessageItem>().where((m) => m.role == AgentRole.user).expand((m) => m.parts.reversed).whereType<ImageContent>().map((c) => c.bytes);
      return own.firstOrNull ?? (throw StateError('В этом разговоре нет приложенной картинки'));
    }
    // модель правят и без сеанса агента, тогда папка — та, куда он сохраняет
    final folder = (await _dir()).path;
    final (real, inside) = await _resolve(File(path).isAbsolute ? path : '$folder${Platform.pathSeparator}$path', folder);
    if (!inside && !{'once', 'always'}.contains(await _confirm('Агент хочет открыть картинку', real))) {
      throw StateError('Пользователь не разрешил открыть файл');
    }
    final f = File(real);
    if (!await f.exists()) throw StateError('Нет файла $real');
    if (await f.length() > 64 << 20) throw StateError('Файл больше 64 МБ');
    return f.readAsBytes();
  }

  @override
  Future<Json> readTextFile(Json p) async {
    _checkSession(p);
    final (path, inside) = await _resolve(p['path']);
    if (!inside && !{'once', 'always'}.contains(await _confirm('Агент хочет прочитать файл', path))) {
      throw const RpcError(RpcError.internal, 'Пользователь не разрешил чтение');
    }
    final f = File(path);
    if (!await f.exists()) throw RpcError(RpcError.notFound, 'Нет файла $path');
    if (await f.length() > _maxFile) throw const RpcError(RpcError.internal, 'Файл больше 16 МБ');
    var text = utf8.decode(await f.readAsBytes(), allowMalformed: true);
    final from = (p['line'] as num?)?.toInt() ?? 1, limit = (p['limit'] as num?)?.toInt();
    if (from > 1 || limit != null) {
      final lines = text.split('\n');
      final a = (from - 1).clamp(0, lines.length);
      text = lines.sublist(a, limit == null ? lines.length : (a + limit).clamp(a, lines.length)).join('\n');
    }
    return {'content': text};
  }

  @override
  Future<Json> writeTextFile(Json p) async {
    _checkSession(p);
    final (path, inside) = await _resolve(p['path']);
    // папки с точкой (.claude, .git, .vscode) меняют поведение программ
    final root = await Directory(_cwd).resolveSymbolicLinks();
    final hidden = inside && path.substring(root.length).split(RegExp(r'[\\/]')).any((s) => s.startsWith('.'));
    if ((!inside || hidden) && await _confirm('Агент хочет записать файл', path) != 'once') {
      throw const RpcError(RpcError.internal, 'Пользователь не разрешил запись');
    }
    final f = File(path);
    await f.parent.create(recursive: true);
    await f.writeAsString('${p['content'] ?? ''}', flush: true);
    return {};
  }

  // ---- терминал ------------------------------------------------------------

  @override
  Future<Json> terminalCreate(Json p, RpcCall call) async {
    _checkSession(p);
    final command = '${p['command'] ?? ''}';
    if (command.isEmpty) throw const RpcError(RpcError.invalidParams, 'Нет команды');
    final args = [for (final a in (p['args'] as List? ?? const [])) '$a'];
    final env = {for (final e in asJsonList(p['env'])) '${e['name']}': '${e['value']}'};
    final cwd = p['cwd'] as String? ?? _cwd;
    if (!await Directory(cwd).exists()) throw RpcError(RpcError.invalidParams, 'Нет папки $cwd');
    final line = [command, ...args.map((a) => a.contains(RegExp(r'[\s"]')) ? jsonEncode(a) : a)].join(' ');
    final key = '$cwd\n${env.entries.map((e) => '${e.key}=${e.value}').join('\n')}\n$line';
    if (!_approvedCommands.remove(line) && !_allowedCommands.contains(key)) {
      final a = await _confirm(
        'Агент хочет выполнить команду',
        [line, 'Папка: $cwd', for (final e in env.entries) '${e.key}=${e.value}'].join('\n'),
        session: true,
        call: call,
      );
      if (a == 'always') _allowedCommands.add(key);
      if (a != 'once' && a != 'always') throw const RpcError(RpcError.internal, 'Пользователь отклонил команду');
    }
    final t = await terminals.create(
      command: command,
      args: args,
      env: env,
      cwd: cwd,
      limit: (p['outputByteLimit'] as num?)?.toInt(),
    );
    return {'terminalId': t.id};
  }

  @override
  Future<Json> terminalOutput(Json p) async => terminals.output(p['terminalId']);
  @override
  Future<Json> terminalWaitForExit(Json p, RpcCall call) => terminals.wait(p['terminalId'], call);
  @override
  Future<Json> terminalKill(Json p) async {
    await terminals.kill(p['terminalId']);
    return {};
  }

  @override
  Future<Json> terminalRelease(Json p) async {
    await terminals.release(p['terminalId']);
    return {};
  }

  // ---- вопросы агента ------------------------------------------------------

  @override
  Future<Json> createElicitation(Json p, RpcCall call) async {
    final sid = p['sessionId'] as String?;
    if (sid != null && sid != sessionId) return {'action': 'cancel'};
    final msg = cleanLabel(p['message']);
    if (p['mode'] == 'url') {
      final u = Uri.tryParse('${p['url']}');
      if (u == null || !(u.isScheme('https') || u.isScheme('http')) || u.host.isEmpty) {
        throw const RpcError(RpcError.invalidParams, 'Плохой адрес');
      }
      final a = UrlAsk(sid, msg, u, '${p['elicitationId'] ?? ''}');
      return _ask(a, a.answer, call, () => a.reply('cancel'));
    }
    final a = FormAsk(sid, msg, asJson(p['requestedSchema']));
    return _ask(a, a.answer, call, a.cancel);
  }

  @override
  void onElicitationComplete(String id) {
    for (final a in asks.whereType<UrlAsk>().toList()) {
      if (a.id == id) a.reply('accept');
    }
  }

  /// MCP-сообщение, пришедшее через мост на ПК.
  @override
  Future<Json> mcpMessage(Json p) async {
    if (!_bridge) throw const RpcError(RpcError.methodNotFound, 'Не поддерживается');
    return {'message': await _talk.handle(asJson(p['message']))};
  }

  @override
  void dispose() {
    _dropChat();
    unawaited(disconnect());
    _disposed = true;
    _tick?.cancel();
    super.dispose();
  }
}

/// Запустить программу в отдельном окне консоли и дождаться её (вход в
/// аккаунт агента). Аргументы проходят через cmd, поэтому спецсимволы
/// оболочки не допускаются.
Future<int> runInConsole(
  String exe,
  List<String> args, {
  required Map<String, String> env,
  required String cwd,
}) async {
  if (!Platform.isWindows) throw StateError('Вход в терминале доступен только на Windows');
  if ([exe, ...args].any((s) => RegExp(r'[&|<>^%!"\r\n]').hasMatch(s))) {
    throw StateError('Команда входа содержит недопустимые символы');
  }
  final p = await Process.start(
    'cmd',
    ['/d', '/c', 'start', '', '/wait', exe, ...args],
    workingDirectory: cwd,
    environment: env,
  );
  unawaited(p.stdout.drain<void>());
  unawaited(p.stderr.drain<void>());
  return p.exitCode;
}
