/// Проверка объёма сразу после операции агента: статус «ok» значит только, что
/// ядро справилось, а деталь при этом могла утонуть в теле или повиснуть рядом.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import '../core/core_api.dart';

/// Операции, которые сами создают или меняют объём.
const kSolidFeatures = {
  FeatureType.extrude, FeatureType.revolve, FeatureType.fillet, FeatureType.chamfer, FeatureType.boolean, //
  FeatureType.sweep, FeatureType.loft, FeatureType.pipe, FeatureType.coil, FeatureType.primitive, FeatureType.shell,
  FeatureType.draft, FeatureType.offsetFace, FeatureType.thicken, FeatureType.scaleBody, FeatureType.hole,
  FeatureType.splitBody, FeatureType.moveBody, FeatureType.patternLinear, FeatureType.patternCircular,
  FeatureType.patternPath, FeatureType.mirrorBody, FeatureType.shadowCut,
};

/// Операции, которые добавляют деталь или вырез со своими гранями.
const kShapeFeatures = {
  FeatureType.extrude, FeatureType.revolve, FeatureType.sweep, FeatureType.loft, FeatureType.pipe, //
  FeatureType.coil, FeatureType.primitive, FeatureType.hole,
};

/// Объём и число отдельных кусков тела.
typedef BodyMeasure = ({double volume, int pieces});

/// Тела до или после операции, по id.
typedef BodiesState = Map<int, BodyMeasure>;

/// Больше треугольников куски и вложенность не считаем: долго.
const _maxTriangles = 300000;

BodiesState measureBodies(Scene s) => {for (final b in s.bodies) b.bodyId: measureBody(b)};

BodyMeasure measureBody(BodyMesh b) {
  final p = b.positions, q = b.indices, n = b.nTriangles;
  final heavy = n > _maxTriangles;
  // у соседних граней вершины свои: склеиваем по месту
  final ids = <(double, double, double), int>{};
  final up = <int>[];
  int root(int i) {
    while (up[i] != i) {
      i = up[i] = up[up[i]];
    }
    return i;
  }

  int vertex(int k) {
    double r(double v) => (v * 1e3).roundToDouble();
    final id = ids.putIfAbsent((r(p[k]), r(p[k + 1]), r(p[k + 2])), () => up.length);
    if (id == up.length) up.add(id);
    return id;
  }

  var volume = 0.0;
  final vol = Float64List(n), at = Int32List(n);
  for (var t = 0; t < n; t++) {
    final i = q[3 * t] * 3, j = q[3 * t + 1] * 3, k = q[3 * t + 2] * 3;
    final v =
        (p[i] * (p[j + 1] * p[k + 2] - p[j + 2] * p[k + 1]) +
            p[i + 1] * (p[j + 2] * p[k] - p[j] * p[k + 2]) +
            p[i + 2] * (p[j] * p[k + 1] - p[j + 1] * p[k])) /
        6;
    volume += v;
    if (heavy) continue;
    vol[t] = v;
    final a = vertex(i);
    up[root(vertex(j))] = root(a);
    up[root(vertex(k))] = root(a);
    at[t] = a;
  }
  if (heavy) return (volume: volume.abs(), pieces: 1);
  final parts = <int, double>{};
  for (var t = 0; t < n; t++) {
    parts.update(root(at[t]), (v) => v + vol[t], ifAbsent: () => vol[t]);
  }
  // полость внутри тела — тоже отдельная оболочка, но объём у неё обратный
  return (volume: volume.abs(), pieces: math.max(1, parts.values.where((v) => v * volume.sign > 1e-6).length));
}

/// Где лежат грани, созданные операцией, и куда они смотрят.
class FeatureShape {
  FeatureShape(this.min, this.max, this.facing);
  final List<double> min, max;

  /// Сторона, с которой операцию видно; null — со всех одинаково.
  final List<double>? facing;

  static FeatureShape? of(Scene s, int id) {
    final lo = List.filled(3, double.infinity), hi = List.filled(3, double.negativeInfinity), sum = List.filled(3, 0.0);
    var area = 0.0;
    for (var bi = 0; bi < s.bodies.length; bi++) {
      final b = s.bodies[bi];
      final own = [for (var f = 0; f < b.nFaces; f++) s.faceRef(bi, f).contains('/f$id.')];
      if (!own.contains(true)) continue;
      final p = b.positions, q = b.indices;
      for (var t = 0; t < b.nTriangles; t++) {
        if (!own[b.triFace[t]]) continue;
        final i = q[3 * t] * 3, j = q[3 * t + 1] * 3, k = q[3 * t + 2] * 3;
        for (final v in [i, j, k]) {
          for (var c = 0; c < 3; c++) {
            lo[c] = math.min(lo[c], p[v + c]);
            hi[c] = math.max(hi[c], p[v + c]);
          }
        }
        final n = _normal(p, i, j, k);
        for (var c = 0; c < 3; c++) {
          sum[c] += n[c];
        }
        area += _length(n);
      }
    }
    if (area == 0) return null;
    return FeatureShape(lo, hi, _length(sum) > 0.1 * area ? [for (final v in sum) v / _length(sum)] : null);
  }

  /// Вид, на котором операцию видно: обычный, если она не с обратной стороны.
  Object get view {
    final f = facing;
    if (f == null) return 'iso';
    final iso = [for (final v in const [1, -1, 1]) v / math.sqrt(3)];
    if (f[0] * iso[0] + f[1] * iso[1] + f[2] * iso[2] > 0.3) return 'iso';
    return {
      'dir': [for (var c = 0; c < 3; c++) f[c] + 0.45 * iso[c] * (f[c].abs() > 0.5 ? 0 : 1)],
    };
  }
}

List<double> _normal(Float32List p, int i, int j, int k) {
  final ux = p[j] - p[i], uy = p[j + 1] - p[i + 1], uz = p[j + 2] - p[i + 2];
  final vx = p[k] - p[i], vy = p[k + 1] - p[i + 1], vz = p[k + 2] - p[i + 2];
  return [uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx];
}

double _length(List<double> v) => math.sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);

/// Лежит ли точка внутри замкнутой сетки: сколько раз её пересекает луч.
bool _inside(BodyMesh b, List<double> o) {
  const d = [0.5773, 0.2113, 0.7887];
  final p = b.positions, q = b.indices;
  var hits = 0;
  for (var t = 0; t < q.length; t += 3) {
    final i = q[t] * 3, j = q[t + 1] * 3, k = q[t + 2] * 3;
    final ex = p[j] - p[i], ey = p[j + 1] - p[i + 1], ez = p[j + 2] - p[i + 2];
    final fx = p[k] - p[i], fy = p[k + 1] - p[i + 1], fz = p[k + 2] - p[i + 2];
    final hx = d[1] * fz - d[2] * fy, hy = d[2] * fx - d[0] * fz, hz = d[0] * fy - d[1] * fx;
    final a = ex * hx + ey * hy + ez * hz;
    if (a.abs() < 1e-12) continue;
    final sx = o[0] - p[i], sy = o[1] - p[i + 1], sz = o[2] - p[i + 2];
    final u = (sx * hx + sy * hy + sz * hz) / a;
    if (u < 0 || u > 1) continue;
    final gx = sy * ez - sz * ey, gy = sz * ex - sx * ez, gz = sx * ey - sy * ex;
    final v = (d[0] * gx + d[1] * gy + d[2] * gz) / a;
    if (v < 0 || u + v > 1) continue;
    if ((fx * gx + fy * gy + fz * gz) / a > 0) hits++;
  }
  return hits.isOdd;
}

/// Какая доля поверхности [a] спрятана внутри [b], 0..1.
double hiddenShare(BodyMesh a, BodyMesh b) {
  for (var c = 0; c < 3; c++) {
    if (a.bboxMin[c] >= b.bboxMax[c] - 1e-3 || b.bboxMin[c] >= a.bboxMax[c] - 1e-3) return 0;
  }
  if (b.nTriangles > _maxTriangles) return 0;
  final p = a.positions, q = a.indices;
  final step = math.max(1, a.nTriangles ~/ 40);
  var all = 0, hidden = 0;
  for (var t = 0; t < a.nTriangles; t += step) {
    final i = q[3 * t] * 3, j = q[3 * t + 1] * 3, k = q[3 * t + 2] * 3;
    final n = _normal(p, i, j, k);
    final l = _length(n);
    if (l < 1e-9) continue;
    // чуть внутрь детали: общая грань — это касание, а не вложенность
    final o = [for (var c = 0; c < 3; c++) (p[i + c] + p[j + c] + p[k + c]) / 3 - n[c] / l * 2e-3];
    all++;
    if (_inside(b, o)) hidden++;
  }
  return all == 0 ? 0 : hidden / all;
}

/// Итог проверки одной операции.
class FeatureCheck {
  FeatureCheck(this.problems, this.notes, this.changed, this.shape);

  /// Почти наверняка ошибка: дальше строить нельзя.
  final List<String> problems;
  final List<String> notes;
  final List<Map<String, Object?>> changed;
  final FeatureShape? shape;
}

double _r(double v) => double.parse(v.toStringAsFixed(3));

/// Сверить модель после операции [f] с тем, что было до неё. [fresh] — операцию только что
/// добавили (или чинят после неудачной проверки), тогда [before] — тела без неё.
FeatureCheck checkFeature(Scene s, FeatureInfo f, BodiesState before, {required bool fresh, String? operation}) {
  final problems = <String>[], notes = <String>[], changed = <Map<String, Object?>>[];
  final shape = FeatureShape.of(s, f.id);
  if (f.status == FeatureStatus.error) {
    return FeatureCheck(['операция с ошибкой: ${f.message ?? 'без описания'}'], notes, changed, shape);
  }
  final after = measureBodies(s);
  for (final MapEntry(key: id, value: v) in after.entries) {
    final old = before[id];
    if (old != null && (v.volume - old.volume).abs() <= math.max(1e-3, 1e-6 * old.volume) && v.pieces == old.pieces) continue;
    changed.add({
      'body': 'body:$id',
      'volume_before': old == null ? 0 : _r(old.volume),
      'volume_after': _r(v.volume),
      if (v.pieces > 1) 'pieces': v.pieces,
    });
    if (v.pieces > (old?.pieces ?? 1)) {
      problems.add(
        old != null && v.volume < old.volume
            ? 'body:$id распалось на части: ${v.pieces}'
            : 'в body:$id частей, которые не касаются друг друга: ${v.pieces}. Придвинь деталь к телу или сделай её отдельным телом',
      );
    }
  }
  if (fresh && f.status != FeatureStatus.suppressed) {
    final gone = [for (final id in before.keys) if (!after.containsKey(id)) 'body:$id'];
    // объединение и разрезание забирают тела нарочно
    if (gone.isNotEmpty && operation == 'cut' && f.type != FeatureType.boolean) {
      problems.add('вырез уничтожил ${gone.join(', ')} целиком');
    }
    if (operation == 'join' && before.isNotEmpty && after.containsKey(f.id) && !before.containsKey(f.id)) {
      problems.add('join не соединился: деталь не касается тела и стала отдельным body:${f.id}. Придвинь её вплотную или поставь new');
    }
    final moved = f.type == FeatureType.moveBody || f.type == FeatureType.draft || f.type == FeatureType.splitBody;
    if (changed.isEmpty && gone.isEmpty && !moved) {
      problems.add(switch (operation) {
        'cut' => 'объём не изменился: вырез не задел тело. Проверь сторону (flip), длину и targets',
        'join' =>
          'объём не изменился: деталь целиком внутри тела. Выдавливай наружу: поменяй flip '
              'или начни с плоскости на поверхности тела',
        _ => 'объём не изменился: операция ничего не сделала',
      });
    }
  }
  for (final a in s.bodies) {
    if (before.containsKey(a.bodyId) || a.flags & BodyFlags.visible == 0) continue;
    for (final b in s.bodies) {
      if (identical(a, b) || !before.containsKey(b.bodyId) || b.flags & BodyFlags.visible == 0) continue;
      final share = hiddenShare(a, b);
      if (share > 0.99) {
        problems.add('новое body:${a.bodyId} целиком внутри body:${b.bodyId}, снаружи его не видно');
      } else if (share > 0.15) {
        notes.add('body:${a.bodyId} частично внутри body:${b.bodyId}: для одной детали нужен join');
      }
    }
  }
  return FeatureCheck(problems, notes, changed, shape);
}

/// Ось и границы из плана: {"z": [4, 4.6]}.
typedef PlanBox = Map<String, (double, double)>;

/// Чем место операции расходится с планом; null — сходится.
String? planMismatch(FeatureShape shape, PlanBox box) {
  final out = <String>[];
  for (final MapEntry(key: axis, value: (lo, hi)) in box.entries) {
    final c = 'xyz'.indexOf(axis);
    final tol = math.max(0.2, 0.05 * (hi - lo));
    // часть детали может быть утоплена в тело, но за план она выходить не должна
    if (shape.min[c] < lo - tol || shape.max[c] > hi + tol || shape.max[c] - shape.min[c] < 0.5 * (hi - lo) - 1e-6) {
      out.add('$axis ${_r(shape.min[c])}…${_r(shape.max[c])} вместо ${_r(lo)}…${_r(hi)}');
    }
  }
  return out.isEmpty ? null : 'место не по плану: ${out.join(', ')}';
}
