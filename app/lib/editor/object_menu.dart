import 'package:material_ui/material_ui.dart';

import '../core/core_api.dart';
import '../state/editor_controller.dart';
import '../state/op_specs.dart';
import '../widgets/glass_dialog.dart';
import 'browser.dart' show featureIcon;
import '../widgets/bs_icons.dart';

/// Меню ПКМ / удержания для тела, чертежа, плоскости, оси или операции:
/// видимость, переименование, удаление. Всё отменяется undo.
Future<void> showObjectMenu(
  BuildContext context,
  EditorController c,
  Offset global, {
  required int featureId,
  String? bodyRef,
  VoidCallback? onRename,
  bool canEdit = true,
}) async {
  final f = c.timeline.features.where((x) => x.id == featureId).firstOrNull;
  if (f == null) return;
  final hidden = c.isHidden(featureId);
  final v = await showGlassMenu<String>(context, global, [
    GlassMenuItem.header(f.name, icon: featureIcon(f.type).$1),
    if (canEdit) const GlassMenuItem(value: 'edit', label: 'Редактировать', icon: BsIcons.edit),
    GlassMenuItem(
      value: 'visible',
      enabled: c.canHide,
      label: hidden ? 'Показать' : 'Скрыть',
      icon: hidden ? BsIcons.show : BsIcons.hide,
    ),
    if (c.bodyCount > 0 && (bodyRef != null || c.canPaintFeature(f)))
      const GlassMenuItem(value: 'paint', label: 'Покрасить', icon: BsIcons.paint),
    if (bodyRef != null && !c.inOperation)
      const GlassMenuItem(value: 'light', label: 'Сделать источником света', icon: BsIcons.lightObject),
    const GlassMenuItem(value: 'rename', label: 'Переименовать', icon: BsIcons.rename),
    GlassMenuItem(value: 'suppress', label: f.suppressed ? 'Включить' : 'Подавить', icon: BsIcons.suppress),
    GlassMenuItem(value: 'delete', label: bodyRef != null ? 'Удалить тело' : 'Удалить', icon: BsIcons.delete),
    if (c.hasSelection)
      const GlassMenuItem(value: 'clear', label: 'Снять выделение', icon: BsIcons.clearSelection, danger: true),
  ]);
  switch (v) {
    case 'edit':
      c.editFeature(f);
    case 'visible':
      c.setHidden(featureId, !hidden);
    case 'paint':
      if (bodyRef != null) {
        c.startPainting(kind: PaintKind.body, body: bodyRef);
      } else {
        c.startPainting(kind: PaintKind.feature, feature: featureId);
      }
    case 'light':
      c.startSpec(OpSpec.of(FeatureType.light)!, preset: {'kind': 'object', ...lightKind('object'), 'body': bodyRef});
    case 'rename':
      c.startRename(featureId);
      onRename?.call();
    case 'suppress':
      c.suppress(f);
    case 'delete':
      c.deleteObject(featureId, bodyRef: bodyRef);
    case 'clear':
      c.clearSelection();
  }
}
