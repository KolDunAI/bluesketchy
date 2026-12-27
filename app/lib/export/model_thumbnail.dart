import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'dart:ui' show Color, Offset, Paint, PaintingStyle, Path, Size, StrokeCap, StrokeJoin;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

import '../core/core_api.dart';
import '../model/model_view.dart';

/// Превью проекта с моделью: изометрия (как стартовый вид 3D), видимые
/// рёбра и силуэты белыми линиями на синем — как чертёж. В PNG
/// (текстовый блок `bluesketch-camera`) записана камера, при которой 3D
/// совпадает с картинкой: анимация открытия начинает с неё.
const kThumbSize = Size(480, 320);

/// Цвет фона превью (сплошной: при открытии картинка вписывается в экран,
/// поля заливаются тем же цветом).
const kThumbBackground = Color(0xFF1E4F8C);

/// Камера, совпадающая с превью: углы изометрии, [target] в центре
/// картинки, [scale] — пикселей превью на мм.
class ThumbMeta {
  const ThumbMeta({required this.yaw, required this.pitch, required this.scale, required this.target, this.sig});
  final double yaw, pitch, scale;
  final List<double> target;

  /// Подпись геометрии, с которой снято превью ([modelSignature]): пока она
  /// та же, превью не перестраивается.
  final String? sig;

  ThumbMeta withSig(String? s) => ThumbMeta(yaw: yaw, pitch: pitch, scale: scale, target: target, sig: s);

  /// Камера для окна [screen], где превью вписано целиком (contain) по
  /// центру.
  Camera cameraFor(Size screen) {
    final k = math.min(screen.width / kThumbSize.width, screen.height / kThumbSize.height);
    return Camera(yaw: yaw, pitch: pitch, scale: scale * k, target: target);
  }

  Map<String, Object?> toJson() => {'yaw': yaw, 'pitch': pitch, 'scale': scale, 'target': target, 'sig': ?sig};

  static ThumbMeta? fromJson(Object? j) {
    if (j is! Map) return null;
    try {
      return ThumbMeta(
        yaw: (j['yaw'] as num).toDouble(),
        pitch: (j['pitch'] as num).toDouble(),
        scale: (j['scale'] as num).toDouble(),
        target: [for (final v in (j['target'] as List)) (v as num).toDouble()],
        sig: j['sig'] as String?,
      );
    } on Object {
      return null;
    }
  }

  /// Камера из текстового блока PNG (без декодирования картинки).
  static ThumbMeta? fromPng(Uint8List png) {
    try {
      final d = img.PngDecoder();
      if (d.startDecode(png) == null) return null;
      final raw = d.info.textData['bluesketch-camera'];
      return raw == null ? null : fromJson(jsonDecode(raw));
    } on Object {
      return null;
    }
  }
}

/// Векторы камеры: вправо, вверх и к зрителю (мир, Z вверх) — как в
/// [Camera.project].
({List<double> right, List<double> up, List<double> toViewer}) cameraBasis(Camera c) {
  final cy = math.cos(c.yaw), sy = math.sin(c.yaw), cp = math.cos(c.pitch), sp = math.sin(c.pitch);
  return (
    right: [cy, -sy, 0],
    up: [sy * sp, cy * sp, cp],
    toViewer: [-sy * cp, -cy * cp, sp],
  );
}

/// Изометрия модели линиями (белые на синем) размером [size] и камера
/// к ней; null — тел нет или вид не построился.
Future<(ui.Picture, ThumbMeta)?> modelIsoPicture(CoreDocument doc, Size size, {double stroke = 1.3}) async {
  const cam = Camera.iso;
  final b = cameraBasis(cam);
  ViewProjection pr;
  try {
    pr = await doc.projectView(ViewRequest(dir: b.toViewer, up: b.up, hidden: false, deflection: 0.1));
  } on CoreException {
    return null;
  }
  if (pr.visible.isEmpty || pr.bbox.length < 4) return null;
  final w = size.width, h = size.height;
  final bw = math.max(pr.bbox[2] - pr.bbox[0], 1e-3), bh = math.max(pr.bbox[3] - pr.bbox[1], 1e-3);
  final s = math.min(w * 0.82 / bw, h * 0.82 / bh);
  final uc = (pr.bbox[0] + pr.bbox[2]) / 2, vc = (pr.bbox[1] + pr.bbox[3]) / 2;

  final rec = ui.PictureRecorder();
  final canvas = ui.Canvas(rec, Offset.zero & size);
  canvas.drawRect(Offset.zero & size, Paint()..color = kThumbBackground);
  final line = Paint()
    ..color = const Color(0xFFFFFFFF)
    ..style = PaintingStyle.stroke
    ..strokeWidth = stroke
    ..strokeJoin = StrokeJoin.round
    ..strokeCap = StrokeCap.round
    ..isAntiAlias = true;
  final path = Path();
  for (final pl in pr.visible) {
    for (var i = 0; i + 1 < pl.length; i += 2) {
      final x = w / 2 + (pl[i] - uc) * s, y = h / 2 - (pl[i + 1] - vc) * s;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
  }
  canvas.drawPath(path, line);
  // центр картинки — точка мира в плоскости вида
  final u = pr.u, v = pr.v;
  final meta = ThumbMeta(
    yaw: cam.yaw,
    pitch: cam.pitch,
    scale: s,
    target: [for (var i = 0; i < 3; i++) uc * u[i] + vc * v[i]],
  );
  return (rec.endRecording(), meta);
}

/// Подпись видимой геометрии сцены: тела, их сетки и координаты. Одна и
/// та же модель (в том числе из кэша файла) даёт ту же подпись.
String? modelSignature(Scene? s) {
  if (s == null || s.bodies.isEmpty) return null;
  final b = StringBuffer();
  for (final m in s.bodies) {
    if (m.flags & (BodyFlags.preview | BodyFlags.previewCut) != 0) continue;
    var sum = 0.0;
    final p = m.positions;
    for (var i = 0; i < p.length; i++) {
      sum += p[i] * (1 + i % 7);
    }
    b.write('${m.bodyId}:${m.nFaces}:${m.nEdges}:${p.length}:${sum.toStringAsFixed(2)};');
  }
  return b.toString();
}

/// PNG-превью модели и камера к нему; null — тел нет или вид не построился.
/// [sig] записывается в PNG вместе с камерой.
Future<(Uint8List, ThumbMeta)?> renderModelThumbnail(CoreDocument doc, {String? sig}) async {
  final r = await modelIsoPicture(doc, kThumbSize);
  if (r == null) return null;
  final (pic, meta0) = r;
  final meta = meta0.withSig(sig);
  final w = kThumbSize.width, h = kThumbSize.height;
  final image = await pic.toImage(w.toInt(), h.toInt());
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  pic.dispose();
  if (data == null) return null;

  final rgba = data.buffer.asUint8List();
  final text = jsonEncode(meta.toJson());
  final png = await compute((Uint8List px) {
    final im = img.Image.fromBytes(width: w.toInt(), height: h.toInt(), bytes: px.buffer, numChannels: 4)
      ..textData = {'bluesketch-camera': text};
    return img.encodePng(im, level: 6);
  }, rgba);
  return (png, meta);
}
