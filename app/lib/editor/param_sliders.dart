import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/core_api.dart';
import '../state/editor_controller.dart';
import '../state/param_slider.dart';
import '../theme/palette.dart';
import '../widgets/glass.dart';
import '../widgets/glass_dialog.dart';
import 'value_field.dart';
import '../widgets/bs_icons.dart';

/// Слайдер параметра без подложки: дорожка и ручка.
class ParamSliderBar extends StatefulWidget {
  const ParamSliderBar({super.key, required this.c, required this.p, required this.s, this.halo = false});
  final EditorController c;
  final Parameter p;
  final ParamSlider s;

  /// Поверх модели: светлая или тёмная кайма вместо фона.
  final bool halo;

  @override
  State<ParamSliderBar> createState() => _ParamSliderBarState();
}

class _ParamSliderBarState extends State<ParamSliderBar> {
  /// Ручка под пальцем; null — не тянут.
  double? _drag;

  // границы на время протяжки не меняются, даже если значение было вне их
  double _min = 0, _max = 1;

  @override
  void dispose() {
    // панель закрылась посреди протяжки: шаг отмены не должен остаться открытым
    if (_drag != null) scheduleMicrotask(widget.c.endSlide);
    super.dispose();
  }

  void _start(double v) {
    widget.c.startSlide(widget.p.id);
    setState(() => _drag = v);
  }

  void _end() {
    widget.c.endSlide();
    if (mounted) setState(() => _drag = null);
  }

  @override
  Widget build(BuildContext context) {
    final pal = GlassScope.paletteOf(context);
    final c = widget.c, p = widget.p, s = widget.s;
    final v = sliderNumber(p);
    if (_drag == null) {
      _min = math.min(s.min, v);
      _max = math.max(s.max, v);
    }
    final on = !p.formula && !c.inOperation;
    final bar = SizedBox(
      height: 28,
      child: SliderTheme(
        data: SliderThemeData(
          trackHeight: 3,
          activeTrackColor: pal.accent,
          inactiveTrackColor: pal.text.withValues(alpha: 0.35),
          disabledActiveTrackColor: pal.textMuted.withValues(alpha: 0.5),
          disabledInactiveTrackColor: pal.textMuted.withValues(alpha: 0.25),
          thumbColor: pal.accent.withValues(alpha: 1),
          disabledThumbColor: pal.textMuted,
          overlayColor: pal.accent.withValues(alpha: 0.15),
          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
          overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
          trackShape: widget.halo ? _HaloTrack(_haloColor(pal)) : const RoundedRectSliderTrackShape(),
        ),
        child: Slider(
          key: ValueKey('slider-${p.id}'),
          min: _min,
          max: _max,
          value: (_drag ?? v).clamp(_min, _max),
          semanticFormatterCallback: (x) => '${p.name} ${sliderText(s.snap(x), p.dim)}',
          onChangeStart: on ? _start : null,
          onChanged: on
              ? (x) {
                  final once = _drag == null; // клавиши: без начала и конца
                  if (once) _start(x);
                  setState(() => _drag = x);
                  c.slideTo(s.snap(x));
                  if (once) _end();
                }
              : null,
          onChangeEnd: on ? (_) => _end() : null,
        ),
      ),
    );
    return p.formula ? Tooltip(message: 'Значение считается по формуле: ${p.expr}', child: bar) : bar;
  }
}

Color _haloColor(GlassPalette p) => p.isDark ? const Color(0xB3000000) : const Color(0xD9FFFFFF);

/// Дорожка с каймой: видна и на модели, и на фоне.
class _HaloTrack extends RoundedRectSliderTrackShape {
  const _HaloTrack(this.color);
  final Color color;

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 2,
  }) {
    final r = getPreferredRect(parentBox: parentBox, offset: offset, sliderTheme: sliderTheme).inflate(1.5);
    context.canvas.drawRRect(RRect.fromRectAndRadius(r, Radius.circular(r.height / 2)), Paint()..color = color);
    super.paint(
      context,
      offset,
      parentBox: parentBox,
      sliderTheme: sliderTheme,
      enableAnimation: enableAnimation,
      textDirection: textDirection,
      thumbCenter: thumbCenter,
      secondaryOffset: secondaryOffset,
      isDiscrete: isDiscrete,
      isEnabled: isEnabled,
      additionalActiveTrackHeight: additionalActiveTrackHeight,
    );
  }
}

/// Слайдер под строкой параметра в таблице: границы, ручка, настройка.
class ParamSliderRow extends StatelessWidget {
  const ParamSliderRow({super.key, required this.c, required this.p, required this.s});
  final EditorController c;
  final Parameter p;
  final ParamSlider s;

  @override
  Widget build(BuildContext context) {
    final st = TextStyle(fontSize: 11, fontFamily: kMonoFont, color: GlassScope.paletteOf(context).textMuted);
    return Row(
      children: [
        Text(plainNumber(s.min), style: st),
        Expanded(child: ParamSliderBar(c: c, p: p, s: s)),
        Text(plainNumber(s.max), style: st),
        GlassButton(
          key: ValueKey('slider-range-${p.id}'),
          icon: BsIcons.sliderRange,
          tooltip: 'Границы и шаг слайдера',
          small: true,
          onPressed: () => editSliderRange(context, c, p, s),
        ),
      ],
    );
  }
}

/// Выбранные слайдеры поверх модели. Подложки нет: модель видна насквозь, а
/// касания мимо подписей и ручек уходят в неё.
class FloatingSliders extends StatelessWidget {
  const FloatingSliders({super.key, required this.c, required this.onEdit, required this.maxHeight});
  final EditorController c;

  /// Ввести значение параметра с клавиатуры.
  final ValueChanged<Parameter> onEdit;
  final double maxHeight;

  static const rowHeight = 52.0;

  @override
  Widget build(BuildContext context) {
    final list = c.floatingSliders;
    final col = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [for (final (p, s) in list) _row(context, p, s)],
    );
    // прокрутка перехватывает касания модели — только когда без неё не обойтись
    if (list.length * rowHeight <= maxHeight) return col;
    return SizedBox(height: maxHeight, child: SingleChildScrollView(child: col));
  }

  Widget _row(BuildContext context, Parameter p, ParamSlider s) {
    final pal = GlassScope.paletteOf(context);
    final halo = _haloColor(pal);
    final st = TextStyle(
      fontSize: 13,
      height: 1.2,
      fontFamily: kMonoFont,
      fontWeight: FontWeight.w700,
      color: pal.text,
      shadows: [for (final r in const [2.0, 4.0, 6.0]) Shadow(color: halo, blurRadius: r)],
    );
    return SizedBox(
      key: ValueKey('floating-${p.id}'),
      height: rowHeight,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 24,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                children: [
                  Expanded(
                    child: IgnorePointer(
                      child: Text(
                        p.comment.isEmpty ? p.name : '${p.name} · ${p.comment}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: st,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Semantics(
                    button: true,
                    child: Tooltip(
                      message: 'Ввести значение',
                      child: GestureDetector(
                        key: ValueKey('floating-value-${p.id}'),
                        behavior: HitTestBehavior.opaque,
                        onTap: () => onEdit(p),
                        child: Center(child: Text(p.display, style: st)),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          ParamSliderBar(c: c, p: p, s: s, halo: true),
        ],
      ),
    );
  }
}

/// Меню: какие слайдеры показать поверх модели. Остаётся открытым, пока
/// отмечают. [at] — где его верхний (или при [up] нижний) правый угол.
Future<void> showSlidersMenu(
  BuildContext context,
  EditorController c, {
  required Offset at,
  bool up = false,
  required VoidCallback onParams,
}) {
  final pal = GlassScope.paletteOf(context);
  final light = GlassScope.lightOf(context);
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Закрыть меню',
    barrierColor: Colors.transparent,
    transitionDuration: const Duration(milliseconds: 120),
    transitionBuilder: (_, a, _, child) => FadeTransition(opacity: a, child: child),
    pageBuilder: (ctx, _, _) {
      final size = MediaQuery.sizeOf(ctx);
      final width = math.min(320.0, size.width - 16);
      return GlassScope(
        palette: pal,
        light: light,
        child: Stack(
          children: [
            Positioned(
              left: (at.dx - width).clamp(8.0, size.width - 8 - width),
              width: width,
              top: up ? null : at.dy,
              bottom: up ? size.height - at.dy : null,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: math.max(120, (up ? at.dy : size.height - at.dy) - 16)),
                child: Material(
                  type: MaterialType.transparency,
                  child: GlassCard(
                    key: const ValueKey('slidersMenu'),
                    solid: true,
                    radius: 18,
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: ListenableBuilder(listenable: c, builder: (ctx, _) => _menu(ctx, c, onParams)),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}

Widget _menu(BuildContext context, EditorController c, VoidCallback onParams) {
  final pal = GlassScope.paletteOf(context);
  final list = c.sliders;
  final owners = {for (final f in c.timeline.features) f.id: f.name};
  final all = list.every((x) => x.$2.floating);
  return Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
        child: Row(
          children: [
            Expanded(
              child: Text(
                'Поверх модели',
                style: TextStyle(fontWeight: FontWeight.w700, color: pal.text),
              ),
            ),
            if (list.length > 1)
              TextButton(
                onPressed: () => c.updateSliders([for (final (_, s) in list) s.copyWith(floating: !all)]),
                child: Text(all ? 'Скрыть все' : 'Все'),
              ),
          ],
        ),
      ),
      if (list.isEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Text(
            'Слайдеров пока нет. Откройте параметры и нажмите значок слайдера у нужного параметра или размера.',
            style: TextStyle(color: pal.textMuted),
          ),
        ),
      Flexible(
        child: ListView(
          padding: EdgeInsets.zero,
          shrinkWrap: true,
          children: [
            for (final (p, s) in list)
              InkWell(
                key: ValueKey('menu-slider-${p.id}'),
                onTap: () => c.updateSlider(s.copyWith(floating: !s.floating)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    children: [
                      Checkbox(
                        value: s.floating,
                        onChanged: (v) => c.updateSlider(s.copyWith(floating: v ?? false)),
                      ),
                      Expanded(
                        child: Text(
                          [p.name, if (p.comment.isNotEmpty) p.comment else ?owners[p.owner]].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: pal.text),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(p.display, style: TextStyle(fontFamily: kMonoFont, color: pal.textMuted)),
                      GlassButton(
                        icon: BsIcons.sliderRange,
                        tooltip: 'Границы и шаг слайдера',
                        small: true,
                        onPressed: () => editSliderRange(context, c, p, s),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
      Align(
        alignment: Alignment.centerLeft,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: TextButton.icon(
            icon: const BsIconView(BsIcons.params, size: 18),
            label: const Text('Открыть параметры'),
            onPressed: () {
              Navigator.pop(context);
              onParams();
            },
          ),
        ),
      ),
    ],
  );
}

Future<void> editSliderRange(BuildContext context, EditorController c, Parameter p, ParamSlider s) async {
  final r = await showDialog<ParamSlider>(
    context: context,
    builder: (_) => _RangeDialog(c: c, p: p, s: s),
  );
  if (r != null) c.updateSlider(r.copyWith(floating: c.sliderOf(p.id)?.floating));
}

class _RangeDialog extends StatefulWidget {
  const _RangeDialog({required this.c, required this.p, required this.s});
  final EditorController c;
  final Parameter p;
  final ParamSlider s;

  @override
  State<_RangeDialog> createState() => _RangeDialogState();
}

class _RangeDialogState extends State<_RangeDialog> {
  late final _t = [
    for (final v in [widget.s.min, widget.s.max, widget.s.step])
      TextEditingController(text: sliderText(v, widget.p.dim)),
  ];

  @override
  void dispose() {
    for (final t in _t) {
      t.dispose();
    }
    super.dispose();
  }

  /// Новые границы или текст ошибки.
  (ParamSlider?, String?) _read() {
    final v = <double>[];
    for (final t in _t) {
      try {
        final r = widget.c.doc.evalExpr(t.text.trim(), expected: widget.p.dim);
        v.add(toSliderNumber(r.value, widget.p.dim));
      } on CoreException catch (e) {
        return (null, e.message);
      }
    }
    if (v[0] >= v[1]) return (null, '«От» должно быть меньше «До»');
    if (v[2] <= 0) return (null, 'Шаг должен быть больше нуля');
    if (v[2] > v[1] - v[0]) return (null, 'Шаг больше всего диапазона');
    return (widget.s.copyWith(min: v[0], max: v[1], step: v[2]), null);
  }

  @override
  Widget build(BuildContext context) {
    final (next, error) = _read();
    return GlassDialog(
      title: Text('Слайдер ${widget.p.name}'),
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (i, label) in const ['От', 'До', 'Шаг'].indexed)
              ValueField(
                key: ValueKey('range-$i'),
                controller: _t[i],
                label: label,
                angle: widget.p.dim == ValueDim.angle,
                style: const TextStyle(fontFamily: kMonoFont),
                onChanged: (_) => setState(() {}),
              ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(error, style: const TextStyle(color: SemanticColors.error, fontSize: 12)),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Отмена')),
        FilledButton(onPressed: next == null ? null : () => Navigator.pop(context, next), child: const Text('Готово')),
      ],
    );
  }
}
