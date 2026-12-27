import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../core/core_api.dart';
import '../theme/palette.dart';

/// Формат листа (альбомная ориентация), мм.
enum SheetBackground { blue, white, black, transparent }

enum SheetFormat {
  a4('A4', 297, 210),
  a3('A3', 420, 297),
  a2('A2', 594, 420),
  // ASME Y14.1: 11×8,5″, 17×11″, 22×17″
  ansiA('A (11×8.5″)', 279.4, 215.9, ansi: true),
  ansiB('B (17×11″)', 431.8, 279.4, ansi: true),
  ansiC('C (22×17″)', 558.8, 431.8, ansi: true);

  const SheetFormat(this.label, this.width, this.height, {this.ansi = false});
  final String label;
  final double width;
  final double height;
  final bool ansi;

  /// Буква размера для основной надписи ASME («SIZE»).
  String get letter => switch (this) { ansiA => 'A', ansiB => 'B', ansiC => 'C', _ => label };

  /// Ближайший формат другой системы: A4 ↔ A, A3 ↔ B, A2 ↔ C.
  SheetFormat toSystem(bool ansi) {
    if (this.ansi == ansi) return this;
    const pairs = [(a4, ansiA), (a3, ansiB), (a2, ansiC)];
    for (final (m, a) in pairs) {
      if (this == m || this == a) return ansi ? a : m;
    }
    return this;
  }
}

/// Стандарт оформления листа.
enum DrawingStandard {
  /// ЕСКД: первый угол, ГОСТ 2.104 (основная надпись), 2.302 (масштабы), 2.307.
  gost('ГОСТ (ЕСКД)'),

  /// ISO 128 / 5456-2 (первый угол) / 5457 (рамка) / 7200 (основная надпись) / 129.
  iso('ISO (Европа)'),

  /// ASME Y14.1 / Y14.3 (третий угол) / Y14.5 (размеры).
  asme('ASME (США)');

  const DrawingStandard(this.label);
  final String label;

  bool get thirdAngle => this == asme;
  bool get english => this != gost;

  /// Десятичный разделитель в размерах и масштабах.
  String get decimal => this == asme ? '.' : ',';

  List<SheetFormat> get formats =>
      this == asme ? const [SheetFormat.ansiA, SheetFormat.ansiB, SheetFormat.ansiC] : const [SheetFormat.a4, SheetFormat.a3, SheetFormat.a2];

  /// Допустимые масштабы, от увеличения к уменьшению.
  List<double> get scales => switch (this) {
        gost => const [10.0, 5.0, 4.0, 2.5, 2.0, 1.0, 0.5, 0.4, 0.2, 0.1, 0.05, 0.04, 0.025, 0.02, 0.01],
        iso => const [10.0, 5.0, 2.0, 1.0, 0.5, 0.2, 0.1, 0.05, 0.02, 0.01],
        asme => const [10.0, 4.0, 2.0, 1.0, 0.5, 0.25, 0.2, 0.1, 0.05, 0.02, 0.01],
      };

  /// По языку: русский и соседние → ГОСТ, США (и английский без страны) →
  /// ASME, остальные → ISO.
  static DrawingStandard forLocale(ui.Locale l) {
    const gostLangs = {'ru', 'be', 'kk', 'ky', 'uz', 'tg', 'hy', 'az'};
    if (gostLangs.contains(l.languageCode)) return gost;
    final cc = l.countryCode;
    if (cc == 'US' || cc == 'LR' || cc == 'MM') return asme;
    if (l.languageCode == 'en' && (cc == null || cc.isEmpty)) return asme;
    return iso;
  }
}

/// Единицы размеров на листе ASME.
enum DrawingUnits { mm, inch }

/// Настройки листа с видами.
class DrawingOptions {
  DrawingOptions({DrawingStandard? standard})
      : standard = standard ?? DrawingStandard.forLocale(localeOverride ?? ui.PlatformDispatcher.instance.locale) {
    format = format.toSystem(this.standard == DrawingStandard.asme);
  }

  /// Для тестов: язык вместо системного.
  static ui.Locale? localeOverride;

  DrawingStandard standard;

  /// Размеры в дюймах или мм (только ASME; ГОСТ и ISO — всегда мм).
  DrawingUnits units = DrawingUnits.mm;
  bool get inches => standard == DrawingStandard.asme && units == DrawingUnits.inch;

  /// Сменить стандарт: формат — ближайший в его системе, масштаб — авто,
  /// если в новом ряду такого нет.
  void setStandard(DrawingStandard s) {
    standard = s;
    format = format.toSystem(s == DrawingStandard.asme);
    if (scale != null && !s.scales.contains(scale)) scale = null;
  }

  List<double> get scales => standard.scales;

  String scaleText(double s) => scaleLabel(s, decimal: standard.decimal);

  SheetFormat format = SheetFormat.a3;
  bool front = true;
  bool top = true;
  bool left = true;
  bool iso = true;
  bool hidden = true;

  /// Главный вид заменяется фронтальным разрезом А–А, след плоскости — на
  /// виде сверху.
  bool section = false;

  /// Положение плоскости разреза по глубине детали (0 — передняя грань, 1 — задняя).
  double sectionAt = 0.5;

  /// null — автоматически по ряду ЕСКД.
  double? scale;

  /// Фон листа: синий (белые линии), белый (чёрные), чёрный (белые) или
  /// прозрачный (линии на выбор, сохраняется в PNG).
  SheetBackground background = SheetBackground.blue;

  /// Для прозрачного фона: чёрные линии вместо белых.
  bool darkInk = false;
  int quality = 92;

  bool get transparent => background == SheetBackground.transparent;

  Color get backgroundColor => switch (background) {
        SheetBackground.blue => BlueprintColors.day.background,
        SheetBackground.white => Colors.white,
        SheetBackground.black => Colors.black,
        SheetBackground.transparent => const Color(0x00000000),
      };

  Color get inkColor => switch (background) {
        SheetBackground.white => const Color(0xFF000000),
        SheetBackground.transparent when darkInk => const Color(0xFF000000),
        _ => Colors.white,
      };

  /// Габаритные размеры на главном виде и виде сверху.
  bool dims = true;

  /// Осевые и центровые линии.
  bool centerLines = true;

  /// Запись листа в .bsk.
  static const entryName = 'drawings/sheet1.json';

  Map<String, Object?> toJson() => {
        'version': 2,
        'standard': standard.name,
        'units': units.name,
        'format': format.name,
        'scale': scale,
        'views': {'front': front, 'top': top, 'left': left, 'iso': iso},
        'hidden': hidden,
        'section': section,
        'section_at': sectionAt,
        'background': background.name,
        'dark_ink': darkInk,
        'quality': quality,
        'dims': dims,
        'center_lines': centerLines,
      };

  void applyJson(Map<String, Object?> j) {
    // листы до появления выбора стандарта были по ГОСТ
    standard = DrawingStandard.values.where((s) => s.name == j['standard']).firstOrNull ?? DrawingStandard.gost;
    // до версии 2 дюймы стояли по умолчанию — такие листы открываются в мм
    units = (j['version'] as num? ?? 1) < 2
        ? DrawingUnits.mm
        : DrawingUnits.values.where((u) => u.name == j['units']).firstOrNull ?? units;
    format = SheetFormat.values.where((f) => f.name == j['format']).firstOrNull ?? format;
    format = format.toSystem(standard == DrawingStandard.asme);
    final sc = (j['scale'] as num?)?.toDouble();
    scale = sc != null && scales.contains(sc) ? sc : null;
    final v = (j['views'] as Map?)?.cast<String, Object?>() ?? const {};
    front = v['front'] as bool? ?? front;
    top = v['top'] as bool? ?? top;
    left = v['left'] as bool? ?? left;
    iso = v['iso'] as bool? ?? iso;
    hidden = j['hidden'] as bool? ?? hidden;
    section = j['section'] as bool? ?? section;
    sectionAt = ((j['section_at'] as num?)?.toDouble() ?? sectionAt).clamp(0.0, 1.0);
    background = SheetBackground.values.where((b) => b.name == j['background']).firstOrNull ??
        (j['print'] == true ? SheetBackground.white : background);
    darkInk = j['dark_ink'] as bool? ?? darkInk;
    quality = (j['quality'] as num?)?.toInt() ?? quality;
    dims = j['dims'] as bool? ?? dims;
    centerLines = j['center_lines'] as bool? ?? centerLines;
  }

  static String scaleLabel(double s, {String decimal = ','}) {
    String n(double x) => x == x.roundToDouble() ? x.round().toString() : x.toString().replaceAll('.', decimal);
    return s >= 1 ? '${n(s)}:1' : '1:${n(1 / s)}';
  }
}

/// Размер, заданный в чертеже модели, в мировых координатах — для вывода
/// на виде листа, плоскость которого параллельна плоскости чертежа.
class ModelDim {
  const ModelDim({
    required this.type,
    required this.value,
    required this.normal,
    required this.label,
    this.a,
    this.b,
    this.center,
    this.r = 0,
  });
  final SkConstraintType type;

  /// мм или радианы (угол)
  final double value;
  final List<double> normal;
  final List<double> label;
  final List<double>? a, b, center;
  final double r;
}

/// Все размеры чертежей модели (кроме скрытых и подавленных операций).
List<ModelDim> collectModelDims(CoreDocument doc) {
  final out = <ModelDim>[];
  for (final f in doc.timeline().features) {
    if (f.type != FeatureType.sketch || f.suppressed) continue;
    final SkSnapshot snap;
    final SketchPlane pl;
    try {
      snap = doc.sketchSnapshot(f.id);
      pl = doc.sketchPlane(f.id);
    } on CoreException {
      continue;
    }
    List<double> w(Vec2 q) => [
          for (var i = 0; i < 3; i++) pl.origin[i] + q.x * pl.xDir[i] + q.y * pl.yDir[i],
        ];
    Vec2? pt(int id) {
      final e = snap.entity(id);
      return e == null ? null : (e.type == SkEntityType.point ? e.p0 : null);
    }

    for (final c in snap.constraints) {
      if (!c.type.isDimension || !c.driving) continue;
      final e0 = c.refs.isEmpty ? null : snap.entity(c.refs.first);
      Vec2? a, b;
      switch (c.type) {
        case SkConstraintType.diameter || SkConstraintType.radius:
          if (e0 == null || !e0.isCurve) continue;
          out.add(ModelDim(
              type: c.type, value: c.value, normal: pl.normal, label: w(c.label), center: w(e0.p0), r: e0.radius));
          continue;
        case SkConstraintType.angle:
          out.add(ModelDim(type: c.type, value: c.value, normal: pl.normal, label: w(c.label)));
          continue;
        default:
          if (c.refs.length == 1 && e0 != null && e0.type == SkEntityType.line) {
            a = e0.p0;
            b = e0.p1;
          } else if (c.refs.length == 2) {
            final p0 = pt(c.refs[0]), p1 = pt(c.refs[1]);
            final l1 = snap.entity(c.refs[1]);
            if (p0 != null && p1 != null) {
              a = p0;
              b = p1;
            } else if (p0 != null && l1 != null && l1.type == SkEntityType.line) {
              // точка — прямая: основание перпендикуляра
              final d = l1.p1 - l1.p0;
              final len2 = d.x * d.x + d.y * d.y;
              final t = len2 == 0 ? 0.0 : ((p0.x - l1.p0.x) * d.x + (p0.y - l1.p0.y) * d.y) / len2;
              a = p0;
              b = Vec2(l1.p0.x + d.x * t, l1.p0.y + d.y * t);
            }
          }
          if (a == null || b == null) continue;
          if (c.type == SkConstraintType.distanceX) b = Vec2(b.x, a.y);
          if (c.type == SkConstraintType.distanceY) b = Vec2(a.x, b.y);
          out.add(ModelDim(type: c.type, value: c.value, normal: pl.normal, label: w(c.label), a: w(a), b: w(b)));
      }
    }
  }
  return out;
}

/// Проекции, полученные от ядра.
class SheetViews {
  const SheetViews({this.front, this.top, this.left, this.iso, this.sectionOrigin, this.dims = const []});

  /// Размеры чертежей модели.
  final List<ModelDim> dims;
  final ViewProjection? front;
  final ViewProjection? top;
  final ViewProjection? left;
  final ViewProjection? iso;

  /// Точка плоскости разреза в мире (если главный вид — разрез).
  final List<double>? sectionOrigin;
}

/// Вид на листе: перевод (u, v) → мм листа (ось Y вниз).
class PlacedView {
  PlacedView(this.p, this.ox, this.oy, this.scale);
  final ViewProjection p;
  final double ox, oy, scale;

  Offset map(double u, double v) => Offset(ox + u * scale, oy - v * scale);
  Rect get rect => Rect.fromPoints(map(p.bbox[0], p.bbox[1]), map(p.bbox[2], p.bbox[3]));
}

/// Раскладка листа в мм.
class SheetLayout {
  SheetLayout({
    required this.format,
    required this.frame,
    required this.stamp,
    required this.scale,
    this.front,
    this.top,
    this.left,
    this.iso,
    this.isoScale,
  });
  final SheetFormat format;
  final Rect frame;
  final Rect stamp;
  final double scale;
  final PlacedView? front, top, left, iso;
  final double? isoScale;

  Size get size => Size(format.width, format.height);
}

double _w(ViewProjection? p) => p == null ? 0 : p.bbox[2] - p.bbox[0];
double _h(ViewProjection? p) => p == null ? 0 : p.bbox[3] - p.bbox[1];

/// Раскладка. Первый угол (ГОСТ, ISO): главный вид слева сверху, вид сверху
/// под ним, вид слева справа от главного. Третий угол (ASME): вид сверху над
/// главным, вид справа справа от главного. Изометрия — в свободной клетке.
/// Боковой вид лежит в [SheetViews.left]: для третьего угла это вид справа.
SheetLayout layoutSheet(SheetViews v, DrawingOptions o) {
  final f = o.format;
  final std = o.standard;
  // рамка и основная надпись по стандарту
  final frame = switch (std) {
    DrawingStandard.gost => Rect.fromLTRB(20, 5, f.width - 5, f.height - 5), // ГОСТ 2.301
    DrawingStandard.iso => Rect.fromLTRB(20, 10, f.width - 10, f.height - 10), // ISO 5457
    DrawingStandard.asme => Rect.fromLTRB(12.7, 12.7, f.width - 12.7, f.height - 12.7), // ½″
  };
  final (sw, sh) = switch (std) {
    DrawingStandard.gost => (185.0, 55.0),
    DrawingStandard.iso => (180.0, 36.0),
    DrawingStandard.asme => (178.0, 44.0),
  };
  final stamp = Rect.fromLTRB(frame.right - sw, frame.bottom - sh, frame.right, frame.bottom);
  // место под надписи, размеры и линии разреза; размеры чертежей модели
  // выносятся за контур вида — им нужен ещё ряд
  final more = o.dims && v.dims.isNotEmpty ? 14.0 : 0.0;
  final gap = (o.dims ? 24.0 : 18.0) + more;
  // поля под габаритные размеры слева и справа
  final dimPad = (o.dims ? 14.0 : 0.0) + more;
  final area = Rect.fromLTRB(frame.left + 10 + dimPad, frame.top + 12, frame.right - 10, stamp.top - 8);

  final front = o.front ? v.front : null;
  final top = o.top ? v.top : null;
  final left = o.left ? v.left : null;
  final iso = o.iso ? v.iso : null;

  final colW = _w(front) > 0 ? _w(front) : math.max(_w(top), 0.0);
  final rowH = _h(front) > 0 ? _h(front) : math.max(_h(left), 0.0);
  final needW = colW + (left != null ? _w(left) : (iso != null ? _w(iso) : 0));
  final needH = rowH + (top != null ? _h(top) : (iso != null ? _h(iso) : 0));
  final gapsW = (left != null || iso != null) && colW > 0 ? gap : 0.0;
  final gapsH = (top != null || iso != null) && rowH > 0 ? gap : 0.0;

  var scale = o.scale ?? 1.0;
  if (o.scale == null) {
    scale = o.scales.last;
    for (final s in o.scales) {
      if (needW * s + gapsW <= area.width && needH * s + gapsH <= area.height) {
        scale = s;
        break;
      }
    }
  }

  final totalW = needW * scale + gapsW;
  final totalH = needH * scale + gapsH;
  final x0 = area.left + math.max(0.0, (area.width - totalW) / 2);
  final y0 = area.top + math.max(0.0, (area.height - totalH) / 2);

  // главный вид и проекционные связи: у главного и вида сверху общая u,
  // у главного и вида слева — общая v
  final mainU0 = front?.bbox[0] ?? top?.bbox[0] ?? 0;
  final mainV1 = front?.bbox[3] ?? left?.bbox[3] ?? 0;
  final third = std.thirdAngle;
  // третий угол: сверху — полоса вида сверху, главный — под ней
  final topBand = third && top != null ? _h(top) * scale + (rowH > 0 ? gap : 0) : 0.0;
  final frontY0 = y0 + topBand;
  final ox = x0 - mainU0 * scale;
  final oy = frontY0 + mainV1 * scale;
  final rightX = x0 + colW * scale + gapsW;
  final belowY = frontY0 + rowH * scale + gapsH;

  PlacedView? pf, pt, pl, pi;
  double? isoScale;
  if (front != null) pf = PlacedView(front, ox, oy, scale);
  if (top != null) {
    pt = PlacedView(top, ox, (third ? y0 : belowY) + top.bbox[3] * scale, scale);
  }
  if (left != null) pl = PlacedView(left, rightX - left.bbox[0] * scale, oy, scale);
  if (iso != null) {
    // свободная клетка справа: рядом с видом сверху (снизу у первого угла,
    // сверху у третьего), а без вида сверху — рядом с главным
    final Rect cell;
    if (third) {
      cell = top != null
          ? Rect.fromLTRB(rightX, y0, area.right, frontY0 - (rowH > 0 ? gap / 2 : 0))
          : Rect.fromLTRB(rightX, left != null ? belowY : y0, area.right, area.bottom);
    } else {
      cell = Rect.fromLTRB(rightX, top != null || left == null ? belowY : y0, area.right, area.bottom);
    }
    final cw = cell.width, ch = cell.height;
    isoScale = math.min(scale, math.min(cw / math.max(_w(iso), 1e-6), ch / math.max(_h(iso), 1e-6)) * 0.9);
    final cx = cell.left + (cw - _w(iso) * isoScale) / 2 - iso.bbox[0] * isoScale;
    final cy = cell.top + (ch - _h(iso) * isoScale) / 2 + iso.bbox[3] * isoScale;
    if (cw > 10 && ch > 10) pi = PlacedView(iso, cx, cy, isoScale);
  }
  return SheetLayout(
    format: f,
    frame: frame,
    stamp: stamp,
    scale: scale,
    front: pf,
    top: pt,
    left: pl,
    iso: pi,
    isoScale: pi == null ? null : isoScale,
  );
}

/// Рисует лист в мм; холст заранее масштабирован (px на мм).
class SheetPainter {
  SheetPainter(this.l, this.v, this.o, {required this.title, required this.date});
  final SheetLayout l;
  final SheetViews v;
  final DrawingOptions o;
  final String title;
  final DateTime date;

  Color get _bg => o.backgroundColor;
  Color get _ink => o.inkColor;

  // толщины по ГОСТ 2.303: основная s = 0,5…0,7; тонкая s/3…s/2
  static const _thick = 0.5;
  static const _thin = 0.25;

  void paint(Canvas canvas) {
    canvas.drawRect(Offset.zero & l.size, Paint()..color = _bg..blendMode = BlendMode.src);
    final frame = Paint()
      ..color = _ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = _thick;
    canvas.drawRect(l.frame, frame);
    _stamp(canvas);

    final section = o.section && v.sectionOrigin != null;
    for (final pv in [l.front, l.top, l.left, l.iso]) {
      if (pv != null) _view(canvas, pv, hatch: section && identical(pv, l.front));
      if (pv != null && o.centerLines && !identical(pv, l.iso)) _centers(canvas, pv);
    }
    _taken.clear();
    _stack.clear();
    if (o.dims) _overallDims(canvas);
    if (o.dims) _modelDims(canvas);
    if (section && l.front != null) {
      final name = switch (o.standard) {
        DrawingStandard.gost => 'А–А',
        DrawingStandard.iso => 'A–A',
        DrawingStandard.asme => 'SECTION A–A',
      };
      // ASME подписывает разрез под видом, ГОСТ и ISO — над ним
      final at = o.standard == DrawingStandard.asme
          ? l.front!.rect.bottomCenter + Offset(0, o.dims ? 18 : 9)
          : l.front!.rect.topCenter - const Offset(0, 9);
      _label(canvas, name, at);
      if (l.top != null) _cutTrace(canvas, l.top!, v.sectionOrigin!, l.front!.p.dir);
    }
    if (l.iso != null && l.isoScale != null && (l.isoScale! - l.scale).abs() > 1e-9) {
      final sc = o.scaleText(l.isoScale!);
      final t = switch (o.standard) {
        DrawingStandard.gost => 'Изометрия ($sc)',
        DrawingStandard.iso => 'Isometric view ($sc)',
        DrawingStandard.asme => 'ISOMETRIC VIEW  SCALE $sc',
      };
      _text(canvas, t, l.iso!.rect.topLeft - const Offset(0, 6), 3.5);
    }
  }

  Paint _line(double w) => Paint()
    ..color = _ink
    ..style = PaintingStyle.stroke
    ..strokeWidth = w
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;

  void _view(Canvas canvas, PlacedView pv, {bool hatch = false}) {
    final p = pv.p;
    if (hatch) _hatch(canvas, pv);
    Path path(List<dynamic> polys) {
      final out = Path();
      for (final poly in polys) {
        if (poly.length < 4) continue;
        final a = pv.map(poly[0], poly[1]);
        out.moveTo(a.dx, a.dy);
        for (var i = 2; i + 1 < poly.length; i += 2) {
          final b = pv.map(poly[i], poly[i + 1]);
          out.lineTo(b.dx, b.dy);
        }
      }
      return out;
    }

    if (o.hidden && p.hidden.isNotEmpty) {
      canvas.drawPath(_dash(path(p.hidden), 3, 1.5), _line(_thin));
    }
    if (p.smooth.isNotEmpty) canvas.drawPath(path(p.smooth), _line(_thin * 0.8));
    canvas.drawPath(path(p.visible), _line(_thick));
  }

  /// Штриховка сечения: тонкие линии под 45°, шаг 2 мм (ГОСТ 2.306).
  void _hatch(Canvas canvas, PlacedView pv) {
    for (final r in pv.p.sections) {
      final path = Path()..fillType = PathFillType.evenOdd;
      void ring(List<double> poly) {
        if (poly.length < 6) return;
        final a = pv.map(poly[0], poly[1]);
        path.moveTo(a.dx, a.dy);
        for (var i = 2; i + 1 < poly.length; i += 2) {
          final b = pv.map(poly[i], poly[i + 1]);
          path.lineTo(b.dx, b.dy);
        }
        path.close();
      }

      ring(r.outer);
      for (final h in r.holes) {
        ring(h);
      }
      final b = path.getBounds();
      canvas.save();
      canvas.clipPath(path);
      final paint = _line(_thin * 0.8);
      const step = 2.0;
      final d = b.width + b.height;
      for (var t = -b.height; t < d; t += step) {
        canvas.drawLine(Offset(b.left + t, b.bottom), Offset(b.left + t + b.height, b.top), paint);
      }
      canvas.restore();
    }
  }

  /// След секущей плоскости на виде сверху: разомкнутая линия, стрелки
  /// направления взгляда, буквы «А».
  void _cutTrace(Canvas canvas, PlacedView top, List<double> origin, List<double> viewDir) {
    final p = top.p;
    final (u, vv) = p.project(origin);
    // направление линии в плоскости вида сверху: перпендикуляр к нормали разреза
    final (nu, nv) = p.project(viewDir); // нормаль разреза = на зрителя главного вида
    final nl = math.sqrt(nu * nu + nv * nv);
    if (nl < 1e-9) return;
    final tu = -nv / nl, tv = nu / nl;
    // концы следа — за габаритом вида на 4 мм листа
    final halfLen = (math.max(_w(p), _h(p)) / 2 + 4 / top.scale) * 1.0;
    final cu = (p.bbox[0] + p.bbox[2]) / 2, cv = (p.bbox[1] + p.bbox[3]) / 2;
    final s = (cu - u) * tu + (cv - vv) * tv; // проекция центра на линию
    final a = top.map(u + tu * (s - halfLen), vv + tv * (s - halfLen));
    final b = top.map(u + tu * (s + halfLen), vv + tv * (s + halfLen));
    final dir = Offset(b.dx - a.dx, b.dy - a.dy) / (b - a).distance;
    const stroke = 10.0; // штрихи разомкнутой линии, мм листа
    final thick = _line(_thick * 1.5);
    canvas.drawLine(a, a + dir * stroke, thick);
    canvas.drawLine(b, b - dir * stroke, thick);
    // стрелки: взгляд главного вида — против его направления «на зрителя»
    final look = Offset(-nu / nl, nv / nl); // на листе Y вниз
    for (final end in [a + dir * 2, b - dir * 2]) {
      final tip = end + look * 8;
      canvas.drawLine(end, tip, _line(_thin));
      final side = Offset(-look.dy, look.dx);
      final head = Path()
        ..moveTo(tip.dx, tip.dy)
        ..lineTo((tip - look * 3.5 + side * 1.2).dx, (tip - look * 3.5 + side * 1.2).dy)
        ..lineTo((tip - look * 3.5 - side * 1.2).dx, (tip - look * 3.5 - side * 1.2).dy)
        ..close();
      canvas.drawPath(head, Paint()..color = _ink);
      _label(canvas, o.standard == DrawingStandard.gost ? 'А' : 'A', tip + look * 4 - side * 0 + Offset(dir.dx * (end == a + dir * 2 ? -3 : 3), 0));
    }
  }

  /// Осевые (штрихпунктир, за контур на 3 мм) и центровые метки отверстий.
  void _centers(Canvas canvas, PlacedView pv) {
    final paint = _line(_thin * 0.8);
    const ext = 3.0; // мм листа за контур
    void dashDot(Offset a, Offset b) {
      final len = (b - a).distance;
      if (len < 1e-6) return;
      final d = (b - a) / len;
      // короткая линия (до 12 мм) — сплошная тонкая (ГОСТ 2.303)
      if (len < 12) {
        canvas.drawLine(a, b, paint);
        return;
      }
      var t = 0.0;
      while (t < len) {
        final e = math.min(t + 8, len);
        canvas.drawLine(a + d * t, a + d * e, paint);
        t = e + 1.5;
        if (t < len) canvas.drawLine(a + d * t, a + d * math.min(t + 0.4, len), paint);
        t += 0.4 + 1.5;
      }
    }

    for (final m in pv.p.centerMarks) {
      if (m.length < 3) continue;
      final c = pv.map(m[0], m[1]);
      final r = m[2] * pv.scale + ext;
      dashDot(c - Offset(r, 0), c + Offset(r, 0));
      dashDot(c - Offset(0, r), c + Offset(0, r));
    }
    for (final ln in pv.p.centerLines) {
      if (ln.length < 4) continue;
      final a = pv.map(ln[0], ln[1]), b = pv.map(ln[2], ln[3]);
      final len = (b - a).distance;
      if (len < 1e-6) continue;
      final d = (b - a) / len;
      dashDot(a - d * ext, b + d * ext);
    }
  }

  /// Габаритные размеры по bbox видов: ширина и высота на главном,
  /// глубина на виде сверху (ГОСТ 2.307: стрелки, текст над размерной линией).
  void _overallDims(Canvas canvas) {
    final f = l.front, t = l.top;
    const off = 8.0; // отступ размерной линии от контура, мм листа
    if (f != null) {
      final r = f.rect;
      final b = f.p.bbox;
      _dim(canvas, r.bottomLeft, r.bottomRight, const Offset(0, 1), off, b[2] - b[0]);
      _dim(canvas, r.bottomLeft, r.topLeft, const Offset(-1, 0), off, b[3] - b[1]);
      _bump(f, const Offset(0, 1));
      _bump(f, const Offset(-1, 0));
    }
    if (t != null) {
      final r = t.rect;
      final b = t.p.bbox;
      // справа: слева от вида сверху проходит след разреза
      final traced = o.section && v.sectionOrigin != null;
      _dim(canvas, r.bottomRight, r.topRight, const Offset(1, 0), traced ? off + 9 : off, b[3] - b[1]);
      _bump(t, const Offset(1, 0), traced ? 2 : 1);
      if (f == null) {
        _dim(canvas, r.bottomLeft, r.bottomRight, const Offset(0, 1), off, b[2] - b[0]);
        _bump(t, const Offset(0, 1));
      }
    }
  }

  /// Занятые подписями размеров места (мм листа) — новые не ложатся на них.
  final _taken = <Rect>[];

  /// Сколько размерных линий уже стоит с каждой стороны вида.
  final _stack = <String, int>{};

  static String _sideKey(PlacedView pv, Offset side) =>
      '${identityHashCode(pv)}:${(math.atan2(side.dy, side.dx) / (math.pi / 4)).round() % 8}';

  void _bump(PlacedView pv, Offset side, [int n = 1]) {
    final k = _sideKey(pv, side);
    _stack[k] = (_stack[k] ?? 0) + n;
  }

  bool _free(Rect r) => !_taken.any((t) => t.inflate(0.6).overlaps(r));

  /// Насколько контур вида выступает от точки [a] в сторону [side].
  static double _outside(PlacedView pv, Offset a, Offset side) {
    final r = pv.rect;
    var m = 0.0;
    for (final c in [r.topLeft, r.topRight, r.bottomLeft, r.bottomRight]) {
      m = math.max(m, (c - a).dx * side.dx + (c - a).dy * side.dy);
    }
    return m;
  }

  /// Расстояние от точки [c] внутри вида до его контура по лучу [dir].
  static double _exit(Rect r, Offset c, Offset dir) {
    var t = double.infinity;
    if (dir.dx > 1e-9) t = math.min(t, (r.right - c.dx) / dir.dx);
    if (dir.dx < -1e-9) t = math.min(t, (r.left - c.dx) / dir.dx);
    if (dir.dy > 1e-9) t = math.min(t, (r.bottom - c.dy) / dir.dy);
    if (dir.dy < -1e-9) t = math.min(t, (r.top - c.dy) / dir.dy);
    return t.isFinite ? math.max(0, t) : 0;
  }

  /// Размеры чертежей модели. Каждый — на виде, где он виден в истинную
  /// величину; из подходящих видов выбирается менее загруженный. Размерные
  /// линии выносятся за контур вида рядами, подписи не накладываются.
  void _modelDims(Canvas canvas) {
    double dot(List<double> x, List<double> y) => x[0] * y[0] + x[1] * y[1] + x[2] * y[2];
    final load = <PlacedView, int>{};
    final ortho = [l.front, l.top, l.left].whereType<PlacedView>().toList();
    for (final d in v.dims) {
      PlacedView? pv;
      if (d.a != null && d.b != null && d.type != SkConstraintType.angle) {
        // линейный: любой вид, плоскость которого параллельна отрезку
        final ab = [for (var i = 0; i < 3; i++) d.b![i] - d.a![i]];
        final len = math.sqrt(dot(ab, ab));
        final cands = [
          for (final c in ortho)
            if (len > 1e-9 && (dot(c.p.dir, ab) / len).abs() < 1e-3) c,
        ];
        final home = cands.where((c) => dot(c.p.dir, d.normal).abs() > 0.999).firstOrNull;
        cands.sort((x, y) {
          final lx = (load[x] ?? 0) - (identical(x, home) ? 1 : 0);
          final ly = (load[y] ?? 0) - (identical(y, home) ? 1 : 0);
          return lx.compareTo(ly);
        });
        pv = cands.firstOrNull;
      } else {
        for (final c in ortho) {
          if (dot(c.p.dir, d.normal).abs() > 0.999) {
            pv = c;
            break;
          }
        }
      }
      // нет подходящего вида — на изометрии
      pv ??= l.iso;
      if (pv == null) continue;
      final view = pv;
      load[view] = (load[view] ?? 0) + 1;
      Offset pr(List<double> q) => view.map(dot(q, view.p.u), dot(q, view.p.v));
      final label = pr(d.label);
      switch (d.type) {
        case SkConstraintType.diameter || SkConstraintType.radius:
          final c = pr(d.center!);
          var dir = label - c;
          if (dir.distance < 1e-6) dir = const Offset(1, -1);
          dir = dir / dir.distance;
          final rr = d.r * view.scale;
          final edge = c + dir * rr;
          final txt = '${d.type == SkConstraintType.diameter ? '⌀' : 'R'}${dimText(d.value, o)}';
          final tp = _tp(txt, 3.5);
          // полка — за контуром вида, подпись не на линиях детали
          var t = math.max(rr + 4, _exit(view.rect, c, dir) + 5);
          Rect box(Offset far) => Rect.fromLTWH(
              far.dx + (dir.dx >= 0 ? 1 : -tp.width - 1), far.dy - tp.height - 0.5, tp.width, tp.height);
          var far = c + dir * t;
          for (var k = 0; k < 8 && !_free(box(far)); k++) {
            t += 5;
            far = c + dir * t;
          }
          final thin = _line(_thin * 0.8);
          if (d.type == SkConstraintType.diameter) {
            canvas.drawLine(c - dir * rr, far, thin);
            _arrowHead(canvas, c - dir * rr, -dir);
          } else {
            canvas.drawLine(c, far, thin);
          }
          _arrowHead(canvas, edge, dir);
          // полка под подписью
          final shelf = Offset(dir.dx >= 0 ? tp.width + 2 : -tp.width - 2, 0);
          canvas.drawLine(far, far + shelf, thin);
          final r = box(far);
          tp.paint(canvas, r.topLeft);
          _taken.add(r);
        case SkConstraintType.angle:
          final deg = d.value * 180 / math.pi;
          final r = (deg * 100).round() / 100;
          final t = r == r.roundToDouble() ? r.round().toString() : r.toString().replaceAll('.', o.standard.decimal);
          final tp = _tp('$t°', 3.5);
          var at = label - Offset(tp.width / 2, tp.height / 2);
          for (var k = 0; k < 8 && !_free(at & tp.size); k++) {
            at += const Offset(0, -4);
          }
          tp.paint(canvas, at);
          _taken.add(at & tp.size);
        default:
          final a = pr(d.a!), b = pr(d.b!);
          final ab = b - a;
          if (ab.distance < 1) continue;
          final n = Offset(-ab.dy, ab.dx) / ab.distance;
          // сторона — по месту подписи в чертеже модели (если вид тот же),
          // иначе — наружу от центра вида
          var sgn = (label - a).dx * n.dx + (label - a).dy * n.dy;
          if (dot(view.p.dir, d.normal).abs() < 0.999) {
            final m = (a + b) / 2 - view.rect.center;
            sgn = m.dx * n.dx + m.dy * n.dy;
          }
          final side = sgn >= 0 ? n : -n;
          final key = _sideKey(view, side);
          final row = _stack[key] ?? 0;
          var off = math.max(5.0, _outside(view, a, side) + 7 + 7.0 * row);
          for (var k = 0; k < 6 && !_free(_dimTextRect(a, b, side, off, d.value)); k++) {
            off += 7;
          }
          _dim(canvas, a, b, side, off, d.value);
          _stack[key] = row + 1;
      }
    }
  }

  /// Где встанет подпись размера [_dim] (для проверки наложений).
  Rect _dimTextRect(Offset a, Offset b, Offset side, double off, double value) {
    final tp = _tp(dimText(value, o), 3.5);
    final a2 = a + side * off, b2 = b + side * off;
    final mid = (a2 + b2) / 2;
    final d = b2 - a2;
    final vertical = d.dy.abs() > d.dx.abs();
    if (o.standard == DrawingStandard.asme) {
      return Rect.fromCenter(center: mid, width: tp.width + 2, height: tp.height + 1);
    }
    final up = vertical ? Offset(-(tp.height / 2 + 0.6), 0) : Offset(0, -(tp.height / 2 + 0.6));
    return vertical
        ? Rect.fromCenter(center: mid + up, width: tp.height, height: tp.width)
        : Rect.fromCenter(center: mid + up, width: tp.width, height: tp.height);
  }

  void _arrowHead(Canvas canvas, Offset tip, Offset dirOut) {
    // острие в [tip], тело — против [dirOut]
    final d = -dirOut;
    final n = Offset(-d.dy, d.dx);
    final head = Path()
      ..moveTo(tip.dx, tip.dy)
      ..lineTo((tip + d * 2.5 + n * 0.45).dx, (tip + d * 2.5 + n * 0.45).dy)
      ..lineTo((tip + d * 2.5 - n * 0.45).dx, (tip + d * 2.5 - n * 0.45).dy)
      ..close();
    canvas.drawPath(head, Paint()..color = _ink);
  }

  void _dim(Canvas canvas, Offset a, Offset b, Offset side, double off, double value) {
    if ((b - a).distance < 1) return;
    final thin = _line(_thin * 0.8);
    final a2 = a + side * off, b2 = b + side * off;
    // выносные линии: от контура с зазором 1 мм, за размерную на 2 мм
    canvas.drawLine(a + side * 1, a2 + side * 2, thin);
    canvas.drawLine(b + side * 1, b2 + side * 2, thin);
    canvas.drawLine(a2, b2, thin);
    final d = (b2 - a2) / (b2 - a2).distance;
    final n = Offset(-d.dy, d.dx);
    for (final (tip, dir) in [(a2, d), (b2, -d)]) {
      final head = Path()
        ..moveTo(tip.dx, tip.dy)
        ..lineTo((tip + dir * 2.5 + n * 0.45).dx, (tip + dir * 2.5 + n * 0.45).dy)
        ..lineTo((tip + dir * 2.5 - n * 0.45).dx, (tip + dir * 2.5 - n * 0.45).dy)
        ..close();
      canvas.drawPath(head, Paint()..color = _ink);
    }
    _taken.add(_dimTextRect(a, b, side, off, value));
    final txt = dimText(value, o);
    final tp = _tp(txt, 3.5);
    final mid = (a2 + b2) / 2;
    if (o.standard == DrawingStandard.asme) {
      // ASME Y14.5: текст горизонтально (читается снизу листа), в разрыве
      // размерной линии
      final gapR = Rect.fromCenter(center: mid, width: tp.width + 2, height: tp.height + 1);
      canvas.drawRect(gapR, Paint()..color = _bg..blendMode = BlendMode.src);
      tp.paint(canvas, mid - Offset(tp.width / 2, tp.height / 2));
      return;
    }
    canvas.save();
    canvas.translate(mid.dx, mid.dy);
    // текст над размерной линией; вертикальный — читается слева
    final angle = math.atan2(d.dy, d.dx);
    final up = angle.abs() > math.pi / 2 ? angle + math.pi : angle;
    canvas.rotate(up);
    tp.paint(canvas, Offset(-tp.width / 2, -tp.height - 0.6));
    canvas.restore();
  }

  /// Значение размера по стандарту: ГОСТ/ISO — мм с запятой; ASME — дюймы
  /// без ведущего нуля с тремя знаками (.500) или мм с точкой.
  static String dimText(double mm, DrawingOptions o) {
    if (o.inches) {
      final t = (mm / 25.4).toStringAsFixed(3);
      return t.startsWith('0.') ? t.substring(1) : t;
    }
    final r = (mm * 100).round() / 100;
    final t = r == r.roundToDouble() ? r.round().toString() : r.toString();
    return t.replaceAll('.', o.standard.decimal);
  }

  void _label(Canvas canvas, String s, Offset center) {
    final tp = _tp(s, 5, w: FontWeight.w600);
    tp.paint(canvas, center - Offset(tp.width / 2, tp.height / 2));
  }

  void _text(Canvas canvas, String s, Offset at, double size, {FontWeight w = FontWeight.w500, double? maxW}) =>
      _tp(s, size, w: w, maxW: maxW).paint(canvas, at);

  TextPainter _tp(String s, double size, {FontWeight w = FontWeight.w500, double? maxW}) => TextPainter(
        text: TextSpan(
          text: s,
          style: TextStyle(fontFamily: kMonoFont, fontFamilyFallback: kMonoFallback, fontSize: size, color: _ink, fontWeight: w),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '…',
      )..layout(maxWidth: maxW ?? double.infinity);

  void _stamp(Canvas canvas) => switch (o.standard) {
        DrawingStandard.gost => _stampGost(canvas),
        DrawingStandard.iso => _stampIso(canvas),
        DrawingStandard.asme => _stampAsme(canvas),
      };

  /// Знак метода проекций (ISO 5456-2): усечённый конус — трапеция и две
  /// окружности. Первый угол: окружности справа, третий — слева.
  void _projectionSymbol(Canvas canvas, Rect box, bool third) {
    final thin = _line(_thin);
    final h = math.min(box.height * 0.7, box.width * 0.3);
    final cy = box.center.dy;
    final trapW = h * 1.2;
    final circX = third ? box.center.dx - trapW * 0.55 : box.center.dx + trapW * 0.55;
    final trapX0 = third ? box.center.dx - trapW * 0.05 : box.center.dx - trapW * 1.05;
    // малый конец трапеции — слева
    final trap = Path()
      ..moveTo(trapX0, cy - h * 0.25)
      ..lineTo(trapX0 + trapW, cy - h / 2)
      ..lineTo(trapX0 + trapW, cy + h / 2)
      ..lineTo(trapX0, cy + h * 0.25)
      ..close();
    canvas.drawPath(trap, thin);
    canvas.drawCircle(Offset(circX, cy), h / 2, thin);
    canvas.drawCircle(Offset(circX, cy), h * 0.25, thin);
    // осевая
    canvas.drawLine(Offset(math.min(trapX0, circX - h / 2) - 1, cy), Offset(math.max(trapX0 + trapW, circX + h / 2) + 1, cy),
        _line(_thin * 0.6));
  }

  String get _date =>
      '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

  /// Основная надпись ISO 7200 (упрощённая, 180×36): ответственные,
  /// тип документа, владелец, название, номер, масштаб, метод проекций.
  void _stampIso(Canvas canvas) {
    final r = l.stamp;
    final thick = _line(_thick), thin = _line(_thin);
    canvas.drawRect(r, Paint()..color = _bg..blendMode = BlendMode.src);
    canvas.drawRect(r, thick);
    // колонки: 0–50 ответственные, 50–130 название, 130–180 номер/лист
    final x1 = r.left + 50, x2 = r.left + 130;
    canvas.drawLine(Offset(x1, r.top), Offset(x1, r.bottom), thick);
    canvas.drawLine(Offset(x2, r.top), Offset(x2, r.bottom), thick);
    for (var i = 1; i < 4; i++) {
      canvas.drawLine(Offset(r.left, r.top + i * 9), Offset(x1, r.top + i * 9), thin);
    }
    canvas.drawLine(Offset(x1, r.top + 9), Offset(x2, r.top + 9), thin);
    canvas.drawLine(Offset(x1, r.top + 27), Offset(x2, r.top + 27), thin);
    canvas.drawLine(Offset(x1 + 40, r.top + 27), Offset(x1 + 40, r.bottom), thin);
    for (var i = 1; i < 4; i++) {
      canvas.drawLine(Offset(x2, r.top + i * 9), Offset(r.right, r.top + i * 9), thin);
    }
    canvas.drawLine(Offset(x2 + 25, r.top + 18), Offset(x2 + 25, r.bottom), thin);

    void field(String label, String value, double x, double y, {double size = 3}) {
      _text(canvas, label, Offset(x + 1, y + 0.6), 1.8);
      _text(canvas, value, Offset(x + 1, y + 3.6), size, w: FontWeight.w600, maxW: 47);
    }

    field('Created by', '', r.left, r.top);
    field('Approved by', '', r.left, r.top + 9);
    field('Document type', 'Part drawing', r.left, r.top + 18);
    field('Date of issue', _date, r.left, r.top + 27);
    field('Legal owner', 'BlueSketch', x1, r.top);
    _text(canvas, 'Title', Offset(x1 + 1, r.top + 9.6), 1.8);
    _text(canvas, title, Offset(x1 + 2, r.top + 14), 5, w: FontWeight.w700, maxW: 76);
    field('Scale', o.scaleText(l.scale), x1, r.top + 27);
    _projectionSymbol(canvas, Rect.fromLTRB(x1 + 40, r.top + 27, x2, r.bottom), false);
    field('Identification number', '', x2, r.top);
    field('Size', l.format.label, x2, r.top + 9);
    field('Rev.', '—', x2, r.top + 18);
    field('Sheet', '1/1', x2 + 25, r.top + 18);
    field('Lang.', 'en', x2, r.top + 27);
    field('Units', 'mm', x2 + 25, r.top + 27);
  }

  /// Основная надпись ASME Y14.1 (упрощённая, 178×44): блок допусков,
  /// подписи, название, SIZE / DWG NO. / REV, SCALE / SHEET.
  void _stampAsme(Canvas canvas) {
    final r = l.stamp;
    final thick = _line(_thick), thin = _line(_thin);
    canvas.drawRect(r, Paint()..color = _bg..blendMode = BlendMode.src);
    canvas.drawRect(r, thick);
    final x1 = r.left + 62, x2 = r.left + 100;
    canvas.drawLine(Offset(x1, r.top), Offset(x1, r.bottom), thick);
    canvas.drawLine(Offset(x2, r.top), Offset(x2, r.bottom), thick);
    final inch = o.inches;
    final lines = [
      'UNLESS OTHERWISE SPECIFIED:',
      'DIMENSIONS ARE IN ${inch ? 'INCHES' : 'MILLIMETERS'}',
      'TOLERANCES:',
      inch ? '  .XX ±.01   .XXX ±.005' : '  X.X ±0.2   X.XX ±0.1',
      '  ANGLES ±0.5°',
      'INTERPRET PER ASME Y14.5-2018',
    ];
    for (final (i, t) in lines.indexed) {
      _text(canvas, t, Offset(r.left + 1.2, r.top + 1.2 + i * 3.6), 2.1, maxW: 60);
    }
    canvas.drawLine(Offset(r.left, r.top + 24), Offset(x1, r.top + 24), thin);
    _text(canvas, 'THIRD ANGLE PROJECTION', Offset(r.left + 1.2, r.top + 25), 1.8);
    _projectionSymbol(canvas, Rect.fromLTRB(r.left + 10, r.top + 28, x1 - 10, r.bottom - 1), true);
    // подписи: имя и дата
    for (var i = 1; i < 4; i++) {
      canvas.drawLine(Offset(x1, r.top + i * 11), Offset(x2, r.top + i * 11), thin);
    }
    canvas.drawLine(Offset(x1 + 24, r.top), Offset(x1 + 24, r.bottom), thin);
    for (final (i, t) in const ['DRAWN', 'CHECKED', 'ENG APPR', 'MFG APPR'].indexed) {
      _text(canvas, t, Offset(x1 + 1, r.top + i * 11 + 0.8), 1.8);
    }
    _text(canvas, 'DATE', Offset(x1 + 25, r.top + 0.8), 1.8);
    _text(canvas, _date, Offset(x1 + 25, r.top + 4.5), 1.9, w: FontWeight.w600, maxW: 13);
    // справа: компания, название, SIZE/DWG NO./REV, SCALE/WEIGHT/SHEET
    canvas.drawLine(Offset(x2, r.top + 9), Offset(r.right, r.top + 9), thin);
    canvas.drawLine(Offset(x2, r.top + 27), Offset(r.right, r.top + 27), thick);
    canvas.drawLine(Offset(x2, r.top + 38), Offset(r.right, r.top + 38), thin);
    _text(canvas, 'BLUESKETCH', Offset(x2 + 2, r.top + 2.5), 3.5, w: FontWeight.w700);
    _text(canvas, 'TITLE', Offset(x2 + 1, r.top + 9.6), 1.8);
    _text(canvas, title.toUpperCase(), Offset(x2 + 2, r.top + 14), 5, w: FontWeight.w700, maxW: 74);
    for (final dx in const [10.0, 26.0, 66.0]) {
      canvas.drawLine(Offset(x2 + dx, r.top + 27), Offset(x2 + dx, r.top + 38), thin);
    }
    _text(canvas, 'SIZE', Offset(x2 + 1, r.top + 27.6), 1.8);
    _text(canvas, l.format.letter, Offset(x2 + 3, r.top + 31), 4.5, w: FontWeight.w700);
    _text(canvas, 'CAGE CODE', Offset(x2 + 11, r.top + 27.6), 1.8);
    _text(canvas, 'DWG NO.', Offset(x2 + 27, r.top + 27.6), 1.8);
    _text(canvas, 'REV', Offset(x2 + 67, r.top + 27.6), 1.8);
    _text(canvas, '—', Offset(x2 + 70, r.top + 31), 3.5);
    for (final dx in const [30.0, 54.0]) {
      canvas.drawLine(Offset(x2 + dx, r.top + 38), Offset(x2 + dx, r.bottom), thin);
    }
    _text(canvas, 'SCALE ${o.scaleText(l.scale)}', Offset(x2 + 1, r.top + 39.5), 2.5, w: FontWeight.w600);
    _text(canvas, 'WEIGHT', Offset(x2 + 31, r.top + 39.5), 2.5);
    _text(canvas, 'SHEET 1 OF 1', Offset(x2 + 55, r.top + 39.5), 2.5, w: FontWeight.w600);
  }

  /// Упрощённая основная надпись (форма 1, 185×55).
  void _stampGost(Canvas canvas) {
    final r = l.stamp;
    final thick = _line(_thick), thin = _line(_thin);
    canvas.drawRect(r, Paint()..color = _bg..blendMode = BlendMode.src);
    canvas.drawRect(r, thick);
    // левая часть: графы подписей (7 + 10 + 23 + 15 + 10 = 65 мм)
    var x = r.left;
    for (final w in const [7.0, 10.0, 23.0, 15.0, 10.0]) {
      x += w;
      canvas.drawLine(Offset(x, r.top), Offset(x, r.bottom), w == 7 ? thin : thick);
    }
    for (var i = 1; i < 11; i++) {
      final y = r.top + i * 5;
      canvas.drawLine(Offset(r.left, y), Offset(r.left + 65, y), i == 6 ? thick : thin);
    }
    // правая часть: название, лит./масса/масштаб, лист
    final c = r.left + 65;
    canvas.drawLine(Offset(c, r.top + 15), Offset(r.right, r.top + 15), thick);
    canvas.drawLine(Offset(c, r.top + 40), Offset(r.right, r.top + 40), thick);
    canvas.drawLine(Offset(c + 70, r.top + 15), Offset(c + 70, r.bottom), thick);
    canvas.drawLine(Offset(c + 70, r.top + 20), Offset(r.right, r.top + 20), thick);
    canvas.drawLine(Offset(c + 70, r.top + 35), Offset(r.right, r.top + 35), thick);
    for (final dx in const [15.0, 32.0]) {
      canvas.drawLine(Offset(c + 70 + dx, r.top + 15), Offset(c + 70 + dx, r.top + 35), thick);
    }

    for (final (i, s) in const ['Изм.', 'Лист', '№ докум.', 'Подп.', 'Дата'].indexed) {
      const xs = [0.0, 7.0, 17.0, 40.0, 55.0];
      _text(canvas, s, Offset(r.left + xs[i] + 0.5, r.top + 25.8), 2.2);
    }
    for (final (i, s) in const ['Разраб.', 'Пров.', 'Т.контр.', 'Н.контр.', 'Утв.'].indexed) {
      _text(canvas, s, Offset(r.left + 0.5, r.top + 30.8 + i * 5), 2.2);
    }
    final d = '${date.day.toString().padLeft(2, '0')}.${date.month.toString().padLeft(2, '0')}.${date.year % 100}';
    _text(canvas, d, Offset(r.left + 55.5, r.top + 30.8), 2.2);

    _text(canvas, title, Offset(c + 3, r.top + 20), 5, w: FontWeight.w700, maxW: 64);
    _text(canvas, 'Лит.', Offset(c + 72, r.top + 16), 2.5);
    _text(canvas, 'Масса', Offset(c + 87, r.top + 16), 2.5);
    _text(canvas, 'Масштаб', Offset(c + 103, r.top + 16), 2.5);
    _text(canvas, o.scaleText(l.scale), Offset(c + 104, r.top + 25), 4, w: FontWeight.w600);
    _text(canvas, 'Лист 1', Offset(c + 72, r.top + 36), 2.5);
    _text(canvas, 'Листов 1', Offset(c + 95, r.top + 36), 2.5);
    _text(canvas, 'BlueSketch · ${l.format.label}', Offset(c + 72, r.top + 45), 3);
  }

  static Path _dash(Path src, double dash, double gap) {
    final out = Path();
    for (final m in src.computeMetrics()) {
      var d = 0.0;
      while (d < m.length) {
        out.addPath(m.extractPath(d, math.min(d + dash, m.length)), Offset.zero);
        d += dash + gap;
      }
    }
    return out;
  }
}

/// Лист в картинку заданной ширины в пикселях (для превью и JPEG).
ui.Picture recordSheet(SheetLayout l, SheetViews v, DrawingOptions o,
    {required String title, required double pxPerMm, DateTime? date}) {
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec, Offset.zero & (l.size * pxPerMm));
  canvas.scale(pxPerMm);
  SheetPainter(l, v, o, title: title, date: date ?? DateTime.now()).paint(canvas);
  return rec.endRecording();
}
