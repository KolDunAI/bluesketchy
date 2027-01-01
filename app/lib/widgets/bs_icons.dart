import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

part 'bs_icons.g.dart';

/// Значок: свой рисунок из слоёв или стандартный ([BsIcon.std]).
///
/// Слои разделены «;», первая буква — вид слоя: m — линия, q — приглушённая
/// линия (то, что уже было), h — приглушённый пунктир, t и u — лёгкая и
/// средняя заливка, s — сплошная заливка, k — вырез в слоях, что ниже него.
@immutable
class BsIcon {
  const BsIcon(this.id, this.drawing) : data = null;
  const BsIcon.std(IconData this.data) : id = '', drawing = '';

  final String id;
  final String drawing;
  final IconData? data;
}

/// Мелочи, для которых хватает стандартных значков.
abstract final class StdIcons {
  static const add = BsIcon.std(Icons.add);
  static const remove = BsIcon.std(Icons.remove);
  static const more = BsIcon.std(Icons.more_horiz);
  static const moreVert = BsIcon.std(Icons.more_vert);
  static const expandMore = BsIcon.std(Icons.expand_more);
  static const expandLess = BsIcon.std(Icons.expand_less);
  static const done = BsIcon.std(Icons.check_circle_outline);
  static const todo = BsIcon.std(Icons.radio_button_unchecked);
  static const web = BsIcon.std(Icons.public);
  static const hourglass = BsIcon.std(Icons.hourglass_top);
}

/// Показывает [BsIcon]; размер и цвет по умолчанию — из [IconTheme].
class BsIconView extends StatelessWidget {
  const BsIconView(this.icon, {
    super.key,
    this.size,
    this.color,
    this.semanticLabel,
  });
  final BsIcon icon;
  final double? size;
  final Color? color;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    if (icon.data != null) {
      return Icon(
        icon.data,
        size: size,
        color: color,
        semanticLabel: semanticLabel,
      );
    }
    final theme = IconTheme.of(context);
    final s = size ?? theme.size ?? 24;
    final c = color ?? theme.color ?? const Color(0xFF000000);
    final o = theme.opacity ?? 1;
    return Semantics(
      label: semanticLabel,
      child: SizedBox.square(
        dimension: s,
        child: Center(
          child: CustomPaint(
            size: Size.square(s),
            painter: BsIconPainter(
              icon,
              o == 1 ? c : c.withValues(alpha: c.a * o),
            ),
          ),
        ),
      ),
    );
  }
}

class BsIconPainter extends CustomPainter {
  const BsIconPainter(this.icon, this.color);
  final BsIcon icon;
  final Color color;

  /// Сетка рисунка и толщина линии на ней.
  static const grid = 24.0;
  static const stroke = 1.7;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    if (s <= 0) return;
    canvas.save();
    canvas.translate((size.width - s) / 2, (size.height - s) / 2);
    canvas.scale(s / grid);
    final p = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      // в мелком размере линия не тоньше 1,2 точки
      ..strokeWidth = math.max(stroke, 1.2 * grid / s);
    for (final l in _layersOf(icon)) {
      p
        ..color = l.alpha == 1 ? color : color.withValues(alpha: color.a * l.alpha)
        ..style = l.fill ? PaintingStyle.fill : PaintingStyle.stroke;
      if (l.clip == null) {
        canvas.drawPath(l.path, p);
      } else {
        canvas.save();
        canvas.clipPath(l.clip!);
        canvas.drawPath(l.path, p);
        canvas.restore();
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(BsIconPainter o) => o.icon != icon || o.color != color;
}

class _Layer {
  _Layer(this.path, this.alpha, {required this.fill});
  final Path path;
  final double alpha;
  final bool fill;

  /// Где слой виден: всё, кроме вырезов над ним.
  Path? clip;
}

final _cache = <String, List<_Layer>>{};

List<_Layer> _layersOf(BsIcon icon) => _cache[icon.drawing] ??= _parse(icon);

List<_Layer> _parse(BsIcon icon) {
  final out = <_Layer>[];
  for (final part in icon.drawing.split(';')) {
    final path = parseIconPath(part.substring(1));
    switch (part[0]) {
      case 'm':
        out.add(_Layer(path, 1, fill: false));
      case 'q':
        out.add(_Layer(path, 0.5, fill: false));
      case 'h':
        out.add(_Layer(_dashed(path), 0.6, fill: false));
      case 't':
        out.add(_Layer(path, 0.2, fill: true));
      case 'u':
        out.add(_Layer(path, 0.45, fill: true));
      case 's':
        out.add(_Layer(path, 1, fill: true));
      case 'k':
        for (final l in out) {
          l.clip = Path.combine(
            PathOperation.difference,
            l.clip ?? (Path()..addRect(const Rect.fromLTRB(-2, -2, 26, 26))),
            path,
          );
        }
    }
  }
  return out;
}

/// Путь из команд M L C Q A Z с абсолютными координатами через пробел.
Path parseIconPath(String d) {
  final t = d.split(' ');
  final path = Path()..fillType = PathFillType.evenOdd;
  var i = 0;
  double n() => double.parse(t[i++]);
  while (i < t.length) {
    switch (t[i++]) {
      case 'M':
        path.moveTo(n(), n());
      case 'L':
        path.lineTo(n(), n());
      case 'C':
        path.cubicTo(n(), n(), n(), n(), n(), n());
      case 'Q':
        path.quadraticBezierTo(n(), n(), n(), n());
      case 'A':
        final r = Radius.elliptical(n(), n());
        final large = t[i++] == '1', cw = t[i++] == '1';
        path.arcToPoint(
          Offset(n(), n()),
          radius: r,
          largeArc: large,
          clockwise: cw,
        );
      case 'Z':
        path.close();
      case final c:
        throw FormatException('Команда пути значка: $c', d);
    }
  }
  return path;
}

Path _dashed(Path src) {
  const on = 2.1, off = 2.5;
  final out = Path();
  for (final m in src.computeMetrics()) {
    for (var s = 0.0; s < m.length; s += on + off) {
      out.addPath(m.extractPath(s, math.min(s + on, m.length)), Offset.zero);
    }
  }
  return out;
}
