
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/core_api.dart';
import '../settings/screen_calibration.dart';
import '../state/app_settings.dart';
import '../theme/palette.dart';
import '../widgets/glass.dart';
import 'blueprint_export.dart';
import 'save_file.dart';
import '../widgets/bs_icons.dart';

/// Экран экспорта: предпросмотр ровно такой картинки, какая попадёт в файл,
/// и 4–6 настроек рядом (план UI, «Экспорт»). Запускает только пользователь.
class ExportScreen extends StatefulWidget {
  const ExportScreen({
    super.key,
    required this.sketch,
    required this.dimensions,
    required this.projectName,
    required this.sketchName,
    this.lowMemory = false,
    this.settings,
  });

  /// Для «натуральной величины» (калибровка экрана).
  final AppSettings? settings;

  final SkSnapshot sketch;
  final List<SkDimensionText> dimensions;
  final String projectName;
  final String sketchName;
  final bool lowMemory;

  @override
  State<ExportScreen> createState() => _ExportScreenState();
}

class _ExportScreenState extends State<ExportScreen> {
  late final o = BlueprintExportOptions(size: widget.lowMemory ? ExportSize.px1920 : ExportSize.px3840);
  bool _busy = false;
  String? _result;

  /// Натуральная величина: без калибровки — предложить её или отложить.
  Future<void> _real({bool offer = true}) async {
    final st = widget.settings;
    if (st == null) return;
    if (offer) {
      await ScreenScale.offer(context, st, reason: 'Для картинки в натуральную величину нужен точный размер экрана.');
    }
    if (!mounted) return;
    setState(() => o.realPxPerMm = ScreenScale.devicePxPerMm(context, st));
  }

  String get _fileName => '${widget.projectName} — ${widget.sketchName}.jpg';

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _result = null;
    });
    try {
      final sw = Stopwatch()..start();
      final bytes = await renderBlueprintJpeg(widget.sketch, widget.dimensions, o, title: widget.projectName);
      sw.stop();
      final path = await saveJpegBytes(bytes, _fileName);
      if (path == null && !kIsWeb) {
        setState(() => _busy = false);
        return;
      }
      setState(() => _result = path == null
          ? 'Готово: ${(bytes.length / 1024).round()} КБ за ${sw.elapsedMilliseconds} мс'
          : 'Сохранено: $path (${(bytes.length / 1024).round()} КБ, ${sw.elapsedMilliseconds} мс)');
    } catch (e) {
      setState(() => _result = 'Не удалось сохранить: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () => Navigator.pop(context),
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): _save,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: Stack(children: [
            const Positioned.fill(child: GlassBackground()),
            SafeArea(
              child: LayoutBuilder(builder: (context, cons) {
                final side = cons.maxWidth >= 760;
                final preview = Padding(
                  padding: const EdgeInsets.all(12),
                  child: _Preview(sketch: widget.sketch, dims: widget.dimensions, o: o, title: widget.projectName),
                );
                final panel = Padding(
                  padding: const EdgeInsets.all(12),
                  child: GlassCard(
                    radius: Dims.sideRadius,
                    child: _settings(context),
                  ),
                );
                return Column(children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                    child: Row(children: [
                      GlassButton(icon: BsIcons.back, tooltip: 'Назад (Esc)', onPressed: () => Navigator.pop(context)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text('Синька в JPEG', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: GlassPalette.of(context).text)),
                      ),
                    ]),
                  ),
                  Expanded(
                    child: side
                        ? Row(children: [Expanded(child: preview), SizedBox(width: 340, child: panel)])
                        : Column(children: [Expanded(child: preview), Flexible(child: panel)]),
                  ),
                ]);
              }),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _settings(BuildContext context) {
    final p = GlassPalette.of(context);
    Widget seg<T>(String label, T value, List<(T, String)> items, ValueChanged<T> f) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PanelLabel(label),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final (v, l) in items)
                ChoiceChip(label: Text(l), selected: v == value, onSelected: (_) => setState(() => f(v))),
            ]),
          ],
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            physics: const ClampingScrollPhysics(),
            children: [
              seg('Область', o.area, const [(ExportArea.whole, 'Весь чертёж')], (v) => o.area = v),
              seg('Размер', o.size, [
                for (final s in ExportSize.values)
                  if (s != ExportSize.real || widget.settings != null) (s, s.label),
              ], (v) {
                o.size = v;
                if (v == ExportSize.real) _real();
              }),
              if (o.size == ExportSize.real && widget.settings != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Row(children: [
                    Expanded(
                      child: Text(
                        describeScale(context, widget.settings!),
                        style: TextStyle(fontSize: 12, color: p.textMuted),
                      ),
                    ),
                    TextButton(
                      onPressed: () async {
                        await ScreenScale.calibrate(context, widget.settings!);
                        if (mounted) _real(offer: false);
                      },
                      child: const Text('Калибровать'),
                    ),
                  ]),
                ),
              if (o.size.isSheet)
                seg<double?>('Масштаб', o.scale, [
                  (null, 'Авто'),
                  for (final s in const [2.0, 1.0, 0.5, 0.2, 0.1]) (s, BlueprintExportOptions.scaleLabel(s)),
                ], (v) => o.scale = v),
              const PanelLabel('Слои'),
              for (final (l, get, set) in <(String, bool Function(), void Function(bool))>[
                ('Сетка', () => o.grid, (v) => o.grid = v),
                ('Размеры', () => o.dimensions, (v) => o.dimensions = v),
                ('Вспомогательные линии', () => o.construction, (v) => o.construction = v),
                ('Значки ограничений', () => o.glyphs, (v) => o.glyphs = v),
                ('Штамп', () => o.stamp, (v) => o.stamp = v),
                ('Для печати (белый фон)', () => o.printMode, (v) => o.printMode = v),
              ])
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(l),
                  value: get(),
                  onChanged: (v) => setState(() => set(v)),
                ),
              seg('Качество JPEG', o.quality, const [(80, '80'), (92, '92'), (100, '100')], (v) => o.quality = v),
              if (widget.lowMemory && o.size != ExportSize.px1920)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text('Мало памяти: рекомендуем 1920 px', style: TextStyle(color: SemanticColors.warning, fontSize: 12)),
                ),
            ],
          ),
        ),
        if (_result != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(_result!, style: TextStyle(fontSize: 12, color: p.textMuted)),
          ),
        GlassButton(
          icon: _busy ? StdIcons.hourglass : BsIcons.export,
          label: _busy ? 'Сохраняется…' : 'Сохранить JPEG',
          tooltip: 'Сохранить JPEG (Ctrl+S)',
          primary: true,
          expand: true,
          onPressed: _busy || kIsWeb ? null : _save,
        ),
      ],
    );
  }
}

/// Предпросмотр: тот же рисовальщик и та же раскладка, что у файла.
class _Preview extends StatelessWidget {
  const _Preview({required this.sketch, required this.dims, required this.o, required this.title});
  final SkSnapshot sketch;
  final List<SkDimensionText> dims;
  final BlueprintExportOptions o;
  final String title;

  @override
  Widget build(BuildContext context) {
    final l = layoutBlueprint(sketch, o);
    return Center(
      child: AspectRatio(
        aspectRatio: l.size.width / l.size.height,
        child: DecoratedBox(
          decoration: const BoxDecoration(boxShadow: [BoxShadow(color: Color(0x40000000), blurRadius: 24, offset: Offset(0, 6))]),
          child: RepaintBoundary(
            child: CustomPaint(
              painter: _PreviewPainter(l, sketch, dims, o, title),
              size: Size.infinite,
            ),
          ),
        ),
      ),
    );
  }
}

class _PreviewPainter extends CustomPainter {
  _PreviewPainter(this.l, this.sketch, this.dims, this.o, this.title)
      : sig = '${o.size}${o.scale}${o.grid}${o.dimensions}${o.construction}${o.glyphs}${o.stamp}${o.printMode}${o.realPxPerMm}';
  final BlueprintLayout l;
  final SkSnapshot sketch;
  final List<SkDimensionText> dims;
  final BlueprintExportOptions o;
  final String title;
  final String sig;

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.width / l.size.width;
    canvas.save();
    canvas.scale(k);
    paintBlueprintSheet(canvas, l, sketch, dims, o, title: title, date: DateTime.now());
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PreviewPainter old) => old.sig != sig;
}
