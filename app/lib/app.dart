import 'dart:io';
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:glass_ui/glass_ui.dart' show MagneticPointerHost;
import 'package:material_ui/material_ui.dart';

import 'agent/agent_bridge.dart';
import 'agent/agent_controller.dart';
import 'agent/agent_settings.dart' show agentBridge;
import 'agent/app_control.dart';
import 'agent/mcp_server.dart';
import 'agent/window_shot.dart';
import 'cloud/cloud_sync.dart';
import 'core/core_api.dart';
import 'core/mock_core.dart';
import 'editor/editor_screen.dart';
import 'export/blueprint_export.dart';
import 'export/export_screen.dart';
import 'export/model_thumbnail.dart';
import 'projects/project_library.dart';
import 'projects/project_route.dart';
import 'projects/projects_screen.dart';
import 'state/app_settings.dart';
import 'state/editor_controller.dart';
import 'theme/app_theme.dart';
import 'theme/palette.dart';
import 'widgets/glass.dart';
import 'widgets/bs_icons.dart';

class BlueSketchApp extends StatelessWidget {
  const BlueSketchApp({
    super.key,
    required this.core,
    required this.settings,
    required this.library,
  });

  final BlueSketchCore core;
  final AppSettings settings;
  final ProjectLibrary library;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) => MaterialApp(
        title: 'BlueSketch',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(BsPalette.light),
        darkTheme: buildTheme(BsPalette.dark),
        themeMode: settings.themeMode,
        // без stretch-overscroll (меняет прозрачность стекла); мышь, тачпад
        // и стилус прокручивают списки (Tier 3 Mouse_Trackpad_Basic)
        scrollBehavior: const _AppScrollBehavior(),
        builder: (context, child) {
          Widget content = MockCore.fallbackReason == null
              ? child!
              : _CoreMissingBanner(
                  reason: MockCore.fallbackReason!,
                  child: child!,
                );
          // Общий снимок подложки для grouped-блюра (гайд 3.4): на Android
          // группировка даёт артефакт (свечение красит все стёкла), поэтому
          // там GlassBackdrop использует обычные BackdropFilter.
          if (defaultTargetPlatform != TargetPlatform.android) {
            content = BackdropGroup(child: content);
          }
          return GlassScope(
            palette: GlassPalette.of(context),
            light: settings.lightMode,
            // блики на кромках кнопок поворачиваются к пальцу и курсору
            child: MagneticPointerHost(
              child: WindowShotRoot(child: content),
            ),
          );
        },
        home: AppShell(core: core, settings: settings, library: library),
      ),
    );
  }
}

class _AppScrollBehavior extends MaterialScrollBehavior {
  const _AppScrollBehavior();
  @override
  Set<PointerDeviceKind> get dragDevices => {
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.trackpad,
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
  };
  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => child;
  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      const ClampingScrollPhysics();
}

/// Корень: проекты ⇄ редактор ⇄ экспорт. Состояние редактора — в
/// контроллере выше дерева (переживает поворот и смену размера).
class AppShell extends StatefulWidget {
  const AppShell({
    super.key,
    required this.core,
    required this.settings,
    required this.library,
  });
  final BlueSketchCore core;
  final AppSettings settings;
  final ProjectLibrary library;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell>
    with WidgetsBindingObserver
    implements AppControlHost {
  EditorController? _editor;
  late final CloudSync _cloud;
  late final Timer _cloudTimer;
  bool _foreground = true;
  late final AgentController _agent;
  late final AgentBridge _bridge;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _cloud = CloudSync(settings: widget.settings, library: widget.library);
    CloudSync.instance = _cloud;
    _cloud.addListener(_onCloud);
    // правки с других устройств приходят и тогда, когда окно не трогают
    _cloudTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (_foreground) _cloud.syncNow(silent: true);
    });
    _agent = AgentController(
      settings: widget.settings,
      core: widget.core,
      projectTitles: () => {
        for (final e in widget.library.entries) e.path: e.info.name,
      },
      app: this,
    );
    _bridge = AgentBridge(
      settings: widget.settings,
      agent: () => _agent.bridgeAgent,
      workspace: (slug) => agentWorkspace('tablet-$slug', slug),
    );
    agentBridge = _bridge;
    if (_bridge.enabled) _bridge.start();
    if (AppControl.supported) {
      final m = _agent.modelTools;
      final control = AppControl.instance = AppControl(
        settings: widget.settings,
        endpoint: McpEndpoint(
          tools: [...appTools(this), ...m.tools],
          instructions: m.instructions,
          errorText: m.errorText,
        ),
      );
      if (control.enabled) control.start();
    }
    // облако подключено — сначала забираем проекты оттуда
    widget.library.refresh().then((_) => _cloud.syncNow());
    if (!widget.settings.lightModeMeasured) _measureFrames();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cloudTimer.cancel();
    _cloud.removeListener(_onCloud);
    agentBridge = null;
    AppControl.instance?.dispose();
    AppControl.instance = null;
    _bridge.dispose();
    _agent.dispose();
    super.dispose();
  }

  /// Уход в фон: автосохранение. inactive (другое окно в фокусе) не
  /// останавливает работу (Tier 3 Multi-Resume).
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _foreground = false;
      final e = _editor;
      if (e != null) e.save().then((_) => _cloud.pushFile(e.path));
    } else if (state == AppLifecycleState.resumed) {
      _foreground = true;
      _cloud.syncNow(silent: _editor != null);
    }
  }

  // ---- сообщения синхронизации --------------------------------------------

  /// Версия из облака, о которой уже сказали.
  String? _toldEtag;

  void _onCloud() {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    for (final n in _cloud.takeNotices()) {
      messenger.showSnackBar(
        SnackBar(content: Text(n), duration: const Duration(seconds: 10)),
      );
    }
    final o = _cloud.outdated;
    final e = _editor;
    if (o == null || e == null || o.etag == _toldEtag) return;
    if (e.path.split(RegExp(r'[\\/]')).last != o.name) return;
    _toldEtag = o.etag;
    messenger.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 20),
        content: Text(
          o.conflict
              ? 'Этот проект правили и на другом устройстве. При закрытии сохранятся обе версии.'
              : 'На другом устройстве есть новая версия этого проекта.',
        ),
        action: SnackBarAction(
          label: o.conflict ? 'Сохранить обе' : 'Обновить',
          onPressed: () => _reopen(e),
        ),
      ),
    );
  }

  /// Закрыть проект, забрать его версию из облака и открыть снова.
  Future<void> _reopen(EditorController e) async {
    if (!identical(_editor, e)) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await closeProject();
      await _cloud.syncNow();
      if (mounted && _editor == null) await openProject(e.path);
    } on StateError catch (x) {
      messenger.showSnackBar(SnackBar(content: Text(x.message)));
    } on CoreException catch (x) {
      messenger.showSnackBar(
        SnackBar(content: Text('Не удалось открыть: ${x.message}')),
      );
    }
  }

  /// Открыть файл проекта. Синхронизация не меняет его, пока редактор не
  /// закрыт: [CloudSync.release] вызывает [_openEditor].
  Future<CoreDocument> _read(String path) async {
    _cloud.hold(path);
    try {
      return (await widget.core.open(path)).$1;
    } on Object {
      _cloud.release(path);
      rethrow;
    }
  }

  /// Лёгкий режим включается сам: 1,5 с меряем кадр; дольше 12 мс — включаем.
  void _measureFrames() {
    final times = <int>[];
    void cb(List<FrameTiming> t) {
      for (final f in t) {
        times.add(f.totalSpan.inMicroseconds);
      }
    }

    SchedulerBinding.instance.addTimingsCallback(cb);
    Future.delayed(const Duration(milliseconds: 1500), () {
      SchedulerBinding.instance.removeTimingsCallback(cb);
      if (times.length < 5) return; // мало кадров — нечего мерить
      times.sort();
      final p90 =
          times[(times.length * 0.9).floor().clamp(0, times.length - 1)];
      widget.settings.lightModeAuto = p90 > 12000;
      widget.settings.markLightModeMeasured();
    });
  }

  /// Последнее превью каждого открытого проекта и камера к нему.
  final _thumbs = <String, (Uint8List, ThumbMeta?)>{};
  final _cards = CardRects();

  /// Подпись геометрии превью, которое уже лежит в файле проекта.
  final _fileThumbSig = <String, String?>{};

  Future<void> _thumbnail(EditorController c) async {
    // есть тела — изометрия модели линиями; иначе — синька чертежа
    if (c.bodyCount > 0) {
      // скрытые линии большой модели строятся секунды: превью меняется,
      // только если изменилась сама геометрия
      final sig = modelSignature(c.scene);
      if (sig != null &&
          (sig == _thumbs[c.path]?.$2?.sig ||
              (_thumbs[c.path] == null && sig == _fileThumbSig[c.path]))) {
        return;
      }
      final r = await renderModelThumbnail(c.doc, sig: sig);
      if (r != null) {
        c.doc.setThumbnailPng(r.$1);
        _thumbs[c.path] = (r.$1, r.$2);
        return;
      }
    }
    final id = c.session?.featureId ?? c.lastSketchId;
    if (id == 0) return;
    final sk = c.session != null ? c.sketch : c.doc.sketchSnapshot(id);
    final dims = c.session != null
        ? c.dimensionTexts
        : c.doc.sketchDimensions(id);
    final png = await renderThumbnailPng(sk, dims);
    if (png != null) {
      c.doc.setThumbnailPng(png);
      _thumbs[c.path] = (png, null);
    }
  }

  // ---- управление снаружи (AppControlHost) --------------------------------

  Future<void> Function()? _closeEditor;

  @override
  Map<String, Object?>? currentProject() {
    final e = _editor;
    return e == null ? null : {'name': e.doc.name, 'path': projectKeyOf(e.path)};
  }

  @override
  Future<List<Map<String, Object?>>> listProjects() async {
    await widget.library.refresh();
    return [
      for (final e in widget.library.entries)
        {
          'name': e.info.name,
          'path': projectKeyOf(e.path),
          'modified': e.info.modified.toIso8601String().substring(0, 16),
          'has_3d': e.info.has3d,
        },
    ];
  }

  /// Проект библиотеки по пути (в любом написании) или имени; null — такого нет.
  Future<ProjectEntry?> _find(String nameOrPath) async {
    await widget.library.refresh();
    final all = widget.library.entries;
    var hits = all.where((e) => e.path == nameOrPath).toList();
    if (hits.isEmpty) {
      hits = all.where((e) => e.info.name == nameOrPath).toList();
    }
    // путь записан иначе, чем в списке: без этого open_project принял бы
    // проект за чужой файл и сделал его копию
    if (hits.isEmpty && nameOrPath.contains(RegExp(r'[\\/]'))) {
      hits = all.where((e) => sameProjectFile(e.path, nameOrPath)).toList();
    }
    if (hits.length > 1) {
      throw StateError(
        'Проектов с таким именем несколько, укажите path из list_projects',
      );
    }
    return hits.firstOrNull;
  }

  @override
  Future<List<int>?> projectPreview(String nameOrPath) async {
    final e = await _find(nameOrPath);
    if (e == null) throw StateError('Нет проекта «$nameOrPath»');
    return e.thumbnail;
  }

  @override
  Future<void> openProject(String nameOrPath) async {
    if (_editor?.path == nameOrPath) return;
    final hit = await _find(nameOrPath);
    if (hit != null) {
      final open = _editor;
      if (open != null && sameProjectFile(open.path, hit.path)) return;
      final doc = await _read(hit.path);
      await _swapEditor(doc, hit.path);
      return;
    }
    if (!nameOrPath.toLowerCase().endsWith('.bsk') ||
        !File(nameOrPath).existsSync()) {
      throw StateError('Нет проекта «$nameOrPath»');
    }
    final path = await widget.library.importBytes(
      await File(nameOrPath).readAsBytes(),
    );
    final doc = await _read(path);
    await _swapEditor(doc, path);
  }

  @override
  Future<void> newProject(String name) async {
    final n = name.trim();
    if (n.isEmpty) throw StateError('Пустое имя проекта');
    final doc = widget.core.newDocument(name: n);
    final path = widget.library.newPath();
    _cloud.hold(path);
    await _swapEditor(doc, path);
  }

  Future<void> _swapEditor(CoreDocument doc, String path) async {
    try {
      if (_editor != null) await closeProject();
    } on Object {
      doc.close();
      _cloud.release(path);
      rethrow;
    }
    if (!mounted) {
      _cloud.release(path);
      return doc.close();
    }
    // окна поверх списка проектов (настройки, экспорт) не мешают
    Navigator.of(context).popUntil((r) => r.isFirst);
    _openEditor(doc, path);
    await WidgetsBinding.instance.endOfFrame;
  }

  @override
  Future<void> closeProject() async {
    final e = _editor;
    if (e == null) throw StateError('Проект не открыт');
    if (e.inOperation) {
      throw StateError(
        'Пользователь сейчас настраивает операцию в BlueSketch: попросите закончить её (Готово или Отмена) и повторите.',
      );
    }
    await e.closeProject();
    await _closeEditor?.call();
    // контроллер освобождается, когда окно редактора закрылось
    for (var i = 0; i < 100 && identical(_editor, e); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  @override
  Future<void> saveProject() async {
    final e = _editor;
    if (e == null) throw StateError('Проект не открыт');
    await e.save(thumbnail: true);
    await _cloud.pushFile(e.path);
  }

  void _openEditor(
    CoreDocument doc,
    String path, {
    Rect? from,
    Uint8List? thumb,
    ProjectEntry? entry,
  }) {
    final c = EditorController(
      core: widget.core,
      doc: doc,
      path: path,
      onSave: _thumbnail,
    );
    c.startFirstSketch();
    _editor = c;
    _agent.attach(c);
    // проект открыл агент из списка проектов: разговор остаётся на экране
    final talking = _agent.atHome;
    // файл закрытого проекта снова доступен синхронизации, когда дописано
    // последнее сохранение
    var released = false;
    Future<void> closed() async {
      if (released) return;
      released = true;
      await c.pendingSave;
      _cloud.release(path);
      unawaited(_cloud.pushFile(path));
    }

    final meta = thumb == null ? null : ThumbMeta.fromPng(thumb);
    _fileThumbSig[path] = meta?.sig;
    late final ProjectRoute route;
    _closeEditor = () async {
      if (!mounted) return;
      final nav = Navigator.of(context);
      nav.popUntil((r) => r == route || r.isFirst);
      await closed();
      if (route.isCurrent) nav.pop();
    };
    Widget? face(ProjectEntry? e) =>
        e == null ? null : ProjectCardFace(e: e, showThumb: false);
    route = ProjectRoute(
      cardRect: from,
      thumbRect: from == null ? null : _cards.thumbRectOf(path),
      image: thumb,
      card: face(entry),
      builder: (context) => EditorScreen(
        controller: c,
        settings: widget.settings,
        agent: _agent,
        agentOpen: talking,
        introMeta: from != null ? meta : null,
        introDuration: ProjectRoute.duration,
        outroMeta: () => _thumbs[path]?.$2 ?? meta,
        onClose: () async {
          // сохранение идёт в фоне; сохранённый проект — в облако, карточка
          // обновится (окно закрывается сразу, не ждём)
          unawaited(closed().whenComplete(widget.library.refresh));
          // карточка могла переехать (свежие — первыми): ищем её заново
          await widget.library.refresh();
          await WidgetsBinding.instance.endOfFrame;
          route.cardRect = _cards.rectOf(path);
          route.thumbRect = _cards.thumbRectOf(path);
          route.card =
              face(
                widget.library.entries.where((x) => x.path == path).firstOrNull,
              ) ??
              route.card;
          route.image = _thumbs[path]?.$1 ?? route.image;
          if (context.mounted) Navigator.of(context).pop();
        },
        onExport: _export,
      ),
    );
    Navigator.of(context).push(route).then((_) {
      if (identical(_editor, c)) _editor = null;
      unawaited(closed());
      _agent.detach(c);
      // окно ещё уезжает и рисует документ: закрываем его после перехода
      route.completed.whenComplete(c.dispose);
      widget.library.refresh();
    });
  }

  void _export(EditorController c) {
    final id = c.session?.featureId ?? c.lastSketchId;
    if (id == 0) return;
    final sk = c.session != null ? c.sketch : c.doc.sketchSnapshot(id);
    final dims = c.session != null
        ? c.dimensionTexts
        : c.doc.sketchDimensions(id);
    final name =
        c.timeline.features.where((f) => f.id == id).firstOrNull?.name ??
        'Чертёж';
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ExportScreen(
          sketch: sk,
          dimensions: dims,
          projectName: c.doc.name,
          sketchName: name,
          lowMemory: widget.settings.lightMode,
          settings: widget.settings,
        ),
      ),
    );
  }

  void _new() {
    final doc = widget.core.newDocument(
      name: ProjectLibrary.defaultName(DateTime.now()),
    );
    final path = widget.library.newPath();
    _cloud.hold(path);
    _openEditor(doc, path);
  }

  Future<void> _open(ProjectEntry e, Rect? from) async {
    try {
      final doc = await _read(e.path);
      if (mounted)
        _openEditor(doc, e.path, from: from, thumb: e.thumbnail, entry: e);
    } on CoreException catch (x) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось открыть: ${x.message}')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => ProjectsScreen(
    library: widget.library,
    settings: widget.settings,
    agent: _agent,
    onNew: _new,
    onOpen: _open,
    cards: _cards,
  );
}

/// Ядро не загрузилось и работает заглушка (только чертёж и выдавливание,
/// без привязок и ограничений настоящего решателя). Без этой плашки такое
/// выглядит как поломка всего подряд, поэтому говорим прямо и с причиной.
class _CoreMissingBanner extends StatefulWidget {
  const _CoreMissingBanner({required this.reason, required this.child});
  final String reason;
  final Widget child;

  @override
  State<_CoreMissingBanner> createState() => _CoreMissingBannerState();
}

class _CoreMissingBannerState extends State<_CoreMissingBanner> {
  bool _hidden = false;

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    if (_hidden) {
      // свёрнутая метка остаётся, пока ядро не загружено: касание — подробности
      return Stack(
        children: [
          Positioned.fill(child: widget.child),
          Positioned(
            top: top + 14,
            left: 0,
            right: 0,
            child: Center(
              child: Material(
                key: const ValueKey('core-missing-chip'),
                color: const Color(0xFFB3261E),
                shape: const StadiumBorder(),
                child: InkWell(
                  customBorder: const StadiumBorder(),
                  onTap: () => setState(() => _hidden = false),
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.error_outline,
                          color: Colors.white,
                          size: 14,
                        ),
                        SizedBox(width: 6),
                        Text(
                          'Нет ядра',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }
    return Stack(
      children: [
        Positioned.fill(child: widget.child),
        Positioned(
          top: top + 4,
          left: 0,
          right: 0,
          child: Center(
            child: Material(
              key: const ValueKey('core-missing'),
              color: const Color(0xFFB3261E),
              borderRadius: BorderRadius.circular(12),
              elevation: 6,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 4, 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.error_outline,
                        color: Colors.white,
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Flexible(
                        child: Text(
                          'Ядро не загрузилось, работает демо-заглушка: ограничения, привязки, '
                          'операции и сохранение не настоящие. Причина: ${widget.reason}',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12.5,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Свернуть',
                        icon: const BsIconView(
                          BsIcons.close,
                          color: Colors.white,
                          size: 18,
                        ),
                        onPressed: () => setState(() => _hidden = true),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
