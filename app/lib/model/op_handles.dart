import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'model_view.dart' show Camera;

/// Вид стрелки операции на модели.
enum HandleKind {
  /// Прямая стрелка вдоль [OpHandle.dir]: значение — длина в мм.
  linear,

  /// Круговая стрелка вокруг оси [OpHandle.dir]: значение — угол в радианах.
  rotary,
}

/// Цвета стрелок, связанных с осями координат (как у осей вида).
class HandleColors {
  static const x = Color(0xFFE5484D);
  static const y = Color(0xFF30A46C);
  static const z = Color(0xFF3E8BFF);

  /// Стрелки операций: голубые со свечением.
  static const plain = Color(0xFF69A3FF);
}

/// Стрелка на модели, за которую тянут параметр операции.
class OpHandle {
  const OpHandle({
    required this.id,
    required this.kind,
    required this.origin,
    required this.dir,
    required this.value,
    this.ref,
    this.radius = 20,
    this.color = HandleColors.plain,
    this.min,
    this.max,
    this.label = '',
    this.stem = 0,
    this.snap = true,
  });

  final String id;
  final HandleKind kind;

  /// linear: точка, от которой отсчитывается значение; rotary: центр.
  final List<double> origin;

  /// linear: направление (единичное); rotary: ось (единичная).
  final List<double> dir;

  /// rotary: направление нулевого угла (единичное, ⟂ оси).
  final List<double>? ref;

  /// rotary: радиус дуги в мм.
  final double radius;
  final double value;
  final Color color;
  final double? min, max;
  final String label;

  /// linear: при каком значении начинается стержень.
  final double stem;

  /// Привязывать протяжку к вершинам и рёбрам модели.
  final bool snap;

  double clamp(double v) =>
      v.clamp(min ?? -double.infinity, max ?? double.infinity).toDouble();

  /// Точка стрелки при значении [v].
  List<double> at(double v) {
    if (kind == HandleKind.linear) return add(origin, scale(dir, v));
    final r = ref!, n = cross(dir, r);
    return add(
      origin,
      add(scale(r, radius * math.cos(v)), scale(n, radius * math.sin(v))),
    );
  }

  /// Значение, при котором стрелка ближе всего к мировой точке [p]
  /// (привязка к вершинам и рёбрам). rotary — около [near].
  double valueOf(List<double> p, {double near = 0}) {
    final d = sub(p, origin);
    if (kind == HandleKind.linear) return dot(d, dir);
    final a = math.atan2(dot(d, cross(dir, ref!)), dot(d, ref!));
    return unwrap(a, near);
  }

  static double unwrap(double a, double near) {
    var v = a;
    while (v - near > math.pi) {
      v -= 2 * math.pi;
    }
    while (near - v > math.pi) {
      v += 2 * math.pi;
    }
    return v;
  }

  static List<double> add(List<double> a, List<double> b) => [
    a[0] + b[0],
    a[1] + b[1],
    a[2] + b[2],
  ];
  static List<double> sub(List<double> a, List<double> b) => [
    a[0] - b[0],
    a[1] - b[1],
    a[2] - b[2],
  ];
  static List<double> scale(List<double> a, double k) => [
    a[0] * k,
    a[1] * k,
    a[2] * k,
  ];
  static double dot(List<double> a, List<double> b) =>
      a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
  static List<double> cross(List<double> a, List<double> b) => [
    a[1] * b[2] - a[2] * b[1],
    a[2] * b[0] - a[0] * b[2],
    a[0] * b[1] - a[1] * b[0],
  ];
  static List<double> unit(List<double> a) {
    final l = math.sqrt(dot(a, a));
    return l < 1e-12 ? const [0, 0, 1] : scale(a, 1 / l);
  }

  /// Любой единичный вектор ⟂ [a].
  static List<double> perp(List<double> a) {
    final t = a[2].abs() < 0.9 ? const [0.0, 0.0, 1.0] : const [1.0, 0.0, 0.0];
    return unit(cross(a, t));
  }
}

Offset _p(Camera cam, List<double> w, Offset center) {
  final r = cam.project(w[0], w[1], w[2], center);
  return Offset(r.$1, r.$2);
}

/// Экранная геометрия стрелки: путь стержня или дуги, наконечник, ручка.
class HandleShape {
  HandleShape(this.h, Camera cam, Size size, {double? value}) {
    final c = size.center(Offset.zero);
    final v = value ?? h.value;
    if (h.kind == HandleKind.linear) {
      base = _p(cam, h.stem == 0 ? h.origin : h.at(h.stem), c);
      final perMm =
          _p(cam, OpHandle.add(h.origin, h.dir), c) - _p(cam, h.origin, c);
      final l = perMm.distance;
      screenDir = l < 1e-6 ? const Offset(0, -1) : perMm / l;
      // Стрелка видна и при малых значениях: ручка не ближе 36 px от
      // основания (раньше минимум был только в комментарии — при 1 мм
      // стрелки не было видно вовсе). Хват при этом там, где ручка:
      // HandleShape.drag считает от точки захвата, а hit() — от grip.
      final tipRaw = _p(cam, h.at(v), c);
      final along =
          (tipRaw - base).dx * screenDir.dx + (tipRaw - base).dy * screenDir.dy;
      final dirOut = along < 0 ? -screenDir : screenDir;
      grip = along.abs() >= 36 ? tipRaw : base + dirOut * 36;
      path = Path()
        ..moveTo(base.dx, base.dy)
        ..lineTo(grip.dx, grip.dy);
      head = _head(grip, dirOut);
      pxPerUnit = l;
    } else {
      base = _p(cam, h.origin, c);
      const n = 48;
      path = Path();
      final steps = math.max(8, (n * (v.abs() / (2 * math.pi))).ceil());
      Offset? last, prev;
      for (var i = 0; i <= steps; i++) {
        final a = v * i / steps;
        final q = _p(cam, h.at(a), c);
        if (i == 0) {
          path.moveTo(q.dx, q.dy);
        } else {
          path.lineTo(q.dx, q.dy);
        }
        prev = last;
        last = q;
      }
      grip = last!;
      final t = prev == null ? const Offset(1, 0) : grip - prev;
      final tl = t.distance;
      screenDir = tl < 1e-6 ? const Offset(1, 0) : t / tl;
      head = _head(grip, screenDir);
      pxPerUnit = 0;
      // полный круг пунктиром — где можно тянуть
      ring = Path();
      for (var i = 0; i <= n; i++) {
        final q = _p(cam, h.at(2 * math.pi * i / n), c);
        if (i == 0) {
          ring!.moveTo(q.dx, q.dy);
        } else {
          ring!.lineTo(q.dx, q.dy);
        }
      }
    }
  }

  final OpHandle h;
  late Offset base;
  late Offset grip;
  late Offset screenDir;
  late Path path;
  late Path head;
  Path? ring;

  /// linear: пикселей экрана на 1 мм вдоль стрелки.
  late double pxPerUnit;

  static Path _head(Offset grip, Offset d) {
    const s = 20.0;
    final tip = grip + d * 12; // наконечник за ручкой, не под ней
    final n = Offset(-d.dy, d.dx);
    final end = tip + d * s;
    return Path()
      ..moveTo(end.dx, end.dy)
      ..lineTo(tip.dx + n.dx * s * 0.5, tip.dy + n.dy * s * 0.5)
      ..lineTo(tip.dx - n.dx * s * 0.5, tip.dy - n.dy * s * 0.5)
      ..close();
  }

  bool hit(Offset at, {double r = 24}) =>
      (at - grip).distance <= r || (at - (grip + screenDir * 8)).distance <= r;

  /// Шаг протяжки: медленно 0,1 мм / 5°, быстро (палец летит) 0,5 мм / 10°.
  static double step(OpHandle h, {required bool fast}) =>
      h.kind == HandleKind.linear
      ? (fast ? 0.5 : 0.1)
      : (fast ? 10 : 5) * math.pi / 180;

  /// Округлить значение до шага.
  static double quantize(OpHandle h, double v, {required bool fast}) {
    final st = step(h, fast: fast);
    return (v / st).round() * st;
  }

  /// Значение для указателя [at] (linear — проекция сдвига на стрелку от
  /// места захвата; rotary — ближайшая точка окружности).
  static double drag(
    OpHandle h,
    Camera cam,
    Size size,
    Offset down,
    Offset at,
    double v0,
  ) {
    final c = size.center(Offset.zero);
    if (h.kind == HandleKind.linear) {
      final base = _p(cam, h.origin, c);
      final perMm = _p(cam, OpHandle.add(h.origin, h.dir), c) - base;
      final l2 = perMm.dx * perMm.dx + perMm.dy * perMm.dy;
      if (l2 < 1e-6) return v0;
      final d = at - down;
      return v0 + (d.dx * perMm.dx + d.dy * perMm.dy) / l2;
    }
    const n = 180;
    var best = v0;
    var bd = double.infinity;
    for (var i = 0; i < n; i++) {
      final a = 2 * math.pi * i / n;
      final d = (_p(cam, h.at(a), c) - at).distance;
      if (d < bd) {
        bd = d;
        best = a;
      }
    }
    return OpHandle.unwrap(best, v0);
  }
}

/// Рисует стрелки операций поверх модели.
class HandlesPainter extends CustomPainter {
  HandlesPainter({
    required this.handles,
    required this.camera,
    this.active,
    this.activeValue,
    this.snapAt,
    this.dark = true,
  });
  final List<OpHandle> handles;
  final Camera camera;
  final String? active;
  final double? activeValue;

  /// В светлой теме бледно-голубые стрелки тонут в телах/превью —
  /// для них берём более глубокий синий.
  final bool dark;

  /// Точка привязки на экране (вершина или ребро) — кружок.
  final Offset? snapAt;

  @override
  void paint(Canvas canvas, Size size) {
    for (final h in handles) {
      final on = h.id == active;
      final s = HandleShape(h, camera, size, value: on ? activeValue : null);
      final col = !dark && h.color == HandleColors.plain
          ? const Color(0xFF2563C9)
          : h.color;
      final shadow = Paint()
        ..color = const Color(0x80000000)
        ..style = PaintingStyle.stroke
        ..strokeWidth = on ? 8 : 6.5
        ..strokeCap = StrokeCap.round;
      final line = Paint()
        ..color = col
        ..style = PaintingStyle.stroke
        ..strokeWidth = on ? 4.5 : 3.5
        ..strokeCap = StrokeCap.round;
      if (s.ring != null) {
        canvas.drawPath(
          s.ring!,
          Paint()
            ..color = col.withValues(alpha: 0.5)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2,
        );
      }
      // свечение
      final glow = Paint()
        ..color = col.withValues(alpha: on ? 0.75 : 0.55)
        ..style = PaintingStyle.stroke
        ..strokeWidth = on ? 10 : 8
        ..strokeCap = StrokeCap.round
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6);
      canvas.drawPath(s.path, glow);
      canvas.drawPath(
        s.head,
        Paint()
          ..color = col.withValues(alpha: 0.6)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
      );
      canvas.drawCircle(
        s.grip,
        on ? 15 : 12,
        Paint()
          ..color = col.withValues(alpha: 0.55)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
      );
      canvas.drawPath(s.path, shadow);
      canvas.drawPath(s.path, line);
      canvas.drawPath(s.head, Paint()..color = col);
      canvas.drawCircle(s.grip, on ? 10.5 : 8.5, Paint()..color = Colors.white);
      canvas.drawCircle(
        s.grip,
        on ? 10.5 : 8.5,
        Paint()
          ..color = col
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3,
      );
      _value(canvas, s, (on ? activeValue : null) ?? h.value, col, on);
    }
    final sp = snapAt;
    if (sp != null) {
      canvas.drawCircle(
        sp,
        7,
        Paint()
          ..color = const Color(0xFFFFFFFF)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
    }
  }

  /// Значение у стрелки: мм для прямой, градусы для круговой.
  static String valueText(OpHandle h, double v) {
    String n(double x, int digits) {
      var t = x.toStringAsFixed(digits);
      if (t.contains('.')) {
        t = t.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
      }
      return t == '-0' ? '0' : t;
    }

    return h.kind == HandleKind.linear
        ? '${n(v, 2)} мм'
        : '${n(v * 180 / math.pi, 1)}°';
  }

  /// Подпись цветом стрелки сбоку от ручки, поперёк стрелки, чтобы не
  /// лежать на стержне и наконечнике.
  void _value(Canvas canvas, HandleShape s, double v, Color col, bool on) {
    final tp = TextPainter(
      text: TextSpan(
        text: valueText(s.h, v),
        style: TextStyle(
          color: col,
          fontSize: on ? 15 : 13.5,
          fontWeight: FontWeight.w700,
          shadows: [
            Shadow(
              color: dark ? const Color(0xCC000000) : const Color(0xE6FFFFFF),
              blurRadius: 4,
            ),
          ],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    // поперёк стрелки, предпочтительно вправо (или вверх, если стрелка
    // горизонтальная)
    var nrm = Offset(-s.screenDir.dy, s.screenDir.dx);
    if (nrm.dx < -0.2 || (nrm.dx.abs() <= 0.2 && nrm.dy > 0)) nrm = -nrm;
    final half =
        nrm.dx.abs() * tp.width / 2 + nrm.dy.abs() * tp.height / 2;
    final ctr = s.grip + s.screenDir * 8 + nrm * (20 + half);
    tp
      ..paint(canvas, ctr - Offset(tp.width / 2, tp.height / 2))
      ..dispose();
  }

  @override
  bool shouldRepaint(HandlesPainter o) =>
      o.handles != handles ||
      o.camera != camera ||
      o.active != active ||
      o.activeValue != activeValue ||
      o.snapAt != snapAt ||
      o.dark != dark;
}
