import 'dart:math' as math;

import '../core/core_api.dart';
import '../model/op_handles.dart';
import '../model/section.dart';

/// Чем режем: плоскостью поперёк оси, по плоской грани, по линии чертежа.
enum SectionKind {
  x('X'),
  y('Y'),
  z('Z'),
  face('Грань'),
  path('Путь');

  const SectionKind(this.label);
  final String label;
}

/// Включённый разрез. Живёт, пока открыт проект: это вид, а не операция —
/// в файл и в историю не пишется.
class SectionState {
  const SectionState(
    this.kind,
    this.base, {
    this.offset = 0,
    this.flip = false,
    this.sketchId = 0,
    this.curveId = 0,
  });
  final SectionKind kind;

  /// Положение без сдвига.
  final SectionCut base;

  /// Сдвиг, мм. У плоскостей X, Y, Z — координата на оси.
  final double offset;
  final bool flip;

  /// Линия чертежа, по которой режем: разрез идёт за её правками.
  final int sketchId, curveId;

  SectionState copyWith({SectionCut? base, double? offset, bool? flip}) =>
      SectionState(
        kind,
        base ?? this.base,
        offset: offset ?? this.offset,
        flip: flip ?? this.flip,
        sketchId: sketchId,
        curveId: curveId,
      );

  SectionCut get cut => SectionCut(
    origin: base.origin,
    u: base.u,
    v: base.v,
    path: base.path,
    closed: base.closed,
    offset: offset,
    flip: flip,
  );

  /// Куда растёт сдвиг (в мире).
  List<double> get dir {
    final d = base.middle.$2;
    return [for (var i = 0; i < 3; i++) base.u[i] * d.$1 + base.v[i] * d.$2];
  }

  /// Точка разреза при нулевом сдвиге, на высоте середины модели.
  List<double> anchor(Scene scene) {
    final (lo, hi) = boundsOf(scene);
    final c = [for (var i = 0; i < 3; i++) (lo[i] + hi[i]) / 2];
    if (kind == SectionKind.path) {
      final (m, _) = base.middle;
      final h = OpHandle.dot(OpHandle.sub(c, base.origin), base.w);
      return base.world(m.$1, m.$2, h);
    }
    final d = dir;
    final k = OpHandle.dot(OpHandle.sub(c, base.origin), d);
    return OpHandle.sub(c, OpHandle.scale(d, k));
  }

  /// Сдвиги, при которых разрез ещё задевает модель.
  (double, double) range(Scene scene) {
    final (lo, hi) = boundsOf(scene);
    final a = anchor(scene), d = dir;
    var mn = double.infinity, mx = -double.infinity;
    for (var k = 0; k < 8; k++) {
      final p = [for (var i = 0; i < 3; i++) k >> i & 1 == 0 ? lo[i] : hi[i]];
      final t = OpHandle.dot(OpHandle.sub(p, a), d);
      mn = math.min(mn, t);
      mx = math.max(mx, t);
    }
    return mx - mn < 1e-6 ? (mn - 1, mx + 1) : (mn, mx);
  }

  OpHandle handle(Scene scene) => OpHandle(
    id: 'section',
    kind: HandleKind.linear,
    origin: anchor(scene),
    dir: dir,
    value: offset,
    stem: offset,
    snap: false,
    color: switch (kind) {
      SectionKind.x => HandleColors.x,
      SectionKind.y => HandleColors.y,
      SectionKind.z => HandleColors.z,
      _ => HandleColors.plain,
    },
    label: 'Смещение',
  );

  /// Коробка видимых тел; пустая сцена — кубик вокруг нуля.
  static (List<double>, List<double>) boundsOf(Scene s) {
    final lo = [double.infinity, double.infinity, double.infinity];
    final hi = [-double.infinity, -double.infinity, -double.infinity];
    for (final b in s.bodies) {
      for (var i = 0; i < 3; i++) {
        lo[i] = math.min(lo[i], b.bboxMin[i]);
        hi[i] = math.max(hi[i], b.bboxMax[i]);
      }
    }
    if (!lo.every((x) => x.isFinite) || !hi.every((x) => x.isFinite)) {
      return ([-10, -10, -10], [10, 10, 10]);
    }
    return (lo, hi);
  }
}

/// Путь через кривую [curveId]: кривые чертежа, соединённые концами, до
/// развилки или свободного конца. Точки — в осях плоскости чертежа.
(List<(double, double)>, bool)? sectionPath(
  Iterable<({int id, List<List<double>> pts})> curves,
  int curveId,
  SketchPlane plane,
) {
  final o = plane.origin, x = plane.xDir, y = plane.yDir;
  (double, double) flat(List<double> p) {
    final d = OpHandle.sub(p, o);
    return (OpHandle.dot(d, x), OpHandle.dot(d, y));
  }

  bool near((double, double) a, (double, double) b) =>
      (a.$1 - b.$1).abs() < 1e-4 && (a.$2 - b.$2).abs() < 1e-4;

  final rest = <List<(double, double)>>[];
  List<(double, double)>? path;
  for (final c in curves) {
    if (c.pts.length < 2) continue;
    final p = [for (final q in c.pts) flat(q)];
    if (c.id == curveId) {
      path = p;
    } else {
      rest.add(p);
    }
  }
  if (path == null) return null;
  bool closed() => path!.length > 2 && near(path.first, path.last);
  for (var end = 0; end < 2; end++) {
    while (!closed()) {
      final tip = path!.last;
      final next = [
        for (final r in rest)
          if (!near(r.first, r.last) && (near(r.first, tip) || near(r.last, tip))) r,
      ];
      if (next.length != 1) break;
      rest.remove(next.single);
      final n = next.single;
      path = [...path, ...(near(n.first, tip) ? n : n.reversed).skip(1)];
    }
    if (closed()) break;
    path = path!.reversed.toList();
  }
  return (path!, closed());
}
