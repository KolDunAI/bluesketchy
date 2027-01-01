import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Color, Offset, Size;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show debugPrint;

import '../core/core_api.dart';
import 'pick.dart';

/// Отрисовка 3D-вида на видеокарте: заливка граней, буфер «какой
/// треугольник впереди» (по нему прячутся рёбра, линии чертежей и выбор
/// за телами) и рёбра при вращении считаются в ядре через OpenGL / OpenGL
/// ES (bs_gpu_*).
///
/// Если видеокарта недоступна (нет драйвера, старое ядро без bs_gpu_*,
/// самопроверка не прошла, буфер видимости не сошёлся с сеткой), [instance]
/// — null, и вид рисует по-старому, программным z-буфером на процессоре.
class GpuView {
  GpuView._(DynamicLibrary l)
    : _available = l.lookupFunction<Int32 Function(), int Function()>(
        'bs_gpu_available',
      ),
      _info = l
          .lookupFunction<Pointer<Utf8> Function(), Pointer<Utf8> Function()>(
            'bs_gpu_info',
          ),
      _meshCreate = l
          .lookupFunction<
            Int32 Function(
              Pointer<Float>,
              Pointer<Float>,
              Int32,
              Pointer<Uint32>,
              Int32,
            ),
            int Function(
              Pointer<Float>,
              Pointer<Float>,
              int,
              Pointer<Uint32>,
              int,
            )
          >('bs_gpu_mesh_create'),
      _meshDestroy = l.lookupFunction<Void Function(Int32), void Function(int)>(
        'bs_gpu_mesh_destroy',
      ),
      _meshSelect = l
          .lookupFunction<
            Int32 Function(Int32, Pointer<Uint8>),
            int Function(int, Pointer<Uint8>)
          >('bs_gpu_mesh_set_selection'),
      _meshColors = l
          .lookupFunction<
            Int32 Function(Int32, Pointer<Uint32>),
            int Function(int, Pointer<Uint32>)
          >('bs_gpu_mesh_set_colors'),
      _linesCreate = l
          .lookupFunction<
            Int32 Function(Pointer<Float>, Pointer<Float>, Int32),
            int Function(Pointer<Float>, Pointer<Float>, int)
          >('bs_gpu_lines_create'),
      _linesDestroy = l
          .lookupFunction<Void Function(Int32), void Function(int)>(
            'bs_gpu_lines_destroy',
          ),
      _linesSelect = l
          .lookupFunction<
            Int32 Function(Int32, Pointer<Uint8>),
            int Function(int, Pointer<Uint8>)
          >('bs_gpu_lines_set_selection'),
      _render = l
          .lookupFunction<
            Int32 Function(
              Pointer<_View>,
              Pointer<_Draw>,
              Int32,
              Pointer<_LineDraw>,
              Int32,
              Float,
              Int32,
              Int32,
              Pointer<Uint8>,
              Int32,
              Int32,
              Pointer<Int32>,
            ),
            int Function(
              Pointer<_View>,
              Pointer<_Draw>,
              int,
              Pointer<_LineDraw>,
              int,
              double,
              int,
              int,
              Pointer<Uint8>,
              int,
              int,
              Pointer<Int32>,
            )
          >('bs_gpu_render2');

  final int Function() _available;
  final Pointer<Utf8> Function() _info;
  final int Function(Pointer<Float>, Pointer<Float>, int, Pointer<Uint32>, int)
  _meshCreate;
  final void Function(int) _meshDestroy;
  final int Function(int, Pointer<Uint8>) _meshSelect;
  final int Function(int, Pointer<Uint32>) _meshColors;
  final int Function(Pointer<Float>, Pointer<Float>, int) _linesCreate;
  final void Function(int) _linesDestroy;
  final int Function(int, Pointer<Uint8>) _linesSelect;
  final int Function(
    Pointer<_View>,
    Pointer<_Draw>,
    int,
    Pointer<_LineDraw>,
    int,
    double,
    int,
    int,
    Pointer<Uint8>,
    int,
    int,
    Pointer<Int32>,
  )
  _render;

  /// Библиотека ядра (ставит FfiCore.open); null — имя по платформе.
  static String? libPath;

  /// Выключить видеокарту (настройка, тесты процессорного пути).
  static bool disabled = false;

  static GpuView? _instance;
  static bool _tried = false;

  /// Почему видеокарта не используется, или её название.
  static String info = '';

  static GpuView? get instance {
    if (disabled) return null;
    if (_tried) return _instance;
    _tried = true;
    try {
      final name =
          libPath ??
          Platform.environment['BLUESKETCH_LIB'] ??
          (Platform.isWindows
              ? 'bluesketch.dll'
              : Platform.isMacOS || Platform.isIOS
              ? 'libbluesketch.dylib'
              : 'libbluesketch.so');
      final l = DynamicLibrary.open(name);
      if (!l.providesSymbol('bs_gpu_render2')) {
        info = 'ядро без bs_gpu_render2';
      } else {
        final g = GpuView._(l);
        final ok = g._available() == 1;
        final p = g._info();
        info = p == nullptr ? '' : p.toDartString();
        if (ok) _instance = g;
      }
    } on Object catch (e) {
      info = '$e';
    }
    debugPrint('3D: ${_instance != null ? 'видеокарта' : 'процессор'} ($info)');
    return _instance;
  }

  /// Видеокарта выдала неверный результат: до перезапуска — процессор.
  static void markBroken(String why) {
    if (_instance == null) return;
    _instance = null;
    info = 'отключена: $why; $info';
    debugPrint('3D: процессор ($info)');
  }

  /// Сбросить (тесты): следующий [instance] откроет библиотеку заново.
  static void debugReset() {
    _instance = null;
    _tried = false;
  }

  // ------------------------------------------------------------ сетки

  /// Сетка тела в видеопамяти; освобождается вместе с [BodyMesh].
  final Expando<_GpuMesh> _meshes = Expando('gpu mesh');
  late final Finalizer<int> _free = Finalizer(_meshDestroy);

  _GpuMesh? _mesh(BodyMesh b) {
    final m = _meshes[b];
    if (m != null) return m.handle == 0 ? null : m;
    var h = 0;
    final nv = b.positions.length;
    if (b.nTriangles > 0) {
      final pos = malloc<Float>(nv), nrm = malloc<Float>(nv);
      final idx = malloc<Uint32>(b.indices.length);
      try {
        pos.asTypedList(nv).setAll(0, b.positions);
        nrm
            .asTypedList(nv)
            .setAll(0, b.normals.length == nv ? b.normals : _upNormals(nv));
        idx.asTypedList(b.indices.length).setAll(0, b.indices);
        h = _meshCreate(pos, nrm, nv ~/ 3, idx, b.nTriangles);
        final paint = b.triColor;
        if (h != 0 && paint != null) {
          // индексы уже в видеопамяти — буфер того же размера свободен
          idx.asTypedList(b.nTriangles).setAll(0, paint);
          _meshColors(h, idx);
        }
      } finally {
        malloc
          ..free(pos)
          ..free(nrm)
          ..free(idx);
      }
    }
    // описанная сфера по самим вершинам: диапазон глубины кадра не зависит
    // от того, заполнен ли габарит тела
    var lo = [double.infinity, double.infinity, double.infinity];
    var hi = [-double.infinity, -double.infinity, -double.infinity];
    for (var i = 0; i + 2 < nv; i += 3) {
      for (var k = 0; k < 3; k++) {
        final v = b.positions[i + k];
        if (v < lo[k]) lo[k] = v;
        if (v > hi[k]) hi[k] = v;
      }
    }
    final g = _GpuMesh(h);
    if (nv >= 3) {
      for (var k = 0; k < 3; k++) {
        g.center[k] = (lo[k] + hi[k]) / 2;
      }
      g.radius =
          math.sqrt(
            math.pow(hi[0] - lo[0], 2) +
                math.pow(hi[1] - lo[1], 2) +
                math.pow(hi[2] - lo[2], 2),
          ) /
          2;
    }
    _meshes[b] = g;
    if (h == 0) return null;
    _free.attach(b, h);
    return g;
  }

  static Float32List _upNormals(int n) {
    final r = Float32List(n);
    for (var i = 2; i < n; i += 3) {
      r[i] = 1;
    }
    return r;
  }

  /// Выбранные грани тела — цветом выбора (как в _triangleColors).
  void _select(BodyMesh b, _GpuMesh m, List<ModelPick> picks) {
    final whole = picks.any(
      (p) => p.kind == PickKind.body && p.bodyId == b.bodyId,
    );
    final faces = whole
        ? const <int>{}
        : {
            for (final p in picks)
              if (p.kind == PickKind.face && p.bodyId == b.bodyId) p.index,
          };
    final key = whole ? 'all' : (faces.toList()..sort()).join(',');
    if (key == m.selKey) return;
    m.selKey = key;
    final p = malloc<Uint8>(b.nTriangles);
    final sel = p.asTypedList(b.nTriangles)..fillRange(0, b.nTriangles, 0);
    for (var t = 0; t < b.nTriangles; t++) {
      if (whole || (t < b.triFace.length && faces.contains(b.triFace[t]))) {
        sel[t] = 1;
      }
    }
    _meshSelect(m.handle, p);
    malloc.free(p);
  }

  // ------------------------------------------------------------ линии

  final Expando<_GpuLines> _edgeLines = Expando('gpu edges');
  final Expando<_GpuLines> _silLines = Expando('gpu silhouettes');
  final Expando<_GpuLines> _smoothLines = Expando('gpu smooth borders');
  late final Finalizer<int> _freeLines = Finalizer(_linesDestroy);

  _GpuLines? _lines(
    Expando<_GpuLines> cache,
    BodyMesh b,
    Float32List seg,
    Float32List? normals,
  ) {
    final l = cache[b];
    if (l != null) return l.handle == 0 ? null : l;
    final n = seg.length ~/ 6;
    var h = 0;
    if (n > 0) {
      final ps = malloc<Float>(n * 6);
      final ns = normals == null ? nullptr : malloc<Float>(n * 6);
      try {
        ps.asTypedList(n * 6).setAll(0, Float32List.sublistView(seg, 0, n * 6));
        if (normals != null) {
          ns.asTypedList(n * 6).setAll(0, normals);
        }
        h = _linesCreate(ps, ns, n);
      } finally {
        malloc.free(ps);
        if (ns != nullptr) malloc.free(ns);
      }
    }
    final g = _GpuLines(h, n);
    cache[b] = g;
    if (h == 0) return null;
    _freeLines.attach(b, h);
    return g;
  }

  /// Выбранные рёбра тела (по номерам рёбер отрезков).
  void _selectEdges(BodyMesh b, _GpuLines l, List<ModelPick> picks) {
    final edges = {
      for (final p in picks)
        if (p.kind == PickKind.edge && p.bodyId == b.bodyId) p.index,
    };
    final key = (edges.toList()..sort()).join(',');
    if (key == l.selKey) return;
    l.selKey = key;
    final p = malloc<Uint8>(l.n);
    final sel = p.asTypedList(l.n)..fillRange(0, l.n, 0);
    for (var i = 0; i < l.n && i < b.segEdge.length; i++) {
      if (edges.contains(b.segEdge[i])) sel[i] = 1;
    }
    _linesSelect(l.handle, p);
    malloc.free(p);
  }

  // ------------------------------------------------------------ кадр

  static bool _opaque(BodyMesh b) =>
      b.flags & (BodyFlags.preview | BodyFlags.previewCut) == 0;

  static int _rgba(Color c) =>
      ((c.r * 255).round() << 24) |
      ((c.g * 255).round() << 16) |
      ((c.b * 255).round() << 8) |
      (c.a * 255).round();

  /// Заливка тел (поддержки печати — полупрозрачные) в RGBA w×h (верхняя строка первой), или
  /// null, если видеокарта не справилась (тогда — процессор). С [edges]
  /// поверх — рёбра тел, очерк гладких граней из [silhouettes] (отрезки и
  /// нормали двух треугольников) и, если просили, невидимые рёбра пунктиром.
  Uint8List? faces({
    required Scene scene,
    required List<double> m,
    required Size size,
    required int w,
    required int h,
    required List<double> view,
    required List<ModelPick> picks,
    required Color selected,
    Color? fill,
    GpuEdgeStyle? edges,
    (Float32List, Float32List)? Function(BodyMesh)? silhouettes,
    Float32List Function(BodyMesh)? smooth,
    double scale = 1,
  }) {
    final out = Uint8List(w * h * 4);
    final r = _draw(
      scene,
      m,
      size,
      view,
      picks: picks,
      selected: selected,
      fill: fill,
      edges: edges,
      silhouettes: silhouettes,
      smooth: smooth,
      scale: scale,
      colorW: w,
      colorH: h,
      color: out,
    );
    return r ? out : null;
  }

  /// Номера передних треугольников по ячейкам [cell] px (сквозные номера:
  /// начало тела из [base] + номер в сетке; −1 — пусто), или false.
  bool ids({
    required Scene scene,
    required List<double> m,
    required Size size,
    required double cell,
    required int w,
    required int h,
    required Map<BodyMesh, int> base,
    required Int32List out,
  }) => _draw(
    scene,
    m,
    size,
    const [0, 0, 1],
    base: base,
    cell: cell,
    idW: w,
    idH: h,
    ids: out,
  );

  bool _draw(
    Scene scene,
    List<double> m,
    Size size,
    List<double> view, {
    List<ModelPick> picks = const [],
    Color selected = const Color(0xFFFFD23F),
    Color? fill,
    GpuEdgeStyle? edges,
    (Float32List, Float32List)? Function(BodyMesh)? silhouettes,
    Float32List Function(BodyMesh)? smooth,
    double scale = 1,
    Map<BodyMesh, int>? base,
    double cell = 2,
    int colorW = 0,
    int colorH = 0,
    Uint8List? color,
    int idW = 0,
    int idH = 0,
    Int32List? ids,
  }) {
    final draws = <(int, int, int)>[];
    final lines = <(int, _LineKind)>[];
    var dMin = double.infinity, dMax = -double.infinity;
    var next = 0;
    for (final b in scene.bodies) {
      if (!_opaque(b)) continue;
      final support = b.flags & BodyFlags.support != 0;
      final id = base == null ? next : base[b];
      next += b.nTriangles;
      if (id == null) continue;
      final g = _mesh(b);
      if (g == null) {
        if (b.nTriangles == 0) continue;
        return false;
      }
      if (color != null) _select(b, g, picks);
      draws.add((
        g.handle,
        id,
        support
            ? b.colorRgba & 0xFFFFFF00 | (kSupportAlpha * 255).round()
            : b.colorRgba,
      ));
      // диапазон глубины — по описанной сфере тела
      final c = g.center;
      final d = m[8] * c[0] + m[9] * c[1] + m[10] * c[2] + m[11];
      final r = g.radius * math.sqrt(m[8] * m[8] + m[9] * m[9] + m[10] * m[10]);
      dMin = math.min(dMin, d - r);
      dMax = math.max(dMax, d + r);
      // у поддержек рёбер не видно: они закрыли бы вырез
      if (color != null && edges != null && !support) {
        // границы скруглений — первыми, под рёбрами
        if (smooth != null && edges.smooth != null) {
          final s = _lines(_smoothLines, b, smooth(b), null);
          if (s != null) lines.add((s.handle, _LineKind.smooth));
        }
        final e = _lines(_edgeLines, b, b.edgePositions, null);
        if (e != null) {
          _selectEdges(b, e, picks);
          lines.add((e.handle, _LineKind.edge));
        }
        final sil = silhouettes?.call(b);
        if (sil != null) {
          final s = _lines(_silLines, b, sil.$1, sil.$2);
          if (s != null) lines.add((s.handle, _LineKind.silhouette));
        }
      }
    }
    if (draws.isEmpty) {
      color?.fillRange(0, color.length, 0);
      ids?.fillRange(0, ids.length, -1);
      return true;
    }
    final pad = math.max(1.0, (dMax - dMin) * 0.01);
    final v = _scratchView;
    final vr = v.ref;
    for (var i = 0; i < 12; i++) {
      vr.m[i] = m[i];
    }
    vr
      ..depthMin = dMin - pad
      ..depthMax = dMax + pad
      ..width = size.width
      ..height = size.height
      ..idCell = cell
      ..fill = fill == null ? 0 : _rgba(fill)
      ..sel = _rgba(selected)
      ..flat = fill == null ? 0 : 1;
    for (var i = 0; i < 3; i++) {
      vr.viewDir[i] = view[i];
    }
    final d = _drawBuf(draws.length);
    for (var i = 0; i < draws.length; i++) {
      d[i]
        ..mesh = draws[i].$1
        ..idBase = draws[i].$2
        ..color = draws[i].$3;
    }
    final ld = _lineBuf(lines.length);
    final st = edges;
    if (st != null) {
      for (var i = 0; i < lines.length; i++) {
        final (handle, kind) = lines[i];
        final thin = kind == _LineKind.smooth;
        ld[i]
          ..lines = handle
          ..color = _rgba(thin ? st.smooth! : st.color)
          ..sel = _rgba(st.selected)
          // пунктир и выбор — только у рёбер
          ..hidden = kind != _LineKind.edge || st.hidden == null
              ? 0
              : _rgba(st.hidden!)
          ..width = thin ? st.smoothWidth : st.width
          ..selWidth = st.selectedWidth
          ..hiddenWidth = st.hiddenWidth
          ..dash = st.dash
          ..gap = st.gap;
      }
    }
    final cBytes = color == null ? 0 : colorW * colorH * 4;
    final iBytes = ids == null ? 0 : idW * idH * 4;
    final buf = _outBuf(cBytes + iBytes);
    final r = _render(
      v,
      d,
      draws.length,
      ld,
      lines.length,
      // линии на своих гранях не должны тонуть в них: ~2 px к зрителю
      2.0 / scale,
      colorW,
      colorH,
      color == null ? nullptr : buf,
      idW,
      idH,
      ids == null ? nullptr : (buf + cBytes).cast<Int32>(),
    );
    if (r != 0) return false;
    color?.setAll(0, buf.asTypedList(cBytes));
    ids?.setAll(0, (buf + cBytes).cast<Int32>().asTypedList(idW * idH));
    return true;
  }

  late final Pointer<_View> _scratchView = malloc<_View>();
  Pointer<_Draw> _draws = nullptr;
  int _drawCap = 0;
  Pointer<_LineDraw> _lineDraws = nullptr;
  int _lineCap = 0;

  Pointer<_Draw> _drawBuf(int n) {
    if (n > _drawCap) {
      if (_draws != nullptr) malloc.free(_draws);
      _drawCap = math.max(n, 64);
      _draws = malloc<_Draw>(_drawCap);
    }
    return _draws;
  }

  Pointer<_LineDraw> _lineBuf(int n) {
    if (n > _lineCap || _lineDraws == nullptr) {
      if (_lineDraws != nullptr) malloc.free(_lineDraws);
      _lineCap = math.max(n, 64);
      _lineDraws = malloc<_LineDraw>(_lineCap);
    }
    return _lineDraws;
  }

  /// Выходной буфер кадра (растёт, не сжимается).
  Pointer<Uint8> _out = nullptr;
  int _outCap = 0;

  Pointer<Uint8> _outBuf(int n) {
    if (n > _outCap) {
      if (_out != nullptr) malloc.free(_out);
      _outCap = n;
      _out = malloc<Uint8>(n);
    }
    return _out;
  }
}

/// Как рисовать рёбра в картинке граней (цвета и толщины — как у вида).
class GpuEdgeStyle {
  const GpuEdgeStyle({
    required this.color,
    required this.selected,
    this.hidden,
    this.smooth,
    this.smoothWidth = 1.2,
    this.width = 2.4,
    this.selectedWidth = 3.5,
    this.hiddenWidth = 1.2,
    this.dash = 5,
    this.gap = 4,
    this.contours = true,
  }) : selectedOnly = false;

  /// Режим «Без рёбер»: только выбранные, остальные прозрачны.
  const GpuEdgeStyle.onlySelected(this.selected)
    : selectedOnly = true,
      color = const Color(0x00000000),
      hidden = null,
      smooth = null,
      smoothWidth = 1.2,
      width = 2.4,
      selectedWidth = 3.5,
      hiddenWidth = 1.2,
      dash = 5,
      gap = 4,
      contours = false;

  final bool selectedOnly;

  /// Очерк гладких граней и границы скруглений. Их поиск по новой сетке
  /// дольше самого кадра: пока двигают разрез, обходимся рёбрами.
  final bool contours;
  final Color color;
  final Color selected;

  /// Невидимые рёбра пунктиром; null — не рисовать.
  final Color? hidden;

  /// Границы скруглений (гладкие стыки граней); null — не рисовать.
  final Color? smooth;
  final double smoothWidth;
  final double width, selectedWidth, hiddenWidth, dash, gap;

  @override
  bool operator ==(Object other) =>
      other is GpuEdgeStyle &&
      other.selectedOnly == selectedOnly &&
      other.color == color &&
      other.selected == selected &&
      other.hidden == hidden &&
      other.smooth == smooth &&
      other.smoothWidth == smoothWidth &&
      other.width == width &&
      other.contours == contours;

  @override
  int get hashCode => Object.hash(color, selected, hidden, smooth, width);
}

enum _LineKind { edge, silhouette, smooth }

class _GpuMesh {
  _GpuMesh(this.handle);
  final int handle;
  final List<double> center = [0, 0, 0];
  double radius = 0;
  String selKey = '';
}

class _GpuLines {
  _GpuLines(this.handle, this.n);
  final int handle;
  final int n;
  String selKey = '';
}

/// Мир → экран как у Camera.project: строки sx, sy, глубина (по 4 числа).
List<double> gpuViewMatrix({
  required double yaw,
  required double pitch,
  required double scale,
  required List<double> target,
  required Offset pan,
  required Offset center,
}) {
  final cy = math.cos(yaw), sy = math.sin(yaw);
  final cp = math.cos(pitch), sp = math.sin(pitch);
  // коэффициенты при (x−tx, y−ty, z−tz) и свободный член
  final rows = [
    [scale * cy, -scale * sy, 0.0, center.dx + pan.dx],
    [-scale * sy * sp, -scale * cy * sp, -scale * cp, center.dy + pan.dy],
    [-sy * cp, -cy * cp, sp, 0.0],
  ];
  final out = <double>[];
  for (final r in rows) {
    out
      ..add(r[0])
      ..add(r[1])
      ..add(r[2])
      ..add(r[3] - r[0] * target[0] - r[1] * target[1] - r[2] * target[2]);
  }
  return out;
}

final class _View extends Struct {
  @Array(12)
  external Array<Float> m;
  @Float()
  external double depthMin;
  @Float()
  external double depthMax;
  @Float()
  external double width;
  @Float()
  external double height;
  @Array(3)
  external Array<Float> viewDir;
  @Float()
  external double idCell;
  @Uint32()
  external int fill;
  @Uint32()
  external int sel;
  @Int32()
  external int flat;
}

final class _Draw extends Struct {
  @Int32()
  external int mesh;
  @Int32()
  external int idBase;
  @Uint32()
  external int color;
}

final class _LineDraw extends Struct {
  @Int32()
  external int lines;
  @Uint32()
  external int color;
  @Uint32()
  external int sel;
  @Uint32()
  external int hidden;
  @Float()
  external double width;
  @Float()
  external double selWidth;
  @Float()
  external double hiddenWidth;
  @Float()
  external double dash;
  @Float()
  external double gap;
}
