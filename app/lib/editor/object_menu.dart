import 'package:material_ui/material_ui.dart';

import '../core/core_api.dart';
import '../state/editor_controller.dart';
import '../state/op_specs.dart';
import '../widgets/glass_dialog.dart';
import 'browser.dart' show featureIcon;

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
    if (canEdit) const GlassMenuItem(value: 'edit', label: 'Редактировать', icon: Icons.edit_outlined),
    GlassMenuItem(
      value: 'visible',
      enabled: c.canHide,
      label: hidden ? 'Показать' : 'Скрыть',
      icon: hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined,
    ),
    if (c.bodyCount > 0 && (bodyRef != null || c.canPaintFeature(f)))
      const GlassMenuItem(value: 'paint', label: 'Покрасить', icon: Icons.format_paint_outlined),
    if (bodyRef != null && !c.inOperation)
      const GlassMenuItem(value: 'light', label: 'Сделать источником света', icon: Icons.light_mode_outlined),
    const GlassMenuItem(value: 'rename', label: 'Переименовать', icon: Icons.drive_file_rename_outline),
    GlassMenuItem(value: 'suppress', label: f.suppressed ? 'Включить' : 'Подавить', icon: Icons.block),
    GlassMenuItem(value: 'delete', label: bodyRef != null ? 'Удалить тело' : 'Удалить', icon: Icons.delete_outline),
    if (c.hasSelection)
      const GlassMenuItem(value: 'clear', label: 'Снять выделение', icon: Icons.deselect, danger: true),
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
