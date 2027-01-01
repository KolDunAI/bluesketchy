/// Разрез: вид модели изнутри. Режется только то, что показано на экране,
/// — копия сеток сцены; сама модель, экспорт и история не меняются.
///
/// Разрез идёт по «шторке»: ломаной на плоскости, протянутой поперёк неё в
/// обе стороны. Разрез плоскостью — шторка из одной прямой.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import '../core/core_api.dart';
import 'op_handles.dart' show OpHandle;

typedef _P2 = (double, double);

/// Где режем: ломаная [path] (u, v) в системе [origin], [u], [v]. Снимается
/// материал справа от пути, у замкнутого — внутри; с [flip] — наоборот.
/// Концы незамкнутого пути продолжаются по прямой.
class SectionCut {
  SectionCut({
    required this.origin,
    required this.u,
    required this.v,
    required List<(double, double)> path,
    this.closed = false,
    this.offset = 0,
    this.flip = false,
  }) : path = _clean(path, closed);

  /// Плоскость через [point]; снимается материал со стороны [normal].
  factory SectionCut.plane(
    List<double> point,
    List<double> normal, {
    double offset = 0,
    bool flip = false,
  }) {
    final v = OpHandle.unit(normal);
    return SectionCut(
      origin: point,
      u: OpHandle.perp(v),
      v: v,
      path: const [(1, 0), (-1, 0)],
      offset: offset,
      flip: flip,
    );
  }

  final List<double> origin, u, v;
  final List<(double, double)> path;
  final bool closed;

  /// Сдвиг в сторону снимаемого (без учёта [flip]) материала, мм.
  final double offset;
  final bool flip;

  bool get valid => path.length >= (closed ? 3 : 2);

  List<double> get w => OpHandle.cross(u, v);

  /// Без повторов точек; замкнутый — по часовой: внутри — справа.
  static List<_P2> _clean(List<_P2> p, bool closed) {
    final out = <_P2>[];
    for (final q in p) {
      if (out.isEmpty || _dist(out.last, q) > 1e-6) out.add(q);
    }
    if (closed && out.length > 1 && _dist(out.first, out.last) <= 1e-6) {
      out.removeLast();
    }
    if (!closed) return out;
    var area = 0.0;
    for (var i = 0; i < out.length; i++) {
      final a = out[i], b = out[(i + 1) % out.length];
      area += a.$1 * b.$2 - b.$1 * a.$2;
    }
    return area > 0 ? out.reversed.toList() : out;
  }

  /// Середина пути без сдвига и направление сдвига — для стрелки.
  (_P2, _P2) get middle {
    final n = closed ? path.length : path.length - 1;
    var total = 0.0;
    for (var i = 0; i < n; i++) {
      total += _dist(path[i], path[(i + 1) % path.length]);
    }
    var left = total / 2;
    for (var i = 0; i < n; i++) {
      final a = path[i], b = path[(i + 1) % path.length];
      final l = _dist(a, b);
      if (left <= l || i == n - 1) {
        final k = left / l;
        final d = ((b.$1 - a.$1) / l, (b.$2 - a.$2) / l);
        return (
          (a.$1 + (b.$1 - a.$1) * k, a.$2 + (b.$2 - a.$2) * k),
          (d.$2, -d.$1),
        );
      }
      left -= l;
    }
    return (path.first, (0, 1));
  }

  List<double> world(double x, double y, [double z = 0]) {
    final n = w;
    return [
      for (var i = 0; i < 3; i++) origin[i] + u[i] * x + v[i] * y + n[i] * z,
    ];
  }

  @override
  bool operator ==(Object other) =>
      other is SectionCut &&
      other.closed == closed &&
      other.offset == offset &&
      other.flip == flip &&
      _same(other.origin, origin) &&
      _same(other.u, u) &&
      _same(other.v, v) &&
      _same(other.path, path);

  static bool _same(List<Object> a, List<Object> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(offset, flip, closed, Object.hashAll(path));
}

double _dist(_P2 a, _P2 b) {
  final x = a.$1 - b.$1, y = a.$2 - b.$2;
  return math.sqrt(x * x + y * y);
}

/// Параллельная линия: [d] вправо по ходу. Участки, которым на новом месте
/// не осталось длины (дуга сдвинута за свой центр), выпадают.
List<(double, double)> offsetPath(
  List<(double, double)> path,
  bool closed,
  double d,
) {
  if (d == 0) return path;
  // прямые участков: точка и направление
  var seg = <(_P2, _P2)>[];
  final n = closed ? path.length : path.length - 1;
  for (var i = 0; i < n; i++) {
    final a = path[i], b = path[(i + 1) % path.length];
    final l = _dist(a, b);
    final t = ((b.$1 - a.$1) / l, (b.$2 - a.$2) / l);
    seg.add(((a.$1 + t.$2 * d, a.$2 - t.$1 * d), t));
  }
  final first = path.first, last = path.last;
  while (true) {
    if (seg.isEmpty || (closed && seg.length < 3)) return const [];
    final m = seg.length;
    final pts = <_P2>[];
    final joints = <int, _P2>{}; // стык участков i и i + 1
    for (var i = 0; i < (closed ? m : m - 1); i++) {
      final (p, t) = seg[i];
      final (q, s) = seg[(i + 1) % m];
      final det = t.$1 * s.$2 - t.$2 * s.$1;
      if (det.abs() < 1e-9) {
        joints[i] = q;
      } else {
        final k = ((q.$1 - p.$1) * s.$2 - (q.$2 - p.$2) * s.$1) / det;
        joints[i] = (p.$1 + t.$1 * k, p.$2 + t.$2 * k);
      }
    }
    _P2 foot(_P2 of, (_P2, _P2) s) {
      final (p, t) = s;
      final k = (of.$1 - p.$1) * t.$1 + (of.$2 - p.$2) * t.$2;
      return (p.$1 + t.$1 * k, p.$2 + t.$2 * k);
    }

    for (var i = 0; i < m; i++) {
      pts.add(
        i > 0 || closed ? joints[(i - 1 + m) % m]! : foot(first, seg.first),
      );
    }
    final end = closed ? pts.first : foot(last, seg.last);
    // самый вывернутый участок — долой, и заново
    var worst = -1;
    var wl = -1e-9;
    for (var i = 0; i < m; i++) {
      final a = pts[i], b = i + 1 < m ? pts[i + 1] : end;
      final t = seg[i].$2;
      final l = (b.$1 - a.$1) * t.$1 + (b.$2 - a.$2) * t.$2;
      if (l < wl) {
        wl = l;
        worst = i;
      }
    }
    if (worst < 0 || m == 1) {
      if (!closed) pts.add(end);
      return pts;
    }
    seg = [...seg]..removeAt(worst);
  }
}

// ---------------------------------------------------------------------------
// Трапеции: область между отрезками, чёт-нечет поперёк x
// ---------------------------------------------------------------------------

class _Seg {
  _Seg(double ax, double ay, double bx, double by, [this.panel = -1])
    : x0 = ax <= bx ? ax : bx,
      y0 = ax <= bx ? ay : by,
      x1 = ax <= bx ? bx : ax,
      y1 = ax <= bx ? by : ay;
  final double x0, y0, x1, y1;

  /// Участок пути, чей это край; −1 — дальняя граница.
  final int panel;
  double at(double x) =>
      x1 == x0 ? y0 : y0 + (y1 - y0) * ((x - x0) / (x1 - x0));
}

class _Trap {
  _Trap(this.lo, this.hi, this.xa, this.xb);
  final _Seg lo, hi;
  final double xa;
  double xb;
}

/// Мелкие щели между отрезками (округление сетки) не мешают: слой, где край
/// не сошёлся, тоньше [tol] и пропускается.
List<_Trap> _trapezoids(List<_Seg> segs, double tol) {
  if (segs.isEmpty) return const [];
  final xs = Float64List(segs.length * 2);
  for (var i = 0; i < segs.length; i++) {
    xs[i * 2] = segs[i].x0;
    xs[i * 2 + 1] = segs[i].x1;
  }
  xs.sort();
  final cuts = <double>[xs.first];
  for (final x in xs) {
    if (x - cuts.last > tol) cuts.add(x);
  }
  final order = [
    for (final s in segs)
      if (s.x1 - s.x0 > tol) s,
  ]..sort((a, b) => a.x0.compareTo(b.x0));
  final active = <_Seg>[];
  final ys = <_Seg, double>{};
  final out = <_Trap>[];
  var open = <(_Seg, _Seg), _Trap>{};
  var next = 0;
  for (var i = 0; i + 1 < cuts.length; i++) {
    final xa = cuts[i], xb = cuts[i + 1], xm = (xa + xb) / 2;
    while (next < order.length && order[next].x0 < xm) {
      active.add(order[next++]);
    }
    active.removeWhere((s) => s.x1 <= xm);
    ys.clear();
    for (final s in active) {
      ys[s] = s.at(xm);
    }
    active.sort((a, b) => ys[a]!.compareTo(ys[b]!));
    final now = <(_Seg, _Seg), _Trap>{};
    for (var k = 0; k + 1 < active.length; k += 2) {
      final key = (active[k], active[k + 1]);
      final t = open[key];
      if (t != null) {
        t.xb = xb;
        now[key] = t;
      } else {
        out.add(now[key] = _Trap(key.$1, key.$2, xa, xb));
      }
    }
    open = now;
  }
  return out;
}

// ---------------------------------------------------------------------------
// Шторка: что остаётся и где срез
// ---------------------------------------------------------------------------

/// Участок пути на срезе: от [a] длиной [len] по [dir].
class _Panel {
  _Panel(this.a, this.dir, this.len, this.s0);
  final _P2 a, dir;
  final double len;

  /// Длина пути до начала участка — штриховка идёт без разрывов.
  final double s0;

  /// Нормали в концах: на гладком пути — общие с соседом.
  late List<double> n0, n1, n;

  /// За концом участка — угол пути.
  bool corner = false;
  bool smoothNext = false;
}

/// Остаток модели на плане — выпуклые ячейки в повёрнутых осях.
class _Cell {
  _Cell(_Trap t, double eps) : xa = t.xa, xb = t.xb, lo = t.lo, hi = t.hi {
    // наружу через край ячейки: вниз через lo, вверх через hi
    (double, double, double) line(_Seg s, double sign) {
      final dx = s.x1 - s.x0, dy = s.y1 - s.y0;
      final l = math.sqrt(dx * dx + dy * dy);
      final nx = -dy / l * sign, ny = dx / l * sign;
      return (nx, ny, -(nx * s.x0 + ny * s.y0) - (s.panel < 0 ? 0 : eps));
    }

    final l = line(lo, 1), h = line(hi, -1);
    lx = l.$1;
    ly = l.$2;
    lc = l.$3;
    hx = h.$1;
    hy = h.$2;
    hc = h.$3;
  }
  final double xa, xb;
  final _Seg lo, hi;

  /// Расстояние внутрь от нижнего и верхнего края.
  late final double lx, ly, lc, hx, hy, hc;
}

class _Curtain {
  _Curtain(this.cut, List<double> lo, List<double> hi) {
    final c = [for (var i = 0; i < 3; i++) (lo[i] + hi[i]) / 2];
    final diag = math.sqrt(
      math.pow(hi[0] - lo[0], 2) +
          math.pow(hi[1] - lo[1], 2) +
          math.pow(hi[2] - lo[2], 2),
    );
    // грань ровно на плоскости разреза снимается: её место займёт срез
    eps = math.max(1e-5, diag * 1e-6);
    w = cut.w;
    final rel = OpHandle.sub(c, cut.origin);
    final center = (OpHandle.dot(rel, cut.u), OpHandle.dot(rel, cut.v));

    var pts = offsetPath(cut.path, cut.closed, cut.offset);
    if (cut.flip) pts = pts.reversed.toList();
    var reach = diag + _dist(center, (0, 0)) + 1;
    for (final p in pts) {
      reach = math.max(reach, _dist(p, (0, 0)) + 1);
    }
    final r = reach * 20; // радиус дальней границы
    _P2 far(_P2 p, _P2 d) {
      final b = p.$1 * d.$1 + p.$2 * d.$2;
      final q = p.$1 * p.$1 + p.$2 * p.$2 - r * r;
      final k = -b + math.sqrt(b * b - q);
      return (p.$1 + d.$1 * k, p.$2 + d.$2 * k);
    }

    final closed = cut.closed;
    if (!closed && pts.length >= 2) {
      _P2 dir(_P2 a, _P2 b) {
        final l = _dist(a, b);
        return ((b.$1 - a.$1) / l, (b.$2 - a.$2) / l);
      }

      pts = [...pts];
      final n = pts.length;
      final s = far(pts[0], dir(pts[1], pts[0]));
      final e = far(pts[n - 1], dir(pts[n - 2], pts[n - 1]));
      pts[0] = s;
      pts[n - 1] = e;
    }
    // пустая область: замкнутый путь сдвинут до точки
    final gone = pts.length < 2;
    final count = gone ? 0 : (closed ? pts.length : pts.length - 1);
    var s0 = 0.0;
    for (var i = 0; i < count; i++) {
      final a = pts[i], b = pts[(i + 1) % pts.length];
      final l = _dist(a, b);
      panels.add(
        _Panel(a, l == 0 ? (1, 0) : ((b.$1 - a.$1) / l, (b.$2 - a.$2) / l), l, s0),
      );
      s0 += l;
    }
    List<double> normal(_P2 d) => [
      // наружу — туда, где сняли: вправо по ходу
      for (var i = 0; i < 3; i++) cut.u[i] * d.$2 - cut.v[i] * d.$1,
    ];
    for (final p in panels) {
      p.n = p.n0 = p.n1 = normal(p.dir);
    }
    for (var i = 0; i < count; i++) {
      if (!closed && i == count - 1) break;
      final p = panels[i], q = panels[(i + 1) % count];
      if (OpHandle.dot(p.n, q.n) > 0.94) {
        p.n1 = q.n0 = OpHandle.unit(OpHandle.add(p.n, q.n));
        p.smoothNext = true;
      } else {
        p.corner = true;
      }
    }

    // ячейки не должны идти вдоль пути: поворачиваем план туда, где
    // участки круче всего от вертикали
    var best = -1.0;
    for (var k = 0; k < 36; k++) {
      final a = 0.0371 + k * math.pi / 36;
      final cs = math.cos(a), sn = math.sin(a);
      var m = 1.0;
      for (final p in panels) {
        m = math.min(m, (p.dir.$1 * cs + p.dir.$2 * sn).abs());
      }
      if (m > best) {
        best = m;
        _cs = cs;
        _sn = sn;
      }
    }
    final segs = <_Seg>[];
    void add(_P2 a, _P2 b, int panel) {
      final p = turn(a.$1, a.$2), q = turn(b.$1, b.$2);
      segs.add(_Seg(p.$1, p.$2, q.$1, q.$2, panel));
    }

    for (var i = 0; i < count; i++) {
      add(pts[i], pts[(i + 1) % pts.length], i);
    }
    // дальняя граница: остаётся то, что слева по ходу
    const steps = 24;
    if (!gone && !closed) {
      final a0 = math.atan2(pts.last.$2, pts.last.$1);
      var a1 = math.atan2(pts.first.$2, pts.first.$1);
      while (a1 <= a0) {
        a1 += 2 * math.pi;
      }
      var prev = pts.last;
      for (var k = 1; k <= steps; k++) {
        final a = a0 + (a1 - a0) * k / steps;
        final p = k == steps ? pts.first : (r * math.cos(a), r * math.sin(a));
        add(prev, p, -1);
        prev = p;
      }
    } else if (closed ? !cut.flip : false) {
      for (var k = 0; k < steps; k++) {
        final a = 2 * math.pi * k / steps, b = 2 * math.pi * (k + 1) / steps;
        add(
          (r * math.cos(a), r * math.sin(a)),
          (r * math.cos(b), r * math.sin(b)),
          -1,
        );
      }
    }
    cells = [
      for (final t in _trapezoids(_split(segs), r * 1e-13)) _Cell(t, eps),
    ];
  }

  /// Самопересечения пути: в точках пересечения отрезки делятся.
  static List<_Seg> _split(List<_Seg> segs) {
    if (segs.length > 1200) return segs;
    final at = List.generate(segs.length, (_) => <double>[]);
    for (var i = 0; i < segs.length; i++) {
      final a = segs[i];
      for (var j = i + 1; j < segs.length; j++) {
        final b = segs[j];
        final l = math.max(a.x0, b.x0), h = math.min(a.x1, b.x1);
        if (l >= h) continue;
        final d0 = a.at(l) - b.at(l), d1 = a.at(h) - b.at(h);
        final t = 1e-9 * (1 + a.y0.abs() + b.y0.abs());
        if (!(d0 > t && d1 < -t || d0 < -t && d1 > t)) continue;
        final x = l + (h - l) * d0 / (d0 - d1);
        at[i].add(x);
        at[j].add(x);
      }
    }
    return [
      for (var i = 0; i < segs.length; i++)
        if (at[i].isEmpty)
          segs[i]
        else
          ...() {
            final s = segs[i];
            final xs = [s.x0, ...at[i]..sort(), s.x1];
            return [
              for (var k = 0; k + 1 < xs.length; k++)
                _Seg(xs[k], s.at(xs[k]), xs[k + 1], s.at(xs[k + 1]), s.panel),
            ];
          }(),
    ];
  }

  final SectionCut cut;
  final panels = <_Panel>[];
  late final List<_Cell> cells;
  late final List<double> w;
  late final double eps;
  double _cs = 1, _sn = 0;

  _P2 turn(double x, double y) => (x * _cs + y * _sn, -x * _sn + y * _cs);
}

// ---------------------------------------------------------------------------
// Тело
// ---------------------------------------------------------------------------

/// Срез тела на одном участке пути — для штриховки: (длина вдоль пути,
/// высота) → точка мира.
class CapPanel {
  CapPanel._(this._p, this._o, this._d, this._w, this._traps);
  final _Panel _p;
  final List<double> _o, _d, _w;
  final List<_Trap> _traps;

  List<double> _at(double s, double h) => [
    for (var i = 0; i < 3; i++) _o[i] + _d[i] * s + _w[i] * h,
  ];
}

class _Clipped {
  _Clipped(this.mesh, this.caps);
  final BodyMesh mesh;
  final List<CapPanel> caps;
}

/// Цвет среза: свой цвет тела с тёплым оттенком, чтобы срез не путали с
/// гранью.
int capColor(int rgba) {
  int mix(int shift, int to) =>
      (((rgba >> shift) & 0xFF) * 0.4 + to * 0.6).round();
  return mix(24, 0xE0) << 24 | mix(16, 0x7A) << 16 | mix(8, 0x4B) << 8 | 0xFF;
}

/// Многоугольник в работе: вершины по 8 чисел (X, Y плана; x y z; нормаль) и
/// метка стороны за каждой вершиной (участок пути или −1).
class _Poly {
  final v = Float64List(8 * 24);
  final tag = Int32List(24);
  int n = 0;

  /// Оставить, где a·X + b·Y + c > 0 (или ≥ 0 при [closed]); новая сторона
  /// получает метку [side].
  void clip(double a, double b, double c, bool closed, int side, _Poly out) {
    out.n = 0;
    for (var i = 0; i < n; i++) {
      final j = (i + 1) % n;
      final di = a * v[i * 8] + b * v[i * 8 + 1] + c;
      final dj = a * v[j * 8] + b * v[j * 8 + 1] + c;
      final inI = closed ? di >= 0 : di > 0, inJ = closed ? dj >= 0 : dj > 0;
      if (inI) out._copy(this, i, tag[i]);
      if (inI == inJ) continue;
      // всегда от внутренней точки к внешней: соседний треугольник получит
      // ту же точку до последнего знака
      inI
          ? out._mix(this, i, j, di / (di - dj), side)
          : out._mix(this, j, i, dj / (dj - di), tag[i]);
    }
  }

  void _copy(_Poly p, int i, int t) {
    for (var k = 0; k < 8; k++) {
      v[n * 8 + k] = p.v[i * 8 + k];
    }
    tag[n++] = t;
  }

  void _mix(_Poly p, int i, int j, double k, int t) {
    for (var q = 0; q < 8; q++) {
      v[n * 8 + q] = p.v[i * 8 + q] + (p.v[j * 8 + q] - p.v[i * 8 + q]) * k;
    }
    tag[n++] = t;
  }
}

_Clipped _clipBody(BodyMesh b, _Curtain c) {
  const empty = <CapPanel>[];
  final nv = b.positions.length ~/ 3;
  final ps = b.positions, ns = b.normals;
  final cut = c.cut, cells = c.cells;
  final xy = Float64List(nv * 2);
  final ou = cut.origin, u = cut.u, v = cut.v;
  void plan(double x, double y, double z, Float64List out, int o) {
    x -= ou[0];
    y -= ou[1];
    z -= ou[2];
    final a = x * u[0] + y * u[1] + z * u[2];
    final e = x * v[0] + y * v[1] + z * v[2];
    out[o] = a * c._cs + e * c._sn;
    out[o + 1] = -a * c._sn + e * c._cs;
  }

  var minX = double.infinity, maxX = -double.infinity;
  for (var i = 0; i < nv; i++) {
    plan(ps[i * 3], ps[i * 3 + 1], ps[i * 3 + 2], xy, i * 2);
    final x = xy[i * 2];
    if (x < minX) minX = x;
    if (x > maxX) maxX = x;
  }

  // ячейки по полосам X
  final near = [
    for (final q in cells)
      if (q.xa <= maxX && q.xb > minX) q,
  ];
  final bands = near.length < 4 ? 1 : math.min(256, near.length);
  final step = math.max((maxX - minX) / bands, 1e-12);
  final band = List.generate(bands, (_) => <_Cell>[]);
  int bandOf(double x) => ((x - minX) / step).floor().clamp(0, bands - 1);
  for (final q in near) {
    for (var k = bandOf(q.xa); k <= bandOf(q.xb); k++) {
      band[k].add(q);
    }
  }

  bool inside(_Cell q, double x, double y) =>
      x >= q.xa &&
      x < q.xb &&
      q.lx * x + q.ly * y + q.lc > 0 &&
      q.hx * x + q.hy * y + q.hc > 0;

  // целиком в одной ячейке — то же тело: его сетка уже в видеопамяти
  for (final q in near) {
    if (q.xa > minX || q.xb <= maxX) continue;
    var all = true;
    for (var i = 0; i < nv && all; i++) {
      all = inside(q, xy[i * 2], xy[i * 2 + 1]);
    }
    if (all) return _Clipped(b, empty);
  }

  final pos = <double>[], nrm = <double>[];
  final idx = <int>[], face = <int>[], color = <int>[];
  final remap = Int32List(nv)..fillRange(0, nv, -1);
  final hasN = ns.length == ps.length;
  int keep(int i) {
    if (remap[i] >= 0) return remap[i];
    for (var k = 0; k < 3; k++) {
      pos.add(ps[i * 3 + k]);
      nrm.add(hasN ? ns[i * 3 + k] : (k == 2 ? 1 : 0));
    }
    return remap[i] = pos.length ~/ 3 - 1;
  }

  final paint = b.triColor;
  final bySide = <int, List<_Seg>>{}; // участок → отрезки среза (s, высота)
  final edge = <double>[];
  final segEdge = <int>[];
  var poly = _Poly(), tmp = _Poly();
  void clipTo(_Cell q) {
    poly.clip(1, 0, -q.xa, true, -1, tmp);
    tmp.clip(-1, 0, q.xb, false, -1, poly);
    poly.clip(q.lx, q.ly, q.lc, false, q.lo.panel, tmp);
    tmp.clip(q.hx, q.hy, q.hc, false, q.hi.panel, poly);
  }

  final ow = OpHandle.dot(ou, c.w);
  for (var t = 0; t < b.nTriangles; t++) {
    final i0 = b.indices[t * 3], i1 = b.indices[t * 3 + 1];
    final i2 = b.indices[t * 3 + 2];
    final ax = xy[i0 * 2], ay = xy[i0 * 2 + 1];
    final bx = xy[i1 * 2], by = xy[i1 * 2 + 1];
    final cx = xy[i2 * 2], cy = xy[i2 * 2 + 1];
    final lo = math.min(ax, math.min(bx, cx));
    final hi = math.max(ax, math.max(bx, cx));
    final f = t < b.triFace.length ? b.triFace[t] : -1;
    final col = paint != null && t < paint.length ? paint[t] : 0;
    final b0 = bandOf(lo), b1 = bandOf(hi);
    for (var k = b0; k <= b1; k++) {
      var whole = false;
      for (final q in band[k]) {
        // ячейка из нескольких полос — один раз
        if (k > b0 && bandOf(q.xa) < k) continue;
        if (hi < q.xa || lo >= q.xb) continue;
        final l0 = q.lx * ax + q.ly * ay + q.lc;
        final l1 = q.lx * bx + q.ly * by + q.lc;
        final l2 = q.lx * cx + q.ly * cy + q.lc;
        if (l0 <= 0 && l1 <= 0 && l2 <= 0) continue;
        final h0 = q.hx * ax + q.hy * ay + q.hc;
        final h1 = q.hx * bx + q.hy * by + q.hc;
        final h2 = q.hx * cx + q.hy * cy + q.hc;
        if (h0 <= 0 && h1 <= 0 && h2 <= 0) continue;
        if (lo >= q.xa &&
            hi < q.xb &&
            l0 > 0 &&
            l1 > 0 &&
            l2 > 0 &&
            h0 > 0 &&
            h1 > 0 &&
            h2 > 0) {
          idx
            ..add(keep(i0))
            ..add(keep(i1))
            ..add(keep(i2));
          face.add(f);
          color.add(col);
          whole = true;
          break;
        }
        poly.n = 3;
        for (final (j, i) in [i0, i1, i2].indexed) {
          poly.v[j * 8] = xy[i * 2];
          poly.v[j * 8 + 1] = xy[i * 2 + 1];
          for (var m = 0; m < 3; m++) {
            poly.v[j * 8 + 2 + m] = ps[i * 3 + m];
            poly.v[j * 8 + 5 + m] = hasN ? ns[i * 3 + m] : (m == 2 ? 1 : 0);
          }
          poly.tag[j] = -1;
        }
        clipTo(q);
        if (poly.n < 3) continue;
        final base = pos.length ~/ 3;
        for (var j = 0; j < poly.n; j++) {
          final o = j * 8;
          for (var m = 2; m < 5; m++) {
            pos.add(poly.v[o + m]);
          }
          final x = poly.v[o + 5], y = poly.v[o + 6], z = poly.v[o + 7];
          final l = math.sqrt(x * x + y * y + z * z);
          final r = l > 1e-12 ? 1 / l : 1.0;
          nrm
            ..add(x * r)
            ..add(y * r)
            ..add(z * r);
          final side = poly.tag[j];
          if (side < 0) continue;
          final e = ((j + 1) % poly.n) * 8;
          final a = [for (var m = 2; m < 5; m++) poly.v[o + m]];
          final d = [for (var m = 2; m < 5; m++) poly.v[e + m]];
          if (a[0] == d[0] && a[1] == d[1] && a[2] == d[2]) continue;
          edge
            ..addAll(a)
            ..addAll(d);
          segEdge.add(-1);
          final p = c.panels[side];
          (double, double) sw(List<double> q) {
            final r = OpHandle.sub(q, ou);
            return (
              (OpHandle.dot(r, u) - p.a.$1) * p.dir.$1 +
                  (OpHandle.dot(r, v) - p.a.$2) * p.dir.$2,
              OpHandle.dot(q, c.w) - ow,
            );
          }

          final s0 = sw(a), s1 = sw(d);
          (bySide[side] ??= []).add(_Seg(s0.$1, s0.$2, s1.$1, s1.$2));
        }
        for (var j = 1; j + 1 < poly.n; j++) {
          idx
            ..add(base)
            ..add(base + j)
            ..add(base + j + 1);
          face.add(f);
          color.add(col);
        }
      }
      if (whole) break;
    }
  }
  final cutEdge = [...edge];
  final cutSeg = [...segEdge];
  edge.clear();
  segEdge.clear();

  // рёбра тела
  final ep = b.edgePositions;
  final exy = Float64List(4);
  for (var s = 0; s * 6 + 5 < ep.length; s++) {
    final o = s * 6;
    plan(ep[o], ep[o + 1], ep[o + 2], exy, 0);
    plan(ep[o + 3], ep[o + 4], ep[o + 5], exy, 2);
    final lo = math.min(exy[0], exy[2]), hi = math.max(exy[0], exy[2]);
    final id = s < b.segEdge.length ? b.segEdge[s] : -1;
    final b0 = bandOf(lo), b1 = bandOf(hi);
    for (var k = b0; k <= b1; k++) {
      for (final q in band[k]) {
        if (k > b0 && bandOf(q.xa) < k) continue;
        // отрезок — многоугольник из двух вершин: вернётся либо пара
        // концов, либо ничего
        final seg = _clipSegment(q, exy, ep, o);
        if (seg == null) continue;
        edge.addAll(seg);
        segEdge.add(id);
      }
    }
  }
  edge.addAll(cutEdge);
  segEdge.addAll(cutSeg);

  // срез
  final caps = <CapPanel>[];
  final capCol = capColor(b.colorRgba);
  final grow = c.eps;
  for (final MapEntry(key: side, value: segs) in bySide.entries) {
    final p = c.panels[side];
    final traps = _trapezoids(segs, c.eps * 0.1);
    if (traps.isEmpty) continue;
    // плоскость среза — с тем же отступом, что у разрезанных треугольников
    final o = [
      for (var i = 0; i < 3; i++)
        ou[i] + u[i] * p.a.$1 + v[i] * p.a.$2 - p.n[i] * c.eps,
    ];
    final d = [
      for (var i = 0; i < 3; i++) u[i] * p.dir.$1 + v[i] * p.dir.$2,
    ];
    final cap = CapPanel._(p, o, d, c.w, traps);
    caps.add(cap);
    // обход по нормали: d × w
    final cw = OpHandle.dot(OpHandle.cross(d, c.w), p.n) < 0;
    for (final t in traps) {
      // стык трапеций — с нахлёстом: без щелей от округления
      final xa = t.xa - grow, xb = t.xb + grow;
      final base = pos.length ~/ 3;
      for (final (s, h) in [
        (xa, t.lo.at(xa)),
        (xb, t.lo.at(xb)),
        (xb, t.hi.at(xb)),
        (xa, t.hi.at(xa)),
      ]) {
        pos.addAll(cap._at(s, h));
        final k = (s / p.len).clamp(0.0, 1.0);
        nrm.addAll(
          OpHandle.unit([
            for (var i = 0; i < 3; i++) p.n0[i] + (p.n1[i] - p.n0[i]) * k,
          ]),
        );
      }
      idx.addAll(
        cw
            ? [base, base + 2, base + 1, base, base + 3, base + 2]
            : [base, base + 1, base + 2, base, base + 2, base + 3],
      );
      face.addAll(const [-1, -1]);
      color.addAll([capCol, capCol]);
    }
    if (p.corner) {
      // излом пути — ребро среза
      final tol = c.eps * 50;
      final ends = [
        for (final t in traps)
          if (t.xb >= p.len - tol) (t.lo.at(t.xb), t.hi.at(t.xb)),
      ]..sort((a, b) => a.$1.compareTo(b.$1));
      for (final (a, z) in ends) {
        if (z - a < tol) continue;
        edge
          ..addAll(cap._at(p.len, a))
          ..addAll(cap._at(p.len, z));
        segEdge.add(-1);
      }
    }
  }

  return _Clipped(
    BodyMesh(
      bodyId: b.bodyId,
      flags: b.flags,
      colorRgba: b.colorRgba,
      positions: Float32List.fromList(pos),
      normals: Float32List.fromList(nrm),
      indices: Uint32List.fromList(idx),
      triFace: Int32List.fromList(face),
      edgePositions: Float32List.fromList(edge),
      segEdge: Int32List.fromList(segEdge),
      nFaces: b.nFaces,
      nEdges: b.nEdges,
      bboxMin: b.bboxMin,
      bboxMax: b.bboxMax,
      triColor: Uint32List.fromList(color),
    ),
    caps,
  );
}

/// Часть отрезка ребра в ячейке или null. Точки считаются так же, как у
/// треугольников: от внутренней к внешней.
List<double>? _clipSegment(_Cell q, Float64List xy, Float32List e, int o) {
  final a = [xy[0], xy[1], e[o], e[o + 1], e[o + 2]].cast<double>();
  final b = [xy[2], xy[3], e[o + 3], e[o + 4], e[o + 5]].cast<double>();
  for (final (x, y, c, closed) in [
    (1.0, 0.0, -q.xa, true),
    (-1.0, 0.0, q.xb, false),
    (q.lx, q.ly, q.lc, false),
    (q.hx, q.hy, q.hc, false),
  ]) {
    final da = x * a[0] + y * a[1] + c, db = x * b[0] + y * b[1] + c;
    final inA = closed ? da >= 0 : da > 0, inB = closed ? db >= 0 : db > 0;
    if (!inA && !inB) return null;
    if (inA == inB) continue;
    final (from, to, k) = inA
        ? (a, b, da / (da - db))
        : (b, a, db / (db - da));
    for (var i = 0; i < 5; i++) {
      to[i] = from[i] + (to[i] - from[i]) * k;
    }
  }
  if (a[2] == b[2] && a[3] == b[3] && a[4] == b[4]) return null;
  return [a[2], a[3], a[4], b[2], b[3], b[4]];
}

// ---------------------------------------------------------------------------
// Сцена
// ---------------------------------------------------------------------------

/// Сцена, разрезанная [cut]: номера тел, граней и рёбер — как в исходной.
class SectionScene implements Scene {
  SectionScene(this.source, this.cut) {
    var lo = [double.infinity, double.infinity, double.infinity];
    var hi = [-double.infinity, -double.infinity, -double.infinity];
    for (final b in source.bodies) {
      for (var k = 0; k < 3; k++) {
        lo[k] = math.min(lo[k], b.bboxMin[k]);
        hi[k] = math.max(hi[k], b.bboxMax[k]);
      }
    }
    if (!cut.valid || lo.any((x) => !x.isFinite) || hi.any((x) => !x.isFinite)) {
      bodies = source.bodies;
      _caps = const [];
      return;
    }
    final c = _Curtain(cut, lo, hi);
    final done = [for (final b in source.bodies) _clipBody(b, c)];
    bodies = [for (final d in done) d.mesh];
    _caps = [for (final d in done) d.caps];
    _size = OpHandle.sub(hi, lo).fold(0.0, math.max);
  }

  final Scene source;
  final SectionCut cut;
  @override
  late final List<BodyMesh> bodies;
  late final List<List<CapPanel>> _caps;
  double _size = 1;

  final _hatch = <double, List<Float64List>>{};

  /// Штриховка среза под 45°: по телам, отрезки (6 чисел). [perMm] —
  /// пикселей на мм; у соседних тел наклон разный.
  List<Float64List> hatch(double perMm) {
    // шаг на экране 7–14 px, меняется вдвое, чтобы не плыть при зуме
    var step = math.pow(2, (math.log(7 / perMm) / math.ln2).ceil()).toDouble();
    while (step < _size / 300) {
      step *= 2;
    }
    if (_hatch.length > 4) _hatch.clear();
    return _hatch[step] ??= [
      for (final (i, body) in _caps.indexed) _hatchBody(body, step, i.isEven),
    ];
  }

  static Float64List _hatchBody(List<CapPanel> caps, double step, bool up) {
    final out = <double>[];
    final sg = up ? 1.0 : -1.0;
    step *= math.sqrt2;
    for (final c in caps) {
      // очень дробный срез: штрихи слились бы с контуром
      if (c._traps.length > 6000) continue;
      final runs = <int, List<(double, double)>>{};
      for (final t in c._traps) {
        // высота штриха k: h = sg·(s + s0) + k·step
        double f(_Seg e, double s) => e.at(s) - sg * (s + c._p.s0);
        final q = [f(t.lo, t.xa), f(t.lo, t.xb), f(t.hi, t.xa), f(t.hi, t.xb)];
        final k0 = (q.reduce(math.min) / step).ceil();
        final k1 = (q.reduce(math.max) / step).floor();
        for (var k = k0; k <= k1; k++) {
          var a = t.xa, b = t.xb;
          // lo ≤ k·step ≤ hi — обе функции линейны по s
          for (final (y0, y1) in [
            (k * step - q[0], k * step - q[1]),
            (q[2] - k * step, q[3] - k * step),
          ]) {
            if (y0 < 0 && y1 < 0) {
              b = a;
              break;
            }
            if (y0 >= 0 && y1 >= 0) continue;
            final x = t.xa + (t.xb - t.xa) * y0 / (y0 - y1);
            y0 < 0 ? a = math.max(a, x) : b = math.min(b, x);
          }
          if (b > a) (runs[k] ??= []).add((a, b));
        }
      }
      for (final MapEntry(key: k, value: r) in runs.entries) {
        r.sort((a, b) => a.$1.compareTo(b.$1));
        var (a, b) = r.first;
        void flush() {
          double h(double s) => sg * (s + c._p.s0) + k * step;
          out
            ..addAll(c._at(a, h(a)))
            ..addAll(c._at(b, h(b)));
        }

        for (final (x, y) in r.skip(1)) {
          if (x - b < step * 1e-3) {
            b = math.max(b, y);
          } else {
            flush();
            (a, b) = (x, y);
          }
        }
        flush();
      }
    }
    return Float64List.fromList(out);
  }

  @override
  int get version => source.version;
  @override
  List<Datum> get datums => source.datums;
  @override
  List<SketchWire> get sketches => source.sketches;
  @override
  List<SceneLight> get lights => source.lights;

  /// Свет ядро считает по целой модели, разреза оно не знает.
  @override
  LightTracer? lightTracer() => null;
  @override
  String bodyRef(int bodyIndex) => source.bodyRef(bodyIndex);
  @override
  String faceRef(int bodyIndex, int faceIndex) =>
      source.faceRef(bodyIndex, faceIndex);
  @override
  String edgeRef(int bodyIndex, int edgeIndex) =>
      source.edgeRef(bodyIndex, edgeIndex);
  @override
  FaceInfo faceInfo(int bodyIndex, int faceIndex) =>
      source.faceInfo(bodyIndex, faceIndex);

  /// Исходную сцену освобождает её владелец.
  @override
  void release() {}
}
