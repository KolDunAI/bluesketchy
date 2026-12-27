import 'package:bluesketch/canvas/blueprint_painter.dart';
import 'package:bluesketch/core/core_api.dart';
import 'package:flutter_test/flutter_test.dart';

SkEntity pt(int id, double x, double y) =>
    SkEntity(id: id, type: SkEntityType.point, flags: 0, g: [x, y]);
SkEntity ln(int id, double x1, double y1, double x2, double y2) =>
    SkEntity(id: id, type: SkEntityType.line, flags: 0, g: [x1, y1, x2, y2]);

SkConstraint dim(SkConstraintType t, List<int> refs, {Vec2 label = Vec2.zero}) =>
    SkConstraint(id: 1, type: t, flags: SkConstraintFlags.driving, refs: refs, label: label);

void main() {
  final snap = SkSnapshot(entities: [
    pt(1, 0, 0),
    pt(2, 10, 20),
    ln(3, 0, 50, 40, 50),
    ln(4, 0, 0, 40, 0),
    SkEntity(id: 5, type: SkEntityType.circle, flags: 0, g: [100, 0, 5]),
  ]);

  test('концы линейных размеров: все сочетания ссылок', () {
    expect(BlueprintRenderer.linearEnds(snap, dim(SkConstraintType.distance, [3])),
        (const Vec2(0, 50), const Vec2(40, 50)));
    expect(BlueprintRenderer.linearEnds(snap, dim(SkConstraintType.distanceY, [1, 2])),
        (const Vec2(0, 0), const Vec2(10, 20)));
    expect(BlueprintRenderer.linearEnds(snap, dim(SkConstraintType.distance, [2, 3])),
        (const Vec2(10, 20), const Vec2(10, 50)));
    expect(BlueprintRenderer.linearEnds(snap, dim(SkConstraintType.distance, [3, 4], label: const Vec2(20, 25))),
        (const Vec2(20, 50), const Vec2(20, 0)));
    expect(BlueprintRenderer.linearEnds(snap, dim(SkConstraintType.distance, [1, 5])),
        (const Vec2(0, 0), const Vec2(95, 0)));
    expect(BlueprintRenderer.linearEnds(snap, dim(SkConstraintType.distance, [99])), isNull);
  });

  test('попадание по размеру: подпись, размерная, выносные, мимо', () {
    // размер Y 0..20 между точками 1 и 2, подпись слева на x = -15
    final s2 = SkSnapshot(entities: snap.entities, constraints: [
      SkConstraint(
          id: 7,
          type: SkConstraintType.distanceY,
          flags: SkConstraintFlags.driving,
          refs: const [1, 2],
          value: 20,
          label: const Vec2(-15, 10)),
    ]);
    const px = 0.1; // мм на пиксель
    expect(BlueprintRenderer.dimensionAt(s2, const Vec2(-15, 10), 1, px)?.$2, 0); // подпись
    expect(BlueprintRenderer.dimensionAt(s2, const Vec2(-15.3, 3), 1, px), (7, 1)); // размерная
    expect(BlueprintRenderer.dimensionAt(s2, const Vec2(-7, 0.2), 1, px), (7, 2)); // выносная
    expect(BlueprintRenderer.dimensionAt(s2, const Vec2(-15, 40), 1, px), isNull);
    expect(BlueprintRenderer.dimensionAt(s2, const Vec2(-40, 10), 1, px), isNull);
  });
}
