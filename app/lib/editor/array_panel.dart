import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/core_api.dart';
import '../state/editor_controller.dart';
import '../theme/palette.dart';
import '../widgets/glass.dart';
import 'value_field.dart';
import '../widgets/bs_icons.dart';

/// Пресет функции на копию: значок, подпись и формула (её можно править
/// в поле как текст). `_%` — доля от первого экземпляра к последнему (0…1).
class ArrayPreset {
  const ArrayPreset(this.icon, this.label, this.formula);
  final BsIcon icon;
  final String label;
  final String Function(String key) formula;

  static String _base(String k) => k == 'scale' ? '1' : '0';
  static String _target(String k) => switch (k) {
    'scale' => '0.5',
    _ when k.startsWith('angle') => '90',
    _ => '10',
  };

  static final all = <ArrayPreset>[
    ArrayPreset(BsIcons.fnNone, 'Нет', (_) => ''),
    // плавно от исходного значения к целевому
    ArrayPreset(
      BsIcons.fnRamp,
      'Плавно к значению',
      (k) => '${_base(k)} + (${_target(k)} - ${_base(k)}) * _%',
    ),
    // подъём к значению посередине и возврат к исходному
    ArrayPreset(
      BsIcons.fnBump,
      'Туда и обратно',
      (k) => '${_base(k)} + (${_target(k)} - ${_base(k)}) * sin(_% * 180 deg)',
    ),
    // ступеньки: чётные экземпляры — исходные, нечётные — целевые
    ArrayPreset(
      BsIcons.fnAlternate,
      'Через один',
      (k) =>
          '${_base(k)} + (${_target(k)} - ${_base(k)}) * (i - 2 * floor(i / 2))',
    ),
    // волна: два периода по длине массива
    ArrayPreset(
      BsIcons.fnWave,
      'Волна',
      (k) => '${_base(k)} + (${_target(k)} - ${_base(k)}) * sin(_% * 720 deg)',
    ),
  ];
}

/// Окно массива: параметры, центр касанием, начальный и конечный угол,
/// направление, длина или шаг, функции на копию с пресетами.
class ArrayPanel extends StatefulWidget {
  const ArrayPanel({super.key, required this.c});
  final EditorController c;

  @override
  State<ArrayPanel> createState() => _ArrayPanelState();
}

class _ArrayPanelState extends State<ArrayPanel> {
  EditorController get c => widget.c;

  String _title(ArrayEdit a) => switch (a.kind) {
    'grid' =>
      a.existing ? 'Изменить прямоугольный массив' : 'Прямоугольный массив',
    'circular' => a.existing ? 'Изменить круговой массив' : 'Круговой массив',
    _ => a.existing ? 'Изменить массив по пути' : 'Массив по пути',
  };

  @override
  Widget build(BuildContext context) {
    final a = c.arrayEdit;
    if (a == null) return const SizedBox.shrink();
    final p = GlassScope.paletteOf(context);
    final kids = <Widget>[
      Row(
        children: [
          BsIconView(
            switch (a.kind) {
              'grid' => BsIcons.patternGrid,
              'circular' => BsIcons.patternCircular,
              _ => BsIcons.patternPath,
            },
            size: 20,
            color: p.text,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _title(a),
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: p.text,
              ),
            ),
          ),
        ],
      ),
      const SizedBox(height: 4),
      ...switch (a.kind) {
        'grid' => _grid(a),
        'circular' => _circular(a, p),
        _ => _path(a),
      },
      const PanelLabel('Функции на копию'),
      Text(
        a.kind == 'grid'
            ? 'Переменные: i, n, col, row, w_%, h_%, _% (0…1)'
            : a.kind == 'circular'
            ? 'Переменные: i, n, angle, _% (0…1)'
            : 'Переменные: i, n, length, curr_angle, length_%, _% (0…1)',
        style: TextStyle(fontSize: 12, color: p.textMuted),
      ),
      for (final (k, label, unit) in kArrayFunctions)
        _FunctionField(
          key: ValueKey('fn-$k'),
          a: a,
          c: c,
          k: k,
          label: label,
          unit: unit,
        ),
      if (a.error != null)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            a.error!,
            style: const TextStyle(color: SemanticColors.error, fontSize: 12),
          ),
        ),
      const SizedBox(height: 10),
      Row(
        children: [
          Expanded(
            child: GlassButton(
              icon: BsIcons.close,
              label: 'Отмена',
              tooltip: 'Отменить массив (Esc)',
              danger: true,
              expand: true,
              onPressed: c.cancelArray,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: GlassButton(
              icon: BsIcons.apply,
              label: 'Готово',
              tooltip: 'Оставить массив',
              glow: true,
              expand: true,
              onPressed: a.applied && a.error == null ? c.finishArray : null,
            ),
          ),
        ],
      ),
    ];
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): c.cancelArray,
      },
      child: GlassCard(
        solid: true,
        radius: Dims.sideRadius,
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        child: Scrollbar(
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: kids,
            ),
          ),
        ),
      ),
    );
  }

  Widget _int(String label, int v, ValueChanged<int> f, {int min = 1}) =>
      _NumField(
        key: ValueKey('int-$label'),
        label: label,
        value: '$v',
        integer: true,
        onValue: (x) {
          final n = x.round();
          if (n >= min) c.updateArray((_) => f(n));
        },
      );

  Widget _len(
    String label,
    double v,
    ValueChanged<double> f, {
    String unit = 'мм',
    bool allowZero = false,
  }) => _NumField(
    key: ValueKey('len-$label'),
    label: '$label, $unit',
    value: _fmt(v),
    onValue: (x) {
      if (x > 0 || (allowZero && x == 0)) c.updateArray((_) => f(x));
    },
  );

  Widget _mode(bool total, ValueChanged<bool> f) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: GlassSegmented<bool>(
      value: total,
      items: const [
        (
          value: false,
          icon: BsIcons.arrayStep,
          label: 'Шаг между центрами',
          showLabel: true,
        ),
        (
          value: true,
          icon: BsIcons.arrayTotal,
          label: 'Общая длина',
          showLabel: true,
        ),
      ],
      onChanged: (v) => c.updateArray((_) => f(v)),
    ),
  );

  List<Widget> _grid(ArrayEdit a) => [
    const PanelLabel('По X'),
    Row(
      children: [
        Expanded(child: _int('Количество', a.n1, (n) => a.n1 = n)),
        const SizedBox(width: 8),
        Expanded(
          child: _len(
            a.total1 ? 'Длина' : 'Шаг',
            a.total1 ? a.len1 : (a.n1 > 1 ? a.len1 / (a.n1 - 1) : a.len1),
            (x) => a.len1 = a.total1 ? x : x * (a.n1 > 1 ? a.n1 - 1 : 1),
          ),
        ),
      ],
    ),
    _mode(a.total1, (v) => a.total1 = v),
    const PanelLabel('По Y'),
    Row(
      children: [
        Expanded(child: _int('Количество', a.n2, (n) => a.n2 = n)),
        const SizedBox(width: 8),
        Expanded(
          child: _len(
            a.total2 ? 'Длина' : 'Шаг',
            a.total2 ? a.len2 : (a.n2 > 1 ? a.len2 / (a.n2 - 1) : a.len2),
            (x) => a.len2 = a.total2 ? x : x * (a.n2 > 1 ? a.n2 - 1 : 1),
          ),
        ),
      ],
    ),
    _mode(a.total2, (v) => a.total2 = v),
    _hint(
      'Тяните голубые стрелки на чертеже: медленно — шаг 0,1 мм, быстро — 0,5 мм',
    ),
  ];

  List<Widget> _circular(ArrayEdit a, GlassPalette p) => [
    _int('Количество вместе с оригиналом', a.count, (n) => a.count = n, min: 2),
    const PanelLabel('Центр'),
    Row(
      children: [
        Expanded(
          child: _signed('X, мм', a.center.x, (x) {
            a.center = Vec2(x, a.center.y);
            a.centerPoint = null;
          }),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _signed('Y, мм', a.center.y, (y) {
            a.center = Vec2(a.center.x, y);
            a.centerPoint = null;
          }),
        ),
      ],
    ),
    const SizedBox(height: 6),
    GlassButton(
      icon: BsIcons.pick,
      label: a.pickingCenter
          ? 'Коснитесь точки на чертеже…'
          : a.centerPoint != null
          ? 'Центр привязан к точке · указать другой'
          : 'Указать центр на чертеже',
      tooltip: 'Точка, центр окружности или дуги, или любое место',
      active: a.pickingCenter,
      expand: true,
      onPressed: c.pickArrayCenter,
    ),
    const PanelLabel('Углы'),
    Row(
      children: [
        Expanded(
          child: _signed('Начальный, °', a.startDeg, (x) => a.startDeg = x),
        ),
        const SizedBox(width: 8),
        Expanded(child: _signed('Конечный, °', a.endDeg, (x) => a.endDeg = x)),
      ],
    ),
    Padding(
      padding: const EdgeInsets.only(top: 6),
      child: GlassSegmented<bool>(
        value: a.cw,
        items: const [
          (
            value: false,
            icon: BsIcons.ccw,
            label: 'Против часовой',
            showLabel: true,
          ),
          (
            value: true,
            icon: BsIcons.cw,
            label: 'По часовой',
            showLabel: true,
          ),
        ],
        onChanged: (v) => c.updateArray((_) => a.cw = v),
      ),
    ),
    _hint(
      '360° — равномерно по кругу. Начальный угол — поворот первого экземпляра относительно оригинала.',
    ),
  ];

  Widget _signed(String label, double v, ValueChanged<double> f) => _NumField(
    key: ValueKey('ang-$label'),
    label: label,
    value: _fmt(v),
    onValue: (x) => c.updateArray((_) => f(x)),
  );

  List<Widget> _path(ArrayEdit a) => [
    _int('Количество вместе с оригиналом', a.count, (n) => a.count = n, min: 2),
    _len(
      a.totalPath
          ? 'Общая длина (0 — весь путь)'
          : 'Шаг (0 — равномерно по всему пути)',
      a.totalPath ? a.spacing * (a.count - 1) : a.spacing,
      (x) => a.spacing = a.totalPath ? x / (a.count - 1) : x,
      allowZero: true,
    ),
    _mode(a.totalPath, (v) => a.totalPath = v),
    SwitchListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: const Text('Поворачивать по пути'),
      value: a.align,
      onChanged: (v) => c.updateArray((_) => a.align = v),
    ),
    SwitchListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: const Text('С другого конца пути'),
      value: a.reverse,
      onChanged: (v) => c.updateArray((_) => a.reverse = v),
    ),
    _hint('Тяните голубую стрелку на чертеже, чтобы менять шаг'),
  ];

  Widget _hint(String t) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Text(
      t,
      style: TextStyle(
        fontSize: 12,
        color: GlassScope.paletteOf(context).textMuted,
      ),
    ),
  );

  static String _fmt(double v) {
    final r = (v * 1000).round() / 1000;
    return r == r.roundToDouble() ? r.toStringAsFixed(0) : '$r';
  }
}

/// Числовое поле: значение применяется по Enter и при уходе фокуса.
class _NumField extends StatefulWidget {
  const _NumField({
    super.key,
    required this.label,
    required this.value,
    required this.onValue,
    this.integer = false,
  });
  final String label;
  final String value;
  final bool integer;
  final ValueChanged<double> onValue;

  @override
  State<_NumField> createState() => _NumFieldState();
}

class _NumFieldState extends State<_NumField> {
  late final _t = TextEditingController(text: widget.value);
  final _f = FocusNode();

  @override
  void initState() {
    super.initState();
    _f.addListener(() {
      if (!_f.hasFocus) _commit();
    });
  }

  @override
  void didUpdateWidget(_NumField old) {
    super.didUpdateWidget(old);
    if (!_f.hasFocus && widget.value != _t.text) _t.text = widget.value;
  }

  @override
  void dispose() {
    _t.dispose();
    _f.dispose();
    super.dispose();
  }

  void _commit() {
    final v = double.tryParse(_t.text.replaceAll(',', '.').trim());
    if (v != null && '$v' != widget.value) widget.onValue(v);
  }

  @override
  Widget build(BuildContext context) => ValueField(
    controller: _t,
    focusNode: _f,
    label: widget.label,
    integer: widget.integer,
    angle: widget.label.contains('°') || widget.label.toLowerCase().contains('угол'),
    onChanged: (_) {},
    onScrub: (_) => _commit(),
    keyboardType: TextInputType.numberWithOptions(
      decimal: !widget.integer,
      signed: !widget.integer,
    ),
    onSubmitted: (_) => _commit(),
  );
}

/// Поле функции: формула текстом и пресеты значками.
class _FunctionField extends StatefulWidget {
  const _FunctionField({
    super.key,
    required this.a,
    required this.c,
    required this.k,
    required this.label,
    required this.unit,
  });
  final ArrayEdit a;
  final EditorController c;
  final String k;
  final String label;
  final String unit;

  @override
  State<_FunctionField> createState() => _FunctionFieldState();
}

class _FunctionFieldState extends State<_FunctionField> {
  late final _t = TextEditingController(
    text: widget.a.functions[widget.k] ?? '',
  );
  final _f = FocusNode();

  @override
  void initState() {
    super.initState();
    _f.addListener(() {
      if (!_f.hasFocus) _commit();
    });
  }

  @override
  void dispose() {
    _t.dispose();
    _f.dispose();
    super.dispose();
  }

  void _commit() {
    if (_t.text.trim() == (widget.a.functions[widget.k] ?? '').trim()) return;
    widget.c.updateArray((a) => a.functions[widget.k] = _t.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _t,
            focusNode: _f,
            decoration: InputDecoration(
              labelText: widget.unit.isEmpty
                  ? widget.label
                  : '${widget.label}, ${widget.unit}',
              hintText: widget.k == 'scale'
                  ? 'например 1 + 0.5 * _%'
                  : 'например 10 * sin(_% * 360 deg)',
              isDense: true,
            ),
            style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
            onSubmitted: (_) => _commit(),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final pr in ArrayPreset.all)
                Tooltip(
                  message: pr.label,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () {
                      final f = pr.formula(widget.k);
                      _t.text = f;
                      widget.c.updateArray((a) => a.functions[widget.k] = f);
                    },
                    child: Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: p.glassBorder),
                        color: p.glassFill,
                      ),
                      child: BsIconView(pr.icon, size: 18, color: p.text),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
