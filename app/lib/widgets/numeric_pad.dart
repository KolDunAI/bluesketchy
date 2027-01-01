import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/core_api.dart';
import '../theme/palette.dart';
import 'glass.dart';
import 'scrub.dart';
import 'bs_icons.dart';

/// Ввод размера, расстояния или параметра: поле с системной клавиатурой
/// (Android, Windows) — доступны любые выражения, имена параметров и
/// единицы. Под полем — значение на лету и параметры для вставки касанием.
class NumericPad extends StatefulWidget {
  const NumericPad({
    super.key,
    required this.initial,
    required this.title,
    required this.evaluate,
    required this.onSubmit,
    required this.onCancel,
    this.params = const [],
    this.dim = ValueDim.length,
  });

  final String initial;
  final String title;

  /// Проверка на лету (bs_expr_eval): значение или текст ошибки.
  final String Function(String expr) evaluate;

  /// Вернуть текст ошибки, если ядро не приняло выражение.
  final String? Function(String expr) onSubmit;
  final VoidCallback onCancel;
  final List<Parameter> params;
  final ValueDim dim;

  @override
  State<NumericPad> createState() => _NumericPadState();
}

class _NumericPadState extends State<NumericPad> {
  late final TextEditingController _c = TextEditingController(text: widget.initial)
    ..selection = TextSelection(baseOffset: 0, extentOffset: widget.initial.length);
  final _focus = FocusNode();
  String? _error;

  @override
  void initState() {
    super.initState();
    _c.addListener(() => setState(() => _error = null));
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  @override
  void dispose() {
    _c.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _insert(String s) {
    final sel = _c.selection;
    final t = _c.text;
    final start = sel.isValid ? sel.start : t.length;
    final end = sel.isValid ? sel.end : t.length;
    _c.value = TextEditingValue(
      text: t.replaceRange(start, end, s),
      selection: TextSelection.collapsed(offset: start + s.length),
    );
  }

  void _submit() {
    final e = widget.onSubmit(_c.text);
    if (e != null) setState(() => _error = e);
  }

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final live = _c.text.trim().isEmpty ? '' : widget.evaluate(_c.text);
    final liveIsError = live.startsWith('!');
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): widget.onCancel,
      },
      child: GlassCard(
        solid: true,
        padding: const EdgeInsets.all(12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                Expanded(
                  child: Text(widget.title,
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: p.text)),
                ),
                GlassButton(
                  icon: BsIcons.close,
                  tooltip: 'Отмена (Esc)',
                  small: true,
                  onPressed: widget.onCancel,
                ),
              ]),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: p.glassFill,
                  borderRadius: BorderRadius.circular(Dims.fieldRadius),
                  border: Border.all(
                      color: _error != null || liveIsError
                          ? SemanticColors.warning
                          : p.glassBorder),
                ),
                // протяжка по полю влево/вправо меняет число
                child: ScrubArea(
                  overField: true,
                  value: () => _c.text,
                  angle: widget.dim == ValueDim.angle,
                  onChanged: (v) => _c.value = TextEditingValue(
                    text: v,
                    selection: TextSelection.collapsed(offset: v.length),
                  ),
                  child: TextField(
                  controller: _c,
                  focusNode: _focus,
                  // системная клавиатура: выражения, имена параметров, единицы
                  keyboardType: TextInputType.text,
                  textInputAction: TextInputAction.done,
                  autocorrect: false,
                  enableSuggestions: false,
                  smartDashesType: SmartDashesType.disabled,
                  smartQuotesType: SmartQuotesType.disabled,
                  style: TextStyle(
                      fontFamily: kMonoFont,
                      fontFamilyFallback: kMonoFallback,
                      fontSize: 20,
                      color: p.text),
                  decoration: InputDecoration(
                    border: InputBorder.none,
                    isDense: true,
                    suffixIcon: BsIconView(BsIcons.scrub, size: 20, color: p.textMuted),
                  ),
                  onSubmitted: (_) => _submit(),
                ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 6, 4, 6),
                child: Text(
                  _error ?? (liveIsError ? live.substring(1) : live.isEmpty ? ' ' : '= $live'),
                  maxLines: 2,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: _error != null || liveIsError ? SemanticColors.warning : p.textMuted,
                  ),
                ),
              ),
              _mathKeys(p),
              if (widget.params.isNotEmpty) _paramChips(p),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                  child: GlassButton(
                    icon: BsIcons.close,
                    label: 'Отмена',
                    tooltip: 'Отмена (Esc)',
                    expand: true,
                    onPressed: widget.onCancel,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: GlassButton(
                    icon: BsIcons.apply,
                    label: 'Готово',
                    tooltip: 'Готово (Enter)',
                    primary: true,
                    expand: true,
                    onPressed: _submit,
                  ),
                ),
              ]),
            ],
          ),
        ),
      ),
    );
  }

  /// Знаки и функции формул (на телефонной клавиатуре их искать долго):
  /// функция вставляется со скобками, курсор — внутри.
  Widget _mathKeys(GlassPalette p) {
    final unit = widget.dim == ValueDim.angle ? ' deg' : ' mm';
    const ops = ['+', '−', '×', '÷', '(', ')', '^'];
    const fns = ['sqrt', 'sin', 'cos', 'tan', 'atan', 'abs', 'min', 'max', 'round'];
    Widget key(String label, String text, {int back = 0, String? tip}) => Tooltip(
          message: tip ?? text.trim(),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () {
              _insert(text);
              if (back > 0) {
                final o = _c.selection.baseOffset - back;
                _c.selection = TextSelection.collapsed(offset: o);
              }
              _focus.requestFocus();
            },
            child: Container(
              constraints: const BoxConstraints(minWidth: 34, minHeight: 30),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              decoration: BoxDecoration(
                color: p.glassFill,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: p.glassBorder),
              ),
              child: Text(label,
                  style: TextStyle(fontFamily: kMonoFont, fontFamilyFallback: kMonoFallback, fontSize: 14, color: p.text)),
            ),
          ),
        );
    String wire(String op) => switch (op) { '−' => '-', '×' => '*', '÷' => '/', _ => op };
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      // одна строка с прокруткой: на телефоне над клавиатурой мало места
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        physics: const ClampingScrollPhysics(),
        child: Row(spacing: 6, children: [
        for (final o in ops) key(o, wire(o)),
        key('π', 'pi', tip: 'Число π'),
        for (final f in fns) key(f, '$f()', back: 1, tip: switch (f) {
          'min' || 'max' => '$f(a, b)',
          'sqrt' => 'Квадратный корень',
          _ => '$f(…)',
        }),
        key(unit.trim(), unit, tip: widget.dim == ValueDim.angle ? 'Градусы' : 'Миллиметры'),
      ])),
    );
  }

  /// Параметры и размеры — вставить имя касанием.
  Widget _paramChips(GlassPalette p) => Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 96),
          child: SingleChildScrollView(
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final x in widget.params)
                  ActionChip(
                    label: Text('${x.name} = ${x.display}',
                        style: TextStyle(fontFamily: kMonoFont, fontFamilyFallback: kMonoFallback, color: p.text)),
                    onPressed: () {
                      _insert(x.name);
                      _focus.requestFocus();
                    },
                  ),
              ],
            ),
          ),
        ),
      );
}
