/// Управление приложением снаружи: Claude Code (или другой клиент MCP) на этом
/// же ПК видит и правит модель, открытую в окне BlueSketch.
///
/// Приложение слушает 127.0.0.1 со случайным портом и ключом и кладёт их в
/// `~/.bluesketch/control-<pid>.json` (окон может быть несколько); прокладка `mcp/bluesketch_app.mjs` читает файл.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../state/app_settings.dart';
import 'mcp_server.dart';

/// Что умеет само приложение, кроме правки модели.
abstract class AppControlHost {
  Future<List<Map<String, Object?>>> listProjects();
  Map<String, Object?>? currentProject();

  /// Картинка проекта из библиотеки (PNG); null — её ещё нет.
  Future<List<int>?> projectPreview(String nameOrPath);

  /// Имя или путь проекта из библиотеки либо внешний .bsk (копируется в неё).
  Future<void> openProject(String nameOrPath);
  Future<void> newProject(String name);
  Future<void> closeProject();
  Future<void> saveProject();
}

List<McpTool> appTools(AppControlHost h) => [
  McpTool(
    'list_projects',
    'Проекты в библиотеке BlueSketch (свежие первыми) и открытый сейчас проект.',
    const {},
    (_) async => McpResult({'open': h.currentProject(), 'projects': await h.listProjects()}),
    readOnly: true,
  ),
  McpTool(
    'project_preview',
    'Картинка проекта из списка, не открывая его: помогает найти нужный, когда по названию не понять.',
    const {
      'project': {'type': 'string', 'description': 'имя или путь из list_projects'},
    },
    (a) async {
      final png = await h.projectPreview('${a['project']}');
      return png == null ? const McpResult('У проекта ещё нет картинки') : McpResult('${a['project']}', images: [png]);
    },
    required: const ['project'],
    readOnly: true,
  ),
  McpTool(
    'open_project',
    'Открыть проект в окне BlueSketch. Открытый до этого сохраняется и закрывается. '
        'Внешний файл .bsk копируется в библиотеку, исходник не меняется.',
    const {
      'project': {'type': 'string', 'description': 'имя или путь из list_projects, либо путь к файлу .bsk'},
    },
    (a) async {
      await h.openProject('${a['project']}');
      return McpResult({'open': h.currentProject()});
    },
    required: const ['project'],
  ),
  McpTool(
    'new_project',
    'Создать пустой проект и открыть его. Открытый до этого сохраняется и закрывается.',
    const {
      'name': {'type': 'string'},
    },
    (a) async {
      await h.newProject('${a['name']}');
      return McpResult({'open': h.currentProject()});
    },
    required: const ['name'],
  ),
  McpTool('save_project', 'Сохранить открытый проект.', const {}, (_) async {
    await h.saveProject();
    return McpResult({'saved': h.currentProject()});
  }),
  McpTool('close_project', 'Сохранить и закрыть открытый проект.', const {}, (_) async {
    await h.closeProject();
    return const McpResult('Проект сохранён и закрыт');
  }),
];

class AppControl extends ChangeNotifier {
  AppControl({required this.settings, required this.endpoint, Directory? dir})
    : dir = dir ?? _defaultDir();

  static Directory _defaultDir() {
    final e = Platform.environment;
    return Directory(e['BLUESKETCH_CONTROL_DIR'] ?? '${e['USERPROFILE'] ?? e['HOME'] ?? '.'}/.bluesketch');
  }

  static AppControl? instance;
  static bool get supported => !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  final AppSettings settings;
  final McpEndpoint endpoint;
  final Directory dir;
  McpHttpServer? _http;
  String? error;
  Future<void> _work = Future.value();

  bool get enabled => settings.json('agentControl') != false;
  bool get running => _http != null;
  File get _file => File('${dir.path}/control-$pid.json');

  set enabled(bool v) {
    settings.setJson('agentControl', v);
    unawaited(v ? start() : stop());
  }

  Future<void> start() => _work = _work.then((_) async {
    if (_http != null) return;
    try {
      final h = _http = await McpHttpServer.start(endpoint.handle);
      await dir.create(recursive: true);
      await _file.writeAsString(jsonEncode({'url': h.url, 'token': h.token, 'pid': pid}), flush: true);
      error = null;
    } on Object catch (e) {
      await _http?.close();
      _http = null;
      error = '$e';
    }
    if (!_disposed) notifyListeners();
  });

  Future<void> stop() => _work = _work.then((_) async {
    final h = _http;
    _http = null;
    await h?.close();
    try {
      if (h != null) await _file.delete();
    } on Object {
      // файла нет
    }
    if (!_disposed) notifyListeners();
  });

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    unawaited(stop());
    super.dispose();
  }
}
