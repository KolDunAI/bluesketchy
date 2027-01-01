/// Картинки модели и чертежа для агента: без окна и GPU, с подписями
/// граней, рёбер и кривых, чтобы агент мог сослаться на то, что видит.
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../core/core_api.dart';

const kAgentViews = <String, (List<double>, List<double>)>{
  'iso': ([1, -1, 1], [0, 0, 1]),
  'iso_back': ([-1, 1, 1], [0, 0, 1]),
  'iso_left': ([-1, -1, 1], [0, 0, 1]),
  'iso_right_back': ([1, 1, 1], [0, 0, 1]),
  'iso_bottom': ([1, -1, -1], [0, 0, 1]),
  'front': ([0, -1, 0], [0, 0, 1]),
  'back': ([0, 1, 0], [0, 0, 1]),
  'right': ([1, 0, 0], [0, 0, 1]),
  'left': ([-1, 0, 0], [0, 0, 1]),
  'top': ([0, 0, 1], [0, 1, 0]),
  'bottom': ([0, 0, -1], [0, -1, 0]),
};

const _bodyColors = [0x7FA8D9, 0xE0A96D, 0x8CC69B, 0xC79AD3, 0xD98C8C, 0x7CC7C9, 0xCFC27A, 0xA5A9E8];

double _dot(List<double> a, List<double> b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
List<double> _cross(List<double> a, List<double> b) => [
  a[1] * b[2] - a[2] * b[1],
  a[2] * b[0] - a[0] * b[2],
  a[0] * b[1] - a[1] * b[0],
];
List<double> _unit(List<double> a) {
  final l = math.sqrt(_dot(a, a));
  if (l < 1e-9) throw ArgumentError('нулевое направление вида');
  return [a[0] / l, a[1] / l, a[2] / l];
}

class _Labels {
  _Labels(this.c, this.size);
  final ui.Canvas c;
  final ui.Size size;
  final _taken = <ui.Rect>[];

  ui.Paragraph _para(String s, double px, ui.Color color) {
    final b = ui.ParagraphBuilder(ui.ParagraphStyle(fontSize: px, maxLines: 1))
      ..pushStyle(ui.TextStyle(color: color, fontSize: px, fontWeight: ui.FontWeight.w600))
      ..addText(s);
    return b.build()..layout(const ui.ParagraphConstraints(width: 2000));
  }

  void text(String s, ui.Offset at, {double px = 13, ui.Color color = const ui.Color(0xFF1B2430)}) =>
      c.drawParagraph(_para(s, px, color), at);

  /// Подпись на плашке; отодвигается от уже занятых мест.
  void tag(String s, ui.Offset at, ui.Color bg, {double px = 12}) {
    final p = _para(s, px, const ui.Color(0xFFFFFFFF));
    final w = p.longestLine + 8, h = p.height + 3;
    var r = ui.Rect.fromCenter(center: at, width: w, height: h);
    for (var k = 1; k < 24 && _taken.any((t) => t.overlaps(r)); k++) {
      final a = k * 2.4;
      r = ui.Rect.fromCenter(
        center: at + ui.Offset(math.cos(a), math.sin(a)) * (6.0 + 3 * k),
        width: w,
        height: h,
      );
    }
    r = r.shift(
      ui.Offset(
        r.left < 0 ? -r.left : math.min(0, size.width - r.right),
        r.top < 0 ? -r.top : math.min(0, size.height - r.bottom),
      ),
    );
    _taken.add(r);
    if ((r.center - at).distance > 12) {
      c.drawLine(at, r.center, ui.Paint()..color = bg..strokeWidth = 1);
    }
    c.drawRRect(ui.RRect.fromRectAndRadius(r, const ui.Radius.circular(4)), ui.Paint()..color = bg);
    c.drawParagraph(p, r.topLeft + const ui.Offset(4, 1.5));
  }
}

Future<Uint8List> _png(ui.PictureRecorder rec, int w, int h) async {
  final pic = rec.endRecording();
  final im = await pic.toImage(w, h);
  final d = await im.toByteData(format: ui.ImageByteFormat.png);
  im.dispose();
  pic.dispose();
  return d!.buffer.asUint8List();
}

void _dashed(ui.Canvas c, ui.Offset a, ui.Offset b, ui.Paint p, {double on = 5, double off = 4}) {
  final l = (b - a).distance;
  if (l < 1e-6) return;
  final d = (b - a) / l;
  for (var t = 0.0; t < l; t += on + off) {
    c.drawLine(a + d * t, a + d * math.min(l, t + on), p);
  }
}

/// Имя вида, направление на зрителя и оси экрана: вправо и вверх.
(String, List<double>, List<double>, List<double>) _viewAxes(Object? view) {
  List<double> dir, up;
  String name;
  if (view is Map) {
    List<double> v(Object? l) => [for (final x in l as List) (x as num).toDouble()];
    dir = v(view['dir']);
    up = view['up'] == null ? [0, 0, 1] : v(view['up']);
    if (dir.length != 3 || up.length != 3) throw ArgumentError('dir и up — по три числа');
    name = 'dir ${dir.join(', ')}';
  } else {
    name = '${view ?? 'iso'}';
    final k = kAgentViews[name];
    if (k == null) throw ArgumentError('нет вида "$name"; есть ${kAgentViews.keys.join(', ')}');
    (dir, up) = k;
  }
  final n = _unit(dir);
  if (math.sqrt(_dot(_cross(up, n), _cross(up, n))) < 1e-6) up = [0, 1, 0];
  final r = _unit(_cross(up, n));
  return (name, n, r, _cross(n, r));
}

Future<ui.Image> _image(Uint8List rgba, int w, int h) async {
  final buf = await ui.ImmutableBuffer.fromUint8List(rgba);
  final desc = ui.ImageDescriptor.raw(buf, width: w, height: h, pixelFormat: ui.PixelFormat.rgba8888);
  final codec = await desc.instantiateCodec();
  final im = (await codec.getNextFrame()).image;
  codec.dispose();
  desc.dispose();
  buf.dispose();
  return im;
}

/// Сцена, освещённая её источниками, с тенями — как в режиме «Свет и тени».
Future<(Uint8List, Map<String, Object?>)> renderLitPng(Scene scene, Object? view, {int width = 900, int height = 680}) async {
  final w = width.clamp(200, 1600), h = height.clamp(200, 1600);
  if (!scene.lights.any((l) => l.on)) throw StateError('Нет включённых источников света: add_feature("light", …)');
  final (name, n, r, u) = _viewAxes(view);
  var x0 = double.infinity, y0 = double.infinity, x1 = -double.infinity, y1 = -double.infinity;
  void grow(List<double> p) {
    final a = _dot(p, r), b = _dot(p, u);
    x0 = math.min(x0, a);
    x1 = math.max(x1, a);
    y0 = math.min(y0, b);
    y1 = math.max(y1, b);
  }

  for (final l in scene.lights) {
    grow(l.position);
  }
  for (final b in scene.bodies) {
    for (var i = 0; i < 8; i++) {
      grow([for (var k = 0; k < 3; k++) (i >> k & 1 == 0 ? b.bboxMin : b.bboxMax)[k]]);
    }
  }
  // вокруг модели — место для тени
  final scale = 0.6 * math.min(w / math.max(x1 - x0, 1), h / math.max(y1 - y0, 1));
  final t = scene.lightTracer() ?? (throw StateError('Ядро не умеет считать свет'));
  final Uint8List? px;
  try {
    px = await t.render(
      m: [
        for (final v in r) v * scale, w / 2 - (x0 + x1) / 2 * scale, //
        for (final v in u) -v * scale, h / 2 + (y0 + y1) / 2 * scale,
        ...n, 0,
      ],
      width: w.toDouble(),
      height: h.toDouble(),
      w: w,
      h: h,
    );
  } finally {
    t.dispose();
  }
  if (px == null) throw StateError('Расчёт света прерван');
  final im = await _image(px, w, h);
  final rec = ui.PictureRecorder();
  final c = ui.Canvas(rec)..drawColor(const ui.Color(0xFF101B2B), ui.BlendMode.src);
  c.drawImage(im, ui.Offset.zero, ui.Paint());
  _Labels(c, ui.Size(w.toDouble(), h.toDouble())).text('$name  ·  свет и тени', const ui.Offset(12, 8), color: const ui.Color(0xFFE8EEF6));
  final png = await _png(rec, w, h);
  im.dispose();
  return (png, {'view': name, 'mm_per_px': double.parse((1 / scale).toStringAsPrecision(3))});
}

/// Карта тени: светлое — на свету, тёмное — в тени; v вверх.
Future<Uint8List> renderShadowPng(ShadowMap m) async {
  final w = m.w, h = m.h;
  final px = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = (h - 1 - y) * w + x, o = (y * w + x) * 4;
      final v = m.openLux[i] <= 0 ? 0x70 : (245 - 215 * m.shade(i)).round();
      px[o] = px[o + 1] = px[o + 2] = v;
      px[o + 3] = 255;
    }
  }
  final im = await _image(px, w, h);
  final rec = ui.PictureRecorder();
  final c = ui.Canvas(rec)..drawImage(im, ui.Offset.zero, ui.Paint());
  String f(double v) => v.toStringAsFixed(1);
  _Labels(c, ui.Size(w.toDouble(), h.toDouble())).tag(
    'u ${f(m.rect[0])} … ${f(m.rect[2])} мм, v ${f(m.rect[1])} … ${f(m.rect[3])} мм',
    ui.Offset(w / 2, 12),
    const ui.Color(0xFF3B4654),
  );
  final png = await _png(rec, w, h);
  im.dispose();
  return png;
}

/// Вид сцены. [view] — имя из [kAgentViews] или {dir, up}.
Future<(Uint8List, Map<String, Object?>)> renderModelPng(
  Scene scene,
  Object? view, {
  int width = 900,
  int height = 680,
  String labels = 'bodies',
  bool hidden = true,
  bool sketches = true,
  Set<String> highlight = const {},
}) async {
  final w = width.clamp(200, 1600), h = height.clamp(200, 1600);
  final (name, n, r, u) = _viewAxes(view);

  final bodies = [
    for (var i = 0; i < scene.bodies.length; i++)
      if (scene.bodies[i].flags & BodyFlags.visible != 0) i,
  ];

  // охват
  var x0 = double.infinity, y0 = double.infinity, x1 = -double.infinity, y1 = -double.infinity;
  var z0 = double.infinity, z1 = -double.infinity;
  void grow(double x, double y, double z) {
    final a = x * r[0] + y * r[1] + z * r[2], b = x * u[0] + y * u[1] + z * u[2];
    final d = x * n[0] + y * n[1] + z * n[2];
    x0 = math.min(x0, a);
    x1 = math.max(x1, a);
    y0 = math.min(y0, b);
    y1 = math.max(y1, b);
    z0 = math.min(z0, d);
    z1 = math.max(z1, d);
  }

  for (final i in bodies) {
    final p = scene.bodies[i].positions;
    for (var k = 0; k + 2 < p.length; k += 3) {
      grow(p[k], p[k + 1], p[k + 2]);
    }
  }
  if (sketches) {
    for (final s in scene.sketches) {
      final p = s.positions;
      for (var k = 0; k + 2 < p.length; k += 3) {
        grow(p[k], p[k + 1], p[k + 2]);
      }
    }
  }
  if (!x0.isFinite) {
    grow(-10, -10, 0);
    grow(10, 10, 0);
  }
  final span = math.max(1e-3, math.max(x1 - x0, y1 - y0));
  final scale = math.min((w - 110) / math.max(x1 - x0, span * 1e-3), (h - 110) / math.max(y1 - y0, span * 1e-3));
  final cx = (x0 + x1) / 2, cy = (y0 + y1) / 2;
  double sx(double x, double y, double z) => (x * r[0] + y * r[1] + z * r[2] - cx) * scale + w / 2;
  double sy(double x, double y, double z) => h / 2 - (x * u[0] + y * u[1] + z * u[2] - cy) * scale;
  double sz(double x, double y, double z) => x * n[0] + y * n[1] + z * n[2];

  // тела: буфер глубины, цвет и номер грани
  final zb = Float32List(w * h)..fillRange(0, w * h, -1e30);
  final noDepth = zb[0];
  final rgba = Uint8List(w * h * 4);
  for (var k = 0; k < w * h; k++) {
    rgba[4 * k] = 0xF6;
    rgba[4 * k + 1] = 0xF8;
    rgba[4 * k + 2] = 0xFB;
    rgba[4 * k + 3] = 0xFF;
  }
  final ids = Int32List(w * h)..fillRange(0, w * h, -1);
  final faceOf = <(int, int)>[]; // номер → (тело, грань)
  final light = _unit([for (var k = 0; k < 3; k++) n[k] * 1.0 + u[k] * 0.55 - r[k] * 0.35]);
  // поддержки печати — после модели: ближний слой, полупрозрачный
  bool isSupport(int bi) => scene.bodies[bi].flags & BodyFlags.support != 0;
  Float32List? veilZ;
  Uint8List? veil;
  for (final (order, bi) in [
    ...bodies.indexed.where((e) => !isSupport(e.$2)),
    ...bodies.indexed.where((e) => isSupport(e.$2)),
  ]) {
    final b = scene.bodies[bi];
    final support = isSupport(bi);
    final depth = support ? veilZ ??= Float32List.fromList(zb) : zb;
    final out = support ? veil ??= Uint8List(w * h * 4) : rgba;
    final base = faceOf.length;
    final hot = <bool>[];
    final bodyHot = highlight.contains(scene.bodyRef(bi));
    for (var f = 0; f < b.nFaces; f++) {
      faceOf.add((bi, f));
      hot.add(bodyHot || (highlight.isNotEmpty && highlight.contains(scene.faceRef(bi, f))));
    }
    final color = support ? b.colorRgba >> 8 : _bodyColors[order % _bodyColors.length];
    final paint = b.triColor;
    final P = b.positions, idx = b.indices, tf = b.triFace;
    for (var t = 0; t < b.nTriangles; t++) {
      final i = idx[3 * t] * 3, j = idx[3 * t + 1] * 3, k = idx[3 * t + 2] * 3;
      final ax = sx(P[i], P[i + 1], P[i + 2]), ay = sy(P[i], P[i + 1], P[i + 2]), az = sz(P[i], P[i + 1], P[i + 2]);
      final bx = sx(P[j], P[j + 1], P[j + 2]), by = sy(P[j], P[j + 1], P[j + 2]), bz = sz(P[j], P[j + 1], P[j + 2]);
      final gx = sx(P[k], P[k + 1], P[k + 2]), gy = sy(P[k], P[k + 1], P[k + 2]), gz = sz(P[k], P[k + 1], P[k + 2]);
      final det = (bx - ax) * (gy - ay) - (gx - ax) * (by - ay);
      if (det.abs() < 1e-9) continue;
      final nn = _cross(
        [P[j] - P[i], P[j + 1] - P[i + 1], P[j + 2] - P[i + 2]],
        [P[k] - P[i], P[k + 1] - P[i + 1], P[k + 2] - P[i + 2]],
      );
      final nl = math.sqrt(_dot(nn, nn));
      final shade = nl < 1e-20 ? 0.7 : 0.42 + 0.58 * math.max(0, _dot(nn, light).abs() / nl);
      final face = t < tf.length ? tf[t] : 0;
      final c = face < hot.length && hot[face]
          ? 0xFF5A4D
          : paint != null && paint[t] != 0
          ? paint[t] >> 8
          : color;
      final cr = ((c >> 16 & 255) * shade).round().clamp(0, 255);
      final cg = ((c >> 8 & 255) * shade).round().clamp(0, 255);
      final cb = ((c & 255) * shade).round().clamp(0, 255);
      final xa = math.max(0, math.min(ax, math.min(bx, gx)).floor());
      final xb = math.min(w - 1, math.max(ax, math.max(bx, gx)).ceil());
      final ya = math.max(0, math.min(ay, math.min(by, gy)).floor());
      final yb = math.min(h - 1, math.max(ay, math.max(by, gy)).ceil());
      for (var y = ya; y <= yb; y++) {
        for (var x = xa; x <= xb; x++) {
          final px = x + 0.5, py = y + 0.5;
          final l1 = ((px - ax) * (gy - ay) - (gx - ax) * (py - ay)) / det;
          final l2 = ((bx - ax) * (py - ay) - (px - ax) * (by - ay)) / det;
          if (l1 < -1e-6 || l2 < -1e-6 || l1 + l2 > 1 + 1e-6) continue;
          final z = az + l1 * (bz - az) + l2 * (gz - az);
          final q = y * w + x;
          if (z <= depth[q]) continue;
          depth[q] = z;
          // за поддержкой видна грань модели: подпись — её
          if (!support || zb[q] == noDepth) ids[q] = base + face;
          out[4 * q] = cr;
          out[4 * q + 1] = cg;
          out[4 * q + 2] = cb;
          out[4 * q + 3] = 0xFF;
        }
      }
    }
  }

  if (veil != null) {
    for (var k = 0; k < rgba.length; k++) {
      if (veil[k | 3] == 0) continue;
      rgba[k] = (veil[k] * kSupportAlpha + rgba[k] * (1 - kSupportAlpha)).round();
    }
  }

  final buf = await ui.ImmutableBuffer.fromUint8List(rgba);
  final desc = ui.ImageDescriptor.raw(buf, width: w, height: h, pixelFormat: ui.PixelFormat.rgba8888);
  final codec = await desc.instantiateCodec();
  final fill = (await codec.getNextFrame()).image;
  final rec = ui.PictureRecorder();
  final c = ui.Canvas(rec);
  c.drawImage(fill, ui.Offset.zero, ui.Paint());
  final tags = _Labels(c, ui.Size(w.toDouble(), h.toDouble()));

  final eps = math.max(1e-4, (z1 - z0) * 0.004 + 1.5 / scale);
  bool visible(double x, double y, double z) {
    final xi = x.floor(), yi = y.floor();
    var m = double.infinity;
    for (var dy = -1; dy <= 1; dy++) {
      for (var dx = -1; dx <= 1; dx++) {
        final a = xi + dx, b = yi + dy;
        if (a < 0 || b < 0 || a >= w || b >= h) return true;
        m = math.min(m, zb[b * w + a]);
      }
    }
    return z >= m - eps;
  }

  final dark = ui.Paint()
    ..color = const ui.Color(0xFF1B2430)
    ..strokeWidth = 1.5
    ..strokeCap = ui.StrokeCap.round;
  final ghost = ui.Paint()
    ..color = const ui.Color(0x99808B99)
    ..strokeWidth = 1;
  final hotP = ui.Paint()
    ..color = const ui.Color(0xFFE02B1D)
    ..strokeWidth = 4
    ..strokeCap = ui.StrokeCap.round;
  // рёбра: видимые отрезки по буферу глубины
  final edgeAt = <(int, int), (double, ui.Offset)>{};
  for (final bi in bodies) {
    if (isSupport(bi)) continue;
    final b = scene.bodies[bi];
    final E = b.edgePositions;
    final hotEdges = {
      if (highlight.isNotEmpty)
        for (var e = 0; e < b.nEdges; e++)
          if (highlight.contains(scene.edgeRef(bi, e))) e,
    };
    for (var s = 0; s < b.segEdge.length; s++) {
      final o = 6 * s;
      final a = ui.Offset(sx(E[o], E[o + 1], E[o + 2]), sy(E[o], E[o + 1], E[o + 2]));
      final q = ui.Offset(sx(E[o + 3], E[o + 4], E[o + 5]), sy(E[o + 3], E[o + 4], E[o + 5]));
      final za = sz(E[o], E[o + 1], E[o + 2]), zq = sz(E[o + 3], E[o + 4], E[o + 5]);
      final len = (q - a).distance;
      final steps = math.max(1, (len / 3).ceil());
      int? from;
      bool? was;
      void flush(int to) {
        if (from == null) return;
        final p1 = ui.Offset.lerp(a, q, from / steps)!, p2 = ui.Offset.lerp(a, q, to / steps)!;
        if (was!) {
          c.drawLine(p1, p2, hotEdges.contains(b.segEdge[s]) ? hotP : dark);
          final key = (bi, b.segEdge[s]);
          final l = (p2 - p1).distance;
          if (l > (edgeAt[key]?.$1 ?? -1)) edgeAt[key] = (l, (p1 + p2) / 2);
        } else if (hidden) {
          _dashed(c, p1, p2, ghost);
        }
      }

      for (var k = 0; k < steps; k++) {
        final t = (k + 0.5) / steps;
        final m = ui.Offset.lerp(a, q, t)!;
        final v = visible(m.dx, m.dy, za + (zq - za) * t);
        if (v != was) {
          flush(k);
          from = k;
          was = v;
        }
      }
      flush(steps);
    }
  }
  if (sketches) {
    ui.Paint pen(int c) => ui.Paint()
      ..color = ui.Color(c)
      ..strokeWidth = 1.4;
    final near = pen(0xFF1D6FE0), far = pen(0x501D6FE0), aux = pen(0x90E08A1E);
    for (final s in scene.sketches) {
      final p = s.positions;
      for (var k = 0; k + 5 < p.length; k += 6) {
        final a = ui.Offset(sx(p[k], p[k + 1], p[k + 2]), sy(p[k], p[k + 1], p[k + 2]));
        final b = ui.Offset(sx(p[k + 3], p[k + 4], p[k + 5]), sy(p[k + 3], p[k + 4], p[k + 5]));
        if (k ~/ 6 < s.segKind.length && s.segKind[k ~/ 6] == 1) {
          _dashed(c, a, b, aux);
          continue;
        }
        final za = sz(p[k], p[k + 1], p[k + 2]), zb = sz(p[k + 3], p[k + 4], p[k + 5]);
        final n = math.max(1, ((b - a).distance / 6).ceil());
        for (var q = 0; q < n; q++) {
          final u0 = ui.Offset.lerp(a, b, q / n)!, u1 = ui.Offset.lerp(a, b, (q + 1) / n)!;
          final mid = (u0 + u1) / 2;
          c.drawLine(u0, u1, visible(mid.dx, mid.dy, za + (zb - za) * (q + 0.5) / n) ? near : far);
        }
      }
    }
  }

  final legend = <String, Object?>{'view': name, 'mm_per_px': double.parse((1 / scale).toStringAsPrecision(3))};
  const cap = 90;
  if (labels != 'none') {
    // центр видимых пикселей и ближайший к нему свой пиксель
    final acc = <int, List<double>>{};
    for (var q = 0; q < ids.length; q++) {
      if (ids[q] < 0) continue;
      final a = acc[ids[q]] ??= [0, 0, 0];
      a[0] += q % w;
      a[1] += q ~/ w;
      a[2]++;
    }
    final at = <int, ui.Offset>{};
    final best = <int, double>{};
    for (var q = 0; q < ids.length; q++) {
      final f = ids[q];
      if (f < 0) continue;
      final a = acc[f]!;
      final x = q % w, y = q ~/ w;
      final d = (x - a[0] / a[2]) * (x - a[0] / a[2]) + (y - a[1] / a[2]) * (y - a[1] / a[2]);
      if (d < (best[f] ?? double.infinity)) {
        best[f] = d;
        at[f] = ui.Offset(x + 0.5, y + 0.5);
      }
    }
    if (labels == 'faces' || labels == 'all') {
      final m = <String, Object?>{};
      final order = at.keys.toList()..sort((a, b) => acc[b]![2].compareTo(acc[a]![2]));
      for (final f in order.take(cap)) {
        final l = 'F${m.length + 1}';
        m[l] = scene.faceRef(faceOf[f].$1, faceOf[f].$2);
        tags.tag(l, at[f]!, const ui.Color(0xFF1F6FEB));
      }
      legend['faces'] = m;
      if (order.length > cap) legend['faces_not_labelled'] = order.length - cap;
    }
    if (labels == 'edges' || labels == 'all') {
      final m = <String, Object?>{};
      final order = edgeAt.keys.toList()..sort((a, b) => edgeAt[b]!.$1.compareTo(edgeAt[a]!.$1));
      for (final e in order.take(cap)) {
        final l = 'E${m.length + 1}';
        m[l] = scene.edgeRef(e.$1, e.$2);
        tags.tag(l, edgeAt[e]!.$2, const ui.Color(0xFFB4531A));
      }
      legend['edges'] = m;
      if (order.length > cap) legend['edges_not_labelled'] = order.length - cap;
    }
    if (labels == 'bodies' && bodies.length > 1) {
      for (final (_, bi) in bodies.indexed) {
        final own = [
          for (final f in at.keys)
            if (faceOf[f].$1 == bi) f,
        ];
        if (own.isEmpty) continue;
        own.sort((a, b) => acc[b]![2].compareTo(acc[a]![2]));
        tags.tag(scene.bodyRef(bi), at[own.first]!, const ui.Color(0xFF3B4654));
      }
    }
  }
  legend['bodies'] = {
    for (final (o, bi) in bodies.indexed)
      scene.bodyRef(bi): '#${_bodyColors[o % _bodyColors.length].toRadixString(16)}',
  };

  // оси мира
  const o = ui.Offset(46, 0);
  final corner = ui.Offset(o.dx, h - 46.0);
  for (final (axis, color, letter) in [
    (const [1.0, 0.0, 0.0], const ui.Color(0xFFD0342C), 'X'),
    (const [0.0, 1.0, 0.0], const ui.Color(0xFF2E9E4F), 'Y'),
    (const [0.0, 0.0, 1.0], const ui.Color(0xFF2E62D0), 'Z'),
  ]) {
    final d = ui.Offset(_dot(axis, r), -_dot(axis, u)) * 30;
    if (d.distance < 3) continue;
    c.drawLine(corner, corner + d, ui.Paint()..color = color..strokeWidth = 2);
    tags.text(letter, corner + d * 1.25 - const ui.Offset(5, 8), color: color);
  }
  tags.text('$name  ·  ${(x1 - x0).toStringAsFixed(2)} × ${(y1 - y0).toStringAsFixed(2)} мм', const ui.Offset(12, 8));
  final png = await _png(rec, w, h);
  fill.dispose();
  codec.dispose();
  desc.dispose();
  buf.dispose();
  return (png, legend);
}

/// Ломаная кривой чертежа.
List<Vec2> sketchCurvePolyline(SkEntity e) {
  final g = e.g;
  switch (e.type) {
    case SkEntityType.point:
      return [e.p0];
    case SkEntityType.line:
      return [e.p0, e.p1];
    case SkEntityType.circle:
    case SkEntityType.arc:
      final a0 = e.type == SkEntityType.arc ? g[3] : 0.0;
      var a1 = e.type == SkEntityType.arc ? g[4] : 2 * math.pi;
      while (a1 <= a0 + 1e-9) {
        a1 += 2 * math.pi;
      }
      final n = math.max(8, ((a1 - a0) / (math.pi / 36)).ceil());
      return [
        for (var k = 0; k <= n; k++)
          Vec2(g[0] + g[2] * math.cos(a0 + (a1 - a0) * k / n), g[1] + g[2] * math.sin(a0 + (a1 - a0) * k / n)),
      ];
    default:
      return e.polyline ?? const [];
  }
}

Future<Uint8List> renderSketchPng(
  SkSnapshot snap,
  List<SkProfile> profiles,
  List<SkDimensionText> dims, {
  SketchRefs refs = SketchRefs.empty,
  String title = '',
  String labels = 'curves',
  int width = 900,
  int height = 680,
}) async {
  final w = width.clamp(200, 1600), h = height.clamp(200, 1600);
  final curves = {for (final e in snap.entities.where((e) => e.id > 0 && e.isCurve)) e: sketchCurvePolyline(e)};
  final free = [for (final e in snap.entities) if (e.id > 0 && e.type == SkEntityType.point && !e.dependent && !e.merged) e];
  final all = [
    Vec2.zero,
    for (final l in curves.values) ...l,
    for (final p in free) p.p0,
    for (final e in refs.edges) ...e.pts,
  ];
  var x0 = 0.0, y0 = 0.0, x1 = 0.0, y1 = 0.0;
  for (final p in all) {
    x0 = math.min(x0, p.x);
    x1 = math.max(x1, p.x);
    y0 = math.min(y0, p.y);
    y1 = math.max(y1, p.y);
  }
  if (x1 - x0 < 1e-6 && y1 - y0 < 1e-6) (x0, y0, x1, y1) = (-10, -10, 10, 10);
  final k = math.min((w - 130) / math.max(x1 - x0, 1e-6), (h - 130) / math.max(y1 - y0, 1e-6));
  final cx = (x0 + x1) / 2, cy = (y0 + y1) / 2;
  ui.Offset at(Vec2 p) => ui.Offset((p.x - cx) * k + w / 2, h / 2 - (p.y - cy) * k);
  ui.Path path(List<Vec2> l, {bool close = false}) => ui.Path()..addPolygon([for (final p in l) at(p)], close);

  final rec = ui.PictureRecorder();
  final c = ui.Canvas(rec)..drawColor(const ui.Color(0xFFFBFCFE), ui.BlendMode.src);
  final tags = _Labels(c, ui.Size(w.toDouble(), h.toDouble()));
  ui.Paint line(int color, double sw) => ui.Paint()
    ..color = ui.Color(color)
    ..strokeWidth = sw
    ..style = ui.PaintingStyle.stroke;
  for (final p in profiles) {
    final f = path(p.outer, close: true)..fillType = ui.PathFillType.evenOdd;
    for (final hole in p.holes) {
      f.addPolygon([for (final q in hole) at(q)], true);
    }
    c.drawPath(f, ui.Paint()..color = const ui.Color(0x303D8BFF));
  }
  final o = at(Vec2.zero);
  c.drawLine(ui.Offset(0, o.dy), ui.Offset(w.toDouble(), o.dy), line(0x55D0342C, 1));
  c.drawLine(ui.Offset(o.dx, 0), ui.Offset(o.dx, h.toDouble()), line(0x552E9E4F, 1));
  for (final e in refs.edges) {
    c.drawPath(path(e.pts), line(0xAA8E44AD, 1.2));
  }
  for (final MapEntry(key: e, value: l) in curves.entries) {
    if (l.length < 2) continue;
    if (e.construction || e.passive) {
      for (var i = 0; i + 1 < l.length; i++) {
        _dashed(c, at(l[i]), at(l[i + 1]), line(e.passive ? 0xFF8E44AD : 0xFFE08A1E, 1.4), on: 7, off: 5);
      }
      continue;
    }
    c.drawPath(
      path(l),
      line(e.conflict ? 0xFFE02B1D : e.projection ? 0xFF8E44AD : e.fullyConstrained ? 0xFF1B2430 : 0xFF2AA7DE, 2.4),
    );
    for (final p in [l.first, l.last]) {
      c.drawCircle(at(p), 2.6, ui.Paint()..color = const ui.Color(0xFF1B2430));
    }
  }
  for (final p in free) {
    c.drawCircle(at(p.p0), 3.5, ui.Paint()..color = const ui.Color(0xFF1F6FEB));
  }
  if (labels != 'none') {
    for (final MapEntry(key: e, value: l) in curves.entries) {
      if (l.isEmpty || e.picture) continue;
      final m = l.length == 2 ? (l[0] + l[1]) * 0.5 : l[l.length ~/ 2];
      tags.tag('#${e.id}', at(m), const ui.Color(0xFF3B4654), px: 11);
    }
    for (final p in free) {
      tags.tag('p${p.id}', at(p.p0) + const ui.Offset(10, -10), const ui.Color(0xFF1F6FEB), px: 11);
    }
    final names = {for (final d in dims) d.id: d};
    for (final q in snap.constraints) {
      final d = names[q.id];
      if (d == null) continue;
      tags.tag('${d.name} = ${d.display}', at(q.label), ui.Color(d.driving ? 0xFF1E7A46 : 0xFF7A8794), px: 11);
    }
  }
  tags.text(
    '$title  ·  ${snap.solveStatus.name}, степеней свободы ${snap.dof}, областей ${profiles.length}',
    const ui.Offset(12, 8),
  );
  return _png(rec, w, h);
}
