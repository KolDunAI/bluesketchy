// Режим «Без рёбер»: выбранные рёбра и грани видны, остальные рёбра — нет.
//   BLUESKETCH_LIB=/path/to/libbluesketch.so flutter test test/no_edges_selection_test.dart
import 'dart:io';
import 'dart:ui' as ui;

import 'package:bluesketch/core/core_api.dart';
import 'package:bluesketch/core/ffi_core.dart';
import 'package:bluesketch/model/gpu_view.dart';
import 'package:bluesketch/model/model_view.dart';
import 'package:bluesketch/theme/palette.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final lib = Platform.environment['BLUESKETCH_LIB'];
  const size = ui.Size(400, 300);
  const cam = Camera(scale: 6, target: [0, 0, 10]);

  /// Сколько точек цвета выбора и сколько белых (рёбра).
  (int, int) count(Uint8List px) {
    var sel = 0, white = 0;
    for (var i = 0; i < px.length; i += 4) {
      final r = px[i], g = px[i + 1], b = px[i + 2];
      if (r > 120 && b < r * 0.45 && g > r * 0.6) sel++;
      if (r > 235 && g > 235 && b > 235) white++;
    }
    return (sel, white);
  }

  testWidgets('выбранное видно без рёбер', (t) async {
    await t.runAsync(() async {
      final core = FfiCore.open(lib!);
      await core.init();
      if (!core.has3d) return;
      final doc = core.newDocument(name: 'Тест');
      doc.addFeature(FeatureType.primitive, {
        'shape': 'box',
        'centered': true,
        'position': [0, 0],
        'width': '30 mm',
        'length': '20 mm',
        'height': '20 mm',
      });
      for (var i = 0; i < 400 && doc.timeline().computing; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      final s = doc.acquireScene();
      final body = s.bodies.single;
      ModelPick pick(PickKind kind, int i) => ModelPick(
        kind,
        body.bodyId,
        0,
        i,
        kind == PickKind.edge ? s.edgeRef(0, i) : s.faceRef(0, i),
      );
      final allEdges = [
        for (final i in {...body.segEdge}) pick(PickKind.edge, i),
      ];

      Future<(int, int)> paint(
        List<ModelPick> picks, {
        bool edges = false,
      }) async {
        final key = FaceKey(s, cam, size, 1, picks);
        final done = await ui.ImmutableBuffer.fromUint8List(rasterFaces(key));
        final codec = await ui.ImageDescriptor.raw(
          done,
          width: 400,
          height: 300,
          pixelFormat: ui.PixelFormat.rgba8888,
        ).instantiateCodec();
        final faces = (await codec.getNextFrame()).image;
        final rec = ui.PictureRecorder();
        ScenePainter(
          scene: s,
          camera: cam,
          dark: true,
          picks: picks,
          edges: edges,
          faces: FaceImage(faces, key),
        ).paint(ui.Canvas(rec), size);
        final img = await rec.endRecording().toImage(400, 300);
        final px = await img.toByteData();
        return count(px!.buffer.asUint8List());
      }

      final (none, lines) = await paint(const []);
      final (_, withEdges) = await paint(const [], edges: true);
      expect(none, 0);
      expect(withEdges, greaterThan(lines + 200));

      // рёбра: выбранные видны так же, как в обычном виде, чужие не появились
      final (sel, selLines) = await paint(allEdges);
      expect(sel, greaterThan(500));
      expect(selLines, lines);
      final (selNormal, _) = await paint(allEdges, edges: true);
      expect((sel - selNormal).abs(), lessThan(selNormal * 0.1));

      // грани
      var faces = 0;
      for (var i = 0; i < body.nFaces; i++) {
        if ((await paint([pick(PickKind.face, i)])).$1 > 1000) faces++;
      }
      expect(faces, 3, reason: 'видно три грани коробки');

      // тяжёлая модель при вращении: то же на видеокарте
      int? gpu(List<ModelPick> picks) {
        final px = gpuRasterFaces(
          FaceKey(
            s,
            cam,
            size,
            1,
            picks,
            edges: const GpuEdgeStyle.onlySelected(BlueprintColors.selected),
          ),
        );
        return px == null ? null : count(px).$1;
      }

      final g = gpu(allEdges);
      if (g != null) {
        expect(g, greaterThan(500));
        expect(gpu(const []), 0);
      } else {
        // ignore: avoid_print
        print('нет видеокарты: ${GpuView.info}');
      }
    });
  }, skip: lib == null);
}
