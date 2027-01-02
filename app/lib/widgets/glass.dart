import 'package:glass_ui/glass_ui.dart' as ui;
import 'package:material_ui/material_ui.dart';

import '../theme/palette.dart';
import 'bs_icons.dart';

export 'package:glass_ui/glass_ui.dart'
    show GlassScope, GlassRim, GlassBackground, StaggerIn, PanelLabel;

// Стекло рисует библиотека glass_ui (packages/glass_ui). Здесь только то,
// чем BlueSketch от неё отличается: свои значки ([BsIcon]) и экономия на
// размытии — каждый фильтр стоит снимка подложки за кадр.

/// Стеклянная карточка библиотеки.
class GlassCard extends StatelessWidget {
  const GlassCard({
    super.key,
    required this.child,
    this.radius = Dims.cardRadius,
    this.padding = const EdgeInsets.all(16),
    this.solid = false,
    this.glow = false,
    this.tint,
    this.blur = true,
  });

  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;

  /// «Solid»-стекло 90 % для шторок операций: подложка сквозь него почти не
  /// видна, поэтому размытия под ним нет.
  final bool solid;
  final bool glow;
  final Color? tint;
  final bool blur;

  @override
  Widget build(BuildContext context) => ui.GlassCard(
    radius: radius,
    padding: padding,
    solid: solid,
    glow: glow,
    tint: tint,
    blur: blur && !solid,
    fit: StackFit.passthrough,
    rim: true,
    child: child,
  );
}

/// Маленькая плашка над холстом (подсказка, счётчик): заливка без размытия,
/// по кромке тот же блик, что у кнопок. Блик движется вслед за указателем,
/// поэтому плашка на своём слое: холст под ней не перерисовывается.
class GlassPlate extends StatelessWidget {
  const GlassPlate({
    super.key,
    required this.child,
    required this.padding,
    this.minHeight = 0,
  });

  static const radius = 16.0;
  final Widget child;
  final EdgeInsetsGeometry padding;
  final double minHeight;

  @override
  Widget build(BuildContext context) {
    final p = ui.GlassScope.paletteOf(context);
    return RepaintBoundary(
      child: ui.GlassRim(
        radius: radius,
        color: p.glassBorder,
        unlit: p.isDark ? null : p.text.withValues(alpha: 0.16),
        glint: p.isDark ? 0.75 : 1,
        shimmer: !ui.GlassScope.lightOf(context),
        child: Container(
          constraints: BoxConstraints(minHeight: minHeight),
          padding: padding,
          decoration: BoxDecoration(
            color: p.glassFill,
            borderRadius: BorderRadius.circular(radius),
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Стеклянная кнопка библиотеки со значком [BsIcon]: круглая (только значок)
/// или капсула (значок и подпись).
class GlassButton extends StatelessWidget {
  const GlassButton({
    super.key,
    required this.icon,
    required this.tooltip,
    this.label,
    this.onPressed,
    this.onLongPress,
    this.active = false,
    this.primary = false,
    this.tint,
    this.small = false,
    this.focusNode,
    this.autofocus = false,
    this.expand = false,
    this.trailing,
    this.onHover,
    this.width,
    this.glyph,
    this.danger = false,
    this.glow = false,
  });

  /// Текст (число) вместо значка — например, число сторон многоугольника.
  final String? glyph;

  /// Разрушительное действие (удалить): тёмно-красная подложка.
  final bool danger;

  /// Главное действие режима (принять чертёж): светящаяся синяя кнопка,
  /// при наведении свечение сильнее.
  final bool glow;

  /// Фиксированная ширина (капсула): «док» правой панели растягивает
  /// кнопки при приближении указателя.
  final double? width;

  /// Наведение мыши или пера (для круговых вариантов инструмента).
  final ValueChanged<bool>? onHover;

  final BsIcon icon;
  final String tooltip;
  final String? label;
  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;
  final bool active;

  /// Главная кнопка экрана: подсвеченное стекло + glow.
  final bool primary;
  final Color? tint;
  final bool small;
  final FocusNode? focusNode;
  final bool autofocus;

  /// Растянуть капсулу на ширину родителя.
  final bool expand;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => ui.GlassButton(
    iconBuilder: (size, color) => BsIconView(icon, size: size, color: color),
    // на карточке фон уже размыт; голая кнопка размывает его сама
    blur: ui.GlassSurface.fillOf(context) == null,
    // выбранная капсула не растёт: в ряду и доке она накрыла бы соседей
    activeScale: label == null ? ui.kGlassPressedScale : 1,
    tooltip: tooltip,
    label: label,
    onPressed: onPressed,
    onLongPress: onLongPress,
    active: active,
    primary: primary,
    tint: tint,
    small: small,
    focusNode: focusNode,
    autofocus: autofocus,
    expand: expand,
    trailing: trailing,
    onHover: onHover,
    width: width,
    glyph: glyph,
    danger: danger,
    glow: glow,
  );
}

/// Сегментированный переключатель библиотеки со значками [BsIcon].
class GlassSegmented<T> extends StatelessWidget {
  const GlassSegmented({
    super.key,
    required this.value,
    required this.items,
    required this.onChanged,
  });

  final T value;
  final List<({T value, BsIcon icon, String label, bool showLabel})> items;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) => ui.GlassSegmented<T>(
    value: value,
    onChanged: onChanged,
    iconBuilder: (v, size, color) => BsIconView(
      items.firstWhere((it) => it.value == v).icon,
      size: size,
      color: color,
    ),
    items: [
      for (final it in items)
        (
          value: it.value,
          icon: Icons.circle, // рисует iconBuilder
          label: it.label,
          showLabel: it.showLabel,
        ),
    ],
  );
}
