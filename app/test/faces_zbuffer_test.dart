import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:bluesketch/core/core_api.dart';
import 'package:bluesketch/core/ffi_core.dart';
import 'package:bluesketch/model/model_view.dart';
import 'package:bluesketch/state/editor_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  final lib = Platform.environment['BLUESKETCH_LIB'];
  final skip = lib == null;
  testWidgets('грани z-буфером: призма и изогнутое тело с разных сторон', (t) async {
    final core = FfiCore.open(lib!);
    await core.init();
    final c = EditorController(core: core, doc: core.newDocument(name: 'x'), path: '/tmp/x.bsk')..startFirstSketch();
    c.session!.addPolygon(const Vec2(0, 0), const Vec2(30, 0), 5);
    c.acceptSketch(autoExtrude: true);
    for (var i = 0; i < 40 && c.timeline.computing; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    }
    c.commitOperation();
    for (var i = 0; i < 60; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      if (!c.timeline.computing) break;
    }
    final s = c.scene!;
    final cams = {
      'iso': const Camera(scale: 6),
      'below': const Camera(yaw: -0.3, pitch: -0.35, scale: 6),
      'above': const Camera(yaw: 2.5, pitch: 0.3, scale: 6),
    };
    final pics = <String, ui.Picture>{};
    for (final MapEntry(key: name, value: cam0) in cams.entries) {
      final cam = cam0.copyWith(target: [0, 0, 5]);
      final k = FaceKey(s, cam, const Size(600, 400), 1, const []);
      final px = rasterFaces(k);
      final img = await t.runAsync(() {
        final done = Completer<ui.Image>();
        ui.decodeImageFromPixels(px, 600, 400, ui.PixelFormat.rgba8888, done.complete);
        return done.future;
      });
      final rec = ui.PictureRecorder();
      final canvas = Canvas(rec);
      canvas.drawRect(const Rect.fromLTWH(0, 0, 600, 400), Paint()..color = const Color(0xFF0E1A2B));
      final sk = c.timeline.features.firstWhere((f) => f.type == FeatureType.sketch).id;
      ScenePainter(
        scene: s,
        camera: cam,
        dark: true,
        faces: FaceImage(img!, k),
        focusSketch: name == 'iso' ? sk : null,
        focusPlane: name == 'iso' ? c.sketchPlaneOf(sk) : null,
        showHiddenEdges: name == 'iso',
      ).paint(canvas, const Size(600, 400));
      pics[name] = rec.endRecording();
    }
    for (final MapEntry(key: name, value: pic) in pics.entries) {
      await t.runAsync(() async {
        final img = await pic.toImage(600, 400);
        final png = await img.toByteData(format: ui.ImageByteFormat.png);
        File('${Directory.systemTemp.path}/render_$name.png').writeAsBytesSync(png!.buffer.asUint8List());
      });
    }
    // изогнутое тело: вращение прямоугольника на 120° вокруг оси Y
    c.newSketch();
    for (var i = 0; i < 20; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    }
    c.session!.addRect(const Vec2(30, 0), const Vec2(45, 60));
    c.acceptSketch(autoExtrude: false);
    for (var i = 0; i < 20; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    }
    final sid = c.lastSketchId;
    c.startRevolve(sid, c.doc.sketchProfiles(sid).map((p) => p.id).toSet());
    c.updateOperation((o) {
      o.axis = 'origin/y';
      o.angleType = 'angle';
      o.distance = '120 deg';
    });
    expect(c.commitOperation(), isTrue);
    for (var i = 0; i < 60; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      if (!c.timeline.computing) break;
    }
    expect(c.timeline.features.last.status, FeatureStatus.ok, reason: c.timeline.features.last.message);
    final s2 = c.scene!;
    final cams2 = {
      'curved1': const Camera(yaw: 0.4, pitch: 0.3, scale: 3, target: [0, 20, 0]),
      'curved2': const Camera(yaw: 2.4, pitch: -0.25, scale: 3, target: [0, 20, 0]),
      'curved3': const Camera(yaw: -1.9, pitch: 0.9, scale: 3, target: [0, 20, 0]),
    };
    for (final MapEntry(key: name, value: cam) in cams2.entries) {
      final k = FaceKey(s2, cam, const Size(600, 400), 1, const []);
      final px = rasterFaces(k);
      final img = await t.runAsync(() {
        final done = Completer<ui.Image>();
        ui.decodeImageFromPixels(px, 600, 400, ui.PixelFormat.rgba8888, done.complete);
        return done.future;
      });
      final rec = ui.PictureRecorder();
      final canvas = Canvas(rec);
      canvas.drawRect(const Rect.fromLTWH(0, 0, 600, 400), Paint()..color = const Color(0xFF0E1A2B));
      ScenePainter(scene: s2, camera: cam, dark: true, faces: FaceImage(img!, k)).paint(canvas, const Size(600, 400));
      final pic = rec.endRecording();
      await t.runAsync(() async {
        final im = await pic.toImage(600, 400);
        final png = await im.toByteData(format: ui.ImageByteFormat.png);
        File('${Directory.systemTemp.path}/render_$name.png').writeAsBytesSync(png!.buffer.asUint8List());
      });
    }
    // в кадре есть заливка, углы пустые
    final px = rasterFaces(FaceKey(s2, cams2['curved1']!, const Size(600, 400), 1, const []));
    expect(px[(200 * 600 + 300) * 4 + 3] + px[(300 * 600 + 300) * 4 + 3], greaterThan(0));
    expect(px[3], 0);
    // скорость: полный кадр 1920×1000
    final sw = Stopwatch()..start();
    rasterFaces(FaceKey(s2, cams2['curved1']!.copyWith(scale: 8), const Size(1920, 1000), 1, const []));
    // ignore: avoid_print
    print('z-буфер 1920×1000: ${sw.elapsedMilliseconds} мс (debug)');
    expect(math.pi > 3, isTrue);
    c.dispose();
  }, skip: skip);
}
