/// Файлы картинок: выбор, разбор и хранение в проекте.
///
/// Исходник лежит в .bsk записью `ui/pictures/…` (вне отмены): по нему
/// картинку в чертеже можно настроить заново, а фото на плоскости рисуется.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

import '../core/core_api.dart';

/// Точек по длинной стороне: больше — медленно, а линии не точнее.
const kTracePixels = 1600;

/// Больше этого исходное фото в проект не кладём, а уменьшаем.
const _kStoreBytes = 3 << 20;
const _kStorePixels = 2400;

const kRasterExtensions = ['png', 'jpg', 'jpeg', 'webp', 'bmp', 'gif', 'heic', 'heif', 'avif', 'tif', 'tiff', 'tga', 'psd', 'ico'];

class PictureFile {
  PictureFile(this.name, this.bytes) : svg = isSvg(bytes);

  /// Без расширения.
  final String name;
  final Uint8List bytes;
  final bool svg;

  /// Имя записи в проекте: одинаковые файлы хранятся один раз.
  late final String source = 'ui/pictures/${_hash(bytes)}${svg ? '.svg' : ''}';

  static bool isSvg(Uint8List b) {
    final head = utf8.decode(b.sublist(0, b.length < 4096 ? b.length : 4096), allowMalformed: true);
    return head.contains('<svg') || head.contains('<!DOCTYPE svg') || (b.length > 2 && b[0] == 0x1f && b[1] == 0x8b);
  }

  /// FNV-1a в две половины: 64 бита без потерь и на web.
  static String _hash(Uint8List b) {
    var h1 = 0x811c9dc5, h2 = 0x01000193;
    for (final v in b) {
      h1 = ((h1 ^ v) * 0x01000193) & 0xffffffff;
      h2 = ((h2 ^ v ^ 0x5a) * 0x01000193) & 0xffffffff;
    }
    String x(int v) => v.toRadixString(16).padLeft(8, '0');
    return '${x(h1)}${x(h2)}-${b.length.toRadixString(16)}';
  }

  static String baseName(String path) {
    final n = path.split(RegExp(r'[\\/]')).last;
    final i = n.lastIndexOf('.');
    return i > 0 ? n.substring(0, i) : n;
  }

  /// Спросить файл. null — передумали.
  static Future<PictureFile?> choose() async {
    final f = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(label: 'Картинки', extensions: ['svg', ...kRasterExtensions], mimeTypes: ['image/*']),
      ],
    );
    return f == null ? null : read(f.name, await f.readAsBytes());
  }

  /// Подготовить к хранению: SVG как есть, слишком большое фото — меньше.
  static Future<PictureFile> read(String name, Uint8List bytes) async {
    if (bytes.isEmpty) throw const FormatException('Файл пустой');
    var b = bytes;
    if (isSvg(b)) {
      if (b[0] == 0x1f) b = Uint8List.fromList(gzip.decode(b)); // .svgz
      return PictureFile(baseName(name), b);
    }
    final im = await decode(b, _kStorePixels);
    final big = b.length > _kStoreBytes || !_plain(b);
    if (big) {
      final (w, h) = (im.width, im.height);
      final px = await _rgba(im);
      b = await compute(_encode, (px, w, h));
    }
    im.dispose();
    return PictureFile(baseName(name), b);
  }

  /// Картинка для агента: JPEG на белом до 1568 точек. Фото в PNG весит
  /// мегабайты, и такие запросы сервисы отклоняют.
  static Future<Uint8List> forChat(Uint8List bytes) async {
    final im = await decode(bytes, 1568);
    try {
      return await compute(_encodeChat, (await _rgba(im), im.width, im.height));
    } finally {
      im.dispose();
    }
  }

  static Uint8List _encodeChat((Uint8List, int, int) a) {
    final src = img.Image.fromBytes(width: a.$2, height: a.$3, bytes: a.$1.buffer, numChannels: 4);
    final out = img.Image(width: a.$2, height: a.$3)..clear(img.ColorRgb8(255, 255, 255));
    return img.encodeJpg(img.compositeImage(out, src), quality: 88);
  }

  /// PNG, JPEG, WebP, GIF, BMP: читаются на любом устройстве.
  static bool _plain(Uint8List b) =>
      b.length > 12 &&
      ((b[0] == 0x89 && b[1] == 0x50) ||
          (b[0] == 0xff && b[1] == 0xd8) ||
          (b[0] == 0x47 && b[1] == 0x49) ||
          (b[0] == 0x42 && b[1] == 0x4d) ||
          (b[0] == 0x52 && b[1] == 0x49 && b[8] == 0x57));

  static Uint8List _encode((Uint8List, int, int) a) {
    final im = img.Image.fromBytes(width: a.$2, height: a.$3, bytes: a.$1.buffer, numChannels: 4);
    // прозрачность нужна: по ней видно, где у картинки фон
    return im.any((p) => p.a < 250) ? img.encodePng(im) : img.encodeJpg(im.convert(numChannels: 3), quality: 90);
  }

  /// Открыть в ядре для обводки.
  Future<CorePicture> open(BlueSketchCore core) async {
    if (svg) return core.openSvg(bytes);
    final im = await decode(bytes, kTracePixels);
    try {
      return core.openPixels(await _rgba(im), im.width, im.height);
    } finally {
      im.dispose();
    }
  }

  static Future<Uint8List> _rgba(ui.Image im) async {
    final d = await im.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
    return d!.buffer.asUint8List(d.offsetInBytes, d.lengthInBytes);
  }

  /// Фото с длинной стороной не больше [max], с поворотом из EXIF. Чего не
  /// знает система (TIFF, PSD, TGA) — разбирает пакет image.
  static Future<ui.Image> decode(Uint8List bytes, int max) async {
    ui.TargetImageSize size(int w, int h) {
      final long = w > h ? w : h;
      if (long <= max) return const ui.TargetImageSize();
      return w > h ? ui.TargetImageSize(width: max) : ui.TargetImageSize(height: max);
    }

    try {
      final buf = await ui.ImmutableBuffer.fromUint8List(bytes);
      final codec = await ui.instantiateImageCodecWithSize(buf, getTargetSize: size);
      final frame = await codec.getNextFrame();
      codec.dispose();
      return frame.image;
    } catch (_) {
      final r = await compute(_decodeSlow, (bytes, max));
      if (r == null) throw const FormatException('Файл не читается как картинка');
      final c = Completer<ui.Image>();
      ui.decodeImageFromPixels(r.$1, r.$2, r.$3, ui.PixelFormat.rgba8888, c.complete);
      return c.future;
    }
  }

  static (Uint8List, int, int)? _decodeSlow((Uint8List, int) a) {
    img.Image? im;
    try {
      im = img.decodeImage(a.$1);
    } catch (_) {
      return null;
    }
    if (im == null) return null;
    im = img.bakeOrientation(im);
    if (im.width > a.$2 || im.height > a.$2) {
      im = im.width > im.height
          ? img.copyResize(im, width: a.$2, interpolation: img.Interpolation.average)
          : img.copyResize(im, height: a.$2, interpolation: img.Interpolation.average);
    }
    im = im.convert(format: img.Format.uint8, numChannels: 4, alpha: 255);
    return (im.getBytes(order: img.ChannelOrder.rgba), im.width, im.height);
  }
}

/// Картинка SVG целиком для показа: заливка и линии, как их видит ядро.
Future<ui.Image> svgImage(BlueSketchCore core, PictureFile f, {int pixels = 1200}) async {
  final pic = await f.open(core);
  try {
    const w = 100.0;
    final h = w / pic.info.aspect;
    final t = await pic.trace({'width': w, 'speck': 0.0, 'tolerance': 0.05});
    final k = pixels / (w > h ? w : h);
    final rec = ui.PictureRecorder();
    ui.Canvas(rec)
      ..scale(k, -k)
      ..translate(w / 2, -h / 2)
      ..drawPath(tracePath(t), ui.Paint()..color = const ui.Color(0xFF101418));
    final p = rec.endRecording();
    final out = await p.toImage((w * k).round().clamp(1, 4096), (h * k).round().clamp(1, 4096));
    p.dispose();
    return out;
  } finally {
    pic.close();
  }
}

/// Область материала одним контуром (чёт-нечет), мм, Y вверх.
ui.Path tracePath(PictureTrace t, {bool open = false}) {
  final path = ui.Path()..fillType = ui.PathFillType.evenOdd;
  for (final c in t.contours) {
    if (c.open != open || c.pts.length < 4) continue;
    path.moveTo(c.pts[0], c.pts[1]);
    for (var i = 2; i + 1 < c.pts.length; i += 2) {
      path.lineTo(c.pts[i], c.pts[i + 1]);
    }
    if (!c.open) path.close();
  }
  return path;
}

/// Исходники картинок проекта и готовые к рисованию фото.
class PictureStore {
  PictureStore(this.core, this.doc, this.onReady);
  final BlueSketchCore core;
  final CoreDocument Function() doc;

  /// Фото разобрано: пора перерисовать.
  final VoidCallback onReady;

  final _files = <String, PictureFile>{};
  final _images = <String, ui.Image?>{};
  bool _disposed = false;

  /// Держать файл в памяти; в проект он попадёт с [commit].
  void add(PictureFile f) => _files[f.source] = f;

  /// Записать исходник в проект, если его там нет.
  void commit(String source) {
    final f = _files[source];
    if (f != null && doc().getEntry(source) == null) doc().setEntry(source, f.bytes);
  }

  PictureFile? file(String source, {String name = 'Картинка'}) {
    final f = _files[source];
    if (f != null) return f;
    if (source.isEmpty) return null;
    final b = doc().getEntry(source);
    return b == null ? null : _files[source] = PictureFile(name, b);
  }

  /// null — ещё разбирается или файла нет.
  ui.Image? image(String source) {
    if (_images.containsKey(source)) return _images[source];
    _images[source] = null;
    unawaited(_load(source));
    return null;
  }

  Future<void> _load(String source) async {
    try {
      final f = file(source);
      if (f == null) return;
      final im = f.svg ? await svgImage(core, f) : await PictureFile.decode(f.bytes, 2048);
      if (_disposed) return im.dispose();
      _images[source] = im;
      onReady();
    } catch (e) {
      debugPrint('Фото $source не показано: $e');
    }
  }

  void dispose() {
    _disposed = true;
    for (final i in _images.values) {
      i?.dispose();
    }
    _images.clear();
  }
}
