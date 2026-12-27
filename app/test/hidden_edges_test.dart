// Скрытые рёбра: ни одного «хвостика» за силуэтом. Запуск с ядром:
//   BLUESKETCH_LIB=... flutter test test/hidden_edges_test.dart
import 'dart:io';
import 'dart:math' as math;

import 'package:bluesketch/core/core_api.dart';
import 'package:bluesketch/core/ffi_core.dart';
import 'package:bluesketch/model/model_view.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:bluesketch/state/app_settings.dart';
import 'package:bluesketch/state/editor_controller.dart';

import 'ffi_ui_test.dart' show settle;
import 'widget_test.dart' show host;

/// Точная видимость точки экрана с глубиной d: луч против треугольников.
bool exactVisible(Scene s, Camera cam, Offset center, double x, double y, double d) {
  for (final b in s.bodies) {
    final n = b.positions.length ~/ 3;
    final pr = [
      for (var i = 0; i < n; i++) cam.project(b.positions[i * 3], b.positions[i * 3 + 1], b.positions[i * 3 + 2], center)
    ];
    for (var t = 0; t < b.nTriangles; t++) {
      final a = pr[b.indices[t * 3]], bb = pr[b.indices[t * 3 + 1]], c = pr[b.indices[t * 3 + 2]];
      final area = (bb.$1 - a.$1) * (c.$2 - a.$2) - (c.$1 - a.$1) * (bb.$2 - a.$2);
      if (area.abs() < 1e-9) continue;
      final w0 = ((bb.$1 - x) * (c.$2 - y) - (c.$1 - x) * (bb.$2 - y)) / area;
      final w1 = ((c.$1 - x) * (a.$2 - y) - (a.$1 - x) * (c.$2 - y)) / area;
      final w2 = 1 - w0 - w1;
      if (w0 < 1e-6 || w1 < 1e-6 || w2 < 1e-6) continue; // строго внутри
      final z = w0 * a.$3 + w1 * bb.$3 + w2 * c.$3;
      if (z > d + 1e-3) return false;
    }
  }
  return true;
}

void main() {
  final lib = Platform.environment['BLUESKETCH_LIB'];
  testWidgets('скрытое ребро не торчит из-за силуэта', (t) async {
    final core = FfiCore.open(lib!);
    await core.init();
    if (!core.has3d) return;
    final c = EditorController(core: core, doc: core.newDocument(name: 'h'), path: '${Directory.systemTemp.path}/h.bsk')
      ..startFirstSketch();
    c.session!.addRect(const Vec2(0, 0), const Vec2(40, 20));
    c.session!.addCircle(const Vec2(28, 10), 5);
    c.acceptSketch(autoExtrude: true);
    await t.pumpWidget(host(c, AppSettings.memory()));
    c.updateOperation((o) => o.distance = '25 mm');
    await settle(t, c);
    c.commitOperation();
    await settle(t, c);
    final scene = c.scene!;
    const size = Size(900, 700);
    final center = Offset(size.width / 2, size.height / 2);
    var worstHidden = 0.0, missing = 0.0, total = 0.0;
    for (final cam in [
      const Camera(target: [20, 10, 12], scale: 8),
      const Camera(yaw: 0.4, pitch: 0.3, target: [20, 10, 12], scale: 8),
      const Camera(yaw: 2.2, pitch: 0.9, target: [20, 10, 12], scale: 12),
      const Camera(yaw: -2.6, pitch: -0.5, target: [20, 10, 12], scale: 6),
      const Camera(yaw: -0.9, pitch: 1.2, target: [20, 10, 12], scale: 10),
      const Camera(yaw: 0.7, pitch: 0.5, target: [20, 10, 12], scale: 2.5),
    ]) {
      final parts = debugVisibleEdgeParts(scene, cam, size);
      // нарисованное там, где по-честному скрыто: самый длинный «хвостик»
      var i = 0;
      for (final b in scene.bodies) {
        for (var k = 0; k + 5 < b.edgePositions.length; k += 6, i++) {
          final pa = cam.project(b.edgePositions[k], b.edgePositions[k + 1], b.edgePositions[k + 2], center);
          final pb = cam.project(b.edgePositions[k + 3], b.edgePositions[k + 4], b.edgePositions[k + 5], center);
          final len = math.sqrt(math.pow(pb.$1 - pa.$1, 2) + math.pow(pb.$2 - pa.$2, 2));
          final n = math.max(1, (len * 2).ceil());
          final out = parts[i];
          bool drawn(Offset p) {
            for (var j = 0; j + 1 < out.length; j += 2) {
              final a = out[j], c = out[j + 1];
              final ab = c - a;
              final l2 = ab.distanceSquared;
              final tt = l2 == 0 ? 0.0 : (((p - a).dx * ab.dx + (p - a).dy * ab.dy) / l2).clamp(0.0, 1.0);
              if ((a + ab * tt - p).distance < 0.3) return true;
            }
            return false;
          }

          var run = 0.0;
          for (var j = 0; j <= n; j++) {
            final t = j / n;
            final x = pa.$1 + (pb.$1 - pa.$1) * t, y = pa.$2 + (pb.$2 - pa.$2) * t, d = pa.$3 + (pb.$3 - pa.$3) * t;
            final vis = exactVisible(scene, cam, center, x, y, d);
            final dr = drawn(Offset(x, y));
            total += len / (n + 1);
            if (vis && !dr) missing += len / (n + 1);
            if (!vis && dr) {
              run += len / n;
              worstHidden = math.max(worstHidden, run);
            } else {
              run = 0;
            }
          }
        }
      }
    }
    // ignore: avoid_print
    print('хвостик ${worstHidden.toStringAsFixed(2)} px, потеряно ${(100 * missing / total).toStringAsFixed(2)} %');
    expect(worstHidden, lessThan(1.5), reason: 'скрытое ребро видно за силуэтом');
    expect(missing / total, lessThan(0.02), reason: 'видимые рёбра не должны рваться');
    c.dispose();
  }, skip: lib == null);
}
