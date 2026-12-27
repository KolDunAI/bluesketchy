import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../core/core_api.dart';
import '../theme/palette.dart';
import 'sketch_topology.dart';

/// Вид на плоскость скетча: сколько пикселей в миллиметре и где на экране
/// начало координат. Ось Y скетча смотрит вверх.
@immutable
class ViewTransform {
  const ViewTransform({this.scale = 4, this.origin = Offset.zero});
  final double scale; // px на мм
  final Offset origin; // экранная позиция (0,0) скетча

  Offset toScreen(Vec2 v) => Offset(origin.dx + v.x * scale, origin.dy - v.y * scale);
  Vec2 toSketch(Offset o) => Vec2((o.dx - origin.dx) / scale, (origin.dy - o.dy) / scale);

  ViewTransform zoomAt(Offset focal, double factor) {
    final s = (scale * factor).clamp(0.05, 400.0);
    final f = s / scale;
    return ViewTransform(scale: s, origin: focal + (origin - focal) * f);
  }

  ViewTransform pan(Offset d) => ViewTransform(scale: scale, origin: origin + d);

  /// Вписать прямоугольник (мм) в область экрана.
  static ViewTransform fit(Rect sketchBounds, Rect screen, {double margin = 0.12}) {
    final w = math.max(sketchBounds.width, 1.0), h = math.max(sketchBounds.height, 1.0);
    final s = math.min(screen.width * (1 - 2 * margin) / w, screen.height * (1 - 2 * margin) / h)
        .clamp(0.05, 400.0);
    final c = sketchBounds.center;
    return ViewTransform(
      scale: s,
      origin: Offset(screen.center.dx - c.dx * s, screen.center.dy + c.dy * s),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ViewTransform && other.scale == scale && other.origin == origin;
  @override
  int get hashCode => Object.hash(scale, origin);
}

/// Габарит геометрии скетча (мм), null — пусто.
Rect? sketchBounds(SkSnapshot s) {
  double? x0, y0, x1, y1;
  void add(double x, double y) {
    x0 = x0 == null ? x : math.min(x0!, x);
    y0 = y0 == null ? y : math.min(y0!, y);
    x1 = x1 == null ? x : math.max(x1!, x);
    y1 = y1 == null ? y : math.max(y1!, y);
  }

  for (final e in s.entities) {
    if (e.external) continue; // оси бесконечны, начало координат — в сетке
    switch (e.type) {
      case SkEntityType.line:
        add(e.g[0], e.g[1]);
        add(e.g[2], e.g[3]);
      case SkEntityType.circle:
      case SkEntityType.arc:
        add(e.g[0] - e.g[2], e.g[1] - e.g[2]);
        add(e.g[0] + e.g[2], e.g[1] + e.g[2]);
      case SkEntityType.point:
        add(e.g[0], e.g[1]);
      case SkEntityType.ellipse || SkEntityType.ellipseArc || SkEntityType.spline:
        for (final q in e.polyline ?? const <Vec2>[]) {
          add(q.x, q.y);
        }
    }
  }
  for (final c in s.constraints) {
    if (c.type.isDimension) add(c.label.x, c.label.y);
  }
  if (x0 == null) return null;
  return Rect.fromLTRB(x0!, y0!, x1!, y1!);
}

/// Слои синьки (общие для холста и JPEG).
@immutable
class BlueprintLayers {
  const BlueprintLayers({
    this.grid = true,
    this.dimensions = true,
    this.construction = true,
    this.glyphs = GlyphMode.all,
    this.points = true,
  });
  final bool grid;
  final bool dimensions;
  final bool construction;
  final GlyphMode glyphs;
  final bool points;
}

enum GlyphMode { all, selected, none }

/// Стиль: экран (цвета определённости, dp) или файл (всё белое, мм листа).
@immutable
class BlueprintStyle {
  const BlueprintStyle.screen({this.colors = BlueprintColors.day, this.lightMode = false})
      : export = false,
        mainWidth = 2,
        thinWidth = 1.5,
        textSize = 12,
        printMode = false,
        dp = 1;

  /// Толщины в мм листа, переведённые в пиксели через [pxPerSheetMm].
  // ignore: prefer_const_constructors_in_immutables
  BlueprintStyle.file({required double pxPerSheetMm, this.printMode = false})
      : export = true,
        colors = BlueprintColors.day,
        lightMode = false,
        mainWidth = 0.5 * pxPerSheetMm,
        thinWidth = 0.25 * pxPerSheetMm,
        textSize = 3.5 * pxPerSheetMm,
        dp = pxPerSheetMm / 6.3; // ≈ 160 dpi экрана: 1 dp ≈ 0,159 мм

  final bool export;
  final BlueprintColors colors;
  final bool lightMode;
  final double mainWidth;
  final double thinWidth;
  final double textSize;

  /// «Для печати»: белый фон, тёмно-синие линии.
  final bool printMode;

  /// Пикселей на «экранный» dp — чтобы правила сетки совпадали с экраном.
  final double dp;

  Color get background => printMode ? Colors.white : colors.background;
  Color get ink => printMode ? const Color(0xFF123563) : BlueprintColors.line;
}

/// Кэш TextPainter для подписей (гайд 2.4).
class _TextCache {
  final _m = <String, TextPainter>{};
  TextPainter get(String text, double size, Color color, {FontWeight w = FontWeight.w500}) {
    final key = '$text|$size|${color.toARGB32()}|${w.value}';
    return _m.putIfAbsent(key, () {
      if (_m.length > 400) _m.clear();
      return TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            fontFamily: kMonoFont,
            fontFamilyFallback: kMonoFallback,
            fontSize: size,
            color: color,
            fontWeight: w,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
    });
  }
}

final _texts = _TextCache();

/// Рисовальщик синьки: сетка, геометрия, размеры, значки. Один и тот же для
/// холста, предпросмотра экспорта и JPEG (план UI, «Как рисуется картинка»).
class BlueprintRenderer {
  BlueprintRenderer({
    required this.snapshot,
    required this.dimensions,
    required this.view,
    required this.style,
    this.layers = const BlueprintLayers(),
    this.selection = const {},
    this.linked = const {},
    this.conflicting = const [],
    this.highlightProfiles = const [],
    this.refs = SketchRefs.empty,
    this.images = const [],
  });

  /// Фото в плоскости чертежа: образец под линиями.
  final List<SheetImage> images;

  /// Рёбра модели (пунктир) и сечение на плоскости чертежа.
  final SketchRefs refs;

  final SkSnapshot snapshot;
  final List<SkDimensionText> dimensions;
  final ViewTransform view;
  final BlueprintStyle style;
  final BlueprintLayers layers;
  final Set<int> selection;

  /// Экземпляры связанного массива, к которому относится выбор (0.13).
  final Set<int> linked;
  final List<int> conflicting;
  final List<SkProfile> highlightProfiles;

  /// Кривые замкнутых контуров — их рисуем ярко-белыми и чуть толще.
  late final Set<int> _closed = SketchTopology.of(snapshot).closed;

  void paint(Canvas canvas, Size size, {bool background = true}) {
    _visible = style.export ? Rect.largest : (Offset.zero & size).inflate(24);
    if (background) {
      final bg = style.background;
      if (style.export || style.printMode) {
        canvas.drawRect(Offset.zero & size, Paint()..color = bg);
      } else {
        // лёгкий градиент синьки: сверху чуть светлее
        canvas.drawRect(
          Offset.zero & size,
          Paint()
            ..shader = ui.Gradient.linear(Offset.zero, Offset(0, size.height),
                [Color.lerp(bg, Colors.white, 0.06)!, Color.lerp(bg, Colors.black, 0.12)!]),
        );
      }
    }
    if (!style.export) _paintImages(canvas);
    if (layers.grid) paintGrid(canvas, size, view, style);
    if (!refs.isEmpty && !style.export) _paintRefs(canvas);
    _paintProfiles(canvas);
    _paintEntities(canvas);
    if (layers.dimensions) _paintDimensions(canvas);
    if (layers.glyphs != GlyphMode.none) _paintGlyphs(canvas);
  }

  void _paintImages(Canvas canvas) {
    for (final im in images) {
      final o = view.toScreen(im.center), k = view.scale;
      paintPlacedImage(canvas, im.image, o, Offset(im.x.x, -im.x.y) * (k * im.width),
          Offset(im.y.x, -im.y.y) * (k * im.height), im.opacity);
    }
  }

  /// Сетка: сплошные линии 10 мм, при приближении — пунктир 1 мм
  /// (план UI, «Сетка»). Шаги фиксированы.
  static void paintGrid(Canvas canvas, Size size, ViewTransform v, BlueprintStyle st) {
    final ink = st.ink;
    final major = st.printMode ? ink.withValues(alpha: 0.25) : st.colors.gridMajor;
    final minor = st.printMode ? ink.withValues(alpha: 0.12) : st.colors.gridMinor;
    final tl = v.toSketch(Offset.zero), br = v.toSketch(Offset(size.width, size.height));
    final x0 = math.min(tl.x, br.x), x1 = math.max(tl.x, br.x);
    final y0 = math.min(tl.y, br.y), y1 = math.max(tl.y, br.y);

    // Сверхмелкий масштаб: линии 10 мм слиплись бы — рисуем 100 мм.
    var step = 10.0;
    var majorAlpha = 1.0;
    final px10 = 10 * v.scale / st.dp;
    if (px10 < 6) {
      step = 100;
      majorAlpha = 1;
    } else if (px10 < 12) {
      majorAlpha = (px10 - 6) / 6;
    }

    // 1 мм: проявляется, когда линии 10 мм расходятся больше чем на 80 dp
    final minorT = ((px10 - 80) / 80).clamp(0.0, 1.0);
    if (minorT > 0) {
      final p = Paint()
        ..color = minor.withValues(alpha: minor.a * minorT)
        ..strokeWidth = st.export ? st.thinWidth * 0.5 : 1;
      if (st.lightMode) {
        // слабые устройства: точки в узлах вместо штрихов
        final pts = <double>[];
        for (var x = (x0).floorToDouble(); x <= x1; x += 1) {
          for (var y = (y0).floorToDouble(); y <= y1; y += 1) {
            if (x % 10 == 0 && y % 10 == 0) continue;
            final o = v.toScreen(Vec2(x, y));
            pts..add(o.dx)..add(o.dy);
          }
          if (pts.length > 200000) break;
        }
        canvas.drawRawPoints(ui.PointMode.points, Float32List.fromList(pts), p..strokeWidth = 1.5..strokeCap = StrokeCap.round);
      } else {
        final path = Path();
        final dash = math.max(2.0 * st.dp, v.scale * 0.15), gap = dash;
        for (var x = x0.floorToDouble(); x <= x1; x += 1) {
          if (x % 10 == 0) continue;
          final sx = v.toScreen(Vec2(x, 0)).dx;
          for (var y = 0.0; y < size.height; y += dash + gap) {
            path
              ..moveTo(sx, y)
              ..lineTo(sx, y + dash);
          }
        }
        for (var y = y0.floorToDouble(); y <= y1; y += 1) {
          if (y % 10 == 0) continue;
          final sy = v.toScreen(Vec2(0, y)).dy;
          for (var x = 0.0; x < size.width; x += dash + gap) {
            path
              ..moveTo(x, sy)
              ..lineTo(x + dash, sy);
          }
        }
        canvas.drawPath(path, p..style = PaintingStyle.stroke);
      }
    }

    final path = Path();
    for (var x = (x0 / step).floorToDouble() * step; x <= x1; x += step) {
      final sx = v.toScreen(Vec2(x, 0)).dx;
      path
        ..moveTo(sx, 0)
        ..lineTo(sx, size.height);
    }
    for (var y = (y0 / step).floorToDouble() * step; y <= y1; y += step) {
      final sy = v.toScreen(Vec2(0, y)).dy;
      path
        ..moveTo(0, sy)
        ..lineTo(size.width, sy);
    }
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..color = major.withValues(alpha: major.a * majorAlpha)
        ..strokeWidth = st.export ? st.thinWidth * 0.6 : 1,
    );

    // оси через начало координат
    final o = v.toScreen(Vec2.zero);
    final axis = Paint()
      ..color = ink.withValues(alpha: st.printMode ? 0.35 : 0.55)
      ..strokeWidth = st.export ? st.thinWidth : 1.2;
    canvas.drawLine(Offset(0, o.dy), Offset(size.width, o.dy), axis);
    canvas.drawLine(Offset(o.dx, 0), Offset(o.dx, size.height), axis);
  }

  Color _entityColor(SkEntity e) {
    if (style.export) return style.ink;
    if (selection.contains(e.id)) return BlueprintColors.selected;
    if (linked.contains(e.id)) return BlueprintColors.selected.withValues(alpha: 0.5);
    if (e.conflict) return BlueprintColors.conflict;
    if (e.broken) return BlueprintColors.projectedBroken;
    if (e.external) return BlueprintColors.projected;
    // всё белое: замкнутые контуры — максимально, остальное чуть тише
    if (_closed.contains(e.id)) return BlueprintColors.line;
    return BlueprintColors.line.withValues(alpha: e.construction ? 0.6 : 0.78);
  }

  double _entityWidth(SkEntity e) {
    if (style.export) return e.construction || e.external ? style.thinWidth : style.mainWidth;
    if (e.external) return style.thinWidth;
    if (_closed.contains(e.id)) return style.mainWidth * 1.25;
    // недоопределённые тоньше: 1,5 против 2 dp (цвет не единственный признак)
    return e.fullyConstrained ? style.mainWidth : style.thinWidth;
  }

  void _paintProfiles(Canvas canvas) {
    if (highlightProfiles.isEmpty) return;
    final paint = Paint()..color = BlueprintColors.selected.withValues(alpha: 0.18);
    for (final p in highlightProfiles) {
      final path = Path();
      for (var i = 0; i < p.outer.length; i++) {
        final o = view.toScreen(p.outer[i]);
        i == 0 ? path.moveTo(o.dx, o.dy) : path.lineTo(o.dx, o.dy);
      }
      path.close();
      for (final h in p.holes) {
        for (var i = 0; i < h.length; i++) {
          final o = view.toScreen(h[i]);
          i == 0 ? path.moveTo(o.dx, o.dy) : path.lineTo(o.dx, o.dy);
        }
        path.close();
      }
      path.fillType = PathFillType.evenOdd;
      canvas.drawPath(path, paint);
    }
  }

  /// Видимая область в координатах экрана (с запасом) — для отсечения.
  Rect _visible = Rect.largest;

  bool _offscreen(SkEntity e) {
    if (_visible == Rect.largest) return false;
    // грубая рамка сущности: точки g / радиус
    final g = e.g;
    double x0, y0, x1, y1;
    switch (e.type) {
      case SkEntityType.line:
        x0 = math.min(g[0], g[2]);
        x1 = math.max(g[0], g[2]);
        y0 = math.min(g[1], g[3]);
        y1 = math.max(g[1], g[3]);
      case SkEntityType.circle || SkEntityType.arc:
        x0 = g[0] - g[2];
        x1 = g[0] + g[2];
        y0 = g[1] - g[2];
        y1 = g[1] + g[2];
      default:
        return false; // эллипсы, сплайны — без отсечения
    }
    final a = view.toScreen(Vec2(x0, y0)), b = view.toScreen(Vec2(x1, y1));
    return !_visible.overlaps(Rect.fromPoints(a, b).inflate(2));
  }

  void _paintEntities(Canvas canvas) {
    // один Path на сочетание цвета/толщины/пунктира: тысячи экземпляров
    // массива — несколько вызовов drawPath, а не по одному на сущность
    final batches = <(int, double, bool), Path>{};
    for (final e in snapshot.entities) {
      // Встроенные оси (EXTERNAL, id < 0) рисует сетка; проекции рёбер — здесь.
      if (!e.isCurve || (e.external && e.id < 0)) continue;
      if (e.construction && !layers.construction) continue;
      if (_offscreen(e)) continue;
      final color = _entityColor(e);
      final path = entityPath(e, view);
      // контрольный многоугольник сплайна — тонким пунктиром
      final poles = e.type == SkEntityType.spline && !style.export ? e.poles : null;
      if (poles != null && poles.length > 2) {
        final cp = Path()..addPolygon([for (final q in poles) view.toScreen(q)], false);
        canvas.drawPath(
          dashPath(cp, 4, 4),
          Paint()
            ..color = color.withValues(alpha: 0.45)
            ..strokeWidth = 1
            ..style = PaintingStyle.stroke,
        );
      }
      // вспомогательные и пунктирные проекции (0.29) — пунктиром
      final dashed = e.construction || (e.external && e.passive && !style.export);
      (batches[(color.toARGB32(), _entityWidth(e), dashed)] ??= Path()).addPath(path, Offset.zero);
    }
    for (final MapEntry(key: (col, w, dashed), value: path) in batches.entries) {
      final paint = Paint()
        ..color = Color(col)
        ..strokeWidth = w
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round;
      canvas.drawPath(
          dashed ? dashPath(path, style.export ? style.mainWidth * 6 : 8, style.export ? style.mainWidth * 4 : 6) : path,
          paint);
    }
    if (!layers.points || style.export) return;
    final pts = <double>[];
    final sel = <double>[];
    for (final e in snapshot.entities) {
      if (e.type != SkEntityType.point || e.merged || (e.external && e.id < 0)) continue;
      // у картинки их тысячи, и двигать по одной нечего
      if (e.picture && !selection.contains(e.id)) continue;
      final o = view.toScreen(e.p0);
      if (!_visible.contains(o)) continue;
      (selection.contains(e.id) ? sel : pts)
        ..add(o.dx)
        ..add(o.dy);
    }
    final dot = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 5
      ..color = BlueprintColors.line;
    canvas.drawRawPoints(ui.PointMode.points, Float32List.fromList(pts), dot);
    canvas.drawRawPoints(ui.PointMode.points, Float32List.fromList(sel),
        dot..color = BlueprintColors.selected..strokeWidth = 8);
    // начало координат чертежа: неподвижная точка, к ней можно привязывать
    final origin = snapshot.entity(-1);
    if (origin != null) {
      final o = view.toScreen(origin.p0);
      final on = selection.contains(-1);
      final col = on ? BlueprintColors.selected : BlueprintColors.line;
      canvas.drawCircle(o, on ? 7 : 6, Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = col);
      canvas.drawCircle(o, 2.5, Paint()..color = col);
    }
  }

  void _paintRefs(Canvas canvas) {
    final ink = style.ink;
    // фоновые линии модели — цветом проекций: к ним привязываются,
    // касание превращает линию в проекцию
    final edgePaint = Paint()
      ..color = BlueprintColors.projected.withValues(alpha: 0.75)
      ..strokeWidth = 1.2
      ..style = PaintingStyle.stroke;
    final path = Path();
    for (final e in refs.edges) {
      for (var i = 0; i < e.pts.length; i++) {
        final o = view.toScreen(e.pts[i]);
        i == 0 ? path.moveTo(o.dx, o.dy) : path.lineTo(o.dx, o.dy);
      }
    }
    canvas.drawPath(dashPath(path, 6, 4), edgePaint);
    final sec = <double>[];
    for (final p in refs.section) {
      final o = view.toScreen(p);
      sec..add(o.dx)..add(o.dy);
    }
    canvas.drawRawPoints(
      ui.PointMode.lines,
      Float32List.fromList(sec),
      Paint()
        ..color = ink.withValues(alpha: 0.7)
        ..strokeWidth = 1.4
        ..strokeCap = StrokeCap.round,
    );
  }

  static Path entityPath(SkEntity e, ViewTransform v) {
    final path = Path();
    switch (e.type) {
      case SkEntityType.line when e.external && e.id < 0:
        // Встроенная ось: g = точка и единичное направление, рисуется бесконечной.
        final d = Vec2(e.g[2], e.g[3]) * 1e6;
        final a = v.toScreen(e.p0 - d), b = v.toScreen(e.p0 + d);
        path
          ..moveTo(a.dx, a.dy)
          ..lineTo(b.dx, b.dy);
      case SkEntityType.line:
        final a = v.toScreen(e.p0), b = v.toScreen(e.p1);
        path
          ..moveTo(a.dx, a.dy)
          ..lineTo(b.dx, b.dy);
      case SkEntityType.circle:
        path.addOval(Rect.fromCircle(center: v.toScreen(e.p0), radius: e.radius * v.scale));
      case SkEntityType.arc:
        final c = v.toScreen(e.p0);
        var sweep = e.g[4] - e.g[3];
        if (sweep <= 0) sweep += 2 * math.pi;
        // экран: Y вниз, поэтому углы с минусом
        path.addArc(Rect.fromCircle(center: c, radius: e.radius * v.scale), -e.g[3], -sweep);
      case SkEntityType.ellipse || SkEntityType.ellipseArc || SkEntityType.spline:
        final pl = e.polyline;
        if (pl != null && pl.length > 1) {
          final o = v.toScreen(pl.first);
          path.moveTo(o.dx, o.dy);
          for (final q in pl.skip(1)) {
            final w = v.toScreen(q);
            path.lineTo(w.dx, w.dy);
          }
          if (e.type == SkEntityType.ellipse) path.close();
        }
      default:
    }
    return path;
  }

  static Path dashPath(Path src, double dash, double gap) {
    final out = Path();
    for (final m in src.computeMetrics()) {
      var d = 0.0;
      while (d < m.length) {
        out.addPath(m.extractPath(d, math.min(d + dash, m.length)), Offset.zero);
        d += dash + gap;
      }
    }
    return out;
  }

  String _dimText(SkConstraint c, SkDimensionText? t) {
    final v = c.value;
    String n(double x) {
      final r = (x * 100).round() / 100;
      return r == r.roundToDouble() ? r.toStringAsFixed(0) : r.toString();
    }

    final body = switch (c.type) {
      SkConstraintType.diameter => '⌀${n(v)}',
      SkConstraintType.radius => 'R${n(v)}',
      SkConstraintType.angle => '${n(v * 180 / math.pi)}°',
      _ => n(v),
    };
    final fx = (t?.formula ?? c.formula) && !style.export ? 'fx ' : '';
    final ref = c.driving ? '' : '(';
    final refEnd = c.driving ? '' : ')';
    return '$fx$ref$body$refEnd';
  }

  /// Больше видимых размеров копий массива — только у выбранного.
  static const maxPatternDims = 150;

  void _paintDimensions(Canvas canvas) {
    final texts = {for (final t in dimensions) t.id: t};
    // отсечение по подписи; размеры копий массива при большом числе —
    // только у выбранного
    final shown = [
      for (final c in snapshot.constraints)
        if (c.type.isDimension && _visible.contains(view.toScreen(c.label))) c
    ];
    final manyCopies = shown.where((c) => c.pattern).length > maxPatternDims;
    for (final c in shown) {
      if (manyCopies && c.pattern && !selection.contains(c.id) && !c.refs.any(selection.contains)) continue;
      final selected = selection.contains(c.id);
      final conflict = conflicting.contains(c.id) || c.conflict;
      // размеры копий массива (0.19) — приглушённо: они следуют оригиналу
      final color = style.export
          ? style.ink
          : conflict
              ? BlueprintColors.conflict
              : selected
                  ? BlueprintColors.selected
                  : c.pattern
                      ? BlueprintColors.line.withValues(alpha: 0.5)
                      : BlueprintColors.line;
      final paint = Paint()
        ..color = color.withValues(alpha: style.export ? 1 : color.a * 0.9)
        ..strokeWidth = style.export ? style.thinWidth : 1
        ..style = PaintingStyle.stroke;
      final label = view.toScreen(c.label);
      final e = c.refs.isEmpty ? null : snapshot.entity(c.refs.first);

      // линейные размеры: длина отрезка, точка—точка, точка—прямая,
      // прямая—прямая, точка—окружность; по X/Y — горизонтально/вертикально
      if (c.type == SkConstraintType.distance ||
          c.type == SkConstraintType.distanceX ||
          c.type == SkConstraintType.distanceY) {
        final ends = linearEnds(snapshot, c);
        if (ends != null) {
          Offset? dir;
          if (c.type != SkConstraintType.distance) {
            final o = view.toScreen(Vec2.zero);
            final ax = view.toScreen(
                    c.type == SkConstraintType.distanceX ? const Vec2(1, 0) : const Vec2(0, 1)) -
                o;
            if (ax.distance > 1e-9) dir = ax / ax.distance;
          }
          _linear(canvas, view.toScreen(ends.$1), view.toScreen(ends.$2), label, paint,
              _dimText(c, texts[c.id]), color, dir: dir);
          continue;
        }
      }
      // 0.25: размер между двумя окружностями или дугами
      final e2 = c.refs.length == 2 ? snapshot.entity(c.refs[1]) : null;
      if (c.type == SkConstraintType.distance && e != null && e2 != null && _round(e) && _round(e2)) {
        final seg = circlePairSegment(e, e2, c.label);
        _linear(canvas, view.toScreen(seg.$1), view.toScreen(seg.$2), label, paint, _dimText(c, texts[c.id]), color);
        continue;
      }
      if (e != null && (e.type == SkEntityType.circle || e.type == SkEntityType.arc)) {
        final center = view.toScreen(e.p0);
        final r = e.radius * view.scale;
        final dir = label - center;
        final dl = dir.distance == 0 ? 1.0 : dir.distance;
        final u = dir / dl;
        final edge = center + u * r;
        if (c.type == SkConstraintType.diameter) {
          final opp = center - u * r;
          canvas.drawLine(opp, label, paint);
          _arrow(canvas, label, edge, paint);
          _arrow(canvas, center, opp, paint);
        } else {
          canvas.drawLine(center, label, paint);
          _arrow(canvas, center, edge, paint);
        }
        _label(canvas, _dimText(c, texts[c.id]), label, color);
        continue;
      }
      if (c.type == SkConstraintType.angle && c.refs.length == 2) {
        final l1 = snapshot.entity(c.refs[0]), l2 = snapshot.entity(c.refs[1]);
        if (l1 != null && l2 != null) {
          final p = _intersect(l1, l2) ?? l1.p0;
          final cp = view.toScreen(p);
          final r = (label - cp).distance;
          final (start, sweep) = angleArc(l1, l2, c.value, label - cp);
          canvas.drawArc(Rect.fromCircle(center: cp, radius: r), start, sweep, false, paint);
          // выносные: если дуга кончается за отрезком — тонкая линия до неё
          for (final t in [start, start + sweep]) {
            final end = cp + Offset(math.cos(t), math.sin(t)) * (r + 6);
            canvas.drawLine(cp, end, Paint()
              ..color = paint.color.withValues(alpha: 0.45)
              ..strokeWidth = math.max(0.6, paint.strokeWidth * 0.6));
          }
        }
      }
      _label(canvas, _dimText(c, texts[c.id]), label, color);
    }
  }

  /// Дуга углового размера на экране: между лучами двух прямых, именно
  /// величиной [value] (её угол между лучами), с той стороны вершины, где
  /// подпись ([toLabel] — от вершины к подписи). Возвращает (начало, размах)
  /// для [Canvas.drawArc].
  static (double, double) angleArc(SkEntity l1, SkEntity l2, double value, Offset toLabel) {
    // направления в экранных осях (y вниз)
    final a1 = math.atan2(-(l1.g[3] - l1.g[1]), l1.g[2] - l1.g[0]);
    final a2 = math.atan2(-(l2.g[3] - l2.g[1]), l2.g[2] - l2.g[0]);
    final v = value.abs() % (2 * math.pi);
    final want = v > math.pi ? 2 * math.pi - v : v;
    double norm(double a) {
      var x = a % (2 * math.pi);
      if (x > math.pi) x -= 2 * math.pi;
      if (x <= -math.pi) x += 2 * math.pi;
      return x;
    }

    final lab = toLabel.distance < 1e-6 ? null : math.atan2(toLabel.dy, toLabel.dx);
    (double, double)? best;
    var bestScore = double.infinity;
    for (final f1 in const [0.0, math.pi]) {
      for (final f2 in const [0.0, math.pi]) {
        final u1 = a1 + f1, u2 = a2 + f2;
        final sw = norm(u2 - u1); // кратчайший поворот от луча 1 к лучу 2
        final err = (sw.abs() - want).abs();
        final mid = u1 + sw / 2;
        final off = lab == null ? 0.0 : norm(mid - lab).abs();
        final score = err * 10 + off;
        if (score < bestScore) {
          bestScore = score;
          best = (u1, sw);
        }
      }
    }
    return best!;
  }

  static bool _round(SkEntity e) => e.type == SkEntityType.circle || e.type == SkEntityType.arc;

  /// Режим размера между окружностями (как в ядре 0.25, data[0]):
  /// 1 — общий центр, 2 — пересекаются, 3 — порознь, 4 — одна внутри другой.
  static int circlePairMode(SkEntity a, SkEntity b) {
    final d = a.p0.distanceTo(b.p0);
    if (d < 1e-9) return 1;
    final r1 = a.radius, r2 = b.radius;
    if (d >= r1 + r2 - 1e-9) return 3;
    if (d <= (r1 - r2).abs() + 1e-9) return 4;
    return 2;
  }

  /// Концы измеряемого отрезка размера между окружностями.
  static (Vec2, Vec2) circlePairSegment(SkEntity a, SkEntity b, Vec2 label) {
    Vec2 along(Vec2 o, Vec2 u, double r) => Vec2(o.x + u.x * r, o.y + u.y * r);
    Vec2 unit(Vec2 from, Vec2 to) {
      final dx = to.x - from.x, dy = to.y - from.y;
      final l = math.sqrt(dx * dx + dy * dy);
      return l < 1e-12 ? const Vec2(1, 0) : Vec2(dx / l, dy / l);
    }

    switch (circlePairMode(a, b)) {
      case 1:
        final u = unit(a.p0, label);
        return (along(a.p0, u, a.radius), along(b.p0, u, b.radius));
      case 2:
        return (a.p0, b.p0);
      case 3:
        final u = unit(a.p0, b.p0);
        return (along(a.p0, u, a.radius), along(b.p0, u, -b.radius));
      default:
        final (big, small) = a.radius >= b.radius ? (a, b) : (b, a);
        final u = unit(big.p0, small.p0);
        return (along(small.p0, u, small.radius), along(big.p0, u, big.radius));
    }
  }

  /// Попадание по размеру так, как он нарисован: подпись, размерная линия
  /// со стрелками (и вынос стрелок наружу), выносные линии, дуга угла.
  /// [at], [r] — мм скетча, [pxMm] — мм скетча на пиксель экрана.
  /// Возвращает (id, часть): 0 — подпись, 1 — размерная/дуга, 2 — выносная.
  static (int, int)? dimensionAt(SkSnapshot s, Vec2 at, double r, double pxMm, {double textPx = 12}) {
    (int, int)? best;
    var bestScore = double.infinity;
    void hit(int id, int part, double d) {
      if (d > r) return;
      final score = d + part * r;
      if (score < bestScore) {
        bestScore = score;
        best = (id, part);
      }
    }

    double seg(Vec2 a, Vec2 b) {
      final d = b - a;
      final l2 = d.x * d.x + d.y * d.y;
      var t = l2 < 1e-18 ? 0.0 : ((at.x - a.x) * d.x + (at.y - a.y) * d.y) / l2;
      t = t.clamp(0.0, 1.0);
      return at.distanceTo(a + d * t);
    }

    // прямоугольник подписи вокруг точки на размерной (текст над линией)
    double box(Vec2 c, Vec2 u, double hw, double hh) {
      final d = at - c;
      final x = (d.x * u.x + d.y * u.y).abs() - hw;
      final y = (-d.x * u.y + d.y * u.x).abs() - hh;
      final mx = math.max(x, 0.0), my = math.max(y, 0.0);
      return math.sqrt(mx * mx + my * my);
    }

    for (final c in s.constraints) {
      if (!c.type.isDimension) continue;
      var v = c.value;
      if (c.type == SkConstraintType.angle) v = v * 180 / math.pi;
      final rv = (v * 100).round() / 100;
      final chars = (rv == rv.roundToDouble() ? rv.toStringAsFixed(0) : rv.toString()).length +
          (c.formula ? 3 : 0) +
          (c.driving ? 0 : 2) +
          1;
      final hw = (chars * textPx * 0.3 + 4) * pxMm;
      final hh = (textPx + 4) * pxMm;

      void linear(Vec2 a, Vec2 b, Vec2? dir) {
        var u = dir;
        if (u == null) {
          final d = b - a;
          if (d.length < 1e-9) {
            hit(c.id, 1, seg(a, c.label));
            hit(c.id, 0, box(c.label, const Vec2(1, 0), hw, hh));
            return;
          }
          u = d * (1 / d.length);
        }
        final n = Vec2(-u.y, u.x);
        double dot(Vec2 p, Vec2 q) => p.x * q.x + p.y * q.y;
        final offA = dot(c.label - a, n), offB = dot(c.label - b, n);
        final a2 = a + n * offA, b2 = b + n * offB;
        hit(c.id, 2, seg(a, a2));
        hit(c.id, 2, seg(b, b2));
        final len = a2.distanceTo(b2);
        if (len < 1e-9) {
          hit(c.id, 1, seg(a2, c.label));
          hit(c.id, 0, box(c.label, u, hw, hh));
          return;
        }
        final w = (b2 - a2) * (1 / len);
        // стрелки снаружи, если тесно (как в _linear: 7 px стрелка)
        final tight = len / pxMm < 2 * 7 + 4;
        final out = tight ? w * (15 * pxMm) : Vec2.zero;
        hit(c.id, 1, seg(a2 - out, b2 + out));
        final t = dot(c.label - a2, w);
        var txt = (a2 + b2) * 0.5;
        if (t < 0 || t > len) {
          txt = a2 + w * t;
          hit(c.id, 1, seg(t < 0 ? a2 : b2, txt));
        }
        hit(c.id, 0, box(txt, w, hw, hh));
      }

      final e = c.refs.isEmpty ? null : s.entity(c.refs.first);
      final e2 = c.refs.length == 2 ? s.entity(c.refs[1]) : null;
      if (c.type == SkConstraintType.distance && e != null && e2 != null && _round(e) && _round(e2)) {
        final sg = circlePairSegment(e, e2, c.label);
        linear(sg.$1, sg.$2, null);
        continue;
      }
      if (c.type == SkConstraintType.distance ||
          c.type == SkConstraintType.distanceX ||
          c.type == SkConstraintType.distanceY) {
        final ends = linearEnds(s, c);
        if (ends != null) {
          linear(ends.$1, ends.$2, switch (c.type) {
            SkConstraintType.distanceX => const Vec2(1, 0),
            SkConstraintType.distanceY => const Vec2(0, 1),
            _ => null,
          });
          continue;
        }
      }
      hit(c.id, 0, box(c.label, const Vec2(1, 0), hw, hh));
      if (e != null && _round(e)) {
        final d = c.label - e.p0;
        final l = d.length;
        final u = l < 1e-12 ? const Vec2(1, 0) : d * (1 / l);
        final from = c.type == SkConstraintType.diameter ? e.p0 - u * e.radius : e.p0;
        hit(c.id, 1, seg(from, c.label.distanceTo(e.p0) > e.radius ? c.label : e.p0 + u * e.radius));
        continue;
      }
      if (c.type == SkConstraintType.angle && c.refs.length == 2) {
        final l1 = s.entity(c.refs[0]), l2 = s.entity(c.refs[1]);
        if (l1 == null || l2 == null) continue;
        final p = _intersect(l1, l2) ?? l1.p0;
        final rad = c.label.distanceTo(p);
        final ring = (at.distanceTo(p) - rad).abs();
        if (ring > r) continue;
        final (start, sweep) = angleArc(l1, l2, c.value, Offset(c.label.x - p.x, -(c.label.y - p.y)));
        // угол касания в экранных осях (y вниз), как у angleArc
        final ta = math.atan2(-(at.y - p.y), at.x - p.x);
        var rel = (ta - start) * sweep.sign;
        rel = rel % (2 * math.pi);
        final slack = rad > 1e-9 ? r / rad : 0.0;
        if (rel <= sweep.abs() + slack || rel >= 2 * math.pi - slack) hit(c.id, 1, ring);
      }
    }
    return best;
  }

  /// Измеряемые концы линейного размера (distance / distanceX / distanceY)
  /// в координатах скетча; null — не линейный (окружности, нет сущностей).
  static (Vec2, Vec2)? linearEnds(SkSnapshot s, SkConstraint c) {
    if (c.refs.isEmpty) return null;
    final e0 = s.entity(c.refs[0]);
    if (e0 == null) return null;
    if (c.refs.length == 1) {
      return e0.type == SkEntityType.line ? (e0.p0, e0.p1) : null;
    }
    final e1 = s.entity(c.refs[1]);
    if (e1 == null) return null;
    Vec2 foot(Vec2 p, SkEntity l, {bool clamp = false}) {
      final d = l.p1 - l.p0;
      final len2 = d.x * d.x + d.y * d.y;
      if (len2 < 1e-18) return l.p0;
      var t = ((p.x - l.p0.x) * d.x + (p.y - l.p0.y) * d.y) / len2;
      if (clamp) t = t.clamp(0.0, 1.0);
      return l.p0 + d * t;
    }

    Vec2 onCircle(Vec2 p, SkEntity c) {
      final d = p - c.p0;
      final l = d.length;
      return l < 1e-12 ? Vec2(c.p0.x + c.radius, c.p0.y) : c.p0 + d * (c.radius / l);
    }

    final pt0 = e0.type == SkEntityType.point, pt1 = e1.type == SkEntityType.point;
    final ln0 = e0.type == SkEntityType.line, ln1 = e1.type == SkEntityType.line;
    final rd0 = _round(e0), rd1 = _round(e1);
    if (pt0 && pt1) return (e0.p0, e1.p0);
    if (pt0 && ln1) return (e0.p0, foot(e0.p0, e1));
    if (ln0 && pt1) return (foot(e1.p0, e0), e1.p0);
    if (ln0 && ln1) {
      // параллельные: от точки первой прямой напротив подписи
      final a = foot(c.label, e0, clamp: true);
      return (a, foot(a, e1));
    }
    if (pt0 && rd1) return (e0.p0, onCircle(e0.p0, e1));
    if (rd0 && pt1) return (onCircle(e1.p0, e0), e1.p0);
    return null;
  }

  /// Линейный размер между точками экрана [a] и [b]: выносные линии,
  /// размерная через подпись, стрелки. [dir] — направление размерной
  /// (для distanceX/Y), иначе вдоль a→b. Если стрелкам тесно — снаружи.
  void _linear(Canvas canvas, Offset a, Offset b, Offset label, Paint paint, String text, Color color,
      {Offset? dir}) {
    var u = dir;
    if (u == null) {
      final d = b - a;
      if (d.distance < 0.5) {
        canvas.drawLine(a, label, paint);
        _label(canvas, text, label, color);
        return;
      }
      u = d / d.distance;
    }
    double dot(Offset p, Offset q) => p.dx * q.dx + p.dy * q.dy;
    final n = Offset(-u.dy, u.dx);
    final offA = dot(label - a, n), offB = dot(label - b, n);
    final a2 = a + n * offA, b2 = b + n * offB;
    // выносные линии: от точки до размерной и чуть за неё
    if (offA.abs() > 1) canvas.drawLine(a, a2 + n * (offA.sign * 4), paint);
    if (offB.abs() > 1) canvas.drawLine(b, b2 + n * (offB.sign * 4), paint);
    final len = (b2 - a2).distance;
    if (len < 0.5) {
      canvas.drawLine(a2, label, paint);
      _label(canvas, text, label, color, angle: math.atan2(u.dy, u.dx));
      return;
    }
    final v = (b2 - a2) / len;
    final s = style.export ? style.mainWidth * 5 : 7.0;
    if (len >= 2 * s + 4) {
      canvas.drawLine(a2, b2, paint);
      _arrow(canvas, a2, b2, paint);
      _arrow(canvas, b2, a2, paint);
    } else {
      // тесно: стрелки снаружи, острия — к выносным
      final out = v * (s + 8);
      canvas.drawLine(a2 - out, b2 + out, paint);
      _arrow(canvas, a2 - out, a2, paint);
      _arrow(canvas, b2 + out, b2, paint);
    }
    // подпись: посередине, а если её унесли за выносные — там, с продлением
    final t = dot(label - a2, v);
    var at = (a2 + b2) / 2;
    if (t < 0) {
      at = a2 + v * t;
      canvas.drawLine(a2, at, paint);
    } else if (t > len) {
      at = a2 + v * t;
      canvas.drawLine(b2, at, paint);
    }
    _label(canvas, text, at, color, angle: math.atan2(v.dy, v.dx));
  }

  static Vec2? _intersect(SkEntity a, SkEntity b) {
    final x1 = a.g[0], y1 = a.g[1], x2 = a.g[2], y2 = a.g[3];
    final x3 = b.g[0], y3 = b.g[1], x4 = b.g[2], y4 = b.g[3];
    final d = (x1 - x2) * (y3 - y4) - (y1 - y2) * (x3 - x4);
    if (d.abs() < 1e-9) return null;
    final t = ((x1 - x3) * (y3 - y4) - (y1 - y3) * (x3 - x4)) / d;
    return Vec2(x1 + t * (x2 - x1), y1 + t * (y2 - y1));
  }

  void _arrow(Canvas canvas, Offset from, Offset to, Paint p) {
    final d = to - from;
    final l = d.distance;
    if (l < 1) return;
    final u = d / l;
    final s = style.export ? style.mainWidth * 5 : 7.0;
    final n = Offset(-u.dy, u.dx);
    final path = Path()
      ..moveTo(to.dx, to.dy)
      ..lineTo(to.dx - u.dx * s + n.dx * s * 0.35, to.dy - u.dy * s + n.dy * s * 0.35)
      ..lineTo(to.dx - u.dx * s - n.dx * s * 0.35, to.dy - u.dy * s - n.dy * s * 0.35)
      ..close();
    canvas.drawPath(path, Paint()..color = p.color);
  }

  void _label(Canvas canvas, String text, Offset at, Color color, {double angle = 0}) {
    final tp = _texts.get(text, style.textSize, color);
    canvas.save();
    canvas.translate(at.dx, at.dy);
    var a = angle;
    if (a > math.pi / 2) a -= math.pi;
    if (a < -math.pi / 2) a += math.pi;
    canvas.rotate(a);
    final r = Rect.fromCenter(
        center: Offset(0, -tp.height / 2 - 2), width: tp.width + 8, height: tp.height + 2);
    // подложка цвета фона, чтобы число читалось поверх сетки
    canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(3)),
        Paint()..color = style.background.withValues(alpha: 0.85));
    tp.paint(canvas, r.topLeft + const Offset(4, 1));
    canvas.restore();
  }

  static const _glyph = {
    SkConstraintType.horizontal: 'H',
    SkConstraintType.vertical: 'V',
    SkConstraintType.parallel: '∥',
    SkConstraintType.perpendicular: '⊥',
    SkConstraintType.tangent: 'T',
    SkConstraintType.equal: '=',
    SkConstraintType.concentric: '◎',
    SkConstraintType.midpoint: '△',
    SkConstraintType.symmetric: '][',
    SkConstraintType.collinear: '⫽',
    SkConstraintType.pointOnCurve: '•',
    SkConstraintType.fix: '⚓',
  };

  /// Больше видимых значков — показываем только у выбранного: тысячи
  /// значков массива нечитаемы и тормозят кадр.
  static const maxGlyphs = 400;

  /// Значки ограничений: позиции UI считает сам по refs (API 0.2.0, п. 5).
  /// Копии ограничений связанного массива (флаг pattern) — только у
  /// выбранного: форму копий держит связь.
  List<(SkConstraint, Offset, String)> glyphSpots([Rect? area]) {
    final vis = area ?? _visible;
    final out = <(SkConstraint, Offset, String)>[];
    if (layers.glyphs == GlyphMode.none) return out;
    final perEntity = <int, int>{};
    var onlySelected = layers.glyphs == GlyphMode.selected;
    for (var pass = 0; pass < 2; pass++) {
      out.clear();
      perEntity.clear();
      for (final c in snapshot.constraints) {
        final g = _glyph[c.type];
        if (g == null || c.refs.isEmpty) continue;
        final related = c.refs.any(selection.contains) || selection.contains(c.id);
        if ((onlySelected || c.pattern) && !related) continue;
        for (final ref in c.refs.take(2)) {
          final e = snapshot.entity(ref);
          if (e == null) continue;
          final k = perEntity.update(ref, (v) => v + 1, ifAbsent: () => 0);
          Offset at;
          if (e.type == SkEntityType.line) {
            final a = view.toScreen(e.p0), b = view.toScreen(e.p1);
            final d = b - a;
            final l = d.distance == 0 ? 1.0 : d.distance;
            at = (a + b) / 2 + Offset(-d.dy / l, d.dx / l) * 12 + (d / l) * (k * 16.0);
          } else if (e.isCurve) {
            at = view.toScreen(e.p0) +
                Offset(e.radius * view.scale * 0.72 + 10, -(e.radius * view.scale * 0.72 + 10) + k * 16);
          } else {
            at = view.toScreen(e.p0) + Offset(10, -10 - k * 16.0);
          }
          if (vis.contains(at)) out.add((c, at, g));
        }
      }
      if (onlySelected || out.length <= maxGlyphs) break;
      onlySelected = true;
    }
    return out;
  }

  /// Ограничение, чей значок под точкой экрана (для выбора касанием).
  int? glyphAt(Offset p, Size size, {double slop = 6}) {
    _visible = (Offset.zero & size).inflate(24);
    int? best;
    var bd = double.infinity;
    for (final (c, at, _) in glyphSpots()) {
      final d = (at - p).distance;
      if (d <= 9 + slop && d < bd) {
        bd = d;
        best = c.id;
      }
    }
    return best;
  }

  void _paintGlyphs(Canvas canvas) {
    for (final (c, at, g) in glyphSpots()) {
      final conflict = conflicting.contains(c.id) || c.conflict;
      final color = style.export
          ? style.ink
          : conflict
              ? BlueprintColors.conflict
              : selection.contains(c.id)
                  ? BlueprintColors.selected
                  : c.pattern
                      ? BlueprintColors.line.withValues(alpha: 0.45)
                      : BlueprintColors.line;
      final tp = _texts.get(conflict ? '$g!' : g, style.export ? style.textSize * 0.8 : 10, color, w: FontWeight.w700);
      final r = Rect.fromCenter(center: at, width: tp.width + 6, height: tp.height + 2);
      canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(4)),
          Paint()..color = style.background.withValues(alpha: 0.8));
      canvas.drawRRect(
          RRect.fromRectAndRadius(r, const Radius.circular(4)),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 0.8
            ..color = color.withValues(alpha: 0.6));
      tp.paint(canvas, r.topLeft + const Offset(3, 1));
    }
  }
}

/// Фото под чертежом: центр, оси и размер в мм чертежа.
typedef SheetImage = ({
  ui.Image image,
  Vec2 center,
  Vec2 x,
  Vec2 y,
  double width,
  double height,
  double opacity,
});

/// Фото параллелограммом: [right] и [up] — его ширина и высота на экране.
void paintPlacedImage(Canvas canvas, ui.Image im, Offset center, Offset right, Offset up, double opacity) {
  if ((right.dx * up.dy - right.dy * up.dx).abs() < 1) return; // с ребра
  canvas
    ..save()
    ..transform(Float64List.fromList([
      right.dx, right.dy, 0, 0, //
      -up.dx, -up.dy, 0, 0,
      0, 0, 1, 0,
      center.dx, center.dy, 0, 1,
    ]))
    ..drawImageRect(
      im,
      Rect.fromLTWH(0, 0, im.width.toDouble(), im.height.toDouble()),
      const Rect.fromLTWH(-0.5, -0.5, 1, 1),
      Paint()
        ..filterQuality = FilterQuality.medium
        ..color = Color.fromRGBO(255, 255, 255, opacity),
    )
    ..restore();
}
