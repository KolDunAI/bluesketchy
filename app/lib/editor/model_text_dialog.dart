import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../export/model_text.dart';
import '../export/save_file.dart';
import '../state/editor_controller.dart';
import '../widgets/glass.dart';
import '../widgets/bs_icons.dart';

/// Окно «Модель текстом»: история операций, параметры и чертежи в виде
/// текста — скопировать в буфер или сохранить .txt.
Future<void> showModelText(BuildContext context, EditorController c) {
  final text = modelText(
    c.doc,
    apiVersion: c.core.apiVersion,
    openSketchNote: c.session != null
        ? 'Открыт чертёж #${c.session!.featureId}: в тексте его последнее принятое состояние'
        : null,
  );
  return showDialog<void>(
    context: context,
    builder: (context) => _ModelTextDialog(text: text, name: c.doc.name),
  );
}

class _ModelTextDialog extends StatefulWidget {
  const _ModelTextDialog({required this.text, required this.name});
  final String text;
  final String name;

  @override
  State<_ModelTextDialog> createState() => _ModelTextDialogState();
}

class _ModelTextDialogState extends State<_ModelTextDialog> {
  String? _note;

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final size = MediaQuery.sizeOf(context);
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(12),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 900, maxHeight: size.height * 0.9),
        child: GlassCard(
          radius: 18,
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                BsIconView(BsIcons.modelText, color: p.text),
                const SizedBox(width: 8),
                Expanded(
                  child: Text('Модель текстом',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: p.text)),
                ),
                GlassButton(icon: BsIcons.close, tooltip: 'Закрыть', small: true, onPressed: () => Navigator.pop(context)),
              ]),
              const SizedBox(height: 8),
              Flexible(
                child: Container(
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(10),
                    child: SelectableText(
                      widget.text,
                      key: const ValueKey('model-text'),
                      style: TextStyle(fontFamily: 'monospace', fontSize: 12, height: 1.35, color: p.text),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (_note != null) Text(_note!, style: TextStyle(color: p.textMuted, fontSize: 12)),
                  GlassButton(
                    icon: BsIcons.copy,
                    label: 'Копировать',
                    tooltip: 'Скопировать в буфер обмена',
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: widget.text));
                      if (mounted) setState(() => _note = 'Скопировано');
                    },
                  ),
                  GlassButton(
                    icon: BsIcons.save,
                    label: 'Сохранить .txt',
                    tooltip: 'Сохранить в текстовый файл',
                    onPressed: () async {
                      final path = await saveTextFile(widget.text, '${widget.name} — модель.txt');
                      if (mounted && path != null) setState(() => _note = 'Сохранено: $path');
                    },
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
