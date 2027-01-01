/// Окно «Картинка в чертёж»: предпросмотр контуров и настройки обводки.
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../canvas/blueprint_painter.dart' show paintPlacedImage;
import '../core/core_api.dart';
import '../editor/value_field.dart';
import '../state/editor_controller.dart';
import '../theme/palette.dart';
import '../widgets/glass.dart';
import '../widgets/glass_dialog.dart';
import 'picture_file.dart';
import '../widgets/bs_icons.dart';

/// Выбрать файл, настроить и вставить в чертёж; [picture] — id вставленной
/// картинки, которую настраивают заново. Из модели чертёж создаётся сам: на
/// выбранной грани или на XY. true — вставлено.
Future<bool> importPicture(
  BuildContext context,
  EditorController c,
  int picture, {
  PictureFile? file,
}) async {
  final old = c.sketchPictures.where((p) => p.id == picture).firstOrNull;
  // грань — до окна: новый чертёж появится, только если картинку вставят
  final plane = c.session == null
      ? c.pickedPlanarFace?.ref ?? 'origin/xy'
      : null;
  final f =
      file ??
      (old == null
          ? await _choose(context, c)
          : c.pictures.file(old.source, name: old.name));
  if (!context.mounted) return false;
  if (f == null) {
    if (old != null) _say(context, 'В проекте нет файла этой картинки: вставьте её заново.');
    return false;
  }
  final r = await showDialog<(CorePicture, Map<String, Object?>)>(
    context: context,
    barrierDismissible: false,
    builder: (_) => PictureDialog(c: c, file: f, options: old?.options),
  );
  if (r == null) return false;
  final (pic, options) = r;
  try {
    c.pictures.add(f);
    if (c.session == null) c.newSketch(plane: plane ?? 'origin/xy');
    if (c.session == null) return false;
    return c.putPicture(pic, options, replace: old?.id ?? 0);
  } finally {
    pic.close();
  }
}

/// Фото на плоскость: файл, дальше панель операции.
Future<void> placeImage(BuildContext context, EditorController c) async {
  final f = await _choose(context, c);
  if (f == null || !context.mounted) return;
  try {
    final double aspect;
    if (f.svg) {
      final pic = await f.open(c.core);
      aspect = pic.info.aspect;
      pic.close();
    } else {
      final im = await PictureFile.decode(f.bytes, 512);
      aspect = im.width / im.height;
      im.dispose();
    }
    c.startImage(f, aspect);
  } catch (e) {
    if (context.mounted) _say(context, _why(e));
  }
}

Future<PictureFile?> _choose(BuildContext context, EditorController c) async {
  try {
    return await PictureFile.choose();
  } catch (e) {
    if (context.mounted) _say(context, _why(e));
    return null;
  }
}

String _why(Object e) => switch (e) {
  CoreException(:final message) => message,
  FormatException(:final message) => message,
  _ => 'Не получилось открыть картинку: $e',
};

void _say(BuildContext context, String text) => showDialog<void>(
  context: context,
  builder: (ctx) => GlassDialog(
    title: const Text('Картинка'),
    content: Text(text),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(ctx),
        child: const Text('Понятно'),
      ),
    ],
  ),
);

/// Настройки обводки: то, что уходит в ядро.
class PictureSettings {
  String method = 'tone';

  /// null — подобрать.
  double? threshold;
  bool invert = false;
  double smooth = 1;

  /// Режим «Тень»: тоньше этого линий и щелей нет, мм; 0 — подобрать.
  double detail = 0;
  String strokes = 'auto';
  double width = 100, tolerance = 0.05, speck = 0.6;
  String part = 'all';
  bool frame = false, round = false;
  double margin = 5, corner = 0;
  bool auto = false;
  int perPiece = 1;
  double bridgeWidth = 1.5;
  List<Vec2> toggles = [];
  List<(Vec2, Vec2)> bridges = [];

  /// Положение в чертеже и прочее, что окно не меняет.
  Map<String, Object?> rest = {};

  static const _own = {
    'method', 'threshold', 'invert', 'smooth', 'detail', 'strokes', 'width', //
    'tolerance', 'speck', 'part', 'frame', 'toggles', 'bridges',
  };

  static PictureSettings from(Map<String, Object?> j) {
    final s = PictureSettings();
    double n(Map m, String k, double d) => (m[k] as num?)?.toDouble() ?? d;
    s.method = '${j['method'] ?? s.method}';
    final t = n(j, 'threshold', -1);
    s.threshold = t < 0 ? null : t;
    s.invert = j['invert'] == true;
    s.smooth = n(j, 'smooth', s.smooth);
    s.detail = n(j, 'detail', s.detail);
    s.strokes = '${j['strokes'] ?? s.strokes}';
    s.width = n(j, 'width', s.width);
    s.tolerance = n(j, 'tolerance', s.tolerance);
    s.speck = n(j, 'speck', s.speck);
    s.part = '${j['part'] ?? s.part}';
    if (j['frame'] case final Map f) {
      s.frame = true;
      s.margin = n(f, 'margin', s.margin);
      s.corner = n(f, 'corner', s.corner);
      s.round = f['shape'] == 'round';
    }
    Vec2 v(List l, int i) =>
        Vec2((l[i] as num).toDouble(), (l[i + 1] as num).toDouble());
    s.toggles = [
      for (final t in (j['toggles'] as List? ?? const [])) v(t as List, 0),
    ];
    if (j['bridges'] case final Map b) {
      s.auto = b['auto'] == true;
      s.perPiece = n(b, 'per_piece', 1).round();
      s.bridgeWidth = n(b, 'width', s.bridgeWidth);
      s.bridges = [
        for (final x in (b['list'] as List? ?? const []))
          (v(x as List, 0), v(x, 2)),
      ];
    }
    s.rest = {
      for (final e in j.entries)
        if (!_own.contains(e.key)) e.key: e.value,
    };
    return s;
  }

  Map<String, Object?> toJson() => {
    ...rest,
    'method': method,
    'threshold': threshold ?? -1.0,
    'invert': invert,
    'smooth': smooth,
    if (detail > 0) 'detail': detail,
    'strokes': strokes,
    'width': width,
    'tolerance': tolerance,
    'speck': speck,
    'part': part,
    if (frame)
      'frame': {
        'margin': margin,
        'corner': corner,
        'shape': round ? 'round' : 'rect',
      },
    'toggles': [
      for (final t in toggles) [t.x, t.y],
    ],
    'bridges': {
      'auto': auto,
      'per_piece': perPiece,
      'width': bridgeWidth,
      'list': [
        for (final (a, b) in bridges) [a.x, a.y, b.x, b.y, bridgeWidth],
      ],
    },
  };

  /// Новая ширина: отмеченное на картинке едет вместе с ней.
  void resize(double w) {
    final k = w / width;
    toggles = [for (final t in toggles) t * k];
    bridges = [for (final (a, b) in bridges) (a * k, b * k)];
    width = w;
  }
}

class PictureDialog extends StatefulWidget {
  const PictureDialog({
    super.key,
    required this.c,
    required this.file,
    this.options,
  });
  final EditorController c;
  final PictureFile file;

  /// Настройки уже вставленной картинки.
  final Map<String, Object?>? options;

  @override
  State<PictureDialog> createState() => _PictureDialogState();
}

class _PictureDialogState extends State<PictureDialog> {
  late final PictureSettings s = widget.options == null
      ? PictureSettings()
      : PictureSettings.from(widget.options!);
  CorePicture? _pic;
  ui.Image? _photo;
  PictureTrace? _trace;
  ui.Path _fill = ui.Path(), _open = ui.Path();
  String? _error;
  Timer? _wait;
  bool _busy = false, _again = false, _finishing = false, _given = false;
  bool _drawBridge = false;

  late final _width = TextEditingController(text: _fmt(s.width));
  late final _tol = TextEditingController(text: _fmt(s.tolerance));
  late final _detail = TextEditingController(text: _fmt(s.detail));
  late final _speck = TextEditingController(text: _fmt(s.speck));
  late final _margin = TextEditingController(text: _fmt(s.margin));
  late final _corner = TextEditingController(text: _fmt(s.corner));
  late final _bridge = TextEditingController(text: _fmt(s.bridgeWidth));

  static String _fmt(double v) {
    final t = v.toStringAsFixed(3);
    return t.contains('.') ? t.replaceFirst(RegExp(r'\.?0+$'), '') : t;
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final f = widget.file;
    try {
      final pic = await f.open(widget.c.core);
      if (!mounted) return pic.close();
      _pic = pic;
      if (!f.svg) {
        final im = await PictureFile.decode(f.bytes, 1200);
        if (!mounted) return im.dispose();
        _photo = im;
      }
      if (widget.options == null) {
        final h = pic.info.hints;
        s.method = '${h['method'] ?? s.method}';
        s.invert = h['invert'] == true;
        if (pic.info.widthMm > 0) {
          s.width = pic.info.widthMm;
          _width.text = _fmt(s.width);
        }
        s.rest = {'name': f.name, 'source': f.source};
      }
      setState(() {});
      unawaited(_run());
    } catch (e) {
      if (mounted) setState(() => _error = _why(e));
    }
  }

  @override
  void dispose() {
    _wait?.cancel();
    if (!_given) _pic?.close();
    _photo?.dispose();
    for (final t in [_width, _tol, _detail, _speck, _margin, _corner, _bridge]) {
      t.dispose();
    }
    super.dispose();
  }

  /// Настройка изменилась: обвести заново, но не на каждый шаг ползунка.
  void _change(VoidCallback f, {bool now = false}) {
    setState(f);
    _wait?.cancel();
    _wait = Timer(Duration(milliseconds: now ? 0 : 160), _run);
  }

  Future<void> _run() async {
    final pic = _pic;
    if (pic == null) return;
    if (_busy) {
      _again = true;
      return;
    }
    setState(() => _busy = true);
    do {
      _again = false;
      try {
        final t = await pic.trace(s.toJson());
        if (!mounted) return;
        _trace = t;
        _fill = tracePath(t);
        _open = tracePath(t, open: true);
        _error = null;
      } on CoreException catch (e) {
        if (!mounted) return;
        _error = e.message;
        _finishing = false;
      }
      setState(() {});
    } while (_again);
    setState(() => _busy = false);
    if (_finishing) _finish();
  }

  /// Вставить: сначала досчитать то, что изменили последним.
  void _finish() {
    if (_wait?.isActive ?? false) {
      _wait!.cancel();
      _finishing = true;
      unawaited(_run());
      return;
    }
    if (_busy) {
      setState(() => _finishing = true);
      return;
    }
    _finishing = false;
    if (_error != null || (_trace?.contours.isEmpty ?? true)) return;
    _given = true;
    Navigator.pop(context, (_pic!, s.toJson()));
  }

  void _number(String text, void Function(double v) set, {double min = 0}) {
    final double v;
    try {
      v = widget.c.doc
          .evalExpr(text.replaceAll(',', '.'), expected: ValueDim.length)
          .value;
    } on CoreException {
      return; // ещё не дописано
    }
    if (!v.isFinite || v < min) return;
    _change(() => set(v));
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final wide = mq.size.width >= 760;
    final height = math.max(
      80.0,
      math.min(
        720.0,
        // заголовок, кнопки и поля окна
        mq.size.height -
            mq.viewInsets.vertical -
            mq.padding.vertical -
            (wide ? 200 : 170),
      ),
    );
    final view = _preview(context);
    final settings = SingleChildScrollView(
      padding: const EdgeInsets.only(right: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: _settings(context),
      ),
    );
    return GlassDialog(
      title: Text(
        widget.options == null ? 'Картинка в чертёж' : 'Изменить картинку',
      ),
      maxWidth: wide ? 1080 : 760,
      scrollable: false,
      insetPadding: EdgeInsets.symmetric(
        horizontal: wide ? 20 : 8,
        vertical: wide ? 24 : 8,
      ),
      contentPadding: EdgeInsets.symmetric(
        horizontal: wide ? 20 : 12,
        vertical: 8,
      ),
      content: SizedBox(
        height: height,
        child: wide
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: view),
                  const SizedBox(width: 16),
                  SizedBox(width: 320, child: settings),
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(flex: 5, child: view),
                  const SizedBox(height: 10),
                  Expanded(flex: 6, child: settings),
                ],
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(
          key: const ValueKey('picture.insert'),
          onPressed:
              _finishing || _error != null || (_trace?.contours.isEmpty ?? true)
              ? null
              : _finish,
          child: Text(
            _finishing
                ? 'Считаю…'
                : widget.options == null
                ? 'Вставить'
                : 'Готово',
          ),
        ),
      ],
    );
  }

  Widget _preview(BuildContext context) {
    final info = _pic?.info;
    final t = _trace;
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (info == null)
            Center(
              child: _error == null
                  ? const CircularProgressIndicator()
                  : Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(_error!, textAlign: TextAlign.center),
                    ),
            )
          else
            PicturePreview(
              key: const ValueKey('picture.preview'),
              width: s.width,
              height: s.width / info.aspect,
              margin: s.frame ? s.margin : 0,
              photo: _photo,
              fill: _fill,
              open: _open,
              bridges: t?.bridges ?? const [],
              drawBridge: _drawBridge,
              bridgeWidth: s.bridgeWidth,
              onTap: _tap,
              onBridge: (a, b) =>
                  _change(() => s.bridges.add((a, b)), now: true),
            ),
          if (_busy)
            const Align(
              alignment: Alignment.topCenter,
              child: LinearProgressIndicator(minHeight: 2),
            ),
          if (info != null)
            Positioned(
              left: 8,
              right: 8,
              bottom: 8,
              child: IgnorePointer(
                child: Text(
                  _drawBridge
                      ? 'Проведите линию между частями. Касание перемычки убирает её'
                      : 'Касание области включает или выключает её',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    shadows: [Shadow(blurRadius: 4)],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Касание: проведённая рукой перемычка — убрать, область — переключить.
  void _tap(Vec2 p, double reach) {
    for (final (i, (a, b)) in s.bridges.indexed) {
      final d = b - a, l2 = d.x * d.x + d.y * d.y;
      final k = l2 == 0
          ? 0.0
          : (((p - a).x * d.x + (p - a).y * d.y) / l2).clamp(0.0, 1.0);
      if ((a + d * k).distanceTo(p) <= math.max(reach, s.bridgeWidth / 2)) {
        _change(() => s.bridges.removeAt(i), now: true);
        return;
      }
    }
    if (!_drawBridge) _change(() => s.toggles.add(p), now: true);
  }

  List<Widget> _settings(BuildContext context) {
    final muted = GlassScope.paletteOf(context).textMuted;
    final info = _pic?.info, t = _trace;
    final svg = widget.file.svg;
    Widget label(String x) => Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 4),
      child: Text(x, style: const TextStyle(fontWeight: FontWeight.w700)),
    );
    Widget note(String x, [Color? color]) => Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text(x, style: TextStyle(fontSize: 12, color: color ?? muted)),
    );
    Widget chips(
      String now,
      List<(String, String)> all,
      void Function(String) set,
    ) => Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final (k, l) in all)
          ChoiceChip(
            key: ValueKey('picture.$k'),
            label: Text(l),
            selected: now == k,
            onSelected: (_) => _change(() => set(k), now: true),
          ),
      ],
    );
    Widget toggle(String l, bool v, void Function(bool) set, {String? key}) =>
        SwitchListTile(
          key: key == null ? null : ValueKey('picture.$key'),
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text(l),
          value: v,
          onChanged: (x) => _change(() => set(x), now: true),
        );
    Widget field(
      TextEditingController t,
      String l,
      void Function(double) set, {
      double min = 0,
    }) => ValueField(
      controller: t,
      label: l,
      unit: '',
      onChanged: (v) => _number(v, set, min: min),
    );
    Widget pair(Widget a, Widget b) => Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          Expanded(child: a),
          const SizedBox(width: 8),
          Expanded(child: b),
        ],
      ),
    );

    final threshold = s.threshold ?? t?.threshold ?? 0.5;
    return [
      if (_error != null && info != null) note(_error!, SemanticColors.error),
      pair(
        field(_width, 'Ширина, мм', s.resize, min: 0.1),
        Text(
          info == null ? '' : 'Высота ${_fmt(_round(s.width / info.aspect))} мм',
          style: TextStyle(color: muted),
        ),
      ),
      if (!svg) ...[
        label('Как читать фото'),
        chips(s.method, const [
          ('tone', 'Свет и тень'),
          ('local', 'Рисунок'),
          ('lines', 'Линии'),
          ('subject', 'Предмет'),
          ('shadow', 'Тень'),
        ], (v) {
          s.method = v;
          s.threshold = null;
          s.toggles.clear();
        }),
        note(switch (s.method) {
          'tone' => 'Тёмное становится деталью: силуэты, портреты, логотипы.',
          'local' => 'Каждое место сравнивается с соседним: рисунки и текст при неровном свете.',
          'lines' => 'Обводятся границы предметов.',
          'shadow' => 'Портрет крупными тёмными пятнами: фон светлый, светлые части обведены, мелочь убрана. '
              'Для ламп, трафаретов и теней.',
          _ => 'Силуэт предмета на ровном фоне.',
        }),
        Row(
          children: [
            const Text('Порог'),
            Expanded(
              child: Slider(
                key: const ValueKey('picture.threshold'),
                value: threshold.clamp(0.0, 1.0),
                onChanged: (v) => _change(() => s.threshold = v),
              ),
            ),
            TextButton(
              onPressed: s.threshold == null
                  ? null
                  : () => _change(() => s.threshold = null, now: true),
              child: const Text('Авто'),
            ),
          ],
        ),
        Row(
          children: [
            const Text('Сгладить'),
            Expanded(
              child: Slider(
                value: s.smooth.clamp(0.0, 8.0),
                max: 8,
                onChanged: (v) => _change(() => s.smooth = v),
              ),
            ),
          ],
        ),
        if (s.method == 'shadow')
          pair(
            field(_detail, 'Не тоньше, мм', (v) => s.detail = v),
            Text('0 — подобрать самой', style: TextStyle(color: muted)),
          ),
      ] else ...[
        label('Линии рисунка'),
        chips(s.strokes, const [
          ('auto', 'Сами'),
          ('width', 'С толщиной'),
          ('center', 'По середине'),
        ], (v) => s.strokes = v),
        if ((info?.skippedText ?? 0) > 0)
          note(
            'Текст в SVG пропущен: переведите его в кривые в своём редакторе.',
            SemanticColors.warning,
          ),
        if ((info?.skippedImages ?? 0) > 0)
          note('Вложенные в SVG фото пропущены.', SemanticColors.warning),
      ],
      toggle('Поменять тёмное и светлое', s.invert, (v) {
        s.invert = v;
        s.toggles.clear();
      }, key: 'invert'),
      label('Что взять'),
      chips(s.part, const [
        ('all', 'Всё'),
        ('outer', 'Внешнюю форму'),
        ('inner', 'Внутренние детали'),
      ], (v) {
        s.part = v;
        s.toggles.clear();
      }),
      if (s.toggles.isNotEmpty)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => _change(s.toggles.clear, now: true),
            icon: const BsIconView(BsIcons.undo, size: 16),
            label: const Text('Вернуть выключенные области'),
          ),
        ),
      toggle(
        'Пластина вокруг, картинка — вырез',
        s.frame,
        (v) => s.frame = v,
        key: 'frame',
      ),
      if (s.frame) ...[
        pair(
          field(_margin, 'Поля, мм', (v) => s.margin = v),
          field(_corner, 'Скругление, мм', (v) => s.corner = v),
        ),
        toggle('Круглая пластина', s.round, (v) => s.round = v),
      ],
      label('Перемычки'),
      if (t != null && t.pieces > 1)
        note(
          'Отдельных частей: ${t.pieces}. Без перемычек они не будут держаться вместе.',
          SemanticColors.warning,
        )
      else if (t != null && t.pieces == 1)
        note('Всё держится одной деталью.'),
      toggle(
        'Соединить части сами',
        s.auto,
        (v) => s.auto = v,
        key: 'bridges',
      ),
      pair(
        field(
          _bridge,
          'Толщина, мм',
          (v) => s.bridgeWidth = v,
          min: 0.05,
        ),
        FilterChip(
          key: const ValueKey('picture.drawBridge'),
          avatar: const BsIconView(BsIcons.edit, size: 16),
          showCheckmark: false,
          label: const Text('Провести'),
          selected: _drawBridge,
          onSelected: (v) => setState(() => _drawBridge = v),
        ),
      ),
      if (s.auto)
        toggle(
          'По две на каждую часть',
          s.perPiece > 1,
          (v) => s.perPiece = v ? 2 : 1,
        ),
      label('Точность'),
      pair(
        field(_tol, 'Отклонение, мм', (v) => s.tolerance = v, min: 0.001),
        field(_speck, 'Убрать мельче, мм', (v) => s.speck = v),
      ),
      if (t != null)
        note(
          'Линий и дуг: ${t.edges}'
          '${t.simplified ? '. Мелкие подробности сглажены, чтобы чертёж не тормозил' : ''}',
        ),
    ];
  }

  static double _round(double v) => (v * 100).round() / 100;
}

/// Картинка с контурами поверх: масштаб колесом и двумя пальцами.
class PicturePreview extends StatefulWidget {
  const PicturePreview({
    super.key,
    required this.width,
    required this.height,
    required this.margin,
    required this.photo,
    required this.fill,
    required this.open,
    required this.bridges,
    required this.drawBridge,
    required this.bridgeWidth,
    required this.onTap,
    required this.onBridge,
  });

  /// Размер картинки, мм.
  final double width, height, margin;
  final ui.Image? photo;

  /// Материал и незамкнутые линии, мм, Y вверх.
  final ui.Path fill, open;
  final List<PictureBridge> bridges;
  final bool drawBridge;
  final double bridgeWidth;

  /// Место на картинке и сколько мм в 10 точках экрана.
  final void Function(Vec2 p, double reach) onTap;
  final void Function(Vec2 a, Vec2 b) onBridge;

  @override
  State<PicturePreview> createState() => _PicturePreviewState();
}

class _PicturePreviewState extends State<PicturePreview> {
  double _zoom = 1, _zoom0 = 1;
  Offset _pan = Offset.zero;
  Size _size = Size.zero;
  Offset _down = Offset.zero;
  Vec2? _a, _b;

  /// Точек экрана в мм при [_zoom] = 1.
  double get _fit {
    final w = widget.width + 2 * widget.margin,
        h = widget.height + 2 * widget.margin;
    return math.max(
      1e-6,
      0.92 * math.min(_size.width / w, _size.height / h),
    );
  }

  Vec2 _mm(Offset p) {
    final k = _fit * _zoom, d = p - _size.center(_pan);
    return Vec2(d.dx / k, -d.dy / k);
  }

  void _zoomAt(Offset focal, double z) {
    final n = z.clamp(0.5, 40.0), c = _size.center(Offset.zero);
    _pan = focal - c - (focal - c - _pan) * (n / _zoom);
    _zoom = n;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      _size = box.biggest;
      return Listener(
        // жест начинается не сразу: перемычка — от места касания
        onPointerDown: (e) => _down = e.localPosition,
        onPointerSignal: (e) {
          if (e is PointerScrollEvent) {
            setState(
              () => _zoomAt(
                e.localPosition,
                _zoom * math.exp(-e.scrollDelta.dy / 400),
              ),
            );
          }
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) =>
              widget.onTap(_mm(d.localPosition), 10 / (_fit * _zoom)),
          onScaleStart: (d) {
            _zoom0 = _zoom;
            if (widget.drawBridge && d.pointerCount == 1) {
              _a = _b = _mm(_down);
            }
          },
          onScaleUpdate: (d) => setState(() {
            if (d.pointerCount > 1) _a = _b = null;
            if (_a != null) {
              _b = _mm(d.localFocalPoint);
              return;
            }
            _pan += d.focalPointDelta;
            if (d.pointerCount > 1) {
              _zoomAt(d.localFocalPoint, _zoom0 * d.scale);
            }
          }),
          onScaleEnd: (_) {
            final a = _a, b = _b;
            setState(() => _a = _b = null);
            if (a != null && b != null && a.distanceTo(b) * _fit * _zoom > 6) {
              widget.onBridge(a, b);
            }
          },
          child: CustomPaint(
            size: Size.infinite,
            painter: _PreviewPainter(widget, _fit * _zoom, _pan, _a, _b),
          ),
        ),
      );
    },
  );
}

class _PreviewPainter extends CustomPainter {
  _PreviewPainter(this.w, this.k, this.pan, this.a, this.b);
  final PicturePreview w;
  final double k;
  final Offset pan;
  final Vec2? a, b;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..clipRect(Offset.zero & size)
      ..drawRect(
        Offset.zero & size,
        Paint()..color = const Color(0xFF14304F),
      );
    final o = size.center(pan);
    if (w.photo case final im?) {
      paintPlacedImage(
        canvas,
        im,
        o,
        Offset(w.width * k, 0),
        Offset(0, -w.height * k),
        0.45,
      );
    }
    canvas
      ..save()
      ..translate(o.dx, o.dy)
      ..scale(k, -k);
    canvas.drawPath(w.fill, Paint()..color = const Color(0xB34FA3FF));
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4 / k
      ..color = Colors.white;
    canvas
      ..drawPath(w.fill, line)
      ..drawPath(w.open, line);
    Paint bar(Color c, double width) => Paint()
      ..color = c
      ..strokeWidth = math.max(width, 2 / k);
    for (final x in w.bridges) {
      canvas.drawLine(
        Offset(x.a.x, x.a.y),
        Offset(x.b.x, x.b.y),
        bar(const Color(0xE6FFB020), x.width),
      );
    }
    if (a != null && b != null) {
      canvas.drawLine(
        Offset(a!.x, a!.y),
        Offset(b!.x, b!.y),
        bar(const Color(0xFFFFD166), w.bridgeWidth),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PreviewPainter o) =>
      o.w != w || o.k != k || o.pan != pan || o.a != a || o.b != b;
}
