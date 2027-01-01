import 'package:material_ui/material_ui.dart';

import '../state/editor_controller.dart';
import '../state/geo_pick.dart';
import '../theme/palette.dart';
import '../widgets/glass.dart';
import '../widgets/scrub.dart';
import '../widgets/bs_icons.dart';

/// Числовое поле приложения: число или формула с клавиатуры, протяжка
/// влево и вправо в любом месте поля (Shift — мельче) и, если задан
/// [measure], кнопка «взять расстояние с модели»: от объекта, грани, ребра
/// или точки до другого.
class ValueField extends StatelessWidget {
  const ValueField({
    super.key,
    required this.controller,
    required this.onChanged,
    this.onScrub,
    this.onSubmitted,
    this.label,
    this.focusNode,
    this.decoration = const InputDecoration(isDense: true),
    this.style,
    this.angle = false,
    this.integer = false,
    this.autofocus = false,
    this.keyboardType = TextInputType.text,
    this.empty,
    this.snap,
    this.measure,
    this.unit = ' mm',
    this.suffix,
  });

  final TextEditingController controller;

  /// Набрано, протянуто или измерено.
  final ValueChanged<String> onChanged;

  /// Вместо [onChanged] после протяжки и измерения: для полей, которые
  /// применяют набранное только по Enter.
  final ValueChanged<String>? onScrub;
  final ValueChanged<String>? onSubmitted;
  final String? label;
  final FocusNode? focusNode;
  final InputDecoration decoration;
  final TextStyle? style;
  final bool angle, integer, autofocus;
  final TextInputType keyboardType;

  /// С какого числа начинает протяжка в пустом поле.
  final String Function()? empty;
  final List<double> Function()? snap;

  /// Поле длины в 3D: показать кнопку измерения.
  final EditorController? measure;

  /// Единица, которую измерение дописывает к числу; '' — поле уже в мм.
  final String unit;

  /// Ещё кнопка в конце поля.
  final Widget? suffix;

  void _set(String v) {
    controller.value = TextEditingValue(
      text: v,
      selection: TextSelection.collapsed(offset: v.length),
    );
    (onScrub ?? onChanged)(v);
  }

  @override
  Widget build(BuildContext context) {
    final c = measure;
    final buttons = [
      if (c != null && c.canGeoPick)
        MeasureButton(
          c: c,
          title: label ?? 'Длина',
          onValue: (v) => _set('$v$unit'),
        ),
      ?suffix,
    ];
    return ScrubArea(
      overField: true,
      angle: angle,
      integer: integer,
      snap: snap,
      value: () => controller.text.trim().isEmpty
          ? empty?.call() ?? ''
          : controller.text,
      onChanged: _set,
      child: TextField(
        controller: controller,
        focusNode: focusNode,
        autofocus: autofocus,
        style: style,
        keyboardType: keyboardType,
        autocorrect: false,
        enableSuggestions: false,
        decoration: decoration.copyWith(
          labelText: label,
          suffixIcon: buttons.isEmpty
              ? BsIconView(
                  BsIcons.scrub,
                  size: 18,
                  color: GlassScope.paletteOf(context).textMuted,
                )
              : buttons.length == 1
              ? buttons.single
              : Row(mainAxisSize: MainAxisSize.min, children: buttons),
        ),
        onChanged: onChanged,
        onSubmitted: onSubmitted,
      ),
    );
  }
}

/// Полоса над моделью, пока поле ждёт выбора: что выбрать и чем считать
/// касание.
class GeoPickBar extends StatelessWidget {
  const GeoPickBar({super.key, required this.c});
  final EditorController c;

  @override
  Widget build(BuildContext context) {
    final g = c.geoPick;
    if (g == null) return const SizedBox.shrink();
    final p = GlassScope.paletteOf(context);
    return GlassCard(
      radius: 14,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '${g.title}: ${g.hint}',
            textAlign: TextAlign.center,
            style: TextStyle(color: p.text),
          ),
          if (c.message != null)
            Text(
              c.message!,
              style: const TextStyle(color: SemanticColors.error, fontSize: 12),
            ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            alignment: WrapAlignment.center,
            children: [
              for (final (k, icon, label) in const [
                (GeoKind.face, BsIcons.fltFaces, 'Грань'),
                (GeoKind.edge, BsIcons.fltEdges, 'Ребро'),
                (GeoKind.point, BsIcons.fltPoints, 'Точка'),
                (GeoKind.object, BsIcons.fltBodies, 'Объект'),
              ])
                GlassButton(
                  key: ValueKey('geo-${k.name}'),
                  icon: icon,
                  label: label,
                  tooltip: 'Касание выбирает: ${label.toLowerCase()}',
                  small: true,
                  active: k == c.geoKind,
                  onPressed: () => c.setGeoKind(k),
                ),
              GlassButton(
                icon: BsIcons.close,
                tooltip: 'Не выбирать (Esc)',
                small: true,
                onPressed: c.cancelGeoPick,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// «Взять расстояние с модели»: два касания, число в мм уходит в [onValue].
class MeasureButton extends StatelessWidget {
  const MeasureButton({
    super.key,
    required this.c,
    required this.title,
    required this.onValue,
  });
  final EditorController c;
  final String title;
  final ValueChanged<String> onValue;

  @override
  Widget build(BuildContext context) => IconButton(
    icon: const BsIconView(BsIcons.toolDimension, size: 18),
    tooltip: 'Взять расстояние с модели: от объекта, грани, ребра или точки до другого',
    onPressed: () => c.measureFor(title, onValue),
  );
}
