import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/core_api.dart';
import '../state/editor_controller.dart';
import '../theme/palette.dart';
import '../widgets/glass.dart';
import '../state/geo_pick.dart';
import 'value_field.dart';
import '../widgets/bs_icons.dart';

/// Готовые цвета: обычные пластики для печати.
const kPaintColors = <(int, String)>[
  (0xC0C5CC, 'Серебряный'),
  (0x16181C, 'Чёрный'),
  (0xF5F5F2, 'Белый'),
  (0x7D838C, 'Серый'),
  (0xC8102E, 'Красный'),
  (0xE8731A, 'Оранжевый'),
  (0xF2C230, 'Жёлтый'),
  (0xC9A227, 'Золотой'),
  (0x2E8B57, 'Зелёный'),
  (0x1F5FBF, 'Синий'),
  (0x7A3FA0, 'Фиолетовый'),
  (0x7A4A2B, 'Коричневый'),
];

String paintColorName(int? rgb) => rgb == null
    ? 'Цвет материала'
    : kPaintColors.where((c) => c.$1 == rgb).firstOrNull?.$2 ??
          PaintRule.hex(rgb);

/// Окно покраски: что красить, цвет, список правил и смены материала.
class PaintPanel extends StatefulWidget {
  const PaintPanel({super.key, required this.c, required this.onExport});
  final EditorController c;
  final VoidCallback onExport;

  @override
  State<PaintPanel> createState() => _PaintPanelState();
}

class _PaintPanelState extends State<PaintPanel> {
  EditorController get c => widget.c;
  int? _rgb = kPaintColors.first.$1;
  final _hex = TextEditingController();
  final _from = TextEditingController();
  final _to = TextEditingController();
  final _dist = TextEditingController();
  String? _fromRef, _toRef, _fromSide, _toSide;
  bool _byDist = false;

  /// Правило, которое меняют; null — новое.
  PaintRule? _editing;
  final _layer = TextEditingController(text: '0.2');

  @override
  void dispose() {
    for (final t in [_hex, _from, _to, _dist, _layer]) {
      t.dispose();
    }
    super.dispose();
  }

  static String _mm(double v) {
    final r = (v * 1000).round() / 1000;
    return r == r.roundToDouble() ? r.toStringAsFixed(0) : '$r';
  }

  void _setHex(String s) {
    final v = PaintRule.parseHex(s);
    if (v != null) setState(() => _rgb = v);
  }

  String _name(PaintRule r) => switch (r.kind) {
    PaintKind.all => 'Вся модель',
    PaintKind.body => 'Объект ${_feature(_owner(r.bodyId!))}',
    PaintKind.feature => 'Операция ${_feature(r.feature!)}',
    PaintKind.face =>
      'Грань, ${_feature(EditorController.faceFeature(r.ref!))}',
    PaintKind.height => switch ((
      _end(r.fromRef, r.from),
      _end(r.toRef, r.to),
      r.distance,
    )) {
      (final f?, _, final d?) => 'От $f на $d',
      (final f?, final t?, _) => 'От $f до $t',
      (final f?, null, _) => 'Выше $f',
      (_, final t, _) => 'Ниже $t',
    },
  };

  /// «грани «Корпус» + 2», просто «2» или null, если границы нет.
  String? _end(String? ref, String? v) => ref == null
      ? v
      : '${c.geoLabel(ref, of: true)}${v == null
            ? ''
            : v.startsWith('-')
            ? ' − ${v.substring(1).trim()}'
            : ' + $v'}';

  void _syncEnds() => c.paintEnds = [?_fromRef, if (!_byDist) ?_toRef];

  void _pickEnd(bool top) => c.startGeoPick(
    GeoPick(
      title: top ? 'Красить до' : 'Красить от',
      onDone: (r) {
        if (!mounted) return;
        setState(() {
          if (top) {
            _toRef = r.first;
            _toSide = null;
            _to.clear();
          } else {
            _fromRef = r.first;
            _fromSide = null;
            _from.clear();
          }
          _syncEnds();
        });
      },
    ),
  );

  PaintRule get _span {
    String? v(TextEditingController t) =>
        t.text.trim().isEmpty ? null : t.text.trim();
    return PaintRule.height(
      v(_from),
      _byDist ? null : v(_to),
      _rgb,
      fromRef: _fromRef,
      fromSide: _fromSide,
      toRef: _byDist ? null : _toRef,
      toSide: _byDist ? null : _toSide,
      distance: _byDist ? v(_dist) : null,
    );
  }

  void _paintSpan() {
    final r = _span;
    if (_byDist && r.distance == null) {
      setState(() => _distError = true);
      return;
    }
    final edit = _editing;
    // подсветка выбранного закрыла бы новый цвет
    c.paintEnds = const [];
    if (c.paintHeight(r, instead: edit)) {
      setState(() => _editing = edit == null ? null : r);
    }
  }

  bool _distError = false;

  /// Правило высоты — обратно в поля, чтобы поменять.
  void _edit(PaintRule r) {
    c.setPaintKind(PaintKind.height);
    setState(() {
      _editing = r;
      _rgb = r.rgb;
      _from.text = r.from ?? '';
      _to.text = r.to ?? '';
      _dist.text = r.distance ?? '';
      _byDist = r.distance != null;
      _fromRef = r.fromRef;
      _toRef = r.toRef;
      _fromSide = r.fromSide;
      _toSide = r.toSide;
      _syncEnds();
    });
  }

  /// Операция тела: у копий массива номер тела составной (см. ядро).
  static int _owner(int body) =>
      body >= 1 << 40 ? (body - (1 << 40)) ~/ 1024 : body;

  String _feature(int? id) {
    final f = c.timeline.features.where((x) => x.id == id).firstOrNull;
    return f == null ? 'удалена' : '«${f.name}»';
  }

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final rules = c.paintRules;
    final kind = c.paintKind;
    final n = c.paintTargets(_rgb).length;
    final height = kind == PaintKind.height;
    // правило могли удалить или отменить
    final editing = _editing != null && rules.any(_editing!.sameTarget)
        ? _editing
        : _editing = null;
    final hint = TextStyle(fontSize: 12, color: p.textMuted);
    return GlassCard(
      solid: true,
      radius: Dims.sideRadius,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                BsIconView(BsIcons.paint, size: 20, color: p.text),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Покраска',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: p.text,
                    ),
                  ),
                ),
                GlassButton(
                  icon: BsIcons.close,
                  tooltip: 'Закрыть покраску (Esc)',
                  small: true,
                  onPressed: c.stopPainting,
                ),
              ],
            ),
            const PanelLabel('Что красить'),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final (k, icon, label, tip) in const [
                  (PaintKind.body, BsIcons.paintBody, 'Объект', 'Тело целиком'),
                  (
                    PaintKind.feature,
                    BsIcons.paintFeature,
                    'Операция',
                    'Все грани, созданные одной операцией',
                  ),
                  (
                    PaintKind.face,
                    BsIcons.paintFace,
                    'Грани',
                    'Отдельные грани и поверхности',
                  ),
                  (
                    PaintKind.height,
                    BsIcons.paintHeight,
                    'Высота',
                    'Всё между двумя высотами',
                  ),
                  (PaintKind.all, BsIcons.paintAll, 'Всё', 'Вся модель'),
                ])
                  GlassButton(
                    key: ValueKey('paint-${k.name}'),
                    icon: icon,
                    label: label,
                    tooltip: tip,
                    small: true,
                    active: k == kind,
                    onPressed: () => c.setPaintKind(k),
                  ),
              ],
            ),
            const PanelLabel('Цвет'),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final (rgb, name) in kPaintColors)
                  ColorSwatchButton(
                    rgb: rgb,
                    name: name,
                    active: rgb == _rgb,
                    onTap: () => setState(() => _rgb = rgb),
                  ),
                ColorSwatchButton(
                  rgb: null,
                  name: 'Цвет материала (снять покраску)',
                  active: _rgb == null,
                  onTap: () => setState(() => _rgb = null),
                ),
              ],
            ),
            const SizedBox(height: 6),
            TextField(
              controller: _hex,
              decoration: InputDecoration(
                labelText: 'Свой цвет, код',
                hintText: '#C0C5CC',
                helperText: 'Выбран: ${paintColorName(_rgb)}',
                isDense: true,
              ),
              onChanged: _setHex,
            ),
            const SizedBox(height: 8),
            if (height) ...[
              _endField(_from, 'От, мм', 'от стола', top: false),
              const SizedBox(height: 8),
              GlassSegmented<bool>(
                value: _byDist,
                items: const [
                  (
                    value: false,
                    icon: BsIcons.extTo,
                    label: 'До',
                    showLabel: true,
                  ),
                  (
                    value: true,
                    icon: BsIcons.extDistance,
                    label: 'На расстояние',
                    showLabel: true,
                  ),
                ],
                onChanged: (v) => setState(() {
                  _byDist = v;
                  _distError = false;
                  _syncEnds();
                }),
              ),
              const SizedBox(height: 8),
              if (_byDist)
                ValueField(
                  controller: _dist,
                  label: 'Расстояние, мм',
                  measure: c,
                  unit: '',
                  empty: () => '0',
                  decoration: InputDecoration(
                    hintText: 'вверх, с минусом — вниз',
                    errorText: _distError ? 'Введите расстояние' : null,
                    isDense: true,
                  ),
                  onChanged: (_) {
                    if (_distError) setState(() => _distError = false);
                  },
                  onSubmitted: (_) => _paintSpan(),
                )
              else
                _endField(_to, 'До, мм', 'до верха', top: true),
              const SizedBox(height: 4),
              Text(
                'Число, формула или кнопка: выбрать грань, ребро, точку или объект на модели. Протяжка по полю меняет число.',
                style: hint,
              ),
            ] else if (kind != PaintKind.all)
              Text(
                n > 0
                    ? 'Выбрано: $n'
                    : switch (kind) {
                        PaintKind.body => 'Коснитесь объекта на модели',
                        PaintKind.feature =>
                          'Коснитесь любой грани, созданной нужной операцией',
                        _ => 'Коснитесь граней на модели, можно нескольких',
                      },
                style: hint,
              ),
            const SizedBox(height: 8),
            GlassButton(
              key: const ValueKey('paint-apply'),
              icon: BsIcons.paint,
              label: height && editing != null
                  ? 'Изменить'
                  : _rgb == null
                  ? 'Снять покраску'
                  : 'Покрасить',
              tooltip: height && editing != null
                  ? 'Заменить выбранное правило'
                  : 'Поверх уже покрашенного',
              glow: true,
              expand: true,
              onPressed: height
                  ? _paintSpan
                  : n > 0
                  ? () => c.paintPicked(_rgb)
                  : null,
            ),
            if (height && editing != null)
              TextButton(
                onPressed: () => setState(() => _editing = null),
                child: const Text('Не менять, красить новое'),
              ),
            if (c.message != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  c.message!,
                  style: const TextStyle(
                    color: SemanticColors.error,
                    fontSize: 12,
                  ),
                ),
              ),
            if (rules.isNotEmpty) ...[
              const PanelLabel('Покрашено, верхнее главнее'),
              for (var i = rules.length - 1; i >= 0; i--)
                _rule(rules, i, p, hint),
              ..._plan(hint),
              const SizedBox(height: 8),
              GlassButton(
                icon: BsIcons.paintPalette,
                label: 'Экспорт 3MF с цветами',
                tooltip: 'Для OrcaSlicer, Bambu Studio, PrusaSlicer',
                expand: true,
                onPressed: c.exportJob == null ? widget.onExport : null,
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Верх или низ модели по Z: с него начинается протяжка в пустом поле.
  double _modelZ(bool top) {
    double? z;
    for (final b in c.scene?.bodies ?? const <BodyMesh>[]) {
      for (var i = 2; i < b.positions.length; i += 3) {
        final v = b.positions[i];
        if (z == null || (top ? v > z : v < z)) z = v;
      }
    }
    return z ?? 0;
  }

  /// Граница диапазона: число или отступ от выбранного на модели.
  Widget _endField(
    TextEditingController t,
    String label,
    String empty, {
    required bool top,
  }) {
    final ref = top ? _toRef : _fromRef;
    final side = top ? _toSide : _fromSide;
    final h = ref == null ? null : c.refHeights(ref);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ValueField(
          controller: t,
          label: ref == null
              ? label
              : top
              ? 'До: отступ вверх, мм'
              : 'От: отступ вверх, мм',
          empty: () => ref == null ? _mm(_modelZ(top)) : '0',
          decoration: InputDecoration(
            hintText: ref == null ? empty : '0',
            isDense: true,
          ),
          suffix: IconButton(
            key: ValueKey(top ? 'paint-pick-to' : 'paint-pick-from'),
            icon: const BsIconView(BsIcons.pick, size: 18),
            tooltip: 'Выбрать на модели: грань, ребро, точку или объект',
            onPressed: () => _pickEnd(top),
          ),
          onChanged: (_) {},
          onSubmitted: (_) => _paintSpan(),
        ),
        if (ref != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                InputChip(
                  label: Text(c.geoLabel(ref)),
                  deleteButtonTooltipMessage: 'Задать числом',
                  onDeleted: () => setState(() {
                    if (top) {
                      _toRef = _toSide = null;
                    } else {
                      _fromRef = _fromSide = null;
                    }
                    t.clear();
                    _syncEnds();
                  }),
                ),
                // у плоской грани и точки высота одна
                if (h != null && h.$2 - h.$1 > 1e-3)
                  ActionChip(
                    label: Text(switch (side) {
                      'bottom' => 'по низу',
                      'top' => 'по верху',
                      _ => 'целиком',
                    }),
                    tooltip: 'Какая высота выбранного: целиком, низ или верх',
                    onPressed: () => setState(() {
                      final next = switch (side) {
                        null => 'bottom',
                        'bottom' => 'top',
                        _ => null,
                      };
                      top ? _toSide = next : _fromSide = next;
                    }),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _rule(List<PaintRule> rules, int i, GlassPalette p, TextStyle hint) {
    final r = rules[i];
    final note =
        r.error ??
        (r.used
            ? null
            : r.kind == PaintKind.height
            ? 'На этой высоте ничего нет'
            : 'Больше нет на модели');
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        children: [
          ColorSwatchButton(
            rgb: r.rgb,
            name: 'Перекрасить в выбранный цвет: ${paintColorName(_rgb)}',
            onTap: () => c.setPaint([...rules]..[i] = r.withColor(_rgb)),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: InkWell(
              onTap: r.kind == PaintKind.height ? () => _edit(r) : null,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _name(r),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14, color: p.text),
                  ),
                  if (note != null)
                    Text(
                      note,
                      style: hint.copyWith(color: SemanticColors.warning),
                    )
                  else if (r.fromRef != null ||
                      r.toRef != null ||
                      r.distance != null)
                    Text(switch ((r.fromValue, r.toValue)) {
                      (final a?, final b?) => '${_mm(a)}–${_mm(b)} мм',
                      (final a?, _) => 'выше ${_mm(a)} мм',
                      (_, final b?) => 'ниже ${_mm(b)} мм',
                      _ => '',
                    }, style: hint),
                ],
              ),
            ),
          ),
          if (i < rules.length - 1)
            GlassButton(
              icon: BsIcons.paintUp,
              tooltip: 'Поверх следующего',
              small: true,
              onPressed: () => c.setPaint(
                [...rules]
                  ..removeAt(i)
                  ..insert(i + 1, r),
              ),
            ),
          const SizedBox(width: 4),
          GlassButton(
            icon: BsIcons.delete,
            tooltip: 'Убрать',
            small: true,
            onPressed: () => c.setPaint([...rules]..removeAt(i)),
          ),
        ],
      ),
    );
  }

  List<Widget> _plan(TextStyle hint) {
    final layer = double.tryParse(_layer.text.replaceAll(',', '.')) ?? 0;
    final plan = layer >= 0.01 ? c.printPlan(layer) : null;
    final ch = plan?.changes ?? const [];
    return [
      const PanelLabel('Печать'),
      Row(
        children: [
          SizedBox(
            width: 92,
            child: TextField(
              controller: _layer,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp('[0-9.,]')),
              ],
              decoration: const InputDecoration(
                labelText: 'Слой, мм',
                isDense: true,
              ),
              onChanged: (_) => setState(() {}),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              plan == null
                  ? 'Введите высоту слоя'
                  : ch.isEmpty
                  ? 'Без смены материала'
                  : 'Смен материала: ${ch.length}\n'
                        '${ch.length <= 4 ? 'на высоте ${ch.map((x) => _mm(x.z)).join(', ')} мм' : 'слоёв с несколькими цветами: ${plan.mixedLayers}'}',
              style: hint,
            ),
          ),
        ],
      ),
    ];
  }
}

/// Кружок цвета; null — перечёркнутый «цвет материала».
class ColorSwatchButton extends StatelessWidget {
  const ColorSwatchButton({
    required this.rgb,
    required this.name,
    required this.onTap,
    this.active = false,
  });
  final int? rgb;
  final String name;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    return Tooltip(
      message: name,
      child: Semantics(
        button: true,
        selected: active,
        label: name,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Container(
            width: 34,
            height: 34,
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: active ? p.accent : Colors.transparent,
                width: 2,
              ),
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: rgb == null ? p.glassFill : Color(0xFF000000 | rgb!),
                border: Border.all(color: p.textMuted.withValues(alpha: .5)),
              ),
              child: rgb == null
                  ? BsIconView(
                      BsIcons.paintReset,
                      size: 16,
                      color: p.text,
                    )
                  : null,
            ),
          ),
        ),
      ),
    );
  }
}
