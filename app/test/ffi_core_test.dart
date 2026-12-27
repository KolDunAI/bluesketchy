// Проверка привязок к настоящему ядру. Запуск:
//   BLUESKETCH_LIB=/path/to/libbluesketch.so flutter test test/ffi_core_test.dart
// Без переменной тесты пропускаются (CI без собранного ядра).
import 'dart:io';

import 'package:bluesketch/core/core_api.dart';
import 'package:bluesketch/core/ffi_core.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final lib = Platform.environment['BLUESKETCH_LIB'];
  final skip = lib == null ? 'BLUESKETCH_LIB не задан' : null;
  late FfiCore core;

  setUpAll(() async {
    if (lib == null) return;
    core = FfiCore.open(lib);
    await core.init();
  });

  test('версия и документ', () {
    expect(core.apiVersion ~/ 100, greaterThanOrEqualTo(FfiCore.kApiMajorMinor));
    final doc = core.newDocument(name: 'Тест');
    expect(doc.name, 'Тест');
    expect(doc.timeline().features, isEmpty);
    doc.close();
  }, skip: skip);

  test('скетч: прямоугольник, размеры, профиль, undo', () {
    final doc = core.newDocument(name: 'T');
    final id = doc.addFeature(FeatureType.sketch, {'plane': 'origin/xy'});
    final s = doc.openSketch(id);
    expect(s.plane.normal, [0, 0, 1]);
    final snap0 = s.snapshot;
    expect(snap0.entity(kSkOrigin)?.external, isTrue);
    final hAxis = snap0.entity(kSkHAxis)!;
    expect(hAxis.type, SkEntityType.line);
    expect([hAxis.g[0], hAxis.g[1], hAxis.g[2], hAxis.g[3]], [0, 0, 1, 0]);
    expect(snap0.curves, isEmpty);
    final r = s.addRect(const Vec2(0, 0), const Vec2(40, 30));
    expect(r, hasLength(4));
    final d1 = s.addDimension(SkConstraintType.distance, [r[0]], label: const Vec2(20, -8));
    s.addDimension(SkConstraintType.distance, [r[1]], label: const Vec2(48, 15));
    s.setDimensionExpr(d1, '50 mm');
    final bottom = s.snapshot.entity(r[0])!;
    expect((bottom.p1 - bottom.p0).length, closeTo(50, 1e-6));
    final dims = s.dimensions();
    expect(dims.map((d) => d.display), contains('50 mm'));
    final profs = s.profiles();
    expect(profs, hasLength(1));
    expect(profs.first.area, closeTo(1500, 1e-3));
    expect(s.profileAt(const Vec2(10, 10)), profs.first.id);
    expect(s.pick(const Vec2(25, 0), 2), contains(r[0]));
    final sn = s.snap(const Vec2(0.3, 0.2), 2);
    expect(sn.isNone, isFalse);
    expect(s.applicableConstraints([r[0], r[2]]), contains(SkConstraintType.parallel));
    expect(s.undoState.canUndo, isTrue);
    // undo документа во время сессии — BUSY
    expect(() => doc.undo(), throwsA(isA<CoreException>().having((e) => e.status, 's', CoreStatus.busy)));
    s.close(commit: true);
    expect(doc.sketchSnapshot(id).entities.where((e) => e.id > 0), isNotEmpty);
    expect(doc.sketchProfiles(id), hasLength(1));
    expect(doc.sketchDimensions(id), hasLength(2));
    final scene = doc.acquireScene();
    expect(scene.sketches, isNotEmpty);
    expect(scene.datums, isNotEmpty);
    scene.release();
    expect(doc.undoState().canUndo, isTrue);
    doc.close();
  }, skip: skip);

  test('ошибки выражений и параметры', () {
    final doc = core.newDocument();
    final p = doc.addParam('width', '40 mm');
    expect(doc.evalExpr('width / 2', expected: ValueDim.length).value, closeTo(20, 1e-9));
    try {
      doc.evalExpr('widht + 1');
      fail('ожидалась ошибка');
    } on CoreException catch (e) {
      expect(e.status, isNot(CoreStatus.ok));
      expect(e.message, isNotEmpty);
    }
    doc.setParamExpr(p, '60 mm');
    expect(doc.params().firstWhere((x) => x.id == p).value, closeTo(60, 1e-9));
    expect(doc.formatValue(25, ValueDim.length), contains('25'));
    doc.close();
  }, skip: skip);

  test('сохранение, peek, открытие, буфер', () async {
    final dir = await Directory.systemTemp.createTemp('bs');
    final doc = core.newDocument(name: 'Корпус');
    final id = doc.addFeature(FeatureType.sketch, {'plane': 'origin/xy'});
    final s = doc.openSketch(id);
    s.addCircle(const Vec2(0, 0), 10);
    s.close();
    final path = '${dir.path}/Проект.bsk';
    await doc.save(path);
    final buf = await doc.saveBuffer();
    doc.close();
    final info = await core.peek(path);
    expect(info.name, 'Корпус');
    final (d2, _) = await core.open(path);
    expect(d2.timeline().features, hasLength(1));
    d2.close();
    final (d3, _) = await core.openBuffer(buf);
    expect(d3.sketchProfiles(id), hasLength(1));
    d3.close();
    expect(await core.thumbnail(path), isNull);
    await dir.delete(recursive: true);
  }, skip: skip);

  test('объединение не теряет часть тела при почти совпавших гранях', () async {
    final (doc, _) = await core.open('test/fixtures/join_volume.bsk');
    final height = doc.params().firstWhere((p) => p.name == 'height').id;
    for (final mm in [36.0, 50.0, 60.0, 40.0]) {
      doc.setParamExpr(height, '$mm mm');
      while (doc.timeline().computing) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect([
        for (final f in doc.timeline().features)
          if (f.status == FeatureStatus.error) f.name,
      ], isEmpty, reason: '$mm');
      final scene = doc.acquireScene();
      final b = scene.bodies.single;
      expect(b.bboxMax[1] - b.bboxMin[1], closeTo(mm, 0.05), reason: '$mm');
      final p = b.positions, q = b.indices;
      var vol = 0.0;
      for (var t = 0; t + 2 < q.length; t += 3) {
        final i = q[t] * 3, j = q[t + 1] * 3, k = q[t + 2] * 3;
        vol += p[i] * (p[j + 1] * p[k + 2] - p[j + 2] * p[k + 1]) / 6;
        vol -= p[i + 1] * (p[j] * p[k + 2] - p[j + 2] * p[k]) / 6;
        vol += p[i + 2] * (p[j] * p[k + 1] - p[j + 1] * p[k]) / 6;
      }
      // толщины и мелкие детали не зависят от высоты: объём растёт плавно,
      // потеря любой заметной части выбивается из этой кривой
      expect(vol / (mm * mm), closeTo(0.287 + 3.7 / mm, 0.003), reason: '$mm: $vol');
      scene.release();
    }
    doc.close();
  }, skip: skip, timeout: const Timeout(Duration(minutes: 2)));

  test('0.25: размер между окружностями и слитые точки', () {
    final doc = core.newDocument(name: 'T');
    final id = doc.addFeature(FeatureType.sketch, {'plane': 'origin/xy'});
    final s = doc.openSketch(id);
    final c1 = s.addCircle(const Vec2(0, 0), 5);
    final c2 = s.addCircle(const Vec2(30, 0), 5);
    final d = s.addDimension(SkConstraintType.distance, [c1, c2], label: const Vec2(15, 10));
    expect(s.snapshot.constraint(d)!.value, closeTo(20, 1e-6)); // зазор 30−5−5
    s.setDimensionExpr(d, '12 mm');
    final snap = s.snapshot;
    final a = snap.entity(c1)!, b = snap.entity(c2)!;
    expect(a.p0.distanceTo(b.p0) - a.radius - b.radius, closeTo(12, 1e-6));

    // две линии с общей точкой: одна из совпавших точек слита
    final l1 = s.addLine(const Vec2(0, 40), const Vec2(20, 40));
    final l2 = s.addLine(const Vec2(20, 40), const Vec2(20, 60));
    final e1 = s.snapshot.entity(l1)!, e2 = s.snapshot.entity(l2)!;
    final ends = [s.snapshot.entity(e1.pts[1])!, s.snapshot.entity(e2.pts[0])!];
    expect(ends.where((p) => p.merged), hasLength(1));
    s.close();
    doc.close();
  }, skip: skip);
}
