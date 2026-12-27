
import 'package:material_ui/material_ui.dart';

import 'value_field.dart';
import '../widgets/glass_dialog.dart';
import '../core/core_api.dart';
import '../state/editor_controller.dart';

/// Диалоги копий выбранного: зеркало, круговой и прямоугольный массив
/// (API ядра 0.8), массив по пути (0.13). Копии массивов связаны с
/// оригиналом: размер или ограничение на любом экземпляре меняет все.
Future<void> showCopyDialog(BuildContext context, EditorController c, String kind) async {
  switch (kind) {
    case 'mirror':
      await _mirror(context, c);
    // массивы (0.28): окно рядом с чертежом, центр и стрелки — на чертеже
    case 'circular' || 'grid' || 'path':
      c.startArray(kind);
    case 'transform':
      await _transform(context, c, scale: false);
    case 'scale':
      await _transform(context, c, scale: true);
    case 'editValue':
      final v = await _form(context, c.editTool == 'chamfer' ? 'Фаска угла' : 'Скругление угла', [
        (c.editTool == 'chamfer' ? 'Катет, мм' : 'Радиус, мм', c.editValue.replaceAll(RegExp(r'\s*mm'), ''), false),
      ]);
      if (v != null && v[0] > 0) c.setEditValue('${v[0]} mm');
  }
}

/// Перемещение, поворот, масштаб выделенного; копия — по флажку.
Future<void> _transform(BuildContext context, EditorController c, {required bool scale}) async {
  var copy = false;
  final v = await showDialog<List<double>>(
    context: context,
    builder: (ctx) {
      final ctrls = [
        for (final d in scale ? ['1.5'] : ['10', '0', '0']) TextEditingController(text: d),
      ];
      final labels = scale ? ['Масштаб (от центра выделенного)'] : ['Сдвиг X, мм', 'Сдвиг Y, мм', 'Поворот, °'];
      return StatefulBuilder(builder: (ctx, set) {
        final vals = [for (final t in ctrls) _num(t.text)];
        final ok = vals.every((x) => x != null) && (!scale || vals[0]! > 0);
        return GlassDialog(
          title: Text(scale ? 'Масштаб чертежа' : 'Переместить или копировать'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            for (var i = 0; i < ctrls.length; i++)
              ValueField(
                controller: ctrls[i],
                autofocus: i == 0,
                keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                label: labels[i],
                angle: labels[i].contains('°'),
                decoration: InputDecoration(errorText: vals[i] == null ? 'Число' : null),
                onChanged: (_) => set(() {}),
              ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Копия (исходное остаётся)'),
              value: copy,
              onChanged: (x) => set(() => copy = x ?? false),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
            FilledButton(
              onPressed: ok ? () => Navigator.pop(ctx, [for (final x in vals) x!]) : null,
              child: const Text('Готово'),
            ),
          ],
        );
      });
    },
  );
  if (v == null) return;
  if (scale) {
    c.transformSelection(scale: v[0], copy: copy);
  } else {
    c.transformSelection(move: Vec2(v[0], v[1]), angleDeg: v[2], copy: copy);
  }
}

Future<void> _mirror(BuildContext context, EditorController c) async {
  final lines = c.selectedLines;
  final axis = await showDialog<int>(
    context: context,
    builder: (ctx) => GlassDialog(
      title: const Text('Зеркало: ось симметрии'),
      children: [
        for (final id in lines)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, id),
            child: Text('Выбранный отрезок #$id'),
          ),
        SimpleDialogOption(
          onPressed: () => Navigator.pop(ctx, SketchAxis.horizontal),
          child: const Text('Горизонтальная ось (X)'),
        ),
        SimpleDialogOption(
          onPressed: () => Navigator.pop(ctx, SketchAxis.vertical),
          child: const Text('Вертикальная ось (Y)'),
        ),
      ],
    ),
  );
  if (axis != null) c.mirrorSelection(axis);
}

double? _num(String s) => double.tryParse(s.replaceAll(',', '.').trim());

Future<List<double>?> _form(BuildContext context, String title, List<(String, String, bool)> fields) {
  final ctrls = [for (final f in fields) TextEditingController(text: f.$2)];
  return showDialog<List<double>>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
      final vals = [for (final t in ctrls) _num(t.text)];
      String? err(int i) {
        final v = vals[i];
        if (v == null) return 'Число';
        if (fields[i].$3 && (v != v.roundToDouble() || v < 1)) return 'Целое ≥ 1';
        return null;
      }

      final ok = [for (var i = 0; i < fields.length; i++) err(i)].every((e) => e == null);
      return GlassDialog(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < fields.length; i++)
              ValueField(
                controller: ctrls[i],
                autofocus: i == 0,
                keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                label: fields[i].$1,
                integer: fields[i].$3,
                decoration: InputDecoration(errorText: err(i)),
                onChanged: (_) => set(() {}),
              ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
          FilledButton(
            onPressed: ok ? () => Navigator.pop(ctx, [for (final v in vals) v!]) : null,
            child: const Text('Готово'),
          ),
        ],
      );
    }),
  );
}

/// Число сторон многоугольника.
Future<void> askPolygonSides(BuildContext context, EditorController c) async {
  final v = await _form(context, 'Многоугольник', [('Число сторон (3…64)', '${c.polygonSides}', true)]);
  if (v != null) c.setPolygonSides(v[0].round());
}
