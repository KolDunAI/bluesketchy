import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../core/core_api.dart';
import '../theme/palette.dart';
import 'gpu_view.dart' show gpuViewMatrix;
import 'model_view.dart' show Camera, FaceImage, FaceKey;

/// Картинки режима «Свет»: по каждому виду сначала быстрая и грубая, потом,
/// если вид не изменился, точная. Считает ядро в своём потоке.
class LitPicture {
  LitPicture(this.onChanged);
  final VoidCallback onChanged;

  /// Последняя готовая картинка; рисуют её с её же камерой.
  FaceImage? image;

  LightTracer? _tracer;
  Scene? _scene;
  FaceKey? _want, _running;
  bool _fast = false;
  int _job = 0;

  /// Сколько точек считать, пока вид движется, на одну логическую: меньше,
  /// если процессор не успевает.
  double _fastRes = 1;

  /// Нужна картинка [k] (его res — чёткость в покое).
  void request(FaceKey k) {
    if (_want == k) return;
    final old = _want;
    _want = k;
    if (!identical(_scene, k.scene)) {
      _tracer?.dispose();
      _scene = k.scene;
      _tracer = k.scene.lightTracer();
      _running = null;
      _start(fast: true);
    } else if (_running == null || !_fast) {
      // быстрый расчёт доводим до конца: иначе при вращении не успеет ни один
      _start(fast: old == null || old.camera != k.camera || old.size != k.size);
    }
  }

  Future<void> _start({required bool fast}) async {
    final k = _want!, t = _tracer;
    if (t == null) return;
    final job = ++_job;
    _running = k;
    _fast = fast;
    final res = fast ? math.min(_fastRes, k.res) : k.res;
    final w = math.max(1, (k.size.width * res).round());
    final h = math.max(1, (k.size.height * res).round());
    final time = Stopwatch()..start();
    final c = k.camera;
    Uint8List? px;
    try {
      px = await t.render(
        m: gpuViewMatrix(
          yaw: c.yaw,
          pitch: c.pitch,
          scale: c.scale,
          target: c.target,
          pan: c.pan,
          center: k.size.center(Offset.zero),
        ),
        width: k.size.width,
        height: k.size.height,
        w: w,
        h: h,
        fast: fast,
        selected: [for (final p in k.picks) p.ref],
      );
    } on CoreException catch (e) {
      debugPrint('Свет: ${e.message}');
    }
    if (job != _job) return;
    if (px == null) {
      _running = null;
      return;
    }
    if (fast) {
      final ms = time.elapsedMilliseconds;
      if (ms > 140) _fastRes = math.max(0.4, _fastRes * 0.8);
      if (ms < 60) _fastRes = math.min(1, _fastRes * 1.15);
    }
    final buf = await ui.ImmutableBuffer.fromUint8List(px);
    final desc = ui.ImageDescriptor.raw(
      buf,
      width: w,
      height: h,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    final codec = await desc.instantiateCodec();
    final img = (await codec.getNextFrame()).image;
    codec.dispose();
    desc.dispose();
    buf.dispose();
    if (job != _job) {
      img.dispose();
      return;
    }
    final old = image;
    image = FaceImage(img, k);
    _running = null;
    onChanged();
    // старую картинку освобождаем после кадра с новой
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old.image.dispose());
    }
    if (_want != k) {
      _start(fast: _want!.camera != k.camera || _want!.size != k.size);
    } else if (fast) {
      _start(fast: false);
    }
  }

  /// Режим выключен или модели больше нет.
  void clear() {
    _job++;
    _tracer?.dispose();
    _tracer = null;
    _scene = null;
    _want = _running = null;
    final old = image;
    image = null;
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old.image.dispose());
    }
  }
}

/// Значок источника в 3D: его видно в любом режиме и под любым углом.
const _dotR = 5.0;

Offset _at(Camera cam, Offset center, List<double> p) {
  final q = cam.project(p[0], p[1], p[2], center);
  return Offset(q.$1, q.$2);
}

/// Источник под точкой экрана, не дальше [r]; null — рядом нет.
int? hitLight(
  List<SceneLight> lights,
  Camera cam,
  Offset center,
  Offset at,
  double r,
) {
  int? best;
  var bd = r;
  for (final l in lights) {
    final d = (_at(cam, center, l.position) - at).distance;
    if (d < bd) {
      bd = d;
      best = l.id;
    }
  }
  return best;
}

/// Рисует источники света: огонёк с лучами, светящую часть и подставку в
/// размер, у выбранного — конус света. [lit] — в режиме «Свет» сами
/// источники уже на картинке, видны только выбранный и выключенные.
void paintLights(
  Canvas canvas,
  Camera cam,
  Offset center,
  List<SceneLight> lights, {
  int? selected,
  bool lit = false,
}) {
  for (final l in lights) {
    final sel = l.id == selected;
    if (lit && l.on && !sel) continue;
    final color = l.on ? Color(0xFF000000 | l.rgb) : const Color(0xFF9AA3AE);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = sel ? 1.8 : 1.2
      ..color = sel ? BlueprintColors.selected : color.withValues(alpha: 0.85);
    List<double> shift(List<double> p, List<double> d, double k) => [
      for (var i = 0; i < 3; i++) p[i] + d[i] * k,
    ];
    Path loop(List<double> o, double a, double b, {bool round = true}) {
      final n = round ? 48 : 4;
      return Path()..addPolygon([
        for (var i = 0; i < n; i++)
          _at(
            cam,
            center,
            shift(
              shift(
                o,
                l.x,
                a *
                    (round
                        ? math.cos(2 * math.pi * i / n)
                        : const [1, -1, -1, 1][i]),
              ),
              l.y,
              b *
                  (round
                      ? math.sin(2 * math.pi * i / n)
                      : const [1, 1, -1, -1][i]),
            ),
          ),
      ], true);
    }

    final p = l.position, r = l.diameter / 2;
    if (!lit) {
      switch (l.shape) {
        case 'disc':
          canvas.drawPath(loop(p, r, r), line);
        case 'rect':
          canvas.drawPath(
            loop(p, l.width / 2, l.length / 2, round: false),
            line,
          );
        case 'cylinder':
          for (final s in const [-0.5, 0.5]) {
            canvas.drawPath(
              loop(shift(p, l.direction, l.length * s), r, r),
              line,
            );
          }
      }
      if (l.holderDiameter > 0 && l.holderHeight > 0) {
        final hr = l.holderDiameter / 2;
        final top = shift(p, l.direction, -l.holderGap);
        final bottom = shift(top, l.direction, -l.holderHeight);
        canvas.drawPath(loop(top, hr, hr), line);
        canvas.drawPath(loop(bottom, hr, hr), line);
        // бока подставки — по краям её очерка
        final axis = _at(cam, center, top) - _at(cam, center, bottom);
        if (axis.distance > 1) {
          final side =
              Offset(-axis.dy, axis.dx) / axis.distance * hr * cam.scale;
          for (final s in [side, -side]) {
            canvas.drawLine(
              _at(cam, center, top) + s,
              _at(cam, center, bottom) + s,
              line,
            );
          }
        }
      }
    }
    final o = _at(cam, center, p);
    // конус, внутри которого сила света не меньше половины
    if (sel && l.beam < math.pi && (l.shape == 'disc' || l.shape == 'rect')) {
      final len = 70 / cam.scale, k = math.tan(l.beam / 2);
      final far = shift(p, l.direction, len / math.max(1, k));
      final cr = len * math.min(1, k);
      final edge = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = BlueprintColors.selected.withValues(alpha: 0.7);
      canvas.drawPath(loop(far, cr, cr), edge);
      for (var i = 0; i < 8; i++) {
        final a = math.pi * i / 4;
        canvas.drawLine(
          o,
          _at(
            cam,
            center,
            shift(shift(far, l.x, cr * math.cos(a)), l.y, cr * math.sin(a)),
          ),
          edge,
        );
      }
    }
    // огонёк: тёмный ободок держит его видимым и на светлом
    canvas.drawCircle(o, _dotR + 1.5, Paint()..color = const Color(0x99101820));
    canvas.drawCircle(o, _dotR, Paint()..color = color);
    if (!l.on) continue;
    final ray = Paint()
      ..strokeWidth = sel ? 2.2 : 1.6
      ..strokeCap = StrokeCap.round
      ..color = sel ? BlueprintColors.selected : color;
    for (var i = 0; i < 8; i++) {
      final d = Offset.fromDirection(math.pi * i / 4);
      canvas.drawLine(o + d * (_dotR + 4), o + d * (_dotR + 8), ray);
    }
  }
}
