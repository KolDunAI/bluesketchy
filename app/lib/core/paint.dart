import 'dart:typed_data';

import 'core_api.dart';

/// Что красит правило.
enum PaintKind { all, body, feature, face, height }

/// Правило покраски (bs_doc_paint_json, 0.30). Правила идут списком, более
/// поздние перекрывают ранние.
class PaintRule {
  const PaintRule.all(this.rgb) : kind = PaintKind.all, ref = null, feature = null, from = null, to = null, fromRef = null, toRef = null, fromSide = null, toSide = null, distance = null, used = true, fromValue = null, toValue = null, error = null;
  const PaintRule.body(this.ref, this.rgb) : kind = PaintKind.body, feature = null, from = null, to = null, fromRef = null, toRef = null, fromSide = null, toSide = null, distance = null, used = true, fromValue = null, toValue = null, error = null;
  const PaintRule.feature(this.feature, this.rgb) : kind = PaintKind.feature, ref = null, from = null, to = null, fromRef = null, toRef = null, fromSide = null, toSide = null, distance = null, used = true, fromValue = null, toValue = null, error = null;
  const PaintRule.face(this.ref, this.rgb) : kind = PaintKind.face, feature = null, from = null, to = null, fromRef = null, toRef = null, fromSide = null, toSide = null, distance = null, used = true, fromValue = null, toValue = null, error = null;

  /// Всё между высотами по оси Z; пустая граница — без предела.
  /// С [fromRef] и [toRef] (0.31) граница следует за объектом, гранью, ребром
  /// или точкой, а [from] и [to] — отступ от неё вверх. Сторона
  /// `bottom`/`top` — низ или верх выбранного, null — захватить его целиком.
  /// [distance] вместо «до» — расстояние от начала, вниз со знаком минус.
  const PaintRule.height(this.from, this.to, this.rgb, {this.fromRef, this.toRef, this.fromSide, this.toSide, this.distance}) : kind = PaintKind.height, ref = null, feature = null, used = true, fromValue = null, toValue = null, error = null;

  PaintRule.fromJson(Map<String, Object?> j)
      : kind = PaintKind.values.asNameMap()[j['kind']] ?? PaintKind.all,
        rgb = j['color'] is String ? parseHex(j['color'] as String) : null,
        ref = j['ref'] as String?,
        feature = (j['feature'] as num?)?.toInt(),
        from = j['from'] as String?,
        to = j['to'] as String?,
        fromRef = j['from_ref'] as String?,
        toRef = j['to_ref'] as String?,
        fromSide = j['from_side'] as String?,
        toSide = j['to_side'] as String?,
        distance = j['distance'] as String?,
        used = j['used'] != false,
        fromValue = (j['from_value'] as num?)?.toDouble(),
        toValue = (j['to_value'] as num?)?.toDouble(),
        error = j['error'] as String?;

  final PaintKind kind;

  /// 0xRRGGBB; null — вернуть цвет материала.
  final int? rgb;
  final String? ref;
  final int? feature;
  final String? from, to;
  final String? fromRef, toRef, fromSide, toSide, distance;

  /// Что-то красит сейчас. false — грань или операция пропала.
  final bool used;
  final double? fromValue, toValue;
  final String? error;

  static int? parseHex(String s) {
    final t = s.trim().replaceFirst('#', '');
    return RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(t) ? int.parse(t, radix: 16) : null;
  }

  static String hex(int rgb) => '#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';

  Map<String, Object?> toJson() => {
        'kind': kind.name,
        'color': rgb == null ? null : hex(rgb!),
        if (ref != null) 'ref': ref,
        if (feature != null) 'feature': feature,
        if (kind == PaintKind.height) ...{
          'from': from,
          'to': to,
          'from_ref': ?fromRef,
          'to_ref': ?toRef,
          'from_side': ?fromSide,
          'to_side': ?toSide,
          'distance': ?distance,
        },
      };

  PaintRule withColor(int? c) => PaintRule.fromJson({...toJson(), 'color': c == null ? null : hex(c)});

  bool sameTarget(PaintRule o) =>
      kind == o.kind && ref == o.ref && feature == o.feature && from == o.from && to == o.to &&
      fromRef == o.fromRef && toRef == o.toRef && fromSide == o.fromSide && toSide == o.toSide && distance == o.distance;

  int? get bodyId => ref == null ? null : int.tryParse(RegExp(r'^\w+:(\d+)').firstMatch(ref!)?.group(1) ?? '');

  /// Полностью закрыто более поздним правилом [o].
  bool coveredBy(PaintRule o) =>
      o.kind == PaintKind.all ||
      sameTarget(o) ||
      (o.kind == PaintKind.body && kind == PaintKind.face && bodyId == o.bodyId);
}

/// Добавить правила поверх [rules]; закрытые ими убираются.
List<PaintRule> paintOver(List<PaintRule> rules, List<PaintRule> added) {
  final out = [...rules];
  for (final r in added) {
    out.removeWhere((x) => x.coveredBy(r));
    // «Цвет материала» на всё — то же, что пустой список.
    if (r.kind != PaintKind.all || r.rgb != null) out.add(r);
  }
  return out;
}

/// Смена материала: с высоты [z] печатают цветом [rgba].
class MaterialChange {
  const MaterialChange(this.z, this.rgba);
  final double z;
  final int rgba;
}

/// Сколько раз принтер сменит материал при печати слоями снизу вверх.
class PrintPlan {
  const PrintPlan(this.colors, this.changes, this.mixedLayers, this.layers);

  /// Цвета (0xRRGGBBAA) в порядке появления.
  final List<int> colors;

  /// Без первого цвета, с которого печать начинается.
  final List<MaterialChange> changes;

  /// Слоёв, где больше одного цвета: в них смены на каждом слое.
  final int mixedLayers;
  final int layers;

  static PrintPlan of(List<BodyMesh> bodies, {double layer = 0.2}) {
    var z0 = double.infinity, z1 = -double.infinity;
    for (final b in bodies) {
      if (b.flags & (BodyFlags.preview | BodyFlags.previewCut) != 0) continue;
      if (b.bboxMin[2] < z0) z0 = b.bboxMin[2];
      if (b.bboxMax[2] > z1) z1 = b.bboxMax[2];
    }
    if (!(z1 > z0) || !(layer > 0)) return const PrintPlan([], [], 0, 0);
    final n = ((z1 - z0) / layer - 1e-4).ceil().clamp(1, 20000);
    final step = n == 20000 ? (z1 - z0) / n : layer;
    // На каждый цвет — разностный массив: в каких слоях он есть.
    final seen = <int, Int32List>{};
    for (final b in bodies) {
      if (b.flags & (BodyFlags.preview | BodyFlags.previewCut) != 0) continue;
      final p = b.positions, c = b.triColor;
      for (var t = 0; t < b.nTriangles; t++) {
        final i = b.indices[t * 3] * 3, j = b.indices[t * 3 + 1] * 3, k = b.indices[t * 3 + 2] * 3;
        final a = p[i + 2], d = p[j + 2], e = p[k + 2];
        var lo = a < d ? a : d, hi = a > d ? a : d;
        if (e < lo) lo = e;
        if (e > hi) hi = e;
        int from, to;
        if (hi - lo < 1e-4) {
          // Плоская грань: верх печатает слой под ней, низ — слой над ней.
          final nz = (p[j] - p[i]) * (p[k + 1] - p[i + 1]) - (p[j + 1] - p[i + 1]) * (p[k] - p[i]);
          final l = (lo - z0) / step;
          from = to = nz > 0 ? (l - 1e-3).floor() : (l + 1e-3).floor();
        } else {
          // Слои, чья середина внутри треугольника.
          from = ((lo - z0) / step - 0.5 + 1e-6).ceil();
          to = ((hi - z0) / step - 0.5 - 1e-6).floor();
          if (to < from) continue;
        }
        from = from.clamp(0, n - 1);
        to = to.clamp(0, n - 1);
        final color = c != null && c[t] != 0 ? c[t] : b.colorRgba;
        final m = seen[color] ??= Int32List(n + 1);
        m[from]++;
        m[to + 1]--;
      }
    }
    final layers = List.generate(n, (_) => <int>[]);
    seen.forEach((color, m) {
      var s = 0;
      for (var l = 0; l < n; l++) {
        s += m[l];
        if (s > 0) layers[l].add(color);
      }
    });
    final colors = <int>[], changes = <MaterialChange>[];
    var mixed = 0;
    int? now;
    for (var l = 0; l < n; l++) {
      final here = [...layers[l]];
      if (here.isEmpty) continue;
      if (here.length > 1) mixed++;
      // Начать с заправленного, закончить нужным следующему слою.
      final next = l + 1 < n ? layers[l + 1] : const <int>[];
      here.sort((a, b) => (a == now ? 0 : next.contains(a) ? 2 : 1) - (b == now ? 0 : next.contains(b) ? 2 : 1));
      for (final c in here) {
        if (!colors.contains(c)) colors.add(c);
        if (now != null && c != now) changes.add(MaterialChange(z0 + l * step, c));
        now = c;
      }
    }
    return PrintPlan(colors, changes, mixed, n);
  }
}
