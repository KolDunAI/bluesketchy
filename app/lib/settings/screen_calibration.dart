import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../state/app_settings.dart';
import '../widgets/glass.dart';
import '../widgets/glass_dialog.dart';
import '../widgets/bs_icons.dart';

/// Физический размер экрана: сколько логических пикселей в миллиметре.
///
/// Калибровка по линейке хранится отдельно для каждого экрана (у складных
/// и многоэкранных устройств их несколько): ключ — id экрана и его размер в
/// пикселях. Пока экран не откалиброван, берётся DisplayMetrics.xdpi/ydpi
/// (Android, через канал `bluesketch/display`), иначе — номинальные 160 dpi
/// (Android) или 96 dpi (настольные системы) на логический пиксель.
class ScreenScale {
  ScreenScale._();

  static const _channel = MethodChannel('bluesketch/display');
  static const _key = 'screenCalib';

  /// Предлагать при открытии проекта (в тестах — нет).
  static bool autoOffer = kIsWeb || !Platform.environment.containsKey('FLUTTER_TEST');

  /// Экраны, для которых в этом запуске нажали «Позже».
  static final Set<String> _postponed = {};

  /// Ответ платформы для экрана: xdpi, ydpi (физические точки на дюйм).
  static final Map<String, (double, double)> _dpi = {};

  /// Ключ текущего экрана: id и размер в физических пикселях (без учёта
  /// поворота).
  static String keyOf(BuildContext context) {
    final d = View.maybeOf(context)?.display;
    if (d == null) return 'default';
    final w = d.size.width.round(), h = d.size.height.round();
    return '${d.id}:${math.max(w, h)}x${math.min(w, h)}';
  }

  static double _dpr(BuildContext context) => View.maybeOf(context)?.devicePixelRatio ?? 1;

  /// Запросить xdpi/ydpi у Android (один раз на экран).
  static Future<void> warmUp(BuildContext context) async {
    final key = keyOf(context);
    if (_dpi.containsKey(key) || kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      final m = await _channel.invokeMapMethod<String, Object?>('metrics');
      final x = (m?['xdpi'] as num?)?.toDouble();
      final y = (m?['ydpi'] as num?)?.toDouble();
      if (x != null && y != null && x > 30 && y > 30) _dpi[key] = (x, y);
    } on Object {
      // нет канала (старая сборка) — номинальные dpi
    }
  }

  /// Калибровка экрана или null.
  static (double, double)? calibrated(AppSettings s, String key) {
    final all = s.json(_key);
    if (all is! Map) return null;
    final v = all[key];
    if (v is! Map) return null;
    final x = (v['x'] as num?)?.toDouble(), y = (v['y'] as num?)?.toDouble();
    if (x == null || y == null || x <= 0 || y <= 0) return null;
    return (x, y);
  }

  static bool isCalibrated(BuildContext context, AppSettings s) => calibrated(s, keyOf(context)) != null;

  /// Логических пикселей на мм по горизонтали и вертикали.
  static (double, double) pxPerMm(BuildContext context, AppSettings s) {
    final key = keyOf(context);
    final c = calibrated(s, key);
    if (c != null) return c;
    return estimate(context);
  }

  /// Оценка без калибровки (xdpi/ydpi или номинал).
  static (double, double) estimate(BuildContext context) {
    final key = keyOf(context);
    final dpr = _dpr(context);
    final dpi = _dpi[key];
    if (dpi != null) return (dpi.$1 / 25.4 / dpr, dpi.$2 / 25.4 / dpr);
    final nominal = defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS ? 160.0 : 96.0;
    return (nominal / 25.4, nominal / 25.4);
  }

  /// Средний масштаб (для вида, где одна шкала).
  static double scale(BuildContext context, AppSettings s) {
    final (x, y) = pxPerMm(context, s);
    return (x + y) / 2;
  }

  /// Физических пикселей на мм (для файла «в натуральную величину»).
  static double devicePxPerMm(BuildContext context, AppSettings s) => scale(context, s) * _dpr(context);

  static void save(AppSettings s, String key, double x, double y) {
    final all = <String, Object?>{...?(s.json(_key) as Map?)?.cast<String, Object?>()};
    all[key] = {'x': x, 'y': y};
    s.setJson(_key, all);
  }

  static void reset(AppSettings s, String key) {
    final all = <String, Object?>{...?(s.json(_key) as Map?)?.cast<String, Object?>()};
    all.remove(key);
    s.setJson(_key, all);
  }

  /// Всплывающее предложение откалибровать, если у текущего экрана нет
  /// значений (и в этом запуске не нажимали «Позже»). [reason] — зачем.
  /// Возвращает true, если экран откалиброван (или был).
  static Future<bool> offer(BuildContext context, AppSettings s, {String? reason, bool force = false}) async {
    if (!force && reason == null && !autoOffer) return false;
    await warmUp(context);
    if (!context.mounted) return false;
    final key = keyOf(context);
    if (isCalibrated(context, s)) return true;
    if (!force && _postponed.contains(key)) return false;
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => GlassDialog(
        title: const Text('Точный размер экрана'),
        content: Text(
          '${reason ?? 'Для этого экрана ещё нет калибровки.'}\n\n'
          'Сейчас размер берётся из данных системы и может отличаться на несколько процентов. '
          'Приложите линейку к экрану и подгоните шкалу — это займёт полминуты.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Позже')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Откалибровать')),
        ],
      ),
    );
    if (go != true) {
      _postponed.add(key);
      return false;
    }
    if (!context.mounted) return false;
    return calibrate(context, s);
  }

  /// Окно калибровки по линейке.
  static Future<bool> calibrate(BuildContext context, AppSettings s) async {
    await warmUp(context);
    if (!context.mounted) return false;
    final key = keyOf(context);
    final start = pxPerMm(context, s);
    final est = estimate(context);
    final r = await showDialog<(double, double)>(
      context: context,
      builder: (ctx) => _CalibrationDialog(start: start, estimate: est),
    );
    if (r == null) return false;
    save(s, key, r.$1, r.$2);
    return true;
  }
}

class _CalibrationDialog extends StatefulWidget {
  const _CalibrationDialog({required this.start, required this.estimate});
  final (double, double) start;
  final (double, double) estimate;

  @override
  State<_CalibrationDialog> createState() => _CalibrationDialogState();
}

class _CalibrationDialogState extends State<_CalibrationDialog> {
  late double _x = widget.start.$1;
  late double _y = widget.start.$2;
  bool _vertical = false;
  final _measured = TextEditingController();

  double get _k => _vertical ? _y : _x;
  set _k(double v) => _vertical ? _y = v : _x = v;

  void _nudge(double f) => setState(() => _k = (_k * f).clamp(1.0, 80.0));

  @override
  void dispose() {
    _measured.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final size = MediaQuery.sizeOf(context);
    // длина шкалы: целые сантиметры, сколько влезает
    final avail = (_vertical ? size.height * 0.45 : math.min(size.width - 80, 520.0));
    final cm = math.max(2, (avail / (_k * 10)).floor());
    final lenMm = cm * 10.0;
    return GlassDialog(
      title: const Text('Калибровка по линейке'),
      maxWidth: 600,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Приложите линейку к шкале и тяните ползунок, пока деления не совпадут '
            '(${lenMm.round()} мм). Или измерьте шкалу и введите её длину.',
            style: TextStyle(color: p.textMuted, fontSize: 13),
          ),
          const SizedBox(height: 8),
          GlassSegmented<bool>(
            value: _vertical,
            items: const [
              (value: false, icon: BsIcons.toolDimension, label: 'По горизонтали', showLabel: true),
              (value: true, icon: BsIcons.extDistance, label: 'По вертикали', showLabel: true),
            ],
            onChanged: (v) => setState(() => _vertical = v),
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: _vertical ? lenMm * _y + 16 : 64,
            child: CustomPaint(painter: _RulerPainter(_k, lenMm, _vertical, p.text)),
          ),
          const SizedBox(height: 8),
          Row(children: [
            IconButton(tooltip: 'Чуть меньше', onPressed: () => _nudge(1 / 1.002), icon: const BsIconView(StdIcons.remove)),
            Expanded(
              child: Slider(
                value: _k.clamp(widget.estimate.$1 * 0.6, widget.estimate.$1 * 1.6).toDouble(),
                min: widget.estimate.$1 * 0.6,
                max: widget.estimate.$1 * 1.6,
                onChanged: (v) => setState(() => _k = v),
              ),
            ),
            IconButton(tooltip: 'Чуть больше', onPressed: () => _nudge(1.002), icon: const BsIconView(StdIcons.add)),
          ]),
          TextField(
            controller: _measured,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: 'Длина шкалы по линейке, мм',
              hintText: lenMm.toStringAsFixed(0),
            ),
            onSubmitted: (v) {
              final m = double.tryParse(v.replaceAll(',', '.'));
              if (m == null || m <= 0) return;
              setState(() {
                _k = _k * lenMm / m;
                _measured.clear();
              });
            },
          ),
          const SizedBox(height: 6),
          Text(
            '1 мм = ${_x.toStringAsFixed(3)} × ${_y.toStringAsFixed(3)} px',
            style: TextStyle(color: p.textMuted, fontSize: 12),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Отмена')),
        TextButton(
          onPressed: () => setState(() {
            _x = widget.estimate.$1;
            _y = widget.estimate.$2;
          }),
          child: const Text('По данным системы'),
        ),
        FilledButton(onPressed: () => Navigator.pop(context, (_x, _y)), child: const Text('Сохранить')),
      ],
    );
  }
}

class _RulerPainter extends CustomPainter {
  _RulerPainter(this.k, this.lenMm, this.vertical, this.color);
  final double k;
  final double lenMm;
  final bool vertical;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;
    final o = vertical ? Offset(size.width / 2 - 30, 8) : const Offset(4, 8);
    for (var mm = 0; mm <= lenMm.round(); mm++) {
      final t = mm * k;
      final h = mm % 10 == 0 ? 22.0 : mm % 5 == 0 ? 15.0 : 9.0;
      if (vertical) {
        canvas.drawLine(o + Offset(0, t), o + Offset(h, t), paint);
      } else {
        canvas.drawLine(o + Offset(t, 0), o + Offset(t, h), paint);
      }
      if (mm % 10 == 0) {
        final tp = TextPainter(
          text: TextSpan(text: '${mm ~/ 10}', style: TextStyle(color: color, fontSize: 11)),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, vertical ? o + Offset(26, t - 7) : o + Offset(t - tp.width / 2, 26));
      }
    }
    final line = Paint()
      ..color = color
      ..strokeWidth = 1.5;
    if (vertical) {
      canvas.drawLine(o, o + Offset(0, lenMm * k), line);
    } else {
      canvas.drawLine(o, o + Offset(lenMm * k, 0), line);
    }
  }

  @override
  bool shouldRepaint(_RulerPainter o) => o.k != k || o.lenMm != lenMm || o.vertical != vertical || o.color != color;
}

/// Ждать, пока экран откалибруют или отложат, — затем выполнить [then] с
/// масштабом «в натуральную величину» (логических px на мм).
Future<void> withRealScale(BuildContext context, AppSettings s, void Function(double pxPerMm) then) async {
  await ScreenScale.offer(context, s, reason: 'Чтобы показать модель в натуральную величину, нужен точный размер экрана.');
  if (!context.mounted) return;
  then(ScreenScale.scale(context, s));
}

/// Подпись для кнопки.
const kRealSizeLabel = 'Натуральная величина';

/// Иконка для кнопки.
const kRealSizeIcon = BsIcons.realSize;

/// Для отладки на устройстве.
String describeScale(BuildContext context, AppSettings s) {
  final (x, y) = ScreenScale.pxPerMm(context, s);
  final cal = ScreenScale.isCalibrated(context, s) ? 'калибровка' : 'оценка';
  return '1 мм = ${x.toStringAsFixed(2)}×${y.toStringAsFixed(2)} px ($cal)';
}
