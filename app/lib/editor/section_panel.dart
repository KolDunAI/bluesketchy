import 'package:material_ui/material_ui.dart';

import '../core/core_api.dart';
import '../state/editor_controller.dart';
import '../state/param_slider.dart' show plainNumber;
import '../state/section_state.dart';
import '../widgets/bs_icons.dart';
import '../widgets/glass.dart';
import 'value_field.dart';

/// Окно разреза: чем режем, какая сторона снята, смещение.
class SectionPanel extends StatefulWidget {
  const SectionPanel({super.key, required this.c, required this.view});
  final EditorController c;

  /// Направление на зрителя: новый разрез открыт в его сторону.
  final List<double> Function() view;

  @override
  State<SectionPanel> createState() => _SectionPanelState();
}

class _SectionPanelState extends State<SectionPanel> {
  final _t = TextEditingController();
  final _focus = FocusNode();
  double? _shown;
  bool _bad = false;

  @override
  void dispose() {
    _t.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Число или формула; пока набирают неполное — разрез стоит.
  void _type(String text, {bool moving = false}) {
    final c = widget.c;
    try {
      final v = c.doc.evalExpr(text.trim(), expected: ValueDim.length).value;
      _bad = false;
      _shown = v;
      c.setSectionOffset(v, moving: moving);
    } on CoreException {
      setState(() => _bad = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final p = GlassScope.paletteOf(context);
    final st = c.section, pick = c.sectionPick, s = c.scene;
    // набранное не переписываем: поле обновляет только стрелка и слайдер
    if (st != null && st.offset != _shown) {
      _shown = st.offset;
      _bad = false;
      _t.text = '${plainNumber((st.offset * 1000).round() / 1000)} mm';
    }
    final kind = pick ?? st?.kind;
    final (lo, hi) = st == null || s == null ? (0.0, 1.0) : st.range(s);
    return GlassCard(
      radius: 16,
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Разрез',
                  style: TextStyle(color: p.text, fontWeight: FontWeight.w700),
                ),
              ),
              GlassButton(
                key: const ValueKey('section-flip'),
                icon: BsIcons.flip,
                tooltip: 'Снять другую сторону',
                small: true,
                active: st?.flip ?? false,
                onPressed: st == null ? null : c.flipSection,
              ),
              GlassButton(
                key: const ValueKey('section-close'),
                icon: BsIcons.close,
                tooltip: 'Убрать разрез (Shift+X)',
                small: true,
                onPressed: c.stopSection,
              ),
            ],
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final k in SectionKind.values)
                Tooltip(
                  message: switch (k) {
                    SectionKind.face => 'Вдоль плоской грани',
                    SectionKind.path => 'По линии чертежа',
                    _ => 'Плоскостью поперёк оси ${k.label}',
                  },
                  child: ChoiceChip(
                    key: ValueKey('section-${k.name}'),
                    label: Text(k.label),
                    showCheckmark: false,
                    visualDensity: VisualDensity.compact,
                    selected: k == kind,
                    onSelected: c.inOperation && k.index > 2
                        ? null
                        : (_) => c.startSection(k, view: widget.view()),
                  ),
                ),
            ],
          ),
          if (pick != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                pick == SectionKind.face
                    ? 'Коснитесь плоской грани'
                    : c.sketches3d.every((s) => s.curves.isEmpty)
                    ? 'Нужен видимый чертёж с линией разреза'
                    : 'Коснитесь линии чертежа: разрез пройдёт по всему её пути',
                style: TextStyle(color: p.text),
              ),
            )
          else if (st != null) ...[
            const SizedBox(height: 4),
            Row(
              children: [
                Expanded(
                  child: Slider(
                    key: const ValueKey('section-slider'),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    min: lo,
                    max: hi,
                    value: st.offset.clamp(lo, hi),
                    onChanged: (v) => c.setSectionOffset(
                      (v * 10).round() / 10,
                      moving: true,
                    ),
                    onChangeEnd: (v) => c.setSectionOffset(c.section!.offset),
                  ),
                ),
                const SizedBox(width: 4),
                SizedBox(
                  width: 128,
                  child: ValueField(
                    key: const ValueKey('section-offset'),
                    controller: _t,
                    focusNode: _focus,
                    label: 'Смещение',
                    style: TextStyle(color: p.text, fontSize: 14),
                    decoration: InputDecoration(
                      isDense: true,
                      errorText: _bad ? 'Не число' : null,
                    ),
                    onChanged: _type,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
