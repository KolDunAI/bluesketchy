// Поддержки печати от «Выреза тенью»: видны насквозь, тени не дают. Запуск:
//   BLUESKETCH_LIB=/path/to/libbluesketch.so flutter test test/support_view_test.dart
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:bluesketch/agent/model_render.dart';
import 'package:bluesketch/core/core_api.dart';
import 'package:bluesketch/core/ffi_core.dart';
import 'package:bluesketch/model/gpu_view.dart';
import 'package:bluesketch/model/model_view.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final lib = Platform.environment['BLUESKETCH_LIB'];

  test('вырез виден сквозь поддержки, свет проходит', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final core = FfiCore.open(lib!);
    await core.init();
    if (!core.has3d) return;
    final doc = core.newDocument(name: 'Тест');
    // стенка 4 мм между светом и рисунком на плоскости XY
    final wall = doc.addFeature(FeatureType.primitive, {
      'shape': 'box',
      'centered': true,
      'position': [30, 0],
      'width': '4 mm',
      'length': '60 mm',
      'height': '30 mm',
    });
    final light = doc.addFeature(FeatureType.light, {
      'height': '36 mm',
      'diameter': '0 mm',
    });
    final sk = doc.addFeature(FeatureType.sketch, {'plane': 'origin/xy'});
    doc.openSketch(sk)
      ..addRect(const Vec2(50, -25), const Vec2(90, 25))
      ..close(commit: true);
    final cut = doc.addFeature(FeatureType.shadowCut, {
      'bodies': ['body:$wall'],
      'light': 'feature:$light',
      'profiles': [doc.sketchProfiles(sk).single.id],
      'area': 'light',
    });
    for (var i = 0; i < 400 && doc.timeline().computing; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    final s = doc.acquireScene();
    final sup = s.bodies.firstWhere((b) => b.bodyId == cut);
    final box = s.bodies.firstWhere((b) => b.bodyId == wall);
    expect(sup.flags & BodyFlags.support, isNot(0));
    expect(box.flags & BodyFlags.support, 0);

    // тень: в окне светло
    final m = await doc.computeShadow({
      'rect': [40, -40, 100, 40],
      'pixels': 160,
    });
    double shade(double u, double v) => m.shade(
      ((v + 40) / 80 * m.h).floor() * m.w + ((u - 40) / 60 * m.w).floor(),
    );
    expect(shade(70, 0), 0);
    expect(shade(70, 32), 1);

    // вид на стенку снаружи, стойка поддержки — в середине кадра: самый большой
    // её треугольник, который смотрит вдоль X
    var most = 0.0;
    var target = [0.0, 0.0, 0.0];
    for (var t = 0; t < sup.nTriangles; t++) {
      List<double> at(int k) =>
          sup.positions.sublist(sup.indices[3 * t + k] * 3).take(3).toList();
      final (a, b, c) = (at(0), at(1), at(2));
      final area =
          ((b[1] - a[1]) * (c[2] - a[2]) - (b[2] - a[2]) * (c[1] - a[1])).abs();
      if (area > most) {
        most = area;
        target = [for (var k = 0; k < 3; k++) (a[k] + b[k] + c[k]) / 3];
      }
    }
    const size = Size(400, 300);
    final cam = Camera(yaw: -math.pi / 2, pitch: 0, scale: 8, target: target);
    final centre = (150 * 400 + 200) * 4;
    const sheet = Color(0xFF1B4F9C);
    for (final fill in [null, sheet]) {
      final k = FaceKey(s, cam, size, 1, const [], drawingFill: fill);
      final cpu = rasterFaces(k);
      expect(
        cpu[centre + 3],
        (255 * kSupportAlpha).round(),
        reason: 'сквозь окно виден фон',
      );
      final gpu = gpuRasterFaces(k);
      if (gpu == null) {
        markTestSkipped('нет видеокарты: ${GpuView.info}');
        continue;
      }
      var off = 0;
      for (var i = 0; i < cpu.length; i++) {
        if ((cpu[i] - gpu[i]).abs() > 24) off++;
      }
      expect(off / cpu.length, lessThan(0.01));
      // рёбра в картинке граней: и за поддержкой, а самой поддержки — нет
      if (fill == null) {
        final lines = gpuRasterFaces(
          FaceKey(
            s,
            cam,
            size,
            1,
            const [],
            edges: const GpuEdgeStyle(
              color: Color(0xFFFFFFFF),
              selected: Color(0xFFFFD23F),
            ),
          ),
        )!;
        expect(lines[centre + 3], (255 * kSupportAlpha).round());
      }
    }

    // касание: сама поддержка выбирается, её невидимые рёбра — нет
    var taps = 0;
    for (var x = 0.0; x < 400; x += 5) {
      for (var y = 0.0; y < 300; y += 5) {
        final p = hitTestScene(s, cam, size, Offset(x, y));
        if (p?.kind == PickKind.edge) expect(p!.bodyId, wall);
        if (p?.kind == PickKind.face && p!.bodyId == cut) taps++;
      }
    }
    expect(taps, greaterThan(0));

    // освещённый вид: сквозь поддержку видно то, что за ней
    final t = s.lightTracer()!;
    final Uint8List px = (await t.render(
      m: gpuViewMatrix(
        yaw: cam.yaw,
        pitch: cam.pitch,
        scale: cam.scale,
        target: cam.target,
        pan: Offset.zero,
        center: size.center(Offset.zero),
      ),
      width: size.width,
      height: size.height,
      w: 400,
      h: 300,
    ))!;
    expect(px[centre + 3], (255 * kSupportAlpha).round());
    t.dispose();

    final (png, legend) = await renderModelPng(s, 'iso');
    expect(png, isNotEmpty);
    expect((legend['bodies'] as Map).keys, contains('body:$cut'));
    s.release();
    doc.close();
  }, skip: lib == null);
}
