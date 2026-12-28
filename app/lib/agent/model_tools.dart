/// Инструменты агента для открытой модели (MCP «bluesketch»). Те же
/// возможности, что у отдельного сервера mcp/bluesketch_mcp.py, но без
/// файла: правки идут в живой документ и видны сразу.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import '../core/core_api.dart';
import '../picture/picture_file.dart';
import 'agent_mistakes.dart';
import 'mcp_server.dart';
import 'model_check.dart';
import 'model_guide.dart';
import 'model_render.dart';

const _notesEntry = 'ui/ai_notes.md';
const _planEntry = 'ui/ai_plan.json';

/// Вместо пути к файлу: картинка, приложенная в чате.
const kAttachedPicture = 'attached';

/// Где лежит модель и что сделать вокруг правок.
abstract class ModelToolHost {
  /// Открытая модель или null, если проект закрыт.
  CoreDocument? get doc;
  bool get has3d;
  Stream<CoreEvent> get events;

  /// Закончить правку чертежа; бросить [StateError], если пользователь
  /// сейчас занят операцией.
  void beforeEdit();
  void afterEdit();

  /// Папка для файлов, которые агент сохраняет (STL).
  Future<String> outputDir();
  BlueSketchCore get core;

  /// Файл картинки; вне папки агента — с разрешения пользователя.
  /// [kAttachedPicture] вместо пути — последняя картинка из разговора.
  Future<Uint8List> readPicture(String path);
}

String agentErrorText(Object e) => switch (e) {
  CoreException() =>
    '${e.message}${e.items.isEmpty ? '' : '\nподробности: ${jsonEncode(e.items)}'}${e.pos == null ? '' : '\nпозиция в выражении: ${e.pos}'}',
  StateError() => e.message,
  ArgumentError() => '${e.message}',
  FormatException() => e.message,
  _ => '$e',
};

double _r(double v, [int n = 3]) => v.isFinite ? double.parse(v.toStringAsFixed(n)) : 0;
List<double> _rl(List<double> v, [int n = 3]) => [for (final x in v) _r(x, n)];
String _f(double v) {
  final s = v.toStringAsFixed(4).replaceFirst(RegExp(r'\.?0+$'), '');
  return s == '-0' ? '0' : s;
}

double _deg(double r) => r * 180 / math.pi;
double _rad(Object? d) => (d as num).toDouble() * math.pi / 180;
Never _bad(String m) => throw ArgumentError(m);

Map<String, Object?> _map(Object? v, String what) =>
    v is Map ? v.cast<String, Object?>() : _bad('$what: ожидается объект');
List<Object?> _list(Object? v, String what) => v is List ? v : _bad('$what: ожидается список');
int _int(Object? v, String what) => switch (v) {
  num() => v.toInt(),
  String() => int.tryParse(v) ?? _bad('$what: ожидается целое число'),
  _ => _bad('$what: ожидается целое число'),
};

class ModelTools {
  ModelTools(this.host, {AgentMistakes? mistakes}) : mistakes = mistakes ?? AgentMistakes.memory();
  final ModelToolHost host;
  final AgentMistakes mistakes;

  CoreDocument get _doc => host.doc ?? (throw StateError('Проект закрыт: откройте модель в BlueSketch'));

  /// Дождаться конца пересчёта (не больше двух минут).
  Future<void> _computed(CoreDocument d) async {
    final end = DateTime.now().add(const Duration(minutes: 2));
    var step = 8;
    while (d.timeline().computing) {
      if (DateTime.now().isAfter(end)) throw StateError('Модель считается дольше двух минут');
      await Future<void>.delayed(Duration(milliseconds: step));
      step = math.min(step * 2, 120);
      if (!identical(host.doc, d)) throw StateError('Проект закрыт');
    }
  }

  Future<T> _withScene<T>(CoreDocument d, FutureOr<T> Function(Scene s) fn) async {
    final s = d.acquireScene();
    try {
      return await fn(s);
    } finally {
      s.release();
    }
  }

  /// Правка документа одним шагом отмены.
  T _edit<T>(String label, T Function(CoreDocument d) fn, {bool group = false}) {
    host.beforeEdit();
    final d = _doc;
    if (group) d.beginGroup(label);
    try {
      return fn(d);
    } finally {
      if (group) d.endGroup();
      host.afterEdit();
    }
  }

  // ---- описание -----------------------------------------------------------

  Map<String, Object?> _feature(FeatureInfo f) => {
    'id': f.id,
    'name': f.name,
    'type': f.type.wire,
    'status': f.status.wire,
    'message': ?f.message,
    if (f.hidden) 'hidden': true,
    if (f.refsBroken > 0) 'refs_broken': f.refsBroken,
    if (f.projectionsBroken > 0) 'projections_broken': f.projectionsBroken,
    if (f.bodies.isNotEmpty) 'bodies': f.bodies,
  };

  List<Map<String, Object?>> _problems(CoreDocument d) => [
    for (final f in d.timeline().features)
      if (f.status == FeatureStatus.error || f.status == FeatureStatus.warning) _feature(f),
  ];

  static Object? _compact(Object? p) {
    if (p is Map) {
      if (p.containsKey('expr') && p.containsKey('display') && p.containsKey('value')) {
        final e = '${p['expr']}', d = '${p['display']}';
        return '$e${e.replaceAll(' ', '') == d.replaceAll(' ', '') ? '' : ' (= $d)'}'
            '${p['error'] == null ? '' : ' [ошибка: ${p['error']}]'}';
      }
      return {for (final e in p.entries) '${e.key}': _compact(e.value)};
    }
    return p is List ? [for (final x in p) _compact(x)] : p;
  }

  static List<Map<String, Object?>> _bodies(Scene s) => [
    for (var i = 0; i < s.bodies.length; i++)
      () {
        final b = s.bodies[i];
        final p = b.positions, q = b.indices;
        var vol = 0.0, area = 0.0;
        for (var t = 0; t + 2 < q.length; t += 3) {
          final i = q[t] * 3, j = q[t + 1] * 3, k = q[t + 2] * 3;
          final ux = p[j] - p[i], uy = p[j + 1] - p[i + 1], uz = p[j + 2] - p[i + 2];
          final vx = p[k] - p[i], vy = p[k + 1] - p[i + 1], vz = p[k + 2] - p[i + 2];
          final nx = uy * vz - uz * vy, ny = uz * vx - ux * vz, nz = ux * vy - uy * vx;
          vol += (p[i] * nx + p[i + 1] * ny + p[i + 2] * nz) / 6;
          area += math.sqrt(nx * nx + ny * ny + nz * nz) / 2;
        }
        return {
          'body': s.bodyRef(i),
          if (b.flags & BodyFlags.visible == 0) 'hidden': true,
          if (b.flags & BodyFlags.support != 0) 'print_support': true,
          'size_xyz': _rl([for (var k = 0; k < 3; k++) b.bboxMax[k] - b.bboxMin[k]]),
          'bbox_min': _rl(b.bboxMin),
          'bbox_max': _rl(b.bboxMax),
          'volume_mm3': _r(vol.abs(), 2),
          'area_mm2': _r(area, 2),
          'faces': b.nFaces,
          'edges': b.nEdges,
        };
      }(),
  ];

  static List<Map<String, Object?>> _profiles(List<SkProfile> ps) => [
    // у картинки областей сотни: одной ссылкой на весь её материал
    for (final k in {for (final p in ps) if (p.picture != 0) (p.id.split('/').first, p.picture)})
      {
        'id': '${k.$1}/picture:${k.$2}',
        'area': _r(ps.where((p) => p.picture == k.$2 && p.material).fold(0, (a, p) => a + p.area)),
        'parts': ps.where((p) => p.picture == k.$2 && p.material).length,
      },
    for (final p in ps)
      if (p.picture == 0)
      {
        'id': p.id,
        'area': _r(p.area),
        if (p.outer.isNotEmpty)
          'bbox': _rl([
            p.outer.map((q) => q.x).reduce(math.min),
            p.outer.map((q) => q.y).reduce(math.min),
            p.outer.map((q) => q.x).reduce(math.max),
            p.outer.map((q) => q.y).reduce(math.max),
          ]),
        'holes': p.holes.length,
      },
  ];

  static Map<String, Object?> _sketch(SkSnapshot snap, List<SkDimensionText> dims, {int cap = 400}) {
    final dm = {for (final d in dims) d.id: d};
    final ents = <String>[], cons = <String>[];
    final picture = snap.entities.where((e) => e.picture && e.isCurve).length;
    if (picture > 0) ents.add('контуры картинок: линий и дуг $picture, двигаются только целиком');
    for (final e in snap.entities) {
      if (e.id < 0 || e.picture) continue;
      final g = e.g;
      if (e.type == SkEntityType.point && (e.merged || e.dependent)) continue;
      String p(int k) => k < e.pts.length ? 'p${e.pts[k]}' : 'p?';
      final geo = switch (e.type) {
        SkEntityType.point => '(${_f(g[0])}, ${_f(g[1])})',
        SkEntityType.line =>
          '(${_f(g[0])}, ${_f(g[1])}) → (${_f(g[2])}, ${_f(g[3])}), длина ${_f((e.p1 - e.p0).length)}; точки ${p(0)}, ${p(1)}',
        SkEntityType.circle => 'центр (${_f(g[0])}, ${_f(g[1])}) ${p(0)}, R ${_f(g[2])}',
        SkEntityType.arc =>
          'центр (${_f(g[0])}, ${_f(g[1])}) ${p(0)}, R ${_f(g[2])}, ${_f(_deg(g[3]))}° → ${_f(_deg(g[4]))}°; концы ${p(1)}, ${p(2)}',
        SkEntityType.ellipse || SkEntityType.ellipseArc =>
          'центр (${_f(g[0])}, ${_f(g[1])}), a ${_f(g[2])}, b ${_f(g[3])}, поворот ${_f(_deg(g[4]))}°',
        SkEntityType.spline => 'концы ${p(0)}, ${p(1)}',
      };
      ents.add(
        '#${e.id} ${e.type.name}: $geo [${[if (e.construction) 'вспомогательная', if (e.external) 'проекция модели', if (e.conflict) 'КОНФЛИКТ', e.fullyConstrained ? 'определена' : 'свободна'].join(', ')}]',
      );
    }
    for (final c in snap.constraints) {
      final refs = [
        for (final r in c.refs) const {-1: 'origin', -2: 'h_axis', -3: 'v_axis'}[r] ?? '#$r',
      ].join(', ');
      final d = dm[c.id];
      final flags = [
        if (c.conflict) 'КОНФЛИКТ',
        if (c.flags & SkConstraintFlags.redundant != 0) 'избыточно',
        if (c.flags & SkConstraintFlags.auto != 0) 'авто',
        if (c.type.isDimension && !c.driving) 'справочный',
      ];
      cons.add(
        'c${c.id} ${c.type.name}($refs)${d == null ? '' : ' ${d.name} = ${d.expr}${d.display == d.expr ? '' : ' (= ${d.display})'}'}'
        '${flags.isEmpty ? '' : ' [${flags.join(', ')}]'}',
      );
    }
    return {
      'solve': snap.solveStatus.name,
      'dof': snap.dof,
      'entities': ents.take(cap).toList(),
      'constraints': cons.take(cap).toList(),
      if (ents.length > cap || cons.length > cap) 'truncated': 'всего кривых ${ents.length}, ограничений ${cons.length}',
    };
  }

  Future<McpResult> _describe(Map<String, Object?> a) async {
    final d = _doc;
    final detail = '${a['detail'] ?? 'normal'}';
    await _computed(d);
    final tl = d.timeline();
    final params = d.params();
    final notes = d.getEntry(_notesEntry);
    final u = d.undoState();
    return McpResult({
      'name': d.name,
      'units': d.units,
      '3d_available': host.has3d,
      'rollback': tl.rollback,
      if (notes != null) 'notes': utf8.decode(notes, allowMalformed: true),
      if (_plan(d) case final p when p.isNotEmpty) 'plan': p,
      'parameters': [
        for (final p in params)
          if (p.kind == ParamKind.user)
            '${p.name} = ${p.expr}${p.display == p.expr ? '' : ' (= ${p.display})'}${p.comment.isEmpty ? '' : '  «${p.comment}»'}${p.used ? '' : '  [не используется]'}',
      ],
      if (detail == 'full')
        'other_parameters': [
          for (final p in params)
            if (p.kind != ParamKind.user) '${p.name} = ${p.expr} → ${p.display} (${p.kind.name}, операция #${p.owner})',
        ],
      if (host.has3d && d.paint().isNotEmpty) 'paint': [for (final r in d.paint()) r.toJson()],
      'features': [
        for (final f in tl.features)
          {
            ..._feature(f),
            if (detail != 'summary') ...{
              'params': _tryOr(() => _compact(d.getFeature(f.id)['params'])),
              if (f.type == FeatureType.sketch) ...{
                'sketch': _tryOr(
                  () => _sketch(d.sketchSnapshot(f.id), d.sketchDimensions(f.id), cap: detail == 'full' ? 400 : 60),
                ),
                'profiles': _tryOr(() => _profiles(d.sketchProfiles(f.id))),
              },
            },
          },
      ],
      if (host.has3d)
        ...await _withScene(
          d,
          (s) => {
            'bodies': _bodies(s),
            if (s.lights.isNotEmpty)
              'lights': [
                for (final l in s.lights)
                  {
                    'id': l.id,
                    'kind': l.kind,
                    'on': l.on,
                    'position': [for (final v in l.position) (v * 1000).round() / 1000],
                    'direction': [for (final v in l.direction) (v * 1000).round() / 1000],
                    'lumens': l.lumens,
                    if (l.body != 0) 'body': 'body:${l.body}',
                  },
              ],
            'datums': [
              for (final x in s.datums)
                if (!x.ref.startsWith('origin'))
                  {'ref': x.ref, 'type': const {1: 'plane', 2: 'axis', 3: 'point'}[x.type], 'origin': _rl(x.origin)},
            ],
          },
        ),
      'undo': {'can_undo': u.canUndo, 'undo_label': u.undoLabel, 'can_redo': u.canRedo},
    });
  }

  static Object? _tryOr(Object? Function() fn) {
    try {
      return fn();
    } on Object catch (e) {
      return 'ошибка: ${agentErrorText(e)}';
    }
  }

  void _need3d() {
    if (!host.has3d) throw StateError('3D-модуль ядра недоступен: работают только чертежи');
  }

  Future<McpResult> _render(Map<String, Object?> a) async {
    _need3d();
    final d = _doc;
    await _computed(d);
    final v = a['views'];
    final views = v is List && v.isNotEmpty ? v : [v is String || v is Map ? v : 'iso'];
    final hl = a['highlight'];
    return _withScene(d, (s) async {
      final imgs = <List<int>>[], legends = <Object?>[];
      for (final view in views.take(4)) {
        if (a['light'] == true) {
          final (png, leg) = await renderLitPng(
            s,
            view,
            width: _int(a['width'] ?? 900, 'width'),
            height: _int(a['height'] ?? 680, 'height'),
          );
          imgs.add(png);
          legends.add(leg);
          continue;
        }
        final (png, leg) = await renderModelPng(
          s,
          view,
          width: _int(a['width'] ?? 900, 'width'),
          height: _int(a['height'] ?? 680, 'height'),
          labels: '${a['labels'] ?? 'bodies'}',
          hidden: a['hidden_edges'] != false,
          sketches: a['sketches'] != false,
          highlight: {if (hl is List) for (final x in hl) '$x'},
        );
        imgs.add(png);
        legends.add(leg);
      }
      final bad = _problems(d);
      return McpResult({
        'legend': legends.length == 1 ? legends.first : legends,
        'bodies': _bodies(s),
        if (bad.isNotEmpty) 'problems': bad,
      }, images: imgs);
    });
  }

  Future<McpResult> _shadow(Map<String, Object?> a) async {
    _need3d();
    final d = _doc;
    await _computed(d);
    final lights = await _withScene(d, (s) async => s.lights);
    final id = a['light'] == null ? null : _int(a['light'], 'light');
    final l = lights.where((l) => id == null ? l.on : l.id == id).firstOrNull;
    if (l == null) {
      _bad(id == null ? 'нет включённых источников света: add_feature("light", …)' : 'нет источника света #$id');
    }
    if (!l.on) _bad('источник света #${l.id} выключен');
    final rect = a['rect'];
    if (rect != null && !(rect is List && rect.length == 4 && rect.every((x) => x is num))) {
      _bad('rect: нужны четыре числа [u0, v0, u1, v1] в мм');
    }
    final m = await d.computeShadow({
      'lights': [l.id],
      'screen': {'origin': l.screen.origin, 'x': l.screen.x, 'y': l.screen.y},
      'rect': ?rect,
      'pixels': _int(a['pixels'] ?? 700, 'pixels').clamp(64, 1600),
      'outline_pixels': 2048,
    });
    final du = (m.rect[2] - m.rect[0]) / m.w, dv = (m.rect[3] - m.rect[1]) / m.h;
    // граница мягкой тени — там, где закрыта половина света
    var half = 0, full = 0, soft = 0;
    var x0 = m.w, y0 = m.h, x1 = -1, y1 = -1;
    for (var i = 0; i < m.w * m.h; i++) {
      final s = m.shade(i);
      if (s > 0.98) {
        full++;
      } else if (s > 0.02) {
        soft++;
      }
      if (s < 0.5) continue;
      half++;
      x0 = math.min(x0, i % m.w);
      x1 = math.max(x1, i % m.w);
      y0 = math.min(y0, i ~/ m.w);
      y1 = math.max(y1, i ~/ m.w);
    }
    double r(double v) => (v * 100).round() / 100;
    final regions = m.outlines.isEmpty ? const <Object?>[] : m.outlines.first['regions'] as List;
    return McpResult({
      'light': l.id,
      'screen': {'origin': m.plane.origin, 'x': m.plane.x, 'y': m.plane.y},
      'rect_mm': [for (final v in m.rect) r(v)],
      'shadow_mm': half == 0
          ? null
          : [r(m.rect[0] + x0 * du), r(m.rect[1] + y0 * dv), r(m.rect[0] + (x1 + 1) * du), r(m.rect[1] + (y1 + 1) * dv)],
      'shadow_area_mm2': r(half * du * dv),
      'full_shadow_area_mm2': r(full * du * dv),
      'soft_edge_area_mm2': r(soft * du * dv),
      'point_light_outline': {
        'regions': regions.length,
        'holes': [for (final g in regions) ((g as Map)['holes'] as List).length].fold<int>(0, (a, b) => a + b),
      },
      'max_lux': m.lux.isEmpty ? 0 : r(m.lux.reduce(math.max)),
    }, images: [await renderShadowPng(m)]);
  }

  Future<List<int>> _sketchPng(CoreDocument d, int id, Map<String, Object?> a) => renderSketchPng(
    d.sketchSnapshot(id),
    d.sketchProfiles(id),
    d.sketchDimensions(id),
    refs: a['model_refs'] == true && host.has3d ? d.sketchRefs(id) : SketchRefs.empty,
    title: '${d.timeline().features.where((f) => f.id == id).firstOrNull?.name ?? ''} (#$id)',
    labels: '${a['labels'] ?? 'curves'}',
    width: _int(a['width'] ?? 900, 'width'),
    height: _int(a['height'] ?? 680, 'height'),
  );

  Future<McpResult> _renderSketch(Map<String, Object?> a) async {
    final d = _doc;
    final id = _int(a['sketch_id'], 'sketch_id');
    await _computed(d);
    return McpResult({
      'sketch': _sketch(d.sketchSnapshot(id), d.sketchDimensions(id)),
      'profiles': _profiles(d.sketchProfiles(id)),
    }, images: [await _sketchPng(d, id, a)]);
  }

  Future<McpResult> _geometry(Map<String, Object?> a) async {
    _need3d();
    final d = _doc;
    await _computed(d);
    final kinds = {for (final k in (a['kinds'] as List? ?? const ['faces', 'edges'])) '$k'};
    final cap = _int(a['limit'] ?? 300, 'limit');
    return _withScene(d, (s) {
      final out = <Object?>[];
      for (var bi = 0; bi < s.bodies.length; bi++) {
        final b = s.bodies[bi];
        if (a['body'] != null && b.bodyId != _int(a['body'], 'body')) continue;
        final item = <String, Object?>{'body': s.bodyRef(bi)};
        final p = b.positions, q = b.indices;
        if (kinds.contains('faces')) {
          final acc = [for (var f = 0; f < b.nFaces; f++) [0.0, 0.0, 0.0, 0.0]];
          for (var t = 0; t < b.nTriangles; t++) {
            final i = q[3 * t] * 3, j = q[3 * t + 1] * 3, k = q[3 * t + 2] * 3;
            final ux = p[j] - p[i], uy = p[j + 1] - p[i + 1], uz = p[j + 2] - p[i + 2];
            final vx = p[k] - p[i], vy = p[k + 1] - p[i + 1], vz = p[k + 2] - p[i + 2];
            final nx = uy * vz - uz * vy, ny = uz * vx - ux * vz, nz = ux * vy - uy * vx;
            final ar = math.sqrt(nx * nx + ny * ny + nz * nz) / 2;
            final m = acc[b.triFace[t]];
            m[0] += ar;
            for (var c = 0; c < 3; c++) {
              m[c + 1] += ar * (p[i + c] + p[j + c] + p[k + c]) / 3;
            }
          }
          item['faces'] = [
            for (var f = 0; f < math.min(b.nFaces, cap); f++)
              () {
                final info = s.faceInfo(bi, f);
                final m = acc[f];
                return {
                  'ref': s.faceRef(bi, f),
                  'type': info.type,
                  if (info.normal != null) 'normal': _rl(info.normal!, 4),
                  'area': _r(info.area),
                  if (m[0] > 0) 'center': _rl([m[1] / m[0], m[2] / m[0], m[3] / m[0]]),
                };
              }(),
          ];
          if (b.nFaces > cap) item['faces_total'] = b.nFaces;
        }
        if (kinds.contains('edges')) {
          final segs = <int, List<int>>{};
          for (var k = 0; k < b.segEdge.length; k++) {
            (segs[b.segEdge[k]] ??= []).add(6 * k);
          }
          final e = b.edgePositions;
          List<double> at(int o) => [e[o], e[o + 1], e[o + 2]];
          double dist(List<double> x, List<double> y) => math.sqrt(
            math.pow(x[0] - y[0], 2) + math.pow(x[1] - y[1], 2) + math.pow(x[2] - y[2], 2),
          );
          item['edges'] = [
            for (var k = 0; k < math.min(b.nEdges, cap); k++)
              () {
                final ss = segs[k];
                if (ss == null) return {'ref': s.edgeRef(bi, k)};
                final len = ss.fold(0.0, (v, o) => v + dist(at(o), at(o + 3)));
                final from = at(ss.first), to = at(ss.last + 3);
                final chord = dist(from, to);
                final tol = 1e-4 * math.max(len, 1);
                return {
                  'ref': s.edgeRef(bi, k),
                  'kind': (chord - len).abs() < tol
                      ? 'line'
                      : chord < tol
                      ? 'closed'
                      : 'curve',
                  'length': _r(len),
                  'from': _rl(from),
                  'to': _rl(to),
                };
              }(),
          ];
          if (b.nEdges > cap) item['edges_total'] = b.nEdges;
        }
        if (kinds.contains('vertices')) {
          item['vertices'] = [
            for (final v in d.bodyVertices(b.bodyId).take(cap)) {'ref': v.ref, 'p': _rl(v.p)},
          ];
        }
        out.add(item);
      }
      return McpResult(out);
    });
  }

  // ---- правки -------------------------------------------------------------

  Future<McpResult> _after(
    CoreDocument d, {
    int? id,
    bool render = false,
    Map<String, Object?> extra = const {},
    Map<String, Object?> Function(Scene s)? check,
  }) async {
    await _computed(d);
    final me = d.timeline().features.where((f) => f.id == id).firstOrNull;
    final bad = _problems(d);
    final res = <String, Object?>{
      ...extra,
      if (me != null) 'feature': _feature(me),
      if (bad.isNotEmpty) 'problems': bad,
    };
    if (!host.has3d) return McpResult(res);
    return _withScene(d, (s) async {
      if (check != null) res['check'] = check(s);
      res['bodies'] = _bodies(s);
      if (!render) return McpResult(res);
      final view = id == null ? null : FeatureShape.of(s, id)?.view;
      final (png, _) = await renderModelPng(s, view ?? 'iso', width: 800, height: 600);
      return McpResult(res, images: [png]);
    });
  }

  // ---- план и проверка ----------------------------------------------------

  /// Операция, которая не прошла проверку: пока её не исправят, новые не
  /// добавляются. [before] — тела без неё.
  ({CoreDocument doc, int id, String? operation, BodiesState before, int? step, List<String> problems})? _failed;

  /// Детали, которые агент добавил в [_builtDoc], и просили ли уже план.
  CoreDocument? _builtDoc;
  final _built = <int>{};
  bool _planAsked = false;

  static List<Map<String, Object?>> _plan(CoreDocument d) {
    final raw = d.getEntry(_planEntry);
    if (raw == null) return const [];
    try {
      final j = jsonDecode(utf8.decode(raw));
      return j is List ? [for (final x in j) if (x is Map) x.cast<String, Object?>()] : const [];
    } on FormatException {
      return const [];
    }
  }

  void _savePlan(CoreDocument d, List<Map<String, Object?>> steps) {
    d.setEntry(_planEntry, Uint8List.fromList(utf8.encode(jsonEncode(steps))));
    host.afterEdit();
  }

  static String? _nextStep(List<Map<String, Object?>> plan) {
    final i = plan.indexWhere((s) => s['done'] != true);
    return i < 0 ? null : '${i + 1}. ${plan[i]['what']}';
  }

  static PlanBox _box(CoreDocument d, Map<String, Object?> step) {
    double mm(Object? v) => v is num ? v.toDouble() : d.evalExpr('$v', expected: ValueDim.length).value;
    return {
      for (final axis in const ['x', 'y', 'z'])
        if (step[axis] case final v?)
          axis: v is List && v.length == 2
              ? (math.min(mm(v[0]), mm(v[1])), math.max(mm(v[0]), mm(v[1])))
              : _bad('$axis: нужны две границы в мм, например [4, 4.6]'),
    };
  }

  Future<McpResult> _planTool(Map<String, Object?> a) async {
    final d = _doc;
    var plan = _plan(d);
    if (a['steps'] != null) {
      plan = [
        for (final (i, raw) in _list(a['steps'], 'steps').indexed)
          () {
            final m = _map(raw, 'steps[$i]');
            final what = '${m['what'] ?? ''}'.trim();
            if (what.isEmpty) _bad('steps[$i]: нужно what — какая деталь и её размеры');
            final step = {
              'what': what,
              for (final k in const ['x', 'y', 'z']) k: ?m[k],
              if (m['done'] == true) 'done': true,
            };
            _box(d, step);
            return step;
          }(),
      ];
      if (plan.isEmpty) _bad('steps: нужен хотя бы один шаг');
      _savePlan(d, plan);
    }
    if (a['done'] != null) {
      final n = _int(a['done'], 'done');
      if (n < 1 || n > plan.length) _bad('done: в плане шагов ${plan.length}');
      plan[n - 1]['done'] = true;
      _savePlan(d, plan);
    }
    if (plan.isEmpty) return const McpResult('(плана нет)');
    return McpResult({'steps': plan, 'next': _nextStep(plan) ?? 'все шаги сделаны: сверь модель с заданием'});
  }

  /// Можно ли добавлять объём: прошлая операция в порядке и есть план.
  Future<void> _mayBuild(CoreDocument d, FeatureType type, Map<String, Object?> a) async {
    final bad = _failed;
    if (bad != null) {
      final f = identical(bad.doc, d) ? d.timeline().features.where((f) => f.id == bad.id).firstOrNull : null;
      final gone = f == null || f.status == FeatureStatus.suppressed || f.status == FeatureStatus.rolledBack;
      final reason = '${a['accept_check'] ?? ''}'.trim();
      if (gone || reason.isNotEmpty) {
        _failed = null;
      } else {
        // могли поправить чертёж или параметр, а не саму операцию
        final now = await _withScene(d, (s) => _problemsOf(d, s, f, bad.operation, bad.before, bad.step));
        if (now.isEmpty) {
          _failed = null;
        } else {
          throw StateError(
            'Операция не добавлена: #${bad.id} «${f.name}» не прошла проверку: ${now.join('; ')}. Исправь её '
            '(update_feature, edit_sketch) или удали (feature_action delete). Если так задумано, повтори вызов с полем '
            'accept_check: почему это верно.',
          );
        }
      }
    }
    if (!kShapeFeatures.contains(type)) return;
    if (!identical(_builtDoc, d)) {
      _builtDoc = d;
      _built.clear();
      _planAsked = false;
    }
    if (_planAsked || _plan(d).isNotEmpty) return;
    // одну-две детали можно и без плана; просим один раз, чтобы не застрять
    if (d.timeline().features.where((f) => _built.contains(f.id)).length >= 2) {
      _planAsked = true;
      throw StateError(
        'Операция не добавлена: это уже третья деталь, а плана нет. Вызови plan со списком всех деталей, '
        'например {"steps": [{"what": "накладка 0.6 мм", "z": [4, 4.6]}]}, и повтори вызов с полем step.',
      );
    }
  }

  List<String> _problemsOf(CoreDocument d, Scene s, FeatureInfo f, String? operation, BodiesState before, int? step) {
    final c = checkFeature(s, f, before, fresh: true, operation: operation);
    return [...c.problems, ?_offPlan(d, c, step)];
  }

  static String? _offPlan(CoreDocument d, FeatureCheck c, int? step) {
    final plan = _plan(d);
    if (step == null || step < 1 || step > plan.length || c.shape == null) return null;
    return planMismatch(c.shape!, _box(d, plan[step - 1]));
  }

  /// Проверить операцию после правки; ответ уходит агенту в поле check.
  Map<String, Object?> _check(
    CoreDocument d,
    Scene s,
    int id,
    BodiesState before, {
    required bool fresh,
    String? operation,
    int? step,
    bool accepted = false,
  }) {
    final f = d.timeline().features.where((f) => f.id == id).firstOrNull;
    if (f == null) return const {'ok': true};
    final c = checkFeature(s, f, before, fresh: fresh, operation: operation);
    final problems = [...c.problems, ?_offPlan(d, c, step)];
    final was = _failed;
    final plan = _plan(d);
    if (problems.isEmpty || accepted) {
      if (was?.id == id) _failed = null;
      if (step != null && step >= 1 && step <= plan.length && plan[step - 1]['done'] != true) {
        plan[step - 1]['done'] = true;
        _savePlan(d, plan);
      }
    } else {
      _failed = (doc: d, id: id, operation: operation, before: before, step: step, problems: problems);
    }
    return {
      'ok': problems.isEmpty,
      if (problems.isNotEmpty) 'problems': problems,
      if (problems.isNotEmpty && !accepted) 'todo': 'Исправь #$id сейчас: пока проверка не пройдена, новые операции не добавляются',
      if (c.notes.isNotEmpty) 'notes': c.notes,
      'volume': c.changed,
      if (c.shape case final x?) 'place': {for (final (i, k) in const ['x', 'y', 'z'].indexed) k: _rl([x.min[i], x.max[i]])},
      if (plan.isNotEmpty) 'next_step': _nextStep(plan) ?? 'все шаги плана сделаны',
      if (problems.isEmpty && was?.id == id) 'lesson': _lesson,
    };
  }

  static const _lesson =
      'Исправлено. Если такой ошибки нет в списке частых, запиши её для других агентов: mistakes {problem, fix}';

  /// Сколько раз подряд инструмент ответил ошибкой.
  final _misses = <String, int>{};

  /// Агент нашёл выход не с первого раза — просим записать, какой.
  Future<McpResult> Function(Map<String, Object?>) _learning(
    String tool,
    Future<McpResult> Function(Map<String, Object?>) run,
  ) => (a) async {
    try {
      final r = await run(a);
      final misses = _misses.remove(tool) ?? 0;
      final data = r.data;
      if (misses < 2 || data is! Map<String, Object?>) return r;
      return McpResult({...data, 'lesson': _lesson}, images: r.images);
    } on Object {
      _misses.update(tool, (n) => n + 1, ifAbsent: () => 1);
      rethrow;
    }
  };

  Future<McpResult> _mistakes(Map<String, Object?> a) async {
    final p = a['problem'], f = a['fix'];
    if (p == null && f == null) {
      await mistakes.load();
      return McpResult({
        'mistakes': [
          for (final m in mistakes.all) {'problem': m.problem, 'fix': m.fix, if (!m.builtin) 'count': m.count},
        ],
      });
    }
    if (p == null || f == null) _bad('нужны оба поля: problem и fix');
    final r = await mistakes.add('$p', '$f');
    return McpResult(r.added ? 'Записано, другие агенты это увидят' : 'Такая запись уже есть: ${r.item.problem}. ${r.item.fix}');
  }

  FeatureType _type(Object? t) =>
      FeatureType.values.where((v) => v.wire == t).firstOrNull ??
      _bad('нет операции "$t"; есть: ${FeatureType.values.map((v) => v.wire).join(', ')}');

  Future<McpResult> _add(Map<String, Object?> a) async {
    final type = _type(a['type']);
    final params = _map(a['params'], 'params');
    final step = a['step'] == null ? null : _int(a['step'], 'step');
    final solid = host.has3d && kSolidFeatures.contains(type);
    var before = const <int, BodyMeasure>{};
    if (solid) {
      final d = _doc;
      if (step != null && (step < 1 || step > _plan(d).length)) _bad('step: в плане шагов ${_plan(d).length}');
      await _computed(d);
      await _mayBuild(d, type, a);
      before = await _withScene(d, measureBodies);
    }
    late int id;
    final d = _edit('Операция агента', group: true, (d) {
      id = d.addFeature(type, params);
      if (a['name'] != null) d.renameFeature(id, '${a['name']}');
      if (type != FeatureType.sketch && a['hide_sketches'] != false && d.supportsVisibility) {
        // использованные скетчи не закрывают модель
        final used = {for (final m in RegExp(r'sketch:(\d+)/(?:region|picture)').allMatches(jsonEncode(params))) int.parse(m[1]!)};
        for (final k in used) {
          d.setFeatureVisible(k, false);
        }
      }
      return d;
    });
    if (solid && kShapeFeatures.contains(type)) _built.add(id);
    return _after(
      d,
      id: id,
      render: a['render'] == true || solid && a['render'] != false,
      extra: {'id': id, 'body_ref_if_new': 'body:$id'},
      check: !solid
          ? null
          : (s) => _check(d, s, id, before, fresh: true, operation: _operation(type, params), step: step,
              accepted: '${a['accept_check'] ?? ''}'.trim().isNotEmpty),
    );
  }

  static String? _operation(FeatureType type, Map<String, Object?> params) => switch (params['operation']) {
    final String v => v,
    _ => type == FeatureType.hole || type == FeatureType.shadowCut ? 'cut' : null,
  };

  Future<McpResult> _update(Map<String, Object?> a) async {
    final id = _int(a['id'], 'id');
    final params = _map(a['params'], 'params');
    final open = _doc;
    final f = open.timeline().features.where((f) => f.id == id).firstOrNull;
    final solid = host.has3d && f != null && kSolidFeatures.contains(f.type);
    // неудачную операцию сверяем с моделью без неё, прочие — с тем, что было
    final bad = _failed != null && identical(_failed!.doc, open) && _failed!.id == id ? _failed : null;
    var before = bad?.before ?? const <int, BodyMeasure>{};
    if (solid && bad == null) {
      await _computed(open);
      before = await _withScene(open, measureBodies);
    }
    final d = _edit('Операция агента', (d) => d..updateFeature(id, params));
    return _after(
      d,
      id: id,
      render: a['render'] == true || solid && a['render'] != false,
      check: !solid
          ? null
          : (s) => _check(d, s, id, before, fresh: bad != null, step: bad?.step,
              operation: params['operation'] as String? ?? bad?.operation),
    );
  }

  Future<McpResult> _action(Map<String, Object?> a) {
    final id = _int(a['id'], 'id');
    final v = a['value'];
    final extra = <String, Object?>{};
    final d = _edit('Операция агента', (d) {
      switch (a['action']) {
        case 'delete':
          d.deleteFeature(id);
        case 'suppress':
          d.suppressFeature(id, true);
        case 'unsuppress':
          d.suppressFeature(id, false);
        case 'hide':
          d.setFeatureVisible(id, false);
        case 'show':
          d.setFeatureVisible(id, true);
        case 'rename':
          d.renameFeature(id, v is String && v.isNotEmpty ? v : _bad('value — новое имя'));
        case 'move':
          d.moveFeature(id, _int(v, 'value'));
        case 'replace_ref':
          final m = _map(v, 'value');
          extra['replaced'] = d.replaceRef(id, '${m['old']}', '${m['new'] ?? ''}');
        default:
          _bad('неизвестное действие ${a['action']}');
      }
      return d;
    });
    return _after(d, id: a['action'] == 'delete' ? null : id, extra: extra);
  }

  Map<String, Object?> _runOps(CoreDocument d, int id, Object? ops, {required bool atomic}) {
    final list = _list(ops, 'ops');
    final s = d.openSketch(id);
    final batch = SketchOps(d, s);
    final results = <Object?>[], warnings = <Object?>[];
    var ok = false;
    late SkSnapshot snap;
    late List<SkDimensionText> dims;
    late List<SkProfile> profiles;
    try {
      for (final (i, raw) in list.indexed) {
        final op = _map(raw, 'ops[$i]');
        try {
          final res = batch.run(op);
          if (op['as'] != null) batch.names['${op['as']}'] = res;
          results.add(res);
        } on Object catch (e) {
          final msg = agentErrorText(e);
          final soft =
              e is CoreException &&
              (op['op'] == 'constraint' || op['op'] == 'dimension') &&
              (e.status == CoreStatus.overconstrained || e.status == CoreStatus.redundant);
          if (atomic && !soft) {
            throw StateError('операция $i (${op['op']}) не выполнена: $msg. Весь пакет отменён, скетч не изменён.');
          }
          warnings.add({'op_index': i, 'op': op['op'], 'error': msg});
          results.add({'error': msg});
        }
      }
      snap = s.snapshot;
      dims = s.dimensions();
      profiles = s.profiles();
      ok = true;
    } finally {
      s.close(commit: ok);
    }
    return {
      'sketch_id': id,
      'results': results,
      'named': batch.names,
      if (warnings.isNotEmpty) 'warnings': warnings,
      'sketch': _sketch(snap, dims),
      'profiles': _profiles(profiles),
      if (profiles.isEmpty) 'open_ends': ?_openEnds(snap),
    };
  }

  /// Концы кривых, к которым ничего не примыкает: из-за них нет областей.
  static List<String>? _openEnds(SkSnapshot snap) {
    final ends = <(int, int), List<String>>{};
    for (final e in snap.entities) {
      if (!e.isCurve || e.construction || e.external || e.picture) continue;
      final from = switch (e.type) {
        SkEntityType.line || SkEntityType.spline => 0,
        SkEntityType.arc || SkEntityType.ellipseArc => 1,
        _ => null,
      };
      if (from == null || e.pts.length < from + 2) continue;
      for (final (k, name) in const ['start', 'end'].indexed) {
        final p = snap.entity(e.pts[from + k])?.p0;
        if (p == null) continue;
        (ends[((p.x * 1e3).round(), (p.y * 1e3).round())] ??= []).add('${e.id}.$name (${_f(p.x)}, ${_f(p.y)})');
      }
    }
    final open = [for (final v in ends.values) if (v.length == 1) v.single];
    return open.isEmpty ? null : open.take(12).toList();
  }

  Future<McpResult> _sketchReply(CoreDocument d, int id, Map<String, Object?> res, bool render) async {
    await _computed(d);
    final bad = _problems(d);
    return McpResult(
      {...res, if (bad.isNotEmpty) 'problems': bad},
      images: [if (render) await _sketchPng(d, id, const {})],
    );
  }

  Future<McpResult> _createSketch(Map<String, Object?> a) {
    late int id;
    late Map<String, Object?> res;
    final d = _edit('Чертёж агента', (d) {
      id = d.addFeature(FeatureType.sketch, {'plane': '${a['plane']}'});
      try {
        if (a['name'] != null) d.renameFeature(id, '${a['name']}');
        res = _runOps(d, id, a['ops'] ?? const [], atomic: true);
      } on Object {
        d.deleteFeature(id);
        rethrow;
      }
      return d;
    });
    return _sketchReply(d, id, res, a['render'] == true);
  }

  Future<McpResult> _editSketch(Map<String, Object?> a) {
    final id = _int(a['sketch_id'], 'sketch_id');
    late Map<String, Object?> res;
    final d = _edit('Чертёж агента', (d) {
      res = _runOps(d, id, a['ops'], atomic: a['atomic'] != false);
      return d;
    });
    return _sketchReply(d, id, res, a['render'] == true);
  }

  Future<McpResult> _picture(Map<String, Object?> a) async {
    final PictureFile f;
    if (a['svg'] case final String text) {
      f = PictureFile('${a['name'] ?? 'Картинка'}', utf8.encode(text));
      if (!f.svg) _bad('svg: это не текст SVG');
    } else if (a['path'] case final String path) {
      f = await PictureFile.read(path == kAttachedPicture ? 'Картинка' : path, await host.readPicture(path));
    } else {
      _bad('нужен path (файл картинки) или svg (текст)');
    }
    final o = _map(a['options'] ?? const {}, 'options');
    if (a['plane'] != null && a['as_reference'] == true) {
      final pic = await f.open(host.core);
      final aspect = pic.info.aspect;
      pic.close();
      late int id;
      final d = _edit('Фото агента', group: true, (d) {
        d.setEntry(f.source, f.bytes);
        id = d.addFeature(FeatureType.image, {
          'source': f.source,
          'aspect': aspect,
          'plane': '${a['plane']}',
          'width': switch (o['width']) { num v => '$v mm', String v => v, _ => '100 mm' },
        });
        return d;
      });
      return _after(d, id: id, extra: {'id': id});
    }
    final pic = await f.open(host.core);
    try {
      final h = pic.info.hints;
      final options = {
        'method': h['method'] ?? 'tone',
        'invert': h['invert'] == true,
        'name': f.name,
        'source': f.source,
        ...o,
      };
      // в фоне: вставка возьмёт готовые контуры и не остановит окно
      final t = await pic.trace(options);
      late int id, picture;
      final d = _edit('Картинка агента', (d) {
        final old = a['sketch_id'];
        id = old != null ? _int(old, 'sketch_id') : d.addFeature(FeatureType.sketch, {'plane': '${a['plane'] ?? 'origin/xy'}'});
        final s = d.openSketch(id);
        var ok = false;
        try {
          picture = s.setPicture(pic, options, replace: _int(a['replace'] ?? 0, 'replace'));
          ok = true;
        } finally {
          s.close(commit: ok);
          if (!ok && old == null) d.deleteFeature(id);
        }
        if (d.getEntry(f.source) == null) d.setEntry(f.source, f.bytes);
        return d;
      });
      return await _sketchReply(d, id, {
        'sketch_id': id,
        'picture': picture,
        'profile': 'sketch:$id/picture:$picture',
        'size': _rl([(options['width'] as num? ?? 100).toDouble(), (options['width'] as num? ?? 100) / pic.info.aspect]),
        'options': options,
        'pieces': t.pieces,
        'edges': t.edges,
        if (t.pieces > 1) 'note': 'Частей ${t.pieces}: без перемычек (bridges.auto) они не соединены',
      }, a['render'] != false);
    } finally {
      pic.close();
    }
  }

  Future<McpResult> _setParam(Map<String, Object?> a) {
    final name = '${a['name']}';
    var created = false;
    late int id;
    final d = _edit('Параметр агента', group: true, (d) {
      final old = d.params().where((p) => p.name == name).firstOrNull;
      if (old == null) {
        if (a['expr'] == null) _bad('параметра $name нет; для создания нужен expr');
        id = d.addParam(name, '${a['expr']}', comment: '${a['comment'] ?? ''}');
        created = true;
      } else {
        id = old.id;
        if (a['expr'] != null) d.setParamExpr(id, '${a['expr']}');
        if (a['rename_to'] != null) d.renameParam(id, '${a['rename_to']}');
      }
      return d;
    });
    final p = d.params().where((p) => p.id == id).firstOrNull;
    return _after(
      d,
      extra: {
        'parameter': {'name': p?.name, 'expr': p?.expr, 'value': p?.display},
        'created': created,
      },
    );
  }

  Future<McpResult> _deleteParam(Map<String, Object?> a) {
    final d = _edit('Параметр агента', (d) {
      final p = d.params().where((p) => p.name == a['name']).firstOrNull ?? _bad('нет параметра ${a['name']}');
      d.deleteParam(p.id, force: a['force'] == true);
      return d;
    });
    return _after(d);
  }

  Future<McpResult> _undo(Map<String, Object?> a) {
    var n = 0;
    final d = _edit('', (d) {
      final steps = _int(a['steps'] ?? 1, 'steps').clamp(1, 100);
      while (n < steps) {
        final u = d.undoState();
        if (a['redo'] == true ? !u.canRedo : !u.canUndo) break;
        a['redo'] == true ? d.redo() : d.undo();
        n++;
      }
      return d;
    });
    return _after(d, extra: {'done_steps': n});
  }

  Future<McpResult> _rollback(Map<String, Object?> a) =>
      _after(_edit('', (d) => d..setRollback(_int(a['index'], 'index'))));

  Future<McpResult> _notes(Map<String, Object?> a) async {
    final d = _doc;
    final raw = d.getEntry(_notesEntry);
    final cur = raw == null ? '' : utf8.decode(raw, allowMalformed: true);
    if (a['text'] == null) return McpResult(cur.isEmpty ? '(заметок нет)' : cur);
    final text = a['append'] == true && cur.isNotEmpty ? '${cur.trimRight()}\n\n${a['text']}' : '${a['text']}';
    d.setEntry(_notesEntry, Uint8List.fromList(utf8.encode(text)));
    host.afterEdit();
    return McpResult({'notes_chars': text.length});
  }

  // ---- покраска -----------------------------------------------------------

  static int? _color(Object? v) {
    if (v == null || v == 'none') return null;
    const names = {
      'silver': 0xC0C5CC, 'black': 0x16181C, 'white': 0xF5F5F2, 'gray': 0x7D838C, 'red': 0xC8102E,
      'orange': 0xE8731A, 'yellow': 0xF2C230, 'gold': 0xC9A227, 'green': 0x2E8B57, 'blue': 0x1F5FBF,
      'purple': 0x7A3FA0, 'brown': 0x7A4A2B,
    };
    return names['$v'] ?? PaintRule.parseHex('$v') ?? _bad('цвет "$v": #RRGGBB, none или ${names.keys.join(', ')}');
  }

  static List<PaintRule> _paintRules(Map<String, Object?> r) {
    if (!r.containsKey('color')) _bad('в правиле нет color (#RRGGBB или none)');
    final c = _color(r['color']);
    String? h(Object? v) => v == null || '$v'.trim().isEmpty ? null : '$v';
    List<Object?> many(Object? v) => v is List ? v : [v];
    if (const ['from', 'to', 'from_ref', 'to_ref'].any((k) => r[k] != null)) {
      return [
        PaintRule.height(
          h(r['from']),
          h(r['to']),
          c,
          fromRef: h(r['from_ref']),
          toRef: h(r['to_ref']),
          fromSide: h(r['from_side']),
          toSide: h(r['to_side']),
          distance: h(r['distance']),
        ),
      ];
    }
    if (r['feature'] != null) return [for (final f in many(r['feature'])) PaintRule.feature(_int(f, 'feature'), c)];
    if (r['ref'] != null) {
      return [
        for (final x in many(r['ref']))
          '$x'.startsWith('face:')
              ? PaintRule.face('$x', c)
              : '$x'.startsWith('body:')
              ? PaintRule.body('$x', c)
              : _bad('ref "$x": нужна ссылка body:… или face:…'),
      ];
    }
    if (r['all'] == true) return [PaintRule.all(c)];
    _bad('в правиле нужно одно из: from/to, feature, ref, all');
  }

  static Map<String, Object?> _planJson(PrintPlan p) => {
    'colors_bottom_up': [for (final c in p.colors) PaintRule.hex(c >> 8)],
    'material_changes': p.changes.length,
    'changes_at': [
      for (final x in p.changes.take(30)) {'z': _r(x.z), 'color': PaintRule.hex(x.rgba >> 8)},
    ],
    'layers_with_several_colors': p.mixedLayers,
    'layers': p.layers,
  };

  Future<McpResult> _paint(Map<String, Object?> a) async {
    _need3d();
    final add = a['rules'];
    if (add != null && add is! List) _bad('rules — список правил');
    final layer = a['layer_height'] == null ? 0.2 : (double.tryParse('${a['layer_height']}') ?? 0);
    if (layer < 0.01) _bad('layer_height — высота слоя в мм, от 0.01');
    final rules = [for (final r in (add as List?) ?? const []) ..._paintRules(_map(r, 'rules[]'))];
    var d = _doc;
    if (rules.isNotEmpty || a['clear'] == true) {
      d = _edit('Покраска', (d) => d..setPaint(paintOver(a['clear'] == true ? const [] : d.paint(), rules)));
    }
    await _computed(d);
    return _withScene(d, (s) async {
      final res = {
        'rules': [
          for (final r in d.paint())
            {
              ...r.toJson(),
              if (r.fromValue != null) 'from_mm': _r(r.fromValue!),
              if (r.toValue != null) 'to_mm': _r(r.toValue!),
              if (!r.used) 'used': false,
              'error': ?r.error,
            },
        ],
        'print': _planJson(PrintPlan.of(s.bodies, layer: layer)),
      };
      if (a['render'] != true) return McpResult(res);
      final (png, _) = await renderModelPng(s, 'iso', width: 800, height: 600);
      return McpResult(res, images: [png]);
    });
  }

  Future<McpResult> _stl(Map<String, Object?> a) => _export(a, 'stl', (d, path, q) => d.exportStl(path, StlOptions(quality: q)));

  Future<McpResult> _3mf(Map<String, Object?> a) => _export(a, '3mf', (d, path, q) => d.export3mf(path, quality: q));

  Future<McpResult> _export(
    Map<String, Object?> a,
    String ext,
    int Function(CoreDocument d, String path, StlQuality q) start,
  ) async {
    _need3d();
    final d = _doc;
    await _computed(d);
    // только имя файла: папку выбирает приложение
    var name = '${a['name'] ?? d.name}'.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_').trim();
    name = name.replaceFirst(RegExp('\\.$ext\$', caseSensitive: false), '').replaceFirst(RegExp(r'^\.+'), '');
    if (name.isEmpty) name = 'model';
    final path = '${await host.outputDir()}${Platform.pathSeparator}$name.$ext';
    final done = Completer<int>();
    int? job;
    final early = <int, int>{};
    final sub = host.events.where((e) => e.kind == CoreEventKind.jobDone).listen((e) {
      if (job == null) {
        early[e.a] = e.b;
      } else if (e.a == job && !done.isCompleted) {
        done.complete(e.b);
      }
    });
    try {
      final q = StlQuality.values.where((v) => v.name == a['quality']).firstOrNull ?? StlQuality.normal;
      job = start(d, path, q);
      if (early.containsKey(job)) done.complete(early[job]!);
      final code = await done.future.timeout(const Duration(minutes: 5));
      if (code != 0) throw StateError('Экспорт ${ext.toUpperCase()} не удался (${CoreStatus.of(code).name})');
    } finally {
      await sub.cancel();
    }
    return McpResult({ext: path, 'bytes': await File(path).length()});
  }

  // ---- список -------------------------------------------------------------

  static const _s = {'type': 'string'};
  static const _i = {'type': 'integer'};
  static const _b = {'type': 'boolean'};
  static const _o = {'type': 'object'};
  static Map<String, Object?> _en(List<String> v) => {'type': 'string', 'enum': v};
  static const _ops = {'type': 'array', 'items': _o};

  late final List<McpTool> tools = [
    McpTool(
      'guide',
      'Руководство по инструментам: порядок работы, частые ошибки, параметры всех операций, язык операций скетча, ссылки.',
      const {},
      (_) async {
        await mistakes.load();
        return McpResult('$kModelGuide${mistakes.guide}');
      },
      readOnly: true,
    ),
    McpTool(
      'plan',
      'План построения, хранится в модели. steps — записать все детали по порядку: what (деталь и размеры), x/y/z — '
          'границы в мм [от, до], приложение сверит с ними место детали. done — отметить шаг номер N. Без полей — прочитать.',
      {
        'steps': {
          'type': 'array',
          'items': {
            'type': 'object',
            'properties': {
              'what': _s,
              for (final k in ['x', 'y', 'z']) k: {'type': 'array', 'items': <String, Object?>{}},
              'done': _b,
            },
            'required': ['what'],
          },
        },
        'done': _i,
      },
      _planTool,
    ),
    McpTool(
      'mistakes',
      'Частые ошибки агентов, общий список для всех проектов. Без полей — прочитать. Столкнулся с ошибкой и нашёл выход — '
          'запиши: problem (что пошло не так) и fix (как делать). Коротко и для любой модели, без имён и номеров из проекта.',
      const {'problem': _s, 'fix': _s},
      _mistakes,
      // модель не меняет, поэтому разрешения не просит
      readOnly: true,
    ),
    McpTool(
      'describe_model',
      'Текстовое описание открытой модели: параметры, история операций (статусы, ошибки, параметры), тела '
          '(габарит, объём, площадь), скетчи (кривые, ограничения, размеры, степени свободы, профили), заметки.',
      {
        'detail': _en(['summary', 'normal', 'full']),
      },
      _describe,
      readOnly: true,
    ),
    McpTool(
      'render_model',
      'Картинка 3D-модели: тела, видимые рёбра, невидимые пунктиром, скетчи. labels=faces|edges|all подписывает '
          'грани F1.. и рёбра E1.. и возвращает их ссылки для операций. views — до 4 видов: '
          '${kAgentViews.keys.join(', ')} или {"dir":[x,y,z]}. light=true — модель освещают её источники света, с тенями '
          '(без рёбер и подписей).',
      {
        'views': {'type': 'array', 'items': <String, Object?>{}},
        'labels': _en(['none', 'bodies', 'faces', 'edges', 'all']),
        'hidden_edges': _b,
        'sketches': _b,
        'light': _b,
        'highlight': {'type': 'array', 'items': _s, 'description': 'ссылки body:/face:/edge: — подсветить красным'},
        'width': _i,
        'height': _i,
      },
      _render,
      readOnly: true,
    ),
    McpTool(
      'shadow',
      'Тень модели от источника света на его экране: карта (светлое — свет, тёмное — тень), границы и площадь в мм '
          'экрана, мягкий край. Экран задаёт поле screen источника.',
      {
        'light': {'type': 'integer', 'description': 'id источника; без него — первый включённый'},
        'rect': {
          'type': 'array',
          'items': {'type': 'number'},
          'description': 'часть экрана [u0, v0, u1, v1] в мм; без неё — вся тень',
        },
        'pixels': {'type': 'integer', 'description': 'точек по длинной стороне, 64–1600 (по умолчанию 700)'},
      },
      _shadow,
      readOnly: true,
    ),
    McpTool(
      'render_sketch',
      'Картинка скетча в его плоскости: кривые с id, размеры, заливка замкнутых областей, состояние решателя. '
          'model_refs=true добавляет проекцию рёбер модели.',
      {
        'sketch_id': _i,
        'labels': _en(['none', 'curves']),
        'model_refs': _b,
        'width': _i,
        'height': _i,
      },
      _renderSketch,
      required: ['sketch_id'],
      readOnly: true,
    ),
    McpTool(
      'list_geometry',
      'Грани, рёбра и вершины тел со ссылками для операций: тип, нормаль, площадь, центр; длина и концы рёбер.',
      {
        'body': _i,
        'kinds': {
          'type': 'array',
          'items': _en(['faces', 'edges', 'vertices']),
        },
        'limit': _i,
      },
      _geometry,
      readOnly: true,
    ),
    McpTool(
      'create_sketch',
      'Создать скетч на плоскости и сразу нарисовать его операциями ops (см. инструкции сервера). При ошибке '
          'скетч не создаётся. Возвращает id скетча и кривых, состояние решателя и профили для extrude/revolve.',
      {
        'plane': {'type': 'string', 'description': 'origin/xy | origin/xz | origin/yz | face:... | feature:<id>'},
        'ops': _ops,
        'name': _s,
        'render': _b,
      },
      _learning('create_sketch', _createSketch),
      required: ['plane', 'ops'],
    ),
    McpTool(
      'edit_sketch',
      'Изменить скетч операциями ops (как в create_sketch, плюс set_dimension, delete, trim, move_point …). '
          'При ошибке ничего не меняется; atomic=false — пропускать неудачные операции.',
      {'sketch_id': _i, 'ops': _ops, 'atomic': _b, 'render': _b},
      _learning('edit_sketch', _editSketch),
      required: ['sketch_id', 'ops'],
    ),
    McpTool(
      'add_feature',
      'Добавить операцию в историю после маркера отката: extrude, revolve, fillet, chamfer, shell, hole, boolean, '
          'primitive, plane, pattern_*, mirror_body, sweep, loft, pipe, coil, light (источник света) и др. Возвращает id, статус, '
          'тела, картинку и check — проверку объёма: пока она не пройдена, новые операции не добавляются.',
      {
        'type': _s,
        'params': _o,
        'name': _s,
        'step': {'type': 'integer', 'description': 'номер шага из plan: место детали сверяется с ним'},
        'accept_check': {'type': 'string', 'description': 'почему замечание check не ошибка, а замысел'},
        'render': {'type': 'boolean', 'description': 'картинка в ответе; для объёма по умолчанию да'},
        'hide_sketches': {'type': 'boolean', 'description': 'скрыть использованные скетчи (по умолчанию да)'},
      },
      _learning('add_feature', _add),
      required: ['type', 'params'],
    ),
    McpTool(
      'update_feature',
      'Изменить параметры операции (только переданные ключи).',
      {'id': _i, 'params': _o, 'render': _b},
      _learning('update_feature', _update),
      required: ['id', 'params'],
    ),
    McpTool(
      'feature_action',
      'Действие над операцией: delete, suppress, unsuppress, hide, show, rename (value=имя), move (value=индекс), '
          'replace_ref (value={"old":ref,"new":ref}).',
      {
        'id': _i,
        'action': _en(['delete', 'suppress', 'unsuppress', 'hide', 'show', 'rename', 'move', 'replace_ref']),
        'value': <String, Object?>{},
      },
      _action,
      required: ['id', 'action'],
    ),
    McpTool(
      'insert_picture',
      'Картинка (path — файл PNG/JPEG/WebP/SVG… или "$kAttachedPicture" — последняя, приложенная человеком в чате; svg — текст SVG) в чертёж контурами: в sketch_id или в новый чертёж на '
          'plane. Ответ: profile — ссылка на всю картинку для extrude, pieces — сколько частей не соединены. '
          'replace — id картинки, вместо которой вставить. as_reference=true — положить фото на plane образцом, без контуров.',
      {
        'path': _s,
        'svg': _s,
        'name': _s,
        'plane': _s,
        'sketch_id': _i,
        'replace': _i,
        'as_reference': _b,
        'options': {
          'type': 'object',
          'description':
              'method tone|local|lines|subject|shadow (фото; shadow — портрет крупными пятнами для ламп и трафаретов), '
              'detail мм — не тоньше (для shadow), threshold 0..1 или -1 (подобрать), invert, smooth, width мм, '
              'tolerance мм, speck мм, part all|outer|inner, frame {margin,corner,shape rect|round} — пластина с вырезом, '
              'toggles [[x,y]] — включить/выключить области, bridges {auto,per_piece 1|2,width,list [[x1,y1,x2,y2]]}, '
              'x, y, angle — место в чертеже. Координаты мм от центра картинки, Y вверх.',
        },
        'render': _b,
      },
      _picture,
    ),
    McpTool(
      'set_parameter',
      'Создать или изменить параметр: name = expr, например width = "80 mm", h = "width/2". Так же меняются размеры dN.',
      {'name': _s, 'expr': _s, 'comment': _s, 'rename_to': _s},
      _setParam,
      required: ['name'],
    ),
    McpTool(
      'delete_parameter',
      'Удалить параметр. force=true — заменить его использования текущим значением.',
      {'name': _s, 'force': _b},
      _deleteParam,
      required: ['name'],
    ),
    McpTool('undo', 'Отменить (redo=true — повторить) последние steps действий.', {'steps': _i, 'redo': _b}, _undo),
    McpTool(
      'set_rollback',
      'Маркер отката: индекс последней активной операции (-1 — конец истории).',
      {'index': _i},
      _rollback,
      required: ['index'],
    ),
    McpTool(
      'notes',
      'Прочитать или записать заметки о замысле модели (хранятся в файле). Без text — прочитать; append=true — дописать.',
      {'text': _s, 'append': _b},
      _notes,
    ),
    McpTool('export_stl', 'Сохранить видимые тела в STL в папку агента; возвращает путь.', {
      'name': _s,
      'quality': _en(['coarse', 'normal', 'fine']),
    }, _stl),
    McpTool(
      'paint',
      'Покраска: добавить правила поверх прежних (clear=true — сначала убрать все), без rules — показать. Правило: '
          'color и одно из: from/to (высота Z, формулы можно; с from_ref/to_ref — от грани, ребра, вершины или тела '
          'до другого, distance вместо to — на расстояние), feature (id операции или список), ref (body:/face: или '
          'список), all=true. Возвращает правила и смены материала при печати.',
      {
        'rules': _ops,
        'clear': _b,
        'layer_height': {'type': 'number', 'description': 'слой печати в мм для подсчёта смен, по умолчанию 0.2'},
        'render': _b,
      },
      _paint,
    ),
    McpTool('export_3mf', 'Сохранить видимые тела в 3MF с цветами покраски (часть на каждый цвет) в папку агента.', {
      'name': _s,
      'quality': _en(['coarse', 'normal', 'fine']),
    }, _3mf),
  ];
}

/// Операции скетча из JSON (поле ops).
class SketchOps {
  SketchOps(this.d, this.s);
  final CoreDocument d;
  final SketchSession s;
  final names = <String, Object?>{};

  double _num(Object? v, String what, [ValueDim dim = ValueDim.length]) => switch (v) {
    num() => v.toDouble(),
    String() => d.evalExpr(v, expected: dim).value,
    null => _bad('нет поля "$what"'),
    _ => _bad('$what: ожидается число или выражение'),
  };

  /// [x, y], {x, y} или ссылка на готовую точку скетча ("@a.end").
  Vec2 _xy(Object? v, String what) {
    if (v is String) {
      final i = ref(v);
      if (i == kSkOrigin) return Vec2.zero;
      final e = s.snapshot.entity(i) ?? _bad('$what: нет сущности #$i в скетче');
      if (e.type != SkEntityType.point) _bad('$what: "$v" — ${e.type.name}, а нужна точка (например $v.start)');
      return e.p0;
    }
    if (v is Map) return Vec2(_num(v['x'], what), _num(v['y'], what));
    if (v is List && v.length == 2) return Vec2(_num(v[0], what), _num(v[1], what));
    return _bad(v == null ? 'нет поля "$what"' : '$what: ожидается [x, y]');
  }

  int ref(Object? r) {
    if (r is num) return r.toInt();
    if (r is! String) _bad('плохая ссылка $r');
    final t = r.trim();
    final built = const {'origin': -1, 'h_axis': -2, 'x_axis': -2, 'v_axis': -3, 'y_axis': -3}[t];
    if (built != null) return built;
    final n = int.tryParse(t.startsWith('#') ? t.substring(1) : t);
    if (n != null) return n;
    final head = t.replaceFirst(RegExp('^#'), '').split('.');
    final direct = t.startsWith('@') ? null : int.tryParse(head[0]);
    if (direct == null && !t.startsWith('@')) _bad('плохая ссылка "$r": нужен id, "@имя[.часть]", origin, h_axis или v_axis');
    final parts = direct != null ? head : t.substring(1).split('.');
    if (direct == null && !names.containsKey(parts[0])) _bad('имя "${parts[0]}" не задано (поле "as" в предыдущих операциях)');
    Object? v = direct ?? names[parts[0]];
    for (final p in parts.skip(1)) {
      final i = int.tryParse(p);
      if (v is Map && v.containsKey(p)) {
        v = v[p];
      } else if (v is List && i != null && i >= 0 && i < v.length) {
        v = v[i];
      } else if (v is int && const {'start', 'end', 'center'}.contains(p)) {
        final e = s.snapshot.entity(v) ?? _bad('нет сущности #$v в скетче');
        final k = switch (e.type) {
          SkEntityType.line || SkEntityType.spline => const {'start': 0, 'end': 1}[p],
          SkEntityType.circle || SkEntityType.ellipse => const {'center': 0}[p],
          SkEntityType.arc || SkEntityType.ellipseArc => const {'center': 0, 'start': 1, 'end': 2}[p],
          SkEntityType.point => null,
        };
        v = k == null || k >= e.pts.length ? _bad('у ${e.type.name} #$v нет точки "$p"') : e.pts[k];
      } else {
        _bad('в "$t" не найдено "$p"');
      }
    }
    if (v is Map) _bad('"$t" — группа (${v.keys.join(', ')}): укажите часть, например $t.${v.keys.first}');
    if (v is List) _bad('"$t" — список из ${v.length}: укажите номер, например $t.0');
    return v is int ? v : _bad('"$t" не указывает на элемент');
  }

  List<int> _refs(Object? v) => [for (final x in v is List ? v : [v]) ref(x)];

  SkConstraintType _ctype(Object? t, {required bool dim}) {
    const names = {
      'point_on_curve': SkConstraintType.pointOnCurve,
      'distance_x': SkConstraintType.distanceX,
      'distance_y': SkConstraintType.distanceY,
    };
    final v = names[t] ?? SkConstraintType.values.where((c) => c.name == t && c.isDimension == dim).firstOrNull;
    if (v == null || v.isDimension != dim) {
      _bad(
        'неизвестный тип ${dim ? 'размера' : 'ограничения'} "$t"; есть: '
        '${[for (final c in SkConstraintType.values) if (c.isDimension == dim) names.entries.where((e) => e.value == c).firstOrNull?.key ?? c.name].join(', ')}',
      );
    }
    return v;
  }

  Vec2 _label(List<int> refs, SkConstraintType t) {
    final snap = s.snapshot;
    final at = <Vec2>[];
    for (final r in refs) {
      final e = r < 0 && r != kSkOrigin ? null : snap.entity(r);
      if (e == null) continue;
      if (e.type == SkEntityType.line) {
        at..add(e.p0)..add(e.p1);
      } else {
        at.add(e.type == SkEntityType.point || e.g.length < 3 ? e.p0 : e.p0 + Vec2(e.g[2], e.g[2]) * 0.75);
      }
    }
    if (at.isEmpty) return const Vec2(5, 5);
    final m = at.reduce((a, b) => a + b) * (1 / at.length);
    final xs = [for (final e in snap.entities) if (e.type == SkEntityType.point) e.g[0]];
    final span = xs.isEmpty ? 10.0 : math.max(10.0, xs.reduce(math.max) - xs.reduce(math.min));
    return m +
        switch (t) {
          SkConstraintType.distanceX => Vec2(0, -span * 0.08),
          SkConstraintType.distanceY => Vec2(-span * 0.08, 0),
          _ => Vec2(span * 0.04, span * 0.05),
        };
  }

  static Map<String, Object?> _named(List<String> k, List<int> v) => {
    for (var i = 0; i < k.length && i < v.length; i++) k[i]: v[i],
  };

  Object? run(Map<String, Object?> op) {
    Vec2 pt(String k, [String? x, String? y]) =>
        op[k] == null && x != null && op[x] != null ? Vec2(_num(op[x], x), _num(op[y], y!)) : _xy(op[k], k);
    double num_(String k, [double? def]) => op[k] == null && def != null ? def : _num(op[k], k);
    double ang(String k, double def) => _rad(op[k] ?? def);
    Vec2 center() => pt('center', 'cx', 'cy');
    List<Vec2> pts() => [for (final p in _list(op['points'], 'points')) _xy(p, 'points')];
    final kind = op['op'];
    switch (kind) {
      case 'point':
        return s.addPoint(pt('p', 'x', 'y'));
      case 'line':
        return s.addLine(pt('p1', 'x1', 'y1'), pt('p2', 'x2', 'y2'));
      case 'polyline':
        final p = pts();
        if (p.length < 2) _bad('нужно хотя бы две точки');
        if (op['closed'] == true && p.first != p.last) p.add(p.first);
        return {
          'lines': [for (var i = 0; i + 1 < p.length; i++) s.addLine(p[i], p[i + 1])],
        };
      case 'circle':
        return s.addCircle(center(), op['r'] != null ? num_('r') : num_('d') / 2);
      case 'arc':
        return s.addArc(center(), num_('r'), ang('start_deg', 0), ang('end_deg', 90));
      case 'arc_3pt':
        return s.addArc3pt(pt('p1'), pt('mid'), pt('p2'));
      case 'rect':
        return _named(['bottom', 'right', 'top', 'left'], s.addRect(pt('p1', 'x1', 'y1'), pt('p2', 'x2', 'y2')));
      case 'rect_center':
        final c = center();
        return _named(
          ['bottom', 'right', 'top', 'left', 'center'],
          s.addRectCenter(c, c + Vec2(num_('w') / 2, num_('h') / 2)),
        );
      case 'rect_3pt':
        return {'sides': s.addRect3pt(pt('p1'), pt('p2'), pt('p3'))};
      case 'polygon':
        final c = center();
        final n = _int(op['n'] ?? 6, 'n');
        final a = ang('angle_deg', 90);
        final ids = s.addPolygon(
          c,
          c + Vec2(math.cos(a), math.sin(a)) * num_('r'),
          n,
          inscribed: op['inscribed'] != false,
        );
        return {'sides': ids.take(n).toList(), if (ids.length > n) 'circle': ids[n]};
      case 'slot':
        return _named(['line1', 'arc2', 'line2', 'arc1', 'axis'], s.addSlot(pt('p1'), pt('p2'), num_('width')));
      case 'arc_slot':
        return _named(
          ['outer', 'cap_end', 'inner', 'cap_start', 'axis'],
          s.addArcSlot(center(), num_('r'), ang('start_deg', 0), ang('end_deg', 90), num_('width')),
        );
      case 'ellipse':
        final c = center();
        final a = ang('angle_deg', 0);
        return _named(
          ['ellipse', 'major', 'minor'],
          s.addEllipse(c, c + Vec2(math.cos(a), math.sin(a)) * num_('a'), num_('b')),
        );
      case 'spline':
        final p = pts();
        if (op['closed'] == true && p.isNotEmpty && p.first != p.last) p.add(p.first);
        return s.addSpline(p, fit: op['fit'] != false);
      case 'constraint':
        final t = _ctype(op['type'], dim: false);
        try {
          final id = s.addConstraint(t, _refs(op['refs']));
          return id != 0 ? id : {'skipped': 'уже следовало из других ограничений'};
        } on CoreException catch (e) {
          if (e.status != CoreStatus.redundant) rethrow;
          return {'skipped': 'уже выполнено (избыточно)'};
        }
      case 'dimension':
        final t = _ctype(op['type'], dim: true);
        final refs = _refs(op['refs']);
        final v = op['value'];
        return s.addDimension(
          t,
          refs,
          expr: v is num ? '$v ${t == SkConstraintType.angle ? 'deg' : 'mm'}' : v as String?,
          driving: op['driving'] != false,
          label: op['label'] == null ? _label(refs, t) : _xy(op['label'], 'label'),
        );
      case 'set_dimension':
        final id = ref(op['id']);
        final v = op['value'];
        final unit = s.snapshot.constraint(id)?.type == SkConstraintType.angle ? 'deg' : 'mm';
        if (v != null) s.setDimensionExpr(id, v is num ? '$v $unit' : '$v');
        if (op['driving'] is bool) s.setDimensionDriving(id, op['driving']! as bool);
        return 'ok';
      case 'delete':
        s.delete(_refs(op['ids']));
        return 'ok';
      case 'delete_constraints':
        s.deleteConstraints(_refs(op['ids']));
        return 'ok';
      case 'construction':
        s.setConstruction(_refs(op['ids']), op['on'] != false);
        return 'ok';
      case 'fillet':
        final made = s.filletCorner(ref(op['a']), ref(op['b']), num_('r'));
        if (made.isEmpty) return 'ok';
        final r = op['r'];
        if (r is String) {
          // формула остаётся в размере радиуса
          for (final c in s.snapshot.constraints) {
            if (c.type == SkConstraintType.radius && c.refs.first == made.first) s.setDimensionExpr(c.id, r);
          }
        }
        return made.first;
      case 'chamfer':
        final d1 = num_('d1');
        return {'created': s.chamferCorner(ref(op['a']), ref(op['b']), d1, num_('d2', d1))};
      case 'trim':
        return s.trim(ref(op['curve']), pt('at', 'x', 'y'));
      case 'extend':
        return s.extend(ref(op['curve']), pt('at', 'x', 'y'));
      case 'offset':
        final res = s.offset(_refs(op['ids']), num_('distance'), pt('side'));
        final dim = res['dimension'], dist = op['distance'];
        if (dist is String && dim is num && dim != 0) s.setDimensionExpr(dim.toInt(), dist);
        return res;
      case 'mirror':
        return {'created': s.mirror(_refs(op['ids']), ref(op['axis'] ?? 'v_axis'))};
      case 'pattern':
        final k = const {'grid': 0, 'circular': 1, 'path': 2}[op['kind'] ?? 'grid'] ?? _bad('kind: grid, circular или path');
        final p = {..._map(op['params'] ?? const <String, Object?>{}, 'params')};
        if (p['center_point'] != null) p['center_point'] = ref(p['center_point']);
        if (p['path'] != null) p['path'] = _refs(p['path']);
        return s.pattern(_refs(op['ids']), k, p);
      case 'transform':
        return {
          'created': s.transform(
            _refs(op['ids']),
            move: Vec2(num_('dx', 0), num_('dy', 0)),
            angle: ang('angle_deg', 0),
            center: op['center'] == null ? Vec2.zero : _xy(op['center'], 'center'),
            scale: (op['scale'] as num? ?? 1).toDouble(),
            copy: op['copy'] == true,
          ),
        };
      case 'move_point':
        final id = ref(op['id']);
        final from = (s.snapshot.entity(id) ?? _bad('нет сущности #$id в скетче')).p0;
        final to = pt('to');
        s.dragBegin([id], from);
        var ok = false;
        try {
          for (var k = 1; k <= 10; k++) {
            s.dragMove(from + (to - from) * (k / 10));
          }
          ok = true;
        } finally {
          s.dragEnd(commit: ok);
        }
        return 'ok';
      case 'project_edges':
        final r = s.projectEdges([for (final x in op['refs'] is List ? op['refs']! as List : [op['refs']]) '$x'],
          passive: op['passive'] == true,
        );
        return {'created': r.created, if (r.skipped.isNotEmpty) 'skipped': r.skipped};
    }
    return _bad('неизвестная операция скетча "$kind"');
  }
}
