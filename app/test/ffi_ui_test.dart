import 'dart:math' as math;
// Редактор поверх настоящего ядра. Запуск:
//   BLUESKETCH_LIB=/path/to/libbluesketch.so flutter test test/ffi_ui_test.dart
import 'dart:io';

import 'package:bluesketch/canvas/sketch_canvas.dart';
import 'package:bluesketch/core/core_api.dart';
import 'package:bluesketch/core/ffi_core.dart';
import 'package:bluesketch/model/model_view.dart';
import 'package:bluesketch/editor/commands.dart';
import 'package:bluesketch/drawing/drawing_screen.dart';
import 'package:bluesketch/drawing/drawing_sheet.dart';
import 'package:bluesketch/export/save_file.dart';

import 'dart:ui' as ui;

import 'package:bluesketch/theme/app_theme.dart';
import 'package:bluesketch/theme/palette.dart';
import 'package:bluesketch/widgets/glass.dart';
import 'package:bluesketch/state/app_settings.dart';
import 'package:bluesketch/state/editor_controller.dart';
import 'package:flutter/services.dart';
import 'package:bluesketch/export/model_thumbnail.dart';
import 'package:bluesketch/app.dart';
import 'package:bluesketch/core/disk_store.dart';
import 'package:bluesketch/editor/editor_screen.dart';
import 'package:bluesketch/projects/project_library.dart';
import 'package:bluesketch/projects/project_route.dart';
import 'package:bluesketch/projects/card_actions.dart';
import 'package:bluesketch/model/op_handles.dart';
import 'package:bluesketch/projects/projects_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'widget_test.dart' show button, host;

/// Ждём фоновый пересчёт ядра (события приходят в реальном времени),
/// затем досчитываем анимации.
Future<void> settle(WidgetTester t, EditorController c) async {
  for (var i = 0; i < 60; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await t.pump(const Duration(milliseconds: 50));
    if (!c.timeline.computing) break;
  }
  await t.pumpAndSettle();
}

void main() {
  // листы в тестах — по ГОСТ, как до выбора стандарта
  DrawingOptions.localeOverride = const Locale('ru');
  final lib = Platform.environment['BLUESKETCH_LIB'];
  final skip = lib == null;
  FfiCore? core;

  setUpAll(() async {
    if (lib == null) return;
    core = FfiCore.open(lib);
    await core!.init(); // колбэк событий
  });

  EditorController editor() {
    final doc = core!.newDocument(name: 'Тест');
    return EditorController(
      core: core!,
      doc: doc,
      path: '${Directory.systemTemp.path}/ffi_ui.bsk',
    )..startFirstSketch();
  }

  testWidgets(
    'использованный чертёж остаётся: его области в списках операции',
    (t) async {
      final c = editor();
      if (!core!.has3d) return;
      c.session!.addRect(const Vec2(0, 0), const Vec2(40, 20));
      c.setTool(SketchTool.select);
      await settle(t, c);
      final prof = c.profiles.first.id;
      c.acceptSketch(autoExtrude: false);
      await settle(t, c);
      final sk = c.lastSketchId;
      c.startExtrude(sk, {prof});
      c.updateOperation((o) => o.distance = '10 mm');
      expect(c.commitOperation(), isTrue);
      await settle(t, c);
      expect(c.usedSketches, contains(sk));

      // новое выдавливание без контура: чертёж виден и его область доступна
      c.startExtrude(0, {});
      await t.pump();
      final regions = c.sketchRegions;
      expect(regions.map((r) => r.$1.id), contains(sk));
      expect(
        c.pickableSketches.map((s) => s.sketchId),
        contains(sk),
        reason: 'использованный чертёж выбирается',
      );
      c.pickOperationRegion(
        sk,
        regions.firstWhere((r) => r.$1.id == sk).$2.first.id,
      );
      expect(c.operation!.sketchId, sk);
      expect(c.operation!.profiles, hasLength(1));
      c.cancelOperation();
      c.dispose();
    },
    skip: skip,
  );

  testWidgets(
    'стрелки операций: выдавливание и перемещение, привязка к вершинам',
    (t) async {
      final c = editor();
      if (!core!.has3d) return;
      c.session!.addRect(const Vec2(0, 0), const Vec2(40, 20));
      c.setTool(SketchTool.select);
      await settle(t, c);
      final prof = c.profiles.first.id;
      c.acceptSketch(autoExtrude: false);
      await settle(t, c);
      final sk = c.lastSketchId;
      c.startExtrude(sk, {prof});
      c.updateOperation((o) => o.distance = '10 mm');
      var h = c.opHandles.single;
      expect(h.kind, HandleKind.linear);
      expect(h.origin[0], closeTo(20, 1e-6));
      expect(h.origin[1], closeTo(10, 1e-6));
      expect(h.dir, [0, 0, 1]);
      expect(h.value, closeTo(10, 1e-9));
      c.dragHandle(h, 25, true);
      expect(c.operation!.distance, '25.0 mm');
      expect(c.commitOperation(), isTrue);
      await settle(t, c);

      // второе выдавливание того же чертежа: протяжка прилипает к высоте 25
      c.startExtrude(sk, {prof});
      await t.pump();
      expect(c.handleSnapValues('distance'), containsAll([0.0, 25.0]));
      c.cancelOperation();

      // перемещение: три стрелки X, Y, Z своими цветами
      final body = c.scene!.bodies.first;
      c.startMove();
      c.pickInModel(
        ModelPick(PickKind.body, body.bodyId, 0, 0, 'body:${body.bodyId}'),
      );
      final hs = c.opHandles;
      expect(hs.map((x) => x.color), [
        HandleColors.x,
        HandleColors.y,
        HandleColors.z,
      ]);
      c.dragHandle(hs[1], 7.5, true);
      expect(c.operation!.translate[1], '7.5 mm');
      c.cancelOperation();
      c.dispose();
    },
    skip: skip,
  );

  testWidgets('функции: extrude angle_z и паттерн angle_x', (t) async {
    final c = editor();
    if (!core!.has3d) return;
    c.session!.addRect(const Vec2(0, 0), const Vec2(40, 20));
    c.setTool(SketchTool.select);
    await settle(t, c);
    final prof = c.profiles.first.id;
    c.acceptSketch(autoExtrude: false);
    await settle(t, c);
    // выдавливание с функцией: поворот тела на 90° вокруг локальной Z
    // (нормали контура) — габариты X/Y меняются местами (40×20 → 20×40)
    c.startExtrude(c.lastSketchId, {prof});
    c.updateOperation((o) {
      o.distance = '10 mm';
      o.fnFns['angle_z'] = '90 deg';
    });
    expect(c.commitOperation(), isTrue);
    await settle(t, c);
    final body = c.scene!.bodies.single;
    double ext(int i) => body.bboxMax[i] - body.bboxMin[i];
    expect(ext(0), closeTo(20, 0.5));
    expect(ext(1), closeTo(40, 0.5));
    expect(ext(2), closeTo(10, 0.5));

    // линейный паттерн тел с функцией angle_x: копии повёрнуты вокруг X —
    // высота копии (Z) становится её глубиной (Y), и наоборот.
    final src = c.scene!.bodies.first;
    c.startBodyOp(FeatureType.patternLinear);
    c.pickInModel(
      ModelPick(PickKind.body, src.bodyId, 0, 0, 'body:${src.bodyId}'),
    );
    c.updateOperation((o) {
      o.axis = 'origin/x';
      o.count = '2';
      o.spacing = '60 mm';
      o.patFns['angle_x'] = '90 deg';
    });
    expect(c.commitOperation(), isTrue);
    await settle(t, c);
    expect(c.scene!.bodies.length, greaterThanOrEqualTo(2));
    // у повёрнутой копии протяжённость по Y и Z — поменянные местами
    final copy = c.scene!.bodies.firstWhere(
      (b) => b.bodyId != src.bodyId,
      orElse: () => c.scene!.bodies.last,
    );
    double cext(int i) => copy.bboxMax[i] - copy.bboxMin[i];
    expect(cext(1), closeTo(ext(2), 1.0));
    expect(cext(2), closeTo(ext(1), 1.0));
    c.dispose();
  }, skip: skip);

  testWidgets('чертёжный паттерн: angle_x сплющивает копию в плоскости', (
    t,
  ) async {
    final c = editor();
    if (!core!.has3d) return;
    final ids = c.session!.addRect(const Vec2(0, 0), const Vec2(40, 20));
    c.setTool(SketchTool.select);
    await settle(t, c);
    final before = c.sketch.entities
        .where((e) => e.type == SkEntityType.line)
        .length;
    c.selection.addAll(ids);
    c.startArray('grid');
    expect(c.arrayEdit, isNotNull);
    c.updateArray((a) {
      a.n1 = 2;
      a.n2 = 1;
      a.len1 = 60;
      a.functions['angle_x'] = '60 deg';
    });
    await settle(t, c);
    c.finishArray();
    await settle(t, c);
    // оригинал + копия; копия повёрнута вокруг локальной X на 90° —
    // в плоскости чертежа это проекция: её точки лежат на одной линии
    final lines = c.sketch.entities
        .where((e) => e.type == SkEntityType.line)
        .toList();
    expect(lines.length, before + 4); // оси не копируются, только прямоугольник
    final copyPts = [
      for (final e in lines.skip(lines.length - 4)) ...[e.p0, e.p1],
    ];
    final ys = copyPts.map((p) => p.y).toList();
    // сплющена вокруг локальной X на 60°: высота заметно меньше исходных 20 (решатель может чуть увести свободную копию)
    expect(
      ys.reduce((a, b) => a > b ? a : b) - ys.reduce((a, b) => a < b ? a : b),
      lessThan(19.0),
    );
    c.dispose();
  }, skip: skip);

  testWidgets(
    'фоновые линии модели: привязка, ограничение и размер к проекции',
    (t) async {
      final c = editor();
      if (!core!.has3d) return;
      c.session!.addRect(const Vec2(0, 0), const Vec2(40, 20));
      c.setTool(SketchTool.select);
      await settle(t, c);
      final prof = c.profiles.first.id;
      c.acceptSketch(autoExtrude: false);
      await settle(t, c);
      c.startExtrude(c.lastSketchId, {prof});
      c.updateOperation((o) => o.distance = '10 mm');
      expect(c.commitOperation(), isTrue);
      await settle(t, c);

      // новый чертёж на той же плоскости: рёбра бруска — фоновые линии
      c.newSketch();
      await settle(t, c);
      expect(c.sketchRefs.edges, isNotEmpty);
      final before = c.sketch.entities
          .where((e) => e.external && e.id > 0)
          .length;

      // отрезок от угла бруска: конец привязан к проекции угла
      c.setTool(SketchTool.line);
      c.place(const Vec2(40.2, 20.1), 0.5);
      c.place(const Vec2(60, 30), 0.5);
      c.escape();
      final ext = c.sketch.entities
          .where((e) => e.external && e.id > 0)
          .toList();
      expect(
        ext.length,
        greaterThan(before),
        reason: 'ребро спроецировано при привязке',
      );
      final line = c.sketch.curves.where((e) => !e.external).last;
      final start = c.sketch.entity(line.pts[0])!;
      expect(
        start.p0.distanceTo(const Vec2(40, 20)),
        lessThan(1e-6),
        reason: 'конец стоит в углу',
      );

      // размер инструментом «Размер» от фоновой линии (левое ребро x = 0)
      // до конца отрезка
      c.setTool(SketchTool.dimension);
      final n0 = c.sketch.constraints.length;
      c.tapSelect(const Vec2(0, 10), 0.5);
      c.tapSelect(const Vec2(60, 30), 0.5);
      expect(
        c.sketch.constraints.length,
        greaterThan(n0),
        reason: 'размер от проекции',
      );

      // точка проекции (конец ребра): переносится только её ограничение
      {
        final sn = c.session!.snapshot;
        final cid = sn.constraints
            .firstWhere(
              (k) =>
                  k.type == SkConstraintType.coincident &&
                  k.refs.contains(line.pts[0]),
            )
            .refs
            .firstWhere((r) => r != line.pts[0]);
        final free = c.session!.addLine(const Vec2(-60, 0), const Vec2(-50, 0));
        await settle(t, c);
        final freePt = c.session!.snapshot.entity(free)!.pts[0];
        c.setTool(SketchTool.select);
        c.selection
          ..clear()
          ..add(cid);
        c.startReplaceRefs();
        c.tapSelect(const Vec2(-60, 0), 0.3);
        final sn2 = c.session!.snapshot;
        expect(
          sn2.entity(cid),
          isNotNull,
          reason: 'проекция остаётся: ${c.message}',
        );
        expect(
          sn2
              .entity(sn2.entity(line.id)!.pts[0])!
              .p0
              .distanceTo(sn2.entity(freePt)!.p0),
          lessThan(1e-6),
        );
        c.session!.undo();
        await settle(t, c);
      }

      // меню проекции: «Перенести зависимое…» — проекция ребра с углом,
      // к которому привязан отрезок, меняется на другой отрезок
      final snap0 = c.session!.snapshot;
      final cornerId = snap0.constraints
          .firstWhere(
            (k) =>
                k.type == SkConstraintType.coincident &&
                k.refs.contains(line.pts[0]),
          )
          .refs
          .firstWhere((r) => r != line.pts[0]);
      final edge = snap0.entities.firstWhere(
        (e) => e.external && e.isCurve && e.pts.contains(cornerId),
      );
      final other = c.session!.addLine(
        const Vec2(-30, -30),
        const Vec2(-10, -30),
      );
      await settle(t, c);
      c.setTool(SketchTool.select);
      c.selection
        ..clear()
        ..add(edge.id);
      expect(c.selectedProjections, [edge.id]);
      c.startReplaceRefs();
      expect(c.hint, contains('перенести'));
      c.tapSelect(const Vec2(-20, -30), 0.5);
      expect(c.replacingFrom, isNull);
      final snap1 = c.session!.snapshot;
      expect(
        snap1.entity(edge.id),
        isNull,
        reason: 'проекция удалена: ${c.message}',
      );
      final ends = snap1.entity(other)!.pts.map((p) => snap1.entity(p)!.p0);
      final moved = snap1.entity(snap1.entity(line.id)!.pts[0])!.p0;
      expect(
        ends.any((e) => e.distanceTo(moved) < 1e-6),
        isTrue,
        reason: 'конец ушёл к новой опоре',
      );

      // «Сделать обычной»: проекция-кривая становится обычной геометрией
      final curve = c.session!.snapshot.entities.firstWhere(
        (e) => e.external && e.isCurve && e.id > 0,
      );
      c.selection
        ..clear()
        ..add(curve.id);
      c.unexternalSelection();
      expect(c.session!.snapshot.entity(curve.id)?.external, isFalse);
      c.dispose();
    },
    skip: skip,
  );

  testWidgets('пунктирные проекции: касание, 2/3/4 касания, области (0.29)', (
    t,
  ) async {
    final c = editor();
    if (!core!.has3d) return;
    c.session!.addRect(const Vec2(0, 0), const Vec2(40, 20));
    c.setTool(SketchTool.select);
    await settle(t, c);
    final prof = c.profiles.first.id;
    c.acceptSketch(autoExtrude: false);
    await settle(t, c);
    c.startExtrude(c.lastSketchId, {prof});
    c.updateOperation((o) => o.distance = '10 mm');
    expect(c.commitOperation(), isTrue);
    await settle(t, c);

    c.newSketch();
    await settle(t, c);
    // верхние и нижние рёбра бруска совпадают в плане: пунктиром — по одному
    expect(c.dashedRefEdges.length, 4);
    expect(c.profiles, isEmpty);

    // касание по пунктиру: пунктирная проекция, выделена, областей нет
    c.tapSelect(const Vec2(20, 0), 0.5);
    final bottom = c.selection.single;
    final e0 = c.sketch.entity(bottom)!;
    expect(e0.projection && e0.passive, isTrue);
    expect(
      c.dashedRefEdges.length,
      3,
      reason: 'спроецированное ребро не рисуется фоном',
    );
    expect(c.profiles, isEmpty);

    // двойное: через паузу — сплошная
    expect(c.dashedTap(const Vec2(20, 0), 0.5, 2), isTrue);
    expect(c.sketch.entity(bottom)!.passive, isTrue);
    await t.pump(const Duration(milliseconds: 400));
    expect(c.sketch.entity(bottom)!.passive, isFalse);
    expect(c.sketch.entity(bottom)!.external, isTrue);

    // касание по другому ребру, затем тройное — путь из пунктира
    c.tapSelect(const Vec2(40, 10), 0.5);
    final right = c.selection.single;
    expect(c.dashedTap(const Vec2(40, 10), 0.5, 2), isTrue);
    expect(c.dashedTap(const Vec2(40, 10), 0.5, 3), isTrue);
    await t.pump(const Duration(milliseconds: 400));
    expect(
      c.sketch.entity(right)!.passive,
      isTrue,
      reason: 'тройное не делает сплошной',
    );
    // путь: правое, верхнее, левое (нижнее уже сплошное — путь обрывается)
    expect(c.selectedPassive.length, 3);
    expect(c.dashedRefEdges, isEmpty);

    // четыре касания — все выделенные пунктирные становятся сплошными
    expect(c.dashedTap(const Vec2(40, 10), 0.5, 4), isTrue);
    expect(c.selectedPassive, isEmpty);
    expect(
      c.sketch.entities
          .where((e) => e.projection && e.isCurve && !e.passive)
          .length,
      4,
    );
    expect(c.profiles.length, 1, reason: 'сплошные проекции замыкают область');

    c.dispose();
  }, skip: skip);

  test('стрелка: протяжка на экране в значение', () {
    const h = OpHandle(
      id: 'd',
      kind: HandleKind.linear,
      origin: [0, 0, 0],
      dir: [0, 0, 1],
      value: 10,
    );
    final cam = Camera(yaw: 0, pitch: 0, scale: 2, target: const [0, 0, 0]);
    const size = Size(400, 400);
    // спереди: +Z вверх по экрану, 2 px на мм
    final v = HandleShape.drag(
      h,
      cam,
      size,
      const Offset(200, 180),
      const Offset(200, 160),
      10,
    );
    expect(v, closeTo(20, 1e-9));
    const r = OpHandle(
      id: 'a',
      kind: HandleKind.rotary,
      origin: [0, 0, 0],
      dir: [0, 1, 0],
      ref: [1, 0, 0],
      radius: 50,
      value: 0,
    );
    expect(
      r.valueOf(const [0, 0, -50], near: 0).abs(),
      closeTo(math.pi / 2, 1e-9),
    );
    // стрелка видна и при малом значении: ручка не ближе 36 px от основания
    const tiny = OpHandle(
      id: 'd',
      kind: HandleKind.linear,
      origin: [0, 0, 0],
      dir: [0, 0, 1],
      value: 1,
    );
    final ts = HandleShape(tiny, cam, size);
    expect((ts.grip - ts.base).distance, closeTo(36, 1e-9));
    expect(ts.hit(ts.grip), isTrue);
  });

  test(
    'перетаскивание отрезка: конец примагничивается и получает совпадение',
    () {
      final c = editor();
      final s = c.session!;
      final l1 = s.addLine(const Vec2(0, 0), const Vec2(10, 0));
      final l2 = s.addLine(const Vec2(20, 5), const Vec2(30, 5));
      c.setTool(SketchTool.select);
      expect(c.dragBegin(const Vec2(25, 5), 0.5), isTrue);
      c.dragMove(const Vec2(20, 2), radius: 1);
      c.dragMove(const Vec2(15.3, 0.2), radius: 1);
      expect(
        c.snap.isNone,
        isFalse,
        reason: 'начало отрезка рядом с концом другого',
      );
      c.dragEnd();
      final snap = c.sketch;
      final a = snap.entity(snap.entity(l1)!.pts[1])!,
          b = snap.entity(snap.entity(l2)!.pts[0])!;
      expect(a.p0.distanceTo(b.p0), lessThan(1e-6));
      expect(
        snap.constraints.any((k) => k.type == SkConstraintType.coincident) ||
            a.merged ||
            b.merged,
        isTrue,
        reason: 'привязка стала ограничением',
      );
      c.dispose();
    },
    skip: skip,
  );

  testWidgets('прямоугольник касаниями, размер, принять, вернуться, undo', (
    t,
  ) async {
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final c = editor();
    final s = AppSettings.memory();
    await t.pumpWidget(host(c, s));
    await t.pumpAndSettle();
    expect(c.sketch.entity(kSkOrigin), isNotNull);
    c.setTool(SketchTool.rect2pt);
    final center = t.getCenter(find.byType(SketchCanvas));
    await t.tapAt(center - const Offset(100, 60));
    await t.pump(const Duration(milliseconds: 400));
    await t.tapAt(center + const Offset(120, 80));
    await t.pumpAndSettle();
    expect(c.sketch.curves.length, 4);
    expect(c.profiles, hasLength(1));
    final before = c.sketch.dof;
    final bottom = c.sketch.curves.first.id;
    c.session!.addDimension(SkConstraintType.distance, [
      bottom,
    ], label: const Vec2(0, -10));
    expect(c.session!.snapshot.dof, lessThan(before));
    await t.tap(button('Принять чертёж').first);
    await settle(t, c);
    expect(c.mode, EditorMode.model, reason: 'message: ${c.message}');
    if (core!.has3d) {
      expect(
        c.operation,
        isNotNull,
        reason: 'автозапуск выдавливания на первом чертеже',
      );
      await settle(t, c);
      expect(
        c.scene!.bodies.where((b) => b.flags & BodyFlags.preview != 0),
        hasLength(1),
        reason: 'предпросмотр тела',
      );
      c.updateOperation((op) => op.distance = '25 mm');
      await settle(t, c);
      final pv = c.scene!.bodies.firstWhere(
        (b) => b.flags & BodyFlags.preview != 0,
      );
      expect(pv.bboxMax[2] - pv.bboxMin[2], closeTo(25, 0.5));
      await t.tap(button('Готово').first);
      await settle(t, c);
      expect(c.message, isNull);
      expect(c.timeline.features.last.type, FeatureType.extrude);
      expect(c.bodyCount, 1);
      expect(c.timeline.features.last.status, FeatureStatus.ok);
    } else {
      expect(
        c.operation,
        isNull,
        reason: 'без 3D-модуля выдавливание не запускается',
      );
      expect(c.timeline.features, hasLength(1));
    }
    c.toSketch();
    await settle(t, c);
    expect(c.mode, EditorMode.sketch);
    expect(c.sketch.curves.length, 4);
    c.undo(); // undo сессии: размер исчез
    await settle(t, c);
    c.dispose();
  }, skip: skip);

  for (final size in const [Size(1280, 800), Size(360, 720), Size(768, 1024)]) {
    for (final mode in EditorMode.values) {
      testWidgets('раскладка $size ${mode.name} на настоящем ядре', (t) async {
        t.view.physicalSize = size;
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final c = editor();
        c.session!.addRect(const Vec2(0, 0), const Vec2(40, 20));
        c.session!.addCircle(const Vec2(20, 10), 5);
        if (mode == EditorMode.model) c.acceptSketch(autoExtrude: true);
        await t.pumpWidget(host(c, AppSettings.memory()));
        await settle(t, c);
        expect(c.mode, mode);
        if (mode == EditorMode.model) expect(c.scene?.sketches, isNotEmpty);
        c.dispose();
      }, skip: skip);
    }
  }

  testWidgets('вращение, скругление по касанию ребра, фаска', (t) async {
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final c = editor();
    if (!core!.has3d) return;
    final sk = c.session!;
    sk.addRect(const Vec2(0, 0), const Vec2(40, 20));
    c.acceptSketch(autoExtrude: true);
    await t.pumpWidget(host(c, AppSettings.memory()));
    c.commitOperation();
    await settle(t, c);
    expect(c.bodyCount, 1);

    // касание по ребру в 3D-виде через hit-test
    final view = t.state<ModelViewState>(find.byType(ModelView));
    final scene = c.scene!;
    final body = scene.bodies.first;
    final e = body.edgePositions;
    final size = t.getSize(find.byType(ModelView));
    final cam = c.scene == null ? Camera.iso : view.widget.camera.value;
    // ищем видимое ребро: середина каждого отрезка
    ModelPick? edgePick;
    for (var s = 0; s * 6 + 5 < e.length && edgePick == null; s++) {
      final (ax, ay, _) = cam.project(
        e[s * 6],
        e[s * 6 + 1],
        e[s * 6 + 2],
        size.center(Offset.zero),
      );
      final (bx, by, _) = cam.project(
        e[s * 6 + 3],
        e[s * 6 + 4],
        e[s * 6 + 5],
        size.center(Offset.zero),
      );
      final hit = hitTestScene(
        scene,
        cam,
        size,
        Offset((ax + bx) / 2, (ay + by) / 2),
        faces: false,
      );
      if (hit != null && hit.kind == PickKind.edge) edgePick = hit;
    }
    expect(edgePick, isNotNull);
    expect(edgePick!.ref, startsWith('edge:'));

    // касание по грани: выбирается плоская грань, чертёж на ней
    final s3 =
        c.scene!; // до скругления: см. замечание ядру про грани после fillet
    final bb = s3.bodies.first;
    final mid = [
      (bb.bboxMin[0] + bb.bboxMax[0]) / 2,
      (bb.bboxMin[1] + bb.bboxMax[1]) / 2,
      bb.bboxMax[2],
    ];
    final (fx, fy, _) = cam.project(
      mid[0],
      mid[1],
      mid[2],
      size.center(Offset.zero),
    );
    final facePick = hitTestScene(s3, cam, size, Offset(fx, fy), edges: false);
    expect(facePick?.kind, PickKind.face);
    c.pickInModel(facePick);
    expect(c.pickedPlanarFace, isNotNull);
    c.newSketch(plane: facePick!.ref);
    await settle(t, c);
    expect(c.message, isNull);
    expect(c.session!.plane.origin[2], closeTo(bb.bboxMax[2], 1e-6));
    c.session!.addCircle(const Vec2(10, 10), 3);
    c.acceptSketch(autoExtrude: false);
    await settle(t, c);
    c.pickInModel(null);
    c.startEdgeOp(FeatureType.fillet);
    expect(c.operation!.ready, isFalse);
    c.pickInModel(edgePick);
    expect(c.operation!.edges, hasLength(1));
    c.updateOperation((o) => o.distance = '2 mm');
    await settle(t, c);
    expect(c.commitOperation(), isTrue);
    await settle(t, c);
    expect(c.timeline.features.last.type, FeatureType.fillet);
    expect(
      c.timeline.features.last.status,
      FeatureStatus.ok,
      reason: '${c.timeline.features.last.message}',
    );
    expect(c.scene!.bodies.first.nFaces, greaterThan(6));

    // фаска на другом ребре
    final s2 = c.scene!;
    c.startEdgeOp(FeatureType.chamfer);
    c.pickInModel(
      ModelPick(PickKind.edge, s2.bodies.first.bodyId, 0, 0, s2.edgeRef(0, 0)),
    );
    expect(c.commitOperation(), isTrue);
    await settle(t, c);
    expect(c.timeline.features.last.type, FeatureType.chamfer);
    expect(
      c.timeline.features.last.status,
      isNot(FeatureStatus.error),
      reason: '${c.timeline.features.last.message}',
    );

    // картинка для глаз: /tmp/bluesketch_3d.png (отсечение задних граней)
    await t.runAsync(() async {
      final rec = ui.PictureRecorder();
      final sc = c.scene!;
      final cv = Canvas(rec);
      cv.drawColor(const Color(0xFF1B2A44), BlendMode.src);
      ScenePainter(
        scene: sc,
        camera: const Camera(scale: 8, target: [10, 10, 5]),
        dark: true,
        picks: [
          ModelPick(
            PickKind.face,
            sc.bodies.first.bodyId,
            0,
            0,
            sc.faceRef(0, 0),
          ),
        ],
      ).paint(cv, const Size(600, 450));
      final img = await rec.endRecording().toImage(600, 450);
      final png = await img.toByteData(format: ui.ImageByteFormat.png);
      await File('/tmp/bluesketch_3d.png')
          .writeAsBytes(png!.buffer.asUint8List());
    });
    // под большим углом (почти вдоль верхней грани): /tmp/bluesketch_3d_low.png
    await t.runAsync(() async {
      final rec = ui.PictureRecorder();
      final cv = Canvas(rec);
      cv.drawColor(const Color(0xFF1B2A44), BlendMode.src);
      ScenePainter(
        scene: c.scene!,
        camera: const Camera(
          yaw: -0.5,
          pitch: 0.08,
          scale: 8,
          target: [10, 10, 5],
        ),
        dark: true,
      ).paint(cv, const Size(600, 450));
      final img = await rec.endRecording().toImage(600, 450);
      final png = await img.toByteData(format: ui.ImageByteFormat.png);
      await File('/tmp/bluesketch_3d_low.png')
          .writeAsBytes(png!.buffer.asUint8List());
    });
    // чертёж на плоской грани после скругления и фаски
    final s4 = c.scene!;
    final b4 = s4.bodies.indexWhere((b) => b.flags & BodyFlags.preview == 0);
    var planar = -1;
    for (var f = 0; f < s4.bodies[b4].nFaces && planar < 0; f++) {
      if (s4.faceInfo(b4, f).planar) planar = f;
    }
    c.newSketch(plane: s4.faceRef(b4, planar));
    await settle(t, c);
    expect(c.message, isNull);
    expect(c.session, isNotNull);
    c.acceptSketch(autoExtrude: false);
    await settle(t, c);

    // вращение: новый чертёж, прямоугольник в стороне от оси Y
    c.newSketch();
    await settle(t, c);
    c.session!.addRect(const Vec2(60, 0), const Vec2(70, 10));
    c.acceptSketch(autoExtrude: false);
    await settle(t, c);
    final sketchId = c.lastSketchId;
    c.startRevolve(
      sketchId,
      c.doc.sketchProfiles(sketchId).map((p) => p.id).toSet(),
    );
    final op = c.operation!;
    expect(
      c.revolveAxes(sketchId).map((a) => a.ref),
      containsAll(['origin/x', 'origin/y']),
    );
    // в режиме «Контур» оси не мешают выбору областей
    expect(c.axisCandidates, isEmpty);
    c.updateOperation((o) => o.pickTarget = 'axis');
    // ось — касанием линии в 3D: кандидаты — оси и отрезки чертежа
    final cand = c.axisCandidates;
    expect(cand.map((l) => l.ref), containsAll(['origin/x', 'origin/y']));
    expect(
      cand.where((l) => l.ref.startsWith('sketch:$sketchId/')),
      hasLength(4),
    );
    // отрезки других чертежей в той же плоскости тоже годятся
    expect(
      cand.where(
        (l) =>
            l.ref.startsWith('sketch:') &&
            !l.ref.startsWith('sketch:$sketchId/'),
      ),
      isNotEmpty,
    );
    c.pickAxis(cand.firstWhere((l) => l.ref == 'origin/y'));
    expect(c.axisLabel(c.operation!), 'Ось Y');
    expect(op.ready, isTrue);
    expect(c.commitOperation(), isTrue);
    await settle(t, c);
    expect(c.timeline.features.last.type, FeatureType.revolve);
    expect(
      c.timeline.features.last.status,
      FeatureStatus.ok,
      reason: '${c.timeline.features.last.message}',
    );
    expect(c.bodyCount, 2);

    // правка вращения: окно открывается с прежними параметрами
    c.editFeature(c.timeline.features.last);
    expect(c.operation?.type, FeatureType.revolve);
    expect(c.operation?.axis, 'origin/y');
    expect(c.operation?.profiles, isNotEmpty);
    // 0.8.1: диапазон углов и реверс
    c.updateOperation((o) {
      o.angleType = 'range';
      o.startAngle = '30 deg';
      o.endAngle = '120 deg';
      o.reverse = true;
    });
    expect(c.operation!.error, isNull);
    expect(c.commitOperation(), isTrue);
    await settle(t, c);
    final rv = c.timeline.features.lastWhere(
      (f) => f.type == FeatureType.revolve,
    );
    expect(rv.status, FeatureStatus.ok, reason: '${rv.message}');
    c.editFeature(rv);
    expect(c.operation?.angleType, 'range');
    expect(c.operation?.startAngle, '30 deg');
    expect(c.operation?.endAngle, '120 deg');
    expect(c.operation?.reverse, isTrue);
    // ось — ребро модели (прямое ребро первого тела)
    final sc = c.scene!;
    final b0 = sc.bodies.indexWhere((b) => b.flags & BodyFlags.preview == 0);
    c.pickInModel(
      ModelPick(PickKind.edge, sc.bodies[b0].bodyId, b0, 0, sc.edgeRef(b0, 0)),
    );
    expect(c.operation?.axis, startsWith('edge:'));
    expect(c.axisLabel(c.operation!), 'ребро модели');
    expect(c.commitOperation(), isTrue);
    await settle(t, c);
    final rv2 = c.timeline.features.lastWhere(
      (f) => f.type == FeatureType.revolve,
    );
    expect(
      rv2.status == FeatureStatus.ok || '${rv2.message}'.contains('Ось'),
      isTrue,
      reason: '${rv2.message}',
    );
    c.undo();
    await settle(t, c);
    c.undo();
    await settle(t, c);
    c.editFeature(
      c.timeline.features.lastWhere((f) => f.type == FeatureType.revolve),
    );
    expect(c.operation?.axis, 'origin/y');
    c.cancelOperation();

    // плоскость на грани тела со смещением и чертёж на ней
    final sp = c.scene!;
    final bp = sp.bodies.indexWhere((b) => b.flags & BodyFlags.preview == 0);
    var pf = -1;
    for (var f = 0; f < sp.bodies[bp].nFaces && pf < 0; f++) {
      if (sp.faceInfo(bp, f).planar) pf = f;
    }
    c.startPlane();
    expect(c.operation?.type, FeatureType.plane);
    expect(c.pickFaces, isTrue);
    c.pickInModel(
      ModelPick(
        PickKind.face,
        sp.bodies[bp].bodyId,
        bp,
        pf,
        sp.faceRef(bp, pf),
      ),
    );
    c.updateOperation((o) => o.distance = '15 mm');
    expect(c.operation!.ready, isTrue);
    expect(c.planePreview, isNotNull);
    expect(c.commitOperation(), isTrue);
    await settle(t, c);
    final pl = c.timeline.features.lastWhere(
      (f) => f.type == FeatureType.plane,
    );
    expect(pl.status, FeatureStatus.ok, reason: '${pl.message}');
    final datum = c.scene!.datums.firstWhere((d) => d.featureId == pl.id);
    expect(datum.type, 1);
    c.editFeature(pl);
    c.updateOperation((o) => o.distance = FeatureOp.negate(o.distance));
    expect(c.operation!.distance, '-15 mm');
    expect(c.operation!.negativeOffset, isTrue);
    final pv = c.planePreview!;
    expect(c.commitOperation(), isTrue);
    await settle(t, c);
    final df = c.scene!.datums.firstWhere((d) => d.featureId == pl.id);
    // плоскость ушла на другую сторону грани, предпросмотр — туда же
    expect(pv.origin[1], closeTo(df.origin[1], 1e-6));
    expect((df.origin[1] - datum.origin[1]).abs(), closeTo(30, 1e-6));
    c.editFeature(pl);
    c.updateOperation((o) => o.distance = FeatureOp.negate(o.distance));
    c.commitOperation();
    await settle(t, c);
    c.editFeature(pl);
    expect(c.operation?.distance, '15 mm');
    expect(c.operation?.face, isNotNull);
    c.cancelOperation();
    c.newSketch(plane: datum.ref);
    await settle(t, c);
    expect(c.session, isNotNull, reason: '${c.message}');
    // 0.9.0: рёбра тел пунктиром на чертеже
    expect(c.sketchRefs.edges, isNotEmpty);
    // начало координат: есть в снимке, выбирается, не удаляется
    expect(c.sketch.entity(-1), isNotNull);
    c.setTool(SketchTool.select);
    expect(c.tapSelect(const Vec2(0, 0), 0.5), -1);
    c.deleteSelection();
    expect(c.message, isNull);
    expect(c.sketch.entity(-1), isNotNull);
    // привязка к концу ребра модели — только положение
    final end = c.sketchRefs.edges.first.pts.first;
    c.setTool(SketchTool.line);
    c.pointerMove(end + const Vec2(0.2, 0.1), 0.5);
    expect(c.snap.at.distanceTo(end), lessThan(1e-6));
    c.cancelTool();
    // 0.11: проекция ребра касанием — неподвижная внешняя сущность
    c.toggleProject();
    expect(c.projecting, isTrue);
    final e0 = c.sketchRefs.edges.first.pts;
    final em = (e0[0] + e0[1]) * 0.5;
    final before = c.sketch.entities.length;
    expect(c.projectAt(em, 0.5), isTrue);
    expect(c.message, isNull);
    final proj = c.sketch.entities
        .where((e) => e.external && e.id >= 0 && e.isCurve)
        .toList();
    expect(proj, isNotEmpty);
    expect(c.sketch.entities.length, greaterThan(before));
    expect(c.selection, contains(proj.first.id));
    // в профили не входит; отмена — одним шагом
    expect(c.profiles, isEmpty);
    c.undo();
    expect(c.sketch.entities.where((e) => e.external && e.id >= 0), isEmpty);
    c.cancelTool();
    expect(c.projecting, isFalse);
    c.session!.addRect(const Vec2(0, 0), const Vec2(5, 5));
    c.acceptSketch(autoExtrude: false);
    await settle(t, c);
    // правка скругления: рёбра и радиус восстановлены
    c.editFeature(
      c.timeline.features.firstWhere((f) => f.type == FeatureType.fillet),
    );
    expect(c.operation?.edges, hasLength(1));
    expect(c.operation?.distance, '2 mm');
    // 0.6.0: ссылка — непрозрачное стабильное имя, без формата <тело>/<n>
    expect(
      c.operation!.edges.first.ref,
      isNot(matches(RegExp(r'^edge:\d+/\d+$'))),
    );
    expect(c.operation!.featureProblem, isNull);
    expect(c.operation!.ready, isTrue);
    // 0.7.0: сцена «до скругления» — съеденное ребро в ней находится
    expect(c.editScene, isNotNull);
    expect(c.operation!.edges.first.bodyIndex, greaterThanOrEqualTo(0));
    expect(c.editOnlyEdges.values.expand((e) => e), isNotEmpty);
    expect(
      c.editOnlyEdges.values.expand((e) => e),
      contains(c.operation!.edges.first.index),
    );
    c.cancelOperation();
    expect(c.editScene, isNull);
    // правка выдавливания
    c.editFeature(
      c.timeline.features.firstWhere((f) => f.type == FeatureType.extrude),
    );
    expect(c.operation?.profiles, isNotEmpty);
    expect(c.operation?.sketchId, isNot(0));
    c.cancelOperation();
    await settle(t, c);
    c.dispose();
  }, skip: skip);

  testWidgets('выбор рёбер в операции: грань, путь, режимы', (t) async {
    final c = editor();
    if (!core!.has3d) return;
    c.session!.addRect(const Vec2(0, 0), const Vec2(40, 30));
    final profs = c.session!.profiles().map((p) => p.id).toSet();
    c.acceptSketch(autoExtrude: false);
    c.startExtrude(c.lastSketchId, profs);
    c.updateOperation((o) => o.distance = '10 mm');
    c.commitOperation();
    await settle(t, c);
    final sc = c.scene!;
    final bi = sc.bodies.indexWhere((b) => b.flags & BodyFlags.preview == 0);
    var topFace = -1;
    for (var f = 0; f < sc.bodies[bi].nFaces; f++) {
      final n = sc.faceInfo(bi, f).normal;
      if (n != null && n[2] > 0.99) topFace = f;
    }
    final face = ModelPick(
      PickKind.face,
      sc.bodies[bi].bodyId,
      bi,
      topFace,
      sc.faceRef(bi, topFace),
    );
    c.startEdgeOp(FeatureType.fillet);
    expect(c.pickFaces, isTrue);
    c.pickInModel(face);
    expect(c.operation!.edges, hasLength(4), reason: 'грань → 4 её ребра');
    c.pickInModel(face);
    expect(c.operation!.edges, isEmpty, reason: 'XOR: повторно — снять');
    // путь от ребра коробки — только само ребро (углы острые)
    final e0 = c.faceEdges(face).first;
    c.pickChain(e0);
    expect(c.operation!.edges, [e0]);
    // режим «новое»: касание заменяет выбор
    c.setOpSelectMode(SelectMode.replace);
    c.pickInModel(face);
    final e1 = c.operation!.edges.last;
    c.pickInModel(e1);
    expect(c.operation!.edges, [e1]);
    // фильтр: без граней касание по грани не выбирает
    c.toggleOpSelectFilter(SelectFilter.contours);
    expect(c.pickFaces, isFalse);
    c.clearOpSelection();
    expect(c.operation!.edges, isEmpty);
    // скругляем вертикальные рёбра: контур верхней грани — 4 отрезка и
    // 4 дуги, стыкующиеся гладко, путь — всё кольцо
    c.toggleOpSelectFilter(SelectFilter.contours);
    c.setOpSelectMode(SelectMode.xor);
    final bm = sc.bodies[bi];
    for (var sg = 0; sg < bm.segEdge.length; sg++) {
      final ep = bm.edgePositions;
      final dz = (ep[sg * 6 + 5] - ep[sg * 6 + 2]).abs();
      final dxy =
          (ep[sg * 6 + 3] - ep[sg * 6]).abs() +
          (ep[sg * 6 + 4] - ep[sg * 6 + 1]).abs();
      if (dz > 1 && dxy < 1e-6) {
        final pk = ModelPick(
          PickKind.edge,
          bm.bodyId,
          bi,
          bm.segEdge[sg],
          sc.edgeRef(bi, bm.segEdge[sg]),
        );
        if (!c.operation!.edges.contains(pk)) c.pickInModel(pk);
      }
    }
    expect(c.operation!.edges, hasLength(4));
    c.updateOperation((o) => o.distance = '2 mm');
    expect(c.commitOperation(), isTrue);
    await settle(t, c);
    final s2 = c.scene!;
    final b2 = s2.bodies.indexWhere((b) => b.flags & BodyFlags.preview == 0);
    // ребро на границе скругления: у него есть гладкое продолжение
    var longest = 0;
    for (var e = 0; e < s2.bodies[b2].nEdges; e++) {
      final p = ModelPick(
        PickKind.edge,
        s2.bodies[b2].bodyId,
        b2,
        e,
        s2.edgeRef(b2, e),
      );
      longest = math.max(longest, c.edgeChain(p).length);
    }
    expect(
      longest,
      greaterThanOrEqualTo(8),
      reason: 'кольцо: 4 прямых + 4 дуги скругления',
    );
    c.dispose();
  }, skip: skip);

  testWidgets('переименование, видимость, удаление тела, фильтры выделения', (
    t,
  ) async {
    final c = editor();
    if (!core!.has3d) return;
    c.session!.addRect(const Vec2(0, 0), const Vec2(20, 10));
    final profs = c.session!.profiles().map((p) => p.id).toSet();
    // фильтр чертежа «только точки»: касание по линии ничего не выбирает
    c.setTool(SketchTool.select);
    c.toggleSketchLines();
    expect(c.sketchLinesOn, isFalse);
    expect(c.tapSelect(const Vec2(10, 0), 0.5), isNull);
    expect(
      c.tapSelect(const Vec2(20, 10), 0.5),
      isNotNull,
      reason: 'угол — точка',
    );
    c.toggleSketchLines();
    c.clearSelection();
    c.acceptSketch(autoExtrude: false);
    c.startExtrude(c.lastSketchId, profs);
    c.commitOperation();
    await settle(t, c);
    final ext = c.timeline.features.lastWhere(
      (f) => f.type == FeatureType.extrude,
    );
    // переименование на месте: id не меняется
    c.startRename(ext.id);
    expect(c.renaming, ext.id);
    c.finishRename(ext.id, 'Корпус');
    await settle(t, c);
    final renamed = c.timeline.features.firstWhere((f) => f.id == ext.id);
    expect(renamed.name, 'Корпус');
    expect(c.renaming, isNull);
    // видимость: тело пропадает из сцены, undo возвращает
    expect(c.canHide, isTrue);
    c.setHidden(ext.id, true);
    await settle(t, c);
    expect(c.isHidden(ext.id), isTrue);
    expect(c.scene!.bodies.where((b) => b.bodyId == ext.id), isEmpty);
    c.undo();
    await settle(t, c);
    expect(c.isHidden(ext.id), isFalse);
    expect(c.scene!.bodies.where((b) => b.bodyId == ext.id), hasLength(1));
    // фильтр «тела»: касание по грани выбирает тело
    final sc = c.scene!;
    // без инструмента активно выделение; измерение его выключает
    expect(c.selectionToolActive, isTrue);
    c.toggleMeasure();
    expect(c.selectionToolActive, isFalse);
    c.toggleMeasure();
    expect(c.selectionToolActive, isTrue);
    c.toggleModelFilter(ModelFilter.bodies);
    c.pickInModel(
      ModelPick(PickKind.face, sc.bodies.first.bodyId, 0, 0, sc.faceRef(0, 0)),
    );
    expect(c.modelPicks.single.kind, PickKind.body);
    // удалить тело — операцией «удалить тело», отменяется
    c.deleteObject(ext.id, bodyRef: sc.bodyRef(0));
    await settle(t, c);
    expect(c.bodyCount, 0);
    c.undo();
    await settle(t, c);
    expect(c.bodyCount, 1);
    c.undo(); // переименование
    await settle(t, c);
    expect(
      c.timeline.features.firstWhere((f) => f.id == ext.id).name,
      isNot('Корпус'),
    );
    c.dispose();
  }, skip: skip);

  testWidgets('булева, перемещение, ось, точка, измерение', (t) async {
    final c = editor();
    if (!core!.has3d) return;
    // два пересекающихся бруска
    c.session!.addRect(const Vec2(0, 0), const Vec2(20, 10));
    c.session!.addRect(const Vec2(30, 0), const Vec2(40, 10));
    final profs = c.session!.profiles().map((p) => p.id).toList();
    c.acceptSketch(autoExtrude: false);
    for (final pr in profs) {
      c.startExtrude(c.lastSketchId, {pr});
      c.updateOperation((o) => o.distance = '10 mm');
      c.commitOperation();
      await settle(t, c);
    }
    expect(c.bodyCount, 2);
    ModelPick face(int bi) {
      final s = c.scene!;
      return ModelPick(
        PickKind.face,
        s.bodies[bi].bodyId,
        bi,
        0,
        s.faceRef(bi, 0),
      );
    }

    // перемещение второго бруска на −15 по X с копией
    c.startMove();
    c.pickInModel(face(1));
    expect(c.operation!.bodies, hasLength(1));
    c.updateOperation((o) {
      o.translate[0] = '-15 mm';
      o.copy = true;
    });
    expect(c.operation!.error, isNull);
    expect(c.commitOperation(), isTrue);
    await settle(t, c);
    final mv = c.timeline.features.last;
    expect(mv.type, FeatureType.moveBody);
    expect(mv.status, FeatureStatus.ok, reason: '${mv.message}');
    expect(c.bodyCount, 3, reason: 'копия');
    c.editFeature(mv);
    expect(c.operation?.translate[0], '-15 mm');
    expect(c.operation?.copy, isTrue);
    c.cancelOperation();
    // булева: объединить первое тело с копией (они пересекаются)
    final s3 = c.scene!;
    final copyIdx = s3.bodies.indexWhere((b) => b.bodyId == mv.id);
    c.startBoolean();
    c.pickInModel(face(0));
    c.pickInModel(face(copyIdx));
    expect(c.operation!.ready, isTrue);
    expect(c.commitOperation(), isTrue);
    await settle(t, c);
    final bl = c.timeline.features.last;
    expect(bl.type, FeatureType.boolean);
    expect(bl.status, FeatureStatus.ok, reason: '${bl.message}');
    expect(c.bodyCount, 2);
    // опорная ось по ребру и точка в центре… прямого ребра нет центра —
    // ось по ребру
    final s4 = c.scene!;
    c.startDatum(FeatureType.axis);
    c.pickInModel(
      ModelPick(PickKind.edge, s4.bodies[0].bodyId, 0, 0, s4.edgeRef(0, 0)),
    );
    expect(c.commitOperation(), isTrue);
    await settle(t, c);
    final ax = c.timeline.features.last;
    expect(ax.type, FeatureType.axis);
    expect(ax.status, FeatureStatus.ok, reason: '${ax.message}');
    expect(
      c.scene!.datums.where((d) => d.featureId == ax.id && d.type == 2),
      hasLength(1),
    );
    // измерение: длина ребра и расстояние между параллельными гранями
    c.toggleMeasure();
    final s5 = c.scene!;
    c.pickInModel(
      ModelPick(PickKind.edge, s5.bodies[0].bodyId, 0, 0, s5.edgeRef(0, 0)),
    );
    expect(c.measureText, startsWith('Длина ребра'));
    final faces = <int>[];
    for (var f = 0; f < s5.bodies[1].nFaces; f++) {
      final n = s5.faceInfo(1, f).normal;
      if (n != null && n[2].abs() > 0.99) faces.add(f);
    }
    c.pickInModel(
      ModelPick(
        PickKind.face,
        s5.bodies[1].bodyId,
        1,
        faces[0],
        s5.faceRef(1, faces[0]),
      ),
    );
    c.pickInModel(
      ModelPick(
        PickKind.face,
        s5.bodies[1].bodyId,
        1,
        faces[1],
        s5.faceRef(1, faces[1]),
      ),
    );
    expect(c.measureText, contains('Расстояние между гранями'));
    expect(c.measureText, contains('10'));
    c.toggleMeasure();
    c.dispose();
  }, skip: skip);

  testWidgets('0.12: выдавливание от грани, по направлению, по пути', (
    t,
  ) async {
    final c = editor();
    if (!core!.has3d) return;
    c.session!.addRect(const Vec2(0, 0), const Vec2(20, 10));
    final profs = c.session!.profiles().map((p) => p.id).toSet();
    c.acceptSketch(autoExtrude: false);
    final sk = c.lastSketchId;
    c.startExtrude(sk, profs);
    c.updateOperation((o) => o.distance = '10 mm');
    c.commitOperation();
    await settle(t, c);
    Future<FeatureInfo> commit(FeatureType type) async {
      expect(c.operation!.ready, isTrue, reason: '${c.operation!.toParams()}');
      expect(c.operation!.error, isNull);
      expect(c.commitOperation(), isTrue, reason: '${c.message}');
      await settle(t, c);
      final f = c.timeline.features.last;
      expect(f.type, type);
      expect(f.status, FeatureStatus.ok, reason: '${f.message}');
      return f;
    }

    ModelPick top() {
      final s = c.scene!;
      for (var f = 0; f < s.bodies[0].nFaces; f++) {
        final i = s.faceInfo(0, f);
        if (i.planar && i.normal != null && i.normal![2] > 0.99) {
          return ModelPick(
            PickKind.face,
            s.bodies[0].bodyId,
            0,
            f,
            s.faceRef(0, f),
          );
        }
      }
      throw StateError('нет верхней грани');
    }

    // от выбранной грани: выбор в модели → «Выдавить»
    c.modelPicks = [top()];
    expect(c.pickedPlanarFaceRefs, hasLength(1));
    c.startExtrude(0, c.pickedPlanarFaceRefs.toSet());
    c.updateOperation((o) {
      o.distance = '5 mm';
      o.operation = 'join';
    });
    expect(c.operation!.toParams().containsKey('sketch'), isFalse);
    final fe = await commit(FeatureType.extrude);
    c.editFeature(fe);
    expect(c.operation!.faceProfiles, hasLength(1));
    c.cancelOperation();
    c.undo();
    await settle(t, c);
    // касание плоской грани в операции добавляет её как контур
    c.startExtrude(sk, profs);
    c.pickInModel(top());
    expect(c.operation!.faceProfiles, hasLength(1));
    c.pickInModel(top());
    expect(c.operation!.faceProfiles, isEmpty);
    // направление вдоль оси: наклонное выдавливание
    c.updateOperation((o) {
      o.pickingDir = true;
      o.distance = '10 mm';
      o.operation = 'new';
    });
    final ax = c.axisCandidates.firstWhere((l) => l.ref == 'origin/z');
    c.pickAxis(ax);
    expect(c.operation!.directionRef, 'origin/z');
    expect(c.operation!.pickingDir, isFalse);
    expect(c.directionLabel(c.operation!), 'Ось Z');
    final dir = await commit(FeatureType.extrude);
    c.editFeature(dir);
    expect(c.operation?.directionRef, 'origin/z');
    c.cancelOperation();
    c.undo();
    await settle(t, c);
    // протягивание: профиль — круг на плоскости XZ, путь — отрезок в XY
    c.newSketch(plane: 'origin/xz');
    await settle(t, c);
    c.session!.addCircle(const Vec2(0, 0), 2);
    final circ = c.session!.profiles().map((p) => p.id).toSet();
    c.acceptSketch(autoExtrude: false);
    final profSk = c.lastSketchId;
    c.newSketch();
    await settle(t, c);
    c.session!.addLine(const Vec2(0, 0), const Vec2(0, 30));
    c.acceptSketch(autoExtrude: false);
    final pathSk = c.lastSketchId;
    await settle(t, c);
    c.startSweep(profSk, circ);
    expect(c.operation!.ready, isFalse);
    final refs = c.sketchPathRefs(pathSk);
    expect(refs, hasLength(1));
    c.updateOperation((o) => o.path.addAll(refs));
    final before = c.bodyCount;
    final sw = await commit(FeatureType.sweep);
    expect(c.bodyCount, before + 1);
    c.editFeature(sw);
    expect(c.operation?.path, refs);
    c.cancelOperation();
    c.dispose();
  }, skip: skip);

  testWidgets('0.13: связанные массивы, массив по пути в чертеже и в 3D', (
    t,
  ) async {
    final c = editor();
    // круг и путь-отрезок
    final circle = c.session!.addCircle(const Vec2(0, 0), 2);
    final line = c.session!.addLine(const Vec2(0, 0), const Vec2(50, 0));
    c.setTool(SketchTool.select);
    c.selection
      ..clear()
      ..addAll([circle, line]);
    c.patternPathSelection(5, 0, align: false);
    expect(c.message, isNull);
    final circles = c.sketch.entities
        .where((e) => e.type == SkEntityType.circle)
        .toList();
    expect(circles, hasLength(5));
    expect(c.patterns, hasLength(1));
    expect(c.patterns.single.kind, 'path');
    // связь: выбран оригинал — подсвечены копии, есть «Разорвать связь»
    c.selection
      ..clear()
      ..add(circle);
    expect(c.selectedPattern, isNotNull);
    expect(c.linkedToSelection, isNotEmpty);
    c.unlinkSelectedPattern();
    expect(c.patterns, isEmpty);
    c.undo();
    expect(c.patterns, hasLength(1));
    if (!core!.has3d) return c.dispose();
    // 3D: брусок, массив по пути — отрезок другого чертежа
    c.undo(); // убрать массив, оставить круг и отрезок
    c.session!.delete([line]);
    c.acceptSketch(autoExtrude: false);
    await settle(t, c);
    final sk = c.lastSketchId;
    c.startExtrude(sk, c.doc.sketchProfiles(sk).map((p) => p.id).toSet());
    c.updateOperation((o) => o.distance = '3 mm');
    c.commitOperation();
    await settle(t, c);
    c.newSketch();
    await settle(t, c);
    c.session!.addLine(const Vec2(0, 0), const Vec2(60, 0));
    c.acceptSketch(autoExtrude: false);
    final pathSk = c.lastSketchId;
    await settle(t, c);
    final s = c.scene!;
    c.modelPicks = [
      ModelPick(PickKind.face, s.bodies[0].bodyId, 0, 0, s.faceRef(0, 0)),
    ];
    c.startBodyOp(FeatureType.patternPath);
    expect(c.operation!.spacing, '0 mm');
    c.updateOperation((o) {
      o.path.addAll(c.sketchPathRefs(pathSk));
      o.count = '4';
    });
    expect(c.operation!.ready, isTrue);
    expect(c.commitOperation(), isTrue, reason: '${c.message}');
    await settle(t, c);
    final pp = c.timeline.features.last;
    expect(pp.type, FeatureType.patternPath);
    expect(pp.status, FeatureStatus.ok, reason: '${pp.message}');
    expect(c.bodyCount, 4);
    c.editFeature(pp);
    expect(c.operation?.path, isNotEmpty);
    expect(c.operation?.count, '4');
    c.cancelOperation();
    c.dispose();
  }, skip: skip);

  testWidgets('экспорт STL: все тела, выбранные, файл на тело', (t) async {
    final c = editor();
    if (!core!.has3d) return;
    c.session!.addRect(const Vec2(0, 0), const Vec2(20, 10));
    c.session!.addRect(const Vec2(30, 0), const Vec2(40, 10));
    final profs = c.session!.profiles().map((p) => p.id).toList();
    c.acceptSketch(autoExtrude: false);
    for (final pr in profs) {
      c.startExtrude(c.lastSketchId, {pr});
      c.commitOperation();
      await settle(t, c);
    }
    expect(c.bodyCount, 2);
    final dir = Directory.systemTemp.createTempSync('stl');
    Future<void> waitJob() async {
      for (var i = 0; i < 100 && c.exportJob != null; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await t.pump();
      }
    }

    final all = '${dir.path}/all.stl';
    expect(
      c.exportStl(all, const StlOptions()),
      isTrue,
      reason: '${c.message}',
    );
    await waitJob();
    expect(c.exportStatus, startsWith('STL сохранён'));
    final bin = File(all).lengthSync();
    expect(
      bin,
      greaterThanOrEqualTo(84 + 50 * 24),
      reason: "два бруска по 12 треугольников",
    );
    // только выбранное тело — файл меньше
    final s = c.scene!;
    c.modelPicks = [
      ModelPick(PickKind.face, s.bodies[0].bodyId, 0, 0, s.faceRef(0, 0)),
    ];
    expect(c.pickedBodyIds, hasLength(1));
    final one = '${dir.path}/one.stl';
    c.exportStl(one, const StlOptions(), selectedOnly: true);
    await waitJob();
    expect(File(one).lengthSync(), lessThan(bin));
    // текстовый, по файлу на тело
    final per = Directory('${dir.path}/per')..createSync();
    c.exportStl(per.path, const StlOptions(binary: false, perBodyFiles: true));
    await waitJob();
    final files = per.listSync().whereType<File>().toList();
    expect(files, hasLength(2));
    expect(files.first.readAsStringSync(), startsWith('solid'));
    c.dismissExport();
    expect(c.exportStatus, isNull);
    dir.deleteSync(recursive: true);
    c.dispose();
  }, skip: skip);

  testWidgets('вспомогательные линии чертежа помечены в 3D (пунктир)', (
    t,
  ) async {
    final c = editor();
    if (!core!.has3d) return;
    c.session!.addRect(const Vec2(0, 0), const Vec2(20, 10));
    final l = c.session!.addLine(const Vec2(0, 0), const Vec2(20, 10));
    c.session!.setConstruction([l], true);
    c.acceptSketch(autoExtrude: false);
    await settle(t, c);
    final w = c.scene!.sketches.firstWhere(
      (w) => w.featureId == c.lastSketchId,
    );
    expect(w.segKind, contains(1));
    expect(w.segKind, contains(0));
    final dashed = dashedPairs(const [Offset(0, 0), Offset(100, 0)], 6, 4);
    expect(dashed.computeMetrics().length, 10);
    c.dispose();
  }, skip: skip);

  testWidgets('0.11: разделение, массивы, зеркало тела, тонкая стенка, «до»', (
    t,
  ) async {
    final c = editor();
    if (!core!.has3d) return;
    c.session!.addRect(const Vec2(0, 0), const Vec2(20, 10));
    final profs = c.session!.profiles().map((p) => p.id).toSet();
    c.acceptSketch(autoExtrude: false);
    final sk = c.lastSketchId;
    c.startExtrude(sk, profs);
    c.updateOperation((o) => o.distance = '10 mm');
    c.commitOperation();
    await settle(t, c);
    expect(c.bodyCount, 1);
    ModelPick face(int bi) {
      final s = c.scene!;
      return ModelPick(
        PickKind.face,
        s.bodies[bi].bodyId,
        bi,
        0,
        s.faceRef(bi, 0),
      );
    }

    Future<FeatureInfo> commit(FeatureType type) async {
      expect(c.operation!.ready, isTrue, reason: '${c.operation!.toParams()}');
      expect(c.operation!.error, isNull);
      expect(c.commitOperation(), isTrue);
      await settle(t, c);
      final f = c.timeline.features.last;
      expect(f.type, type);
      expect(f.status, FeatureStatus.ok, reason: '${f.message}');
      return f;
    }

    // линейный массив вдоль X: 3 тела
    c.startBodyOp(FeatureType.patternLinear);
    c.pickInModel(face(0));
    c.pickAxis(c.axisCandidates.firstWhere((l) => l.ref == 'origin/x'));
    c.updateOperation((o) {
      o.count = '3';
      o.spacing = '30 mm';
    });
    final pl = await commit(FeatureType.patternLinear);
    expect(c.bodyCount, 3);
    c.editFeature(pl);
    expect(c.operation?.count, '3');
    expect(c.operation?.spacing, '30 mm');
    expect(c.operation?.axis, 'origin/x');
    c.cancelOperation();
    c.undo();
    await settle(t, c);
    expect(c.bodyCount, 1);
    // круговой массив вокруг Y: 4 тела
    c.startBodyOp(FeatureType.patternCircular);
    c.pickInModel(face(0));
    c.pickAxis(c.axisCandidates.firstWhere((l) => l.ref == 'origin/y'));
    c.updateOperation((o) => o.count = '4');
    await commit(FeatureType.patternCircular);
    expect(c.bodyCount, 4);
    c.undo();
    await settle(t, c);
    // зеркало относительно YZ — отдельное тело
    c.startBodyOp(FeatureType.mirrorBody);
    c.pickInModel(face(0));
    c.updateOperation((o) => o.planeRef = 'origin/yz');
    await commit(FeatureType.mirrorBody);
    expect(c.bodyCount, 2);
    c.undo();
    await settle(t, c);
    // разделение плоскостью: тело выбрано заранее, грань — инструмент
    c.modelPicks = [face(0)];
    c.startBodyOp(FeatureType.splitBody);
    expect(c.operation!.bodies, hasLength(1));
    expect(c.operation!.pickingPlane, isTrue);
    c.updateOperation((o) {
      o.planeRef = 'origin/yz';
      o.pickingPlane = false;
    });
    // YZ проходит по краю бруска (x = 0) — не делит; нужна плоскость внутри
    c.cancelOperation();
    // плоскость через середину: смещение от торца x=0 на 10
    final s0 = c.scene!;
    var fx = -1;
    for (var f = 0; f < s0.bodies[0].nFaces; f++) {
      final i = s0.faceInfo(0, f);
      if (i.planar && i.normal != null && i.normal![0] < -0.99) fx = f;
    }
    expect(fx, greaterThanOrEqualTo(0));
    c.startPlane();
    c.pickInModel(
      ModelPick(PickKind.face, s0.bodies[0].bodyId, 0, fx, s0.faceRef(0, fx)),
    );
    c.updateOperation((o) => o.distance = '-10 mm');
    expect(c.commitOperation(), isTrue);
    await settle(t, c);
    final mid = c.timeline.features.last;
    c.modelPicks = [face(0)];
    c.startBodyOp(FeatureType.splitBody);
    expect(c.planeChoices.map((e) => e.$1), contains('feature:${mid.id}'));
    c.updateOperation((o) {
      o.planeRef = 'feature:${mid.id}';
      o.pickingPlane = false;
    });
    await commit(FeatureType.splitBody);
    expect(c.bodyCount, 2);
    c.undo();
    await settle(t, c);
    // выдавливание: тонкая стенка и «до» плоскости
    c.startExtrude(sk, profs);
    c.updateOperation((o) {
      o.distance = '5 mm';
      o.thin = true;
      o.thickness = '1 mm';
      o.thinSide = 'inside';
      o.taper = '5 deg';
    });
    expect(c.operation!.toParams()['taper'], '0 deg');
    final th = await commit(FeatureType.extrude);
    c.editFeature(th);
    expect(c.operation?.thin, isTrue);
    expect(c.operation?.thickness, '1 mm');
    c.cancelOperation();
    c.undo();
    await settle(t, c);
    c.startExtrude(sk, profs);
    c.updateOperation(
      (o) => o
        ..extent = 'to'
        ..pickTarget = 'to',
    ); // кнопка «До объекта»
    expect(c.operation!.ready, isFalse);
    expect(c.operation!.hasValue, isFalse);
    // верхняя грань первого бруска (z = 10) — касанием
    final s1 = c.scene!;
    var top = -1;
    for (var f = 0; f < s1.bodies[0].nFaces; f++) {
      final i = s1.faceInfo(0, f);
      if (i.planar && i.normal != null && i.normal![2] > 0.99) top = f;
    }
    c.pickInModel(
      ModelPick(PickKind.face, s1.bodies[0].bodyId, 0, top, s1.faceRef(0, top)),
    );
    expect(c.operation!.toRef, s1.faceRef(0, top));
    c.updateOperation((o) => o.operation = 'join');
    final to = await commit(FeatureType.extrude);
    c.editFeature(to);
    expect(c.operation?.extent, 'to');
    expect(c.operation?.toRef, isNotNull);
    c.cancelOperation();
    c.dispose();
  }, skip: skip);

  testWidgets('перетаскивание точки: привязка и ограничения', (t) async {
    final c = editor();
    final s = c.session!;
    final l1 = s.addLine(const Vec2(0, 0), const Vec2(20, 0));
    final l2 = s.addLine(const Vec2(5, 10), const Vec2(15, 30));
    c.setTool(SketchTool.select);
    final p1 = c.sketch.entity(l1)!.pts[1];
    final p2 = c.sketch.entity(l2)!.pts[0];
    // конец второго отрезка — к концу первого: совпадение
    expect(c.dragBegin(const Vec2(5, 10), 0.5), isTrue);
    c.dragMove(const Vec2(12, 6), radius: 1, gridStep: 10);
    c.dragMove(const Vec2(19.6, 0.3), radius: 1, gridStep: 10);
    expect(c.snap.kind, SnapKind.point);
    c.dragEnd();
    expect(
      c.sketch.entity(p2)!.p0.distanceTo(c.sketch.entity(p1)!.p0),
      lessThan(1e-6),
    );
    expect(
      c.sketch.constraints.where((k) => k.type == SkConstraintType.coincident),
      isNotEmpty,
    );
    // другой конец — к середине первого отрезка: середина важнее «на кривой»
    final q = c.sketch.entity(l2)!.pts[1];
    final qp = c.sketch.entity(q)!.p0;
    expect(c.dragBegin(qp, 0.5), isTrue);
    c.dragMove(const Vec2(10.3, 0.2), radius: 1, gridStep: 10);
    expect(c.snap.kind, SnapKind.midpoint);
    c.dragEnd();
    expect(
      c.sketch.constraints.where((k) => k.type == SkConstraintType.midpoint),
      isNotEmpty,
    );
    // свободная точка — к сетке, без ограничения
    c.setTool(SketchTool.point);
    c.place(const Vec2(33, 33), 0.01);
    final lp = c.sketch.entities
        .lastWhere(
          (e) =>
              e.type == SkEntityType.point &&
              e.p0.distanceTo(const Vec2(33, 33)) < 1e-9,
        )
        .id;
    c.setTool(SketchTool.select);
    final nCons = c.sketch.constraints.length;
    expect(c.dragBegin(const Vec2(33, 33), 0.5), isTrue);
    c.dragMove(const Vec2(39.6, 40.3), radius: 1, gridStep: 10);
    c.dragEnd();
    expect(
      c.sketch.entity(lp)!.p0.distanceTo(const Vec2(40, 40)),
      lessThan(1e-6),
    );
    expect(c.sketch.constraints.length, nCons);
    c.dispose();
  }, skip: skip);

  testWidgets('0.8: многоугольник, пазы, зеркало, массивы, путь, уклон', (
    t,
  ) async {
    final c = editor();
    // инструменты: многоугольник 6 сторон, паз по 3 касаниям, дуговой — по 4
    c.setTool(SketchTool.polygon);
    c.place(const Vec2(0, 0), 0.01);
    c.place(const Vec2(10, 0), 0.01);
    expect(c.message, isNull);
    expect(
      c.sketch.curves.where(
        (e) => e.type == SkEntityType.line && !e.construction,
      ),
      hasLength(6),
    );
    c.setTool(SketchTool.slot);
    c.place(const Vec2(30, 10), 0.01);
    c.place(const Vec2(50, 10), 0.01);
    c.place(const Vec2(40, 13), 0.01);
    expect(c.message, isNull);
    // дуга от центра по часовой: указатель уходит от начала вниз
    c.setTool(SketchTool.arcCenter);
    c.place(const Vec2(-40, 0), 0.01);
    c.place(const Vec2(-30, 0), 0.01);
    c.pointerMove(const Vec2(-31, -3), 0.01);
    c.pointerMove(const Vec2(-33, -7), 0.01);
    expect(c.arcCw, isTrue);
    // вернулся через начало и ушёл вверх — снова против часовой
    c.pointerMove(const Vec2(-30, 1), 0.01);
    c.pointerMove(const Vec2(-33, 7), 0.01);
    expect(c.arcCw, isFalse);
    c.pointerMove(const Vec2(-30, -1), 0.01);
    c.pointerMove(const Vec2(-40, -10), 0.01);
    expect(c.arcCw, isTrue);
    final nArcs = c.sketch.curves
        .where((e) => e.type == SkEntityType.arc)
        .length;
    c.place(const Vec2(-40, -10), 0.01);
    expect(c.message, isNull);
    final arc = c.sketch.curves
        .where((e) => e.type == SkEntityType.arc)
        .toList();
    expect(arc, hasLength(nArcs + 1));
    // четверть окружности: от -90° до 0° против часовой
    var sw = arc.last.g[4] - arc.last.g[3];
    while (sw <= 0) {
      sw += 2 * math.pi;
    }
    expect(sw, closeTo(math.pi / 2, 1e-6));
    c.setTool(SketchTool.arcSlot);
    for (final p in const [
      Vec2(0, 40),
      Vec2(20, 40),
      Vec2(0, 60),
      Vec2(0, 63),
    ]) {
      c.place(p, 0.01);
    }
    expect(c.message, isNull);
    final before = c.sketch.curves.length;
    // весь путь паза по двойному касанию: 4 кривые (средняя линия — вспомогательная, отдельно)
    c.setTool(SketchTool.select);
    c.clearSelection();
    c.selectPath(const Vec2(40, 7), 0.5);
    expect(c.selection, hasLength(4));
    // зеркало паза относительно оси X
    c.mirrorSelection(SketchAxis.horizontal);
    expect(c.message, isNull);
    expect(c.sketch.curves.length, before + 4);
    // массивы
    c.selectPath(const Vec2(40, 7), 0.5);
    c.patternCircularSelection(Vec2.zero, 4, 2 * math.pi);
    expect(c.message, isNull);
    c.selectPath(const Vec2(40, 7), 0.5);
    c.patternGridSelection(2, 100, 2, 100);
    expect(c.message, isNull);
    expect(c.sketch.curves.length, before + 4 + 12 + 12);
    expect(c.profiles.length, greaterThan(5));

    if (core!.has3d) {
      // вытягивание шестиугольника с уклоном
      final hex = c.profiles.reduce(
        (a, b) => a.outer.length >= 6 && a.area < 400 ? a : b,
      );
      c.acceptSketch(autoExtrude: false);
      await settle(t, c);
      c.startExtrude(c.lastSketchId, {hex.id});
      c.updateOperation((o) {
        o.distance = '10 mm';
        o.taper = '5 deg';
      });
      expect(c.operation!.toParams()['taper'], '5 deg');
      expect(c.commitOperation(), isTrue);
      await settle(t, c);
      final f = c.timeline.features.last;
      expect(f.status, FeatureStatus.ok, reason: '${f.message}');
      c.editFeature(f);
      expect(c.operation!.taper, '5 deg');
      c.cancelOperation();
    }
    await settle(t, c);
    c.dispose();
  }, skip: skip);

  testWidgets(
    '0.23: уклон отверстия — поле видно только у профиля с отверстием, связь сохраняется',
    (t) async {
      final c = editor();
      if (!core!.has3d) return;
      c.session!.addRect(const Vec2(0, 0), const Vec2(60, 40));
      c.session!.addCircle(const Vec2(30, 20), 8);
      final profs = c.session!
          .profiles()
          .where((p) => p.holes.isNotEmpty)
          .map((p) => p.id)
          .toSet();
      c.acceptSketch(autoExtrude: false);
      await settle(t, c);
      c.startExtrude(c.lastSketchId, profs);
      expect(c.operationHasHoles, isTrue);
      c.updateOperation((o) {
        o.distance = '10 mm';
        o.taper = '-10 deg';
      });
      expect(c.operation!.toParams()['taper_link'], 'same');
      expect(c.commitOperation(), isTrue);
      await settle(t, c);
      var f = c.timeline.features.last;
      expect(f.status, FeatureStatus.ok, reason: '${f.message}');
      c.editFeature(f);
      expect(c.operation!.taperLink, 'same');
      c.updateOperation((o) {
        o.taperLink = 'separate';
        o.taperInner = '3 deg';
      });
      expect(c.operation!.toParams()['taper_inner'], '3 deg');
      expect(c.commitOperation(), isTrue);
      await settle(t, c);
      f = c.timeline.features.last;
      expect(f.status, FeatureStatus.ok, reason: '${f.message}');
      c.editFeature(f);
      expect(c.operation!.taperLink, 'separate');
      expect(c.operation!.taperInner, '3 deg');
      c.cancelOperation();
      await settle(t, c);
      c.dispose();
    },
    skip: skip,
  );

  testWidgets(
    'подпись размера перетаскивается одним шагом отмены; результат операции подсвечивается',
    (t) async {
      final c = editor();
      final rect = c.session!.addRect(const Vec2(0, 0), const Vec2(60, 40));
      final dim = c.session!.addDimension(
        SkConstraintType.distance,
        [rect[0]],
        expr: '60',
        label: const Vec2(30, -8),
      );
      c.setTool(SketchTool.select);
      await settle(t, c);
      final before = c.sketch.constraint(dim)!.label;
      expect(c.labelDragBegin(before, 2), isTrue);
      for (var i = 1; i <= 5; i++) {
        c.labelDragMove(before + Vec2(i * 2.0, -i * 2.0));
      }
      expect(c.sketch.constraint(dim)!.label.x, closeTo(before.x + 10, 1e-6));
      c.labelDragEnd();
      await settle(t, c);
      expect(c.sketch.constraint(dim)!.label.x, closeTo(before.x + 10, 1e-6));
      expect(c.sketch.constraint(dim)!.label.y, closeTo(before.y - 10, 1e-6));
      c.undo();
      await settle(t, c);
      expect(
        c.sketch.constraint(dim)!.label.x,
        closeTo(before.x, 1e-6),
        reason: 'одно undo возвращает подпись (0.24)',
      );
      // по геометрии подпись не берётся
      expect(c.labelDragBegin(const Vec2(0, 20), 1), isFalse);

      if (core!.has3d) {
        final profs = c.profiles.map((p) => p.id).toSet();
        c.acceptSketch(autoExtrude: false);
        await settle(t, c);
        c.startExtrude(c.lastSketchId, profs);
        c.updateOperation((o) => o.distance = '10 mm');
        expect(c.commitOperation(), isTrue);
        await settle(t, c);
        final f = c.timeline.features.last;
        c.selectFeature(f.id);
        final picks = c.highlighted;
        expect(picks, isNotEmpty);
        expect(picks.every((p) => p.ref.contains('/f${f.id}.')), isTrue);
        c.selectFeature(null);
        expect(c.highlighted, isEmpty);
      }
      await settle(t, c);
      c.dispose();
    },
    skip: skip,
  );

  testWidgets(
    '0.22: потерянная область — замена через «Выбрать» и через обычный выбор',
    (t) async {
      final c = editor();
      if (!core!.has3d) return;
      c.session!.addRect(const Vec2(0, 0), const Vec2(20, 20));
      final b = c.session!.addRect(const Vec2(40, 0), const Vec2(60, 20));
      c.setTool(SketchTool.select);
      await settle(t, c);
      final profs = c.profiles.map((p) => p.id).toSet();
      expect(profs, hasLength(2));
      c.acceptSketch(autoExtrude: false);
      await settle(t, c);
      final sk = c.lastSketchId;
      c.startExtrude(sk, profs);
      c.updateOperation((o) => o.distance = '10 mm');
      expect(c.commitOperation(), isTrue);
      await settle(t, c);
      final ext = c.timeline.features.last.id;

      // второй прямоугольник удалить, нарисовать новый в другом месте
      c.openSketchById(sk);
      await settle(t, c);
      c.session!.delete(b);
      c.session!.addRect(const Vec2(0, 40), const Vec2(20, 60));
      c.acceptSketch(autoExtrude: false);
      await settle(t, c);
      var f = c.timeline.features.firstWhere((x) => x.id == ext);
      expect(f.refsBroken, greaterThan(0), reason: '${f.status} ${f.message}');

      // обычный выбор: коснуться новой области; потерянная уходит при «Готово»
      c.editFeature(f);
      expect(c.brokenRefs, isNotEmpty);
      final fresh = c.pickableSketches
          .expand((s3) => s3.profiles)
          .map((p) => p.id)
          .where((id) => !c.operation!.profiles.contains(id))
          .toList();
      expect(fresh, isNotEmpty);
      c.updateOperation((o) => o.profiles = {...o.profiles, fresh.first});
      expect(c.commitOperation(), isTrue, reason: c.message);
      await settle(t, c);
      f = c.timeline.features.firstWhere((x) => x.id == ext);
      expect(f.status, FeatureStatus.ok, reason: '${f.message}');
      expect(f.refsBroken, 0);
      c.dispose();
    },
    skip: skip,
  );

  testWidgets(
    'превью модели: изометрия линиями, камера в PNG совпадает с картинкой',
    (t) async {
      final c = editor();
      if (!core!.has3d) return;
      c.session!.addRect(const Vec2(0, 0), const Vec2(60, 30));
      c.session!.addCircle(const Vec2(15, 15), 8);
      c.setTool(SketchTool.select);
      await settle(t, c);
      final profs = c.profiles
          .where((p) => p.holes.isNotEmpty)
          .map((p) => p.id)
          .toSet();
      c.acceptSketch(autoExtrude: false);
      await settle(t, c);
      c.startExtrude(c.lastSketchId, profs);
      c.updateOperation((o) => o.distance = '20 mm');
      expect(c.commitOperation(), isTrue);
      await settle(t, c);
      final r = await t.runAsync(() => renderModelThumbnail(c.doc));
      expect(r, isNotNull);
      final (png, meta) = r!;
      File('/tmp/thumb_model.png').writeAsBytesSync(png);
      final back = ThumbMeta.fromPng(png);
      expect(back, isNotNull);
      expect(back!.scale, closeTo(meta.scale, 1e-9));
      // углы тела в кадре превью и с запасом от краёв
      final cam = meta.cameraFor(kThumbSize);
      for (final p in [
        [0.0, 0.0, 0.0],
        [60.0, 30.0, 20.0],
        [60.0, 0.0, 0.0],
        [0.0, 30.0, 20.0],
      ]) {
        final (x, y, _) = cam.project(
          p[0],
          p[1],
          p[2],
          kThumbSize.center(Offset.zero),
        );
        expect(x, inInclusiveRange(10, 470), reason: '$p → $x');
        expect(y, inInclusiveRange(10, 310), reason: '$p → $y');
      }
      c.dispose();
    },
    skip: skip,
  );

  testWidgets('проект открывается из карточки и закрывается в неё', (t) async {
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    if (!core!.has3d) return;
    final dir = Directory.systemTemp.createTempSync('bs_cards').path;
    // проект с телом и превью-изометрией
    final doc = core!.newDocument(name: 'Брусок');
    final c0 = EditorController(core: core!, doc: doc, path: '$dir/a.bsk')
      ..startFirstSketch();
    c0.session!.addRect(const Vec2(0, 0), const Vec2(40, 20));
    c0.setTool(SketchTool.select);
    await settle(t, c0);
    final profs = c0.profiles.map((p) => p.id).toSet();
    c0.acceptSketch(autoExtrude: false);
    await settle(t, c0);
    c0.startExtrude(c0.lastSketchId, profs);
    c0.updateOperation((o) => o.distance = '10 mm');
    expect(c0.commitOperation(), isTrue);
    await settle(t, c0);
    final thumb = (await t.runAsync(() => renderModelThumbnail(c0.doc)))!;
    c0.doc.setThumbnailPng(thumb.$1);
    await t.runAsync(() => c0.doc.save('$dir/a.bsk'));
    c0.dispose();

    final settings = AppSettings.memory();
    final library = ProjectLibrary(core: core!, store: DiskStore(), dir: dir);
    await t.pumpWidget(
      BlueSketchApp(core: core!, settings: settings, library: library),
    );
    for (var i = 0; i < 20 && library.entries.isEmpty; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await t.pump();
    }
    await t.pumpAndSettle();
    expect(library.entries, hasLength(1));
    expect(library.entries.first.thumbnail, isNotNull);
    expect(
      ThumbMeta.fromPng(library.entries.first.thumbnail!),
      isNotNull,
      reason: 'камера в превью',
    );

    await t.tap(find.text('Брусок'));
    for (
      var i = 0;
      i < 10 && find.byType(EditorScreen).evaluate().isEmpty;
      i++
    ) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await t.pump();
    }
    expect(find.byType(EditorScreen), findsOneWidget);
    // кадры перехода в файлы для просмотра глазами: BS_FRAMES=/папка
    final frames = Platform.environment['BS_FRAMES'];
    Future<void> shot(String name) async {
      if (frames == null) return;
      final el = find.byType(BlueSketchApp).evaluate().first;
      final png = await t.runAsync(() async {
        final img = await captureImage(el);
        final b = await img.toByteData(format: ui.ImageByteFormat.png);
        return b!.buffer.asUint8List();
      });
      File('$frames/$name.png').writeAsBytesSync(png!);
    }

    // середина роста: весь блок карточки больше карточки, но меньше экрана
    for (var k = 1; k <= 4; k++) {
      await t.pump(
        Duration(milliseconds: ProjectRoute.duration.inMilliseconds ~/ 5),
      );
      await shot('open_$k');
    }
    await t.pump(const Duration(milliseconds: 2500));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);

    // закрыть: камера к превью, затем окно — в карточку
    await t.tap(button('К проектам').first);
    if (frames != null) {
      for (
        var k = 0;
        k < 30 && find.byType(ProjectCardFace).evaluate().length < 2;
        k++
      ) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await t.pump(const Duration(milliseconds: 16));
      }
      for (var k = 1; k <= 4; k++) {
        await t.pump(
          Duration(milliseconds: ProjectRoute.duration.inMilliseconds ~/ 5),
        );
        await shot('close_$k');
      }
    }
    for (
      var i = 0;
      i < 80 && find.byType(EditorScreen).evaluate().isNotEmpty;
      i++
    ) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await t.pump(const Duration(milliseconds: 60));
    }
    await t.pumpAndSettle();
    expect(find.byType(EditorScreen), findsNothing);
    expect(find.text('Брусок'), findsOneWidget);
    expect(t.takeException(), isNull);

    // меню карточки: текст модели — после пересчёта, без «dirty»
    String? copied;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData')
          copied = (call.arguments as Map)['text'] as String?;
        return null;
      },
    );
    addTearDown(
      () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final msg = await t.runAsync(
      () => runCardAction(library, library.entries.first, CardAction.copyText),
    );
    expect(msg, 'Текст модели скопирован');
    expect(copied, contains('Extrude'));
    expect(copied, isNot(contains('dirty')));
  }, skip: skip);

  testWidgets('лист с видами и разрезом на настоящем ядре', (t) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final c = editor();
    if (!core!.has3d) return;
    // пластина с отверстием
    final rect = c.session!.addRect(const Vec2(0, 0), const Vec2(60, 40));
    final hole = c.session!.addCircle(const Vec2(30, 20), 8);
    // размеры чертежа модели — должны попасть на лист
    c.session!.addDimension(
      SkConstraintType.distance,
      [rect[0]],
      expr: '60',
      label: const Vec2(30, -8),
    );
    c.session!.addDimension(
      SkConstraintType.diameter,
      [hole],
      expr: '16',
      label: const Vec2(45, 30),
    );
    final profs = c.session!
        .profiles()
        .where((p) => p.holes.isNotEmpty)
        .map((p) => p.id)
        .toSet();
    c.acceptSketch(autoExtrude: false);
    c.startExtrude(c.lastSketchId, profs);
    c.updateOperation((o) => o.distance = '15 mm');
    c.commitOperation();
    await t.pumpWidget(const SizedBox());
    await settle(t, c);
    expect(c.bodyCount, 1);

    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(GlassPalette.light),
        home: GlassScope(
          palette: GlassPalette.light,
          child: DrawingScreen(doc: c.doc, title: 'Пластина'),
        ),
      ),
    );
    final st = t.state<DrawingScreenState>(find.byType(DrawingScreen));
    for (var i = 0; i < 100 && st.loading; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await t.pump();
    }
    expect(st.error, isNull);
    final v = st.views!;
    expect(v.front!.bbox, [0, 0, 60, 15]);
    expect(v.top!.bbox, [0, 0, 60, 40]);
    expect(
      v.front!.hidden,
      isNotEmpty,
      reason: 'отверстие на главном виде — невидимыми',
    );

    expect(
      v.top!.centerMarks,
      hasLength(1),
      reason: 'центровая метка отверстия на виде сверху',
    );
    expect(v.top!.centerMarks.first[2], closeTo(8, 1e-6));
    expect(
      v.front!.centerLines,
      hasLength(1),
      reason: 'осевая отверстия на главном виде',
    );
    // заданные размеры чертежа модели — на листе (вид сверху)
    expect(
      v.dims.map((d) => d.type),
      containsAll([SkConstraintType.distance, SkConstraintType.diameter]),
    );

    // разрез через ось отверстия
    st.o.section = true;
    await t.runAsync(() => st.widgetUpdateSection());
    await t.pump();
    expect(
      st.views!.front!.sections,
      hasLength(2),
      reason: 'две области сечения по сторонам отверстия',
    );
    expect(st.views!.sectionOrigin![1], closeTo(20, 1e-9));

    final l = layoutSheet(st.views!, st.o);
    expect(
      l.scale,
      2.5,
      reason: '(60 + 40) × 2,5 + промежуток помещается на A3, 4:1 — уже нет',
    );
    // картинка для глаз: /tmp/bluesketch_sheet.png
    await t.runAsync(() async {
      final pic = recordSheet(
        l,
        st.views!,
        st.o,
        title: 'Пластина',
        pxPerMm: 4,
      );
      final img = await pic.toImage(
        (l.size.width * 4).round(),
        (l.size.height * 4).round(),
      );
      final png = await img.toByteData(format: ui.ImageByteFormat.png);
      await File('/tmp/bluesketch_sheet.png')
          .writeAsBytes(png!.buffer.asUint8List());
    });
    // прозрачный фон, чёрные линии: угол листа прозрачен, рамка — чёрная
    st.o.background = SheetBackground.transparent;
    st.o.darkInk = true;
    await t.runAsync(() async {
      final pic = recordSheet(
        l,
        st.views!,
        st.o,
        title: 'Пластина',
        pxPerMm: 4,
      );
      final w = (l.size.width * 4).round(), h = (l.size.height * 4).round();
      final img = await pic.toImage(w, h);
      final raw = (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      expect(raw.getUint8(3), 0, reason: 'угол листа прозрачный');
      // рамка: 20 мм слева, линия 0,5 мм → x ≈ 80 px, середина высоты
      final y = h ~/ 2;
      var dark = false;
      for (var x = 76; x <= 84; x++) {
        final o = (y * w + x) * 4;
        if (raw.getUint8(o + 3) > 200 && raw.getUint8(o) < 60) dark = true;
      }
      expect(dark, isTrue, reason: 'чёрная линия рамки');
      final png = await pictureToPng(
        recordSheet(l, st.views!, st.o, title: 'Пластина', pxPerMm: 4),
        w,
        h,
      );
      await File('/tmp/bluesketch_sheet_transparent.png').writeAsBytes(png);
    });
    st.o.background = SheetBackground.blue;
    // лист сохраняется в проекте и восстанавливается после открытия
    st.o.format = SheetFormat.a4;
    st.o.dims = false;
    st.persistForTest();
    final dir = await t.runAsync(
      () => Directory.systemTemp.createTemp('bs_sheet'),
    );
    final path = '${dir!.path}/Лист.bsk';
    await t.runAsync(() => c.doc.save(path));
    expect(
      c.doc.listEntries('drawings/').map((e) => e.name),
      contains('drawings/sheet1.json'),
    );
    await t.pumpWidget(const SizedBox());
    c.dispose();
    final (d2, _) = (await t.runAsync(() => core!.open(path)))!;
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(GlassPalette.light),
        home: GlassScope(
          palette: GlassPalette.light,
          child: DrawingScreen(doc: d2, title: 'Пластина'),
        ),
      ),
    );
    final st2 = t.state<DrawingScreenState>(find.byType(DrawingScreen));
    expect(st2.o.format, SheetFormat.a4);
    expect(st2.o.section, isTrue);
    expect(st2.o.dims, isFalse);
    for (var i = 0; i < 100 && st2.loading; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await t.pump();
    }
    expect(
      st2.views?.front?.sections,
      hasLength(2),
      reason: 'разрез восстановлен',
    );
    // ASME: третий угол — вид сверху над главным, вид справа справа от
    // него, формат B, размеры в дюймах; ISO — первый угол, A3, рамка 10 мм
    await t.runAsync(() => st2.setStandardForTest(DrawingStandard.asme));
    for (var i = 0; i < 100 && st2.loading; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await t.pump();
    }
    expect(st2.o.format, SheetFormat.ansiA, reason: 'A4 → A');
    st2.o.format = SheetFormat.ansiB;
    st2.o.section = false;
    final la = layoutSheet(st2.views!, st2.o);
    expect(
      la.top!.rect.bottom,
      lessThan(la.front!.rect.top),
      reason: 'вид сверху над главным',
    );
    expect(
      la.left!.rect.left,
      greaterThan(la.front!.rect.right),
      reason: 'вид справа — справа',
    );
    // по умолчанию — мм (0.28); дюймы — по выбору
    expect(SheetPainter.dimText(12.7, st2.o), '12.7');
    st2.o.units = DrawingUnits.inch;
    expect(SheetPainter.dimText(25.4 * 0.5, st2.o), '.500');
    expect(SheetPainter.dimText(60, st2.o), '2.362');
    await t.runAsync(() async {
      final pic = recordSheet(
        la,
        st2.views!,
        st2.o,
        title: 'Plate',
        pxPerMm: 4,
      );
      final img = await pic.toImage(
        (la.size.width * 4).round(),
        (la.size.height * 4).round(),
      );
      final png = await img.toByteData(format: ui.ImageByteFormat.png);
      await File('/tmp/bluesketch_sheet_asme.png')
          .writeAsBytes(png!.buffer.asUint8List());
    });
    await t.runAsync(() => st2.setStandardForTest(DrawingStandard.iso));
    for (var i = 0; i < 100 && st2.loading; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await t.pump();
    }
    expect(st2.o.format, SheetFormat.a3);
    final li = layoutSheet(st2.views!, st2.o);
    expect(
      li.top!.rect.top,
      greaterThan(li.front!.rect.bottom),
      reason: 'первый угол',
    );
    expect(li.frame.top, 10);
    expect(SheetPainter.dimText(12.5, st2.o), '12,5');
    await t.runAsync(() async {
      final pic = recordSheet(
        li,
        st2.views!,
        st2.o,
        title: 'Plate',
        pxPerMm: 4,
      );
      final img = await pic.toImage(
        (li.size.width * 4).round(),
        (li.size.height * 4).round(),
      );
      final png = await img.toByteData(format: ui.ImageByteFormat.png);
      await File('/tmp/bluesketch_sheet_iso.png')
          .writeAsBytes(png!.buffer.asUint8List());
    });
    await t.pumpWidget(const SizedBox());
    d2.close();
    await t.runAsync(() => dir.delete(recursive: true));
  }, skip: skip);

  testWidgets(
    '3D: касание выбирает область и линию чертежа, выдавливание берёт область',
    (t) async {
      t.view.physicalSize = const Size(1280, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final c = editor();
      if (!core!.has3d) return;
      c.session!.addRect(const Vec2(0, 0), const Vec2(40, 20));
      c.session!.addCircle(const Vec2(10, 10), 4);
      c.acceptSketch(autoExtrude: false);
      await t.pumpWidget(host(c, AppSettings.memory()));
      await settle(t, c);
      expect(c.mode, EditorMode.model);
      final sk = c.pickableSketches;
      expect(sk, hasLength(1));
      expect(sk.first.curves.length, 5);
      expect(sk.first.profiles.length, 2);
      final view = t.state<ModelViewState>(find.byType(ModelView));
      final cam = view.widget.camera.value;
      final box = t.renderObject<RenderBox>(find.byType(ModelView));
      final center = box.size.center(Offset.zero);
      Offset at(double x, double y) {
        final (sx, sy, _) = cam.project(x, y, 0, center);
        return box.localToGlobal(Offset(sx, sy));
      }

      // внутри прямоугольника, вне окружности: внешняя область с отверстием
      await t.tapAt(at(30, 10));
      await t.pump(const Duration(milliseconds: 400));
      expect(c.sketchPicks, hasLength(1));
      final outer = c.sketchPicks.single;
      expect(outer.profile, isNotNull);
      // внутри окружности — маленькая область
      await t.tapAt(at(10, 10));
      await t.pump(const Duration(milliseconds: 400));
      expect(c.sketchPicks, hasLength(2));
      expect(c.sketchPicks.last.profile, isNot(outer.profile));
      // по нижней стороне — линия
      await t.tapAt(at(25, 0));
      await t.pump(const Duration(milliseconds: 400));
      expect(c.sketchPicks.where((p) => p.entity != null), hasLength(1));
      // выдавливание: только выбранные области
      EditorCommands(
        c,
        onAccept: () {},
        onExport: () {},
        onShortcuts: () {},
        onSettings: () {},
        onFit: () {},
        onBack: () {},
      ).extrude.run!();
      await settle(t, c);
      expect(c.operation?.type, FeatureType.extrude);
      expect(c.operation!.profiles, hasLength(2));
      expect(c.sketchPicks, isEmpty);
      // касание области в операции — выключает её
      await t.tapAt(at(10, 10));
      await t.pump(const Duration(milliseconds: 400));
      expect(c.operation!.profiles, hasLength(1));
      c.dispose();
    },
    skip: skip,
  );

  testWidgets(
    'операция: кнопки выбора, область другого чертежа, выдавливание по пути',
    (t) async {
      t.view.physicalSize = const Size(1280, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final c = editor();
      if (!core!.has3d) return;
      c.session!.addRect(const Vec2(0, 0), const Vec2(20, 20));
      c.acceptSketch(autoExtrude: false);
      await t.pumpWidget(host(c, AppSettings.memory()));
      await settle(t, c);
      final sk1 = c.lastSketchId;
      c.newSketch(plane: 'origin/xz');
      await settle(t, c);
      c.session!.addLine(const Vec2(10, 0), const Vec2(10, 40));
      c.acceptSketch(autoExtrude: false);
      await settle(t, c);
      final sk2 = c.lastSketchId;
      expect(sk2, isNot(sk1));
      // выдавливание стартует с последнего чертежа — в нём нет контуров
      final cmds = EditorCommands(
        c,
        onAccept: () {},
        onExport: () {},
        onShortcuts: () {},
        onSettings: () {},
        onFit: () {},
        onBack: () {},
      );
      cmds.extrude.run!();
      await settle(t, c);
      expect(c.operation!.sketchId, sk2);
      expect(c.operation!.profiles, isEmpty);
      expect(
        find.byKey(const ValueKey('pick-profiles')),
        findsOneWidget,
        reason: 'кнопка «Контур»',
      );
      expect(
        find.byKey(const ValueKey('pick-direction')),
        findsOneWidget,
        reason: 'кнопка «Направление»',
      );
      final view = t.state<ModelViewState>(find.byType(ModelView));
      final box = t.renderObject<RenderBox>(find.byType(ModelView));
      Offset at(List<double> w) {
        final cam = view.widget.camera.value;
        final (sx, sy, _) = cam.project(
          w[0],
          w[1],
          w[2],
          box.size.center(Offset.zero),
        );
        return box.localToGlobal(Offset(sx, sy));
      }

      // контур: касание области первого чертежа — операция переходит на него
      expect(
        c.pickableSketches.every((s) => s.curves.isEmpty),
        isTrue,
        reason: 'в режиме «Контур» линии не мешают',
      );
      await t.tapAt(at([16, 5, 0]));
      await settle(t, c);
      expect(c.operation!.sketchId, sk1);
      expect(c.operation!.profiles, hasLength(1));
      // по пути: протягивание, касание линии второго чертежа — путь
      c.extrudeAlongPath();
      await settle(t, c);
      expect(c.operation!.type, FeatureType.sweep);
      expect(c.operation!.pickTarget, 'path');
      expect(c.operation!.profiles, hasLength(1));
      final line = c.pickableSketches
          .firstWhere((s) => s.sketchId == sk2)
          .curves
          .single
          .pts;
      await t.tapAt(
        at([for (var k = 0; k < 3; k++) (line[0][k] + line[1][k]) / 2]),
      );
      await settle(t, c);
      expect(c.operation!.path, hasLength(1), reason: 'message: ${c.message}');
      expect(c.commitOperation(), isTrue);
      await settle(t, c);
      expect(
        c.bodyCount,
        1,
        reason: '${c.timeline.features.last.status} ${c.message}',
      );
      c.dispose();
    },
    skip: skip,
  );

  testWidgets(
    'инструменты 0.14: примитив, оболочка касанием грани, отверстие, лофт, труба',
    (t) async {
      t.view.physicalSize = const Size(1280, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final c = editor();
      if (!core!.has3d) return;
      c.session!.addPoint(const Vec2(10, 10));
      c.acceptSketch(autoExtrude: false);
      await t.pumpWidget(host(c, AppSettings.memory()));
      await settle(t, c);
      final cmds = EditorCommands(
        c,
        onAccept: () {},
        onExport: () {},
        onShortcuts: () {},
        onSettings: () {},
        onFit: () {},
        onBack: () {},
      );
      // параллелепипед 20×20×20 от начала
      cmds.box.run!();
      await settle(t, c);
      expect(c.operation!.ready, isTrue);
      expect(find.text('Ширина'), findsOneWidget);
      expect(c.commitOperation(), isTrue);
      await settle(t, c);
      expect(c.bodyCount, 1);
      // оболочка: верхняя грань касанием
      cmds.shell.run!();
      await settle(t, c);
      expect(c.operation!.ready, isFalse);
      final view = t.state<ModelViewState>(find.byType(ModelView));
      final box = t.renderObject<RenderBox>(find.byType(ModelView));
      final cam = view.widget.camera.value;
      final (sx, sy, _) = cam.project(10, 10, 20, box.size.center(Offset.zero));
      await t.tapAt(box.localToGlobal(Offset(sx, sy)));
      await settle(t, c);
      expect(
        (c.operation!.values['faces'] as List),
        hasLength(1),
        reason: 'message: ${c.message}',
      );
      expect(c.commitOperation(), isTrue);
      await settle(t, c);
      expect(c.timeline.features.last.status, FeatureStatus.ok);
      // отверстие по точке первого чертежа
      cmds.hole.run!();
      await settle(t, c);
      expect(c.operation!.values['sketch'], isNotNull);
      c.setSpecValue('extent', 'through_all');
      expect(c.commitOperation(), isTrue);
      await settle(t, c);
      expect(
        c.timeline.features.last.status,
        FeatureStatus.ok,
        reason: c.message,
      );
      // труба по линии нового чертежа
      c.newSketch(plane: 'origin/xz');
      await settle(t, c);
      c.session!.addLine(const Vec2(50, 0), const Vec2(50, 30));
      c.acceptSketch(autoExtrude: false);
      await settle(t, c);
      final ln = c.sketches3d
          .firstWhere((s) => s.sketchId == c.lastSketchId)
          .curves
          .single;
      c.pickSketch(SketchPick.curve(c.lastSketchId, ln.id));
      cmds.pipe.run!();
      await settle(t, c);
      expect((c.operation!.values['path'] as List), hasLength(1));
      expect(c.commitOperation(), isTrue);
      await settle(t, c);
      expect(
        c.timeline.features.last.status,
        FeatureStatus.ok,
        reason: c.message,
      );
      c.dispose();
    },
    skip: skip,
  );

  testWidgets('опоры 0.15: плоскость под углом, точка в вершине, ПСК', (
    t,
  ) async {
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final c = editor();
    if (!core!.has3d) return;
    c.acceptSketch(autoExtrude: false);
    await t.pumpWidget(host(c, AppSettings.memory()));
    await settle(t, c);
    final cmds = EditorCommands(
      c,
      onAccept: () {},
      onExport: () {},
      onShortcuts: () {},
      onSettings: () {},
      onFit: () {},
      onBack: () {},
    );
    cmds.box.run!();
    await settle(t, c);
    expect(c.commitOperation(), isTrue);
    await settle(t, c);
    // плоскость под углом: чипы начала координат
    c.startDatumMode(DatumMode.of(FeatureType.plane, 'angle')!);
    expect(c.operation!.ready, isFalse);
    c.fillDatum('origin/xy', DatumSlot.plane);
    c.fillDatum('origin/x', DatumSlot.axis);
    expect(c.operation!.ready, isTrue);
    c.updateOperation((o) => o.distance = '30 deg');
    expect(c.commitOperation(), isTrue);
    await settle(t, c);
    expect(
      c.timeline.features.last.status,
      FeatureStatus.ok,
      reason: c.message,
    );
    // правка восстанавливает режим и опоры
    c.editFeature(c.timeline.features.last);
    await settle(t, c);
    expect(c.operation!.datum?.mode, 'angle');
    expect(c.operation!.datumRefs, ['origin/xy', 'origin/x']);
    c.cancelOperation();
    // точка в вершине: вершины тела — кандидаты касания
    c.startDatumMode(DatumMode.of(FeatureType.point, 'vertex')!);
    final vx = c.axisCandidates
        .where((l) => l.ref.startsWith('vertex:'))
        .toList();
    expect(vx, hasLength(8));
    c.pickAxis(vx.first);
    expect(c.operation!.ready, isTrue);
    expect(c.commitOperation(), isTrue);
    await settle(t, c);
    expect(
      c.timeline.features.last.status,
      FeatureStatus.ok,
      reason: c.message,
    );
    // ПСК в начале координат
    cmds.ucs.run!();
    await settle(t, c);
    expect(c.commitOperation(), isTrue);
    await settle(t, c);
    expect(
      c.timeline.features.last.status,
      FeatureStatus.ok,
      reason: c.message,
    );
    expect(
      c.planeChoices.where(
        (p) => p.$1.endsWith('/xy') && p.$1.startsWith('feature:'),
      ),
      isNotEmpty,
      reason: 'плоскости ПСК доступны для чертежа',
    );
    c.dispose();
  }, skip: skip);

  testWidgets(
    'правка чертежа 0.16: обрезать, скругление угла, смещение, копия',
    (t) async {
      t.view.physicalSize = const Size(1280, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final c = editor();
      final sk = c.session!;
      final rect = sk.addRect(const Vec2(0, 0), const Vec2(40, 20));
      final cross = sk.addLine(const Vec2(20, -10), const Vec2(20, 30));
      await t.pumpWidget(host(c, AppSettings.memory()));
      await t.pumpAndSettle();
      c.setTool(SketchTool.select);
      // обрезать: выступ поперечного отрезка над прямоугольником
      c.setEditTool('trim');
      expect(c.hint, contains('убрать'));
      c.editAt(const Vec2(20, 27), 1.5);
      final crossE = c.sketch.entity(cross);
      expect(crossE, isNotNull);
      expect(
        math.max(crossE!.g[1], crossE.g[3]),
        closeTo(20, 1e-6),
        reason: 'верх обрезан по стороне',
      );
      // скругление угла: нижняя и левая стороны
      c.setEditTool('fillet');
      final curves0 = c.sketch.curves.length;
      c.editAt(const Vec2(10, 0), 1.5);
      expect(c.editFirst, isNotNull);
      c.editAt(const Vec2(0, 10), 1.5);
      expect(c.message, isNull);
      expect(c.sketch.curves.length, curves0 + 1, reason: 'дуга скругления');
      expect(
        c.sketch.entities.where((e) => e.type == SkEntityType.arc),
        hasLength(1),
      );
      // смещение: касание стороны — цепочка, второе касание — сторона и расстояние
      c.setEditTool('offset');
      c.editAt(const Vec2(40, 10), 1.5);
      expect(c.offsetIds.length, greaterThan(1), reason: 'вся цепочка');
      final before = c.sketch.curves.length;
      c.editAt(const Vec2(45, 10), 1.5);
      expect(c.message, isNull);
      expect(c.sketch.curves.length, greaterThan(before));
      // копия со сдвигом
      c.cancelTool();
      c.selection
        ..clear()
        ..add(rect.first);
      final n = c.sketch.curves.length;
      expect(c.transformSelection(move: const Vec2(0, 50), copy: true), isTrue);
      expect(c.sketch.curves.length, n + 1);
      c.dispose();
    },
    skip: skip,
  );

  testWidgets(
    'кривые 0.17: эллипс, сплайн двойным касанием, коническая, переход, выдавливание эллипса',
    (t) async {
      t.view.physicalSize = const Size(1280, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final c = editor();
      await t.pumpWidget(host(c, AppSettings.memory()));
      await t.pumpAndSettle();
      // эллипс тремя касаниями (через контроллер)
      c.setTool(SketchTool.ellipse);
      c.place(const Vec2(0, 0), 0.01);
      c.place(const Vec2(20, 0), 0.01);
      c.place(const Vec2(3, 8), 0.01);
      expect(c.message, isNull);
      final el = c.sketch.entities
          .where((e) => e.type == SkEntityType.ellipse)
          .single;
      expect(el.g[2], closeTo(20, 1e-6));
      expect(el.g[3], closeTo(8, 1e-6));
      expect(el.poly, isNotNull, reason: 'полилиния из ядра');
      expect(c.profiles, hasLength(1), reason: 'эллипс — замкнутая область');
      // сплайн: точки и завершение
      c.setTool(SketchTool.spline);
      for (final p in const [
        Vec2(40, 0),
        Vec2(50, 10),
        Vec2(60, 0),
        Vec2(70, 10),
      ]) {
        c.place(p, 0.01);
      }
      c.finishSpline();
      expect(c.message, isNull);
      final sp = c.sketch.entities
          .where((e) => e.type == SkEntityType.spline)
          .single;
      expect(sp.poly!.length, greaterThan(10));
      expect(sp.poles, isNotNull);
      // коническая
      c.setTool(SketchTool.conic);
      c.place(const Vec2(0, 40), 0.01);
      c.place(const Vec2(20, 40), 0.01);
      c.place(const Vec2(10, 55), 0.01);
      expect(c.message, isNull);
      expect(
        c.sketch.entities.where((e) => e.type == SkEntityType.spline),
        hasLength(2),
      );
      // переход между двумя отрезками
      final l1 = c.session!.addLine(const Vec2(100, 0), const Vec2(110, 0));
      final l2 = c.session!.addLine(const Vec2(120, 10), const Vec2(130, 10));
      c.setTool(SketchTool.select);
      c.setEditTool('blend');
      c.editAt(const Vec2(109, 0), 0.5);
      c.editAt(const Vec2(121, 10), 0.5);
      expect(c.message, isNull);
      expect(
        c.sketch.entities.where((e) => e.type == SkEntityType.spline),
        hasLength(3),
      );
      expect(c.sketch.entity(l1), isNotNull);
      expect(c.sketch.entity(l2), isNotNull);
      // картинка рисуется без ошибок
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      // выдавливание эллипса
      if (core!.has3d) {
        c.acceptSketch(autoExtrude: true);
        await settle(t, c);
        expect(c.operation, isNotNull);
        final ep = c.doc
            .sketchProfiles(c.lastSketchId)
            .where((p) => p.area > 400)
            .map((p) => p.id)
            .toSet();
        c.updateOperation(
          (o) => o.profiles
            ..clear()
            ..addAll(ep),
        );
        expect(c.commitOperation(), isTrue);
        await settle(t, c);
        expect(
          c.timeline.features.last.status,
          FeatureStatus.ok,
          reason: c.message,
        );
        // без сессии (0.18): сплайн закрытого чертежа выбирается в 3D
        final snap = c.doc.sketchSnapshot(c.lastSketchId);
        expect(snap.entity(sp.id)?.poly, isNotNull);
        expect(
          c.sketches3d.expand((x) => x.curves).any((cv) => cv.id == sp.id),
          isTrue,
        );
      }
      c.dispose();
    },
    skip: skip,
  );

  testWidgets(
    'измерение: угол между рёбрами, площадь и периметр грани, окружность',
    (t) async {
      t.view.physicalSize = const Size(1280, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final c = editor();
      if (!core!.has3d) return;
      c.session!.addRect(const Vec2(0, 0), const Vec2(40, 20));
      c.session!.addCircle(const Vec2(10, 10), 4);
      c.acceptSketch(autoExtrude: true);
      await t.pumpWidget(host(c, AppSettings.memory()));
      await settle(t, c);
      // только прямоугольник с отверстием — у тела есть круглое ребро
      final outer = c.doc
          .sketchProfiles(c.lastSketchId)
          .reduce((a, b) => a.area > b.area ? a : b)
          .id;
      c.updateOperation(
        (o) => o.profiles
          ..clear()
          ..add(outer),
      );
      c.commitOperation();
      await settle(t, c);
      final s = c.scene!;
      final b = s.bodies.first;
      // верхняя грань (нормаль +Z) и рёбра по X и по Y
      var top = -1;
      for (var f = 0; f < b.nFaces; f++) {
        final i = s.faceInfo(0, f);
        if (i.planar && i.normal != null && i.normal![2] > 0.99) top = f;
      }
      int edgeAlong(int axis, {bool round = false}) {
        for (var sg = 0; sg < b.segEdge.length; sg++) {
          final p = b.edgePositions;
          final d = [
            for (var k = 0; k < 3; k++)
              (p[sg * 6 + 3 + k] - p[sg * 6 + k]).abs(),
          ];
          final straight = d.where((x) => x > 1e-6).length == 1;
          if (!round && straight && d[axis] > 1) return b.segEdge[sg];
          if (round &&
              d.where((x) => x > 1e-3).length >= 2 &&
              p[sg * 6 + 2] > 5)
            return b.segEdge[sg];
        }
        return -1;
      }

      ModelPick e(int idx) =>
          ModelPick(PickKind.edge, b.bodyId, 0, idx, s.edgeRef(0, idx));
      c.toggleMeasure();
      c.pickInModel(
        ModelPick(PickKind.face, b.bodyId, 0, top, s.faceRef(0, top)),
      );
      final face = c.measureLines.join(' | ');
      expect(face, contains('Площадь грани: '));
      expect(face, contains('Периметр'));
      c.pickInModel(null);
      c.pickInModel(e(edgeAlong(0)));
      c.pickInModel(e(edgeAlong(1)));
      final ang = c.measureLines.join(' | ');
      expect(ang, contains('Угол между рёбрами: 90.00°'), reason: ang);
      c.pickInModel(null);
      // окружность: ребро из многих отрезков на верхней плоскости
      final segs = <int, int>{};
      for (var sg = 0; sg < b.segEdge.length; sg++) {
        if (b.edgePositions[sg * 6 + 2] > 5)
          segs[b.segEdge[sg]] = (segs[b.segEdge[sg]] ?? 0) + 1;
      }
      final round = segs.entries.firstWhere((x) => x.value >= 8).key;
      c.pickInModel(e(round));
      final circ = c.measureLines.join(' | ');
      expect(circ, matches(RegExp(r'[Дд]иаметр:? 8 mm')), reason: circ);
      c.dispose();
    },
    skip: skip,
  );

  testWidgets(
    '0.19: копии массива получают размеры оригинала, правка на копии меняет все',
    (t) async {
      t.view.physicalSize = const Size(1280, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final c = editor();
      await t.pumpWidget(host(c, AppSettings.memory()));
      await t.pumpAndSettle();
      final ids = c.session!.addRect(const Vec2(0, 0), const Vec2(10, 5));
      c.session!.addDimension(
        SkConstraintType.distance,
        [ids[0]],
        expr: '10',
        label: const Vec2(5, -3),
      );
      c.setTool(SketchTool.select);
      c.selection
        ..clear()
        ..addAll(ids);
      c.patternGridSelection(3, 20, 1, 0);
      await settle(t, c);
      expect(c.message, isNull);
      final copies = c.sketch.constraints
          .where((x) => x.pattern && x.type.isDimension)
          .toList();
      expect(copies, hasLength(2));
      // приглушённые размеры рисуются без ошибок
      expect(t.takeException(), isNull);
      expect(c.setDimensionExpr(copies.first.id, '14'), isNull);
      await settle(t, c);
      final widths = [
        for (final e in c.sketch.entities)
          if (e.type == SkEntityType.line && (e.p0.y - e.p1.y).abs() < 1e-6)
            (e.p1.x - e.p0.x).abs(),
      ];
      expect(
        widths.where((w) => (w - 14).abs() < 1e-6).length,
        greaterThanOrEqualTo(6),
        reason: '$widths',
      );
      c.dispose();
    },
    skip: skip,
  );

  testWidgets(
    '0.20: значок ограничения выбирается касанием и удаляется; большой массив рисуется быстро',
    (t) async {
      t.view.physicalSize = const Size(1280, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final c = editor();
      await t.pumpWidget(host(c, AppSettings.memory()));
      await t.pumpAndSettle();
      final ids = c.session!.addRect(const Vec2(0, 0), const Vec2(10, 5));
      c.session!.addCircle(const Vec2(5, 2.5), 1);
      c.setTool(SketchTool.select);
      await t.pumpAndSettle();
      // значок «H» нижней стороны: касание выбирает ограничение
      final state = t.state<SketchCanvasState>(find.byType(SketchCanvas));
      final h = c.sketch.constraints.firstWhere(
        (x) => x.type == SkConstraintType.horizontal && x.refs.contains(ids[0]),
      );
      final box = t.renderObject<RenderBox>(find.byType(SketchCanvas));
      final spot = state.debugGlyphSpot(h.id);
      expect(c.selection, isEmpty);
      expect(spot, isNotNull);
      await t.tapAt(box.localToGlobal(spot!));
      await t.pump(const Duration(milliseconds: 400));
      expect(c.selection, {h.id});
      await t.sendKeyEvent(LogicalKeyboardKey.delete);
      await t.pumpAndSettle();
      expect(c.sketch.constraints.any((x) => x.id == h.id), isFalse);
      // сетка 31×31: кадр перетаскивания и отрисовка
      c.selection
        ..clear()
        ..addAll([
          ...ids,
          c.sketch.entities.lastWhere((e) => e.type == SkEntityType.circle).id,
        ]);
      c.patternGridSelection(31, 15, 31, 10);
      await t.pumpAndSettle();
      expect(c.message, isNull);
      expect(
        c.sketch.entities.where((e) => e.type == SkEntityType.circle).length,
        961,
      );
      state.fitAll();
      await t.pump();
      // перетаскивание угла оригинала: решение + снимок + кадр
      final corner = c.sketch.entity(ids[1])!.p1;
      expect(c.dragBegin(corner, 0.5), isTrue);
      // кадр перетаскивания: решение, снимок и отрисовка (без накладных
      // расходов тестового pump)
      var tm = 0;
      for (var k = 1; k <= 5; k++) {
        final w = Stopwatch()..start();
        c.dragMove(corner + Vec2(0.2 * k, 0.1 * k));
        final rec = ui.PictureRecorder();
        state.debugRenderer!.paint(Canvas(rec), const Size(1280, 800));
        rec.endRecording();
        tm += w.elapsedMilliseconds;
        await t.pump();
      }
      c.dragEnd();
      await t.pump();
      // ignore: avoid_print
      print('кадр перетаскивания 961 экземпляра: ${tm / 5} мс (debug)');
      expect(tm / 5, lessThan(250));
      expect(c.profiles.length, greaterThan(900));
      expect(t.takeException(), isNull);
      c.dispose();
    },
    skip: skip,
  );
}
