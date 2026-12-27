import 'dart:math' as math;

import '../core/core_api.dart';

/// Измерение в чертеже по снимку: одна кривая — её размеры, область —
/// площадь и периметр, цепочка — длина, две — расстояние или угол.
/// [segment] — что показать линией на холсте (точки измеренного
/// расстояния).
class SketchMeasure {
  const SketchMeasure(this.lines, {this.segment});
  final List<String> lines;
  final (Vec2, Vec2)? segment;
}

String _deg(double rad) => '${(rad * 180 / math.pi).toStringAsFixed(2)}°';
String _a(double v) => '${v.toStringAsFixed(2)} мм²';

/// Длина кривой (отрезок, окружность, дуга, эллипс, сплайн — по полилинии).
double curveLength(SkSnapshot s, SkEntity e) {
  switch (e.type) {
    case SkEntityType.line:
      return Vec2(e.g[0], e.g[1]).distanceTo(Vec2(e.g[2], e.g[3]));
    case SkEntityType.circle:
      return 2 * math.pi * e.g[2];
    case SkEntityType.arc:
      return e.g[2] * _sweep(e);
    default:
      final pl = e.polyline;
      if (pl == null) return 0;
      var l = 0.0;
      for (var i = 1; i < pl.length; i++) {
        l += pl[i - 1].distanceTo(pl[i]);
      }
      return l;
  }
}

double _sweep(SkEntity arc) {
  var d = (arc.g[4] - arc.g[3]) % (2 * math.pi);
  if (d <= 1e-12) d += 2 * math.pi;
  return d;
}

double polygonArea(List<Vec2> p) {
  var a = 0.0;
  for (var i = 0; i < p.length; i++) {
    final q = p[(i + 1) % p.length];
    a += p[i].x * q.y - q.x * p[i].y;
  }
  return a.abs() / 2;
}

double polygonPerimeter(List<Vec2> p) {
  var l = 0.0;
  for (var i = 0; i < p.length; i++) {
    l += p[i].distanceTo(p[(i + 1) % p.length]);
  }
  return l;
}

Vec2 _closestOnSeg(Vec2 p, Vec2 a, Vec2 b) {
  final d = b - a;
  final l2 = d.x * d.x + d.y * d.y;
  if (l2 < 1e-18) return a;
  final t = (((p.x - a.x) * d.x + (p.y - a.y) * d.y) / l2).clamp(0.0, 1.0);
  return a + d * t;
}

/// Полилиния кривой (для ближайших точек между любыми кривыми).
List<Vec2> _poly(SkEntity e) {
  switch (e.type) {
    case SkEntityType.point:
      return [e.p0];
    case SkEntityType.line:
      return [Vec2(e.g[0], e.g[1]), Vec2(e.g[2], e.g[3])];
    case SkEntityType.circle:
    case SkEntityType.arc:
      final a0 = e.type == SkEntityType.arc ? e.g[3] : 0.0;
      final sw = e.type == SkEntityType.arc ? _sweep(e) : 2 * math.pi;
      const n = 128;
      return [
        for (var k = 0; k <= n; k++)
          Vec2(e.g[0] + e.g[2] * math.cos(a0 + sw * k / n), e.g[1] + e.g[2] * math.sin(a0 + sw * k / n)),
      ];
    default:
      return e.polyline ?? [e.p0];
  }
}

/// Ближайшие точки двух полилиний.
(Vec2, Vec2) _closest(List<Vec2> a, List<Vec2> b) {
  var best = double.infinity;
  (Vec2, Vec2) out = (a.first, b.first);
  void consider(Vec2 p, Vec2 q) {
    final d = p.distanceTo(q);
    if (d < best) {
      best = d;
      out = (p, q);
    }
  }

  List<(Vec2, Vec2)> segs(List<Vec2> p) => p.length == 1 ? [(p[0], p[0])] : [for (var i = 1; i < p.length; i++) (p[i - 1], p[i])];
  final sa = segs(a), sb = segs(b);
  for (final (a0, a1) in sa) {
    for (final (b0, b1) in sb) {
      consider(a0, _closestOnSeg(a0, b0, b1));
      consider(a1, _closestOnSeg(a1, b0, b1));
      consider(_closestOnSeg(b0, a0, a1), b0);
      consider(_closestOnSeg(b1, a0, a1), b1);
    }
  }
  return out;
}

bool _round(SkEntity e) => e.type == SkEntityType.circle || e.type == SkEntityType.arc;

SketchMeasure measureSketch(
  SkSnapshot s,
  List<int> ids, {
  SkProfile? region,
  bool chain = false,
  required String Function(double) mm,
}) {
  final out = <String>[];
  (Vec2, Vec2)? seg;
  if (region != null) {
    final holes = region.holes.fold<double>(0, (a, h) => a + polygonArea(h));
    final area = region.area > 0 ? region.area : polygonArea(region.outer) - holes;
    final per = polygonPerimeter(region.outer) + region.holes.fold<double>(0, (a, h) => a + polygonPerimeter(h));
    out.add('Площадь области: ${_a(area)}');
    out.add('Периметр: ${mm(per)}${region.holes.isEmpty ? '' : ' (с отверстиями: ${region.holes.length})'}');
    return SketchMeasure(out);
  }
  final es = [for (final id in ids) s.entity(id)].whereType<SkEntity>().toList();
  if (es.isEmpty) return const SketchMeasure([]);

  if (chain || es.length > 2) {
    final curves = es.where((e) => e.isCurve).toList();
    final total = curves.fold<double>(0, (a, e) => a + curveLength(s, e));
    out.add('Длина цепочки: ${mm(total)} (кривых: ${curves.length})');
    return SketchMeasure(out);
  }

  if (es.length == 1) {
    final e = es.first;
    switch (e.type) {
      case SkEntityType.point:
        out.add('Точка: X ${mm(e.p0.x)}, Y ${mm(e.p0.y)}');
      case SkEntityType.line:
        final a = Vec2(e.g[0], e.g[1]), b = Vec2(e.g[2], e.g[3]);
        out.add('Длина отрезка: ${mm(a.distanceTo(b))}');
        var ang = math.atan2(b.y - a.y, b.x - a.x) % math.pi;
        out.add('Угол к оси X: ${_deg(ang)} · ΔX ${mm((b.x - a.x).abs())} · ΔY ${mm((b.y - a.y).abs())}');
        seg = (a, b);
      case SkEntityType.circle:
        final r = e.g[2];
        out.add('Радиус ${mm(r)} · диаметр ${mm(2 * r)}');
        out.add('Длина окружности: ${mm(2 * math.pi * r)} · площадь круга: ${_a(math.pi * r * r)}');
      case SkEntityType.arc:
        final r = e.g[2], sw = _sweep(e);
        final p0 = Vec2(e.g[0] + r * math.cos(e.g[3]), e.g[1] + r * math.sin(e.g[3]));
        final p1 = Vec2(e.g[0] + r * math.cos(e.g[4]), e.g[1] + r * math.sin(e.g[4]));
        out.add('Радиус дуги ${mm(r)} · диаметр ${mm(2 * r)}');
        out.add('Угол дуги: ${_deg(sw)} · длина дуги: ${mm(r * sw)} · хорда: ${mm(p0.distanceTo(p1))}');
      default:
        out.add('Длина кривой: ${mm(curveLength(s, e))}');
    }
    return SketchMeasure(out, segment: seg);
  }

  // две
  var a = es[0], b = es[1];
  if (b.type == SkEntityType.point && a.type != SkEntityType.point) (a, b) = (b, a);
  if (a.type == SkEntityType.line && _round(b)) (a, b) = (b, a);

  if (a.type == SkEntityType.line && b.type == SkEntityType.line) {
    final a0 = Vec2(a.g[0], a.g[1]), a1 = Vec2(a.g[2], a.g[3]);
    final b0 = Vec2(b.g[0], b.g[1]), b1 = Vec2(b.g[2], b.g[3]);
    final da = a1 - a0, db = b1 - b0;
    final la = da.length, lb = db.length;
    if (la > 1e-12 && lb > 1e-12) {
      final cross = (da.x * db.y - da.y * db.x) / (la * lb);
      final dot = (da.x * db.x + da.y * db.y) / (la * lb);
      if (cross.abs() < 1e-7) {
        // параллельны: расстояние между прямыми
        final n = Vec2(-da.y / la, da.x / la);
        final d = ((b0.x - a0.x) * n.x + (b0.y - a0.y) * n.y).abs();
        out.add('Отрезки параллельны: расстояние ${mm(d)}');
        final m = _closestOnSeg((b0 + b1) * 0.5, a0 + da * -1e6, a0 + da * 1e6);
        seg = (m, m + n * (((b0.x - m.x) * n.x + (b0.y - m.y) * n.y)));
      } else {
        final ang = math.acos(dot.abs().clamp(0.0, 1.0));
        out.add('Угол между отрезками: ${_deg(ang)} (смежный ${_deg(math.pi - ang)})');
        final c = _closest(_poly(a), _poly(b));
        final d = c.$1.distanceTo(c.$2);
        out.add(d < 1e-9 ? 'Отрезки пересекаются или соприкасаются' : 'Наименьшее расстояние: ${mm(d)}');
        if (d > 1e-9) seg = c;
      }
    }
    return SketchMeasure(out, segment: seg);
  }

  if (a.type == SkEntityType.point && b.type == SkEntityType.point) {
    final p = a.p0, q = b.p0;
    out.add('Расстояние: ${mm(p.distanceTo(q))}');
    out.add('ΔX ${mm((q.x - p.x).abs())} · ΔY ${mm((q.y - p.y).abs())}');
    return SketchMeasure(out, segment: (p, q));
  }

  if (_round(a) && _round(b)) {
    final c1 = Vec2(a.g[0], a.g[1]), c2 = Vec2(b.g[0], b.g[1]);
    final d = c1.distanceTo(c2);
    out.add('Между центрами: ${mm(d)}');
    final gap = d - a.g[2] - b.g[2];
    if (d > 1e-9) out.add(gap >= 0 ? 'Зазор между окружностями: ${mm(gap)}' : 'Окружности пересекаются');
    return SketchMeasure(out, segment: (c1, c2));
  }

  if (_round(a) && b.type == SkEntityType.line) {
    final c = Vec2(a.g[0], a.g[1]);
    final b0 = Vec2(b.g[0], b.g[1]), b1 = Vec2(b.g[2], b.g[3]);
    final db = b1 - b0;
    final n = Vec2(-db.y, db.x) * (1 / math.max(db.length, 1e-12));
    final d = ((c.x - b0.x) * n.x + (c.y - b0.y) * n.y).abs();
    out.add('От центра до прямой: ${mm(d)}');
    out.add(d >= a.g[2] ? 'Зазор: ${mm(d - a.g[2])}' : 'Прямая пересекает окружность');
    final foot = _closestOnSeg(c, b0 - db * 1e6, b1 + db * 1e6);
    return SketchMeasure(out, segment: (c, foot));
  }

  if (a.type == SkEntityType.point) {
    final p = a.p0;
    if (_round(b)) {
      final c = Vec2(b.g[0], b.g[1]);
      out.add('До центра: ${mm(p.distanceTo(c))} · до окружности: ${mm((p.distanceTo(c) - b.g[2]).abs())}');
      return SketchMeasure(out, segment: (p, c));
    }
    if (b.type == SkEntityType.line) {
      final b0 = Vec2(b.g[0], b.g[1]), b1 = Vec2(b.g[2], b.g[3]);
      final db = b1 - b0;
      final foot = _closestOnSeg(p, b0 - db * 1e6, b1 + db * 1e6);
      out.add('Расстояние до прямой: ${mm(p.distanceTo(foot))}');
      final segFoot = _closestOnSeg(p, b0, b1);
      if ((segFoot - foot).length > 1e-9) out.add('До отрезка: ${mm(p.distanceTo(segFoot))}');
      return SketchMeasure(out, segment: (p, foot));
    }
  }

  final c = _closest(_poly(a), _poly(b));
  out.add('Наименьшее расстояние: ${mm(c.$1.distanceTo(c.$2))}');
  return SketchMeasure(out, segment: c);
}
