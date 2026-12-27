import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../canvas/blueprint_painter.dart';
import '../core/core_api.dart';
import '../theme/palette.dart';
import 'save_file.dart';

enum ExportArea { whole, visible }

enum ExportSize {
  px1920('1920 px'),
  px3840('3840 px'),
  a4('A4, 300 dpi'),
  a3('A3, 300 dpi'),

  /// Натуральная величина на этом экране (по калибровке): картинка,
  /// открытая в масштабе 100 %, совпадает с деталью по линейке.
  real('Натуральная величина');

  const ExportSize(this.label);
  final String label;
  bool get isSheet => this == a4 || this == a3;
}

/// Настройки синьки в JPEG (план UI, «Синька текущего чертежа»).
class BlueprintExportOptions {
  BlueprintExportOptions({
    this.area = ExportArea.whole,
    this.size = ExportSize.px3840,
    this.scale, // null — авто
    this.grid = true,
    this.dimensions = true,
    this.construction = true,
    this.glyphs = false,
    this.stamp = true,
    this.quality = 92,
    this.printMode = false,
    this.realPxPerMm,
  });
  ExportArea area;
  ExportSize size;
  double? scale; // мм листа на мм модели
  bool grid;
  bool dimensions;
  bool construction;
  bool glyphs;
  bool stamp;
  int quality;
  bool printMode;

  /// Физических пикселей экрана на мм — для [ExportSize.real].
  double? realPxPerMm;

  /// Точек на дюйм для заголовка JPEG (печать в нужном размере).
  double get dpi => size.isSheet
      ? 300
      : size == ExportSize.real && realPxPerMm != null
          ? realPxPerMm! * 25.4
          : 96;

  static const scales = [10.0, 5.0, 2.0, 1.0, 0.5, 0.2, 0.1, 0.05, 0.02, 0.01];
  static String scaleLabel(double s) =>
      s >= 1 ? '${s.round()}:1' : '1:${(1 / s).round()}';
}

/// Готовая раскладка: размер картинки, вид, стиль.
class BlueprintLayout {
  BlueprintLayout(this.size, this.view, this.style, this.scale, this.frame);
  final Size size;
  final ViewTransform view;
  final BlueprintStyle style;
  final double? scale; // для листа
  final Rect? frame; // рамка листа, px
}

BlueprintLayout layoutBlueprint(
  SkSnapshot sk,
  BlueprintExportOptions o, {
  Rect? visibleSketchRect,
}) {
  final bounds = o.area == ExportArea.visible && visibleSketchRect != null
      ? visibleSketchRect
      : (sketchBounds(sk) ?? const Rect.fromLTRB(-50, -50, 50, 50));
  // ориентация по габариту
  final landscape = bounds.width >= bounds.height;
  Size px;
  double pxPerSheetMm;
  if (o.size.isSheet) {
    final (lw, sw) = o.size == ExportSize.a4 ? (297.0, 210.0) : (420.0, 297.0);
    const dpmm = 300 / 25.4;
    final w = (landscape ? lw : sw), h = (landscape ? sw : lw);
    px = Size((w * dpmm).roundToDouble(), (h * dpmm).roundToDouble());
    pxPerSheetMm = dpmm;
  } else if (o.size == ExportSize.real) {
    // 1 мм детали = realPxPerMm пикселей; поля 10 мм; не больше 12000 px
    var k = o.realPxPerMm ?? 96 / 25.4;
    const marginMm = 10.0;
    final stampMm = o.stamp ? 22.0 : 0.0;
    final wMm = bounds.width + 3 * marginMm, hMm = bounds.height + 3 * marginMm + stampMm;
    final big = math.max(wMm, hMm) * k;
    if (big > 12000) k *= 12000 / big;
    px = Size((wMm * k).roundToDouble(), (hMm * k).roundToDouble());
    pxPerSheetMm = k;
  } else {
    final long = o.size == ExportSize.px1920 ? 1920.0 : 3840.0;
    final ratio = math.max(bounds.width, 1) / math.max(bounds.height, 1);
    final r = ratio.clamp(0.5, 2.0);
    px = landscape ? Size(long, (long / r).roundToDouble()) : Size((long * r).roundToDouble(), long);
    pxPerSheetMm = long / 297; // как у листа A4 по длинной стороне
  }
  final style = BlueprintStyle.file(pxPerSheetMm: pxPerSheetMm, printMode: o.printMode);

  // рабочая область: поля и место под штамп
  final margin = 10 * pxPerSheetMm;
  final stampH = o.stamp ? 22 * pxPerSheetMm : 0.0;
  final work = Rect.fromLTRB(margin * 1.5, margin * 1.5, px.width - margin * 1.5, px.height - margin * 1.5 - stampH);

  double? sheetScale;
  ViewTransform view;
  if (o.size.isSheet) {
    sheetScale = o.scale;
    if (sheetScale == null) {
      // авто: самый крупный масштаб из ряда, при котором чертёж влезает
      sheetScale = BlueprintExportOptions.scales.last;
      for (final s in BlueprintExportOptions.scales) {
        if (bounds.width * s * pxPerSheetMm <= work.width && bounds.height * s * pxPerSheetMm <= work.height) {
          sheetScale = s;
          break;
        }
      }
    }
    final k = sheetScale! * pxPerSheetMm;
    final c = bounds.center;
    view = ViewTransform(scale: k, origin: Offset(work.center.dx - c.dx * k, work.center.dy + c.dy * k));
  } else if (o.size == ExportSize.real) {
    final k = pxPerSheetMm;
    final c = bounds.center;
    view = ViewTransform(scale: k, origin: Offset(work.center.dx - c.dx * k, work.center.dy + c.dy * k));
  } else {
    view = ViewTransform.fit(bounds, work, margin: 0.04);
  }
  final frame = o.size.isSheet ? Rect.fromLTRB(margin, margin, px.width - margin, px.height - margin) : null;
  return BlueprintLayout(px, view, style, sheetScale, frame);
}

/// Нарисовать синьку тем же рисовальщиком, что и холст.
void paintBlueprintSheet(
  Canvas canvas,
  BlueprintLayout l,
  SkSnapshot sk,
  List<SkDimensionText> dims,
  BlueprintExportOptions o, {
  required String title,
  required DateTime date,
}) {
  BlueprintRenderer(
    snapshot: sk,
    dimensions: dims,
    view: l.view,
    style: l.style,
    layers: BlueprintLayers(
      grid: o.grid,
      dimensions: o.dimensions,
      construction: o.construction,
      glyphs: o.glyphs ? GlyphMode.all : GlyphMode.none,
      points: false,
    ),
  ).paint(canvas, l.size);

  final ink = l.style.ink;
  final mm = l.style.mainWidth / 0.5; // px на мм листа
  final line = Paint()
    ..color = ink
    ..style = PaintingStyle.stroke
    ..strokeWidth = l.style.mainWidth;
  if (l.frame != null) canvas.drawRect(l.frame!, line);
  if (!o.stamp) return;

  // упрощённый штамп: название, дата, масштаб, единицы
  final right = (l.frame?.right ?? l.size.width - 10 * mm);
  final bottom = (l.frame?.bottom ?? l.size.height - 10 * mm);
  final r = Rect.fromLTRB(right - 120 * mm, bottom - 20 * mm, right, bottom);
  canvas.drawRect(r, Paint()..color = l.style.background);
  canvas.drawRect(r, line);
  canvas.drawLine(Offset(r.left, r.top + 10 * mm), Offset(r.right, r.top + 10 * mm), line..strokeWidth = l.style.thinWidth);
  canvas.drawLine(Offset(r.left + 70 * mm, r.top + 10 * mm), Offset(r.left + 70 * mm, r.bottom), line);
  canvas.drawLine(Offset(r.left + 95 * mm, r.top + 10 * mm), Offset(r.left + 95 * mm, r.bottom), line);
  void text(String s, Offset at, double size, {FontWeight w = FontWeight.w500, double? maxW}) {
    final tp = TextPainter(
      text: TextSpan(
        text: s,
        style: TextStyle(fontFamily: kMonoFont, fontFamilyFallback: kMonoFallback, fontSize: size * mm, color: ink, fontWeight: w),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: maxW ?? double.infinity);
    tp.paint(canvas, at);
  }

  final d = '${date.day.toString().padLeft(2, '0')}.${date.month.toString().padLeft(2, '0')}.${date.year}';
  text(title, Offset(r.left + 3 * mm, r.top + 2.5 * mm), 5, w: FontWeight.w700, maxW: r.width - 6 * mm);
  text(d, Offset(r.left + 3 * mm, r.top + 13 * mm), 3.5);
  text(l.scale == null ? 'М —' : 'М ${BlueprintExportOptions.scaleLabel(l.scale!)}', Offset(r.left + 73 * mm, r.top + 13 * mm), 3.5);
  text('мм', Offset(r.left + 98 * mm, r.top + 13 * mm), 3.5);
}

/// Рендер в картинку и кодирование JPEG в фоне (изолят), UI не замирает.
Future<Uint8List> renderBlueprintJpeg(
  SkSnapshot sk,
  List<SkDimensionText> dims,
  BlueprintExportOptions o, {
  required String title,
  Rect? visibleSketchRect,
}) async {
  final l = layoutBlueprint(sk, o, visibleSketchRect: visibleSketchRect);
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec, Offset.zero & l.size);
  paintBlueprintSheet(canvas, l, sk, dims, o, title: title, date: DateTime.now());
  final pic = rec.endRecording();
  try {
    return await pictureToJpeg(pic, l.size.width.toInt(), l.size.height.toInt(), quality: o.quality, dpi: o.dpi);
  } finally {
    pic.dispose();
  }
}

/// Синька чертежа размером [size] (превью карточки, JPG из меню карточки).
ui.Picture sketchPicture(SkSnapshot sk, List<SkDimensionText> dims, Size size) {
  final b = sketchBounds(sk) ?? const Rect.fromLTRB(-50, -50, 50, 50);
  final view = ViewTransform.fit(b, Offset.zero & size, margin: 0.1);
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec, Offset.zero & size);
  BlueprintRenderer(
    snapshot: sk,
    dimensions: dims,
    view: view,
    style: BlueprintStyle.file(pxPerSheetMm: size.width / 297 * 2.2),
    layers: const BlueprintLayers(glyphs: GlyphMode.none, points: false),
  ).paint(canvas, size);
  return rec.endRecording();
}

/// PNG-превью для карточки проекта (bs_doc_set_thumbnail_png).
Future<Uint8List?> renderThumbnailPng(SkSnapshot sk, List<SkDimensionText> dims) async {
  const size = Size(480, 320);
  final pic = sketchPicture(sk, dims, size);
  final image = await pic.toImage(size.width.toInt(), size.height.toInt());
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  pic.dispose();
  return data?.buffer.asUint8List();
}
