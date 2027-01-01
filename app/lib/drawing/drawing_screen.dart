import 'dart:io';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/core_api.dart';
import '../export/save_file.dart';
import '../settings/screen_calibration.dart';
import '../state/app_settings.dart';
import '../theme/palette.dart';
import '../widgets/glass.dart';
import 'drawing_sheet.dart';
import '../widgets/bs_icons.dart';

/// Лист чертежа с видами модели: главный, сверху, слева, изометрия и
/// разрез А–А. Линии считает ядро (bs_view_project), раскладку, масштаб,
/// штриховку и основную надпись — интерфейс.
class DrawingScreen extends StatefulWidget {
  const DrawingScreen({super.key, required this.doc, required this.title, this.lowMemory = false, this.settings});
  final CoreDocument doc;
  final String title;
  final bool lowMemory;

  /// Калибровка экрана — для «натуральной величины».
  final AppSettings? settings;

  @override
  State<DrawingScreen> createState() => DrawingScreenState();
}

class DrawingScreenState extends State<DrawingScreen> {
  final o = DrawingOptions();
  final _zoom = TransformationController();

  /// Ширина листа на экране при масштабе 1 (px), для «натуральной величины».
  double _fitWidthPx = 0;

  @override
  void dispose() {
    _zoom.dispose();
    super.dispose();
  }

  /// Лист в натуральную величину: 1 мм листа = 1 мм экрана.
  Future<void> _realSize() async {
    final st = widget.settings;
    final v = views;
    if (st == null || v == null || _fitWidthPx <= 0) return;
    await withRealScale(context, st, (k) {
      final l = layoutSheet(v, o);
      final want = l.size.width * k; // px на экране
      final f = want / _fitWidthPx;
      final size = MediaQuery.sizeOf(context);
      final c = Offset(size.width / 2, size.height / 2);
      _zoom.value = Matrix4.identity()
        ..translateByDouble(c.dx * (1 - f), c.dy * (1 - f), 0, 1)
        ..scaleByDouble(f, f, 1, 1);
    });
  }
  SheetViews? views;
  String? error;
  bool loading = true;
  bool _busy = false;
  String? _result;

  /// Габарит тел в мире: min xyz, max xyz (для плоскости разреза).
  List<double>? _bounds;
  int _sectionReq = 0;

  /// По какому методу проекций построен боковой вид в [_plain].
  bool? _plainThird;

  /// Смена стандарта: при смене угла проекций боковой вид строится заново.
  Future<void> _setStandard(DrawingStandard st) async {
    setState(() => o.setStandard(st));
    _persist();
    if (_plainThird != null && _plainThird != st.thirdAngle) {
      setState(() => loading = true);
      await _load();
    }
  }

  @visibleForTesting
  Future<void> setStandardForTest(DrawingStandard st) => _setStandard(st);

  @override
  void initState() {
    super.initState();
    if (widget.lowMemory) o.format = SheetFormat.a4.toSystem(o.format.ansi);
    _restore();
    _load();
  }

  /// Настройки листа из проекта (.bsk, запись drawings/sheet1.json).
  void _restore() {
    try {
      final data = widget.doc.getEntry(DrawingOptions.entryName);
      if (data == null) return;
      final j = jsonDecode(utf8.decode(data));
      if (j is Map) o.applyJson(j.cast<String, Object?>());
    } on Object {
      // повреждённая запись — начинаем с настроек по умолчанию
    }
  }

  /// Каждое изменение листа сразу в документ: сохранится вместе с проектом.
  void _persist() {
    try {
      widget.doc.setEntry(DrawingOptions.entryName, utf8.encode(jsonEncode(o.toJson())));
    } on CoreException catch (e) {
      _result = 'Лист не сохранён в проект: ${e.message}';
    }
  }

  Future<void> _load() async {
    final scene = widget.doc.acquireScene();
    try {
      final bodies = scene.bodies.where((b) => b.flags & (BodyFlags.preview | BodyFlags.previewCut) == 0);
      if (bodies.isNotEmpty) {
        final mn = [double.infinity, double.infinity, double.infinity];
        final mx = [-double.infinity, -double.infinity, -double.infinity];
        for (final b in bodies) {
          for (var i = 0; i < 3; i++) {
            mn[i] = math.min(mn[i], b.bboxMin[i]);
            mx[i] = math.max(mx[i], b.bboxMax[i]);
          }
        }
        _bounds = [...mn, ...mx];
      }
    } finally {
      scene.release();
    }
    if (_bounds == null) {
      setState(() {
        loading = false;
        error = 'В модели нет тел. Выдавите или вращением создайте тело, затем откройте лист.';
      });
      return;
    }
    try {
      // по одному: ядро считает проекции в фоне, UI не замирает
      final front = await widget.doc.projectView(const ViewRequest(view: StdView.front));
      final top = await widget.doc.projectView(const ViewRequest(view: StdView.top));
      // боковой вид: первый угол — вид слева, третий (ASME) — вид справа
      final third = o.standard.thirdAngle;
      final left = await widget.doc.projectView(ViewRequest(view: third ? StdView.right : StdView.left));
      final iso = await widget.doc.projectView(const ViewRequest(view: StdView.iso, hidden: false));
      if (!mounted) return;
      _plainThird = third;
      setState(() {
        _plain = SheetViews(front: front, top: top, left: left, iso: iso, dims: _modelDims());
        views = _plain;
        loading = false;
      });
      if (o.section) await _updateSection();
    } on CoreException catch (e) {
      if (!mounted) return;
      setState(() {
        loading = false;
        error = e.status == CoreStatus.no3d
            ? (e.message.isNotEmpty ? e.message : 'Виды для чертежа появятся, когда в ядре будет 3D-модуль.')
            : 'Не удалось построить виды: ${e.message}';
      });
    }
  }

  SheetViews? _plain;

  /// Размеры чертежей модели; ошибка ядра не мешает построить лист.
  List<ModelDim> _modelDims() {
    try {
      return collectModelDims(widget.doc);
    } on Object {
      return const [];
    }
  }

  /// Точка плоскости разреза: центр детали, по глубине — [DrawingOptions.sectionAt].
  List<double> _sectionOrigin() {
    final b = _bounds!;
    return [(b[0] + b[3]) / 2, b[1] + (b[4] - b[1]) * o.sectionAt, (b[2] + b[5]) / 2];
  }

  @visibleForTesting
  Future<void> widgetUpdateSection() => _updateSection();

  @visibleForTesting
  void persistForTest() => _persist();

  Future<void> _updateSection() async {
    final plain = _plain;
    if (plain == null) return;
    if (!o.section) {
      setState(() => views = plain);
      return;
    }
    final req = ++_sectionReq;
    final origin = _sectionOrigin();
    setState(() => loading = true);
    try {
      final cut = await widget.doc.projectView(ViewRequest(view: StdView.front, section: SectionPlane(origin)));
      if (!mounted || req != _sectionReq) return;
      setState(() {
        views = SheetViews(
            front: cut, top: plain.top, left: plain.left, iso: plain.iso, sectionOrigin: origin, dims: plain.dims);
        loading = false;
        error = null;
      });
    } on CoreException catch (e) {
      if (!mounted || req != _sectionReq) return;
      setState(() {
        loading = false;
        views = plain;
        _result = 'Разрез не построен: ${e.message}';
      });
    }
  }

  String get _fileName => '${widget.title} — лист.${o.transparent ? 'png' : 'jpg'}';

  Future<void> _save() async {
    final v = views;
    if (v == null || _busy) return;
    setState(() {
      _busy = true;
      _result = null;
    });
    try {
      final sw = Stopwatch()..start();
      // телефон: 200 dpi — лист A3 в 300 dpi (70 МБ в памяти) падал на Android
      final mobile = !kIsWeb && (Platform.isAndroid || Platform.isIOS);
      final dpi = widget.lowMemory ? 150.0 : mobile ? 200.0 : 300.0;
      final pxPerMm = dpi / 25.4;
      final l = layoutSheet(v, o);
      final pic = recordSheet(l, v, o, title: widget.title, pxPerMm: pxPerMm);
      final pw = (l.size.width * pxPerMm).round(), ph = (l.size.height * pxPerMm).round();
      final bytes = o.transparent ? await pictureToPng(pic, pw, ph) : await pictureToJpeg(pic, pw, ph, quality: o.quality, dpi: dpi);
      pic.dispose();
      final path = await saveImageBytes(bytes, _fileName);
      sw.stop();
      if (!mounted) return;
      setState(() => _result = path == null
          ? (kIsWeb ? 'Готово: ${(bytes.length / 1024).round()} КБ' : null)
          : 'Сохранено: $path (${(bytes.length / 1024).round()} КБ, ${sw.elapsedMilliseconds} мс)');
    } catch (e) {
      if (mounted) setState(() => _result = 'Не удалось сохранить: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = GlassPalette.of(context);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () => Navigator.pop(context),
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): _save,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: LayoutBuilder(builder: (context, cons) {
            final pad = MediaQuery.paddingOf(context);
            final side = cons.maxWidth >= 760;
            const barH = 56.0;
            final panelW = side ? 340.0 : cons.maxWidth;
            final panelH = side ? cons.maxHeight - pad.vertical - barH : math.min(cons.maxHeight * 0.42, 420.0);
            // лист — на весь экран (под меню тоже); вписывается в свободную
            // от панелей часть, а при увеличении уходит под них
            final free = EdgeInsets.fromLTRB(
              pad.left + 12,
              pad.top + barH + 8,
              (side ? panelW + 12 : 0) + pad.right + 12,
              (side ? 0 : panelH + 8) + pad.bottom + 12,
            );
            return Stack(children: [
              const Positioned.fill(child: GlassBackground()),
              Positioned.fill(child: _preview(context, free)),
              Positioned(
                left: pad.left + 8,
                right: pad.right + 8,
                top: pad.top + 8,
                child: Row(children: [
                  GlassButton(icon: BsIcons.back, tooltip: 'Назад (Esc)', onPressed: () => Navigator.pop(context)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('Лист с видами',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: p.text)),
                  ),
                  if (loading)
                    const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                  const SizedBox(width: 8),
                  GlassButton(
                    icon: BsIcons.fit,
                    tooltip: 'Весь лист',
                    small: true,
                    onPressed: () => _zoom.value = Matrix4.identity(),
                  ),
                  if (widget.settings != null) ...[
                    const SizedBox(width: 4),
                    GlassButton(
                      key: const ValueKey('sheetRealSize'),
                      icon: BsIcons.realSize,
                      tooltip: 'Натуральная величина (1:1 на экране)',
                      small: true,
                      onPressed: _realSize,
                    ),
                  ],
                ]),
              ),
              Positioned(
                right: pad.right + (side ? 12 : 0),
                bottom: pad.bottom + (side ? 12 : 0),
                width: side ? panelW : cons.maxWidth - pad.horizontal,
                height: panelH,
                child: Padding(
                  padding: side ? EdgeInsets.zero : const EdgeInsets.fromLTRB(8, 0, 8, 8),
                  child: GlassCard(radius: Dims.sideRadius, child: _settings(context)),
                ),
              ),
            ]);
          }),
        ),
      ),
    );
  }

  Widget _preview(BuildContext context, EdgeInsets free) {
    final v = views;
    if (v == null) {
      return Padding(
        padding: free,
        child: Center(
          child: error == null
              ? const CircularProgressIndicator()
              : GlassCard(
                  child: Text(error!, textAlign: TextAlign.center, style: TextStyle(color: GlassPalette.of(context).text)),
                ),
        ),
      );
    }
    final l = layoutSheet(v, o);
    return InteractiveViewer(
      transformationController: _zoom,
      maxScale: 16,
      minScale: 0.5,
      clipBehavior: Clip.none,
      boundaryMargin: const EdgeInsets.all(double.infinity),
      child: Padding(
        padding: free,
        child: Center(
          child: AspectRatio(
            aspectRatio: l.size.width / l.size.height,
            child: LayoutBuilder(builder: (context, c) {
              _fitWidthPx = c.maxWidth;
              return DecoratedBox(
                decoration: const BoxDecoration(
                  boxShadow: [BoxShadow(color: Color(0x40000000), blurRadius: 24, offset: Offset(0, 6))],
                ),
                child: Semantics(
                  image: true,
                  label: 'Лист ${l.format.label}, ${o.standard.label}, масштаб ${o.scaleText(l.scale)}',
                  child: RepaintBoundary(
                    child: CustomPaint(
                      painter: _SheetPreviewPainter(l, v, o, widget.title),
                      size: Size.infinite,
                    ),
                  ),
                ),
              );
            }),
          ),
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
                ChoiceChip(
                  label: Text(l),
                  selected: v == value,
                  onSelected: (_) => setState(() {
                    f(v);
                    _persist();
                  }),
                ),
            ]),
          ],
        );
    Widget sw(String l, bool value, ValueChanged<bool> f) => SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text(l),
          value: value,
          onChanged: (v) => setState(() {
            f(v);
            _persist();
          }),
        );
    final ready = views != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            physics: const ClampingScrollPhysics(),
            children: [
              const PanelLabel('Стандарт'),
              Wrap(spacing: 6, runSpacing: 6, children: [
                for (final st in DrawingStandard.values)
                  ChoiceChip(
                    label: Text(st.label),
                    selected: st == o.standard,
                    onSelected: loading ? null : (_) => _setStandard(st),
                  ),
              ]),
              if (o.standard == DrawingStandard.asme)
                seg('Единицы размеров', o.units, const [(DrawingUnits.inch, 'Дюймы'), (DrawingUnits.mm, 'Миллиметры')],
                    (v) => o.units = v),
              seg('Формат', o.format, [for (final f in o.standard.formats) (f, f.label)], (v) => o.format = v),
              seg<double?>('Масштаб', o.scale, [
                (null, 'Авто'),
                for (final s in const [2.0, 1.0, 0.5, 0.2, 0.1]) (s, o.scaleText(s)),
              ], (v) => o.scale = v),
              const PanelLabel('Виды'),
              sw('Главный', o.front, (v) => o.front = v),
              sw('Сверху', o.top, (v) => o.top = v),
              sw(o.standard.thirdAngle ? 'Справа' : 'Слева', o.left, (v) => o.left = v),
              sw('Изометрия', o.iso, (v) => o.iso = v),
              sw('Невидимые линии', o.hidden, (v) => o.hidden = v),
              sw('Осевые линии', o.centerLines, (v) => o.centerLines = v),
              sw('Габаритные размеры', o.dims, (v) => o.dims = v),
              const PanelLabel('Разрез'),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('Разрез А–А вместо главного вида'),
                value: o.section,
                onChanged: ready
                    ? (v) {
                        setState(() => o.section = v);
                        _persist();
                        _updateSection();
                      }
                    : null,
              ),
              if (o.section)
                Row(children: [
                  Text('Глубина', style: TextStyle(color: p.textMuted, fontSize: 12)),
                  Expanded(
                    child: Slider(
                      value: o.sectionAt,
                      divisions: 20,
                      label: '${(o.sectionAt * 100).round()} %',
                      onChanged: (v) => setState(() => o.sectionAt = v),
                      onChangeEnd: (_) {
                        _persist();
                        _updateSection();
                      },
                    ),
                  ),
                ]),
              seg('Фон листа', o.background, const [
                (SheetBackground.blue, 'Синий'),
                (SheetBackground.white, 'Белый'),
                (SheetBackground.black, 'Чёрный'),
                (SheetBackground.transparent, 'Прозрачный'),
              ], (v) => o.background = v),
              if (o.transparent)
                seg('Линии', o.darkInk, const [(false, 'Белые'), (true, 'Чёрные')], (v) => o.darkInk = v),
              if (!o.transparent)
                seg('Качество JPEG', o.quality, const [(80, '80'), (92, '92'), (100, '100')], (v) => o.quality = v),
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
          label: _busy ? 'Сохраняется…' : (o.transparent ? 'Сохранить PNG' : 'Сохранить JPEG'),
          tooltip: o.transparent ? 'Сохранить PNG (Ctrl+S)' : 'Сохранить JPEG (Ctrl+S)',
          primary: true,
          expand: true,
          onPressed: _busy || !ready || kIsWeb ? null : _save,
        ),
      ],
    );
  }
}

class _SheetPreviewPainter extends CustomPainter {
  _SheetPreviewPainter(this.l, this.v, this.o, this.title)
      : sig = jsonEncode(o.toJson());
  final SheetLayout l;
  final SheetViews v;
  final DrawingOptions o;
  final String title;
  final String sig;

  @override
  void paint(Canvas canvas, Size size) {
    if (o.transparent) {
      // шахматка под прозрачным листом
      const cell = 8.0;
      final h = size.width * l.size.height / l.size.width;
      final a = Paint()..color = const Color(0xFF9AA3AE), b = Paint()..color = const Color(0xFF6B7480);
      for (var y = 0.0; y < h; y += cell) {
        for (var x = 0.0; x < size.width; x += cell) {
          canvas.drawRect(Rect.fromLTWH(x, y, cell, cell), ((x + y) / cell).round().isEven ? a : b);
        }
      }
    }
    canvas.saveLayer(Offset.zero & size, Paint());
    canvas.scale(size.width / l.size.width);
    SheetPainter(l, v, o, title: title, date: DateTime.now()).paint(canvas);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SheetPreviewPainter old) => old.sig != sig || !identical(old.v, v);
}
