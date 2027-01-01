import 'package:glass_ui/glass_ui.dart' as ui;
import 'package:material_ui/material_ui.dart';

import 'bs_icons.dart';

export 'package:glass_ui/glass_ui.dart' show GlassDialog;

/// Пункт стеклянного меню.
class GlassMenuItem<T> {
  const GlassMenuItem({
    required this.value,
    required this.label,
    this.icon,
    this.danger = false,
    this.enabled = true,
    this.checked = false,
  });

  /// Заголовок (не нажимается).
  const GlassMenuItem.header(this.label, {this.icon})
    : value = null,
      danger = false,
      enabled = false,
      checked = false;

  final T? value;
  final String label;
  final BsIcon? icon;

  /// Красный пункт («Снять выделение», «Удалить»).
  final bool danger;
  final bool enabled;

  /// Текущий вариант (галочка).
  final bool checked;
}

/// Стеклянное меню библиотеки у точки [global] со значками [BsIcon].
Future<T?> showGlassMenu<T>(
  BuildContext context,
  Offset global,
  List<GlassMenuItem<T>> items, {
  double width = 248,
}) => ui.showGlassMenu<T>(context, global, [
  for (final it in items)
    it.value == null
        ? ui.GlassMenuItem<T>.header(it.label, iconBuilder: _icon(it.icon))
        : ui.GlassMenuItem<T>(
            value: it.value,
            label: it.label,
            iconBuilder: _icon(it.icon),
            checkIcon: _icon(BsIcons.apply),
            danger: it.danger,
            enabled: it.enabled,
            checked: it.checked,
          ),
], width: width);

ui.GlassIconBuilder? _icon(BsIcon? icon) => icon == null
    ? null
    : (size, color) => BsIconView(icon, size: size, color: color);
