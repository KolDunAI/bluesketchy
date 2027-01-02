import 'copy_dialogs.dart';

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:material_ui/material_ui.dart';

import '../agent/agent_controller.dart';
import '../agent/agent_panel.dart';
import '../agent/view_tool.dart';
import '../canvas/blueprint_painter.dart';
import '../canvas/sketch_canvas.dart';
import '../core/core_api.dart';
import '../model/model_view.dart';
import '../settings/screen_calibration.dart';
import '../settings/settings_sheet.dart';
import '../export/save_file.dart';
import '../export/stl_dialog.dart';
import '../export/model_thumbnail.dart';
import '../state/app_settings.dart';
import '../state/editor_controller.dart';
import '../state/section_state.dart';
import '../picture/picture_dialog.dart';
import '../theme/palette.dart';
import '../widgets/glass.dart';
import '../widgets/glass_dialog.dart';
import '../widgets/numeric_pad.dart';
import 'array_panel.dart';
import 'paint_panel.dart';
import 'section_panel.dart';
import 'value_field.dart';
import 'browser.dart';
import '../drawing/drawing_screen.dart';
import 'commands.dart';
import 'model_text_dialog.dart';
import 'object_menu.dart';
import 'panels.dart';
import 'param_sliders.dart';
import 'timeline.dart';
import '../widgets/bs_icons.dart';

/// Редактор: холст на всё окно, панели поверх него (план UI, «Адаптивная
/// раскладка»). Решения — по реальному месту (LayoutBuilder), не по устройству.
class EditorScreen extends StatefulWidget {
  const EditorScreen({
    super.key,
    required this.controller,
    required this.settings,
    required this.onClose,
    required this.onExport,
    this.agent,
    this.agentOpen = false,
    this.introMeta,
    this.introDelay = Duration.zero,
    this.introDuration,
    this.outroMeta,
  });

  final EditorController controller;
  final AppSettings settings;

  /// Агент ACP; null — без панели агента.
  final AgentController? agent;

  /// Сразу показать панель агента: разговор начат ещё в списке проектов.
  final bool agentOpen;
  final VoidCallback onClose;

  /// Открытие из карточки: 3D начинает в позе превью (камера из PNG), а
  /// через [introDelay] (пока превью растворяется) летит туда, где проект
  /// закрыли.
  final ThumbMeta? introMeta;
  final Duration introDelay;

  /// Длительность полёта камеры при открытии и закрытии — та же, что у
  /// перехода карточка ⇄ экран, чтобы всё шло одновременно.
  final Duration? introDuration;

  /// Закрытие: камера превью, только что сохранённого (полёт обратно к
  /// картинке до того, как окно уменьшится в карточку).
  final ThumbMeta? Function()? outroMeta;
  final void Function(EditorController) onExport;

  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

class _CmdIntent extends Intent {
  const _CmdIntent(this.id, {this.plain = false});
  final String id;

  /// Однобуквенная команда: не работает в текстовых полях.
  final bool plain;
}

class _EditorScreenState extends State<EditorScreen>
    with SingleTickerProviderStateMixin
    implements EditorViewHost {
  EditorController get c => widget.controller;
  AppSettings get s => widget.settings;

  /// Режим отображения 3D (обычный / с невидимыми рёбрами / чертёж),
  /// запоминается между запусками.
  ModelDisplay get _display {
    final v = s.json('modelDisplay');
    return ModelDisplay.values.where((m) => m.name == v).firstOrNull ??
        ModelDisplay.shaded;
  }

  final _sketchView = ValueNotifier<ViewTransform?>(null);
  final _camera = ValueNotifier<Camera>(Camera.iso);

  /// Мышь/перо над окном — для увеличения кнопок правой панели.
  final _pointer = ValueNotifier<Offset?>(null);
  final _canvasKey = GlobalKey<SketchCanvasState>();
  final _modelKey = GlobalKey<ModelViewState>();
  final _canvasFocus = FocusNode(debugLabel: 'canvas');
  bool _editingDistance = false;

  /// Открытая вкладка браузера слева (null — закрыт).
  BrowserTab? _browser;

  /// Параметр, выражение которого правится на клавиатуре.
  Parameter? _editingParam;

  /// Панель агента слева, на месте браузера: открыто что-то одно.
  bool _agentOpen = false;

  void _toggleBrowser(BrowserTab tab) => setState(() {
    _browser = _browser == tab ? null : tab;
    if (_browser != null) _agentOpen = false;
  });

  void _toggleAgent() => setState(() {
    _agentOpen = !_agentOpen;
    if (_agentOpen) _browser = null;
    if (!_agentOpen) _canvasFocus.requestFocus();
  });
  late EditorCommands _cmds;

  /// Где открыть меню слайдеров: под шапкой, на телефоне — над полосой.
  Offset _slidersAt = Offset.zero;
  bool _slidersUp = false;
  double? _viewButtonsHeight;

  /// Высота окна разреза.
  double? _sectionHeight;

  /// Направление на зрителя.
  List<double> get _viewDir {
    final k = _camera.value, cp = math.cos(k.pitch);
    return [
      -math.sin(k.yaw) * cp,
      -math.cos(k.yaw) * cp,
      math.sin(k.pitch),
    ];
  }

  void _showSliders() => showSlidersMenu(
    context,
    c,
    at: _slidersAt,
    up: _slidersUp,
    onParams: () {
      if (_browser != BrowserTab.params) _toggleBrowser(BrowserTab.params);
    },
  );

  // текущая геометрия зон — для «показать всё» в свободную часть
  EdgeInsets _occupied = EdgeInsets.zero;
  double? _timelineHeight;
  double? _stripHeight;
  double? _opPanelHeight;

  @override
  void initState() {
    super.initState();
    EditorViewHost.current = this;
    _restoreView();
    if (widget.agentOpen && widget.agent != null) {
      _agentOpen = true;
      _browser = null;
    }
    if (widget.introMeta != null && c.mode == EditorMode.model) {
      _intro = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _playIntro());
    }
    c.addListener(_changed);
    s.addListener(_changed);
    // экран без калибровки — предложить откалибровать (или отложить)
    if (ScreenScale.autoOffer) {
      Future<void>.delayed(const Duration(seconds: 2), () {
        if (mounted) ScreenScale.offer(context, s);
      });
    }
    _lastMode = c.mode;
    _camAnim = AnimationController(vsync: this)
      ..addListener(() {
        final a = _camFrom, b = _camTo;
        if (a != null && b != null) {
          _camera.value = Camera.lerp(
            a,
            b,
            Curves.easeInOutCubic.transform(_camAnim.value),
          );
        }
      });
  }

  // --- переход чертёж ↔ модель: камера поворачивается к плоскости и обратно
  late final AnimationController _camAnim;
  Camera? _camFrom, _camTo;
  late EditorMode _lastMode;
  Camera? _modelCam;

  void _animateCamera(
    Camera from,
    Camera to, {
    VoidCallback? onDone,
    Duration? duration,
  }) {
    _camFrom = from;
    _camTo = to;
    _camera.value = from;
    final m = Motion.of(context, Motion.camera, light: s.lightMode);
    // переход чуть длиннее поворота вида: камера едет заметно
    final d = m == Duration.zero ? Duration.zero : duration ?? m * 1.5;
    _camAnim.duration = d == Duration.zero
        ? const Duration(milliseconds: 1)
        : d;
    _camAnim.forward(from: 0).whenCompleteOrCancel(() => onDone?.call());
  }

  /// Камера «лицом к чертежу» с тем же масштабом и центром, что у холста.
  Camera? _facingCamera() {
    final id = c.lastSketchId;
    if (id == 0) return null;
    SketchPlane pl;
    try {
      pl = c.session?.plane ?? c.doc.sketchPlane(id);
    } on CoreException {
      return null;
    }
    final size = MediaQuery.sizeOf(context);
    final v = _sketchView.value;
    final scale = v?.scale ?? _camera.value.scale;
    final ctr = v?.toSketch(size.center(Offset.zero)) ?? Vec2.zero;
    final o = pl.origin, x = pl.xDir, y = pl.yDir;
    final world = [
      for (var i = 0; i < 3; i++) o[i] + x[i] * ctr.x + y[i] * ctr.y,
    ];
    return Camera.facing(pl.normal, x, world, scale);
  }

  /// Переход в чертёж: камера едет к плоскости, линии чертежа рисуются
  /// поверх модели, синий фон проявляется; потом — 2D-холст.
  bool _entering = false;

  /// Переход в модель: 2D-линии сразу заменяются 3D, фон гаснет, камера
  /// едет в сохранённое положение (или изометрию).
  bool _exiting = false;

  /// Камера к плоскости: центр — проекция текущей цели камеры на плоскость,
  /// масштаб прежний.
  Camera? _enterCamera(SketchPlane pl) {
    final cam = _camera.value;
    final o = pl.origin, n = pl.normal, t = cam.target;
    final d =
        (t[0] - o[0]) * n[0] + (t[1] - o[1]) * n[1] + (t[2] - o[2]) * n[2];
    final onPlane = [for (var i = 0; i < 3; i++) t[i] - n[i] * d];
    return Camera.facing(n, pl.xDir, onPlane, cam.scale).copyWith(pan: cam.pan);
  }

  /// Вид холста, совпадающий с камерой «лицом к чертежу».
  ViewTransform _viewFromCamera(Camera cam, SketchPlane pl, Size size) {
    final o = cam.project(
      pl.origin[0],
      pl.origin[1],
      pl.origin[2],
      size.center(Offset.zero),
    );
    return ViewTransform(scale: cam.scale, origin: Offset(o.$1, o.$2));
  }

  SketchPlane? _plane() {
    final id = c.lastSketchId;
    if (id == 0) return null;
    try {
      return c.session?.plane ?? c.doc.sketchPlane(id);
    } on CoreException {
      return null;
    }
  }

  void _modeChanged(EditorMode from, EditorMode to) {
    if (to == EditorMode.sketch && from != EditorMode.sketch) {
      final pl = _plane();
      final target = pl == null ? null : _enterCamera(pl);
      if (pl == null || target == null) return;
      _modelCam = _camera.value; // запоминаем, куда вернуться
      _entering = true;
      _exiting = false;
      final size = MediaQuery.sizeOf(context);
      _animateCamera(
        _camera.value,
        target,
        onDone: () {
          if (!mounted) return;
          _sketchView.value = _viewFromCamera(target, pl, size);
          setState(() => _entering = false);
        },
      );
    } else if (from == EditorMode.sketch && to != EditorMode.sketch) {
      final f = _facingCamera();
      if (f == null) return;
      _entering = false;
      _exiting = true;
      _camera.value = f;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final start = _camera.value;
        Camera end;
        final back = _modelCam;
        if (back != null) {
          end = back;
        } else {
          // прошлого положения нет — изометрия, модель целиком
          _camera.value = start.copyWith(
            yaw: Camera.iso.yaw,
            pitch: Camera.iso.pitch,
          );
          _modelKey.currentState?.fitAll();
          end = _camera.value;
        }
        _animateCamera(
          start,
          end,
          onDone: () {
            if (mounted) setState(() => _exiting = false);
          },
        );
      });
    }
  }

  @override
  void dispose() {
    if (identical(EditorViewHost.current, this)) EditorViewHost.current = null;
    _saveView(); // и при выходе не через «Назад»
    c.removeListener(_changed);
    s.removeListener(_changed);
    _sketchView.dispose();
    _camAnim.dispose();
    _camera.dispose();
    _pointer.dispose();
    _canvasFocus.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    if (c.mode != _lastMode) {
      final from = _lastMode;
      _lastMode = c.mode;
      _modeChanged(from, c.mode);
    }
    // источник света ставят, глядя на тень
    final light = c.operation?.type == FeatureType.light;
    if (light && !_placingLight && _display != ModelDisplay.light) {
      s.setJson('modelDisplay', ModelDisplay.light.name);
    }
    _placingLight = light;
    setState(() {});
  }

  /// Открыто окно источника света.
  bool _placingLight = false;

  /// Камера восстановлена из сохранённого состояния: не вписывать модель.
  bool _restoredCamera = false;

  /// Измеренная высота верхней ленты.
  double? _toolbarHeight;

  /// Состояние при повторном открытии: режим, чертёж, камера, вид чертежа,
  /// открытая вкладка браузера.
  void _restoreView() {
    final v = s.viewState(c.path);
    if (v == null) return;
    c.restoreMode(
      model: v['mode'] == 'model',
      sketchId: (v['sketch'] as num?)?.toInt() ?? 0,
    );
    final cam = Camera.fromJson(v['camera']);
    if (cam != null) {
      _camera.value = cam;
      _modelCam = cam;
      _restoredCamera = true;
    }
    final sv = v['sketchView'];
    if (sv is Map && c.mode == EditorMode.sketch) {
      final o = (sv['origin'] as List?)?.cast<num>();
      final sc = (sv['scale'] as num?)?.toDouble();
      if (o != null && o.length == 2 && sc != null) {
        _sketchView.value = ViewTransform(
          scale: sc,
          origin: Offset(o[0].toDouble(), o[1].toDouble()),
        );
      }
    }
    final b = v['browser'];
    _browser = BrowserTab.values.where((t) => t.name == b).firstOrNull;
    _agentOpen = b == 'agent' && widget.agent != null;
  }

  void _saveView() {
    final cam = c.mode == EditorMode.model
        ? _camera.value
        : (_modelCam ?? _camera.value);
    final sv = _sketchView.value;
    s.setViewState(c.path, {
      'mode': c.mode == EditorMode.model ? 'model' : 'sketch',
      'sketch': c.session?.featureId ?? c.lastSketchId,
      'camera': cam.toJson(),
      if (sv != null)
        'sketchView': {
          'scale': sv.scale,
          'origin': [sv.origin.dx, sv.origin.dy],
        },
      'browser': _agentOpen ? 'agent' : _browser?.name,
    });
  }

  Future<void> _back() async {
    _saveView();
    // сохранение — в фоне, окно закрывается сразу
    unawaited(c.closeProject());
    // модель: камера возвращается в позу превью, окно уйдёт в карточку
    final meta = c.mode == EditorMode.model ? widget.outroMeta?.call() : null;
    // камера летит к позе превью одновременно с уменьшением окна в карточку
    if (meta != null && mounted && !MediaQuery.disableAnimationsOf(context)) {
      _animateCamera(
        _camera.value,
        meta.cameraFor(MediaQuery.sizeOf(context)),
        duration: widget.introDuration,
      );
    }
    widget.onClose();
  }

  /// Открытие из карточки: камера превью → туда, где проект закрыли
  /// (или вся модель в изометрии).
  bool _intro = false;

  void _playIntro() {
    final meta = widget.introMeta;
    if (!mounted || meta == null) return;
    final start = meta.cameraFor(MediaQuery.sizeOf(context));
    Camera end;
    if (_restoredCamera && _modelCam != null) {
      end = _modelCam!;
    } else {
      _camera.value = start;
      _modelKey.currentState?.fitAll();
      end = _camera.value;
    }
    _camera.value = start;
    Future.delayed(widget.introDelay, () {
      if (!mounted) return;
      _animateCamera(
        start,
        end,
        onDone: () => _intro = false,
        duration: widget.introDuration,
      );
    });
  }

  void _accept() {
    _sketchView.value = _sketchView.value; // вид скетча сохраняется
    c.acceptSketch(
      autoExtrude: s.autoExtrude,
    ); // вид модели вписывается в _modeChanged
  }

  void _fit() {
    if (c.mode == EditorMode.sketch) {
      _canvasKey.currentState?.fitAll();
    } else {
      _modelKey.currentState?.fitAll();
    }
  }

  // --- вид по команде агента (EditorViewHost)

  @override
  Camera get camera => _camera.value;

  @override
  ModelDisplay get display => _display;

  @override
  bool get inSketch => c.mode == EditorMode.sketch;

  @override
  SectionState? get section => c.section;

  @override
  void setSection(SectionKind? kind, {double? offset, bool? flip}) {
    if (kind == null) {
      c.stopSection();
      return;
    }
    c.startSection(kind, view: _viewDir);
    if (flip != null && c.section?.flip != flip) c.flipSection();
    if (offset != null) c.setSectionOffset(offset);
  }

  @override
  void setDisplay(ModelDisplay d) {
    setState(() => s.setJson('modelDisplay', d.name));
    if (d == ModelDisplay.light && !c.hasLight) {
      c.showNotice('Нет включённых источников света: добавьте в группе «Свет»');
    } else if (d == ModelDisplay.light && c.section != null) {
      c.showNotice('Свет и тени видны без разреза: уберите его');
    }
  }

  /// Смещение середины свободной части окна от середины всего окна.
  Offset get _areaPan {
    final size = MediaQuery.sizeOf(context);
    return _safeArea(size).center - size.center(Offset.zero);
  }

  @override
  List<double> get center {
    final cam = _camera.value;
    final d = _areaPan - cam.pan; // экран: x вправо, y вниз
    final r = d.dx / cam.scale, u = -d.dy / cam.scale;
    final cy = math.cos(cam.yaw), sy = math.sin(cam.yaw);
    final cp = math.cos(cam.pitch), sp = math.sin(cam.pitch);
    final t = cam.target;
    return [t[0] + r * cy + u * sp * sy, t[1] - r * sy + u * sp * cy, t[2] + u * cp];
  }

  @override
  Future<void> moveCamera({
    List<double>? dir,
    bool fit = false,
    List<double>? center,
    double zoom = 1,
  }) async {
    final start = _camera.value;
    var end = start;
    if (dir != null) {
      final f = Camera.facing(dir, const [1, 0, 0], start.target, start.scale);
      end = start.copyWith(yaw: f.yaw, pitch: f.pitch);
    }
    if (fit) {
      _camera.value = end;
      _modelKey.currentState?.fitAll();
      end = _camera.value;
    }
    if (center != null) end = end.copyWith(target: center, pan: _areaPan);
    if (zoom != 1) {
      end = end.copyWith(scale: (end.scale * zoom).clamp(0.02, 500.0));
    }
    final done = Completer<void>();
    _animateCamera(
      start,
      end,
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
    );
    // свёрнутое окно не рисует кадры: анимации не дождаться
    await done.future.timeout(
      const Duration(seconds: 2),
      onTimeout: () {
        if (!mounted) return;
        _camAnim.stop();
        _camera.value = end;
      },
    );
  }

  @override
  Future<void> modelShown() async {
    for (var i = 0; i < 60 && mounted; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      if (!inSketch && !_exiting && _modelKey.currentState != null) return;
    }
  }

  /// Натуральная величина: 1 мм модели = 1 мм экрана (по калибровке;
  /// без неё — предложить откалибровать или отложить).
  void _realSize() => withRealScale(context, s, (k) {
    if (c.mode == EditorMode.sketch) {
      _canvasKey.currentState?.setScale(k);
    } else {
      _modelKey.currentState?.setScale(k);
    }
    setState(() {});
  });

  void _zoom(double f) {
    if (c.mode == EditorMode.sketch) {
      _canvasKey.currentState?.zoomBy(f);
    } else {
      _modelKey.currentState?.zoomBy(f);
    }
  }

  /// Главный слой с переходами чертёж ↔ модель.
  Widget _main(Widget canvas, bool sketch) {
    if (!_entering && !_exiting) return canvas;
    final bg = BlueprintColors.forBrightness(Theme.of(context).brightness)
        .background;
    return Stack(
      fit: StackFit.expand,
      children: [
        canvas, // здесь всегда 3D-вид
        IgnorePointer(
          child: AnimatedBuilder(
            animation: _camAnim,
            builder: (context, _) {
              final t = Curves.easeInOutCubic.transform(_camAnim.value);
              // вход: фон проявляется; выход: гаснет
              final a = _entering ? t : 1 - t;
              return Stack(
                fit: StackFit.expand,
                children: [
                  ColoredBox(color: bg.withValues(alpha: a.clamp(0.0, 1.0))),
                  if (_entering)
                    CustomPaint(
                      painter: SketchWireOverlay(
                        scene: c.scene,
                        camera: _camera.value,
                        sketchId: c.lastSketchId,
                        opacity: 1,
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Rect _safeArea(Size size) => Rect.fromLTRB(
    _occupied.left,
    _occupied.top,
    math.max(_occupied.left + 50, size.width - _occupied.right),
    math.max(_occupied.top + 50, size.height - _occupied.bottom),
  );

  /// Сохранить копию файла проекта .bsk (на ПК — «Сохранить как», на
  /// телефоне — «Поделиться»): так модель передают другому устройству или ИИ.
  Future<void> _saveProjectFile() async {
    final messenger = ScaffoldMessenger.of(context);
    await c.save();
    final name = c.doc.name.trim().replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    try {
      final path = await saveProjectFile(c.path, name.isEmpty ? 'model' : name);
      if (path != null) {
        final note = c.session != null ? ' (открытый чертёж — по последнему сохранению)' : '';
        messenger.showSnackBar(SnackBar(content: Text('Файл проекта сохранён: $path$note')));
      }
    } on Object catch (x) {
      messenger.showSnackBar(SnackBar(content: Text('Не удалось сохранить файл проекта: $x')));
    }
  }

  void _showShortcuts() {
    final cmds = _cmds.all.where((x) => x.keyLabel != null).toList();
    showDialog<void>(
      context: context,
      builder: (context) => _ShortcutsDialog(commands: cmds),
    );
  }

  void _showSettings() => showSettingsSheet(context, s);

  // ------------------------------------------------------------------
  // Клавиатура: Shortcuts + Actions, одна точка регистрации
  // ------------------------------------------------------------------

  Map<ShortcutActivator, Intent> _shortcuts() {
    final m = <ShortcutActivator, Intent>{};
    for (final cmd in _cmds.all) {
      for (final k in cmd.keys) {
        final plain =
            !k.control &&
            !k.meta &&
            !k.alt &&
            k.trigger != LogicalKeyboardKey.home &&
            k.trigger != LogicalKeyboardKey.f1;
        m[k] = _CmdIntent(cmd.id, plain: plain);
      }
    }
    m[const SingleActivator(LogicalKeyboardKey.escape)] = const _CmdIntent(
      'escape',
    );
    m[const SingleActivator(LogicalKeyboardKey.equal, control: true)] =
        const _CmdIntent('zoomIn');
    m[const SingleActivator(LogicalKeyboardKey.minus, control: true)] =
        const _CmdIntent('zoomOut');
    m[const SingleActivator(LogicalKeyboardKey.digit0, control: true)] =
        const _CmdIntent('fit');
    m[const SingleActivator(LogicalKeyboardKey.keyA, control: true)] =
        const _CmdIntent('selectAll', plain: true);
    if (c.inOperation) {
      m[const SingleActivator(LogicalKeyboardKey.enter)] = const _CmdIntent(
        'commit',
        plain: true,
      );
    }
    if (c.mode == EditorMode.model) {
      const digits = [
        LogicalKeyboardKey.digit1,
        LogicalKeyboardKey.digit2,
        LogicalKeyboardKey.digit3,
        LogicalKeyboardKey.digit4,
        LogicalKeyboardKey.digit5,
        LogicalKeyboardKey.digit6,
        LogicalKeyboardKey.digit7,
      ];
      for (var i = 0; i < digits.length; i++) {
        m[SingleActivator(digits[i])] = _CmdIntent('view${i + 1}', plain: true);
      }
    }
    return m;
  }

  bool _textFocused() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    return ctx != null &&
        (ctx.widget is EditableText ||
            ctx.findAncestorWidgetOfExactType<EditableText>() != null);
  }

  void _run(_CmdIntent i) {
    switch (i.id) {
      case 'escape':
        // Esc не закрывает проект: отменяет действие, дальше — выделение
        if (c.inOperation) {
          c.cancelOperation();
        } else if (!c.escape()) {
          c.clearSelection(); // выбор в 3D
        }
        return;
      case 'commit':
        c.commitOperation();
        return;
      case 'zoomIn':
        _zoom(1.25);
        return;
      case 'zoomOut':
        _zoom(0.8);
        return;
      case 'selectAll':
        c.selectAll();
        return;
    }
    if (i.id.startsWith('view')) {
      _modelKey.currentState?.standardView(int.parse(i.id.substring(4)));
      return;
    }
    for (final cmd in _cmds.all) {
      if (cmd.id == i.id && cmd.enabled) {
        cmd.run!();
        return;
      }
    }
  }

  // ------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    _cmds = EditorCommands(
      c,
      onAccept: _accept,
      onCopy: (k) => showCopyDialog(context, c, k),
      onPolygonSides: () => askPolygonSides(context, c),
      // в Модели картинка — лист с видами модели, а не синька одного
      // (первого) чертежа; в чертеже — его синька
      onExport: () =>
          c.mode == EditorMode.model ? _openDrawing() : widget.onExport(c),
      onExportStl: () => showStlExport(context, c),
      onExport3mf: () => show3mfExport(context, c),
      onPicture: (id) => importPicture(context, c, id).then((ok) {
        if (ok && id == 0 && mounted) _fit();
      }),
      onImage: () => placeImage(context, c),
      onModelText: () => showModelText(context, c),
      onProjectFile: _saveProjectFile,
      onShortcuts: _showShortcuts,
      onDrawing: _openDrawing,
      onSettings: _showSettings,
      onFit: _fit,
      onRealSize: _realSize,
      onCycleDisplay: () {
        // без источников «Свет и тени» не отличить от обычного вида
        final all = [
          for (final m in ModelDisplay.values)
            if (m != ModelDisplay.light || c.hasLight) m,
        ];
        setDisplay(all[(all.indexOf(_display) + 1) % all.length]);
      },
      onShowLight: () => setDisplay(ModelDisplay.light),
      display: _display,
      onBack: _back,
      onBrowser: () => _toggleBrowser(BrowserTab.model),
      onParams: () => _toggleBrowser(BrowserTab.params),
      onSliders: _showSliders,
      onSection: () => c.section != null || c.sectionPick != null
          ? c.stopSection()
          : c.startSection(SectionKind.x, view: _viewDir),
      browserOpen: _browser != null,
      onAgent: widget.agent == null ? null : _toggleAgent,
      agentOpen: _agentOpen,
    );

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (c.inOperation) {
          c.cancelOperation();
        } else if (c.editingDimension != null || !c.escape()) {
          // «назад» на Android возвращает к проектам без вопросов: всё сохранено
          if (c.editingDimension == null) _back();
        }
      },
      child: Shortcuts(
        shortcuts: _shortcuts(),
        child: Actions(
          actions: {_CmdIntent: _CmdAction(this)},
          child: Scaffold(
            resizeToAvoidBottomInset: false,
            body: LayoutBuilder(builder: _layout),
          ),
        ),
      ),
    );
  }

  Widget _layout(BuildContext context, BoxConstraints cons) {
    final w = cons.maxWidth, h = cons.maxHeight;
    final wc = WidthClass.of(w);
    final pad = MediaQuery.paddingOf(context);
    final prefs = s.toolbar(wc);
    final light = s.lightMode;
    final sketch = c.mode == EditorMode.sketch;
    final toolbarOpen = prefs.open && !c.inOperation;
    final pinned = prefs.pinned;
    final narrow = wc == WidthClass.narrow;
    final shortH = h < 480;

    // палитры: над синькой — «без фона» тёмно-синяя; над 3D — стекло
    final base = GlassPalette.of(context);
    final overlayPalette = sketch ? base.blueprintOverlay() : base;

    // --- размеры зон ---
    const gap = 8.0;
    final headerH = shortH ? 48.0 : 56.0;
    // телефон: строка состояния скрыта — шапка поднимается к самому краю.
    // Место строки (и выреза камеры) остаётся в viewPadding: там шапка
    // без стеклянного фона, а кнопки обходят вырез камеры
    final mobile =
        !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS);
    final headerTop = mobile ? gap / 2 : pad.top + gap / 2;
    final headerInStatus = mobile && pad.top > gap / 2;
    var cutL = 0.0, cutR = 0.0;
    if (mobile) {
      final hl = pad.left + gap, hr = w - pad.right - gap;
      for (final f in MediaQuery.displayFeaturesOf(context)) {
        if (f.type != ui.DisplayFeatureType.cutout) continue;
        final b = f.bounds;
        if (b.top > headerTop + 64 || b.bottom < headerTop) continue;
        // вырез посередине приходится на пустую середину шапки
        if (b.center.dx > w * 0.35 && b.center.dx < w * 0.65) continue;
        if (b.center.dx < w / 2) {
          cutL = math.max(cutL, b.right + 4 - hl);
        } else {
          cutR = math.max(cutR, hr - (b.left - 4));
        }
      }
    }
    // высота ленты — измеренная (вкладки, кнопки, подписи групп), чтобы
    // панели под ней не наезжали
    final toolbarH = toolbarOpen ? (_toolbarHeight ?? 120.0) + 4 : 0.0;
    final topEdge = headerTop + headerH + toolbarH + gap;
    // высоты таймлайна и нижней полосы — измеренные: на телефоне таймлайн
    // раскрывается, и панели над ним должны подняться, а не наезжать
    final timelineH =
        _timelineHeight ??
        switch (wc) {
          WidthClass.wide => 56.0,
          WidthClass.medium => 48.0,
          WidthClass.narrow => 24.0,
        };
    final timelineBottom = pad.bottom + gap / 2;
    final stripH = narrow && !c.inOperation ? (_stripHeight ?? 56.0) + 4 : 0.0;
    final bottomEdge = timelineBottom + timelineH + stripH + gap;
    // боковая панель с актуальными инструментами — всегда (кроме узкого
    // окна), и при открытой верхней панели тоже
    final panelW = c.inOperation
        ? (wc == WidthClass.wide ? 320.0 : 280.0)
        : 64.0; // только значки, подписи — в подсказках
    final rightPanel = !narrow;
    final browserW = narrow
        ? w - pad.horizontal - gap * 2
        : (wc == WidthClass.wide ? 320.0 : 280.0);
    final agentW = narrow
        ? w - pad.horizontal - gap * 2
        : (wc == WidthClass.wide ? 380.0 : 320.0);
    final leftOpen = _browser != null || _agentOpen;
    final browserSide = !leftOpen || narrow
        ? 0.0
        : (_agentOpen ? agentW : browserW) + gap;
    // вертикальная панель фильтров слева (браузер закрыт) занимает место
    final selSide = !leftOpen && !narrow && c.selectionToolActive
        ? 56.0
        : 0.0;
    _occupied = EdgeInsets.fromLTRB(
      pad.left + gap + browserSide + selSide,
      topEdge,
      (rightPanel ? panelW + gap * 2 : gap) + pad.right,
      // телефон: модель вписывается над окном операции, а не под ним
      bottomEdge +
          (narrow && c.inOperation && c.geoPick == null
              ? math.min(_opPanelHeight ?? 0, h * 0.6) + 4
              : 0),
    );

    _slidersUp = narrow;
    _slidersAt = Offset(
      w - pad.right - gap,
      narrow ? h - bottomEdge : headerTop + headerH + 4,
    );
    // над кнопками видов модели или счётчиком степеней свободы чертежа
    final slidersBottom =
        bottomEdge + (sketch ? 72.0 : (_viewButtonsHeight ?? 44.0) + gap);
    final slidersW = w - _occupied.left - _occupied.right;
    // разрез: над кнопками видов, слайдеры — ещё выше
    final showSection =
        !sketch &&
        (c.section != null || c.sectionPick != null) &&
        slidersW >= 200 &&
        // на телефоне эти окна занимают то же место
        !(narrow &&
            (c.inOperation ||
                leftOpen ||
                c.painting ||
                c.arrayEdit != null ||
                c.geoPick != null));
    final sectionH = showSection ? (_sectionHeight ?? 140.0) + gap : 0.0;
    final slidersH = h - topEdge - slidersBottom - gap - sectionH;
    final showSliders =
        !c.inOperation &&
        c.floatingSliders.isNotEmpty &&
        slidersW >= 160 &&
        slidersH >= FloatingSliders.rowHeight &&
        // на телефоне эти окна занимают то же место
        !(narrow && (leftOpen || c.painting || c.arrayEdit != null));

    final pickLights =
        !c.inOperation && !c.painting && !c.measuring && c.geoPick == null;
    final canvas = sketch && !_entering
        ? SketchCanvas(
            key: _canvasKey,
            controller: c,
            view: _sketchView,
            safeArea: _safeArea,
            stylusOnly: s.stylusOnly,
            lightMode: light,
            focusNode: _canvasFocus,
            onContextMenu: _contextMenu,
          )
        // без фокуса внутри экрана клавиши команд никто не услышит
        : Focus(
            focusNode: _canvasFocus,
            autofocus: true,
            child: Listener(
              onPointerDown: (_) => _canvasFocus.requestFocus(),
              child: ModelView(
                key: _modelKey,
                scene: c.sectioned(c.scene),
                sceneMoving: c.sectionMoving,
                camera: _camera,
                fitOnStart: !_restoredCamera && !_intro,
                safeArea: _safeArea,
                highlightSketch: c.lastSketchId,
                lightMode: light,
                picks: c.highlighted,
                pickEdges: c.pickEdges,
                pickFaces: c.pickFaces,
                pickScene: c.sectioned(c.editScene),
                pickSceneEdges: c.editOnlyEdges,
                hiddenSketches: c.usedSketches,
                pickLines: c.axisCandidates,
                selectedLine: c.geoPick != null
                    ? c.geoPick!.refs.firstOrNull
                    : c.painting
                    ? c.paintEnds.where((r) => r.startsWith('vertex:')).firstOrNull
                    : c.operation?.type == FeatureType.extrude
                    ? c.operation?.directionRef
                    : c.operation?.axis,
                onPickLine: c.pickAxis,
                extraPlane: c.planePreview,
                onPick: c.pickInModel,
                sketch3d: c.pickableSketches,
                sketchPoints: c.sketches3d,
                sketchPicks: c.highlightedSketchPicks,
                onPickSketch: c.pickSketch,
                onPickChain: c.pickChain,
                onContextMenu: _modelMenu,
                focusSketch: c.focusSketch,
                focusPlane: c.focusSketch == null
                    ? null
                    : c.sketchPlaneOf(c.focusSketch!),
                showHiddenEdges: c.showHiddenEdges,
                display: _display,
                onHoverSketch: c.setHoverSketch,
                onOpenSketch: c.openSketchById,
                handles: c.inOperation ? c.opHandles : c.sectionHandles,
                images: [
                  for (final im in c.placedImages)
                    if (c.pictures.image(im.source) case final pic?) (im, pic),
                ],
                onHandle: c.dragHandle,
                selectedLight: c.selectedLight,
                onPickLight: pickLights
                    ? c.selectFeature
                    : c.geoPick == null && c.operation?.activePick?.lights == true
                    ? c.pickLight
                    : null,
                onOpenLight: pickLights ? c.openLight : null,
              ),
            ),
          );

    Widget overlay(Widget child) =>
        GlassScope.overlay(context, overlayPalette, child);

    return MouseRegion(
      opaque: false,
      hitTestBehavior: HitTestBehavior.translucent,
      onHover: (e) => _pointer.value = e.position,
      onExit: (_) => _pointer.value = null,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerMove: (e) {
          if (e.kind != PointerDeviceKind.touch) _pointer.value = e.position;
        },
        child: Stack(
          children: [
            // главный контент — всё окно
            Positioned.fill(child: _main(canvas, sketch)),

            // шапка
            Positioned(
              left: pad.left + gap,
              right: pad.right + gap,
              top: headerTop,
              child: FocusTraversalGroup(
                child: Padding(
                  padding: EdgeInsets.only(left: cutL, right: cutR),
                  child: overlay(
                    sketch || headerInStatus
                        ? EditorHeader(
                            cmds: _cmds,
                            c: c,
                            wc: wc,
                            toolbarOpen: toolbarOpen,
                            toolbarPinned: pinned,
                            onToggleToolbar: () => s.setToolbar(
                              wc,
                              prefs.copyWith(open: !prefs.open),
                            ),
                            onTogglePin: () => s.setToolbar(
                              wc,
                              prefs.copyWith(pinned: !prefs.pinned),
                            ),
                            showTransitionInHeader:
                                toolbarOpen && pinned && !narrow,
                          )
                        : GlassCard(
                            radius: Dims.headerRadius,
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: EditorHeader(
                              cmds: _cmds,
                              c: c,
                              wc: wc,
                              toolbarOpen: toolbarOpen,
                              toolbarPinned: pinned,
                              onToggleToolbar: () => s.setToolbar(
                                wc,
                                prefs.copyWith(open: !prefs.open),
                              ),
                              onTogglePin: () => s.setToolbar(
                                wc,
                                prefs.copyWith(pinned: !prefs.pinned),
                              ),
                              showTransitionInHeader:
                                  toolbarOpen && pinned && !narrow,
                            ),
                          ),
                  ),
                ),
              ),
            ),

            // верхняя панель инструментов
            Positioned(
              left: pad.left + gap,
              right: pad.right + gap,
              top: headerTop + headerH + 4,
              child: AnimatedSwitcher(
                duration: Motion.of(context, Motion.panel, light: light),
                switchInCurve: Motion.panelIn,
                switchOutCurve: Motion.panelOut,
                transitionBuilder: (child, a) => FadeTransition(
                  opacity: a,
                  child: SizeTransition(
                    sizeFactor: a,
                    alignment: Alignment.topCenter,
                    child: child,
                  ),
                ),
                child: toolbarOpen
                    ? FocusTraversalGroup(
                        key: const ValueKey('toolbar'),
                        child: overlay(
                          _MeasureHeight(
                            onHeight: (h) {
                              if (_toolbarHeight != h)
                                setState(() => _toolbarHeight = h);
                            },
                            child: TopToolbar(
                              groups: _cmds.groups,
                              wc: wc,
                              quick: sketch
                                  ? [
                                      _cmds.tool(SketchTool.select, key: 'S'),
                                      _cmds.dimension,
                                    ]
                                  : [_cmds.fit],
                              pinned: pinned,
                              onTogglePin: () => s.setToolbar(
                                wc,
                                prefs.copyWith(pinned: !prefs.pinned),
                              ),
                              onPicked: () {
                                // незакреплённая панель закрывается после выбора, как меню;
                                // закреплённая (и развёрнутая сеткой) остаётся
                                if (!pinned)
                                  s.setToolbar(wc, prefs.copyWith(open: false));
                              },
                            ),
                          ),
                        ),
                      )
                    : const SizedBox(
                        key: ValueKey('none'),
                        width: double.infinity,
                      ),
              ),
            ),

            // справа: адаптивная панель или окно операции
            if (!narrow)
              Positioned(
                right: pad.right + gap,
                top: topEdge,
                bottom: bottomEdge,
                // шире самой панели: растянутые у указателя кнопки уходят влево
                width: c.inOperation ? panelW : 64 + Dock.grow,
                child: AnimatedSwitcher(
                  duration: Motion.of(context, Motion.swap, light: light),
                  switchInCurve: Motion.panelIn,
                  switchOutCurve: Motion.panelOut,
                  transitionBuilder: (child, a) => FadeTransition(
                    opacity: a,
                    child: SlideTransition(
                      position: Tween(
                        begin: const Offset(1.1, 0),
                        end: Offset.zero,
                      ).animate(a),
                      child: child,
                    ),
                  ),
                  layoutBuilder: (cur, prev) => Stack(
                    alignment: Alignment.topRight,
                    children: [
                      for (final p in prev)
                        Positioned(top: 0, right: 0, left: 0, child: p),
                      ?cur,
                    ],
                  ),
                  child: c.inOperation
                      ? FocusTraversalGroup(
                          key: const ValueKey('op'),
                          child: GlassScope.overlay(
                            context,
                            base,
                            Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Flexible(
                                  child: OperationPanel(
                                    c: c,
                                    onEditDistance: () =>
                                        setState(() => _editingDistance = true),
                                  ),
                                ),
                                if (c.mode == EditorMode.model) ...[
                                  const SizedBox(height: 8),
                                  OperationSelectBar(cmds: _cmds, c: c),
                                ],
                              ],
                            ),
                          ),
                        )
                      : FocusTraversalGroup(
                          key: const ValueKey('panel'),
                          child: overlay(
                            Align(
                              alignment: Alignment.topRight,
                              child: AdaptivePanel(
                                cmds: _cmds,
                                c: c,
                                labels: false,
                                horizontal: false,
                                pointer: _pointer,
                              ),
                            ),
                          ),
                        ),
                ),
              ),

            // узкое окно: нижняя полоса или нижняя шторка операции
            if (narrow && !c.inOperation)
              Positioned(
                left: pad.left + gap,
                right: pad.right + gap,
                bottom: timelineBottom + timelineH + 4,
                child: FocusTraversalGroup(
                  child: overlay(
                    _MeasureHeight(
                      onHeight: (h) {
                        if (_stripHeight != h) setState(() => _stripHeight = h);
                      },
                      child: AdaptivePanel(
                        cmds: _cmds,
                        c: c,
                        labels: false,
                        horizontal: true,
                      ),
                    ),
                  ),
                ),
              ),
            if (narrow && c.inOperation)
              Positioned(
                left: pad.left + gap,
                right: pad.right + gap,
                bottom: timelineBottom + timelineH + 4,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: h * 0.6),
                  child: GlassScope.overlay(
                    context,
                    base,
                    _MeasureHeight(
                      onHeight: (h) {
                        if (_opPanelHeight != h)
                          setState(() => _opPanelHeight = h);
                      },
                      child: Offstage(
                        offstage: c.geoPick != null,
                        child: OperationPanel(
                          c: c,
                          narrow: true,
                          onEditDistance: () =>
                              setState(() => _editingDistance = true),
                        ),
                      ),
                    ),
                  ),
                ),
              ),

            // окно массива (0.28): рядом с чертежом, чтобы касаться центра и
            // тянуть стрелки
            if (c.arrayEdit != null && sketch)
              Positioned(
                right: pad.right + gap + (narrow ? 0 : 72),
                left: narrow ? pad.left + gap : null,
                top: narrow ? null : topEdge,
                bottom: narrow ? timelineBottom + timelineH + 4 : null,
                width: narrow ? null : math.min(360.0, w - 100),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: narrow
                        ? h * 0.5
                        : math.max(200.0, h - topEdge - bottomEdge),
                  ),
                  child: GlassScope.overlay(
                    context,
                    base,
                    ArrayPanel(key: const ValueKey('arrayPanel'), c: c),
                  ),
                ),
              ),

            // покраска (0.30): сбоку, чтобы выбирать грани на модели
            if (c.painting && !sketch && !c.inOperation)
              Positioned(
                right: pad.right + gap + (narrow ? 0 : 72),
                left: narrow ? pad.left + gap : null,
                top: narrow ? null : topEdge,
                bottom: narrow ? timelineBottom + timelineH + 4 : null,
                width: narrow ? null : math.min(340.0, w - 100),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: narrow
                        ? h * 0.5
                        // ниже — кнопки видов
                        : math.max(200.0, h - topEdge - bottomEdge - 48),
                  ),
                  child: GlassScope.overlay(
                    context,
                    base,
                    // на телефоне окно закрывает модель: на время выбора прячем
                    Offstage(
                      offstage: narrow && c.geoPick != null,
                      child: PaintPanel(
                        key: const ValueKey('paintPanel'),
                        c: c,
                        onExport: () => show3mfExport(context, c),
                      ),
                    ),
                  ),
                ),
              ),

            // таймлайн
            Positioned(
              left: pad.left + gap,
              right: pad.right + gap + (rightPanel ? panelW + gap : 0),
              bottom: timelineBottom,
              child: FocusTraversalGroup(
                child: overlay(
                  _MeasureHeight(
                    onHeight: (h) {
                      if (_timelineHeight != h)
                        setState(() => _timelineHeight = h);
                    },
                    child: TimelineBar(c: c, wc: wc),
                  ),
                ),
              ),
            ),

            // экспорт STL: ход, отмена, результат
            if (c.exportStatus != null)
              Positioned(
                top: topEdge + 40,
                left: 0,
                right: 0,
                child: Center(
                  child: overlay(
                    GlassCard(
                      radius: 14,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 420),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const BsIconView(
                                  BsIcons.exportStl,
                                  size: 18,
                                ),
                                const SizedBox(width: 8),
                                Flexible(
                                  child: Text(
                                    c.exportStatus!,
                                    overflow: TextOverflow.ellipsis,
                                    maxLines: 2,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                GlassButton(
                                  icon: BsIcons.close,
                                  tooltip: c.exportJob != null
                                      ? 'Отменить экспорт'
                                      : 'Закрыть',
                                  small: true,
                                  onPressed: c.exportJob != null
                                      ? c.cancelExport
                                      : c.dismissExport,
                                ),
                              ],
                            ),
                            if (c.exportJob != null) ...[
                              const SizedBox(height: 6),
                              SizedBox(
                                width: 260,
                                child: LinearProgressIndicator(
                                  value: c.exportProgress,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),

            // поле ввода ждёт выбора на модели
            if (c.geoPick != null && !sketch)
              Positioned(
                top: topEdge - gap / 2,
                left: _occupied.left,
                right: _occupied.right,
                child: Center(child: overlay(GeoPickBar(c: c))),
              ),

            // измерение: результат по центру под шапкой
            if (c.measuring)
              Positioned(
                top: topEdge - gap / 2,
                left: _occupied.left,
                right: _occupied.right,
                child: Center(
                  child: overlay(
                    GlassCard(
                      radius: 14,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const BsIconView(BsIcons.measure, size: 18),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              c.measureText ??
                                  (sketch
                                      ? 'Коснитесь кривой или точки; вторая — расстояние или угол;\n'
                                            'двойное касание — длина цепочки; внутри контура — площадь'
                                      : 'Коснитесь ребра или грани; второе касание — расстояние или угол'),
                            ),
                          ),
                          const SizedBox(width: 8),
                          GlassButton(
                            icon: BsIcons.close,
                            tooltip: 'Закончить измерение',
                            small: true,
                            danger: true,
                            onPressed: c.toggleMeasure,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),

            // фильтры выделения: слева свободно (браузер закрыт) — колонкой
            // у левого края, как правая док-панель; иначе — сверху под
            // шапкой, правее браузера. Только при инструменте выделения.
            if (c.selectionToolActive && !leftOpen && !narrow)
              Positioned(
                left: pad.left + gap,
                top: topEdge,
                child: FocusTraversalGroup(
                  child: overlay(
                    SelectionFilterBar(cmds: _cmds, vertical: true),
                  ),
                ),
              )
            else if (c.selectionToolActive)
              Positioned(
                left: pad.left + gap + browserSide,
                // не заходит под правую панель
                right: pad.right + gap + (rightPanel ? panelW + gap : 0),
                top: topEdge - gap / 2,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: FocusTraversalGroup(
                    child: overlay(SelectionFilterBar(cmds: _cmds)),
                  ),
                ),
              ),

            // браузер модели / параметры слева
            Positioned(
              left: pad.left + gap,
              top: topEdge,
              bottom: narrow ? timelineBottom + timelineH + 4 : bottomEdge,
              width: browserW,
              child: IgnorePointer(
                ignoring: _browser == null,
                child: AnimatedSlide(
                  offset: _browser == null
                      ? const Offset(-1.1, 0)
                      : Offset.zero,
                  duration: Motion.of(context, Motion.panel, light: light),
                  curve: Curves.easeOutCubic,
                  child: AnimatedOpacity(
                    opacity: _browser == null ? 0 : 1,
                    duration: Motion.of(context, Motion.panel, light: light),
                    child: GlassScope.overlay(
                      context,
                      base,
                      BrowserPanel(
                        c: c,
                        initialTab: _browser ?? BrowserTab.model,
                        onClose: () => setState(() => _browser = null),
                        onEditExpr: (p) => setState(() => _editingParam = p),
                      ),
                    ),
                  ),
                ),
              ),
            ),

            // агент — на том же месте; над экранной клавиатурой
            if (widget.agent != null)
              Positioned(
                left: pad.left + gap,
                top: topEdge,
                bottom: math.max(
                  narrow ? timelineBottom + timelineH + 4 : bottomEdge,
                  MediaQuery.viewInsetsOf(context).bottom + gap,
                ),
                width: agentW,
                child: IgnorePointer(
                  ignoring: !_agentOpen,
                  child: ExcludeFocus(
                    excluding: !_agentOpen,
                    child: AnimatedSlide(
                      offset: _agentOpen ? Offset.zero : const Offset(-1.1, 0),
                      duration: Motion.of(context, Motion.panel, light: light),
                      curve: Curves.easeOutCubic,
                      child: AnimatedOpacity(
                        opacity: _agentOpen ? 1 : 0,
                        duration: Motion.of(context, Motion.panel, light: light),
                        child: GlassScope.overlay(
                          context,
                          base,
                          AgentPanel(
                            a: widget.agent!,
                            active: _agentOpen,
                            camera: () => _camera.value,
                            onClose: _toggleAgent,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),

            // подсказка следующего шага
            if (sketch && c.hint != null && !(narrow && leftOpen))
              Positioned(
                left: _occupied.left,
                right: _occupied.right,
                bottom: bottomEdge - 4,
                child: IgnorePointer(
                  child: Center(child: overlay(_Hint(text: c.hint!))),
                ),
              ),

            // счётчик степеней свободы
            if (sketch && !(narrow && leftOpen))
              Positioned(
                left: _occupied.left,
                bottom: bottomEdge + 28,
                child: overlay(_DofCounter(c: c)),
              ),

            // кнопки вида в Модели (на телефоне браузер во всю ширину их
            // закрывает — тогда прячем)
            // и когда браузер оставляет справа слишком мало места
            if (!sketch &&
                !(narrow && (leftOpen || c.painting)) &&
                w - _occupied.left - _occupied.right >= 200)
              Positioned(
                // левая граница обязательна: без неё ряд кнопок не
                // переносится и подпись режима («Скрытые рёбра») уезжает
                // за левый край экрана
                left: _occupied.left,
                right: _occupied.right,
                // телефон, окно операции снизу — кнопки видов над ним
                bottom: narrow && c.inOperation
                    ? timelineBottom +
                          timelineH +
                          4 +
                          (_opPanelHeight ?? 0) +
                          gap
                    : bottomEdge,
                child: GlassScope.overlay(
                  context,
                  base,
                  _MeasureHeight(
                    onHeight: (h) {
                      if (_viewButtonsHeight != h) {
                        setState(() => _viewButtonsHeight = h);
                      }
                    },
                    child: ViewCubeButtons(
                      onView: (i) => _modelKey.currentState?.standardView(i),
                      onFit: _fit,
                      onRealSize: _realSize,
                      display: _display,
                      onDisplay: setDisplay,
                    ),
                  ),
                ),
              ),

            if (showSection)
              Positioned(
                left: _occupied.left,
                // над системной клавиатурой: смещение набирают
                bottom: math.max(
                  slidersBottom,
                  MediaQuery.viewInsetsOf(context).bottom + gap,
                ),
                width: math.min(330, slidersW),
                child: GlassScope.overlay(
                  context,
                  base,
                  _MeasureHeight(
                    onHeight: (h) {
                      if (_sectionHeight != h) {
                        setState(() => _sectionHeight = h);
                      }
                    },
                    child: SectionPanel(
                      key: const ValueKey('sectionPanel'),
                      c: c,
                      view: () => _viewDir,
                    ),
                  ),
                ),
              ),

            // слайдеры параметров: без подложки, модель видна насквозь
            if (showSliders)
              Positioned(
                left: _occupied.left,
                bottom: slidersBottom + sectionH,
                width: math.min(280, slidersW),
                child: overlay(
                  FloatingSliders(
                    c: c,
                    maxHeight: slidersH,
                    onEdit: (p) => setState(() => _editingParam = p),
                  ),
                ),
              ),

            // плашка конфликта / ошибки
            if (c.message != null)
              Positioned(
                left: _occupied.left,
                right: _occupied.right,
                top: topEdge,
                child: Center(
                  child: GlassScope.overlay(context, base, _MessagePlate(c: c)),
                ),
              )
            else if (c.notice != null)
              Positioned(
                left: _occupied.left,
                right: _occupied.right,
                top: topEdge,
                child: Center(
                  child: GlassScope.overlay(
                    context,
                    base,
                    GlassCard(
                      key: const ValueKey('notice'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const BsIconView(BsIcons.apply, size: 18),
                          const SizedBox(width: 8),
                          Text(c.notice!),
                        ],
                      ),
                    ),
                  ),
                ),
              ),

            // своя числовая клавиатура
            if (c.editingDimension != null ||
                _editingDistance ||
                _editingParam != null)
              Positioned.fill(
                child: GestureDetector(
                  onTap: () => setState(() {
                    c.editingDimension = null;
                    _editingDistance = false;
                    _editingParam = null;
                  }),
                  child: Container(
                    color: Colors.black.withValues(alpha: 0.15),
                    alignment: narrow
                        ? Alignment.bottomCenter
                        : Alignment.center,
                    // над системной клавиатурой
                    padding: EdgeInsets.fromLTRB(
                      16,
                      16,
                      16,
                      math.max(
                            pad.bottom,
                            MediaQuery.viewInsetsOf(context).bottom,
                          ) +
                          16,
                    ),
                    child: GestureDetector(
                      onTap: () {},
                      child: SingleChildScrollView(
                        child: GlassScope.overlay(context, base, _pad()),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _pad() {
    String eval(String e, ValueDim dim) {
      try {
        final v = c.doc.evalExpr(e, expected: dim);
        return c.doc.formatValue(v.value, v.dim);
      } on CoreException catch (x) {
        return '!${x.message}';
      }
    }

    final param = _editingParam;
    if (param != null) {
      return NumericPad(
        title: 'Параметр ${param.name}',
        initial: param.expr,
        params: c.params.where((p) => p.id != param.id).toList(),
        dim: param.dim == ValueDim.none ? ValueDim.any : param.dim,
        evaluate: (e) =>
            eval(e, param.dim == ValueDim.none ? ValueDim.any : param.dim),
        onSubmit: (e) {
          final err = c.setParamExpr(param.id, e);
          if (err == null) setState(() => _editingParam = null);
          return err;
        },
        onCancel: () => setState(() => _editingParam = null),
      );
    }
    if (_editingDistance) {
      final op = c.operation!;
      return NumericPad(
        title: op.valueLabel,
        initial: op.distance,
        params: c.params,
        dim: op.valueDim,
        evaluate: (e) => eval(e, op.valueDim),
        onSubmit: (e) {
          try {
            c.doc.evalExpr(e, expected: op.valueDim);
          } on CoreException catch (x) {
            return x.message;
          }
          c.updateOperation((o) => o.distance = e);
          setState(() => _editingDistance = false);
          return null;
        },
        onCancel: () => setState(() => _editingDistance = false),
      );
    }
    final id = c.editingDimension!;
    final t = c.dimensionTexts.where((d) => d.id == id).firstOrNull;
    final con = c.sketch.constraints.where((x) => x.id == id).firstOrNull;
    final dim = con?.type == SkConstraintType.angle
        ? ValueDim.angle
        : ValueDim.length;
    return NumericPad(
      title: t == null ? 'Размер' : 'Размер ${t.name}',
      initial: t?.expr ?? '',
      params: c.params.where((p) => p.id != t?.paramId).toList(),
      dim: dim,
      evaluate: (e) => eval(e, dim),
      onSubmit: (e) => c.setDimensionExpr(id, e),
      onCancel: () => setState(() => c.editingDimension = null),
    );
  }

  /// ПКМ в 3D: меню тела под курсором (или выбранной в браузере операции).
  void _modelMenu(Offset global, ModelPick? pick) {
    if (c.inOperation) return;
    final s = c.scene;
    int? id;
    String? bodyRef;
    if (pick != null &&
        s != null &&
        pick.bodyIndex >= 0 &&
        pick.bodyIndex < s.bodies.length) {
      id = s.bodies[pick.bodyIndex].bodyId;
      bodyRef = s.bodyRef(pick.bodyIndex);
    } else {
      id = c.selectedFeature;
    }
    void objectMenu() {
      if (id == null) return;
      showObjectMenu(
        context,
        c,
        global,
        featureId: id,
        bodyRef: bodyRef,
        onRename: () {
          // имя редактируется в браузере: открываем его
          if (_browser != BrowserTab.model)
            setState(() {
              _agentOpen = false;
              _browser = BrowserTab.model;
            });
        },
      );
    }

    // удержание / ПКМ по выделенному: операции для выделенного и красная
    // «Снять выделение» (выделение не сбрасывается)
    final onPicked =
        c.modelPicks.isNotEmpty &&
        (pick == null ||
            c.modelPicks.any(
              (x) =>
                  x.ref == pick.ref ||
                  (x.bodyId != 0 && x.bodyId == pick.bodyId),
            ));
    if (onPicked) {
      _selectionModelMenu(global, id == null ? null : objectMenu);
      return;
    }
    objectMenu();
  }

  /// Меню для выделенного в 3D.
  Future<void> _selectionModelMenu(
    Offset global,
    VoidCallback? objectMenu,
  ) async {
    final picks = c.modelPicks;
    final edges = picks.any((p) => p.kind == PickKind.edge);
    final faces = picks.any((p) => p.kind == PickKind.face);
    final k = _cmds;
    final ops = [
      if (faces) ...[k.newSketch, k.extrude],
      if (edges) k.fillet,
      k.move,
      k.rotateBody,
      k.patternLinear,
      k.patternCircularBody,
      k.patternPathBody,
      k.mirrorBody,
      k.split,
      k.boolean,
      k.measure,
    ].where((x) => x.run != null);
    final f = await showGlassMenu<VoidCallback>(context, global, [
      GlassMenuItem.header('Выделено: ${picks.length}', icon: BsIcons.selectAll),
      for (final o in ops)
        GlassMenuItem(value: o.run, icon: o.icon, label: o.label),
      if (objectMenu != null)
        GlassMenuItem(
          value: objectMenu,
          icon: BsIcons.fltBodies,
          label: 'Тело: скрыть, удалить…',
        ),
      GlassMenuItem(
        value: c.clearSelection,
        icon: BsIcons.clearSelection,
        label: 'Снять выделение',
        danger: true,
      ),
    ]);
    f?.call();
  }

  void _openDrawing() => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => DrawingScreen(
        doc: c.doc,
        title: c.doc.name,
        lowMemory: s.lightMode,
        settings: s,
      ),
    ),
  );

  Future<void> _contextMenu(Offset global, int? hit) async {
    final items = <GlassMenuItem<VoidCallback>>[];
    if (c.selection.isNotEmpty) {
      // ядро может вернуть один тип дважды, а у разных типов бывает одна
      // подпись — пункты меню без повторов
      final seen = <String>{};
      for (final t in c.applicable) {
        if (!seen.add(constraintLabel(t))) continue;
        items.add(
          GlassMenuItem(
            value: () => c.applyConstraint(t),
            icon: constraintIcon(t),
            label: constraintLabel(t),
          ),
        );
      }
      // зеркало и массивы — для выбранной геометрии (не ограничений)
      for (final k in [
        _cmds.mirror,
        _cmds.patternCircular,
        _cmds.patternGrid,
        _cmds.patternPath,
        _cmds.editPattern,
      ]) {
        if (k.run != null)
          items.add(GlassMenuItem(value: k.run, icon: k.icon, label: k.label));
      }
      // проекции модели (в т.ч. сломанные — жёлтые)
      final proj = c.selectedProjections;
      final dashedProj = c.selectedPassive;
      if (dashedProj.isNotEmpty) {
        items.add(
          GlassMenuItem(
            value: () => c.solidifyProjections(dashedProj),
            icon: BsIcons.projSolid,
            label: 'Сделать сплошной проекцией',
          ),
        );
      }
      if (proj.isNotEmpty) {
        items.add(
          GlassMenuItem(
            value: c.unexternalSelection,
            icon: BsIcons.projFree,
            label: 'Сделать обычной',
          ),
        );
        if (proj.length == 1) {
          items.add(
            GlassMenuItem(
              value: c.startReplaceRefs,
              icon: BsIcons.projReplace,
              label: 'Перенести зависимое…',
            ),
          );
        }
      }
      items.add(
        GlassMenuItem(
          value: _cmds.construction.run,
          icon: BsIcons.construction,
          label: 'Сплошная / пунктир',
        ),
      );
      items.add(
        GlassMenuItem(
          value: c.deleteSelection,
          icon: BsIcons.delete,
          label: 'Удалить',
        ),
      );
      items.add(
        GlassMenuItem(
          value: c.clearSelection,
          icon: BsIcons.clearSelection,
          label: 'Снять выделение',
          danger: true,
        ),
      );
    } else {
      items.add(
        GlassMenuItem(
          value: _fit,
          icon: BsIcons.fit,
          label: 'Показать всё',
        ),
      );
      items.add(
        GlassMenuItem(
          value: c.selectAll,
          icon: BsIcons.selectAll,
          label: 'Выбрать всё',
        ),
      );
    }
    final f = await showGlassMenu<VoidCallback>(context, global, items);
    f?.call();
  }
}

class _CmdAction extends Action<_CmdIntent> {
  _CmdAction(this.state);
  final _EditorScreenState state;

  @override
  bool isEnabled(_CmdIntent intent) =>
      !(intent.plain && state._textFocused()) &&
      !(intent.plain &&
          (state.c.editingDimension != null || state._editingDistance));

  @override
  bool consumesKey(_CmdIntent intent) => isEnabled(intent);

  @override
  Object? invoke(_CmdIntent intent) {
    state._run(intent);
    return null;
  }
}

class _Hint extends StatelessWidget {
  const _Hint({required this.text});
  final String text;
  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    return AnimatedSwitcher(
      duration: Motion.micro,
      child: GlassPlate(
        key: ValueKey(text),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: p.text,
          ),
        ),
      ),
    );
  }
}

class _DofCounter extends StatelessWidget {
  const _DofCounter({required this.c});
  final EditorController c;
  @override
  Widget build(BuildContext context) {
    final dof = c.sketch.dof;
    final full = dof == 0 && c.sketch.entities.isNotEmpty;
    final color = full ? BlueprintColors.line : BlueprintColors.underDefined;
    return Tooltip(
      message: 'Касание подсвечивает недоопределённую геометрию',
      child: Semantics(
        button: true,
        label: full ? 'Чертёж определён' : 'Свободно степеней: $dof',
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () {
            // подсветить недоопределённое = выбрать его
            c.selection
              ..clear()
              ..addAll(
                c.sketch.curves
                    .where((e) => !e.fullyConstrained)
                    .map((e) => e.id),
              );
            c.tapSelect(const Vec2(1e9, 1e9), 0, additive: true);
          },
          child: GlassPlate(
            minHeight: 40,
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                BsIconView(
                  full ? BsIcons.apply : BsIcons.skMove,
                  size: 16,
                  color: color,
                ),
                const SizedBox(width: 6),
                Text(
                  full ? 'Определено' : 'Свободно: $dof',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: color,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _MessagePlate extends StatelessWidget {
  const _MessagePlate({required this.c});
  final EditorController c;
  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final conflict = c.conflicting.isNotEmpty && c.session != null;
    return GlassCard(
      tint: conflict ? BlueprintColors.conflict : SemanticColors.warning,
      solid: true,
      padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.error_outline,
            color: conflict ? BlueprintColors.conflict : SemanticColors.warning,
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              c.message!,
              style: TextStyle(fontWeight: FontWeight.w600, color: p.text),
            ),
          ),
          if (conflict) ...[
            const SizedBox(width: 8),
            TextButton(
              onPressed: () => c.resolveConflict(makeReference: false),
              child: const Text('Удалить'),
            ),
            TextButton(
              onPressed: () => c.resolveConflict(makeReference: true),
              child: const Text('Сделать справочным'),
            ),
          ],
          GlassButton(
            icon: BsIcons.close,
            tooltip: 'Закрыть',
            small: true,
            onPressed: c.dismissMessage,
          ),
        ],
      ),
    );
  }
}

class _ShortcutsDialog extends StatefulWidget {
  const _ShortcutsDialog({required this.commands});
  final List<Command> commands;
  @override
  State<_ShortcutsDialog> createState() => _ShortcutsDialogState();
}

class _ShortcutsDialogState extends State<_ShortcutsDialog> {
  String _q = '';
  @override
  Widget build(BuildContext context) {
    const extra = [
      ('Esc', 'Отмена, снять выбор, выйти из инструмента'),
      ('Enter', 'Готово / поставить точку клавиатурным курсором'),
      ('Стрелки', 'Клавиатурный курсор (Shift — крупный шаг)'),
      ('Ctrl+= / Ctrl+-', 'Зум'),
      ('1–7', 'Стандартные виды (Модель)'),
      ('Ctrl+A', 'Выбрать всё'),
    ];
    final rows =
        [for (final c in widget.commands) (c.keyLabel!, c.label), ...extra]
            .where(
              (r) =>
                  _q.isEmpty ||
                  '${r.$1} ${r.$2}'.toLowerCase().contains(_q.toLowerCase()),
            )
            .toList();
    return Dialog(
      backgroundColor: Colors.transparent,
      child: GlassCard(
        solid: true,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520, maxHeight: 560),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Клавиши',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
              ),
              TextField(
                autofocus: true,
                decoration: const InputDecoration(
                  prefixIcon: BsIconView(BsIcons.search),
                  hintText: 'Поиск',
                ),
                onChanged: (v) => setState(() => _q = v),
              ),
              const SizedBox(height: 8),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final r in rows)
                      ListTile(
                        dense: true,
                        title: Text(r.$2),
                        trailing: Text(
                          r.$1,
                          style: const TextStyle(
                            fontFamily: kMonoFont,
                            fontFamilyFallback: kMonoFallback,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Сообщает высоту ребёнка после раскладки (лента инструментов).
/// Сообщает высоту ребёнка после каждой раскладки, где она изменилась
/// (смена вкладки ленты, перенос кнопок, шрифт) — не только при сборке.
class _MeasureHeight extends SingleChildRenderObjectWidget {
  const _MeasureHeight({required this.onHeight, required Widget super.child});
  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMeasureHeight(onHeight);

  @override
  void updateRenderObject(BuildContext context, _RenderMeasureHeight r) =>
      r.onHeight = onHeight;
}

class _RenderMeasureHeight extends RenderProxyBox {
  _RenderMeasureHeight(this.onHeight);
  ValueChanged<double> onHeight;
  double? _last;

  @override
  void performLayout() {
    super.performLayout();
    final h = size.height;
    if (h > 0 && h != _last) {
      _last = h;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (attached && _last == h) onHeight(h);
      });
    }
  }
}
