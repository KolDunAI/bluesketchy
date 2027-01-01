import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'bs_icons.dart';

/// Число в начале выражения и всё, что после него («12.5 mm», «30 deg»).
final _lead = RegExp(r'^\s*(-?[0-9]+(?:[.,][0-9]+)?)\s*(.*)$');

/// Новое выражение после протяжки на [dx] логических пикселей, как
/// «скраб» в Photoshop: вправо — больше, влево — меньше. Шаг зависит от
/// величины (0.1 мм у малых, крупнее у больших), с Shift — в 10 раз
/// мельче. Выражения с параметрами не трогаем — null.
String? scrubExpr(String expr, double dx, {bool angle = false, bool fine = false, bool integer = false}) {
  final m = _lead.firstMatch(expr);
  if (m == null) return null;
  final rest = m.group(2)!;
  // только число и единица: «12», «12 mm», «30 deg», «45°»
  if (rest.isNotEmpty && !RegExp(r'^(mm|cm|m|in|deg|rad|°)?$').hasMatch(rest.trim())) return null;
  final v = double.parse(m.group(1)!.replaceAll(',', '.'));
  var step = angle ? 0.5 : (v.abs() >= 100 ? 1.0 : v.abs() >= 10 ? 0.5 : 0.1);
  if (integer) {
    step = 1;
  } else if (fine) {
    step /= 10;
  }
  final nv = ((v + dx / 4 * step) / step).round() * step;
  final digits = step >= 1 ? 0 : step >= 0.1 ? 1 : 2;
  var s = nv.toStringAsFixed(digits);
  if (s.contains('.')) s = s.replaceFirst(RegExp(r'\.?0+$'), '');
  if (s == '-0') s = '0';
  return rest.isEmpty ? s : '$s ${rest.trim()}';
}

/// Число в начале [expr] заменить ближайшим из [snaps], если оно ближе
/// [tol]; иначе [expr] без изменений.
String snapExpr(String expr, List<double> snaps, double tol) {
  final m = _lead.firstMatch(expr);
  if (m == null || snaps.isEmpty) return expr;
  final v = double.parse(m.group(1)!.replaceAll(',', '.'));
  double? best;
  var bd = tol;
  for (final x in snaps) {
    final d = (x - v).abs();
    if (d <= bd) {
      bd = d;
      best = x;
    }
  }
  if (best == null) return expr;
  var s = ((best * 100).round() / 100).toString();
  if (s.contains('.')) s = s.replaceFirst(RegExp(r'\.?0+$'), '');
  final rest = m.group(2)!.trim();
  return rest.isEmpty ? s : '$s $rest';
}

/// Область, протяжка по которой влево/вправо меняет значение.
class ScrubArea extends StatefulWidget {
  const ScrubArea({
    super.key,
    required this.value,
    required this.onChanged,
    required this.child,
    this.angle = false,
    this.snap,
    this.overField = false,
    this.integer = false,
  });

  final String Function() value;
  final ValueChanged<String> onChanged;
  final Widget child;
  final bool angle;

  /// Значения, к которым протяжка «прилипает» (в единицах поля: мм или
  /// градусы) — например, высоты вершин модели вдоль стрелки операции.
  final List<double> Function()? snap;

  /// [child] — поле ввода: протяжка в любом его месте меняет число, а
  /// касания проходят в поле. Слой лежит поверх, иначе протяжку заберёт
  /// выделение текста.
  final bool overField;

  /// Только целые: количество, число сторон.
  final bool integer;

  @override
  State<ScrubArea> createState() => _ScrubAreaState();
}

class _ScrubAreaState extends State<ScrubArea> {
  String? _start;
  double _dx = 0;

  @override
  Widget build(BuildContext context) => widget.overField
      ? Stack(
          children: [
            widget.child,
            Positioned.fill(child: _detector(null)),
          ],
        )
      : _detector(widget.child);

  Widget _detector(Widget? child) => MouseRegion(
        cursor: SystemMouseCursors.resizeLeftRight,
        opaque: !widget.overField,
        hitTestBehavior: widget.overField ? HitTestBehavior.translucent : null,
        child: GestureDetector(
          behavior: widget.overField ? HitTestBehavior.translucent : HitTestBehavior.opaque,
          onHorizontalDragStart: (_) {
            _start = widget.value();
            _dx = 0;
          },
          onHorizontalDragUpdate: (d) {
            final s = _start;
            if (s == null) return;
            _dx += d.delta.dx;
            final fine = HardwareKeyboard.instance.isShiftPressed;
            var n = scrubExpr(s, _dx, angle: widget.angle, fine: fine, integer: widget.integer);
            final snaps = widget.snap;
            if (n != null && snaps != null && !fine) n = snapExpr(n, snaps(), widget.angle ? 2.0 : 0.6);
            if (n != null && n != widget.value()) {
              HapticFeedback.selectionClick();
              widget.onChanged(n);
            }
          },
          onHorizontalDragEnd: (_) => _start = null,
          child: child,
        ),
      );
}

/// Значок-ручка «↔» для протяжки в конце поля.
class ScrubHandle extends StatelessWidget {
  const ScrubHandle({super.key, required this.value, required this.onChanged, this.angle = false, this.color});
  final String Function() value;
  final ValueChanged<String> onChanged;
  final bool angle;
  final Color? color;

  @override
  Widget build(BuildContext context) => Tooltip(
        message: 'Проведите влево или вправо, чтобы изменить',
        child: ScrubArea(
          value: value,
          onChanged: onChanged,
          angle: angle,
          child: SizedBox(
            width: 44,
            height: 40,
            child: BsIconView(BsIcons.scrub, size: 20, color: color),
          ),
        ),
      );
}
