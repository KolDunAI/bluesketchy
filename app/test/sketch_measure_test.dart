import 'dart:math' as math;

import 'package:bluesketch/core/core_api.dart';
import 'package:bluesketch/core/mock_core.dart';
import 'package:bluesketch/state/sketch_measure.dart';
import 'package:flutter_test/flutter_test.dart';

String mm(double v) => '${v.toStringAsFixed(2)} мм';

void main() {
  test('измерение в чертеже: длины, угол, расстояние, окружность, площадь, цепочка', () {
    final core = MockCore();
    final doc = core.newDocument();
    final sk = doc.addFeature(FeatureType.sketch, {});
    final s = doc.openSketch(sk);
    final rect = s.addRect(const Vec2(0, 0), const Vec2(30, 20));
    final diag = s.addLine(const Vec2(50, 0), const Vec2(60, 10));
    final circ = s.addCircle(const Vec2(100, 0), 5);
    final snap = s.snapshot;

    // отрезок: длина
    var m = measureSketch(snap, [rect[0]], mm: mm);
    expect(m.lines.join('\n'), contains('30.00 мм'));

    // два отрезка под углом: 45°
    m = measureSketch(snap, [rect[0], diag], mm: mm);
    expect(m.lines.join('\n'), contains('45.00°'));

    // параллельные стороны прямоугольника: 20 мм и отрезок-выноска
    m = measureSketch(snap, [rect[0], rect[2]], mm: mm);
    expect(m.lines.join('\n'), contains('20.00 мм'));
    expect(m.segment, isNotNull);

    // окружность: R, D, длина
    m = measureSketch(snap, [circ], mm: mm);
    final t = m.lines.join('\n');
    expect(t, contains('5.00 мм'));
    expect(t, contains('10.00 мм'));
    expect(t, contains(mm(2 * math.pi * 5)));

    // цепочка: периметр прямоугольника
    m = measureSketch(snap, rect, chain: true, mm: mm);
    expect(m.lines.join('\n'), contains('100.00 мм'));

    // область: площадь 600 мм²
    final prof = s.profiles().firstWhere((p) => (p.area - 600).abs() < 1e-6);
    m = measureSketch(snap, const [], region: prof, mm: mm);
    expect(m.lines.join('\n'), contains('600.00 мм²'));
    s.close();
  });
}
