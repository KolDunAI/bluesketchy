import 'package:material_ui/material_ui.dart';

import '../widgets/glass_dialog.dart';
import '../core/core_api.dart';
import '../state/editor_controller.dart';
import 'save_file.dart';

/// Экспорт STL: качество, формат, единицы, файл на тело, только выбранные.
Future<void> showStlExport(BuildContext context, EditorController c) async {
  var quality = StlQuality.normal;
  var binary = true;
  var inches = false;
  var perBody = false;
  final picked = c.pickedBodyIds.length;
  var selectedOnly = picked > 0;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
      return GlassDialog(
        title: const Text('Экспорт STL'),
        content: SizedBox(
          width: 380,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Качество сетки'),
            const SizedBox(height: 6),
            SegmentedButton<StlQuality>(
              segments: const [
                ButtonSegment(value: StlQuality.coarse, label: Text('Грубо')),
                ButtonSegment(value: StlQuality.normal, label: Text('Нормально')),
                ButtonSegment(value: StlQuality.fine, label: Text('Точно')),
              ],
              selected: {quality},
              onSelectionChanged: (v) => set(() => quality = v.first),
            ),
            const SizedBox(height: 10),
            const Text('Единицы'),
            const SizedBox(height: 6),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: false, label: Text('Миллиметры')),
                ButtonSegment(value: true, label: Text('Дюймы')),
              ],
              selected: {inches},
              onSelectionChanged: (v) => set(() => inches = v.first),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Двоичный STL'),
              subtitle: const Text('Меньше размер; выключите для текстового (ASCII)'),
              value: binary,
              onChanged: (v) => set(() => binary = v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Отдельный файл на каждое тело'),
              value: perBody,
              onChanged: (v) => set(() => perBody = v),
            ),
            if (picked > 0)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('Только выбранные тела ($picked)'),
                value: selectedOnly,
                onChanged: (v) => set(() => selectedOnly = v),
              ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Сохранить…')),
        ],
      );
    }),
  );
  if (ok != true) return;
  final name = c.doc.name.trim().isEmpty ? 'model' : c.doc.name.trim().replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
  final path = await pickStlTarget(name, perBody: perBody);
  if (path == null) return;
  c.exportStl(
    path,
    StlOptions(binary: binary, quality: quality, inches: inches, perBodyFiles: perBody),
    selectedOnly: selectedOnly,
  );
}

/// Экспорт 3MF с цветами покраски: качество и только выбранные тела.
Future<void> show3mfExport(BuildContext context, EditorController c) async {
  var quality = StlQuality.normal;
  final picked = c.pickedBodyIds.length;
  var selectedOnly = false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
      return GlassDialog(
        title: const Text('Экспорт 3MF с цветами'),
        content: SizedBox(
          width: 380,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(c.paintRules.isEmpty
                ? 'Модель не покрашена: в файле будет один цвет.'
                : 'Каждый цвет станет отдельной частью со своим номером материала, снизу вверх. '
                    'Откройте файл в OrcaSlicer, Bambu Studio или PrusaSlicer и назначьте пластик.'),
            const SizedBox(height: 12),
            const Text('Качество сетки'),
            const SizedBox(height: 6),
            SegmentedButton<StlQuality>(
              segments: const [
                ButtonSegment(value: StlQuality.coarse, label: Text('Грубо')),
                ButtonSegment(value: StlQuality.normal, label: Text('Нормально')),
                ButtonSegment(value: StlQuality.fine, label: Text('Точно')),
              ],
              selected: {quality},
              onSelectionChanged: (v) => set(() => quality = v.first),
            ),
            if (picked > 0)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('Только выбранные тела ($picked)'),
                value: selectedOnly,
                onChanged: (v) => set(() => selectedOnly = v),
              ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Сохранить…')),
        ],
      );
    }),
  );
  if (ok != true) return;
  final name = c.doc.name.trim().isEmpty ? 'model' : c.doc.name.trim().replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
  final path = await pickStlTarget(name, ext: '3mf');
  if (path == null) return;
  c.export3mf(path, quality: quality, selectedOnly: selectedOnly);
}
