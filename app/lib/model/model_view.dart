import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:material_ui/material_ui.dart';

import '../core/core_api.dart';
import 'gpu_view.dart';
import 'light_view.dart';
import 'op_handles.dart';
import 'section.dart';
import '../canvas/blueprint_painter.dart' show paintPlacedImage;
import '../state/editor_controller.dart' show Sketch3d, SketchPick;
import 'pick.dart';
export 'pick.dart';
import '../theme/palette.dart';
import '../widgets/glass.dart';
import '../widgets/glass_dialog.dart';
import '../widgets/bs_icons.dart';

/// Режим отображения модели (сохраняется в настройках).
enum ModelDisplay {
  /// Серый материал, белые рёбра.
  shaded('Обычный', BsIcons.displayShaded),

  /// Как обычный, невидимые рёбра пунктиром.
  hiddenLines('С невидимыми рёбрами', BsIcons.displayHiddenLines),

  /// Чертёж: фон листа, белые линии, невидимые — пунктиром.
  drawing('Чертёж', BsIcons.displayDrawing),

  /// Только заливка: рёбра и очерк не рисуются.
  noEdges('Без рёбер', BsIcons.displayNoEdges),

  /// Модель освещают её источники света, с тенями.
  light('Свет и тени', BsIcons.displayLight);

  /// Режимы, где рисуются рёбра.
  bool get hasEdges => this != noEdges && this != light;

  const ModelDisplay(this.label, this.icon);
  final String label;
  final BsIcon icon;
}

/// Камера 3D-вида. Ортогональная по умолчанию (план UI, «Вид»).
@immutable
class Camera {
  const Camera({
    this.yaw = -math.pi / 4,
    this.pitch = 0.6155, // изометрия: atan(1/√2)
    this.scale = 4,
    this.target = const [0, 0, 0],
    this.pan = Offset.zero,
  });
  final double yaw;
  final double pitch;
  final double scale; // px на мм
  final List<double> target;
  final Offset pan;

  Camera copyWith({
    double? yaw,
    double? pitch,
    double? scale,
    List<double>? target,
    Offset? pan,
  }) => Camera(
    yaw: yaw ?? this.yaw,
    pitch: pitch ?? this.pitch,
    scale: scale ?? this.scale,
    target: target ?? this.target,
    pan: pan ?? this.pan,
  );

  static const iso = Camera();

  Map<String, Object?> toJson() => {
    'yaw': yaw,
    'pitch': pitch,
    'scale': scale,
    'target': target,
    'pan': [pan.dx, pan.dy],
  };

  static Camera? fromJson(Object? j) {
    if (j is! Map) return null;
    try {
      final t = (j['target'] as List).cast<num>();
      final p = (j['pan'] as List).cast<num>();
      return Camera(
        yaw: (j['yaw'] as num).toDouble(),
        pitch: (j['pitch'] as num).toDouble(),
        scale: (j['scale'] as num).toDouble(),
        target: [for (final v in t) v.toDouble()],
        pan: Offset(p[0].toDouble(), p[1].toDouble()),
      );
    } on Object {
      return null;
    }
  }

  /// Плавный переход: угол — по кратчайшему пути, масштаб — логарифмически.
  static Camera lerp(Camera a, Camera b, double t) {
    double ang(double x, double y) {
      var d = (y - x) % (2 * math.pi);
      if (d > math.pi) d -= 2 * math.pi;
      return x + d * t;
    }

    double l(double x, double y) => x + (y - x) * t;
    return Camera(
      yaw: ang(a.yaw, b.yaw),
      pitch: l(a.pitch, b.pitch),
      scale: math.exp(l(math.log(a.scale), math.log(b.scale))),
      target: [for (var i = 0; i < 3; i++) l(a.target[i], b.target[i])],
      pan: Offset.lerp(a.pan, b.pan, t)!,
    );
  }

  /// Взгляд по нормали плоскости чертежа: [center] (точка мира) — в
  /// центре экрана, ось X чертежа по возможности вправо.
  static Camera facing(
    List<double> normal,
    List<double> xDir,
    List<double> center,
    double scale,
  ) {
    final n = normal;
    final pitch = math.asin(n[2].clamp(-1.0, 1.0));
    final yaw = n[2].abs() > 0.999
        ? math.atan2(-xDir[1], xDir[0])
        : math.atan2(-n[0], -n[1]);
    return Camera(yaw: yaw, pitch: pitch, scale: scale, target: center);
  }

  /// Стандартные виды 1–7: спереди, сзади, сверху, снизу, слева, справа, изо.
  static Camera standard(int i, Camera c) => switch (i) {
    1 => c.copyWith(yaw: 0, pitch: 0),
    2 => c.copyWith(yaw: math.pi, pitch: 0),
    3 => c.copyWith(yaw: 0, pitch: math.pi / 2),
    4 => c.copyWith(yaw: 0, pitch: -math.pi / 2),
    5 => c.copyWith(yaw: math.pi / 2, pitch: 0),
    6 => c.copyWith(yaw: -math.pi / 2, pitch: 0),
    _ => c.copyWith(yaw: -math.pi / 4, pitch: 0.6155),
  };

  // Синусы последней камеры, для которой вызывался project.
  static double _tYaw = double.nan, _tPitch = double.nan;
  static double _tcy = 1, _tsy = 0, _tcp = 1, _tsp = 0;

  /// Мир (Z вверх) → экран: x вправо, y вниз, z — глубина (больше — ближе).
  (double, double, double) project(
    double x,
    double y,
    double z,
    Offset center,
  ) {
    x -= target[0];
    y -= target[1];
    z -= target[2];
    // синусы углов — один раз на камеру, а не на каждую из сотен тысяч точек
    if (yaw != _tYaw || pitch != _tPitch) {
      _tYaw = yaw;
      _tPitch = pitch;
      _tcy = math.cos(yaw);
      _tsy = math.sin(yaw);
      _tcp = math.cos(pitch);
      _tsp = math.sin(pitch);
    }
    final cy = _tcy, sy = _tsy, cp = _tcp, sp = _tsp;
    final rx = x * cy - y * sy;
    final ry = x * sy + y * cy; // глубина до наклона
    final up = z * cp + ry * sp;
    final depth = -ry * cp + z * sp;
    return (
      center.dx + pan.dx + rx * scale,
      center.dy + pan.dy - up * scale,
      depth,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is Camera &&
      other.yaw == yaw &&
      other.pitch == pitch &&
      other.scale == scale &&
      other.pan == pan &&
      other.target[0] == target[0] &&
      other.target[1] == target[1] &&
      other.target[2] == target[2];
  @override
  int get hashCode =>
      Object.hash(yaw, pitch, scale, pan, target[0], target[1], target[2]);
}

// ---------------------------------------------------------------------------
// Выбор граней и рёбер
// ---------------------------------------------------------------------------

/// Тело модели, которое закрывает то, что за ним: не
/// предпросмотр и не поддержка печати.
bool _isSolid(BodyMesh b) =>
    b.flags & (BodyFlags.preview | BodyFlags.previewCut | BodyFlags.support) ==
    0;

/// Что лежит под точкой экрана: ближайшее видимое ребро в радиусе [radius],
/// иначе передняя грань. Тела предпросмотра не выбираются.
ModelPick? hitTestScene(
  Scene scene,
  Camera cam,
  Size size,
  Offset at, {
  bool faces = true,
  bool edges = true,
  double radius = 12,
}) {
  final center = size.center(Offset.zero);
  // передняя грань под точкой
  var bestDepth = -double.infinity;
  // то же без поддержек печати: рёбра за ними видны, значит, и выбираются
  var solidDepth = -double.infinity;
  int? faceBody, faceTri;
  for (var bi = 0; bi < scene.bodies.length; bi++) {
    final b = scene.bodies[bi];
    if (b.flags & (BodyFlags.preview | BodyFlags.previewCut) != 0) continue;
    final n = b.positions.length ~/ 3;
    final xs = Float64List(n * 3);
    for (var i = 0; i < n; i++) {
      final (x, y, z) = cam.project(
        b.positions[i * 3],
        b.positions[i * 3 + 1],
        b.positions[i * 3 + 2],
        center,
      );
      xs[i * 3] = x;
      xs[i * 3 + 1] = y;
      xs[i * 3 + 2] = z;
    }
    for (var t = 0; t < b.nTriangles; t++) {
      final i0 = b.indices[t * 3] * 3,
          i1 = b.indices[t * 3 + 1] * 3,
          i2 = b.indices[t * 3 + 2] * 3;
      final x0 = xs[i0],
          y0 = xs[i0 + 1],
          x1 = xs[i1],
          y1 = xs[i1 + 1],
          x2 = xs[i2],
          y2 = xs[i2 + 1];
      final d = (y1 - y2) * (x0 - x2) + (x2 - x1) * (y0 - y2);
      if (d.abs() < 1e-9) continue;
      final w0 = ((y1 - y2) * (at.dx - x2) + (x2 - x1) * (at.dy - y2)) / d;
      final w1 = ((y2 - y0) * (at.dx - x2) + (x0 - x2) * (at.dy - y2)) / d;
      final w2 = 1 - w0 - w1;
      if (w0 < 0 || w1 < 0 || w2 < 0) continue;
      final z = w0 * xs[i0 + 2] + w1 * xs[i1 + 2] + w2 * xs[i2 + 2];
      if (z > solidDepth && b.flags & BodyFlags.support == 0) solidDepth = z;
      if (z > bestDepth) {
        bestDepth = z;
        faceBody = bi;
        faceTri = t;
      }
    }
  }

  if (edges) {
    // ребро должно быть не за передней гранью (допуск — пара пикселей глубины)
    final tol = math.max(0.05, 4 / cam.scale);
    var bestDist = radius;
    ModelPick? best;
    for (var bi = 0; bi < scene.bodies.length; bi++) {
      final b = scene.bodies[bi];
      if (!_isSolid(b)) continue;
      final e = b.edgePositions;
      for (var s = 0; s * 6 + 5 < e.length; s++) {
        final (ax, ay, az) = cam.project(
          e[s * 6],
          e[s * 6 + 1],
          e[s * 6 + 2],
          center,
        );
        final (bx, by, bz) = cam.project(
          e[s * 6 + 3],
          e[s * 6 + 4],
          e[s * 6 + 5],
          center,
        );
        final dx = bx - ax, dy = by - ay;
        final len2 = dx * dx + dy * dy;
        final u = len2 < 1e-9
            ? 0.0
            : (((at.dx - ax) * dx + (at.dy - ay) * dy) / len2).clamp(0.0, 1.0);
        final px = ax + dx * u - at.dx, py = ay + dy * u - at.dy;
        final dist = math.sqrt(px * px + py * py);
        if (dist >= bestDist) continue;
        final z = az + (bz - az) * u;
        if (z < solidDepth - tol) continue; // скрыто гранью
        final edge = s < b.segEdge.length ? b.segEdge[s] : -1;
        if (edge < 0) continue;
        bestDist = dist;
        best = ModelPick(
          PickKind.edge,
          b.bodyId,
          bi,
          edge,
          scene.edgeRef(bi, edge),
        );
      }
    }
    if (best != null) return best;
  }
  if (faces && faceBody != null) {
    final b = scene.bodies[faceBody];
    final f = faceTri! < b.triFace.length ? b.triFace[faceTri] : -1;
    if (f >= 0)
      return ModelPick(
        PickKind.face,
        b.bodyId,
        faceBody,
        f,
        scene.faceRef(faceBody, f),
      );
  }
  return null;
}

/// 3D-вид режима Модель. Пока у ядра нет нативного рендерера, UI рисует
/// сцену сам из буферов bs_scene (ffi-api.md, раздел 10).
/// Линия, которую можно выбрать касанием в 3D (ось вращения): ось начала
/// координат (бесконечная) или отрезок чертежа.
class PickLine {
  const PickLine(this.ref, this.label, this.a, this.b, {this.infinite = false});
  final String ref;
  final String label;
  final List<double> a, b;
  final bool infinite;
}

/// Расстояние от точки до отрезка (или прямой) на экране.
double _segDist(Offset p, Offset a, Offset b, {bool infinite = false}) {
  final d = b - a;
  final l2 = d.dx * d.dx + d.dy * d.dy;
  if (l2 < 1e-9) return (p - a).distance;
  var t = ((p.dx - a.dx) * d.dx + (p.dy - a.dy) * d.dy) / l2;
  if (!infinite) t = t.clamp(0.0, 1.0);
  return (p - (a + d * t)).distance;
}

class ModelView extends StatefulWidget {
  const ModelView({
    super.key,
    required this.scene,
    required this.camera,
    required this.safeArea,
    this.highlightSketch,
    this.lightMode = false,
    this.onTapEmpty,
    this.picks = const [],
    this.pickFaces = false,
    this.pickEdges = false,
    this.pickScene,
    this.pickSceneEdges = const {},
    this.hiddenSketches = const {},
    this.onPick,
    this.onPickChain,
    this.onContextMenu,
    this.pickLines = const [],
    this.selectedLine,
    this.onPickLine,
    this.extraPlane,
    this.fitOnStart = true,
    this.sketch3d = const [],
    this.sketchPoints = const [],
    this.sketchPicks = const [],
    this.onPickSketch,
    this.focusSketch,
    this.focusPlane,
    this.showHiddenEdges = false,
    this.display = ModelDisplay.shaded,
    this.onHoverSketch,
    this.onOpenSketch,
    this.handles = const [],
    this.onHandle,
    this.images = const [],
    this.selectedLight,
    this.onPickLight,
    this.onOpenLight,
    this.sceneMoving = false,
  });

  /// Сцена меняется каждый кадр (двигают разрез): рисуем как при вращении.
  final bool sceneMoving;

  /// Фото на плоскостях.
  final List<(PlacedImage, ui.Image)> images;

  /// Выбранный источник света (id операции); касание по источнику и
  /// двойное касание.
  final int? selectedLight;
  final ValueChanged<int>? onPickLight;
  final ValueChanged<int>? onOpenLight;

  /// Стрелки операции: тянут — меняется параметр (с привязкой к вершинам
  /// и рёбрам модели). [onHandle] с done = true — отпустили.
  final List<OpHandle> handles;
  final void Function(OpHandle h, double value, bool done)? onHandle;

  /// Подсвеченный чертёж: синий лист с сеткой 1 см по его плоскости.
  final int? focusSketch;
  final SketchPlane? focusPlane;

  /// Невидимые рёбра — пунктиром.
  final bool showHiddenEdges;

  /// Режим отображения: обычный, с невидимыми рёбрами, чертёж.
  final ModelDisplay display;

  /// Наведение указателя на линию чертежа (null — ушёл).
  final ValueChanged<int?>? onHoverSketch;

  /// Двойное касание по линии чертежа — открыть его.
  final ValueChanged<int>? onOpenSketch;

  /// Чертежи в 3D: касание по линии или внутри замкнутой области
  /// вызывает [onPickSketch] (раньше рёбер и граней модели).
  final List<Sketch3d> sketch3d;

  /// Все видимые чертежи — для точек чертежей в 3D.
  final List<Sketch3d> sketchPoints;
  final List<SketchPick> sketchPicks;
  final ValueChanged<SketchPick>? onPickSketch;

  /// Плоскость предпросмотра (новая опорная плоскость).
  final Datum? extraPlane;

  /// Вписать модель при первом показе (не нужно, если камера восстановлена).
  final bool fitOnStart;

  /// Выбор линии (ось вращения): кандидаты, выбранная, обработчик.
  final List<PickLine> pickLines;
  final String? selectedLine;
  final ValueChanged<PickLine>? onPickLine;

  final Set<int> hiddenSketches;

  /// Какие рёбра [pickScene] рисовать пунктиром (bodyId → индексы).
  final Map<int, Set<int>> pickSceneEdges;

  /// Сцена для выбора рёбер (состояние «до операции» при правке): её
  /// рёбра рисуются поверх, выбор и подсветка идут по ней.
  final Scene? pickScene;

  /// Подсвеченные грани и рёбра.
  final List<ModelPick> picks;
  final bool pickFaces;
  final bool pickEdges;

  /// Касание без перемещения: что под пальцем (null — пусто).
  final ValueChanged<ModelPick?>? onPick;

  /// Двойное касание по ребру: выбрать путь (гладкую цепочку рёбер).
  /// Без него (или мимо рёбер) двойное касание вписывает модель.
  final ValueChanged<ModelPick>? onPickChain;

  /// ПКМ без перемещения: экранная точка и что под ней (тело, грань, ребро).
  final void Function(Offset global, ModelPick? pick)? onContextMenu;

  final Scene? scene;
  final ValueNotifier<Camera> camera;
  final Rect Function(Size) safeArea;
  final int? highlightSketch;
  final bool lightMode;
  final VoidCallback? onTapEmpty;

  @override
  State<ModelView> createState() => ModelViewState();
}

class ModelViewState extends State<ModelView> {
  final _ptrs = <int, Offset>{};
  final _btns = <int, int>{};

  /// Боковые кнопки пера (primary — она же «правая кнопка мыши» у многих перьев).
  static const _barrelButtons = kPrimaryStylusButton | kSecondaryStylusButton;

  /// Сглаженная позиция пера (EMA по предыдущей): при удержании координата
  /// пера «плавает», и без сглаживания удержание не доживает до меню.
  Offset _smoothOf(PointerEvent e) {
    final prev = _ptrs[e.pointer];
    if (prev == null) return e.localPosition;
    if (e.kind != PointerDeviceKind.stylus &&
        e.kind != PointerDeviceKind.invertedStylus) {
      return e.localPosition;
    }
    return prev + (e.localPosition - prev) * 0.45;
  }

  /// Контекстное меню по точке (удержание и кнопка пера — одно и то же).
  void _openMenuAt(Offset local, Offset global) {
    _tapValid = false;
    _tapDown = null;
    _hold?.cancel();
    HapticFeedback.mediumImpact();
    final s = widget.scene;
    widget.onContextMenu?.call(
      global,
      s == null ? null : hitTestScene(s, _cam, _size, local, radius: 14),
    );
  }

  // --- стрелки операции ---
  OpHandle? _handle;
  int? _handlePointer;
  Offset _handleDown = Offset.zero;
  double _handleV0 = 0, _handleV = 0;
  bool _handleMoved = false;
  Duration _handleT = Duration.zero;
  double _handleSpeed = 0;
  Offset? _snapScreen;

  /// Вершина (приоритет) или точка ребра модели под указателем: мировая
  /// точка и её место на экране. Тело, которое строится, не в счёт.
  (List<double>, Offset)? _snapWorld(Offset at) {
    final sc = widget.pickScene ?? widget.scene;
    if (sc == null || _size.isEmpty) return null;
    final c = _size.center(Offset.zero);
    (List<double>, Offset)? vert, edge;
    var vd = 14.0, ed = 9.0;
    for (final b in sc.bodies) {
      if (!_isSolid(b)) continue;
      final e = b.edgePositions;
      for (var i = 0; i + 5 < e.length; i += 6) {
        final pa = _cam.project(e[i], e[i + 1], e[i + 2], c);
        final pb = _cam.project(e[i + 3], e[i + 4], e[i + 5], c);
        final a = Offset(pa.$1, pa.$2), bb = Offset(pb.$1, pb.$2);
        for (final (q, w) in [
          (a, [e[i], e[i + 1], e[i + 2]]),
          (bb, [e[i + 3], e[i + 4], e[i + 5]]),
        ]) {
          final d = (q - at).distance;
          if (d < vd) {
            vd = d;
            vert = (w.map((x) => x.toDouble()).toList(), q);
          }
        }
        final ab = bb - a;
        final l2 = ab.dx * ab.dx + ab.dy * ab.dy;
        if (l2 < 1e-9) continue;
        final t = (((at - a).dx * ab.dx + (at - a).dy * ab.dy) / l2).clamp(
          0.0,
          1.0,
        );
        final q = a + ab * t;
        final d = (q - at).distance;
        if (d < ed) {
          ed = d;
          edge = (
            [
              for (var k = 0; k < 3; k++)
                e[i + k] + (e[i + 3 + k] - e[i + k]) * t,
            ],
            q,
          );
        }
      }
    }
    return vert ?? edge;
  }

  /// Сцена, у которой рёбра при вращении не успевают за кадром.
  static bool _heavy(Scene? s) {
    if (s == null) return false;
    var n = 0;
    for (final b in s.bodies) {
      n += b.nTriangles;
    }
    return n > kHeavySceneTriangles;
  }

  /// Грани из z-буфера: готовая картинка и ключ, который ждёт расчёта.
  FaceImage? _faces;
  FaceKey? _wantFaces;
  bool _rasterBusy = false;

  /// Отключить z-буфер (тесты отрисовки «художником»).
  @visibleForTesting
  static bool debugDisableFaceRaster = false;

  /// Освещённый вид (режим «Свет и тени»).
  late final _lit = LitPicture(() {
    if (mounted) setState(() {});
  });

  void _requestFaces(FaceKey k) {
    if (_faces?.key == k || _wantFaces == k) return;
    _wantFaces = k;
    if (!_rasterBusy) _runRaster();
  }

  void _runRaster() {
    final k = _wantFaces;
    if (k == null || !mounted) return;
    _rasterBusy = true;
    final px = gpuRasterFaces(k) ?? rasterFaces(k);
    final w = math.max(1, (k.size.width * k.res).round());
    final h = math.max(1, (k.size.height * k.res).round());
    ui.decodeImageFromPixels(px, w, h, ui.PixelFormat.rgba8888, (img) {
      _rasterBusy = false;
      if (!mounted) {
        img.dispose();
        return;
      }
      final old = _faces;
      setState(() => _faces = FaceImage(img, k));
      // старую картинку освобождаем после кадра с новой
      if (old != null)
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => old.image.dispose(),
        );
      if (_wantFaces != k) {
        _runRaster();
      } else {
        _wantFaces = null;
      }
    });
  }

  @override
  void dispose() {
    _hold?.cancel();
    _lit.clear();
    _faces?.image.dispose();
    _faces = null;
    super.dispose();
  }

  int? _orbitPointer;
  bool _panMode = false;
  double _pinchDist = 0;
  Offset _pinchFocal = Offset.zero;
  Size _size = Size.zero;
  bool _moving = false;

  // касание: палец почти не сдвинулся и был один
  Offset? _tapDown;
  bool _tapValid = false;

  bool _secondary = false;

  /// Удержание пальцем/пером: меню (как ПКМ).
  Timer? _hold;
  Duration? _lastTap;
  Offset? _lastTapAt;

  /// Чертёж, чья линия под точкой (по проводам сцены), или null.
  int? _sketchAt(Offset at, double r) {
    final s = widget.scene;
    if (s == null || _size.isEmpty) return null;
    final center = _size.center(Offset.zero);
    int? best;
    var bd = r;
    for (final w in s.sketches) {
      for (var i = 0; i + 5 < w.positions.length; i += 6) {
        final a = _cam.project(
          w.positions[i],
          w.positions[i + 1],
          w.positions[i + 2],
          center,
        );
        final b = _cam.project(
          w.positions[i + 3],
          w.positions[i + 4],
          w.positions[i + 5],
          center,
        );
        final d = _segDist(at, Offset(a.$1, a.$2), Offset(b.$1, b.$2));
        if (d < bd) {
          bd = d;
          best = w.featureId;
        }
      }
    }
    return best;
  }

  /// [now] — время самого касания: пока модель рисуется, обработчик опаздывает.
  void _tapAt(Offset at, Duration now) {
    final dbl =
        _lastTap != null &&
        now - _lastTap! < const Duration(milliseconds: 350) &&
        (at - _lastTapAt!).distance < 24;
    _lastTap = dbl ? null : now;
    _lastTapAt = at;
    final onLight = dbl ? widget.onOpenLight : widget.onPickLight;
    if (onLight != null) {
      final id = hitLight(
        widget.scene?.lights ?? const [],
        _cam,
        _size.center(Offset.zero),
        at,
        HardwareKeyboard.instance.isShiftPressed ? 8 : 14,
      );
      if (id != null) {
        onLight(id);
        return;
      }
    }
    if (dbl) {
      // двойное касание по линии чертежа — открыть чертёж
      final open = widget.onOpenSketch;
      if (open != null && !widget.pickEdges) {
        final id = _sketchAt(
          at,
          HardwareKeyboard.instance.isShiftPressed ? 8 : 14,
        );
        if (id != null) {
          open(id);
          return;
        }
      }
      final s = widget.pickScene ?? widget.scene;
      final chain = widget.onPickChain;
      if (chain != null && s != null && widget.pickEdges) {
        final touch = !(HardwareKeyboard.instance.isShiftPressed);
        final p = hitTestScene(
          s,
          _cam,
          _size,
          at,
          faces: false,
          edges: true,
          radius: touch ? 14 : 8,
        );
        if (p != null) {
          chain(p);
          return;
        }
      }
      fitAll();
      return;
    }
    // сначала линии-кандидаты (оси, отрезки чертежа), потом рёбра модели
    if (widget.pickLines.isNotEmpty && widget.onPickLine != null) {
      final touch = !(HardwareKeyboard.instance.isShiftPressed);
      final r = touch ? 14.0 : 8.0;
      final center = _size.center(Offset.zero);
      PickLine? best;
      var bd = r, bz = double.negativeInfinity;
      for (final l in widget.pickLines) {
        final a = _cam.project(l.a[0], l.a[1], l.a[2], center);
        final b = _cam.project(l.b[0], l.b[1], l.b[2], center);
        final d = _segDist(
          at,
          Offset(a.$1, a.$2),
          Offset(b.$1, b.$2),
          infinite: l.infinite,
        );
        // одна за другой (вид сверху) — берётся ближняя
        if (d < bd - 1 || (d < bd + 1 && d < r && a.$3 > bz)) {
          bd = d;
          bz = a.$3;
          best = l;
        }
      }
      if (best != null) {
        widget.onPickLine!(best);
        return;
      }
    }
    final sp = widget.onPickSketch;
    if (sp != null && widget.sketch3d.isNotEmpty) {
      final hit = _hitSketch(
        at,
        HardwareKeyboard.instance.isShiftPressed ? 8 : 14,
      );
      if (hit != null) {
        sp(hit);
        return;
      }
    }
    final s = widget.pickScene ?? widget.scene;
    final cb = widget.onPick;
    if (cb == null || s == null || (!widget.pickFaces && !widget.pickEdges))
      return;
    final touch = !(HardwareKeyboard.instance.isShiftPressed);
    cb(
      hitTestScene(
        s,
        _cam,
        _size,
        at,
        faces: widget.pickFaces,
        edges: widget.pickEdges,
        radius: touch ? 14 : 8,
      ),
    );
  }

  /// Линия или область чертежа под точкой, не закрытая телом. Линия
  /// важнее области; из вложенных областей — самая маленькая.
  SketchPick? _hitSketch(Offset at, double r) {
    final center = _size.center(Offset.zero);
    final sc = widget.scene;
    final zb = sc == null
        ? null
        : _DepthBuffer.of(sc, _cam, center, _size, const []);
    (double, double, double) pr(List<double> p) =>
        _cam.project(p[0], p[1], p[2], center);
    SketchPick? best;
    // сначала точки чертежа: они мельче линий
    var pd = r;
    for (final sk in widget.sketch3d) {
      for (final pt in sk.points) {
        final q = pr(pt.p);
        final d = (Offset(q.$1, q.$2) - at).distance;
        if (d >= pd) continue;
        if (zb != null && !zb.visible(q.$1, q.$2, q.$3)) continue;
        pd = d;
        best = SketchPick.curve(sk.sketchId, pt.id);
      }
    }
    if (best != null) return best;
    var bd = r;
    for (final sk in widget.sketch3d) {
      for (final cv in sk.curves) {
        for (var i = 0; i + 1 < cv.pts.length; i++) {
          final a = pr(cv.pts[i]), b = pr(cv.pts[i + 1]);
          final pa = Offset(a.$1, a.$2), pb = Offset(b.$1, b.$2);
          final d = _segDist(at, pa, pb);
          if (d >= bd) continue;
          final ab = pb - pa;
          final l2 = ab.distanceSquared;
          final t = l2 == 0
              ? 0.0
              : (((at - pa).dx * ab.dx + (at - pa).dy * ab.dy) / l2).clamp(
                  0.0,
                  1.0,
                );
          final q = pa + ab * t;
          if (zb != null && !zb.visible(q.dx, q.dy, a.$3 + (b.$3 - a.$3) * t))
            continue;
          bd = d;
          best = SketchPick.curve(sk.sketchId, cv.id);
        }
      }
    }
    if (best != null) return best;
    var bestArea = double.infinity;
    for (final sk in widget.sketch3d) {
      for (final p in sk.profiles) {
        if (p.outer.length < 3) continue;
        final outer = [for (final v in p.outer) pr(v)];
        if (!_inPoly(at, outer) ||
            p.holes.any((h) => _inPoly(at, [for (final v in h) pr(v)])))
          continue;
        final area = _area(outer).abs();
        if (area < 1 || area >= bestArea) continue;
        final d = _planeDepth(outer, at);
        if (zb != null && d != null && !zb.visible(at.dx, at.dy, d)) continue;
        bestArea = area;
        best = SketchPick.profile(sk.sketchId, p.id);
      }
    }
    return best;
  }

  static bool _inPoly(Offset p, List<(double, double, double)> poly) {
    var inside = false;
    for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
      final (xi, yi, _) = poly[i];
      final (xj, yj, _) = poly[j];
      if ((yi > p.dy) != (yj > p.dy) &&
          p.dx < (xj - xi) * (p.dy - yi) / (yj - yi) + xi)
        inside = !inside;
    }
    return inside;
  }

  static double _area(List<(double, double, double)> poly) {
    var a = 0.0;
    for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
      a += poly[j].$1 * poly[i].$2 - poly[i].$1 * poly[j].$2;
    }
    return a / 2;
  }

  /// Глубина плоского многоугольника в точке экрана (аффинно по трём
  /// вершинам, не лежащим на одной прямой).
  static double? _planeDepth(List<(double, double, double)> poly, Offset at) {
    final a = poly[0];
    for (var i = 1; i < poly.length; i++) {
      for (var j = i + 1; j < poly.length; j++) {
        final b = poly[i], c = poly[j];
        final det =
            (b.$1 - a.$1) * (c.$2 - a.$2) - (c.$1 - a.$1) * (b.$2 - a.$2);
        if (det.abs() < 1) continue;
        final u =
            ((at.dx - a.$1) * (c.$2 - a.$2) - (c.$1 - a.$1) * (at.dy - a.$2)) /
            det;
        final v =
            ((b.$1 - a.$1) * (at.dy - a.$2) - (at.dx - a.$1) * (b.$2 - a.$2)) /
            det;
        return a.$3 + u * (b.$3 - a.$3) + v * (c.$3 - a.$3);
      }
    }
    return null;
  }

  Camera get _cam => widget.camera.value;
  set _cam(Camera c) => widget.camera.value = c;

  void fitAll() {
    final s = widget.scene;
    if (s == null || _size.isEmpty) return;
    var mn = [double.infinity, double.infinity, double.infinity];
    var mx = [-double.infinity, -double.infinity, -double.infinity];
    void add(double x, double y, double z) {
      mn = [math.min(mn[0], x), math.min(mn[1], y), math.min(mn[2], z)];
      mx = [math.max(mx[0], x), math.max(mx[1], y), math.max(mx[2], z)];
    }

    for (final b in s.bodies) {
      add(b.bboxMin[0], b.bboxMin[1], b.bboxMin[2]);
      add(b.bboxMax[0], b.bboxMax[1], b.bboxMax[2]);
    }
    for (final w in s.sketches) {
      for (var i = 0; i + 2 < w.positions.length; i += 3) {
        add(w.positions[i], w.positions[i + 1], w.positions[i + 2]);
      }
    }
    if (widget.display == ModelDisplay.light) {
      for (final l in s.lights) {
        add(l.position[0], l.position[1], l.position[2]);
      }
    }
    if (mn[0] == double.infinity) {
      mn = [-50, -50, 0];
      mx = [50, 50, 0];
    }
    final target = [
      (mn[0] + mx[0]) / 2,
      (mn[1] + mx[1]) / 2,
      (mn[2] + mx[2]) / 2,
    ];
    final diag = math.sqrt(
      math.pow(mx[0] - mn[0], 2) +
          math.pow(mx[1] - mn[1], 2) +
          math.pow(mx[2] - mn[2], 2),
    );
    final area = widget.safeArea(_size);
    final scale = math.min(area.width, area.height) * 0.8 / math.max(diag, 1);
    _cam = _cam.copyWith(
      target: target,
      scale: scale,
      pan: area.center - _size.center(Offset.zero),
    );
  }

  void standardView(int i) => _cam = Camera.standard(i, _cam);

  void zoomBy(double f) =>
      _cam = _cam.copyWith(scale: (_cam.scale * f).clamp(0.02, 500.0));

  /// Масштаб «пикселей на мм» вокруг центра (натуральная величина).
  void setScale(double pxPerMm) =>
      _zoomAt(_size.center(Offset.zero), pxPerMm / _cam.scale);

  void _zoomAt(Offset focal, double f) {
    final c = _size.center(Offset.zero) + _cam.pan;
    final ns = (_cam.scale * f).clamp(0.02, 500.0);
    final k = ns / _cam.scale;
    _cam = _cam.copyWith(scale: ns, pan: _cam.pan + (c - focal) * (k - 1));
  }

  void _orbit(Offset d) {
    _cam = _cam.copyWith(
      yaw: _cam.yaw - d.dx * 0.01,
      pitch: (_cam.pitch + d.dy * 0.01).clamp(-math.pi / 2, math.pi / 2),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, cons) {
        final first = _size.isEmpty;
        _size = cons.biggest;
        if (first && widget.fitOnStart) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) fitAll();
          });
        }
        final p = GlassPalette.of(context);
        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerHover: (e) {
            final cb = widget.onHoverSketch;
            if (cb != null) cb(_sketchAt(e.localPosition, 10));
          },
          onPointerDown: (e) {
            _ptrs[e.pointer] = e.localPosition;
            _btns[e.pointer] = e.buttons;
            // боковая кнопка пера — контекстное меню сразу, без удержания
            if (e.kind == PointerDeviceKind.stylus &&
                e.buttons & _barrelButtons != 0) {
              _openMenuAt(e.localPosition, e.position);
              return;
            }
            // стрелка операции под пальцем — тянем её, а не вращаем вид
            if (_ptrs.length == 1 && widget.onHandle != null) {
              for (final h in widget.handles) {
                if (HandleShape(h, _cam, _size).hit(
                  e.localPosition,
                  r: e.kind == PointerDeviceKind.touch ? 28 : 16,
                )) {
                  setState(() {
                    _handle = h;
                    _handlePointer = e.pointer;
                    _handleDown = e.localPosition;
                    _handleV0 = _handleV = h.value;
                    _handleMoved = false;
                    _handleT = e.timeStamp;
                    _handleSpeed = 0;
                    _snapScreen = null;
                  });
                  _tapValid = false;
                  _tapDown = null;
                  _orbitPointer = null;
                  return;
                }
              }
            }
            _moving = true;
            _tapDown = _ptrs.length == 1 ? e.localPosition : null;
            _tapValid = _ptrs.length == 1;
            _secondary =
                e.kind == PointerDeviceKind.mouse &&
                e.buttons & kSecondaryMouseButton != 0;
            _hold?.cancel();
            if (_ptrs.length == 1 &&
                e.kind != PointerDeviceKind.mouse &&
                widget.onContextMenu != null) {
              final local = e.localPosition;
              final global = e.position;
              _hold = Timer(const Duration(milliseconds: 500), () {
                if (!mounted || !_tapValid || _ptrs.length != 1) return;
                final cur = _ptrs[e.pointer] ?? local;
                _openMenuAt(cur, global - local + cur);
              });
            }
            if (_ptrs.length == 1) {
              _orbitPointer = e.pointer;
              // мышь: средняя — сдвиг, Shift + средняя — вращение (как в Fusion)
              _panMode =
                  e.kind == PointerDeviceKind.mouse &&
                  e.buttons & kMiddleMouseButton != 0 &&
                  !HardwareKeyboard.instance.isShiftPressed;
            } else {
              _orbitPointer = null;
              final pts = _ptrs.values.toList();
              _pinchDist = (pts[0] - pts[1]).distance;
              _pinchFocal = (pts[0] + pts[1]) / 2;
            }
          },
          onPointerMove: (e) {
            final prev = _ptrs[e.pointer];
            if (prev == null) return;
            final pos = _smoothOf(e);
            final delta = pos - prev;
            _ptrs[e.pointer] = pos;
            // боковая кнопка пера, нажатая уже после касания, — то же меню
            if (e.kind == PointerDeviceKind.stylus &&
                e.buttons & _barrelButtons != 0 &&
                (_btns[e.pointer] ?? 0) & _barrelButtons == 0) {
              _btns[e.pointer] = e.buttons;
              _openMenuAt(pos, e.position - e.localPosition + pos);
              return;
            }
            _btns[e.pointer] = e.buttons;
            final slop = e.kind == PointerDeviceKind.stylus ? 16.0 : 8.0;
            if (_tapDown != null && (pos - _tapDown!).distance > slop) {
              _tapValid = false;
              _hold?.cancel();
            }
            // перо ещё «держит» потенциальное удержание: внутри допуска
            // не вращаем вид — иначе дрейф координаты запускал орбиту
            // раньше, чем срабатывало меню.
            if (_hold != null &&
                _tapValid &&
                e.kind == PointerDeviceKind.stylus &&
                _tapDown != null &&
                (pos - _tapDown!).distance <= slop) {
              return;
            }
            final h = _handle;
            if (h != null && e.pointer == _handlePointer) {
              if ((pos - _handleDown).distance > 4) _handleMoved = true;
              if (!_handleMoved) return;
              // скорость пальца: быстрая протяжка — крупный шаг
              final dt = (e.timeStamp - _handleT).inMicroseconds / 1000.0;
              _handleT = e.timeStamp;
              if (dt > 0) {
                final sp = delta.distance / dt; // px/мс
                _handleSpeed = _handleSpeed * 0.6 + sp * 0.4;
              }
              final fast = _handleSpeed > 1.2;
              var v = HandleShape.drag(
                h,
                _cam,
                _size,
                _handleDown,
                pos,
                _handleV0,
              );
              final sn = h.snap ? _snapWorld(pos) : null;
              _snapScreen = null;
              if (sn != null) {
                v = h.valueOf(sn.$1, near: v);
                _snapScreen = sn.$2;
              } else {
                v = HandleShape.quantize(h, v, fast: fast);
              }
              v = h.clamp(v);
              setState(() => _handleV = v);
              widget.onHandle?.call(h, v, false);
              return;
            }
            if (_ptrs.length >= 2) {
              final pts = _ptrs.values.toList();
              final d = (pts[0] - pts[1]).distance;
              final f = (pts[0] + pts[1]) / 2;
              _cam = _cam.copyWith(pan: _cam.pan + (f - _pinchFocal));
              if (_pinchDist > 0) _zoomAt(f, d / _pinchDist);
              _pinchDist = d;
              _pinchFocal = f;
            } else if (e.pointer == _orbitPointer) {
              if (_panMode) {
                _cam = _cam.copyWith(pan: _cam.pan + delta);
              } else {
                _orbit(delta);
              }
            }
          },
          onPointerUp: (e) {
            _hold?.cancel();
            _ptrs.remove(e.pointer);
            _btns.remove(e.pointer);
            final h = _handle;
            if (h != null && e.pointer == _handlePointer) {
              // касание стрелки без протяжки ничего не меняет
              if (_handleMoved) widget.onHandle?.call(h, _handleV, true);
              setState(() {
                _handle = null;
                _handlePointer = null;
                _snapScreen = null;
                if (_ptrs.isEmpty) _moving = false;
              });
              return;
            }
            if (_ptrs.isEmpty &&
                _tapValid &&
                _tapDown != null &&
                e.kind != PointerDeviceKind.trackpad) {
              if (_secondary) {
                final s = widget.scene;
                final cb = widget.onContextMenu;
                if (cb != null) {
                  cb(
                    e.position,
                    s == null
                        ? null
                        : hitTestScene(
                            s,
                            _cam,
                            _size,
                            e.localPosition,
                            radius: 8,
                          ),
                  );
                }
              } else {
                _tapAt(e.localPosition, e.timeStamp);
              }
            }
            _tapValid = false;
            if (_ptrs.isEmpty) setState(() => _moving = false);
          },
          onPointerCancel: (e) {
            _hold?.cancel();
            _ptrs.remove(e.pointer);
            _btns.remove(e.pointer);
            if (e.pointer == _handlePointer) {
              final h = _handle!;
              if (_handleMoved) widget.onHandle?.call(h, _handleV0, true);
              setState(() {
                _handle = null;
                _handlePointer = null;
                _snapScreen = null;
              });
            }
          },
          onPointerSignal: (e) {
            if (e is PointerScrollEvent) {
              _zoomAt(
                e.localPosition,
                math.pow(1.0015, -e.scrollDelta.dy).toDouble(),
              );
            }
          },
          onPointerPanZoomUpdate: (e) {
            _cam = _cam.copyWith(pan: _cam.pan + e.panDelta);
            if (e.scale != 1) _zoomAt(e.localPosition, 1 + (e.scale - 1) * 0.1);
          },
          child: GestureDetector(
            child: Stack(
              children: [
                const Positioned.fill(child: GlassBackground()),
                Positioned.fill(
                  child: RepaintBoundary(
                    child: ValueListenableBuilder<Camera>(
                      valueListenable: widget.camera,
                      builder: (context, cam, _) {
                        final scene = widget.scene;
                        final moving = _moving || widget.sceneMoving;
                        final picks = widget.pickScene == null
                            ? widget.picks
                            : const <ModelPick>[];
                        FaceImage? faces;
                        var drawCam = cam;
                        var lit = false;
                        if (scene != null &&
                            !debugDisableFaceRaster &&
                            !_size.isEmpty) {
                          final dpr =
                              MediaQuery.maybeDevicePixelRatioOf(context) ??
                              1.0;
                          final gpu = GpuView.instance != null;
                          // при вращении — 1 px на логическую точку (с
                          // видеокартой — чуть чётче), в покое — чётче
                          final res = moving
                              ? (gpu ? math.min(dpr, 1.5) : 1.0)
                              : math.min(dpr, 2.0);
                          final drawing =
                              widget.display == ModelDisplay.drawing;
                          // тяжёлая модель при вращении: рёбра рисует
                          // видеокарта прямо в картинке граней
                          final edges = widget.display.hasEdges;
                          final gpuEdges =
                              gpu &&
                              moving &&
                              (edges ||
                                  picks.any((x) => x.kind == PickKind.edge)) &&
                              (widget.lightMode || _heavy(widget.scene));
                          final k = FaceKey(
                            scene,
                            cam,
                            _size,
                            res,
                            picks,
                            edges: gpuEdges
                                ? !edges
                                      ? const GpuEdgeStyle.onlySelected(
                                          BlueprintColors.selected,
                                        )
                                      : GpuEdgeStyle(
                                          contours: !widget.sceneMoving,
                                          color: Colors.white.withValues(
                                            alpha: 0.95,
                                          ),
                                          selected: BlueprintColors.selected,
                                          smooth: Colors.white.withValues(
                                            alpha: _kSmoothAlpha,
                                          ),
                                          smoothWidth: _kSmoothWidth,
                                          hidden:
                                              widget.showHiddenEdges ||
                                                  (widget.display !=
                                                          ModelDisplay.shaded &&
                                                      widget.display.hasEdges)
                                              ? Colors.white.withValues(
                                                  alpha: 0.5,
                                                )
                                              : null,
                                        )
                                : null,
                            drawingFill: drawing
                                ? BlueprintColors.forBrightness(
                                    p.isDark
                                        ? Brightness.dark
                                        : Brightness.light,
                                  ).background
                                : null,
                          );
                          // без включённых источников освещать нечем — вид
                          // остаётся обычным
                          lit =
                              widget.display == ModelDisplay.light &&
                              scene is! SectionScene &&
                              scene.lights.any((l) => l.on);
                          final litKey = !lit
                              ? null
                              : FaceKey(
                                  scene,
                                  cam,
                                  _size,
                                  math.min(dpr, 2.0),
                                  picks,
                                );
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            if (!mounted) return;
                            if (litKey == null) {
                              _lit.clear();
                            } else {
                              _lit.request(litKey);
                            }
                            // пока освещённой картинки нет — обычная
                            if (litKey == null ||
                                _lit.image?.key.size != _size) {
                              _requestFaces(k);
                            }
                          });
                          final li = lit ? _lit.image : null;
                          final f = _faces;
                          if (li != null && li.key.size == _size) {
                            // после правки модели прежняя картинка остаётся,
                            // пока не готова новая: вид не мигает
                            faces = li;
                            drawCam = li.key.camera;
                          } else if (f != null &&
                              (identical(f.key.scene, scene) ||
                                  widget.sceneMoving) &&
                              f.key.size == _size &&
                              listEquals(f.key.picks, picks) &&
                              f.key.drawingFill == k.drawingFill) {
                            // рисуем всё с камерой картинки — рёбра совпадают с гранями
                            faces = f;
                            drawCam = f.key.camera;
                          }
                        }
                        return CustomPaint(
                          painter: ScenePainter(
                            faces: faces,
                            images: widget.images,
                            focusSketch: widget.focusSketch,
                            focusPlane: widget.focusPlane,
                            showHiddenEdges:
                                widget.showHiddenEdges ||
                                (widget.display != ModelDisplay.shaded &&
                                    widget.display.hasEdges),
                            drawing: widget.display == ModelDisplay.drawing,
                            edges: widget.display.hasEdges,
                            lit: lit && identical(faces, _lit.image),
                            lights: scene?.lights ?? const [],
                            selectedLight: widget.selectedLight,
                            scene: widget.scene,
                            camera: drawCam,
                            dark: p.isDark,
                            highlightSketch: widget.highlightSketch,
                            // тяжёлая модель: при вращении без рёбер
                            // (проверка их видимости — самое дорогое)
                            coarse:
                                moving &&
                                (widget.lightMode || _heavy(widget.scene)),
                            picks: widget.pickScene == null
                                ? widget.picks
                                : const [],
                            ghost: widget.pickScene,
                            ghostPicks: widget.pickScene == null
                                ? const []
                                : widget.picks,
                            ghostEdges: widget.pickSceneEdges,
                            hiddenSketches: widget.hiddenSketches,
                            pickLines: widget.pickLines,
                            selectedLine: widget.selectedLine,
                            extraPlane: widget.extraPlane,
                            sketch3d: widget.sketch3d,
                            sketchPoints: widget.sketchPoints,
                            sketchPicks: widget.sketchPicks,
                          ),
                        );
                      },
                    ),
                  ),
                ),
                if (widget.handles.isNotEmpty)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: ValueListenableBuilder<Camera>(
                        valueListenable: widget.camera,
                        builder: (context, cam, _) => CustomPaint(
                          painter: HandlesPainter(
                            handles: widget.handles,
                            camera: cam,
                            active: _handle?.id,
                            activeValue: _handle == null ? null : _handleV,
                            snapAt: _snapScreen,
                            dark: p.isDark,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Рисует сцену: тела (плоская заливка с освещением), рёбра, скетчи, оси.
class ScenePainter extends CustomPainter {
  ScenePainter({
    required this.scene,
    required this.camera,
    required this.dark,
    this.highlightSketch,
    this.coarse = false,
    this.picks = const [],
    this.ghost,
    this.ghostPicks = const [],
    this.ghostEdges = const {},
    this.hiddenSketches = const {},
    this.pickLines = const [],
    this.selectedLine,
    this.extraPlane,
    this.sketch3d = const [],
    this.sketchPoints = const [],
    this.sketchPicks = const [],
    this.faces,
    this.focusSketch,
    this.focusPlane,
    this.showHiddenEdges = false,
    this.drawing = false,
    this.edges = true,
    this.images = const [],
    this.lit = false,
    this.lights = const [],
    this.selectedLight,
  });

  /// Фото на плоскостях; за телами или перед ними — смотря с какой
  /// стороны от плоскости тела и зритель.
  final List<(PlacedImage, ui.Image)> images;

  /// Источники света; [lit] — картинка граней уже освещена ими.
  final List<SceneLight> lights;
  final int? selectedLight;
  final bool lit;

  /// Рёбра тел и очерк; false (режим «Без рёбер») — только выбранные рёбра.
  final bool edges;

  /// Режим «чертёж»: фон листа, белые линии.
  final bool drawing;
  final int? focusSketch;
  final SketchPlane? focusPlane;
  final bool showHiddenEdges;

  /// Грани из z-буфера (если есть — заливка «художником» не нужна).
  final FaceImage? faces;
  final Datum? extraPlane;
  final List<PickLine> pickLines;

  /// Чертежи в 3D и выбранные в них области и линии.
  final List<Sketch3d> sketch3d;
  final List<Sketch3d> sketchPoints;
  final List<SketchPick> sketchPicks;
  final String? selectedLine;

  /// Скетчи, уже использованные операциями: в 3D не рисуются (иначе их
  /// линии видны сквозь тела).
  final Set<int> hiddenSketches;
  final Map<int, Set<int>> ghostEdges;
  final List<ModelPick> picks;

  /// Сцена «до операции»: только её рёбра, пунктиром, с выбором.
  final Scene? ghost;
  final List<ModelPick> ghostPicks;
  final Scene? scene;
  final Camera camera;
  final bool dark;
  final int? highlightSketch;
  final bool coarse;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    if (drawing) {
      canvas.drawRect(
        Offset.zero & size,
        Paint()
          ..color = BlueprintColors.forBrightness(
            dark ? Brightness.dark : Brightness.light,
          ).background,
      );
    }
    _paintAxes(canvas, center);
    final s = scene;
    if (s == null) {
      _paintImages(canvas, center, null, front: false);
      _paintPickLines(canvas, center, size);
      return;
    }

    // свет — со стороны зрителя, чуть сверху
    final cy = math.cos(camera.yaw), sy = math.sin(camera.yaw);
    final cp = math.cos(camera.pitch), sp = math.sin(camera.pitch);
    final view = [-sy * cp, -cy * cp, sp]; // направление на зрителя
    _paintImages(canvas, center, s, front: false);
    // лист подсвеченного чертежа — под телами (тела его закрывают)
    _paintFocusSheet(canvas, center, s, lines: false);
    final f = faces;
    if (f != null) {
      canvas.drawImageRect(
        f.image,
        Rect.fromLTWH(
          0,
          0,
          f.image.width.toDouble(),
          f.image.height.toDouble(),
        ),
        Offset.zero & size,
        Paint()..filterQuality = FilterQuality.medium,
      );
    }
    bool support(BodyMesh b) => b.flags & BodyFlags.support != 0;
    for (final b in [
      ...s.bodies.where((b) => !support(b)),
      ...s.bodies.where(support),
    ]) {
      // модель — из z-буфера; предпросмотр (полупрозрачный) — поверх
      if (f != null &&
          b.flags & (BodyFlags.preview | BodyFlags.previewCut) == 0)
        continue;
      _paintBody(canvas, center, b, view);
    }
    // опорные плоскости операций (начало координат не рисуем)
    for (final d in s.datums) {
      if (d.type == 1 &&
          d.featureId != 0 &&
          d.flags & 1 != 0 &&
          d.flags & 2 == 0)
        _paintPlane(canvas, center, d, false);
    }
    if (extraPlane != null) _paintPlane(canvas, center, extraPlane!, true);
    // опорные оси (штрихпунктир) и точки (крестик)
    for (final d in s.datums) {
      if (d.featureId == 0 || d.flags & 1 == 0 || d.flags & 2 != 0) continue;
      if (d.type == 2) {
        final h = d.size > 0 ? d.size : 40.0;
        final a = camera.project(
          d.origin[0] - d.dir1[0] * h,
          d.origin[1] - d.dir1[1] * h,
          d.origin[2] - d.dir1[2] * h,
          center,
        );
        final b = camera.project(
          d.origin[0] + d.dir1[0] * h,
          d.origin[1] + d.dir1[1] * h,
          d.origin[2] + d.dir1[2] * h,
          center,
        );
        final pa = Offset(a.$1, a.$2), pb = Offset(b.$1, b.$2);
        final len = (pb - pa).distance;
        if (len < 1) continue;
        final dir = (pb - pa) / len;
        final paint = Paint()
          ..color = const Color(0xFFFFD166)
          ..strokeWidth = 1.4;
        for (var t = 0.0; t < len; t += 16) {
          canvas.drawLine(pa + dir * t, pa + dir * math.min(t + 9, len), paint);
          if (t + 12 < len)
            canvas.drawLine(pa + dir * (t + 11.5), pa + dir * (t + 13), paint);
        }
      } else if (d.type == 3) {
        final o = camera.project(d.origin[0], d.origin[1], d.origin[2], center);
        final p = Offset(o.$1, o.$2);
        final paint = Paint()
          ..color = const Color(0xFFFFD166)
          ..strokeWidth = 1.6;
        canvas.drawLine(p - const Offset(5, 5), p + const Offset(5, 5), paint);
        canvas.drawLine(
          p - const Offset(5, -5),
          p + const Offset(5, -5),
          paint,
        );
      }
    }
    // рёбра — после всех заливок, с проверкой глубины: невидимые не рисуем
    final zb = coarse ? null : _DepthBuffer.of(s, camera, center, size, view);
    if (!coarse) {
      for (final b in s.bodies) {
        if (support(b)) continue;
        if (edges) {
          _paintEdges(canvas, center, b, zb!, view);
        } else {
          // без рёбер видно только выбранные
          _paintSelectedEdges(canvas, _selectedEdgeParts(b, center, zb!));
        }
      }
    }
    if (s is SectionScene && edges && zb != null) {
      _paintHatch(canvas, center, s, zb);
    }
    _paintImages(canvas, center, s, front: true);
    final g = ghost;
    if (g != null && !coarse) {
      for (final b in g.bodies) {
        if (b.flags & (BodyFlags.preview | BodyFlags.previewCut) == 0)
          _paintGhostEdges(canvas, center, b);
      }
    }
    _paintFocusSheet(canvas, center, s, zb: zb, lines: true);
    _paintTakenSketches(canvas, center, s, zb);
    for (final w in s.sketches) {
      final focused = w.featureId == focusSketch;
      // использованные операциями чертежи не прячем, а приглушаем: их
      // области можно взять в следующую операцию
      final used = hiddenSketches.contains(w.featureId) && !focused;
      final hl = w.featureId == highlightSketch || focused;
      final k = used && !hl ? 0.4 : 1.0;
      final pts = <Offset>[];
      final cons = <Offset>[];
      for (var i = 0; i + 5 < w.positions.length; i += 6) {
        final a = camera.project(
          w.positions[i],
          w.positions[i + 1],
          w.positions[i + 2],
          center,
        );
        final b = camera.project(
          w.positions[i + 3],
          w.positions[i + 4],
          w.positions[i + 5],
          center,
        );
        final seg = i ~/ 6;
        final out = seg < w.segKind.length && w.segKind[seg] == 1 ? cons : pts;
        if (zb == null) {
          out
            ..add(Offset(a.$1, a.$2))
            ..add(Offset(b.$1, b.$2));
        } else {
          zb.visibleParts(a, b, out);
        }
      }
      canvas.drawPoints(
        ui.PointMode.lines,
        pts,
        Paint()
          ..color = Colors.white.withValues(alpha: (hl ? 1 : 0.85) * k)
          ..strokeWidth = hl ? 2.5 : 1.5,
      );
      // вспомогательные линии чертежа — пунктиром, как в 2D
      if (cons.isNotEmpty) {
        canvas.drawPath(
          dashedPairs(cons, 7, 5),
          Paint()
            ..style = PaintingStyle.stroke
            ..color = Colors.white.withValues(alpha: (hl ? 0.8 : 0.6) * k)
            ..strokeWidth = hl ? 1.8 : 1.2,
        );
      }
    }
    _paintSketchPicks(canvas, center, zb);
    _paintSketchPoints(canvas, center, zb);
    _paintPickLines(canvas, center, size);
    paintLights(
      canvas,
      camera,
      center,
      lights,
      selected: selectedLight,
      lit: lit,
    );
  }

  static final _bounds = Expando<List<double>>();

  /// Коробка всех тел: x0, y0, z0, x1, y1, z1 (кэш по сцене).
  static List<double> _boundsOf(Scene s) => _bounds[s] ??= () {
    final b = [
      for (var i = 0; i < 6; i++) i < 3 ? double.infinity : -double.infinity,
    ];
    for (final body in s.bodies) {
      final p = body.positions;
      for (var i = 0; i + 2 < p.length; i += 3) {
        for (var k = 0; k < 3; k++) {
          if (p[i + k] < b[k]) b[k] = p[i + k];
          if (p[i + k] > b[k + 3]) b[k + 3] = p[i + k];
        }
      }
    }
    return b;
  }();

  void _paintImages(
    Canvas canvas,
    Offset center,
    Scene? s, {
    required bool front,
  }) {
    if (images.isEmpty) return;
    final cp = math.cos(camera.pitch);
    final view = [
      -math.sin(camera.yaw) * cp,
      -math.cos(camera.yaw) * cp,
      math.sin(camera.pitch),
    ];
    for (final (im, pic) in images) {
      final x = im.x, y = im.y, o = im.o;
      final n = [
        x[1] * y[2] - x[2] * y[1],
        x[2] * y[0] - x[0] * y[2],
        x[0] * y[1] - x[1] * y[0],
      ];
      final side = n[0] * view[0] + n[1] * view[1] + n[2] * view[2] >= 0
          ? 1.0
          : -1.0;
      var ahead = false; // все тела — по ту сторону от зрителя
      if (s != null && s.bodies.isNotEmpty) {
        final b = _boundsOf(s);
        var far = 0.0;
        for (var k = 0; k < 3; k++) {
          final d = n[k] * side;
          far += d * ((d > 0 ? b[k + 3] : b[k]) - o[k]);
        }
        ahead = far <= 1e-3;
      }
      if (ahead != front) continue;
      Offset at(double u, double v) {
        final p = camera.project(
          o[0] + u * x[0] + v * y[0],
          o[1] + u * x[1] + v * y[1],
          o[2] + u * x[2] + v * y[2],
          center,
        );
        return Offset(p.$1, p.$2);
      }

      final c0 = at(0, 0);
      paintPlacedImage(
        canvas,
        pic,
        c0,
        at(im.width, 0) - c0,
        at(0, im.height) - c0,
        im.opacity,
      );
    }
  }

  /// Подсветка чертежа: синий лист по его плоскости с сеткой через 10 мм
  /// и градиентом, на 1 см шире линий чертежа.
  void _paintFocusSheet(
    Canvas canvas,
    Offset center,
    Scene s, {
    _DepthBuffer? zb,
    required bool lines,
  }) {
    final id = focusSketch, pl = focusPlane;
    if (id == null || pl == null) return;
    final o = pl.origin, xd = pl.xDir, yd = pl.yDir;
    double u0 = double.infinity,
        v0 = double.infinity,
        u1 = -double.infinity,
        v1 = -double.infinity;
    for (final w in s.sketches) {
      if (w.featureId != id) continue;
      for (var i = 0; i + 2 < w.positions.length; i += 3) {
        final dx = w.positions[i] - o[0],
            dy = w.positions[i + 1] - o[1],
            dz = w.positions[i + 2] - o[2];
        final u = dx * xd[0] + dy * xd[1] + dz * xd[2];
        final v = dx * yd[0] + dy * yd[1] + dz * yd[2];
        u0 = math.min(u0, u);
        u1 = math.max(u1, u);
        v0 = math.min(v0, v);
        v1 = math.max(v1, v);
      }
    }
    if (!u0.isFinite) {
      u0 = v0 = -30;
      u1 = v1 = 30;
    }
    // на 1 см шире, по узлам сетки 10 мм
    u0 = ((u0 - 10) / 10).floorToDouble() * 10;
    v0 = ((v0 - 10) / 10).floorToDouble() * 10;
    u1 = ((u1 + 10) / 10).ceilToDouble() * 10;
    v1 = ((v1 + 10) / 10).ceilToDouble() * 10;
    if ((u1 - u0) / 10 > 400 || (v1 - v0) / 10 > 400) return;
    Offset at(double u, double v) {
      final p = camera.project(
        o[0] + u * xd[0] + v * yd[0],
        o[1] + u * xd[1] + v * yd[1],
        o[2] + u * xd[2] + v * yd[2],
        center,
      );
      return Offset(p.$1, p.$2);
    }

    final c00 = at(u0, v0),
        c10 = at(u1, v0),
        c11 = at(u1, v1),
        c01 = at(u0, v1);
    const blue = Color(0xFF2F7DFF);
    if (!lines) {
      final quad = Path()..addPolygon([c00, c10, c11, c01], true);
      canvas.drawPath(
        quad,
        Paint()
          ..shader = ui.Gradient.linear(c01, c10, [
            blue.withValues(alpha: 0.30),
            blue.withValues(alpha: 0.10),
          ]),
      );
      return;
    }
    // сетка и рамка — с проверкой глубины: видны и на грани тела, где
    // лежит чертёж, но не сквозь тело
    (double, double, double) p3(double u, double v) => camera.project(
      o[0] + u * xd[0] + v * yd[0],
      o[1] + u * xd[1] + v * yd[1],
      o[2] + u * xd[2] + v * yd[2],
      center,
    );
    void seg(double ua, double va, double ub, double vb, List<Offset> out) {
      final a = p3(ua, va), b = p3(ub, vb);
      if (zb == null) {
        out
          ..add(Offset(a.$1, a.$2))
          ..add(Offset(b.$1, b.$2));
      } else {
        zb.visibleParts(a, b, out);
      }
    }

    final grid = <Offset>[];
    for (var u = u0 + 10; u < u1 - 1e-6; u += 10) {
      seg(u, v0, u, v1, grid);
    }
    for (var v = v0 + 10; v < v1 - 1e-6; v += 10) {
      seg(u0, v, u1, v, grid);
    }
    canvas.drawPoints(
      ui.PointMode.lines,
      grid,
      Paint()
        ..strokeWidth = 0.8
        ..color = const Color(0xFF8FB8FF).withValues(alpha: 0.35),
    );
    final frame = <Offset>[];
    seg(u0, v0, u1, v0, frame);
    seg(u1, v0, u1, v1, frame);
    seg(u1, v1, u0, v1, frame);
    seg(u0, v1, u0, v0, frame);
    canvas.drawPoints(
      ui.PointMode.lines,
      frame,
      Paint()
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round
        ..color = const Color(0xFF5B9BFF),
    );
  }

  /// Скрытые чертежи, чьи области выбраны в операции: в сцене их нет, линии
  /// рисуются по кривым.
  void _paintTakenSketches(
    Canvas canvas,
    Offset center,
    Scene s,
    _DepthBuffer? zb,
  ) {
    final shown = {for (final w in s.sketches) w.featureId};
    final pts = <Offset>[], cons = <Offset>[];
    for (final sk in sketchPoints) {
      if (shown.contains(sk.sketchId)) continue;
      for (final cv in sk.curves) {
        final out = cv.construction ? cons : pts;
        for (var i = 0; i + 1 < cv.pts.length; i++) {
          final p = cv.pts[i], q = cv.pts[i + 1];
          final a = camera.project(p[0], p[1], p[2], center);
          final b = camera.project(q[0], q[1], q[2], center);
          if (zb == null) {
            out
              ..add(Offset(a.$1, a.$2))
              ..add(Offset(b.$1, b.$2));
          } else {
            zb.visibleParts(a, b, out);
          }
        }
      }
    }
    if (pts.isNotEmpty) {
      canvas.drawPoints(
        ui.PointMode.lines,
        pts,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.85)
          ..strokeWidth = 1.5,
      );
    }
    if (cons.isNotEmpty) {
      canvas.drawPath(
        dashedPairs(cons, 7, 5),
        Paint()
          ..style = PaintingStyle.stroke
          ..color = Colors.white.withValues(alpha: 0.6)
          ..strokeWidth = 1.2,
      );
    }
  }

  /// Точки чертежей: белые кружки (за телом не видны), выбранные — цветом
  /// выделения и крупнее.
  void _paintSketchPoints(Canvas canvas, Offset center, _DepthBuffer? zb) {
    final all = sketchPoints.isNotEmpty ? sketchPoints : sketch3d;
    if (all.every((s) => s.points.isEmpty)) return;
    final pickable = {
      for (final s in sketch3d)
        for (final p in s.points) (s.sketchId, p.id),
    };
    final halo = Paint()..color = const Color(0xCC0B1830);
    final dot = Paint()..color = Colors.white;
    final cand = Paint()..color = const Color(0xFF69A3FF);
    final sel = Paint()..color = BlueprintColors.selected;
    for (final sk in all) {
      for (final pt in sk.points) {
        // концы и центры кривых — только когда их можно выбрать
        if (!pt.own && !pickable.contains((sk.sketchId, pt.id))) continue;
        final q = camera.project(pt.p[0], pt.p[1], pt.p[2], center);
        if (zb != null && !zb.visible(q.$1, q.$2, q.$3)) continue;
        final o = Offset(q.$1, q.$2);
        final picked = sketchPicks.contains(
          SketchPick.curve(sk.sketchId, pt.id),
        );
        final r = picked
            ? 5.0
            : pickable.contains((sk.sketchId, pt.id))
            ? 4.0
            : 3.0;
        canvas.drawCircle(o, r + 1.5, halo);
        canvas.drawCircle(
          o,
          r,
          picked
              ? sel
              : pickable.contains((sk.sketchId, pt.id))
              ? cand
              : dot,
        );
      }
    }
  }

  /// Выбранные области (заливка) и линии чертежей в 3D.
  void _paintSketchPicks(Canvas canvas, Offset center, _DepthBuffer? zb) {
    if (sketchPicks.isEmpty) return;
    Offset pt(List<double> p) {
      final (x, y, _) = camera.project(p[0], p[1], p[2], center);
      return Offset(x, y);
    }

    final fill = Path()..fillType = PathFillType.evenOdd;
    final lines = <Offset>[];
    for (final sk in sketch3d) {
      for (final pr in sk.profiles) {
        if (!sketchPicks.contains(SketchPick.profile(sk.sketchId, pr.id)))
          continue;
        for (final loop in [pr.outer, ...pr.holes]) {
          if (loop.length > 2)
            fill.addPolygon([for (final p in loop) pt(p)], true);
        }
      }
      for (final cv in sk.curves) {
        if (!sketchPicks.contains(SketchPick.curve(sk.sketchId, cv.id)))
          continue;
        for (var i = 0; i + 1 < cv.pts.length; i++) {
          final a = camera.project(
            cv.pts[i][0],
            cv.pts[i][1],
            cv.pts[i][2],
            center,
          );
          final b = camera.project(
            cv.pts[i + 1][0],
            cv.pts[i + 1][1],
            cv.pts[i + 1][2],
            center,
          );
          if (zb == null) {
            lines
              ..add(Offset(a.$1, a.$2))
              ..add(Offset(b.$1, b.$2));
          } else {
            zb.visibleParts(a, b, lines);
          }
        }
      }
    }
    canvas.drawPath(
      fill,
      Paint()..color = BlueprintColors.selected.withValues(alpha: 0.32),
    );
    canvas.drawPoints(
      ui.PointMode.lines,
      lines,
      Paint()
        ..color = BlueprintColors.selected
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round,
    );
  }

  /// Опорная плоскость: полупрозрачный квадрат с белой рамкой;
  /// предпросмотр — жёлтая рамка.
  void _paintPlane(Canvas canvas, Offset center, Datum d, bool preview) {
    final o = d.origin, u = d.dir1, v = d.dir2, h = d.size;
    final path = Path();
    for (final (i, (a, b)) in const [
      (-1.0, -1.0),
      (1.0, -1.0),
      (1.0, 1.0),
      (-1.0, 1.0),
    ].indexed) {
      final pt = camera.project(
        o[0] + (u[0] * a + v[0] * b) * h,
        o[1] + (u[1] * a + v[1] * b) * h,
        o[2] + (u[2] * a + v[2] * b) * h,
        center,
      );
      i == 0 ? path.moveTo(pt.$1, pt.$2) : path.lineTo(pt.$1, pt.$2);
    }
    path.close();
    canvas.drawPath(
      path,
      Paint()
        ..color = (preview ? BlueprintColors.selected : Colors.white)
            .withValues(alpha: 0.10),
    );
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = preview ? 2 : 1.2
        ..color = preview
            ? BlueprintColors.selected
            : Colors.white.withValues(alpha: 0.75),
    );
  }

  /// Кандидаты в ось: тонкие линии; выбранная — жёлтая и толстая.
  void _paintPickLines(Canvas canvas, Offset center, Size size) {
    for (final l in pickLines) {
      final sel = l.ref == selectedLine;
      var a = l.a, b = l.b;
      if (l.infinite) {
        final d = [b[0] - a[0], b[1] - a[1], b[2] - a[2]];
        final k = 2 * size.longestSide / camera.scale;
        a = [a[0] - d[0] * k, a[1] - d[1] * k, a[2] - d[2] * k];
        b = [l.a[0] + d[0] * k, l.a[1] + d[1] * k, l.a[2] + d[2] * k];
      }
      final pa = camera.project(a[0], a[1], a[2], center),
          pb = camera.project(b[0], b[1], b[2], center);
      if (!l.infinite && a[0] == b[0] && a[1] == b[1] && a[2] == b[2]) {
        // точка-кандидат (вершина тела)
        canvas.drawCircle(
          Offset(pa.$1, pa.$2),
          sel ? 5 : 3.5,
          Paint()
            ..color = sel
                ? BlueprintColors.selected
                : const Color(0xFFFFD166).withValues(alpha: 0.8),
        );
        continue;
      }
      canvas.drawLine(
        Offset(pa.$1, pa.$2),
        Offset(pb.$1, pb.$2),
        Paint()
          ..color = sel
              ? BlueprintColors.selected
              : Colors.white.withValues(alpha: 0.35)
          ..strokeWidth = sel ? 3.5 : 1.2
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  void _paintAxes(Canvas canvas, Offset center) {
    const l = 30.0;
    final o = camera.project(0, 0, 0, center);
    for (final (v, c) in [
      ([l, 0.0, 0.0], const Color(0xFFE06C6C)),
      ([0.0, l, 0.0], const Color(0xFF6CC28A)),
      ([0.0, 0.0, l], const Color(0xFF6C9CE0)),
    ]) {
      final e = camera.project(v[0], v[1], v[2], center);
      canvas.drawLine(
        Offset(o.$1, o.$2),
        Offset(e.$1, e.$2),
        Paint()
          ..color = c.withValues(alpha: 0.8)
          ..strokeWidth = 1.5,
      );
    }
  }

  void _paintBody(Canvas canvas, Offset center, BodyMesh b, List<double> view) {
    final n = b.positions.length ~/ 3;
    final xs = Float32List(n * 2);
    final zs = Float32List(n);
    for (var i = 0; i < n; i++) {
      final (x, y, z) = camera.project(
        b.positions[i * 3],
        b.positions[i * 3 + 1],
        b.positions[i * 3 + 2],
        center,
      );
      xs[i * 2] = x;
      xs[i * 2 + 1] = y;
      zs[i] = z;
    }
    final preview = b.flags & (BodyFlags.preview | BodyFlags.previewCut) != 0;
    final cut = b.flags & BodyFlags.previewCut != 0;
    final base = cut
        ? const Color(0xFFFF7A6B)
        : preview
        ? const Color(0xFF9FD3FF)
        : Color(((b.colorRgba & 0xFF) << 24) | (b.colorRgba >> 8));
    final alpha = preview
        ? 0.55
        : b.flags & BodyFlags.support != 0
        ? kSupportAlpha
        : 1.0;
    final paint = preview ? null : b.triColor;
    final wholeBody =
        !preview &&
        picks.any((p) => p.kind == PickKind.body && p.bodyId == b.bodyId);
    final selFaces = preview
        ? const <int>{}
        : wholeBody
        ? {for (var f = 0; f < b.nFaces; f++) f}
        : {
            for (final p in picks)
              if (p.kind == PickKind.face && p.bodyId == b.bodyId) p.index,
          };

    // Цвет каждого лицевого треугольника, затем дробление длинных
    // треугольников: «художник» сортирует по центру, и у длинных узких
    // треугольников (тела по траектории, тела вращения) центр далеко от
    // точки перекрытия — дальние грани рисовались поверх ближних. После
    // деления по длинной стороне (≤ _kMaxTriPx на экране) порядок верен
    // для всех непересекающихся граней.
    final tris = b.nTriangles;
    final sx = <double>[], sy = <double>[], sz = <double>[];
    final sc = <int>[];
    void emit(
      double x0,
      double y0,
      double z0,
      double x1,
      double y1,
      double z1,
      double x2,
      double y2,
      double z2,
      int col,
      int level,
    ) {
      final l01 = (x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0);
      final l12 = (x2 - x1) * (x2 - x1) + (y2 - y1) * (y2 - y1);
      final l20 = (x0 - x2) * (x0 - x2) + (y0 - y2) * (y0 - y2);
      final m = math.max(l01, math.max(l12, l20));
      if (m > _kMaxTriPx * _kMaxTriPx && level < 12 && sc.length < _kMaxTris) {
        if (m == l01) {
          final mx = (x0 + x1) / 2, my = (y0 + y1) / 2, mz = (z0 + z1) / 2;
          emit(x0, y0, z0, mx, my, mz, x2, y2, z2, col, level + 1);
          emit(mx, my, mz, x1, y1, z1, x2, y2, z2, col, level + 1);
        } else if (m == l12) {
          final mx = (x1 + x2) / 2, my = (y1 + y2) / 2, mz = (z1 + z2) / 2;
          emit(x0, y0, z0, x1, y1, z1, mx, my, mz, col, level + 1);
          emit(x0, y0, z0, mx, my, mz, x2, y2, z2, col, level + 1);
        } else {
          final mx = (x2 + x0) / 2, my = (y2 + y0) / 2, mz = (z2 + z0) / 2;
          emit(x0, y0, z0, x1, y1, z1, mx, my, mz, col, level + 1);
          emit(mx, my, mz, x1, y1, z1, x2, y2, z2, col, level + 1);
        }
        return;
      }
      sx
        ..add(x0)
        ..add(x1)
        ..add(x2);
      sy
        ..add(y0)
        ..add(y1)
        ..add(y2);
      sz
        ..add(z0)
        ..add(z1)
        ..add(z2);
      sc.add(col);
    }

    for (var t = 0; t < tris; t++) {
      // отсечение задних граней у непрозрачных тел
      if (!preview) {
        var facing = 0.0;
        for (var j = 0; j < 3; j++) {
          final v = b.indices[t * 3 + j];
          facing +=
              b.normals[v * 3] * view[0] +
              b.normals[v * 3 + 1] * view[1] +
              b.normals[v * 3 + 2] * view[2];
        }
        if (facing < -1e-3) continue;
      }
      double lit = 0;
      for (var j = 0; j < 3; j++) {
        final v = b.indices[t * 3 + j];
        final nx = b.normals[v * 3],
            ny = b.normals[v * 3 + 1],
            nz = b.normals[v * 3 + 2];
        lit += (nx * view[0] + ny * view[1] + nz * view[2]).abs();
      }
      lit = 0.45 + 0.55 * (lit / 3);
      final int col;
      if (selFaces.isNotEmpty &&
          t < b.triFace.length &&
          selFaces.contains(b.triFace[t])) {
        final s = BlueprintColors.selected;
        col = Color.fromARGB(
          (255 * alpha).round(),
          (s.r * 255 * lit).round().clamp(0, 255),
          (s.g * 255 * lit).round().clamp(0, 255),
          (s.b * 255 * lit).round().clamp(0, 255),
        ).toARGB32();
      } else {
        final c = _painted(paint, t) ?? base;
        col = Color.fromARGB(
          (255 * alpha).round(),
          (c.r * 255 * lit).round().clamp(0, 255),
          (c.g * 255 * lit).round().clamp(0, 255),
          (c.b * 255 * lit).round().clamp(0, 255),
        ).toARGB32();
      }
      final i0 = b.indices[t * 3],
          i1 = b.indices[t * 3 + 1],
          i2 = b.indices[t * 3 + 2];
      emit(
        xs[i0 * 2],
        xs[i0 * 2 + 1],
        zs[i0],
        xs[i1 * 2],
        xs[i1 * 2 + 1],
        zs[i1],
        xs[i2 * 2],
        xs[i2 * 2 + 1],
        zs[i2],
        col,
        0,
      );
    }
    final out = sc.length;
    final order = List<int>.generate(out, (i) => i);
    final depth = Float32List(out);
    for (var k = 0; k < out; k++) {
      depth[k] = sz[k * 3] + sz[k * 3 + 1] + sz[k * 3 + 2];
    }
    order.sort((a, c) => depth[a].compareTo(depth[c]));
    final pos = Float32List(out * 6);
    final cols = Int32List(out * 3);
    for (var k = 0; k < out; k++) {
      final t = order[k];
      for (var j = 0; j < 3; j++) {
        pos[k * 6 + j * 2] = sx[t * 3 + j];
        pos[k * 6 + j * 2 + 1] = sy[t * 3 + j];
        cols[k * 3 + j] = sc[t];
      }
    }
    canvas.drawVertices(
      ui.Vertices.raw(
        ui.VertexMode.triangles,
        Float32List.sublistView(pos, 0, out * 6),
        colors: Int32List.sublistView(cols, 0, out * 3),
      ),
      BlendMode.dst,
      Paint(),
    );
  }

  /// Штриховка среза; предпросмотр полупрозрачный — без неё.
  void _paintHatch(
    Canvas canvas,
    Offset center,
    SectionScene s,
    _DepthBuffer zb,
  ) {
    final out = <Offset>[];
    for (final (i, h) in s.hatch(camera.scale).indexed) {
      if (!_isSolid(s.bodies[i])) continue;
      for (var k = 0; k < h.length; k += 6) {
        zb.visibleParts(
          camera.project(h[k], h[k + 1], h[k + 2], center),
          camera.project(h[k + 3], h[k + 4], h[k + 5], center),
          out,
        );
      }
    }
    canvas.drawPoints(
      ui.PointMode.lines,
      out,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.55)
        ..strokeWidth = 1,
    );
  }

  Set<int> _pickedEdges(BodyMesh b) => {
    for (final p in picks)
      if (p.kind == PickKind.edge && p.bodyId == b.bodyId) p.index,
  };

  /// Видимые части выбранных рёбер тела.
  List<Offset> _selectedEdgeParts(BodyMesh b, Offset center, _DepthBuffer zb) {
    final out = <Offset>[];
    if (b.flags & (BodyFlags.preview | BodyFlags.previewCut) != 0) return out;
    final sel = _pickedEdges(b);
    if (sel.isEmpty) return out;
    final e = b.edgePositions;
    for (var seg = 0; seg < b.segEdge.length && seg * 6 + 5 < e.length; seg++) {
      if (!sel.contains(b.segEdge[seg])) continue;
      final i = seg * 6;
      zb.visibleParts(
        camera.project(e[i], e[i + 1], e[i + 2], center),
        camera.project(e[i + 3], e[i + 4], e[i + 5], center),
        out,
        zb.edgeIncident(b, seg),
      );
    }
    return out;
  }

  void _paintEdges(
    Canvas canvas,
    Offset center,
    BodyMesh b,
    _DepthBuffer zb,
    List<double> view,
  ) {
    final preview = b.flags & (BodyFlags.preview | BodyFlags.previewCut) != 0;
    // у тела предпросмотра тот же bodyId, но своя нумерация рёбер: выбор
    // подсвечиваем только на исходном теле, иначе загораются чужие рёбра
    final selEdges = preview ? const <int>{} : _pickedEdges(b);
    final edges = <Offset>[];
    final sel = <Offset>[];
    final hidden = <Offset>[];
    for (var i = 0; i + 5 < b.edgePositions.length; i += 6) {
      final pa = camera.project(
        b.edgePositions[i],
        b.edgePositions[i + 1],
        b.edgePositions[i + 2],
        center,
      );
      final pb = camera.project(
        b.edgePositions[i + 3],
        b.edgePositions[i + 4],
        b.edgePositions[i + 5],
        center,
      );
      final seg = i ~/ 6;
      final picked =
          selEdges.isNotEmpty &&
          seg < b.segEdge.length &&
          selEdges.contains(b.segEdge[seg]);
      zb.visibleParts(
        pa,
        pb,
        picked ? sel : edges,
        zb.edgeIncident(b, i ~/ 6),
        showHiddenEdges && !preview ? hidden : null,
      );
    }
    // очерк гладких граней (цилиндр, сфера, скругление): у них нет рёбер по
    // контуру, и в «Чертеже» без заливки тела пропадали боковые линии
    _silhouetteParts(b, camera, center, view, zb, edges);
    if (hidden.isNotEmpty) {
      canvas.drawPath(
        dashedPairs(hidden, 5, 4),
        Paint()
          ..style = PaintingStyle.stroke
          ..color = Colors.white.withValues(alpha: 0.5)
          ..strokeWidth = 1.2,
      );
    }
    if (!preview) {
      final smooth = <Offset>[];
      _smoothParts(b, camera, center, zb, smooth);
      // одним контуром: полупрозрачные отрезки не темнят друг друга в стыках
      final path = Path();
      for (var i = 0; i + 1 < smooth.length; i += 2) {
        final a = smooth[i], c = smooth[i + 1];
        if (i == 0 || smooth[i - 1] != a) path.moveTo(a.dx, a.dy);
        path.lineTo(c.dx, c.dy);
      }
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..color = Colors.white.withValues(alpha: _kSmoothAlpha)
          ..strokeWidth = _kSmoothWidth,
      );
    }
    _paintSelectedEdges(canvas, sel);
    canvas.drawPoints(
      ui.PointMode.lines,
      edges,
      Paint()
        ..color = Colors.white.withValues(alpha: preview ? 0.55 : 0.95)
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round,
    );
  }

  void _paintGhostEdges(Canvas canvas, Offset center, BodyMesh b) {
    final selEdges = {
      for (final p in ghostPicks)
        if (p.kind == PickKind.edge && p.bodyId == b.bodyId) p.index,
    };
    final only = ghostEdges[b.bodyId] ?? const <int>{};
    final path = Path();
    final sel = <Offset>[];
    for (var i = 0; i + 5 < b.edgePositions.length; i += 6) {
      final (ax, ay, _) = camera.project(
        b.edgePositions[i],
        b.edgePositions[i + 1],
        b.edgePositions[i + 2],
        center,
      );
      final (bx, by, _) = camera.project(
        b.edgePositions[i + 3],
        b.edgePositions[i + 4],
        b.edgePositions[i + 5],
        center,
      );
      final seg = i ~/ 6;
      if (selEdges.isNotEmpty &&
          seg < b.segEdge.length &&
          selEdges.contains(b.segEdge[seg])) {
        sel
          ..add(Offset(ax, ay))
          ..add(Offset(bx, by));
      } else if (seg < b.segEdge.length && only.contains(b.segEdge[seg])) {
        // в 3D без пунктира: «съеденные» рёбра — тонкие полупрозрачные
        path
          ..moveTo(ax, ay)
          ..lineTo(bx, by);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..color = Colors.white.withValues(alpha: 0.4)
        ..strokeWidth = 1,
    );
    _paintSelectedEdges(canvas, sel);
  }

  void _paintSelectedEdges(Canvas canvas, List<Offset> parts) {
    if (parts.isEmpty) return;
    canvas.drawPoints(
      ui.PointMode.lines,
      parts,
      Paint()
        ..color = BlueprintColors.selected
        ..strokeWidth = 3.5
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(ScenePainter o) =>
      o.faces != faces ||
      !listEquals(o.images, images) ||
      o.focusSketch != focusSketch ||
      o.focusPlane != focusPlane ||
      o.showHiddenEdges != showHiddenEdges ||
      o.drawing != drawing ||
      o.scene != scene ||
      o.ghost != ghost ||
      o.extraPlane != extraPlane ||
      o.selectedLine != selectedLine ||
      o.pickLines != pickLines ||
      !setEquals(o.hiddenSketches, hiddenSketches) ||
      !listEquals(o.ghostPicks, ghostPicks) ||
      o.camera != camera ||
      o.dark != dark ||
      o.highlightSketch != highlightSketch ||
      o.coarse != coarse ||
      o.edges != edges ||
      o.lit != lit ||
      o.selectedLight != selectedLight ||
      !listEquals(o.picks, picks) ||
      o.sketch3d != sketch3d ||
      o.sketchPoints != sketchPoints ||
      !listEquals(o.sketchPicks, sketchPicks);
}

/// Линии чертежа поверх модели (без проверки глубины) — пока камера
/// поворачивается к плоскости при входе в чертёж.
/// Пунктир по отрезкам, заданным парами точек: соседние отрезки, у
/// которых конец совпадает с началом следующего, идут одной линией, чтобы
/// ритм штрихов не сбивался на дугах из коротких кусков.
Path dashedPairs(List<Offset> pairs, double dash, double gap) {
  final path = Path();
  Offset? last;
  for (var i = 0; i + 1 < pairs.length; i += 2) {
    final a = pairs[i], b = pairs[i + 1];
    if (last == null || (a - last).distance > 0.5) path.moveTo(a.dx, a.dy);
    path.lineTo(b.dx, b.dy);
    last = b;
  }
  final out = Path();
  for (final m in path.computeMetrics()) {
    var d = 0.0;
    while (d < m.length) {
      out.addPath(m.extractPath(d, math.min(d + dash, m.length)), Offset.zero);
      d += dash + gap;
    }
  }
  return out;
}

class SketchWireOverlay extends CustomPainter {
  SketchWireOverlay({
    required this.scene,
    required this.camera,
    required this.sketchId,
    required this.opacity,
  });
  final Scene? scene;
  final Camera camera;
  final int sketchId;
  final double opacity;

  @override
  void paint(Canvas canvas, Size size) {
    final s = scene;
    if (s == null || opacity <= 0) return;
    final center = size.center(Offset.zero);
    for (final w in s.sketches) {
      if (w.featureId != sketchId) continue;
      final pts = <Offset>[];
      final cons = <Offset>[];
      for (var i = 0; i + 5 < w.positions.length; i += 6) {
        final a = camera.project(
          w.positions[i],
          w.positions[i + 1],
          w.positions[i + 2],
          center,
        );
        final b = camera.project(
          w.positions[i + 3],
          w.positions[i + 4],
          w.positions[i + 5],
          center,
        );
        final seg = i ~/ 6;
        (seg < w.segKind.length && w.segKind[seg] == 1 ? cons : pts)
          ..add(Offset(a.$1, a.$2))
          ..add(Offset(b.$1, b.$2));
      }
      canvas.drawPoints(
        ui.PointMode.lines,
        pts,
        Paint()
          ..color = Colors.white.withValues(alpha: opacity)
          ..strokeWidth = 1.8
          ..strokeCap = StrokeCap.round,
      );
      if (cons.isNotEmpty) {
        canvas.drawPath(
          dashedPairs(cons, 8, 6),
          Paint()
            ..style = PaintingStyle.stroke
            ..color = Colors.white.withValues(alpha: opacity * 0.6)
            ..strokeWidth = 1.2,
        );
      }
    }
  }

  @override
  bool shouldRepaint(SketchWireOverlay o) =>
      o.scene != scene ||
      o.camera != camera ||
      o.sketchId != sketchId ||
      o.opacity != opacity;
}

/// Кнопки стандартных видов (упрощённый куб вида).
class ViewCubeButtons extends StatelessWidget {
  const ViewCubeButtons({
    super.key,
    required this.onView,
    required this.onFit,
    this.display = ModelDisplay.shaded,
    this.onDisplay,
    this.onRealSize,
  });
  final ValueChanged<int> onView;
  final VoidCallback onFit;

  /// Показать в натуральную величину (по калибровке экрана).
  final VoidCallback? onRealSize;
  final ModelDisplay display;
  final ValueChanged<ModelDisplay>? onDisplay;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 4,
      runSpacing: 4,
      alignment: WrapAlignment.end,
      children: [
        if (onDisplay != null)
          Builder(
            builder: (bctx) => GlassButton(
              key: const ValueKey('displayMode'),
              icon: display.icon,
              // подписанная капсула: иконка режима совпадает с кнопкой
              // изометрии по соседству, и круглая кнопка не читалась
              label: switch (display) {
                ModelDisplay.shaded => 'Обычный',
                ModelDisplay.hiddenLines => 'Скрытые рёбра',
                ModelDisplay.drawing => 'Чертёж',
                ModelDisplay.noEdges => 'Без рёбер',
                ModelDisplay.light => 'Свет',
              },
              tooltip: 'Отображение: ${display.label} (Shift+V — сменить)',
              active: display != ModelDisplay.shaded,
              onPressed: () async {
                final box = bctx.findRenderObject() as RenderBox?;
                final at = box == null
                    ? Offset.zero
                    : box.localToGlobal(Offset(0, box.size.height + 4));
                final v = await showGlassMenu<ModelDisplay>(bctx, at, [
                  const GlassMenuItem.header('Отображение'),
                  for (final m in ModelDisplay.values)
                    GlassMenuItem(
                      value: m,
                      label: m.label,
                      icon: m.icon,
                      checked: m == display,
                    ),
                ]);
                if (v != null) onDisplay!(v);
              },
            ),
          ),
        GlassButton(
          icon: BsIcons.viewIso,
          tooltip: 'Изометрия (7)',
          small: true,
          onPressed: () => onView(7),
        ),
        GlassButton(
          icon: BsIcons.viewFront,
          tooltip: 'Спереди (1)',
          small: true,
          onPressed: () => onView(1),
        ),
        GlassButton(
          icon: BsIcons.viewTop,
          tooltip: 'Сверху (3)',
          small: true,
          onPressed: () => onView(3),
        ),
        GlassButton(
          icon: BsIcons.viewRight,
          tooltip: 'Справа (6)',
          small: true,
          onPressed: () => onView(6),
        ),
        GlassButton(
          icon: BsIcons.fit,
          tooltip: 'Показать всё (Home)',
          small: true,
          onPressed: onFit,
        ),
        if (onRealSize != null)
          GlassButton(
            key: const ValueKey('realSize'),
            icon: BsIcons.realSize,
            tooltip: 'Натуральная величина (1:1 на экране)',
            small: true,
            onPressed: onRealSize,
          ),
      ],
    );
  }
}

/// Границы скруглений: тоньше и прозрачнее рёбер, чтобы не спорить с ними.
const _kSmoothAlpha = 0.45;
const _kSmoothWidth = 1.2;

/// Видимые куски границ скруглений тела [b] — пары точек в [out].
void _smoothParts(
  BodyMesh b,
  Camera camera,
  Offset center,
  _DepthBuffer zb,
  List<Offset> out,
) {
  final e = _SilEdges.of(b);
  final p = e.pos;
  for (final k in e.borders) {
    final o = k * 6;
    zb.visibleParts(
      camera.project(p[o], p[o + 1], p[o + 2], center),
      camera.project(p[o + 3], p[o + 4], p[o + 5], center),
      out,
      zb.silIncident(b, k),
    );
  }
}

/// Для тестов: видимые куски границ скруглений.
List<Offset> debugSmoothParts(Scene s, Camera cam, Size size) {
  final center = Offset(size.width / 2, size.height / 2);
  final zb = _DepthBuffer.of(s, cam, center, size, const []);
  final out = <Offset>[];
  for (final b in s.bodies) {
    _smoothParts(b, cam, center, zb, out);
  }
  return out;
}

/// Для тестов: видимые куски линий очерка тел.
List<Offset> debugSilhouetteParts(Scene s, Camera cam, Size size) {
  final center = Offset(size.width / 2, size.height / 2);
  final zb = _DepthBuffer.of(s, cam, center, size, const []);
  final out = <Offset>[];
  for (final b in s.bodies) {
    _silhouetteParts(b, cam, center, _viewDir(cam), zb, out);
  }
  return out;
}

/// Видимые куски очерка тела [b] — пары точек в [out]: рёбра сетки внутри
/// одной грани, где соседние треугольники смотрят по разные стороны от
/// зрителя (камера ортогональная — направление [view] одно на весь вид).
void _silhouetteParts(
  BodyMesh b,
  Camera camera,
  Offset center,
  List<double> view,
  _DepthBuffer? zb,
  List<Offset> out,
) {
  final e = _SilEdges.of(b);
  final p = e.pos, n = e.normals;
  final outer = <int>[], inner = <int>[];
  for (var k = 0; k < e.count; k++) {
    final o = k * 6;
    final d1 = n[o] * view[0] + n[o + 1] * view[1] + n[o + 2] * view[2];
    final d2 = n[o + 3] * view[0] + n[o + 4] * view[1] + n[o + 5] * view[2];
    // грань, видимая с ребра (d = 0 с точностью до округления), — «задняя»:
    // иначе очерк не проходил ни по одной из её сторон
    final e1 =
        1e-10 * (n[o] * n[o] + n[o + 1] * n[o + 1] + n[o + 2] * n[o + 2]);
    final e2 =
        1e-10 *
        (n[o + 3] * n[o + 3] + n[o + 4] * n[o + 4] + n[o + 5] * n[o + 5]);
    if ((d1 > 0 && d1 * d1 > e1) == (d2 > 0 && d2 * d2 > e2)) continue;
    (e.concave[k] != 0 ? inner : outer).add(k);
  }
  (double, double, double) at(int k, int end) => camera.project(
    p[k * 6 + end * 3],
    p[k * 6 + end * 3 + 1],
    p[k * 6 + end * 3 + 2],
    center,
  );
  final trim = _silTrims(e, outer, inner, at);
  for (final k in outer) {
    var pa = at(k, 0), pb = at(k, 1);
    final cut = trim[k];
    if (cut != null) {
      final (u0, u1) = cut;
      if (u0 >= u1) continue;
      final a = pa, c = pb;
      (double, double, double) mix(double u) => (
        a.$1 + (c.$1 - a.$1) * u,
        a.$2 + (c.$2 - a.$2) * u,
        a.$3 + (c.$3 - a.$3) * u,
      );
      pa = mix(u0);
      pb = mix(u1);
    }
    if (zb == null) {
      out
        ..add(Offset(pa.$1, pa.$2))
        ..add(Offset(pb.$1, pb.$2));
      continue;
    }
    zb.visibleParts(pa, pb, out, zb.silIncident(b, k));
  }
}

/// Где кончаются стороны очерка [outer] (доли длины). На седловине (край
/// отверстия со скруглением) очерк сетки идёт зубцами: наружу по выпуклой
/// стороне, назад по впадине [inner]. Соседние выпуклые стороны при этом
/// пересекаются на экране, и всё за пересечением — зубец сетки, а не линия
/// гладкой поверхности: он торчал штрихом на грани.
Map<int, (double, double)> _silTrims(
  _SilEdges e,
  List<int> outer,
  List<int> inner,
  (double, double, double) Function(int k, int end) at,
) {
  final trim = <int, (double, double)>{};
  if (inner.isEmpty) return trim;
  Map<int, List<int>> byVertex(List<int> list) {
    final m = <int, List<int>>{};
    for (final k in list) {
      (m[e.ends[k * 2]] ??= []).add(k);
      (m[e.ends[k * 2 + 1]] ??= []).add(k);
    }
    return m;
  }

  final outAt = byVertex(outer), inAt = byVertex(inner);
  for (final k in outer) {
    var u0 = 0.0, u1 = 1.0;
    for (var end = 0; end < 2; end++) {
      final v = e.ends[k * 2 + end];
      // концы впадины, начатой в этой вершине (до двух сторон сетки)
      final seen = {v};
      var front = [v];
      for (var hop = 0; hop < 2; hop++) {
        final next = <int>[];
        for (final x in front) {
          for (final c in inAt[x] ?? const <int>[]) {
            final y = e.ends[c * 2] == x ? e.ends[c * 2 + 1] : e.ends[c * 2];
            if (seen.add(y)) next.add(y);
          }
        }
        front = next;
      }
      seen.remove(v);
      if (seen.isEmpty) continue;
      final a = at(k, 0), b = at(k, 1);
      final dx = b.$1 - a.$1, dy = b.$2 - a.$2;
      for (final y in seen) {
        for (final q in outAt[y] ?? const <int>[]) {
          if (q == k) continue;
          final c = at(q, 0), d = at(q, 1);
          final ex = d.$1 - c.$1, ey = d.$2 - c.$2;
          final det = dx * ey - dy * ex;
          if (det.abs() < 1e-9) continue;
          final cx = c.$1 - a.$1, cy = c.$2 - a.$2;
          final u = (cx * ey - cy * ex) / det;
          final w = (cx * dy - cy * dx) / det;
          if (u <= 0 || u >= 1 || w < 0 || w > 1) continue;
          if (end == 0) {
            if (u0 == 0 || u < u0) u0 = u;
          } else {
            if (u1 == 1 || u > u1) u1 = u;
          }
        }
      }
    }
    if (u0 > 0 || u1 < 1) trim[k] = (u0, u1);
  }
  return trim;
}

/// Кандидаты в линии очерка: общие стороны двух треугольников одной грани
/// или двух гладко сопряжённых
/// (по мировым координатам — шов цилиндра тоже склеивается). Считаются
/// один раз на сетку.
class _SilEdges {
  _SilEdges(
    this.count,
    this.pos,
    this.normals,
    this.tris,
    this.borders,
    this.concave,
    this.ends,
  );
  final int count;

  /// Номера вершин концов стороны (см. [_MeshTopo.vid]).
  final Int32List ends;

  /// 1 — грани сходятся впадиной (стенка отверстия, вогнутый край
  /// скругления). Очерком такая сторона не бывает: перед ней материал самого
  /// тела, но совсем тонкий слой, и у края отверстия она торчала штрихом.
  final Uint8List concave;

  /// Номера сторон на границе двух гладко сопряжённых граней (край
  /// скругления): рисуются тонкой линией при любом повороте.
  final Int32List borders;

  /// Концы стороны: x y z x y z.
  final Float32List pos;

  /// Нормали двух треугольников (ненормированные): n1 n2.
  final Float32List normals;

  /// Треугольники при обоих концах стороны (номера в сетке тела).
  final _Csr tris;

  static final _cache = Expando<_SilEdges>('silhouette');

  static _SilEdges of(BodyMesh b) => _cache[b] ??= _build(b);

  static final _curved = Expando<(Float32List, Float32List)>('curved sil');

  /// Кандидаты, где грань гнётся (у плоских граней очерка не бывает), —
  /// для видеокарты: отрезки и нормали двух треугольников.
  static (Float32List, Float32List)? curved(BodyMesh b) => _curved[b] ??= () {
    final e = of(b);
    final keep = <int>[];
    final n = e.normals;
    for (var k = 0; k < e.count; k++) {
      if (e.concave[k] != 0) continue;
      final o = k * 6;
      final l1 = n[o] * n[o] + n[o + 1] * n[o + 1] + n[o + 2] * n[o + 2];
      final l2 =
          n[o + 3] * n[o + 3] + n[o + 4] * n[o + 4] + n[o + 5] * n[o + 5];
      final d = n[o] * n[o + 3] + n[o + 1] * n[o + 4] + n[o + 2] * n[o + 5];
      if (l1 > 0 && l2 > 0 && d * d < l1 * l2 * 0.99999) keep.add(k);
    }
    final pos = Float32List(keep.length * 6);
    final nrm = Float32List(keep.length * 6);
    for (var i = 0; i < keep.length; i++) {
      for (var j = 0; j < 6; j++) {
        pos[i * 6 + j] = e.pos[keep[i] * 6 + j];
        nrm[i * 6 + j] = n[keep[i] * 6 + j];
      }
    }
    return (pos, nrm);
  }();

  static final _border = Expando<Float32List>('smooth borders');

  /// Отрезки границ скруглений — для видеокарты.
  static Float32List smooth(BodyMesh b) => _border[b] ??= () {
    final e = of(b);
    return Float32List.fromList([
      for (final k in e.borders) ...e.pos.sublist(k * 6, k * 6 + 6),
    ]);
  }();

  /// Кривизна грани поперёк стороны (вершины [va], [vb] по [vid]) в
  /// треугольнике [t]: поворот нормали на единицу длины.
  static double _bend(BodyMesh b, Int32List vid, int t, int va, int vb) {
    var ia = -1, ib = -1, ic = -1;
    for (var j = 0; j < 3; j++) {
      final i = b.indices[t * 3 + j];
      if (vid[i] == va) {
        ia = i;
      } else if (vid[i] == vb) {
        ib = i;
      } else {
        ic = i;
      }
    }
    if (ia < 0 || ib < 0 || ic < 0) return 0;
    final p = b.positions, n = b.normals;
    var ee = 0.0, ec = 0.0;
    for (var j = 0; j < 3; j++) {
      final e = p[ib * 3 + j] - p[ia * 3 + j];
      ee += e * e;
      ec += e * (p[ic * 3 + j] - p[ia * 3 + j]);
    }
    if (ee == 0) return 0;
    // от основания высоты к третьей вершине
    final u = ec / ee;
    var hh = 0.0, turn = 0.0;
    for (var j = 0; j < 3; j++) {
      final h = p[ic * 3 + j] - p[ia * 3 + j] * (1 - u) - p[ib * 3 + j] * u;
      final m = n[ic * 3 + j] - n[ia * 3 + j] * (1 - u) - n[ib * 3 + j] * u;
      hh += h * h;
      turn += h * m;
    }
    return hh == 0 ? 0 : turn / hh;
  }

  static _SilEdges _build(BodyMesh b) {
    final topo = _MeshTopo.of(b);
    final nt = b.nTriangles;
    final ps = b.positions;
    final vid = topo.vid;
    final tn = Float64List(nt * 3);
    for (var t = 0; t < nt; t++) {
      final a = b.indices[t * 3], c = b.indices[t * 3 + 1];
      final d = b.indices[t * 3 + 2];
      final ux = ps[c * 3] - ps[a * 3],
          uy = ps[c * 3 + 1] - ps[a * 3 + 1],
          uz = ps[c * 3 + 2] - ps[a * 3 + 2];
      final vx = ps[d * 3] - ps[a * 3],
          vy = ps[d * 3 + 1] - ps[a * 3 + 1],
          vz = ps[d * 3 + 2] - ps[a * 3 + 2];
      tn[t * 3] = uy * vz - uz * vy;
      tn[t * 3 + 1] = uz * vx - ux * vz;
      tn[t * 3 + 2] = ux * vy - uy * vx;
    }
    final open = <int, int>{}; // сторона → треугольник
    final pairs = <int>[]; // t1, t2, вершина a, вершина b
    final m = topo.vertices;
    // стороны, которые и так рисуются как рёбра тела
    final drawn = <int>{};
    for (var k = 0; k + 1 < topo.segEnds.length; k += 2) {
      final a = topo.segEnds[k], c = topo.segEnds[k + 1];
      if (a >= 0 && c >= 0) drawn.add(a < c ? a * m + c : c * m + a);
    }
    for (var t = 0; t < nt; t++) {
      final f = t < b.triFace.length ? b.triFace[t] : -1;
      for (var j = 0; j < 3; j++) {
        final ia = b.indices[t * 3 + j], ib = b.indices[t * 3 + (j + 1) % 3];
        final va = vid[ia], vb = vid[ib];
        if (va == vb) continue;
        final key = va < vb ? va * m + vb : vb * m + va;
        final o = open.remove(key);
        if (o == null) {
          open[key] = t;
        } else if ((o < b.triFace.length ? b.triFace[o] : -1) == f ||
            !drawn.contains(key)) {
          // граница двух гладко сопряжённых граней ребром не рисуется, но
          // очерк проходит и по ней (скругление, переходящее в стенку)
          pairs.addAll([o, t, ia, ib]);
        }
      }
    }
    final count = pairs.length ~/ 4;
    final pos = Float32List(count * 6), nrm = Float32List(count * 6);
    final ends = Int32List(count * 2);
    for (var k = 0; k < count; k++) {
      final t1 = pairs[k * 4], t2 = pairs[k * 4 + 1];
      final ia = pairs[k * 4 + 2], ib = pairs[k * 4 + 3];
      ends[k * 2] = vid[ia];
      ends[k * 2 + 1] = vid[ib];
      for (var j = 0; j < 3; j++) {
        pos[k * 6 + j] = ps[ia * 3 + j];
        pos[k * 6 + 3 + j] = ps[ib * 3 + j];
        nrm[k * 6 + j] = tn[t1 * 3 + j];
        nrm[k * 6 + 3 + j] = tn[t2 * 3 + j];
      }
    }
    final concave = Uint8List(count);
    for (var k = 0; k < count; k++) {
      final t2 = pairs[k * 4 + 1], o = k * 6;
      for (var j = 0; j < 3; j++) {
        final v = b.indices[t2 * 3 + j];
        if (vid[v] == ends[k * 2] || vid[v] == ends[k * 2 + 1]) continue;
        // третья вершина соседа — снаружи от плоскости первого треугольника
        var up = 0.0, nn = 0.0, qq = 0.0;
        for (var i = 0; i < 3; i++) {
          final q = ps[v * 3 + i] - pos[o + i];
          up += nrm[o + i] * q;
          nn += nrm[o + i] * nrm[o + i];
          qq += q * q;
        }
        if (up > 0 && up * up > 1e-8 * nn * qq) concave[k] = 1;
      }
    }
    int face(int t) => t < b.triFace.length ? b.triFace[t] : -1;
    final borders = <int>[];
    for (var k = 0; k < count; k++) {
      if (face(pairs[k * 4]) == face(pairs[k * 4 + 1])) continue;
      final o = k * 6;
      double dot(int i, int j) =>
          nrm[o + i] * nrm[o + j] +
          nrm[o + i + 1] * nrm[o + j + 1] +
          nrm[o + i + 2] * nrm[o + j + 2];
      final d = dot(0, 3);
      // плоская грань, разрезанная на части, — не граница скругления
      if (d * d < dot(0, 0) * dot(3, 3) * 0.99999) borders.add(k);
    }
    // Одна поверхность, разрезанная на две грани (половины цилиндра), гнётся
    // по обе стороны стыка одинаково — это не край скругления. Решаем на
    // пару граней целиком, чтобы линия не рвалась на отдельных отрезках.
    final bend = <(int, int), (double, double)>{};
    (int, int) facePair(int k) {
      final f = face(pairs[k * 4]), g = face(pairs[k * 4 + 1]);
      return f < g ? (f, g) : (g, f);
    }

    for (final k in borders) {
      final o = k * 6;
      final ex = pos[o + 3] - pos[o],
          ey = pos[o + 4] - pos[o + 1],
          ez = pos[o + 5] - pos[o + 2];
      final len = math.sqrt(ex * ex + ey * ey + ez * ez);
      final c1 = _bend(b, vid, pairs[k * 4], ends[k * 2], ends[k * 2 + 1]);
      final c2 = _bend(b, vid, pairs[k * 4 + 1], ends[k * 2], ends[k * 2 + 1]);
      final (diff, most) = bend[facePair(k)] ?? (0.0, 0.0);
      bend[facePair(k)] = (
        diff + len * (c1 - c2).abs(),
        most + len * math.max(c1.abs(), c2.abs()),
      );
    }
    borders.removeWhere((k) {
      final (diff, most) = bend[facePair(k)]!;
      return diff <= most * 0.25;
    });
    return _SilEdges(
      count,
      pos,
      nrm,
      topo.shared(ends),
      Int32List.fromList(borders),
      concave,
      ends,
    );
  }
}

/// Списки целых по номерам: элементы [i] — items[start[i] .. start[i+1]).
class _Csr {
  _Csr(this.start, this.items);
  final Int32List start;
  final Int32List items;
}

/// Смежность сетки тела, не зависящая от камеры: вершины с одинаковыми
/// координатами — один номер, треугольники при каждой вершине и при каждом
/// отрезке рёбер. Считается один раз на сетку.
class _MeshTopo {
  _MeshTopo._(
    this.vid,
    this.vertices,
    this.vertTris,
    this.segTris,
    this.segEnds,
  );

  /// Номер вершины сетки по координатам (общий для совпадающих).
  final Int32List vid;
  final int vertices;
  final _Csr vertTris;

  /// Треугольники при обоих концах каждого отрезка рёбер тела.
  final _Csr segTris;

  /// Номера вершин концов каждого отрезка рёбер (−1 — нет в сетке).
  final Int32List segEnds;

  static final _cache = Expando<_MeshTopo>('meshTopo');

  static _MeshTopo of(BodyMesh b) => _cache[b] ??= _build(b);

  static _MeshTopo _build(BodyMesh b) {
    final ps = b.positions;
    final ids = <(int, int, int), int>{};
    final nv = ps.length ~/ 3;
    final vid = Int32List(nv);
    for (var i = 0; i < nv; i++) {
      vid[i] = ids.putIfAbsent(
        _DepthBuffer._vkey(ps[i * 3], ps[i * 3 + 1], ps[i * 3 + 2]),
        () => ids.length,
      );
    }
    final m = ids.length;
    // треугольники при вершине (без повторов: вырожденный треугольник
    // может дважды ссылаться на одну вершину)
    final count = Int32List(m + 1);
    final nt = b.nTriangles;
    final ix = b.indices;
    for (var t = 0; t < nt; t++) {
      final a = vid[ix[t * 3]], c = vid[ix[t * 3 + 1]], d = vid[ix[t * 3 + 2]];
      count[a]++;
      if (c != a) count[c]++;
      if (d != a && d != c) count[d]++;
    }
    final start = Int32List(m + 1);
    for (var v = 0; v < m; v++) {
      start[v + 1] = start[v] + count[v];
    }
    final fill = Int32List.fromList(start.sublist(0, m));
    final items = Int32List(start[m]);
    for (var t = 0; t < nt; t++) {
      final a = vid[ix[t * 3]], c = vid[ix[t * 3 + 1]], d = vid[ix[t * 3 + 2]];
      items[fill[a]++] = t;
      if (c != a) items[fill[c]++] = t;
      if (d != a && d != c) items[fill[d]++] = t;
    }
    final vertTris = _Csr(start, items);
    final ep = b.edgePositions;
    final ns = ep.length ~/ 6;
    final ends = Int32List(ns * 2);
    for (var k = 0; k < ns; k++) {
      ends[k * 2] =
          ids[_DepthBuffer._vkey(ep[k * 6], ep[k * 6 + 1], ep[k * 6 + 2])] ??
          -1;
      ends[k * 2 + 1] =
          ids[_DepthBuffer._vkey(
            ep[k * 6 + 3],
            ep[k * 6 + 4],
            ep[k * 6 + 5],
          )] ??
          -1;
    }
    final topo = _MeshTopo._(
      vid,
      m,
      vertTris,
      _Csr(Int32List(1), Int32List(0)),
      ends,
    );
    return _MeshTopo._(vid, m, vertTris, topo.shared(ends), ends);
  }

  /// Для пар вершин (a, b) в [ends]: треугольники, общие для обеих.
  _Csr shared(Int32List ends) {
    final n = ends.length ~/ 2;
    final start = Int32List(n + 1);
    final items = <int>[];
    final st = vertTris.start, it = vertTris.items;
    for (var k = 0; k < n; k++) {
      final a = ends[k * 2], c = ends[k * 2 + 1];
      if (a >= 0 && c >= 0) {
        for (var i = st[a]; i < st[a + 1]; i++) {
          final t = it[i];
          for (var j = st[c]; j < st[c + 1]; j++) {
            if (it[j] == t) {
              items.add(t);
              break;
            }
          }
        }
      }
      start[k + 1] = items.length;
    }
    return _Csr(start, Int32List.fromList(items));
  }
}

/// Для тестов: видимые куски каждого отрезка рёбер тел (как их рисует вид).
List<List<Offset>> debugVisibleEdgeParts(Scene s, Camera cam, Size size) {
  final center = Offset(size.width / 2, size.height / 2);
  final zb = _DepthBuffer.of(s, cam, center, size, const []);
  return [
    for (final b in s.bodies)
      for (var i = 0; i + 5 < b.edgePositions.length; i += 6)
        <Offset>[]..also(
          (out) => zb.visibleParts(
            cam.project(
              b.edgePositions[i],
              b.edgePositions[i + 1],
              b.edgePositions[i + 2],
              center,
            ),
            cam.project(
              b.edgePositions[i + 3],
              b.edgePositions[i + 4],
              b.edgePositions[i + 5],
              center,
            ),
            out,
          ),
        ),
  ];
}

extension<T> on T {
  T also(void Function(T) f) {
    f(this);
    return this;
  }
}

/// С этого числа треугольников рёбра при вращении не рисуются.
const kHeavySceneTriangles = 30000;

/// Наибольшая сторона треугольника на экране для сортировки «художником».
const _kMaxTriPx = 24.0;

/// Предел числа треугольников после дробления (на тело).
const _kMaxTris = 400000;

/// Буфер глубины по передним граням непрозрачных тел (ячейка 2 px): в
/// ячейке — ближайший треугольник, для быстрого ответа «закрыто». Видимость
/// точки решается точно: глубина всех треугольников её плитки экрана
/// считается в самой точке, поэтому допуск мал и скрытое ребро не торчит
/// «хвостиком» из вершины силуэта, а ребро на собственной грани не тонет.
class _DepthBuffer {
  _DepthBuffer(this.w, this.h, this.eps, int triangles, {bool cpu = true})
    : z = cpu
          ? (Float32List(w * h)..fillRange(0, w * h, -double.maxFinite))
          : Float32List(0),
      tri = cpu
          ? (Int32List(w * h)..fillRange(0, w * h, -1))
          : Int32List(w * h),
      _t = Float64List(triangles * 10);
  static const cell = 2.0;
  final int w, h;
  final double eps;
  final Float32List z;
  final Int32List tri;

  /// Вершины треугольников в ячейках: x0 y0 z0 x1 y1 z1 x2 y2 z2 и наклон
  /// глубины (∞ — виден с ребра). Номер треугольника — сквозной по телам (начало тела + номер в
  /// его сетке), поэтому смежность считается один раз на сетку, а не на кадр.
  final Float64List _t;
  final Map<BodyMesh, int> _base = Map.identity();

  factory _DepthBuffer.of(
    Scene s,
    Camera cam,
    Offset center,
    Size size,
    List<double> view,
  ) {
    var total = 0;
    for (final b in s.bodies) {
      if (!_isSolid(b)) continue;
      total += b.nTriangles;
    }
    final g = GpuView.instance;
    if (g != null && total > 0) {
      final zb = _DepthBuffer._gpu(g, s, cam, center, size, total);
      if (zb != null) return zb;
    }
    final zb = _DepthBuffer(
      (size.width / cell).ceil() + 1,
      (size.height / cell).ceil() + 1,
      math.max(0.005, 0.5 / cam.scale),
      total,
    );
    var base = 0;
    for (final b in s.bodies) {
      if (!_isSolid(b)) continue;
      zb._base[b] = base;
      final n = b.positions.length ~/ 3;
      final xs = Float32List(n * 3);
      for (var i = 0; i < n; i++) {
        final (x, y, d) = cam.project(
          b.positions[i * 3],
          b.positions[i * 3 + 1],
          b.positions[i * 3 + 2],
          center,
        );
        xs[i * 3] = x / cell;
        xs[i * 3 + 1] = y / cell;
        xs[i * 3 + 2] = d;
      }
      final ix = b.indices;
      for (var t = 0; t < b.nTriangles; t++) {
        final i0 = ix[t * 3] * 3,
            i1 = ix[t * 3 + 1] * 3,
            i2 = ix[t * 3 + 2] * 3;
        zb._tri(
          base + t,
          xs[i0],
          xs[i0 + 1],
          xs[i0 + 2],
          xs[i1],
          xs[i1 + 1],
          xs[i1 + 2],
          xs[i2],
          xs[i2 + 1],
          xs[i2 + 2],
        );
      }
      base += b.nTriangles;
    }
    return zb;
  }

  /// Видеокарта находит передний треугольник каждой ячейки; здесь —
  /// только проекция вершин и уравнения треугольников для [visible].
  static _DepthBuffer? _gpu(
    GpuView g,
    Scene s,
    Camera cam,
    Offset center,
    Size size,
    int total,
  ) {
    final zb = _DepthBuffer(
      (size.width / cell).ceil() + 1,
      (size.height / cell).ceil() + 1,
      math.max(0.005, 0.5 / cam.scale),
      total,
      cpu: false,
    );
    var base = 0;
    for (final b in s.bodies) {
      if (!_isSolid(b)) continue;
      zb._base[b] = base;
      base += b.nTriangles;
    }
    final ok = g.ids(
      scene: s,
      m: gpuViewMatrix(
        yaw: cam.yaw,
        pitch: cam.pitch,
        scale: cam.scale,
        target: cam.target,
        pan: cam.pan,
        center: center,
      ),
      size: size,
      cell: cell,
      w: zb.w,
      h: zb.h,
      base: zb._base,
      out: zb.tri,
    );
    if (!ok) return null;
    for (final b in s.bodies) {
      final base = zb._base[b];
      if (base == null) continue;
      final n = b.positions.length ~/ 3;
      final xs = Float32List(n * 3);
      for (var i = 0; i < n; i++) {
        final (x, y, d) = cam.project(
          b.positions[i * 3],
          b.positions[i * 3 + 1],
          b.positions[i * 3 + 2],
          center,
        );
        xs[i * 3] = x / cell;
        xs[i * 3 + 1] = y / cell;
        xs[i * 3 + 2] = d;
      }
      final ix = b.indices;
      for (var t = 0; t < b.nTriangles; t++) {
        final i0 = ix[t * 3] * 3,
            i1 = ix[t * 3 + 1] * 3,
            i2 = ix[t * 3 + 2] * 3;
        zb._rec(
          base + t,
          xs[i0],
          xs[i0 + 1],
          xs[i0 + 2],
          xs[i1],
          xs[i1 + 1],
          xs[i1 + 2],
          xs[i2],
          xs[i2 + 1],
          xs[i2 + 2],
        );
      }
    }
    // проверка видеокарты: номер в ячейке должен быть треугольником,
    // который накрывает её центр (иначе драйвер выдал мусор — например,
    // потерял точность или перевернул строки)
    var checked = 0, bad = 0;
    final n = zb.w * zb.h;
    final step = math.max(1, n ~/ 4000);
    for (var k = 0; k < n; k += step) {
      final id = zb.tri[k];
      if (id < 0) continue;
      checked++;
      if (id >= total ||
          zb._depthAt(id, k % zb.w + 0.5, k ~/ zb.w + 0.5, 0.05) == null) {
        bad++;
      }
    }
    if (checked > 50 && bad > checked * 0.02) {
      GpuView.markBroken(
        'буфер видимости не сошёлся с сеткой ($bad из $checked)',
      );
      return null;
    }
    return zb;
  }

  /// Запись треугольника [id] для [_depthAt]; false — вырожденный.
  bool _rec(
    int id,
    double x0,
    double y0,
    double z0,
    double x1,
    double y1,
    double z1,
    double x2,
    double y2,
    double z2,
  ) {
    final area = (x1 - x0) * (y2 - y0) - (x2 - x0) * (y1 - y0);
    if (area.abs() < 1e-9) return false;
    // наклон глубины (на ячейку): у граней, видимых «по касательной»,
    // хорда сетки сильно отходит от настоящей кромки — допуск растёт с
    // наклоном, иначе такие рёбра рисовались пунктиром
    final dzdx = ((z1 - z0) * (y2 - y0) - (z2 - z0) * (y1 - y0)) / area;
    final dzdy = ((z2 - z0) * (x1 - x0) - (z1 - z0) * (x2 - x0)) / area;
    final o = id * 10;
    _t[o] = x0;
    _t[o + 1] = y0;
    _t[o + 2] = z0;
    _t[o + 3] = x1;
    _t[o + 4] = y1;
    _t[o + 5] = z1;
    _t[o + 6] = x2;
    _t[o + 7] = y2;
    _t[o + 8] = z2;
    // грань, видимая с ребра (тоньше ~0,04 px): закрыть ничего не может, а
    // из-за округления «накрывала» бы линию очерка, лежащую на ней же
    final long = math.max(
      (x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0),
      math.max(
        (x2 - x1) * (x2 - x1) + (y2 - y1) * (y2 - y1),
        (x0 - x2) * (x0 - x2) + (y0 - y2) * (y0 - y2),
      ),
    );
    _t[o + 9] = area * area < 4e-4 * long
        ? double.infinity
        : math.sqrt(dzdx * dzdx + dzdy * dzdy);
    return true;
  }

  static (int, int, int) _vkey(double x, double y, double z) =>
      ((x * 1e4).round(), (y * 1e4).round(), (z * 1e4).round());

  /// Треугольники тела [b] при отрезке [seg] его рёбер (сквозные номера):
  /// хорды сетки у самого ребра не должны прятать его куски.
  List<int> edgeIncident(BodyMesh b, int seg) =>
      _shift(b, _MeshTopo.of(b).segTris, seg);

  /// То же для стороны-кандидата очерка [k] (см. [_SilEdges]).
  List<int> silIncident(BodyMesh b, int k) =>
      _shift(b, _SilEdges.of(b).tris, k);

  List<int> _shift(BodyMesh b, _Csr csr, int i) {
    final base = _base[b];
    if (base == null) return const [];
    final from = csr.start[i], to = csr.start[i + 1];
    if (from == to) return const [];
    return [for (var k = from; k < to; k++) base + csr.items[k]];
  }

  void _tri(
    int id,
    double x0,
    double y0,
    double z0,
    double x1,
    double y1,
    double z1,
    double x2,
    double y2,
    double z2,
  ) {
    final area = (x1 - x0) * (y2 - y0) - (x2 - x0) * (y1 - y0);
    if (area.abs() < 1e-9) return;
    final minX = math.max(0, math.min(x0, math.min(x1, x2)).floor());
    final maxX = math.min(w - 1, math.max(x0, math.max(x1, x2)).ceil());
    final minY = math.max(0, math.min(y0, math.min(y1, y2)).floor());
    final maxY = math.min(h - 1, math.max(y0, math.max(y1, y2)).ceil());
    if (minX > maxX || minY > maxY) return; // вне экрана
    _rec(id, x0, y0, z0, x1, y1, z1, x2, y2, z2);
    final inv = 1 / area;
    for (var py = minY; py <= maxY; py++) {
      final cy = py + 0.5;
      for (var px = minX; px <= maxX; px++) {
        final cx = px + 0.5;
        final w0 = ((x1 - cx) * (y2 - cy) - (x2 - cx) * (y1 - cy)) * inv;
        final w1 = ((x2 - cx) * (y0 - cy) - (x0 - cx) * (y2 - cy)) * inv;
        final w2 = 1 - w0 - w1;
        if (w0 < -1e-4 || w1 < -1e-4 || w2 < -1e-4) continue;
        final d = w0 * z0 + w1 * z1 + w2 * z2;
        final k = py * w + px;
        if (d > z[k]) {
          z[k] = d;
          tri[k] = id;
        }
      }
    }
  }

  /// Глубина треугольника [id] в точке (в ячейках) или null, если точка
  /// вне его (на границе — внутри).
  double? _depthAt(int id, double x, double y, [double margin = 1e-3]) {
    final o = id * 10;
    final x0 = _t[o],
        y0 = _t[o + 1],
        x1 = _t[o + 3],
        y1 = _t[o + 4],
        x2 = _t[o + 6],
        y2 = _t[o + 7];
    final area = (x1 - x0) * (y2 - y0) - (x2 - x0) * (y1 - y0);
    if (area == 0) return null; // вырожденный (или не записан)
    final w0 = ((x1 - x) * (y2 - y) - (x2 - x) * (y1 - y)) / area;
    final w1 = ((x2 - x) * (y0 - y) - (x0 - x) * (y2 - y)) / area;
    final w2 = 1 - w0 - w1;
    final m = -margin;
    if (w0 < m || w1 < m || w2 < m) return null;
    return w0 * _t[o + 2] + w1 * _t[o + 5] + w2 * _t[o + 8];
  }

  bool visible(double x, double y, double d, [List<int> skip = const []]) {
    final cx = x / cell, cy = y / cell;
    final px = cx.floor(), py = cy.floor();
    if (px < 0 || py < 0 || px >= w || py >= h) return true;
    // быстрый отказ: передний треугольник самой ячейки уже закрывает точку
    final front = tri[py * w + px];
    if (front >= 0 && !skip.contains(front) && _hides(front, cx, cy, d)) {
      return false;
    }
    // Буфер помнит один треугольник на ячейку, и узкие треугольники (мелкие
    // скругления, полоски между струнами) в него не попадают: задние рёбра
    // просвечивали точками и штрихами. Поэтому «видно» подтверждают все
    // треугольники, которые проходят через плитку экрана с этой точкой.
    final start = _tileStart ?? _buildTiles();
    final q = (py ~/ _tile) * _tilesX + px ~/ _tile;
    for (var i = start[q]; i < start[q + 1]; i++) {
      final id = _tileItems[i];
      if (_hides(id, cx, cy, d) && !skip.contains(id)) return false;
    }
    return true;
  }

  /// Закрывает ли треугольник [id] точку (в ячейках) на глубине [d]. Рёбра
  /// (ядро 0.28) лежат точно на сетке граней — допуск только на округление.
  bool _hides(int id, double x, double y, double d) {
    final o = id * 10;
    if (_t[o + 9] == double.infinity) return false;
    final lim = d + eps;
    if (_t[o + 2] <= lim && _t[o + 5] <= lim && _t[o + 8] <= lim) return false;
    final z = _depthAt(id, x, y, 1e-7);
    return z != null && z > lim + math.min(_t[o + 9] * 0.1, eps * 4);
  }

  /// Сторона плитки в ячейках.
  static const _tile = 8;
  late final int _tilesX = (w + _tile - 1) ~/ _tile;
  Int32List? _tileStart;
  Int32List _tileItems = Int32List(0);

  /// Треугольники по плиткам экрана: плитка q — _tileItems[start[q] ..
  /// start[q + 1]). Считается при первом вопросе о видимости.
  Int32List _buildTiles() {
    final ny = (h + _tile - 1) ~/ _tile;
    final start = Int32List(_tilesX * ny + 1);
    _eachTile(ny, (q, _) => start[q + 1]++);
    for (var q = 0; q < _tilesX * ny; q++) {
      start[q + 1] += start[q];
    }
    final next = Int32List.fromList(start);
    final items = Int32List(start[_tilesX * ny]);
    _eachTile(ny, (q, id) => items[next[q]++] = id);
    _tileItems = items;
    return _tileStart = start;
  }

  void _eachTile(int ny, void Function(int q, int id) f) {
    final n = _t.length ~/ 10;
    for (var id = 0; id < n; id++) {
      final o = id * 10;
      final x0 = _t[o] / _tile, y0 = _t[o + 1] / _tile;
      final x1 = _t[o + 3] / _tile, y1 = _t[o + 4] / _tile;
      final x2 = _t[o + 6] / _tile, y2 = _t[o + 7] / _tile;
      if (_t[o + 9] == double.infinity ||
          (x1 - x0) * (y2 - y0) == (x2 - x0) * (y1 - y0)) {
        continue;
      }
      final top = math.min(y0, math.min(y1, y2));
      final bottom = math.max(y0, math.max(y1, y2));
      if (bottom < 0 || top >= ny) continue;
      final r0 = math.max(0, top.floor());
      final r1 = math.min(ny - 1, bottom.floor());
      for (var r = r0; r <= r1; r++) {
        // какие плитки ряда задевает треугольник: по кускам его сторон в
        // полосе (узкий длинный треугольник не попадает во весь габарит)
        var lo = double.infinity, hi = -double.infinity;
        void side(double ax, double ay, double bx, double by) {
          if (math.max(ay, by) < r || math.min(ay, by) > r + 1) return;
          var p = ax, q = bx;
          if (ay != by) {
            final k = (bx - ax) / (by - ay);
            p = ax + (ay.clamp(r, r + 1) - ay) * k;
            q = ax + (by.clamp(r, r + 1) - ay) * k;
          }
          lo = math.min(lo, math.min(p, q));
          hi = math.max(hi, math.max(p, q));
        }

        side(x0, y0, x1, y1);
        side(x1, y1, x2, y2);
        side(x2, y2, x0, y0);
        if (hi < 0 || lo >= _tilesX) continue;
        final c0 = math.max(0, (lo - 1e-6).floor());
        final c1 = math.min(_tilesX - 1, (hi + 1e-6).floor());
        for (var c = c0; c <= c1; c++) {
          f(r * _tilesX + c, id);
        }
      }
    }
  }

  /// Видимые куски отрезка a–b добавляются в [out] парами точек.
  void visibleParts(
    (double, double, double) a,
    (double, double, double) b,
    List<Offset> out, [
    List<int> skip = const [],
    List<Offset>? hiddenOut,
  ]) {
    if (hiddenOut != null) {
      // скрытые куски — дополнение видимых
      final vis = <Offset>[];
      visibleParts(a, b, vis, skip);
      var t0 = Offset(a.$1, a.$2);
      for (var k = 0; k + 1 < vis.length; k += 2) {
        if ((vis[k] - t0).distance > 1)
          hiddenOut
            ..add(t0)
            ..add(vis[k]);
        t0 = vis[k + 1];
      }
      final end = Offset(b.$1, b.$2);
      if ((end - t0).distance > 1)
        hiddenOut
          ..add(t0)
          ..add(end);
      out.addAll(vis);
      return;
    }
    final len = math.sqrt(
      (b.$1 - a.$1) * (b.$1 - a.$1) + (b.$2 - a.$2) * (b.$2 - a.$2),
    );
    final steps = math.max(1, (len / 1.5).ceil());
    Offset? start;
    Offset at(double t) =>
        Offset(a.$1 + (b.$1 - a.$1) * t, a.$2 + (b.$2 - a.$2) * t);
    // одна видимая проба среди скрытых (ребро уходит за грань у самой
    // вершины) — точка на грани, а не кусок ребра
    bool speck(Offset p, Offset q) =>
        (q - p).distance < math.min(1.6, len * 0.95);
    for (var i = 0; i <= steps; i++) {
      final t = i / steps;
      final p = at(t);
      final vis = visible(p.dx, p.dy, a.$3 + (b.$3 - a.$3) * t, skip);
      if (vis && start == null) {
        start = i == 0 ? p : at((i - 0.5) / steps);
      } else if (!vis && start != null) {
        final end = at((i - 0.5) / steps);
        if (!speck(start, end))
          out
            ..add(start)
            ..add(end);
        start = null;
      }
    }
    if (start != null && !speck(start, Offset(b.$1, b.$2)))
      out
        ..add(start)
        ..add(Offset(b.$1, b.$2));
  }
}

/// Заливка граней с попиксельной проверкой глубины (программный
/// z-буфер): видимость граней верна для любой геометрии — без сортировки
/// «художником» и без расчёта на направление нормалей.
class FaceImage {
  FaceImage(this.image, this.key);
  final ui.Image image;
  final FaceKey key;
}

/// Всё, от чего зависит картинка граней.
class FaceKey {
  FaceKey(
    this.scene,
    this.camera,
    this.size,
    this.res,
    this.picks, {
    this.drawingFill,
    this.edges,
  });

  /// Рёбра в самой картинке (видеокарта, при вращении); null — без них.
  final GpuEdgeStyle? edges;
  final Scene scene;
  final Camera camera;
  final Size size;
  final double res;
  final List<ModelPick> picks;

  /// Режим «чертёж»: грани — сплошным цветом листа (закрывают задние линии).
  final Color? drawingFill;

  @override
  bool operator ==(Object other) =>
      other is FaceKey &&
      identical(other.scene, scene) &&
      other.camera == camera &&
      other.size == size &&
      other.res == res &&
      other.drawingFill == drawingFill &&
      other.edges == edges &&
      listEquals(other.picks, picks);

  @override
  int get hashCode => Object.hash(identityHashCode(scene), size, res);
}

/// Цвет покраски треугольника; null — не покрашен.
Color? _painted(Uint32List? paint, int t) {
  final c = paint == null || t >= paint.length ? 0 : paint[t];
  return c == 0 ? null : Color(0xFF000000 | c >> 8);
}

/// Цвет треугольников тела: освещение по |n·v| (не зависит от того, куда
/// смотрит нормаль), выбранные грани — цветом выбора.
Int32List _triangleColors(
  BodyMesh b,
  List<double> view,
  List<ModelPick> picks, [
  Color? fill,
]) {
  final base = Color(((b.colorRgba & 0xFF) << 24) | (b.colorRgba >> 8));
  final wholeBody = picks.any(
    (p) => p.kind == PickKind.body && p.bodyId == b.bodyId,
  );
  final selFaces = wholeBody
      ? {for (var f = 0; f < b.nFaces; f++) f}
      : {
          for (final p in picks)
            if (p.kind == PickKind.face && p.bodyId == b.bodyId) p.index,
        };
  final out = Int32List(b.nTriangles);
  for (var t = 0; t < b.nTriangles; t++) {
    double lit = 0;
    for (var j = 0; j < 3; j++) {
      final v = b.indices[t * 3 + j];
      lit +=
          (b.normals[v * 3] * view[0] +
                  b.normals[v * 3 + 1] * view[1] +
                  b.normals[v * 3 + 2] * view[2])
              .abs();
    }
    lit = 0.45 + 0.55 * (lit / 3);
    final sel =
        selFaces.isNotEmpty &&
        t < b.triFace.length &&
        selFaces.contains(b.triFace[t]);
    if (fill != null && !sel) lit = 1; // чертёж: без светотени
    final c = sel
        ? BlueprintColors.selected
        : fill ?? _painted(b.triColor, t) ?? base;
    final r = (c.r * 255 * lit).round().clamp(0, 255);
    final g = (c.g * 255 * lit).round().clamp(0, 255);
    final bl = (c.b * 255 * lit).round().clamp(0, 255);
    // RGBA в памяти (little-endian): A B G R
    out[t] = (0xFF << 24) | (bl << 16) | (g << 8) | r;
  }
  return out;
}

/// Направление на зрителя для камеры (как в [ScenePainter]).
List<double> _viewDir(Camera camera) {
  final cy = math.cos(camera.yaw), sy = math.sin(camera.yaw);
  final cp = math.cos(camera.pitch), sp = math.sin(camera.pitch);
  return [-sy * cp, -cy * cp, sp];
}

/// То же, что [rasterFaces], на видеокарте; null — её нет или она не
/// справилась.
Uint8List? gpuRasterFaces(FaceKey k) {
  final g = GpuView.instance;
  if (g == null) return null;
  final c = k.camera;
  return g.faces(
    scene: k.scene,
    m: gpuViewMatrix(
      yaw: c.yaw,
      pitch: c.pitch,
      scale: c.scale,
      target: c.target,
      pan: c.pan,
      center: k.size.center(Offset.zero),
    ),
    size: k.size,
    w: math.max(1, (k.size.width * k.res).round()),
    h: math.max(1, (k.size.height * k.res).round()),
    view: _viewDir(c),
    picks: k.picks,
    selected: BlueprintColors.selected,
    fill: k.drawingFill,
    edges: k.edges,
    silhouettes: k.edges?.contours ?? true ? _SilEdges.curved : null,
    smooth: k.edges?.contours ?? true ? _SilEdges.smooth : null,
    scale: c.scale,
  );
}

/// Растеризация тел сцены (поддержки — полупрозрачные) в RGBA (w×h = size·res).
Uint8List rasterFaces(FaceKey k) {
  final w = math.max(1, (k.size.width * k.res).round());
  final h = math.max(1, (k.size.height * k.res).round());
  final color = Uint32List(w * h);
  final depth = Float32List(w * h)..fillRange(0, w * h, -double.maxFinite);
  final center = k.size.center(Offset.zero);
  final view = _viewDir(k.camera);
  final res = k.res;
  // поддержки печати: ближний слой перед моделью, смешивается в конце
  Uint32List? veil;
  Float32List? veilDepth;
  for (final b in [
    ...k.scene.bodies.where(_isSolid),
    ...k.scene.bodies.where((b) => b.flags & BodyFlags.support != 0),
  ]) {
    if (b.flags & (BodyFlags.preview | BodyFlags.previewCut) != 0) continue;
    final support = b.flags & BodyFlags.support != 0;
    final toDepth = support ? veilDepth ??= Float32List.fromList(depth) : depth;
    final toColor = support ? veil ??= Uint32List(w * h) : color;
    final n = b.positions.length ~/ 3;
    final xs = Float64List(n), ys = Float64List(n), zs = Float64List(n);
    for (var i = 0; i < n; i++) {
      final (x, y, z) = k.camera.project(
        b.positions[i * 3],
        b.positions[i * 3 + 1],
        b.positions[i * 3 + 2],
        center,
      );
      xs[i] = x * res;
      ys[i] = y * res;
      zs[i] = z;
    }
    final cols = _triangleColors(
      b,
      view,
      k.picks,
      support ? null : k.drawingFill,
    );
    for (var t = 0; t < b.nTriangles; t++) {
      var i0 = b.indices[t * 3],
          i1 = b.indices[t * 3 + 1],
          i2 = b.indices[t * 3 + 2];
      var area =
          (xs[i1] - xs[i0]) * (ys[i2] - ys[i0]) -
          (ys[i1] - ys[i0]) * (xs[i2] - xs[i0]);
      if (area.abs() < 1e-12) continue;
      if (area < 0) {
        final tmp = i1;
        i1 = i2;
        i2 = tmp;
        area = -area;
      }
      final x0 = xs[i0],
          y0 = ys[i0],
          x1 = xs[i1],
          y1 = ys[i1],
          x2 = xs[i2],
          y2 = ys[i2];
      final minX = math.max(0, math.min(x0, math.min(x1, x2)).floor());
      final maxX = math.min(w - 1, math.max(x0, math.max(x1, x2)).ceil());
      final minY = math.max(0, math.min(y0, math.min(y1, y2)).floor());
      final maxY = math.min(h - 1, math.max(y0, math.max(y1, y2)).ceil());
      if (minX > maxX || minY > maxY) continue;
      final inv = 1 / area;
      final z0 = zs[i0] * inv, z1 = zs[i1] * inv, z2 = zs[i2] * inv;
      // рёберные функции: w0 — напротив v0 и т. д.; шаг по x
      final a0 = -(y2 - y1), a1 = -(y0 - y2), a2 = -(y1 - y0);
      final eps = -1e-7 * area;
      final col = cols[t];
      for (var py = minY; py <= maxY; py++) {
        final cy = py + 0.5;
        final cx = minX + 0.5;
        var w0 = (x2 - x1) * (cy - y1) - (y2 - y1) * (cx - x1);
        var w1 = (x0 - x2) * (cy - y2) - (y0 - y2) * (cx - x2);
        var w2 = (x1 - x0) * (cy - y0) - (y1 - y0) * (cx - x0);
        var idx = py * w + minX;
        for (
          var px = minX;
          px <= maxX;
          px++, idx++, w0 += a0, w1 += a1, w2 += a2
        ) {
          if (w0 < eps || w1 < eps || w2 < eps) continue;
          final d = w0 * z0 + w1 * z1 + w2 * z2;
          if (d > toDepth[idx]) {
            toDepth[idx] = d;
            toColor[idx] = col;
          }
        }
      }
    }
  }
  final out = color.buffer.asUint8List();
  if (veil != null) {
    final over = veil.buffer.asUint8List();
    for (var i = 0; i < out.length; i += 4) {
      if (over[i + 3] == 0) continue;
      // цвета с умноженной непрозрачностью, как у видеокарты
      for (var c = 0; c < 4; c++) {
        out[i + c] =
            (over[i + c] * kSupportAlpha + out[i + c] * (1 - kSupportAlpha))
                .round();
      }
    }
  }
  return out;
}
