// 3D-вид на видеокарте (bs_gpu_*) против программного z-буфера.
// Нужна библиотека ядра: BLUESKETCH_LIB=<build>/libbluesketch.so.
// Тяжёлая модель для замера: BLUESKETCH_HEAVY_BSK=<file.bsk> (необязательно).
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:bluesketch/core/core_api.dart';
import 'package:bluesketch/core/ffi_core.dart';
import 'package:bluesketch/model/gpu_view.dart';
import 'package:bluesketch/model/model_view.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  final lib = Platform.environment['BLUESKETCH_LIB'];
  final heavy = Platform.environment['BLUESKETCH_HEAVY_BSK'];

  late FfiCore core;
  setUpAll(() async {
    if (lib == null) return;
    core = FfiCore.open(lib);
    await core.init();
  });

  Future<Scene> open(String path) async {
    final (doc, _) = await core.open(path);
    for (var i = 0; i < 600; i++) {
      final s = doc.acquireScene();
      if (s.bodies.isNotEmpty) return s;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    return doc.acquireScene();
  }

  /// Доля пикселей, где покрытие (альфа) или цвет заметно расходятся.
  (double, double) diff(Uint8List a, Uint8List b) {
    var cov = 0, col = 0, n = a.length ~/ 4;
    for (var i = 0; i < a.length; i += 4) {
      if ((a[i + 3] == 0) != (b[i + 3] == 0)) {
        cov++;
      } else if (a[i + 3] != 0 &&
          ((a[i] - b[i]).abs() > 24 ||
              (a[i + 1] - b[i + 1]).abs() > 24 ||
              (a[i + 2] - b[i + 2]).abs() > 24)) {
        col++;
      }
    }
    return (cov / n, col / n);
  }

  double length(List<List<Offset>> parts) {
    var l = 0.0;
    for (final p in parts) {
      for (var i = 0; i + 1 < p.length; i += 2) {
        l += (p[i + 1] - p[i]).distance;
      }
    }
    return l;
  }

  test('видеокарта доступна и совпадает с процессором', () async {
    GpuView.disabled = false;
    GpuView.debugReset();
    final g = GpuView.instance;
    // ignore: avoid_print
    print('GPU: ${GpuView.info}');
    expect(g, isNotNull, reason: GpuView.info);
    final path = heavy ?? '';
    if (path.isEmpty || !File(path).existsSync()) {
      markTestSkipped('BLUESKETCH_HEAVY_BSK не задан');
      return;
    }
    final s = await open(path);
    var tris = 0;
    for (final b in s.bodies) {
      tris += b.nTriangles;
    }
    // ignore: avoid_print
    print('тел ${s.bodies.length}, треугольников $tris');
    var lo = [double.infinity, double.infinity, double.infinity];
    var hi = [-double.infinity, -double.infinity, -double.infinity];
    for (final b in s.bodies) {
      for (var i = 0; i < 3; i++) {
        if (b.bboxMin[i] < lo[i]) lo[i] = b.bboxMin[i];
        if (b.bboxMax[i] > hi[i]) hi[i] = b.bboxMax[i];
      }
    }
    final c = [for (var i = 0; i < 3; i++) (lo[i] + hi[i]) / 2];
    var ext = 1.0;
    for (var i = 0; i < 3; i++) {
      if (hi[i] - lo[i] > ext) ext = hi[i] - lo[i];
    }
    const size = Size(1600, 900);
    final cams = [
      Camera(target: c, scale: 700 / ext),
      Camera(yaw: 2.4, pitch: 0.3, target: c, scale: 900 / ext),
      Camera(yaw: -0.4, pitch: -0.5, target: c, scale: 1400 / ext),
      // крупно, со сдвигом (как на телефоне при приближении)
      Camera(target: c, scale: 9000 / ext, pan: const Offset(-900, 400)),
      Camera(
        yaw: 0.7,
        pitch: 0.9,
        target: c,
        scale: 20000 / ext,
        pan: const Offset(2500, -1800),
      ),
    ];
    for (final cam in cams) {
      final k = FaceKey(s, cam, size, 1, const []);
      final sw = Stopwatch()..start();
      final cpu = rasterFaces(k);
      final tCpu = sw.elapsedMilliseconds;
      sw.reset();
      final gpu = gpuRasterFaces(k)!;
      final tGpu = sw.elapsedMilliseconds;
      final (cov, col) = diff(cpu, gpu);
      // видимые рёбра: буфер видимости с видеокарты и без
      sw.reset();
      final eGpu = length(debugVisibleEdgeParts(s, cam, size));
      final tEdgeGpu = sw.elapsedMilliseconds;
      GpuView.disabled = true;
      sw.reset();
      final eCpu = length(debugVisibleEdgeParts(s, cam, size));
      final tEdgeCpu = sw.elapsedMilliseconds;
      GpuView.disabled = false;
      // ignore: avoid_print
      print(
        'грани: CPU $tCpu мс, GPU $tGpu мс; покрытие ${(cov * 100).toStringAsFixed(3)} %, '
        'цвет ${(col * 100).toStringAsFixed(3)} %; рёбра (с проверкой видимости): '
        'CPU $tEdgeCpu мс ${eCpu.round()} px, GPU $tEdgeGpu мс ${eGpu.round()} px',
      );
      // рёбра в картинке видеокарты (как при вращении): середины видимых
      // кусков рёбер по процессору должны быть светлыми
      final ke = FaceKey(
        s,
        cam,
        size,
        1,
        const [],
        edges: GpuEdgeStyle(
          color: const Color(0xF2FFFFFF),
          selected: const Color(0xFFFFD23F),
          hidden: const Color(0x80FFFFFF),
        ),
      );
      sw.reset();
      final withEdges = gpuRasterFaces(ke)!;
      final tLines = sw.elapsedMilliseconds;
      final dump = Platform.environment['GPU_DUMP'];
      if (dump != null) {
        File('$dump/${cams.indexOf(cam)}.rgba').writeAsBytesSync(withEdges);
      }
      var mids = 0, lit = 0;
      for (final part in debugVisibleEdgeParts(s, cam, size)) {
        for (var i = 0; i + 1 < part.length; i += 2) {
          if ((part[i + 1] - part[i]).distance < 6) continue;
          final p = (part[i] + part[i + 1]) / 2;
          final x = p.dx.floor(), y = p.dy.floor();
          if (x < 1 || y < 1 || x >= size.width - 1 || y >= size.height - 1) {
            continue;
          }
          mids++;
          var best = 0;
          for (var dy = -1; dy <= 1; dy++) {
            for (var dx = -1; dx <= 1; dx++) {
              final o = ((y + dy) * size.width.toInt() + x + dx) * 4;
              best = math.max(best, withEdges[o]);
            }
          }
          if (best > 220) lit++;
        }
      }
      // ignore: avoid_print
      print('рёбра на видеокарте: $tLines мс, светлых середин $lit из $mids');
      expect(lit, greaterThan(mids * 0.9));
      expect(cov, lessThan(0.01));
      expect(col, lessThan(0.02));
      expect((eGpu - eCpu).abs() / eCpu, lessThan(0.01));
    }
  }, skip: lib == null);
}
