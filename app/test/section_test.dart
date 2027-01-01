// Разрез модели: геометрия среза и управление. С настоящим ядром и снимками:
//   BLUESKETCH_LIB=/path/to/libbluesketch.so [SECTION_OUT=dir SECTION_FONT=file.ttf]
//   flutter test test/section_test.dart
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:bluesketch/agent/view_tool.dart';
import 'package:bluesketch/core/core_api.dart';
import 'package:bluesketch/core/ffi_core.dart';
import 'package:bluesketch/editor/editor_screen.dart';
import 'package:bluesketch/editor/section_panel.dart';
import 'package:bluesketch/model/model_view.dart';
import 'package:bluesketch/model/op_handles.dart';
import 'package:bluesketch/model/section.dart';
import 'package:bluesketch/state/app_settings.dart';
import 'package:bluesketch/state/editor_controller.dart';
import 'package:bluesketch/state/section_state.dart';
import 'package:bluesketch/theme/app_theme.dart';
import 'package:bluesketch/theme/palette.dart';
import 'package:bluesketch/widgets/glass.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'ffi_ui_test.dart' show settle;
import 'widget_test.dart' show button;

/// Сцена из одного или нескольких коробов; [hollow] — со сквозной полостью
/// внутри (вторая оболочка навыворот).
class BoxScene implements Scene {
  BoxScene(this.bodies);
  @override
  final List<BodyMesh> bodies;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

BodyMesh box(List<(List<double>, List<double>)> shells, {int id = 1}) {
  final pos = <double>[], nrm = <double>[], idx = <int>[], face = <int>[];
  final edge = <double>[];
  for (final (si, (lo, hi)) in shells.indexed) {
    for (var ax = 0; ax < 3; ax++) {
      for (var side = 0; side < 2; side++) {
        final a = (ax + 1) % 3, b = (ax + 2) % 3;
        final base = pos.length ~/ 3;
        for (final (i, j) in const [(0, 0), (1, 0), (1, 1), (0, 1)]) {
          final p = [0.0, 0.0, 0.0];
          p[ax] = side == 0 ? lo[ax] : hi[ax];
          p[a] = i == 0 ? lo[a] : hi[a];
          p[b] = j == 0 ? lo[b] : hi[b];
          pos.addAll(p);
          final n = [0.0, 0.0, 0.0];
          n[ax] = (side == 0) == (si == 0) ? -1 : 1;
          nrm.addAll(n);
        }
        final ccw = (side == 1) == (si == 0);
        idx.addAll([
          for (final k in ccw ? [0, 1, 2, 0, 2, 3] : [0, 2, 1, 0, 3, 2]) base + k,
        ]);
        face.addAll([si * 6 + ax * 2 + side, si * 6 + ax * 2 + side]);
        for (var k = 0; k < 4; k++) {
          edge
            ..addAll(pos.sublist((base + k) * 3, (base + k) * 3 + 3))
            ..addAll(pos.sublist((base + (k + 1) % 4) * 3, (base + (k + 1) % 4) * 3 + 3));
        }
      }
    }
  }
  return BodyMesh(
    bodyId: id,
    flags: BodyFlags.visible,
    colorRgba: 0xB0B8C4FF,
    positions: Float32List.fromList(pos),
    normals: Float32List.fromList(nrm),
    indices: Uint32List.fromList(idx),
    triFace: Int32List.fromList(face),
    edgePositions: Float32List.fromList(edge),
    segEdge: Int32List.fromList([for (var i = 0; i < edge.length ~/ 6; i++) i]),
    nFaces: shells.length * 6,
    nEdges: shells.length * 24,
    bboxMin: shells.first.$1,
    bboxMax: shells.first.$2,
  );
}

/// Площадь среза и объём по теореме о дивергенции: он верен, только если
/// остаток со срезом — замкнутая поверхность с верным обходом.
(double, double) measure(BodyMesh b) {
  var cap = 0.0, vol = 0.0;
  for (var t = 0; t < b.nTriangles; t++) {
    List<double> v(int j) {
      final i = b.indices[t * 3 + j] * 3;
      return [for (var k = 0; k < 3; k++) b.positions[i + k]];
    }

    final a = v(0), c = v(1), d = v(2);
    final e = [for (var k = 0; k < 3; k++) c[k] - a[k]];
    final f = [for (var k = 0; k < 3; k++) d[k] - a[k]];
    final n = [
      e[1] * f[2] - e[2] * f[1],
      e[2] * f[0] - e[0] * f[2],
      e[0] * f[1] - e[1] * f[0],
    ];
    vol += (a[0] * n[0] + a[1] * n[1] + a[2] * n[2]) / 6;
    if (b.triFace[t] < 0) {
      cap += math.sqrt(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]) / 2;
    }
  }
  return (cap, vol);
}

void main() {
  final solid = box([([0, 0, 0], [40, 20, 10])]);
  final hollow = box([
    ([0, 0, 0], [40, 20, 10]),
    ([5, 5, 2], [35, 15, 8]),
  ]);

  void check(BodyMesh b, SectionCut cut, double cap, double vol, String why) {
    final s = SectionScene(BoxScene([b]), cut);
    final (c, v) = measure(s.bodies.single);
    expect(c, closeTo(cap, 0.1), reason: '$why: срез');
    expect(v, closeTo(vol, 0.3), reason: '$why: объём');
  }

  test('плоскость: срез закрывает тело, полость видна', () {
    final x = SectionCut.plane([0, 0, 0], [1, 0, 0], offset: 12);
    check(solid, x, 200, 2400, 'X');
    check(hollow, x, 200 - 60, 2400 - 7 * 60, 'X с полостью');
    final back = SectionCut.plane([0, 0, 0], [1, 0, 0], offset: 12, flip: true);
    check(hollow, back, 140, 28 * 200 - 23 * 60, 'другая сторона');
    check(solid, SectionCut.plane([20, 10, 5], [1, 1, 0]), math.sqrt2 * 200, 4000, 'наискось');
    // плоскость по грани: ничего лишнего и ничего не пропало
    check(solid, SectionCut.plane([0, 0, 0], [0, 0, 1], offset: 10), 800, 8000, 'по верхней грани');
    check(solid, SectionCut.plane([0, 0, 0], [0, 0, 1]), 0, 0, 'по нижней грани');
    check(hollow, SectionCut.plane([0, 0, 0], [0, 0, 1], offset: 2), 800, 1600, 'по дну полости');
  });

  test('мимо тела: сетка та же самая', () {
    final s = SectionScene(BoxScene([solid]), SectionCut.plane([0, 0, 0], [1, 0, 0], offset: 50));
    expect(identical(s.bodies.single, solid), isTrue);
    final gone = SectionScene(BoxScene([solid]), SectionCut.plane([0, 0, 0], [1, 0, 0], offset: -5));
    expect(gone.bodies.single.nTriangles, 0);
    expect(gone.bodies.single.edgePositions, isEmpty);
  });

  SectionCut path(List<(double, double)> p, {bool closed = false, double offset = 0, bool flip = false}) =>
      SectionCut(origin: const [0, 0, 0], u: const [1, 0, 0], v: const [0, 1, 0], path: p, closed: closed, offset: offset, flip: flip);

  test('путь: ступенька, сдвиг, сторона', () {
    // справа от хода (ниже ломаной): y = 5 до x = 10, дальше y = 15
    const step = [(2.0, 5.0), (10.0, 5.0), (10.0, 15.0), (20.0, 15.0)];
    check(solid, path(step), (40 + 10) * 10, (10 * 15 + 30 * 5) * 10, 'ступенька');
    check(solid, path(step, flip: true), 500, 8000 - 3000, 'наоборот');
    // вправо: y = 3 до x = 12, дальше y = 13
    check(solid, path(step, offset: 2), 500, (12 * 17 + 28 * 7) * 10, 'сдвиг');
    // у стенки y = 5 за срезом сразу полость, у y = 15 — материал
    check(hollow, path(step), 500 - 10 * 6 - 5 * 6, 3000 - (5 * 10) * 6, 'полость');
  });

  test('замкнутый путь: окно и остаток внутри', () {
    final ring = [
      for (var i = 0; i < 48; i++) (20 + 6 * math.cos(i * math.pi / 24), 10 + 6 * math.sin(i * math.pi / 24)),
    ];
    final area = 24 * math.sin(math.pi / 24) * 36, per = 96 * 6 * math.sin(math.pi / 48);
    check(solid, path(ring, closed: true), per * 10, 8000 - area * 10, 'окно');
    check(solid, path(ring, closed: true, flip: true), per * 10, area * 10, 'внутри');
    // сдвиг внутрь за центр: вырезать больше нечего
    check(solid, path(ring, closed: true, offset: 8), 0, 8000, 'сжали в точку');
  });

  test('путь пересекает сам себя — без сбоев', () {
    final s = SectionScene(BoxScene([hollow]), path(const [(5, 5), (30, 15), (30, 5), (5, 15)]));
    final (c, v) = measure(s.bodies.single);
    expect(c > 0 && v > 0 && v < 8000, isTrue);
  });

  test('рёбра режутся вместе с гранями, номера граней сохраняются', () {
    final b = SectionScene(BoxScene([solid]), SectionCut.plane([0, 0, 0], [1, 0, 0], offset: 12)).bodies.single;
    for (var i = 0; i < b.edgePositions.length; i += 3) {
      expect(b.edgePositions[i], lessThanOrEqualTo(12));
    }
    expect(b.segEdge.where((e) => e < 0), isNotEmpty, reason: 'контур среза');
    expect(b.triFace.toSet(), {-1, 0, 2, 3, 4, 5}, reason: 'грань x = 40 снята');
    expect(b.segEdge.length * 6, b.edgePositions.length);
    expect(b.triColor!.length, b.nTriangles);
  });

  test('штриховка лежит на срезе', () {
    final s = SectionScene(BoxScene([hollow]), SectionCut.plane([0, 0, 0], [1, 0, 0], offset: 12));
    final h = s.hatch(8).single;
    expect(h.length, greaterThan(60));
    for (var i = 0; i < h.length; i += 6) {
      final y = (h[i + 1] + h[i + 4]) / 2, z = (h[i + 2] + h[i + 5]) / 2;
      expect(h[i], closeTo(12, 1e-3));
      expect(y > 5.01 && y < 14.99 && z > 2.01 && z < 7.99, isFalse, reason: 'не по полости');
      expect(y > -0.01 && y < 20.01 && z > -0.01 && z < 10.01, isTrue);
    }
  });

  test('путь собирается из соединённых линий до развилки', () {
    List<List<double>> l(double a, double b, double c, double d) => [[a, b, 0], [c, d, 0]];
    final curves = [
      (id: 1, pts: l(0, 0, 10, 0)),
      (id: 2, pts: l(20, 5, 10, 0)),
      (id: 3, pts: l(-5, 5, 0, 0)),
      (id: 4, pts: l(20, 5, 30, 5)),
      (id: 5, pts: l(20, 5, 20, 9)),
    ];
    final (p, closed) = sectionPath(curves, 1, SketchPlane.xy)!;
    expect(closed, isFalse);
    expect(p.length, 4);
    expect({p.first, p.last}, {(-5.0, 5.0), (20.0, 5.0)});
    final tri = [(id: 1, pts: l(0, 0, 9, 0)), (id: 2, pts: l(9, 0, 0, 9)), (id: 3, pts: l(0, 0, 0, 9))];
    expect(sectionPath(tri, 2, SketchPlane.xy)!.$2, isTrue);
    expect(sectionPath(tri, 7, SketchPlane.xy), isNull);
  });

  // ------------------------------------------------- настоящее ядро и окно

  final lib = Platform.environment['BLUESKETCH_LIB'];
  final out = Platform.environment['SECTION_OUT'];
  FfiCore? core;
  setUpAll(() async {
    if (lib == null) return;
    core = FfiCore.open(lib);
    await core!.init();
  });

  final bsk = File('../models/guitar-zipper-pull.bsk');
  testWidgets('модель из проекта: половины сходятся в целое', (t) async {
    final (doc, _) = (await t.runAsync(() => core!.openBuffer(bsk.readAsBytesSync())))!;
    final c = EditorController(core: core!, doc: doc, path: '${Directory.systemTemp.path}/sec_g.bsk');
    await settle(t, c);
    final s = c.scene!;
    var tris = 0;
    for (final b in s.bodies) {
      tris += b.nTriangles;
    }
    final (lo, hi) = SectionState.boundsOf(s);
    double vol(Scene s) => s.bodies.fold(0, (a, b) => a + measure(b).$2);
    final all = vol(s);
    final curve = [for (var i = 0; i <= 40; i++) (lo[0] + (hi[0] - lo[0]) * i / 40, math.sin(i / 4) * 4)];
    for (final (why, cut) in [
      for (var ax = 0; ax < 3; ax++)
        for (final k in [0.21, 0.5, 0.83])
          (
            'ось $ax, $k',
            (bool f) => SectionCut.plane(
              [0, 0, 0],
              [for (var i = 0; i < 3; i++) i == ax ? 1 : 0],
              offset: lo[ax] + (hi[ax] - lo[ax]) * k,
              flip: f,
            ),
          ),
      (
        'волна',
        (bool f) => SectionCut(origin: const [0, 0, 0], u: const [1, 0, 0], v: const [0, 1, 0], path: curve, flip: f),
      ),
    ]) {
      final w = Stopwatch()..start();
      final a = SectionScene(s, cut(false));
      final ms = w.elapsedMicroseconds / 1000;
      final b = SectionScene(s, cut(true));
      final v = (vol(a), vol(b));
      if (out != null) debugPrint('$why: $tris тр., ${ms.toStringAsFixed(1)} мс, $v из $all');
      expect(v.$1 + v.$2, closeTo(all, all * 0.002), reason: why);
      expect(v.$1 > 0 && v.$2 > 0, isTrue, reason: why);
    }
    c.dispose();
  }, skip: lib == null || !bsk.existsSync());

  for (final (name, size, bright) in const [
    ('wide', Size(1440, 900), Brightness.light),
    ('dark', Size(900, 800), Brightness.dark),
    ('phone', Size(412, 915), Brightness.light),
  ]) {
    testWidgets('окно разреза: $name', (t) async {
      if (!core!.has3d) return;
      t.view.physicalSize = size * 2;
      t.view.devicePixelRatio = 2;
      addTearDown(t.view.reset);
      if (out != null) {
        await t.runAsync(() async {
          Future<void> font(String family, String path) async =>
              (FontLoader(family)..addFont(Future.value(ByteData.sublistView(File(path).readAsBytesSync())))).load();
          final root = File(Platform.resolvedExecutable).parent.parent.parent.parent.path;
          await font('MaterialIcons', '$root/artifacts/material_fonts/MaterialIcons-Regular.otf');
          await font('packages/flutter_tabler_icons/tabler-icons', Platform.environment['SECTION_TABLER']!);
          await font('Shot', Platform.environment['SECTION_FONT']!);
          await font('FlutterTest', Platform.environment['SECTION_FONT']!);
        });
      }
      final c = EditorController(
        core: core!,
        doc: core!.newDocument(name: 'Корпус'),
        path: '${Directory.systemTemp.path}/sec_$name.bsk',
      )..startFirstSketch();
      // путь: ступенька и дуга
      c.session!
        ..addLine(const Vec2(-22, -6), const Vec2(-6, -6))
        ..addLine(const Vec2(-6, -6), const Vec2(-6, 4))
        ..addLine(const Vec2(-6, 4), const Vec2(20, 4))
        ..addCircle(const Vec2(18, -9), 4);
      c.acceptSketch(autoExtrude: false);
      await settle(t, c);
      final sk = c.lastSketchId;
      final doc = c.doc;
      Map<String, Object?> prim(String shape, List<double> at, Map<String, Object?> p) => {
        'shape': shape,
        'centered': true,
        'position': at,
        ...p,
      };
      doc
        ..addFeature(FeatureType.primitive, prim('box', [0, 0], {'width': '60 mm', 'length': '40 mm', 'height': '20 mm'}))
        ..addFeature(FeatureType.primitive, prim('sphere', [0, 0], {'diameter': '30 mm', 'operation': 'cut'}))
        ..addFeature(FeatureType.primitive, prim('cylinder', [20, 0], {'diameter': '10 mm', 'height': '20 mm', 'operation': 'cut'}));
      await settle(t, c);
      for (final f in c.timeline.features) {
        expect(f.status, isNot(FeatureStatus.error), reason: '${f.name}: ${f.message}');
      }
      c.mode = EditorMode.model;

      final pal = bright == Brightness.light ? GlassPalette.light : GlassPalette.dark;
      final th = buildTheme(pal);
      final key = GlobalKey();
      await t.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: out == null ? th : th.copyWith(textTheme: th.textTheme.apply(fontFamily: 'Shot')),
            home: GlassScope(
              palette: pal,
              child: EditorScreen(controller: c, settings: AppSettings.memory(), onClose: () {}, onExport: (_) {}),
            ),
          ),
        ),
      );
      await settle(t, c);
      Future<void> shot(String n) async {
        if (out == null) return;
        await settle(t, c);
        await settle(t, c);
        await t.runAsync(() async {
          final im = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: 1.5);
          final png = await im.toByteData(format: ui.ImageByteFormat.png);
          File('$out/${name}_$n.png').writeAsBytesSync(png!.buffer.asUint8List());
        });
      }

      ModelView view() => t.widget(find.byType(ModelView));
      final whole = c.scene!;
      final steps = c.timeline.features.length;
      await shot('0');
      await t.ensureVisible(button('Разрез').first);
      await settle(t, c);
      await t.tap(button('Разрез').first);
      await settle(t, c);
      expect(find.byType(SectionPanel), findsOneWidget);
      final r = t.getRect(find.byType(SectionPanel));
      expect(r.left >= 0 && r.right <= size.width && r.bottom <= size.height, isTrue);
      expect(c.section!.kind, SectionKind.x);
      expect(c.section!.offset, closeTo(0, 1e-9));
      expect(view().scene, isA<SectionScene>());
      await shot('x');

      // стрелка на модели: тянем на 40 точек по её ходу
      Offset grip(Offset Function(HandleShape) f) => t.getTopLeft(find.byType(ModelView)) +
          f(HandleShape(view().handles.single, view().camera.value, t.getSize(find.byType(ModelView))));
      final from = grip((s) => s.grip), dir = grip((s) => s.screenDir) - t.getTopLeft(find.byType(ModelView));
      final g = await t.startGesture(from);
      for (var i = 0; i < 4; i++) {
        await g.moveBy(dir * 10);
        await t.pump(const Duration(milliseconds: 30));
      }
      expect(c.sectionMoving, isTrue);
      final v = c.section!.offset;
      expect(v, greaterThan(1), reason: 'стрелка двигает разрез');
      await g.up();
      await settle(t, c);
      expect(c.section!.offset, closeTo(v, 1e-9));
      expect(c.sectionMoving, isFalse);
      // стрелка едет вместе с разрезом
      expect((grip((s) => s.grip) - from - dir * 40).distance, lessThan(3));

      // ввод: число, формула, неполное
      final field = find.descendant(of: find.byKey(const ValueKey('section-offset')), matching: find.byType(TextField));
      await t.enterText(field, '20 mm');
      await settle(t, c);
      expect(c.section!.offset, 20);
      await t.enterText(field, '20 mm +');
      await settle(t, c);
      expect(c.section!.offset, 20);
      expect(find.text('Не число'), findsOneWidget);
      await t.enterText(field, '-12,5');
      await settle(t, c);
      expect(c.section!.offset, closeTo(-12.5, 1e-9));
      expect(find.text('-12,5'), findsOneWidget, reason: 'набранное не переписываем');
      await t.drag(find.byKey(const ValueKey('section-slider')), const Offset(20, 0));
      await settle(t, c);
      expect(c.section!.offset, greaterThan(-12.5));
      final before = c.section!.flip;
      await t.tap(find.byKey(const ValueKey('section-flip')));
      await settle(t, c);
      expect(c.section!.flip, !before);

      // по грани: касание берёт верхнюю
      await t.tap(find.byKey(const ValueKey('section-face')));
      await settle(t, c);
      expect(c.sectionPick, SectionKind.face);
      Offset screen(List<double> p) {
        final box = t.getRect(find.byType(ModelView));
        final (x, y, _) = view().camera.value.project(p[0], p[1], p[2], box.size.center(Offset.zero));
        return box.topLeft + Offset(x, y);
      }

      c.stopSection();
      c.startSection(SectionKind.face);
      await settle(t, c);
      await t.tapAt(screen([-20, -15, 20]));
      await settle(t, c);
      expect(c.section?.kind, SectionKind.face);
      expect(c.section!.dir[2], closeTo(1, 1e-6));
      expect(c.section!.offset, closeTo(-10, 1e-6));
      await shot('face');

      // по пути: касание линии чертежа; чертёж под телом — смотрим снизу
      await t.tap(find.byKey(const ValueKey('section-path')));
      await settle(t, c);
      expect(c.sectionPick, SectionKind.path);
      c.pickSketch(SketchPick.curve(sk, c.sketches3d.single.curves.first.id));
      await settle(t, c);
      expect(c.section?.kind, SectionKind.path);
      expect(c.section!.base.path.length, 4);
      await shot('path');
      c.setSectionOffset(3);
      await shot('path3');
      final circle = c.sketches3d.single.curves.last.id;
      c.startSection(SectionKind.path);
      c.pickSketch(SketchPick.curve(sk, circle));
      expect(c.section!.base.closed, isTrue);
      await shot('circle');

      // агент
      final host = EditorViewHost.current!;
      host.setSection(SectionKind.z, offset: 8, flip: false);
      await settle(t, c);
      expect((host.section!.offset, host.section!.flip), (8, false));
      if (name == 'dark') {
        host.setDisplay(ModelDisplay.drawing);
        await shot('drawing');
      }

      await t.tap(find.byKey(const ValueKey('section-close')));
      await settle(t, c);
      expect(identical(view().scene, c.scene), isTrue);
      expect(find.byType(SectionPanel), findsNothing);
      // модель не тронута
      expect(identical(c.scene, whole), isTrue);
      expect(c.timeline.features.length, steps);
      expect(t.takeException(), isNull);
      c.dispose();
    }, skip: lib == null);
  }
}
