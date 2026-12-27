import 'package:bluesketch/core/core_api.dart';
import 'package:bluesketch/core/mock_core.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('прямоугольник с двумя размерами → профиль → выдавливание', () {
    final core = MockCore();
    final doc = core.newDocument(name: 'Тест');
    final sk = doc.addFeature(FeatureType.sketch, {'plane': 'origin/xy'});
    final s = doc.openSketch(sk);
    final ids = s.addRect(const Vec2(0, 0), const Vec2(30, 20));
    expect(ids, hasLength(4));
    expect(s.snapshot.dof, 4);
    s.addDimension(SkConstraintType.distance, [ids[0]], expr: '40 mm', label: const Vec2(20, -5));
    s.addDimension(SkConstraintType.distance, [ids[1]], expr: 'd1 / 2', label: const Vec2(45, 10));
    final bottom = s.snapshot.entity(ids[0])!;
    expect(bottom.p0.distanceTo(bottom.p1), closeTo(40, 1e-9));
    final right = s.snapshot.entity(ids[1])!;
    expect(right.p0.distanceTo(right.p1), closeTo(20, 1e-9));
    expect(s.dimensions().last.formula, isTrue);
    expect(s.profiles(), hasLength(1));
    s.close();

    // скетч без сессии (API 0.2.0)
    expect(doc.sketchSnapshot(sk).curves, hasLength(4));
    final prof = doc.sketchProfiles(sk).single.id;
    doc.addFeature(FeatureType.extrude, {'sketch': sk, 'profiles': [prof], 'distance': '10 mm'});
    final scene = doc.acquireScene();
    expect(scene.bodies, hasLength(1));
    expect(scene.bodies.single.bboxMax[2], closeTo(10, 1e-9));
    scene.release();
    expect(doc.timeline().features.map((f) => f.type), [FeatureType.sketch, FeatureType.extrude]);
    expect(doc.params().where((p) => p.kind == ParamKind.feature), hasLength(1));
  });

  test('отмена в сессии и в документе', () {
    final core = MockCore();
    final doc = core.newDocument();
    final sk = doc.addFeature(FeatureType.sketch, {});
    final s = doc.openSketch(sk);
    s.addLine(const Vec2(0, 0), const Vec2(10, 0));
    expect(() => doc.undo(), throwsA(isA<CoreException>().having((e) => e.status, 'status', CoreStatus.busy)));
    s.undo();
    expect(s.snapshot.curves, isEmpty);
    s.redo();
    s.close();
    doc.undo();
    expect(doc.sketchSnapshot(sk).curves, isEmpty);
  });

  test('выражения: ошибка, цикл, единицы', () {
    final doc = MockCore().newDocument();
    expect(doc.evalExpr('25 + 5').value, 30);
    expect(doc.evalExpr('2 cm').value, 20);
    expect(doc.evalExpr('max(1,5; 3)', expected: ValueDim.length).value, 5);
    expect(() => doc.evalExpr('widht * 2'), throwsA(isA<CoreException>()));
    final a = doc.addParam('a', '10 mm');
    doc.addParam('b', 'a * 2');
    expect(() => doc.setParamExpr(a, 'b'), throwsA(isA<CoreException>()));
  });

  test('сохранение и открытие', () async {
    final io = MemoryStore();
    final core = MockCore(io: io);
    final doc = core.newDocument(name: 'Корпус');
    final sk = doc.addFeature(FeatureType.sketch, {});
    final s = doc.openSketch(sk);
    s.addCircle(const Vec2(0, 0), 5);
    s.close();
    await doc.save('/p/a.bsk');
    final info = await core.peek('/p/a.bsk');
    expect(info.name, 'Корпус');
    final (doc2, _) = await core.open('/p/a.bsk');
    expect(doc2.sketchSnapshot(sk).curves.single.type, SkEntityType.circle);
  });
}
