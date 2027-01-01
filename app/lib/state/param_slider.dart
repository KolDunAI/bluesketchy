import 'dart:math' as math;

import '../core/core_api.dart';

/// Слайдер параметра: границы и шаг в мм, градусах или просто числом.
/// Хранится в проекте (.bsk, запись [entryName]), вне истории отмены.
class ParamSlider {
  const ParamSlider({
    required this.param,
    required this.min,
    required this.max,
    required this.step,
    this.floating = false,
  });

  static const entryName = 'ui/sliders.json';

  /// Id параметра в ядре: не меняется при переименовании.
  final int param;
  final double min, max, step;

  /// Показан поверх модели.
  final bool floating;

  /// Границы по текущему значению: есть куда двигать в обе стороны, и
  /// размер не доходит до нуля, на котором операции не строятся.
  factory ParamSlider.around(Parameter p) {
    final v = sliderNumber(p);
    final a = v.abs();
    double max, step;
    if (p.dim == ValueDim.angle) {
      max = [90.0, 180.0, 360.0].firstWhere((x) => a <= x, orElse: () => _nice(a * 2));
      step = 1;
    } else if (p.dim == ValueDim.length) {
      max = a == 0 ? 10 : _nice(a * 2);
      step = max <= 1
          ? 0.01
          : max <= 10
          ? 0.1
          : max <= 100
          ? 0.5
          : 1;
    } else if (v == v.roundToDouble()) {
      max = math.max(10, _nice(a * 2));
      step = 1;
    } else {
      max = _nice(a * 2);
      step = max / 100;
    }
    return ParamSlider(
      param: p.id,
      min: v > 0 ? math.min(step, v) : -max,
      max: max,
      step: step,
    );
  }

  /// Вверх до 1, 2, 2.5, 4, 5 или 10 своего порядка.
  static double _nice(double x) {
    final p = math.pow(10, (math.log(x) / math.ln10).floor()).toDouble();
    return [1.0, 2.0, 2.5, 4.0, 5.0, 10.0].firstWhere((k) => k * p >= x - p * 1e-9, orElse: () => 10) * p;
  }

  ParamSlider copyWith({double? min, double? max, double? step, bool? floating}) => ParamSlider(
    param: param,
    min: min ?? this.min,
    max: max ?? this.max,
    step: step ?? this.step,
    floating: floating ?? this.floating,
  );

  /// Ближайшее значение на шаге от [min]; край [max] достижим всегда.
  double snap(double v) {
    if (v >= max - step * 1e-6) return max;
    final s = min + ((v - min) / step).round() * step;
    return s.clamp(min, max);
  }

  Map<String, Object?> toJson() => {
    'param': param,
    'min': min,
    'max': max,
    'step': step,
    if (floating) 'floating': true,
  };

  /// null — запись повреждена.
  static ParamSlider? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = j['param'], min = j['min'], max = j['max'], step = j['step'];
    if (id is! num || min is! num || max is! num || step is! num) return null;
    if (!(min < max) || !(step > 0)) return null;
    return ParamSlider(
      param: id.toInt(),
      min: min.toDouble(),
      max: max.toDouble(),
      step: step.toDouble(),
      floating: j['floating'] == true,
    );
  }
}

/// Значение ядра (мм, радианы) → число слайдера (мм, градусы).
double toSliderNumber(double v, ValueDim dim) =>
    dim == ValueDim.angle ? double.parse((v * 180 / math.pi).toStringAsFixed(9)) : v;

double sliderNumber(Parameter p) => toSliderNumber(p.value, p.dim);

/// Число без хвоста нулей и ошибок двоичной записи.
String plainNumber(double v) {
  var s = v.toStringAsFixed(6);
  if (s.contains('.')) s = s.replaceFirst(RegExp(r'\.?0+$'), '');
  return s == '-0' ? '0' : s;
}

/// Число слайдера с единицей — для подписей и полей.
String sliderText(double v, ValueDim dim) => switch (dim) {
  ValueDim.length => '${plainNumber(v)} mm',
  ValueDim.angle => '${plainNumber(v)} deg',
  _ => plainNumber(v),
};

final _unit = RegExp(r'^\s*[-−]?\d+(?:[.,]\d+)?\s*(mm|cm|m|in)\s*$');

/// Выражение для числа слайдера [v]: единица длины остаётся той, в которой
/// значение записано сейчас.
String sliderExpr(Parameter p, double v) {
  if (p.dim != ValueDim.length) return sliderText(v, p.dim);
  final u = _unit.firstMatch(p.expr)?.group(1) ?? 'mm';
  const mm = {'mm': 1.0, 'cm': 10.0, 'm': 1000.0, 'in': 25.4};
  return '${plainNumber(v / mm[u]!)} $u';
}
