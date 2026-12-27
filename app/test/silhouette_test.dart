// Очерк гладких граней: у цилиндра нет рёбер по бокам, линии контура
// считаются по сетке (режим «Чертёж» без заливки иначе их терял).
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:bluesketch/core/core_api.dart';
import 'package:bluesketch/model/model_view.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Scene implements Scene {
  _Scene(this.bodies);
  @override
  final List<BodyMesh> bodies;
  @override
  int get version => 1;
  @override
  List<Datum> get datums => const [];
  @override
  List<SketchWire> get sketches => const [];
  @override
  List<SceneLight> get lights => const [];
  @override
  LightTracer? lightTracer() => null;
  @override
  String bodyRef(int b) => '';
  @override
  String faceRef(int b, int f) => '';
  @override
  String edgeRef(int b, int e) => '';
  @override
  FaceInfo faceInfo(int b, int f) => const FaceInfo(type: '', planar: false);
  @override
  void release() {}
}

/// Цилиндр r, высота h вдоль Z: боковая грань 0 (с дублированным швом),
/// крышки 1 и 2.
BodyMesh cylinder(double r, double h, {int n = 48}) {
  final pos = <double>[];
  final idx = <int>[];
  final face = <int>[];
  // бок: n+1 столбец вершин (шов повторён, как у OCCT)
  for (var i = 0; i <= n; i++) {
    final a = 2 * math.pi * i / n;
    final x = r * math.cos(a), y = r * math.sin(a);
    pos.addAll([x, y, 0, x, y, h]);
  }
  for (var i = 0; i < n; i++) {
    final b0 = i * 2, t0 = b0 + 1, b1 = b0 + 2, t1 = b0 + 3;
    idx.addAll([b0, b1, t1, b0, t1, t0]);
    face.addAll([0, 0]);
  }
  for (final (z, f) in [(0.0, 1), (h, 2)]) {
    final c = pos.length ~/ 3;
    pos.addAll([0, 0, z]);
    for (var i = 0; i < n; i++) {
      final a = 2 * math.pi * i / n;
      pos.addAll([r * math.cos(a), r * math.sin(a), z]);
    }
    for (var i = 0; i < n; i++) {
      final a = c + 1 + i, b = c + 1 + (i + 1) % n;
      idx.addAll(f == 1 ? [c, b, a] : [c, a, b]);
      face.add(f);
    }
  }
  // рёбра: две окружности
  final edges = <double>[];
  for (final z in [0.0, h]) {
    for (var i = 0; i < n; i++) {
      final a0 = 2 * math.pi * i / n, a1 = 2 * math.pi * (i + 1) / n;
      edges.addAll([
        r * math.cos(a0), r * math.sin(a0), z,
        r * math.cos(a1), r * math.sin(a1), z,
      ]);
    }
  }
  return BodyMesh(
    bodyId: 1,
    flags: 0,
    colorRgba: 0,
    positions: Float32List.fromList(pos),
    normals: Float32List(pos.length),
    indices: Uint32List.fromList(idx),
    triFace: Int32List.fromList(face),
    edgePositions: Float32List.fromList(edges),
    segEdge: Int32List(edges.length ~/ 6),
    nFaces: 3,
    nEdges: 2,
    bboxMin: [-r, -r, 0],
    bboxMax: [r, r, h],
  );
}

void main() {
  test('у цилиндра видны две боковые линии очерка во всю высоту', () {
    final s = _Scene([cylinder(10, 30)]);
    const size = Size(800, 800);
    for (final cam in [
      const Camera(target: [0, 0, 15], scale: 8), // изометрия
      const Camera(yaw: 0, pitch: 0, target: [0, 0, 15], scale: 8), // спереди
      const Camera(yaw: 1.1, pitch: 0.3, target: [0, 0, 15], scale: 8),
    ]) {
      final parts = debugSilhouetteParts(s, cam, size);
      // экранная длина видимого очерка ≈ 2 × высота (наклон учитываем)
      var len = 0.0;
      for (var i = 0; i + 1 < parts.length; i += 2) {
        len += (parts[i + 1] - parts[i]).distance;
      }
      final hPx = 30 * cam.scale * math.cos(cam.pitch);
      expect(len, greaterThan(2 * hPx * 0.9), reason: '$cam');
      expect(len, lessThan(2 * hPx * 1.1), reason: '$cam');
    }
  });

  test('сверху очерка у цилиндра нет (контур — рёбра крышки)', () {
    final s = _Scene([cylinder(10, 30)]);
    const cam = Camera(yaw: 0, pitch: math.pi / 2, target: [0, 0, 15]);
    final parts = debugSilhouetteParts(s, cam, const Size(800, 800));
    var len = 0.0;
    for (var i = 0; i + 1 < parts.length; i += 2) {
      len += (parts[i + 1] - parts[i]).distance;
    }
    expect(len, lessThan(1));
  });

  test('грань цилиндра точно с ребра: боковые линии очерка не пропадают', () {
    // 12 граней, изометрия под 45°: две боковые грани видны с ребра
    final s = _Scene([cylinder(5, 10, n: 12)]);
    for (final scale in [4.0, 10.0, 37.0]) {
      final cam = Camera(target: const [0, 0, 5], scale: scale);
      final parts = debugSilhouetteParts(s, cam, const Size(900, 700));
      var left = 0.0, right = 0.0;
      for (var k = 0; k + 1 < parts.length; k += 2) {
        final l = (parts[k + 1] - parts[k]).distance;
        parts[k].dx < 450 ? left += l : right += l;
      }
      final h = 10 * scale * math.cos(cam.pitch);
      expect(left, greaterThan(h * 0.9), reason: 'слева, масштаб $scale');
      expect(right, greaterThan(h * 0.9), reason: 'справа, масштаб $scale');
    }
  });

  test('ребро под гранью из узких треугольников не просвечивает', () {
    // лист из полос тоньше ячейки буфера видимости (0,16 px)
    const n = 1000, step = 0.02;
    final pos = <double>[], idx = <int>[];
    for (var i = 0; i <= n; i++) {
      pos.addAll([-10, -10 + i * step, 1, 10, -10 + i * step, 1]);
    }
    for (var i = 0; i < n; i++) {
      final a = i * 2;
      idx.addAll([a, a + 1, a + 3, a, a + 3, a + 2]);
    }
    final b = BodyMesh(
      bodyId: 1,
      flags: 0,
      colorRgba: 0x808080FF,
      positions: Float32List.fromList(pos),
      normals: Float32List.fromList([
        for (var i = 0; i < pos.length ~/ 3; i++) ...[0, 0, 1],
      ]),
      indices: Uint32List.fromList(idx),
      triFace: Int32List(n * 2),
      edgePositions: Float32List.fromList([
        -5, -5, 0, 5, 4, 0, //
        -5, 3, 0, 5, 3, 0,
        2, -6, 0, 2, 6, 0,
        -5, -5, 2, 5, 4, 2, // над листом — видно целиком
      ]),
      segEdge: Int32List.fromList([0, 1, 2, 3]),
      nFaces: 1,
      nEdges: 4,
      bboxMin: const [-10, -10, 0],
      bboxMax: const [10, 10, 2],
    );
    final parts = debugVisibleEdgeParts(
      _Scene([b]),
      const Camera(scale: 8),
      const Size(600, 500),
    );
    expect(parts.take(3).expand((p) => p), isEmpty);
    expect(parts[3], hasLength(2));
  });

  /// Полоса вдоль X из граней по профилю (y, z, номер грани); нормали — свои
  /// у каждой точки профиля, поэтому стыки гладкие.
  BodyMesh strip(List<(double, double)> prof, List<List<double>> nrm, List<int> f) {
    final pos = <double>[], nor = <double>[], idx = <int>[], face = <int>[];
    for (var i = 0; i + 1 < prof.length; i++) {
      final a = pos.length ~/ 3;
      for (final j in [i, i + 1]) {
        for (final x in [0.0, 20.0]) {
          pos.addAll([x, prof[j].$1, prof[j].$2]);
          nor.addAll([0, nrm[j][0], nrm[j][1]]);
        }
      }
      idx.addAll([a, a + 1, a + 3, a, a + 3, a + 2]);
      face.addAll([f[i], f[i]]);
    }
    return BodyMesh(
      bodyId: 1,
      flags: 0,
      colorRgba: 0x808080FF,
      positions: Float32List.fromList(pos),
      normals: Float32List.fromList(nor),
      indices: Uint32List.fromList(idx),
      triFace: Int32List.fromList(face),
      edgePositions: Float32List(0),
      segEdge: Int32List(0),
      nFaces: 4,
      nEdges: 0,
      bboxMin: const [0, -20, -20],
      bboxMax: const [20, 20, 20],
    );
  }

  test('границы скругления видны, а разрез той же поверхности — нет', () {
    // плоскость z = 10, скругление r = 5 из двух граней (1 и 2), стенка
    final prof = <(double, double)>[(5, 10)], nrm = [
      [0.0, 1.0],
    ];
    final face = <int>[0];
    const n = 12;
    for (var i = 0; i <= n; i++) {
      final a = math.pi / 2 * i / n;
      prof.add((-5 * math.sin(a), 5 + 5 * math.cos(a)));
      nrm.add([-math.sin(a), math.cos(a)]);
      face.add(i < n ~/ 2 ? 1 : (i < n ? 2 : 3));
    }
    prof.add((-5, 0));
    nrm.add([-1, 0]);
    const cam = Camera(yaw: 0, pitch: 0.7, target: [10, 0, 5], scale: 10);
    final parts = debugSmoothParts(
      _Scene([strip(prof, nrm, face)]),
      cam,
      const Size(600, 500),
    );
    // две линии по 20 мм: верх и низ скругления, без середины
    var len = 0.0;
    final ys = <int>{};
    for (var i = 0; i + 1 < parts.length; i += 2) {
      len += (parts[i + 1] - parts[i]).distance;
      ys.add(parts[i].dy.round());
    }
    expect(ys, hasLength(2));
    expect(len, closeTo(400, 8));
  });

  test('у скруглённого края отверстия линия очерка без зубцов', () {
    // кольцо: наружный радиус 8, отверстие 4, высота 3, скругление r = 1
    final prof = <(double, double, int)>[(4, 0, 0), (8, 0, 1), (8, 3, 2)];
    for (var i = 0; i <= 8; i++) {
      final a = math.pi / 2 * i / 8;
      prof.add((5 - math.sin(a), 2 + math.cos(a), i < 8 ? 3 : 4));
    }
    const n = 32;
    final pos = <double>[], idx = <int>[], face = <int>[];
    for (final (r, z, _) in prof) {
      for (var i = 0; i < n; i++) {
        final a = 2 * math.pi * (i + 0.3) / n;
        pos.addAll([r * math.cos(a), r * math.sin(a), z]);
      }
    }
    for (var j = 0; j < prof.length; j++) {
      final k = (j + 1) % prof.length;
      for (var i = 0; i < n; i++) {
        final a = j * n + i, b = j * n + (i + 1) % n;
        final c = k * n + i, d = k * n + (i + 1) % n;
        idx.addAll([a, b, d, a, d, c]);
        face.addAll([prof[j].$3, prof[j].$3]);
      }
    }
    final s = _Scene([
      BodyMesh(
        bodyId: 1,
        flags: 0,
        colorRgba: 0x808080FF,
        positions: Float32List.fromList(pos),
        normals: Float32List(pos.length),
        indices: Uint32List.fromList(idx),
        triFace: Int32List.fromList(face),
        edgePositions: Float32List(0),
        segEdge: Int32List(0),
        nFaces: 5,
        nEdges: 0,
        bboxMin: const [-8, -8, 0],
        bboxMax: const [8, 8, 3],
      ),
    ]);
    for (final (yaw, pitch) in [(-0.785, 0.33), (0.4, 0.3), (2.0, 0.25)]) {
      final cam = Camera(
        yaw: yaw,
        pitch: pitch,
        target: const [0, 0, 1.5],
        scale: 40,
      );
      final parts = debugSilhouetteParts(s, cam, const Size(900, 700));
      expect(parts, isNotEmpty);
      // свободные концы — только два: где линия края отверстия сходит на нет
      var free = 0;
      for (var i = 0; i < parts.length; i++) {
        // до других линий: отрезок внутри чужой толщины концом не считается
        var near = double.infinity;
        for (var j = 0; j + 1 < parts.length; j += 2) {
          if (j == i - i % 2) continue;
          final v = parts[j + 1] - parts[j], w = parts[i] - parts[j];
          final u = v.distanceSquared == 0
              ? 0.0
              : ((v.dx * w.dx + v.dy * w.dy) / v.distanceSquared).clamp(0, 1);
          near = math.min(near, (w - v * u.toDouble()).distance);
        }
        if (near > 1.6) free++;
      }
      expect(free, lessThanOrEqualTo(2), reason: '$yaw, $pitch');
    }
  });
}
