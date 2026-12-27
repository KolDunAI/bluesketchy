/// Заглушка ядра для разработки интерфейса.
///
/// Реализует контракт core_api.dart без настоящего решателя и OCCT:
/// * степени свободы считаются грубо (сумма свобод минус ограничения);
/// * размеры применяются только к длине отрезка, радиусу и диаметру;
/// * выдавливание строит призму из профиля без булевых операций;
/// * профили — только прямоугольники и окружности.
/// Всё это поведение настоящего ядра НЕ описывает и нужно только для того,
/// чтобы экраны можно было пощупать.
library;

import '../canvas/sketch_topology.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'core_api.dart';
import 'expression.dart';

Never _err(CoreStatus s, String m) => throw CoreException(s, m);

// ---------------------------------------------------------------------------
// Данные скетча (мок)
// ---------------------------------------------------------------------------

class _Curve {
  _Curve(this.id, this.type, this.g, this.pts, {this.construction = false});
  final int id;
  final SkEntityType type;
  List<double> g;
  final List<int> pts;
  bool construction;

  _Curve copy() => _Curve(id, type, List.of(g), List.of(pts),
      construction: construction);

  Map<String, Object?> toJson() =>
      {'id': id, 't': type.code, 'g': g, 'p': pts, 'c': construction};
  static _Curve fromJson(Map j) => _Curve(
      j['id'] as int,
      SkEntityType.of(j['t'] as int),
      [for (final v in j['g'] as List) (v as num).toDouble()],
      [for (final v in j['p'] as List) v as int],
      construction: j['c'] as bool);
}

class _Con {
  _Con(this.id, this.type, this.refs,
      {this.flags = 0, this.label = Vec2.zero, this.paramId = 0});
  final int id;
  final SkConstraintType type;
  final List<int> refs;
  int flags;
  Vec2 label;
  final int paramId;

  _Con copy() =>
      _Con(id, type, List.of(refs), flags: flags, label: label, paramId: paramId);
  Map<String, Object?> toJson() => {
        'id': id,
        't': type.code,
        'r': refs,
        'f': flags,
        'l': [label.x, label.y],
        'p': paramId
      };
  static _Con fromJson(Map j) => _Con(j['id'] as int,
      SkConstraintType.of(j['t'] as int), [for (final v in j['r'] as List) v as int],
      flags: j['f'] as int,
      label: Vec2(((j['l'] as List)[0] as num).toDouble(),
          ((j['l'] as List)[1] as num).toDouble()),
      paramId: j['p'] as int);
}

/// Прямоугольник: 4 отрезка, которые мок держит вместе.
class _Rect {
  _Rect(this.lines, this.a, this.b);
  final List<int> lines; // bottom, right, top, left
  Vec2 a;
  Vec2 b;
  _Rect copy() => _Rect(List.of(lines), a, b);
  Map<String, Object?> toJson() => {'l': lines, 'a': [a.x, a.y], 'b': [b.x, b.y]};
  static _Rect fromJson(Map j) {
    Vec2 v(Object? o) =>
        Vec2(((o as List)[0] as num).toDouble(), (o[1] as num).toDouble());
    return _Rect([for (final v in j['l'] as List) v as int], v(j['a']), v(j['b']));
  }
}

class _SketchData {
  _SketchData(this.plane);
  String plane;
  final curves = <int, _Curve>{};
  final points = <int, Vec2>{}; // независимые точки
  final cons = <int, _Con>{};
  final rects = <_Rect>[];

  _SketchData copy() {
    final s = _SketchData(plane);
    for (final c in curves.values) {
      s.curves[c.id] = c.copy();
    }
    s.points.addAll(points);
    for (final c in cons.values) {
      s.cons[c.id] = c.copy();
    }
    s.rects.addAll(rects.map((r) => r.copy()));
    return s;
  }

  Map<String, Object?> toJson() => {
        'plane': plane,
        'curves': [for (final c in curves.values) c.toJson()],
        'points': [
          for (final e in points.entries) [e.key, e.value.x, e.value.y]
        ],
        'cons': [for (final c in cons.values) c.toJson()],
        'rects': [for (final r in rects) r.toJson()],
      };

  static _SketchData fromJson(Map j) {
    final s = _SketchData(j['plane'] as String);
    for (final c in j['curves'] as List) {
      final cc = _Curve.fromJson(c as Map);
      s.curves[cc.id] = cc;
    }
    for (final p in j['points'] as List) {
      final l = p as List;
      s.points[l[0] as int] =
          Vec2((l[1] as num).toDouble(), (l[2] as num).toDouble());
    }
    for (final c in j['cons'] as List) {
      final cc = _Con.fromJson(c as Map);
      s.cons[cc.id] = cc;
    }
    for (final r in j['rects'] as List) {
      s.rects.add(_Rect.fromJson(r as Map));
    }
    return s;
  }

  /// Зависимые точки кривых (концы, центры).
  Map<int, Vec2> dependentPoints() {
    final m = <int, Vec2>{};
    for (final c in curves.values) {
      switch (c.type) {
        case SkEntityType.line:
          m[c.pts[0]] = Vec2(c.g[0], c.g[1]);
          m[c.pts[1]] = Vec2(c.g[2], c.g[3]);
        case SkEntityType.circle:
          m[c.pts[0]] = Vec2(c.g[0], c.g[1]);
        case SkEntityType.arc:
          final cx = c.g[0], cy = c.g[1], r = c.g[2];
          m[c.pts[0]] = Vec2(cx, cy);
          m[c.pts[1]] = Vec2(cx + r * math.cos(c.g[3]), cy + r * math.sin(c.g[3]));
          m[c.pts[2]] = Vec2(cx + r * math.cos(c.g[4]), cy + r * math.sin(c.g[4]));
        default:
      }
    }
    return m;
  }

  Vec2? pointPos(int id) {
    if (id == kSkOrigin) return Vec2.zero;
    return points[id] ?? dependentPoints()[id];
  }

  int get dof {
    var d = 0;
    for (final c in curves.values) {
      d += switch (c.type) {
        SkEntityType.line => 4,
        SkEntityType.circle => 3,
        SkEntityType.arc => 5,
        _ => 2,
      };
    }
    d += points.length * 2;
    for (final c in cons.values) {
      if (c.type.isDimension && c.flags & SkConstraintFlags.driving == 0) {
        continue;
      }
      d -= switch (c.type) {
        SkConstraintType.coincident || SkConstraintType.fix => 2,
        SkConstraintType.concentric => 2,
        SkConstraintType.symmetric => 2,
        _ => 1,
      };
    }
    return math.max(0, d);
  }
}

// ---------------------------------------------------------------------------
// Документ (мок)
// ---------------------------------------------------------------------------

class _Feature {
  _Feature(this.id, this.type, this.name, this.params,
      {this.suppressed = false});
  final int id;
  final FeatureType type;
  String name;
  Map<String, Object?> params;
  bool suppressed;
  _SketchData? sketch;

  _Feature copy() => _Feature(id, type, name, Map.of(params),
      suppressed: suppressed)
    ..sketch = sketch?.copy();

  Map<String, Object?> toJson() => {
        'id': id,
        'type': type.wire,
        'name': name,
        'params': params,
        'suppressed': suppressed,
        if (sketch != null) 'sketch': sketch!.toJson(),
      };
  static _Feature fromJson(Map j) => _Feature(j['id'] as int,
      FeatureType.of(j['type'] as String), j['name'] as String,
      (j['params'] as Map).cast<String, Object?>(),
      suppressed: j['suppressed'] as bool)
    ..sketch = j['sketch'] == null
        ? null
        : _SketchData.fromJson(j['sketch'] as Map);
}

class _Param {
  _Param(this.id, this.name, this.kind, this.expr,
      {this.owner = 0, this.dim = ValueDim.length, this.comment = ''});
  final int id;
  String name;
  final ParamKind kind;
  String expr;
  final int owner;
  final ValueDim dim;
  String comment;

  _Param copy() =>
      _Param(id, name, kind, expr, owner: owner, dim: dim, comment: comment);
  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'kind': kind.name,
        'expr': expr,
        'owner': owner,
        'dim': dim.code,
        'comment': comment
      };
  static _Param fromJson(Map j) => _Param(j['id'] as int, j['name'] as String,
      ParamKind.values.byName(j['kind'] as String), j['expr'] as String,
      owner: j['owner'] as int,
      dim: ValueDim.of(j['dim'] as int),
      comment: j['comment'] as String);
}

class _DocState {
  _DocState(this.name, this.units);
  String name;
  String units;
  final features = <_Feature>[];
  final params = <_Param>[];
  int rollback = -1;
  int nextId = 1;
  int nextD = 1;
  int nextUser = 1;
  String? thumbnail;
  DateTime modified = DateTime.now();

  /// Записи интерфейса (drawings/, sections/, ui/) — вне undo: копия
  /// состояния делит тот же словарь.
  Map<String, String> entries = {};

  _DocState copy() {
    final s = _DocState(name, units)
      ..rollback = rollback
      ..nextId = nextId
      ..nextD = nextD
      ..nextUser = nextUser
      ..thumbnail = thumbnail
      ..modified = modified
      ..entries = entries;
    s.features.addAll(features.map((f) => f.copy()));
    s.params.addAll(params.map((p) => p.copy()));
    return s;
  }

  Map<String, Object?> toJson() => {
        'format': 'bluesketch-mock',
        'name': name,
        'units': units,
        'rollback': rollback,
        'nextId': nextId,
        'nextD': nextD,
        'features': [for (final f in features) f.toJson()],
        'params': [for (final p in params) p.toJson()],
        'thumbnail': thumbnail,
        'entries': entries,
        'modified': modified.toIso8601String(),
      };

  static _DocState fromJson(Map j) {
    final s = _DocState(j['name'] as String, j['units'] as String)
      ..rollback = j['rollback'] as int
      ..nextId = j['nextId'] as int
      ..nextD = j['nextD'] as int
      ..thumbnail = j['thumbnail'] as String?
      ..entries = {...((j['entries'] as Map?) ?? const {}).cast<String, String>()}
      ..modified = DateTime.tryParse(j['modified'] as String? ?? '') ?? DateTime.now();
    for (final f in j['features'] as List) {
      s.features.add(_Feature.fromJson(f as Map));
    }
    for (final p in j['params'] as List) {
      s.params.add(_Param.fromJson(p as Map));
    }
    return s;
  }

  int get activeCount => rollback < 0 ? features.length : rollback + 1;
}

class MockDocument implements CoreDocument {
  @override
  bool get supportsVisibility => false;

  @override
  void setFeatureVisible(int featureId, bool visible) =>
      throw const CoreException(CoreStatus.internal, 'Скрытие объектов появится в следующей версии ядра');

  MockDocument._(this._core, this._s, this.id);

  final MockCore _core;
  _DocState _s;
  @override
  final int id;
  int _rev = 1;
  bool _dirty = false;
  final _undo = <(_DocState, String)>[];
  final _redo = <(_DocState, String)>[];
  int _group = 0;
  MockSketchSession? _session;
  _MockScene? _scene;
  Map<String, Object?>? _preview;
  int _previewToken = 0;

  @override
  int get revision => _rev;
  @override
  bool get isDirty => _dirty;
  @override
  String get name => _s.name;
  @override
  String get units => _s.units;

  @override
  void rename(String name) {
    _edit('Переименовать', () => _s.name = name);
  }

  void _checkNoSession() {
    if (_session != null) _err(CoreStatus.busy, 'Открыт скетч');
  }

  void _edit(String label, void Function() f) {
    if (_group == 0) {
      _undo.add((_s.copy(), label));
      if (_undo.length > 200) _undo.removeAt(0);
      _redo.clear();
    }
    f();
    _changed();
  }

  void _changed({bool scene = true}) {
    _rev++;
    _dirty = true;
    _scene = null;
    _core._emit(CoreEventKind.docChanged, id, _rev, 0);
    if (scene) {
      _core._emit(CoreEventKind.sceneUpdated, id, _rev, 0);
    }
  }

  @override
  Timeline timeline() {
    final active = _s.activeCount;
    return Timeline(
      revision: _rev,
      rollback: _s.rollback,
      features: [
        for (var i = 0; i < _s.features.length; i++)
          FeatureInfo(
            id: _s.features[i].id,
            type: _s.features[i].type,
            name: _s.features[i].name,
            index: i,
            suppressed: _s.features[i].suppressed,
            status: _s.features[i].suppressed
                ? FeatureStatus.suppressed
                : i >= active
                    ? FeatureStatus.rolledBack
                    : _featureStatus(_s.features[i]),
            message: _featureMessage(_s.features[i]),
          )
      ],
    );
  }

  FeatureStatus _featureStatus(_Feature f) =>
      _featureMessage(f) == null ? FeatureStatus.ok : FeatureStatus.error;

  String? _featureMessage(_Feature f) {
    if (f.type != FeatureType.extrude) return null;
    final sk = _sketchOf(f.params['sketch']);
    if (sk == null) return 'Скетч не найден';
    final ids = (f.params['profiles'] as List? ?? const []).cast<String>();
    final have = _profilesOf(sk).map((p) => p.id).toSet();
    if (ids.isEmpty || !ids.every(have.contains)) return 'Профиль не найден';
    return null;
  }

  _Feature? _sketchOf(Object? ref) {
    final id = ref is int ? ref : int.tryParse('$ref'.replaceAll('sketch:', ''));
    for (final f in _s.features) {
      if (f.id == id && f.sketch != null) return f;
    }
    return null;
  }

  @override
  List<Parameter> params() => [
        for (final p in _s.params)
          () {
            double v;
            try {
              v = _eval(p.expr, p.dim);
            } catch (_) {
              v = double.nan;
            }
            return Parameter(
              id: p.id,
              name: p.name,
              kind: p.kind,
              expr: p.expr,
              value: v,
              dim: p.dim,
              display: formatValue(v, p.dim),
              comment: p.comment,
              owner: p.owner,
              formula: _isFormula(p.expr),
              used: _s.params.any((o) => o != p && o.expr.contains(p.name)),
            );
          }()
      ];

  static bool _isFormula(String e) => !RegExp(
          r'^\s*-?[0-9]+([.,][0-9]+)?\s*(mm|cm|m|in|deg|°|rad|мм|см)?\s*$')
      .hasMatch(e);

  double _eval(String expr, ValueDim dim, [Set<String>? seen]) {
    seen ??= {};
    var e = expr.trim();
    // число без единиц в поле угла — градусы (ffi-api.md, грамматика)
    if (dim == ValueDim.angle &&
        RegExp(r'^-?[0-9]+([.,][0-9]+)?$').hasMatch(e)) {
      e = '$e deg';
    }
    if (_s.units != 'mm' &&
        dim == ValueDim.length &&
        RegExp(r'^-?[0-9]+([.,][0-9]+)?$').hasMatch(e)) {
      e = '$e ${_s.units}';
    }
    return MiniExpr.evaluate(e, (n) {
      if (seen!.contains(n)) {
        throw CoreException(CoreStatus.cycle, 'Циклическая ссылка через $n');
      }
      for (final p in _s.params) {
        if (p.name == n) return _eval(p.expr, p.dim, {...seen, n});
      }
      return null;
    });
  }

  @override
  CoreValue evalExpr(String expr,
      {int contextFeatureId = 0, ValueDim expected = ValueDim.any}) {
    try {
      return CoreValue(_eval(expr, expected), expected);
    } on CoreException {
      rethrow;
    } on FormatException catch (e) {
      throw CoreException(CoreStatus.parse, e.message,
          pos: e.offset, len: 1);
    }
  }

  @override
  String formatValue(double value, ValueDim dim) {
    if (value.isNaN) return '—';
    String n(double v) {
      final s = v.toStringAsFixed(v.abs() >= 100 ? 1 : 2);
      return s.contains('.')
          ? s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '')
          : s;
    }

    return switch (dim) {
      ValueDim.angle => '${n(value * 180 / math.pi)}°',
      ValueDim.length => '${n(value)} мм',
      _ => n(value),
    };
  }

  @override
  UndoState undoState() => UndoState(
        canUndo: _undo.isNotEmpty,
        canRedo: _redo.isNotEmpty,
        undoLabel: _undo.isEmpty ? null : _undo.last.$2,
        redoLabel: _redo.isEmpty ? null : _redo.last.$2,
      );

  @override
  void undo() {
    _checkNoSession();
    if (_undo.isEmpty) return;
    final (s, l) = _undo.removeLast();
    _redo.add((_s, l));
    _s = s;
    _changed();
  }

  @override
  void redo() {
    _checkNoSession();
    if (_redo.isEmpty) return;
    final (s, l) = _redo.removeLast();
    _undo.add((_s, l));
    _s = s;
    _changed();
  }

  @override
  void beginGroup(String label) {
    if (_group == 0) {
      _undo.add((_s.copy(), label));
      _redo.clear();
    }
    _group++;
  }

  @override
  void endGroup() {
    if (_group > 0) _group--;
  }

  @override
  void setRollback(int index) => _edit('Маркер отката', () {
        _s.rollback = index >= _s.features.length - 1 ? -1 : index;
      });

  @override
  int addFeature(FeatureType type, Map<String, Object?> params) {
    _checkNoSession();
    if (type != FeatureType.sketch && type != FeatureType.extrude) {
      _err(CoreStatus.internal, 'not implemented');
    }
    late int id;
    _edit(type == FeatureType.sketch ? 'Скетч' : 'Выдавить', () {
      id = _s.nextId++;
      final count =
          _s.features.where((f) => f.type == type).length + 1;
      final f = _Feature(
          id,
          type,
          type == FeatureType.sketch ? 'Чертёж $count' : 'Выдавить $count',
          Map.of(params));
      if (type == FeatureType.sketch) {
        f.sketch = _SketchData(params['plane'] as String? ?? 'origin/xy');
      } else {
        _bindFeatureParams(f);
      }
      _s.features.insert(_s.activeCount, f);
      if (_s.rollback >= 0) _s.rollback++;
    });
    return id;
  }

  /// Числовые поля операции становятся параметрами dN (ffi-api.md 7.1).
  void _bindFeatureParams(_Feature f) {
    for (final key in ['distance', 'distance2']) {
      final v = f.params[key];
      if (v is String) {
        _eval(v, ValueDim.length); // ошибки выражения — сразу
        final existing = _s.params
            .where((p) => p.owner == f.id && p.comment == key)
            .firstOrNull;
        if (existing != null) {
          existing.expr = v;
        } else {
          _s.params.add(_Param(_s.nextId++, 'd${_s.nextD++}',
              ParamKind.feature, v,
              owner: f.id, comment: key));
        }
      }
    }
  }

  _Feature _feature(int id) =>
      _s.features.firstWhere((f) => f.id == id,
          orElse: () => _err(CoreStatus.notFound, 'Операция $id не найдена'));

  @override
  void updateFeature(int featureId, Map<String, Object?> params) =>
      _edit('Изменить', () {
        final f = _feature(featureId);
        f.params.addAll(params);
        _bindFeatureParams(f);
      });

  @override
  int replaceRef(int featureId, String oldRef, String newRef) => throw const CoreException(CoreStatus.internal, 'Замена ссылок — только в ядре');

  @override
  Map<String, Object?> getFeature(int featureId) {
    final f = _feature(featureId);
    final out = Map<String, Object?>.of(f.params);
    for (final p in _s.params.where((p) => p.owner == featureId)) {
      if (p.kind == ParamKind.feature) {
        final v = _eval(p.expr, p.dim);
        out[p.comment] = {
          'param': p.id,
          'name': p.name,
          'expr': p.expr,
          'value': v,
          'display': formatValue(v, p.dim),
          'formula': _isFormula(p.expr),
        };
      }
    }
    return out;
  }

  @override
  void deleteFeature(int featureId) => _edit('Удалить', () {
        _s.features.removeWhere((f) => f.id == featureId);
        _s.params.removeWhere((p) => p.owner == featureId);
        if (_s.rollback >= _s.features.length) _s.rollback = -1;
      });

  @override
  void renameFeature(int featureId, String name) =>
      _edit('Переименовать', () => _feature(featureId).name = name);

  @override
  void suppressFeature(int featureId, bool suppressed) =>
      _edit(suppressed ? 'Подавить' : 'Включить',
          () => _feature(featureId).suppressed = suppressed);

  @override
  void moveFeature(int featureId, int newIndex) {
    final (lo, hi) = moveRange(featureId);
    if (newIndex < lo || newIndex > hi) {
      throw const CoreException(
          CoreStatus.dependency, 'Нарушается порядок ссылок');
    }
    _edit('Переместить', () {
      final f = _feature(featureId);
      _s.features.remove(f);
      _s.features.insert(newIndex, f);
    });
  }

  @override
  (int, int) moveRange(int featureId) {
    final i = _s.features.indexWhere((f) => f.id == featureId);
    final f = _s.features[i];
    var lo = 0, hi = _s.features.length - 1;
    if (f.type == FeatureType.extrude) {
      final sk = _sketchOf(f.params['sketch']);
      if (sk != null) lo = _s.features.indexOf(sk) + 1;
    }
    for (var j = i + 1; j < _s.features.length; j++) {
      final o = _s.features[j];
      if (o.type == FeatureType.extrude &&
          _sketchOf(o.params['sketch'])?.id == f.id) {
        hi = j - 1;
        break;
      }
    }
    return (lo, hi);
  }

  @override
  int preview(FeatureType type, Map<String, Object?> params,
      {int replaceFeatureId = 0}) {
    _preview = {'type': type.wire, ...params};
    _scene = null;
    final token = ++_previewToken;
    scheduleMicrotask(() {
      _core._emit(CoreEventKind.sceneUpdated, id, _rev, 0);
      _core._emit(CoreEventKind.previewDone, id, token, 0);
    });
    return token;
  }

  @override
  void clearPreview() {
    if (_preview == null) return;
    _preview = null;
    _scene = null;
    _core._emit(CoreEventKind.sceneUpdated, id, _rev, 0);
  }

  @override
  int addParam(String name, String expr, {String comment = ''}) {
    if (_s.params.any((p) => p.name == name) ||
        !RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(name)) {
      _err(CoreStatus.nameTaken, 'Имя «$name» занято или недопустимо');
    }
    evalExpr(expr);
    late int pid;
    _edit('Параметр', () {
      pid = _s.nextId++;
      _s.params.add(_Param(pid, name, ParamKind.user, expr, comment: comment));
    });
    return pid;
  }

  _Param _param(int id) => _s.params.firstWhere((p) => p.id == id,
      orElse: () => _err(CoreStatus.notFound, 'Параметр не найден'));

  @override
  void setParamExpr(int paramId, String expr) {
    final p = _param(paramId);
    final old = p.expr;
    p.expr = expr;
    try {
      _eval(expr, p.dim);
    } on FormatException catch (e) {
      p.expr = old;
      throw CoreException(CoreStatus.parse, e.message);
    } on CoreException {
      p.expr = old;
      rethrow;
    }
    p.expr = old;
    _edit('Изменить ${p.name}', () {
      p.expr = expr;
      _applyDimensionParams();
    });
  }

  @override
  void renameParam(int paramId, String name) {
    if (_s.params.any((p) => p.name == name)) {
      _err(CoreStatus.nameTaken, 'Имя «$name» занято');
    }
    _edit('Переименовать', () {
      final p = _param(paramId);
      final old = p.name;
      p.name = name;
      for (final o in _s.params) {
        o.expr = o.expr.replaceAll(RegExp('\\b$old\\b'), name);
      }
    });
  }

  @override
  void deleteParam(int paramId, {bool force = false}) {
    final p = _param(paramId);
    final users = _s.params.where((o) => o != p && o.expr.contains(p.name));
    if (users.isNotEmpty && !force) {
      throw CoreException(CoreStatus.inUse, 'Параметр используется',
          items: [
            for (final u in users) {'param': u.id, 'name': u.name}
          ]);
    }
    _edit('Удалить параметр', () {
      final v = _eval(p.expr, p.dim).toString();
      for (final u in users) {
        u.expr = u.expr.replaceAll(RegExp('\\b${p.name}\\b'), v);
      }
      _s.params.remove(p);
    });
  }

  /// После правки параметров — переприменить размеры во всех скетчах.
  void _applyDimensionParams() {
    for (final f in _s.features) {
      final sk = f.sketch;
      if (sk == null) continue;
      _MockSolver(sk, this).applyAll();
    }
  }

  @override
  SketchSession openSketch(int sketchFeatureId) {
    _checkNoSession();
    final f = _feature(sketchFeatureId);
    if (f.sketch == null) _err(CoreStatus.invalidArg, 'Это не скетч');
    return _session = MockSketchSession._(this, f);
  }

  List<SkProfile> _profilesOf(_Feature f) => _profiles(f.sketch!);

  @override
  List<SkProfile> sketchProfiles(int sketchFeatureId) =>
      _profilesOf(_feature(sketchFeatureId));

  @override
  SkSnapshot sketchSnapshot(int sketchFeatureId) =>
      _snapshotOf(_feature(sketchFeatureId).sketch!, this, _rev);

  @override
  SketchRefs sketchRefs(int sketchFeatureId) => SketchRefs.empty;

  @override
  List<BodyVertex> bodyVertices([int bodyId = 0]) => const [];

  @override
  List<SkDimensionText> sketchDimensions(int sketchFeatureId) =>
      _dimensionsOf(_feature(sketchFeatureId).sketch!, this);

  @override
  SketchPlane sketchPlane(int sketchFeatureId) => SketchPlane.xy;

  /// Заглушка: истории тел нет, отдаём текущую сцену.
  @override
  Scene acquireSceneBefore(int featureId) {
    _feature(featureId);
    return acquireScene();
  }

  @override
  Scene acquireScene() {
    final s = _scene ??= _buildScene();
    s._refs++;
    return s;
  }

  /// Заглушка bs_view_project: рёбра тел ортогонально, без удаления
  /// невидимых линий и без разрезов.
  @override
  Future<ShadowMap> computeShadow(Map<String, Object?> request) async =>
      throw const CoreException(CoreStatus.no3d, 'Тени считает только настоящее ядро');

  @override
  Future<ViewProjection> projectView(ViewRequest request) async {
    final sc = _scene ??= _buildScene();
    final bodies = sc.bodies.where((b) => b.flags & (BodyFlags.preview | BodyFlags.previewCut) == 0).toList();
    if (bodies.isEmpty) _err(CoreStatus.notFound, 'Нет тел для вида');
    List<double> norm(List<double> a) {
      final l = math.sqrt(a[0] * a[0] + a[1] * a[1] + a[2] * a[2]);
      return [a[0] / l, a[1] / l, a[2] / l];
    }

    List<double> cross(List<double> a, List<double> b) =>
        [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
    final (dir, up) = switch (request.view) {
      StdView.front => (<double>[0, -1, 0], <double>[0, 0, 1]),
      StdView.back => (<double>[0, 1, 0], <double>[0, 0, 1]),
      StdView.top => (<double>[0, 0, 1], <double>[0, 1, 0]),
      StdView.bottom => (<double>[0, 0, -1], <double>[0, -1, 0]),
      StdView.left => (<double>[-1, 0, 0], <double>[0, 0, 1]),
      StdView.right => (<double>[1, 0, 0], <double>[0, 0, 1]),
      StdView.iso => (norm([1, -1, 1]), <double>[0, 0, 1]),
    };
    final d = norm(request.dir ?? dir);
    var upv = request.up ?? up;
    final u = norm(cross(upv, d));
    final v = cross(d, u);
    final lines = <Float64List>[];
    var b0 = double.infinity, b1 = double.infinity, b2 = -double.infinity, b3 = -double.infinity;
    for (final b in bodies) {
      final e = b.edgePositions;
      for (var i = 0; i + 5 < e.length; i += 6) {
        final pu0 = e[i] * u[0] + e[i + 1] * u[1] + e[i + 2] * u[2];
        final pv0 = e[i] * v[0] + e[i + 1] * v[1] + e[i + 2] * v[2];
        final pu1 = e[i + 3] * u[0] + e[i + 4] * u[1] + e[i + 5] * u[2];
        final pv1 = e[i + 3] * v[0] + e[i + 4] * v[1] + e[i + 5] * v[2];
        if ((pu0 - pu1).abs() < 1e-9 && (pv0 - pv1).abs() < 1e-9) continue;
        lines.add(Float64List.fromList([pu0, pv0, pu1, pv1]));
        b0 = math.min(b0, math.min(pu0, pu1));
        b1 = math.min(b1, math.min(pv0, pv1));
        b2 = math.max(b2, math.max(pu0, pu1));
        b3 = math.max(b3, math.max(pv0, pv1));
      }
    }
    upv = v;
    return ViewProjection(u: u, v: upv, dir: d, bbox: [b0, b1, b2, b3], visible: lines);
  }

  _MockScene _buildScene() {
    final bodies = <BodyMesh>[];
    final wires = <SketchWire>[];
    final active = _s.activeCount;
    for (var i = 0; i < active && i < _s.features.length; i++) {
      final f = _s.features[i];
      if (f.suppressed) continue;
      if (f.sketch != null) {
        wires.add(_sketchWire(f));
      } else if (f.type == FeatureType.extrude && _featureMessage(f) == null) {
        final b = _extrudeMesh(f.params, f.id, 0);
        if (b != null) bodies.add(b);
      }
    }
    if (_preview != null) {
      final b = _extrudeMesh(_preview!, -1, BodyFlags.preview);
      if (b != null) bodies.add(b);
    }
    return _MockScene(_rev, bodies, wires);
  }

  SketchWire _sketchWire(_Feature f) {
    final pos = <double>[];
    final kinds = <int>[];
    void seg(Vec2 a, Vec2 b, bool c) {
      pos.addAll([a.x, a.y, 0, b.x, b.y, 0]);
      kinds.add(c ? 1 : 0);
    }

    for (final c in f.sketch!.curves.values) {
      switch (c.type) {
        case SkEntityType.line:
          seg(Vec2(c.g[0], c.g[1]), Vec2(c.g[2], c.g[3]), c.construction);
        case SkEntityType.circle:
        case SkEntityType.arc:
          final a0 = c.type == SkEntityType.arc ? c.g[3] : 0.0;
          var sw = c.type == SkEntityType.arc ? c.g[4] - c.g[3] : 2 * math.pi;
          if (sw <= 0) sw += 2 * math.pi;
          const n = 48;
          for (var k = 0; k < n; k++) {
            final t0 = a0 + sw * k / n, t1 = a0 + sw * (k + 1) / n;
            seg(
                Vec2(c.g[0] + c.g[2] * math.cos(t0),
                    c.g[1] + c.g[2] * math.sin(t0)),
                Vec2(c.g[0] + c.g[2] * math.cos(t1),
                    c.g[1] + c.g[2] * math.sin(t1)),
                c.construction);
          }
        default:
      }
    }
    return SketchWire(
        featureId: f.id,
        flags: 1,
        positions: Float32List.fromList(pos),
        segKind: Uint8List.fromList(kinds));
  }

  BodyMesh? _extrudeMesh(Map<String, Object?> p, int fid, int flags) {
    final sk = _sketchOf(p['sketch']);
    if (sk == null) return null;
    final ids = (p['profiles'] as List? ?? const []).cast<String>();
    final profs = _profilesOf(sk).where((x) => ids.contains(x.id)).toList();
    if (profs.isEmpty) return null;
    double h;
    try {
      h = _eval('${p['distance'] ?? '10'}', ValueDim.length);
    } catch (_) {
      return null;
    }
    final dir = p['direction'] as String? ?? 'one';
    final flip = p['flip'] == true;
    var z0 = 0.0, z1 = h;
    if (dir == 'symmetric') {
      z0 = -h / 2;
      z1 = h / 2;
    } else if (flip) {
      z0 = -h;
      z1 = 0;
    }
    if (p['operation'] == 'cut') flags |= BodyFlags.previewCut;
    return _prism(profs, z0, z1, fid, flags);
  }

  @override
  Future<void> save(String path) async {
    _s.modified = DateTime.now();
    await _core.io.write(path, utf8.encode(jsonEncode(_s.toJson())));
    _dirty = false;
    _core._emit(CoreEventKind.docChanged, id, _rev, 0);
  }

  @override
  int exportStl(String path, StlOptions opts, {List<int> bodyIds = const []}) =>
      throw const CoreException(CoreStatus.no3d, 'Экспорт STL — только с 3D-ядром');

  @override
  int export3mf(String path, {StlQuality quality = StlQuality.normal, List<int> bodyIds = const []}) =>
      throw const CoreException(CoreStatus.no3d, 'Экспорт 3MF — только с 3D-ядром');

  @override
  List<PaintRule> paint() => const [];

  @override
  double distance(String refA, String refB) =>
      throw const CoreException(CoreStatus.no3d, 'Измерение — только с 3D-ядром');

  @override
  void setPaint(List<PaintRule> rules) =>
      throw const CoreException(CoreStatus.no3d, 'Покраска — только с 3D-ядром');

  @override
  void cancelJob(int jobId) {}

  @override
  Future<Uint8List> saveBuffer() async =>
      Uint8List.fromList(utf8.encode(jsonEncode(_s.toJson())));

  @override
  Future<void> saveRecovery(String path) async =>
      _core.io.write(path, utf8.encode(jsonEncode(_s.toJson())));

  @override
  void setThumbnailPng(Uint8List png) => _s.thumbnail = base64Encode(png);

  @override
  List<PlacedImage> images({Map<String, Object?>? params, int feature = 0}) => const [];

  static final _entryName = RegExp(r'^(drawings|sections|ui)/[^\\]+$');

  @override
  void setEntry(String name, Uint8List? data) {
    if (!_entryName.hasMatch(name) || name.contains('..')) _err(CoreStatus.invalidArg, 'Недопустимое имя записи');
    if (data == null) {
      _s.entries.remove(name);
    } else {
      _s.entries[name] = base64Encode(data);
    }
  }

  @override
  Uint8List? getEntry(String name) {
    final e = _s.entries[name];
    return e == null ? null : base64Decode(e);
  }

  @override
  List<({String name, int size})> listEntries(String prefix) => [
        for (final e in _s.entries.entries)
          if (e.key.startsWith(prefix)) (name: e.key, size: base64Decode(e.value).length)
      ];

  @override
  void close() {
    _session = null;
  }
}

// ---------------------------------------------------------------------------
// Профили и меши
// ---------------------------------------------------------------------------

List<SkProfile> _profiles(_SketchData s) {
  final out = <SkProfile>[];
  for (final r in s.rects) {
    final ok = r.lines.every(
        (id) => s.curves.containsKey(id) && !s.curves[id]!.construction);
    if (!ok) continue;
    final a = r.a, b = r.b;
    final x0 = math.min(a.x, b.x), x1 = math.max(a.x, b.x);
    final y0 = math.min(a.y, b.y), y1 = math.max(a.y, b.y);
    out.add(SkProfile(
      id: 'region:${r.lines.map((l) => 'L$l').join('.')}',
      area: (x1 - x0) * (y1 - y0),
      outer: [Vec2(x0, y0), Vec2(x1, y0), Vec2(x1, y1), Vec2(x0, y1)],
    ));
  }
  for (final c in s.curves.values) {
    if (c.type != SkEntityType.circle || c.construction) continue;
    const n = 64;
    out.add(SkProfile(
      id: 'region:C${c.id}',
      area: math.pi * c.g[2] * c.g[2],
      outer: [
        for (var k = 0; k < n; k++)
          Vec2(c.g[0] + c.g[2] * math.cos(2 * math.pi * k / n),
              c.g[1] + c.g[2] * math.sin(2 * math.pi * k / n))
      ],
    ));
  }
  return out;
}

BodyMesh _prism(List<SkProfile> profs, double z0, double z1, int id, int flags) {
  final pos = <double>[], nor = <double>[], idx = <int>[], face = <int>[];
  final edges = <double>[], segEdge = <int>[];
  var faceNo = 0, edgeNo = 0;
  var mn = [double.infinity, double.infinity, z0];
  var mx = [-double.infinity, -double.infinity, z1];
  for (final p in profs) {
    final o = p.outer;
    final n = o.length;
    // крышки (профили мока выпуклые — веер)
    for (final (z, nz) in [(z0, -1.0), (z1, 1.0)]) {
      final base = pos.length ~/ 3;
      for (final v in o) {
        pos.addAll([v.x, v.y, z]);
        nor.addAll([0, 0, nz]);
        mn = [math.min(mn[0], v.x), math.min(mn[1], v.y), z0];
        mx = [math.max(mx[0], v.x), math.max(mx[1], v.y), z1];
      }
      for (var k = 1; k < n - 1; k++) {
        if (nz > 0) {
          idx.addAll([base, base + k, base + k + 1]);
        } else {
          idx.addAll([base, base + k + 1, base + k]);
        }
        face.add(faceNo);
      }
      faceNo++;
      for (var k = 0; k < n; k++) {
        final a = o[k], b = o[(k + 1) % n];
        edges.addAll([a.x, a.y, z, b.x, b.y, z]);
        segEdge.add(edgeNo);
      }
      edgeNo++;
    }
    // боковые грани
    final curved = n > 8;
    for (var k = 0; k < n; k++) {
      final a = o[k], b = o[(k + 1) % n];
      final dx = b.x - a.x, dy = b.y - a.y;
      final l = math.sqrt(dx * dx + dy * dy);
      final nx = dy / l, ny = -dx / l;
      final base = pos.length ~/ 3;
      pos.addAll([a.x, a.y, z0, b.x, b.y, z0, b.x, b.y, z1, a.x, a.y, z1]);
      for (var q = 0; q < 4; q++) {
        nor.addAll([nx, ny, 0]);
      }
      idx.addAll([base, base + 1, base + 2, base, base + 2, base + 3]);
      face.addAll([faceNo, faceNo]);
      if (!curved) {
        faceNo++;
        edges.addAll([a.x, a.y, z0, a.x, a.y, z1]);
        segEdge.add(edgeNo++);
      }
    }
    if (curved) faceNo++;
  }
  return BodyMesh(
    bodyId: id,
    flags: BodyFlags.visible | flags,
    colorRgba: 0x9FB8D6FF,
    positions: Float32List.fromList(pos),
    normals: Float32List.fromList(nor),
    indices: Uint32List.fromList(idx),
    triFace: Int32List.fromList(face),
    edgePositions: Float32List.fromList(edges),
    segEdge: Int32List.fromList(segEdge),
    nFaces: faceNo,
    nEdges: edgeNo,
    bboxMin: mn,
    bboxMax: mx,
  );
}

class _MockScene implements Scene {
  _MockScene(this.version, this.bodies, this.sketches);
  @override
  final int version;
  @override
  final List<BodyMesh> bodies;
  @override
  final List<SketchWire> sketches;
  int _refs = 0;

  @override
  List<Datum> get datums => const [
        Datum(featureId: 0, type: 1, flags: 3, origin: [0, 0, 0], dir1: [1, 0, 0], dir2: [0, 1, 0], size: 50, ref: 'origin/xy'),
        Datum(featureId: 0, type: 1, flags: 3, origin: [0, 0, 0], dir1: [0, 1, 0], dir2: [0, 0, 1], size: 50, ref: 'origin/yz'),
        Datum(featureId: 0, type: 1, flags: 3, origin: [0, 0, 0], dir1: [1, 0, 0], dir2: [0, 0, 1], size: 50, ref: 'origin/xz'),
      ];

  @override
  List<SceneLight> get lights => const [];
  @override
  LightTracer? lightTracer() => null;

  @override
  String bodyRef(int bodyIndex) => 'body:${bodies[bodyIndex].bodyId}';
  @override
  String faceRef(int bodyIndex, int faceIndex) => 'face:${bodies[bodyIndex].bodyId}/$faceIndex';
  @override
  String edgeRef(int bodyIndex, int edgeIndex) => 'edge:${bodies[bodyIndex].bodyId}/$edgeIndex';
  @override
  FaceInfo faceInfo(int bodyIndex, int faceIndex) =>
      const FaceInfo(type: 'plane', planar: true); // у призмы мока все грани плоские
  @override
  void release() => _refs--;
}

// ---------------------------------------------------------------------------
// Сессия скетча (мок)
// ---------------------------------------------------------------------------

/// «Решатель» мока: применяет размеры напрямую, без системы уравнений.
class _MockSolver {
  _MockSolver(this.s, this.doc);
  final _SketchData s;
  final MockDocument doc;

  void applyAll() {
    for (final c in s.cons.values) {
      if (!c.type.isDimension || c.flags & SkConstraintFlags.driving == 0) {
        continue;
      }
      final p = doc._s.params.where((p) => p.id == c.paramId).firstOrNull;
      if (p == null) continue;
      double v;
      try {
        v = doc._eval(p.expr, p.dim);
      } catch (_) {
        continue;
      }
      apply(c, v);
    }
  }

  double measure(SkConstraintType t, List<int> refs) {
    final c = s.curves[refs.first];
    switch (t) {
      case SkConstraintType.radius:
        return c!.g[2];
      case SkConstraintType.diameter:
        return c!.g[2] * 2;
      case SkConstraintType.angle:
        final a = s.curves[refs[0]]!, b = s.curves[refs[1]]!;
        final t1 = math.atan2(a.g[3] - a.g[1], a.g[2] - a.g[0]);
        final t2 = math.atan2(b.g[3] - b.g[1], b.g[2] - b.g[0]);
        var d = (t2 - t1).abs() % math.pi;
        return d;
      default:
        if (c != null && c.type == SkEntityType.line) {
          return Vec2(c.g[0], c.g[1]).distanceTo(Vec2(c.g[2], c.g[3]));
        }
        final a = s.pointPos(refs[0]), b = s.pointPos(refs[1]);
        if (a == null || b == null) return 0;
        if (t == SkConstraintType.distanceX) return (b.x - a.x).abs();
        if (t == SkConstraintType.distanceY) return (b.y - a.y).abs();
        return a.distanceTo(b);
    }
  }

  void apply(_Con con, double v) {
    final c = s.curves[con.refs.first];
    if (c == null) return;
    switch (con.type) {
      case SkConstraintType.radius:
        c.g[2] = v;
      case SkConstraintType.diameter:
        c.g[2] = v / 2;
      case SkConstraintType.distance:
        if (c.type != SkEntityType.line) return;
        final rect = s.rects.where((r) => r.lines.contains(c.id)).firstOrNull;
        if (rect != null) {
          final k = rect.lines.indexOf(c.id);
          final horizontal = k == 0 || k == 2;
          final sx = rect.b.x >= rect.a.x ? 1 : -1;
          final sy = rect.b.y >= rect.a.y ? 1 : -1;
          rect.b = horizontal
              ? Vec2(rect.a.x + sx * v, rect.b.y)
              : Vec2(rect.b.x, rect.a.y + sy * v);
          _layoutRect(s, rect);
        } else {
          final a = Vec2(c.g[0], c.g[1]), b = Vec2(c.g[2], c.g[3]);
          final l = a.distanceTo(b);
          if (l == 0) return;
          final nb = a + (b - a) * (v / l);
          c.g = [a.x, a.y, nb.x, nb.y];
        }
      default:
    }
  }
}

void _layoutRect(_SketchData s, _Rect r) {
  final a = r.a, b = r.b;
  final c = [a, Vec2(b.x, a.y), b, Vec2(a.x, b.y)];
  for (var k = 0; k < 4; k++) {
    final l = s.curves[r.lines[k]];
    if (l == null) continue;
    final p = c[k], q = c[(k + 1) % 4];
    l.g = [p.x, p.y, q.x, q.y];
  }
}

class MockSketchSession implements SketchSession {
  MockSketchSession._(this._doc, this._f) : _s = _f.sketch!.copy();

  final MockDocument _doc;
  final _Feature _f;
  _SketchData _s;
  final _undo = <_SketchData>[];
  final _redo = <_SketchData>[];
  int _rev = 1;
  SkSnapshot? _snap;
  bool _closed = false;

  // перетаскивание
  _SketchData? _dragStart;
  List<int> _dragIds = const [];
  Vec2 _dragFrom = Vec2.zero;

  @override
  List<SketchPicture> pictures() => const [];
  @override
  int setPicture(CorePicture picture, Map<String, Object?> options, {int replace = 0}) =>
      _err(CoreStatus.internal, 'Картинки работают только с настоящим ядром');
  @override
  void unlinkPicture(int id) {}

  @override
  int get featureId => _f.id;

  @override
  SketchPlane get plane => SketchPlane.xy;

  int _newId() => _doc._s.nextId++;

  void _mut(void Function() f) {
    if (_closed) _err(CoreStatus.state, 'Сессия закрыта');
    _undo.add(_s.copy());
    if (_undo.length > 200) _undo.removeAt(0);
    _redo.clear();
    f();
    _MockSolver(_s, _doc).applyAll();
    _touch();
  }

  void _touch() {
    _rev++;
    _snap = null;
    _doc._dirty = true;
  }

  @override
  void undo() {
    if (_undo.isEmpty) return;
    _redo.add(_s);
    _s = _undo.removeLast();
    _touch();
  }

  @override
  void redo() {
    if (_redo.isEmpty) return;
    _undo.add(_s);
    _s = _redo.removeLast();
    _touch();
  }

  @override
  ({bool canUndo, bool canRedo}) get undoState =>
      (canUndo: _undo.isNotEmpty, canRedo: _redo.isNotEmpty);

  @override
  SkSnapshot get snapshot => _snap ??= _build();

  SkSnapshot _build() => _snapshotOf(_s, _doc, _rev);

  _Param? _paramOf(_Con c) =>
      _doc._s.params.where((p) => p.id == c.paramId).firstOrNull;

  int _con(SkConstraintType t, List<int> refs, {int flags = 0}) {
    final id = _newId();
    _s.cons[id] = _Con(id, t, refs, flags: flags);
    return id;
  }

  @override
  int addPoint(Vec2 p) {
    late int id;
    _mut(() {
      id = _newId();
      _s.points[id] = p;
    });
    return id;
  }

  @override
  int addLine(Vec2 a, Vec2 b) {
    if (a.distanceTo(b) < 1e-6) _err(CoreStatus.invalidArg, 'Нулевая длина');
    late int id;
    _mut(() {
      id = _newId();
      _s.curves[id] = _Curve(id, SkEntityType.line, [a.x, a.y, b.x, b.y],
          [_newId(), _newId()]);
    });
    return id;
  }

  @override
  int addCircle(Vec2 c, double r) {
    if (r <= 0) _err(CoreStatus.invalidArg, 'Нулевой радиус');
    late int id;
    _mut(() {
      id = _newId();
      _s.curves[id] =
          _Curve(id, SkEntityType.circle, [c.x, c.y, r], [_newId()]);
    });
    return id;
  }

  @override
  int addArc(Vec2 c, double r, double a0, double a1) {
    late int id;
    _mut(() {
      id = _newId();
      _s.curves[id] = _Curve(id, SkEntityType.arc, [c.x, c.y, r, a0, a1],
          [_newId(), _newId(), _newId()]);
    });
    return id;
  }

  @override
  int addArc3pt(Vec2 a, Vec2 m, Vec2 b) {
    // окружность через три точки
    final d = 2 * (a.x * (m.y - b.y) + m.x * (b.y - a.y) + b.x * (a.y - m.y));
    if (d.abs() < 1e-9) _err(CoreStatus.invalidArg, 'Точки на одной прямой');
    double sq(Vec2 p) => p.x * p.x + p.y * p.y;
    final cx = (sq(a) * (m.y - b.y) + sq(m) * (b.y - a.y) + sq(b) * (a.y - m.y)) / d;
    final cy = (sq(a) * (b.x - m.x) + sq(m) * (a.x - b.x) + sq(b) * (m.x - a.x)) / d;
    final c = Vec2(cx, cy);
    final r = c.distanceTo(a);
    var a0 = math.atan2(a.y - cy, a.x - cx);
    var a1 = math.atan2(b.y - cy, b.x - cx);
    final am = math.atan2(m.y - cy, m.x - cx);
    double norm(double v) => (v % (2 * math.pi) + 2 * math.pi) % (2 * math.pi);
    if (norm(am - a0) > norm(a1 - a0)) {
      final t = a0;
      a0 = a1;
      a1 = t;
    }
    return addArc(c, r, a0, a1);
  }

  @override
  List<int> addRect(Vec2 a, Vec2 b) {
    if ((a.x - b.x).abs() < 1e-6 || (a.y - b.y).abs() < 1e-6) {
      _err(CoreStatus.invalidArg, 'Вырожденный прямоугольник');
    }
    final ids = <int>[];
    _mut(() {
      for (var k = 0; k < 4; k++) {
        final id = _newId();
        _s.curves[id] =
            _Curve(id, SkEntityType.line, [0, 0, 0, 0], [_newId(), _newId()]);
        ids.add(id);
      }
      final r = _Rect(ids, a, b);
      _s.rects.add(r);
      _layoutRect(_s, r);
      for (var k = 0; k < 4; k++) {
        _con(SkConstraintType.coincident,
            [_s.curves[ids[k]]!.pts[1], _s.curves[ids[(k + 1) % 4]]!.pts[0]],
            flags: SkConstraintFlags.auto);
      }
      _con(SkConstraintType.horizontal, [ids[0]]);
      _con(SkConstraintType.horizontal, [ids[2]]);
      _con(SkConstraintType.vertical, [ids[1]]);
      _con(SkConstraintType.vertical, [ids[3]]);
    });
    return ids;
  }

  @override
  List<int> addRectCenter(Vec2 center, Vec2 corner) {
    final a = center * 2 - corner;
    final ids = addRect(a, corner);
    late int diag, mid;
    _mut(() {
      diag = _newId();
      _s.curves[diag] = _Curve(diag, SkEntityType.line,
          [a.x, a.y, corner.x, corner.y], [_newId(), _newId()],
          construction: true);
      mid = _newId();
      _s.points[mid] = center;
      _con(SkConstraintType.midpoint, [mid, diag]);
    });
    return [...ids, mid];
  }

  @override
  List<int> addRect3pt(Vec2 a, Vec2 b, Vec2 c) {
    final ab = b - a;
    final l = ab.length;
    if (l < 1e-6) _err(CoreStatus.invalidArg, 'Нулевая сторона');
    final n = Vec2(-ab.y / l, ab.x / l);
    final w = (c.x - a.x) * n.x + (c.y - a.y) * n.y;
    if (w.abs() < 1e-6) _err(CoreStatus.invalidArg, 'Нулевая ширина');
    final d = b + n * w, e = a + n * w;
    final pts = [a, b, d, e];
    final ids = <int>[];
    _mut(() {
      for (var k = 0; k < 4; k++) {
        final p = pts[k], q = pts[(k + 1) % 4];
        final id = _newId();
        _s.curves[id] =
            _Curve(id, SkEntityType.line, [p.x, p.y, q.x, q.y], [_newId(), _newId()]);
        ids.add(id);
      }
      for (var k = 0; k < 4; k++) {
        _con(SkConstraintType.coincident,
            [_s.curves[ids[k]]!.pts[1], _s.curves[ids[(k + 1) % 4]]!.pts[0]],
            flags: SkConstraintFlags.auto);
      }
      _con(SkConstraintType.parallel, [ids[0], ids[2]]);
      _con(SkConstraintType.parallel, [ids[1], ids[3]]);
      _con(SkConstraintType.perpendicular, [ids[0], ids[1]]);
    });
    return ids;
  }

  @override
  void delete(List<int> ids) => _mut(() {
        final all = ids.toSet();
        for (final id in ids) {
          final c = _s.curves.remove(id);
          if (c != null) all.addAll(c.pts);
          _s.points.remove(id);
          _s.cons.remove(id);
        }
        _s.rects.removeWhere((r) => r.lines.any(all.contains));
        _inheritFromDeletedPoints(all);
        final dead = _s.cons.values
            .where((c) => c.refs.any(all.contains))
            .map((c) => c.id)
            .toList();
        for (final id in dead) {
          final c = _s.cons.remove(id)!;
          _doc._s.params.removeWhere((p) => p.id == c.paramId);
        }
      });

  /// Удаляемая точка, совмещённая с оставшейся, передаёт ей свои
  /// ограничения: сторона прямоугольника на отрезке удалена — освободившиеся
  /// углы остаются на отрезке (как в ядре).
  void _inheritFromDeletedPoints(Set<int> del) {
    final heir = <int, int>{};
    for (final c in _s.cons.values) {
      if (c.type != SkConstraintType.coincident || c.refs.length != 2) continue;
      final a = c.refs[0], b = c.refs[1];
      if (del.contains(a) && !del.contains(b)) heir.putIfAbsent(a, () => b);
      if (del.contains(b) && !del.contains(a)) heir.putIfAbsent(b, () => a);
    }
    if (heir.isEmpty) return;
    String key(SkConstraintType t, List<int> refs) =>
        '${t.code}:${(List.of(refs)..sort()).join(',')}';
    final have = {
      for (final c in _s.cons.values)
        if (!c.refs.any(del.contains)) key(c.type, c.refs),
    };
    for (final c in List.of(_s.cons.values)) {
      if (!c.refs.any(heir.containsKey)) continue;
      final refs = [for (final r in c.refs) heir[r] ?? r];
      if (refs.any(del.contains)) continue;
      if (refs.length >= 2 && refs.every((r) => r == refs.first)) continue;
      if (!have.add(key(c.type, refs))) continue;
      _s.cons[c.id] = _Con(c.id, c.type, refs,
          flags: c.flags, label: c.label, paramId: c.paramId);
    }
  }

  // --- 0.8: составные примитивы и копии (упрощённо, без ограничений) ---

  @override
  List<int> addPolygon(Vec2 center, Vec2 v, int n, {bool inscribed = true}) {
    if (n < 3 || n > 64) _err(CoreStatus.invalidArg, 'Сторон 3…64');
    final d = v - center;
    final a0 = math.atan2(d.y, d.x);
    final r = inscribed ? d.length : d.length / math.cos(math.pi / n);
    final start = inscribed ? a0 : a0 - math.pi / n;
    Vec2 at(int k) => Vec2(center.x + r * math.cos(start + 2 * math.pi * k / n),
        center.y + r * math.sin(start + 2 * math.pi * k / n));
    final ids = [for (var k = 0; k < n; k++) addLine(at(k), at(k + 1))];
    final circ = addCircle(center, inscribed ? r : d.length);
    setConstruction([circ], true);
    return [...ids, circ];
  }

  @override
  List<int> addSlot(Vec2 a, Vec2 b, double width) {
    final d = b - a;
    final l = d.length;
    if (l < 1e-9 || width <= 0) _err(CoreStatus.invalidArg, 'Вырожденный паз');
    final ang = math.atan2(d.y, d.x), h = width / 2;
    final nrm = Vec2(-d.y / l * h, d.x / l * h);
    final l1 = addLine(a - nrm, b - nrm);
    final arcB = addArc(b, h, ang - math.pi / 2, ang + math.pi / 2);
    final l2 = addLine(b + nrm, a + nrm);
    final arcA = addArc(a, h, ang + math.pi / 2, ang + 3 * math.pi / 2);
    final mid = addLine(a, b);
    setConstruction([mid], true);
    return [l1, arcB, l2, arcA, mid];
  }

  @override
  List<int> addArcSlot(Vec2 center, double r, double a0, double a1, double width) {
    final h = width / 2;
    if (h >= r || width <= 0) _err(CoreStatus.invalidArg, 'Вырожденный паз');
    Vec2 p(double rr, double a) => Vec2(center.x + rr * math.cos(a), center.y + rr * math.sin(a));
    final outer = addArc(center, r + h, a0, a1);
    final end1 = addArc(p(r, a1), h, a1, a1 + math.pi);
    final inner = addArc(center, r - h, a0, a1);
    final end0 = addArc(p(r, a0), h, a0 + math.pi, a0 + 2 * math.pi);
    final mid = addArc(center, r, a0, a1);
    setConstruction([mid], true);
    return [outer, end1, inner, end0, mid];
  }

  /// Копия кривых с преобразованием точки [f] (и угла [fa] для дуг).
  List<int> _copy(List<int> ids, Vec2 Function(Vec2) f, {bool reflect = false}) {
    final out = <int>[];
    for (final id in ids) {
      final c = _s.curves[id];
      if (c == null) continue;
      switch (c.type) {
        case SkEntityType.line:
          out.add(addLine(f(Vec2(c.g[0], c.g[1])), f(Vec2(c.g[2], c.g[3]))));
        case SkEntityType.circle:
          out.add(addCircle(f(Vec2(c.g[0], c.g[1])), c.g[2]));
        case SkEntityType.arc:
          final cc = Vec2(c.g[0], c.g[1]), r = c.g[2];
          Vec2 e(double a) => f(Vec2(cc.x + r * math.cos(a), cc.y + r * math.sin(a)));
          final nc = f(cc);
          double ang(Vec2 q) => math.atan2(q.y - nc.y, q.x - nc.x);
          final s0 = ang(e(c.g[3])), s1 = ang(e(c.g[4]));
          out.add(reflect ? addArc(nc, r, s1, s0) : addArc(nc, r, s0, s1));
        default:
      }
      if (c.construction && out.isNotEmpty) setConstruction([out.last], true);
    }
    return out;
  }

  @override
  List<int> mirror(List<int> ids, int axisLine) {
    Vec2 o, d;
    if (axisLine == SketchAxis.horizontal) {
      o = Vec2.zero;
      d = const Vec2(1, 0);
    } else if (axisLine == SketchAxis.vertical) {
      o = Vec2.zero;
      d = const Vec2(0, 1);
    } else {
      final c = _s.curves[axisLine];
      if (c == null || c.type != SkEntityType.line) _err(CoreStatus.invalidArg, 'Ось — отрезок');
      o = Vec2(c.g[0], c.g[1]);
      final v = Vec2(c.g[2], c.g[3]) - o;
      d = v * (1 / v.length);
    }
    Vec2 f(Vec2 p) {
      final q = p - o;
      final t = q.x * d.x + q.y * d.y;
      return o + d * (2 * t) - q;
    }
    return _copy(ids.where((i) => i != axisLine).toList(), f, reflect: true);
  }

  @override
  List<int> patternCircular(List<int> ids, Vec2 center, int count, double angle) {
    final full = (angle - 2 * math.pi).abs() < 1e-9;
    final step = full ? angle / count : angle / (count - 1);
    final out = <int>[];
    for (var k = 1; k < count; k++) {
      final a = step * k, ca = math.cos(a), sa = math.sin(a);
      out.addAll(_copy(ids, (p) {
        final q = p - center;
        return Vec2(center.x + q.x * ca - q.y * sa, center.y + q.x * sa + q.y * ca);
      }));
    }
    return out;
  }

  @override
  List<int> patternPath(List<int> ids, List<int> path, int count, double spacing, {bool align = false}) =>
      throw const CoreException(CoreStatus.internal, 'Массив по пути — только в ядре');

  @override
  List<SkPattern> patterns() => const [];

  @override
  Map<String, Object?> pattern(List<int> ids, int kind, Map<String, Object?> params) =>
      throw const CoreException(CoreStatus.internal, 'Массив с функциями — только в ядре');

  @override
  Map<String, Object?> patternUpdate(int patternId, Map<String, Object?> patch) =>
      throw const CoreException(CoreStatus.internal, 'Массив с функциями — только в ядре');

  static const _only = CoreException(CoreStatus.internal, 'Правка — только в ядре');
  @override
  List<int> addEllipse(Vec2 center, Vec2 majorEnd, double minor) => throw _only;
  @override
  List<int> addEllipseArc(Vec2 center, Vec2 majorEnd, double minor, double t0, double t1) => throw _only;
  @override
  int addSpline(List<Vec2> pts, {bool fit = true}) => throw _only;
  @override
  int addConic(Vec2 p0, Vec2 p1, Vec2 apex, double rho) => throw _only;
  @override
  int addBlend(int c1, Vec2 near1, int c2, Vec2 near2) => throw _only;
  @override
  Map<String, Object?> trim(int curve, Vec2 at) => throw _only;
  @override
  Map<String, Object?> extend(int curve, Vec2 at) => throw _only;
  @override
  Map<String, Object?> breakAt(int curve, Vec2 at) => throw _only;
  @override
  List<int> filletCorner(int a, int b, double r) => throw _only;
  @override
  List<int> chamferCorner(int a, int b, double d1, double d2) => throw _only;
  @override
  Map<String, Object?> offset(List<int> ids, double dist, Vec2 side) => throw _only;
  @override
  List<int> transform(List<int> ids, {Vec2 move = const Vec2(0, 0), double angle = 0, Vec2 center = const Vec2(0, 0), double scale = 1, bool copy = false}) =>
      throw _only;

  @override
  void unlinkPattern(int patternId) {}

  @override
  List<int> patternGrid(List<int> ids, Vec2 d1, int n1, double step1, Vec2 d2, int n2, double step2) {
    final u = d1 * (1 / d1.length), v = d2 * (1 / d2.length);
    final out = <int>[];
    for (var i = 0; i < n1; i++) {
      for (var j = 0; j < n2; j++) {
        if (i == 0 && j == 0) continue;
        final off = u * (step1 * i) + v * (step2 * j);
        out.addAll(_copy(ids, (p) => p + off));
      }
    }
    return out;
  }

  @override
  List<int> chain(int id) => SketchTopology.of(snapshot).pathOf(id).toList();

  @override
  ProjectResult projectEdges(List<String> refs, {bool passive = false}) => const ProjectResult([], []);

  @override
  void unexternal(List<int> ids) {}

  @override
  void setProjectionPassive(List<int> ids, bool passive) {}

  @override
  List<SkProjection> projections() => const [];

  @override
  ReplaceResult replaceRefs(int from, int to) => const ReplaceResult([], []);

  @override
  void setConstruction(List<int> ids, bool on) => _mut(() {
        for (final id in ids) {
          _s.curves[id]?.construction = on;
        }
      });

  @override
  int addConstraint(SkConstraintType type, List<int> refs) {
    if (type.isDimension) _err(CoreStatus.invalidArg, 'Это размер');
    if (_s.dof == 0) {
      throw CoreException(CoreStatus.overconstrained, 'Слишком много ограничений',
          items: [
            for (final c in _s.cons.values.take(2)) {'constraint': c.id}
          ]);
    }
    late int id;
    _mut(() => id = _con(type, refs));
    return id;
  }

  @override
  int addDimension(SkConstraintType type, List<int> refs,
      {String? expr, bool driving = true, required Vec2 label}) {
    final solver = _MockSolver(_s, _doc);
    final dim = type == SkConstraintType.angle ? ValueDim.angle : ValueDim.length;
    final measured = solver.measure(type, refs);
    final e = expr ??
        (dim == ValueDim.angle
            ? '${(measured * 180 / math.pi).toStringAsFixed(2)} deg'
            : '${measured.toStringAsFixed(2)} mm');
    _doc.evalExpr(e, expected: dim);
    if (driving && _s.dof == 0) {
      throw CoreException(CoreStatus.overconstrained, 'Слишком много ограничений',
          items: [
            for (final c in _s.cons.values.where((c) => c.type.isDimension).take(2))
              {'constraint': c.id}
          ]);
    }
    late int id;
    _mut(() {
      id = _newId();
      final pid = _newId();
      _doc._s.params.add(_Param(pid, 'd${_doc._s.nextD++}',
          ParamKind.dimension, e,
          owner: _f.id, dim: dim));
      _s.cons[id] = _Con(id, type, refs,
          flags: driving ? SkConstraintFlags.driving : 0,
          label: label,
          paramId: pid);
    });
    return id;
  }

  _Con _conById(int id) => _s.cons[id] ??
      _err(CoreStatus.notFound, 'Ограничение $id не найдено');

  @override
  void setDimensionExpr(int constraintId, String expr) {
    final c = _conById(constraintId);
    final p = _paramOf(c)!;
    _doc.evalExpr(expr, expected: p.dim);
    _mut(() => p.expr = expr);
  }

  @override
  void setDimensionDriving(int constraintId, bool driving) => _mut(() {
        final c = _conById(constraintId);
        c.flags = driving
            ? c.flags | SkConstraintFlags.driving
            : c.flags & ~SkConstraintFlags.driving;
      });

  @override
  void setDimensionLabel(int constraintId, Vec2 at) {
    _conById(constraintId).label = at;
    _touch();
  }

  @override
  void deleteConstraints(List<int> ids) => _mut(() {
        for (final id in ids) {
          final c = _s.cons.remove(id);
          if (c != null) _doc._s.params.removeWhere((p) => p.id == c.paramId);
        }
      });

  @override
  List<SkConstraintType> applicableConstraints(List<int> ids) {
    final types = [
      for (final id in ids)
        _s.curves[id]?.type ??
            (_s.pointPos(id) != null ? SkEntityType.point : null)
    ];
    if (types.contains(null)) return const [];
    final lines = types.where((t) => t == SkEntityType.line).length;
    final circ = types
        .where((t) => t == SkEntityType.circle || t == SkEntityType.arc)
        .length;
    final pts = types.where((t) => t == SkEntityType.point).length;
    if (ids.length == 1 && lines == 1) {
      return const [
        SkConstraintType.horizontal,
        SkConstraintType.vertical,
        SkConstraintType.fix
      ];
    }
    if (ids.length == 1) return const [SkConstraintType.fix];
    if (ids.length == 2 && lines == 2) {
      return const [
        SkConstraintType.parallel,
        SkConstraintType.perpendicular,
        SkConstraintType.equal,
        SkConstraintType.collinear,
        SkConstraintType.angle,
      ];
    }
    if (ids.length == 2 && circ == 2) {
      return const [
        SkConstraintType.concentric,
        SkConstraintType.equal,
        SkConstraintType.tangent
      ];
    }
    if (ids.length == 2 && lines == 1 && circ == 1) {
      return const [SkConstraintType.tangent];
    }
    if (ids.length == 2 && pts == 2) {
      return const [
        SkConstraintType.coincident,
        SkConstraintType.horizontal,
        SkConstraintType.vertical
      ];
    }
    if (ids.length == 2 && pts == 1) {
      return const [SkConstraintType.pointOnCurve, SkConstraintType.midpoint];
    }
    if (ids.length == 3 && pts == 2 && lines == 1) {
      return const [SkConstraintType.symmetric];
    }
    return const [];
  }

  // --- перетаскивание ---

  @override
  void dragBegin(List<int> ids, Vec2 at) {
    _dragStart = _s.copy();
    _dragIds = ids;
    _dragFrom = at;
  }

  @override
  void dragMove(Vec2 at) {
    final start = _dragStart;
    if (start == null) _err(CoreStatus.state, 'Перетаскивание не начато');
    _s = start.copy();
    final d = at - _dragFrom;
    for (final id in _dragIds) {
      final c = _s.curves[id];
      if (c != null) {
        final rect = _s.rects.where((r) => r.lines.contains(id)).firstOrNull;
        if (rect != null) {
          rect.a = rect.a + d;
          rect.b = rect.b + d;
          _layoutRect(_s, rect);
          continue;
        }
        c.g[0] += d.x;
        c.g[1] += d.y;
        if (c.type == SkEntityType.line) {
          c.g[2] += d.x;
          c.g[3] += d.y;
        }
        continue;
      }
      if (_s.points.containsKey(id)) {
        _s.points[id] = at;
        continue;
      }
      // зависимая точка: конец отрезка или центр
      for (final c in _s.curves.values) {
        final k = c.pts.indexOf(id);
        if (k < 0) continue;
        final rect = _s.rects.where((r) => r.lines.contains(c.id)).firstOrNull;
        if (rect != null) {
          final li = rect.lines.indexOf(c.id);
          final corner = (li + k) % 4; // 0:a 1:(b.x,a.y) 2:b 3:(a.x,b.y)
          switch (corner) {
            case 0:
              rect.a = at;
            case 1:
              rect.b = Vec2(at.x, rect.b.y);
              rect.a = Vec2(rect.a.x, at.y);
            case 2:
              rect.b = at;
            default:
              rect.a = Vec2(at.x, rect.a.y);
              rect.b = Vec2(rect.b.x, at.y);
          }
          _layoutRect(_s, rect);
        } else if (c.type == SkEntityType.line) {
          c.g[k * 2] = at.x;
          c.g[k * 2 + 1] = at.y;
        } else if (k == 0) {
          c.g[0] = at.x;
          c.g[1] = at.y;
        }
      }
    }
    _MockSolver(_s, _doc).applyAll();
    _rev++;
    _snap = null;
  }

  @override
  void dragEnd({bool commit = true}) {
    final start = _dragStart;
    if (start == null) return;
    _dragStart = null;
    if (commit) {
      _undo.add(start);
      _redo.clear();
      _doc._dirty = true;
    } else {
      _s = start;
    }
    _touch();
  }

  // --- привязки и выбор ---

  @override
  Snap snap(Vec2 at, double radius,
      {Vec2? from, List<int> exclude = const []}) {
    final ex = exclude.toSet();
    Snap best = Snap.none;
    var bestD = radius;
    void consider(SnapKind k, int target, Vec2 p) {
      final d = p.distanceTo(at);
      if (d <= bestD) {
        bestD = d;
        best = Snap(k, target, p);
      }
    }

    consider(SnapKind.origin, kSkOrigin, Vec2.zero);
    for (final c in _s.curves.values) {
      if (ex.contains(c.id)) continue;
      switch (c.type) {
        case SkEntityType.line:
          consider(SnapKind.point, c.pts[0], Vec2(c.g[0], c.g[1]));
          consider(SnapKind.point, c.pts[1], Vec2(c.g[2], c.g[3]));
          if (best.isNone) {
            consider(SnapKind.midpoint, c.id,
                Vec2((c.g[0] + c.g[2]) / 2, (c.g[1] + c.g[3]) / 2));
          }
        case SkEntityType.circle:
        case SkEntityType.arc:
          consider(SnapKind.center, c.pts[0], Vec2(c.g[0], c.g[1]));
        default:
      }
    }
    for (final e in _s.points.entries) {
      if (!ex.contains(e.key)) consider(SnapKind.point, e.key, e.value);
    }
    if (!best.isNone || from == null) return best;
    final tol = radius * 0.5;
    if ((at.y - from.y).abs() < tol) {
      return Snap(SnapKind.horizontal, 0, Vec2(at.x, from.y));
    }
    if ((at.x - from.x).abs() < tol) {
      return Snap(SnapKind.vertical, 0, Vec2(from.x, at.y));
    }
    return Snap.none;
  }

  @override
  int? applySnap(int pointId, Snap snap) {
    if (snap.isNone) return null;
    // мок: ограничения создаём только для совпадений, без решения
    if (snap.kind == SnapKind.point ||
        snap.kind == SnapKind.center ||
        snap.kind == SnapKind.origin) {
      late int id;
      _mut(() => id = _con(SkConstraintType.coincident, [pointId, snap.target],
          flags: SkConstraintFlags.auto));
      return id;
    }
    return null;
  }

  static double _segDist(Vec2 p, Vec2 a, Vec2 b) {
    final ab = b - a;
    final l2 = ab.x * ab.x + ab.y * ab.y;
    if (l2 == 0) return p.distanceTo(a);
    final t = (((p.x - a.x) * ab.x + (p.y - a.y) * ab.y) / l2).clamp(0.0, 1.0);
    return p.distanceTo(a + ab * t);
  }

  double _curveDist(_Curve c, Vec2 p) => switch (c.type) {
        SkEntityType.line =>
          _segDist(p, Vec2(c.g[0], c.g[1]), Vec2(c.g[2], c.g[3])),
        _ => (p.distanceTo(Vec2(c.g[0], c.g[1])) - c.g[2]).abs(),
      };

  @override
  List<int> pick(Vec2 at, double radius, {int filter = PickFilter.all}) {
    final hits = <(double, int, int)>[]; // (приоритет, дистанция, id)
    if (filter & PickFilter.points != 0) {
      final pts = {..._s.dependentPoints(), ..._s.points};
      for (final e in pts.entries) {
        final d = e.value.distanceTo(at);
        if (d <= radius * 0.6) hits.add((0 + d / radius, 0, e.key));
      }
    }
    if (filter & PickFilter.curves != 0) {
      for (final c in _s.curves.values) {
        final d = _curveDist(c, at);
        if (d <= radius) hits.add((1 + d / radius, 0, c.id));
      }
    }
    if (filter & PickFilter.constraints != 0) {
      for (final c in _s.cons.values) {
        if (!c.type.isDimension) continue;
        final d = c.label.distanceTo(at);
        if (d <= radius * 1.2) hits.add((0.5 + d / radius, 0, c.id));
      }
    }
    hits.sort((a, b) => a.$1.compareTo(b.$1));
    return [for (final h in hits) h.$3];
  }

  @override
  List<int> pickRect(Vec2 a, Vec2 b, {bool window = true}) {
    final x0 = math.min(a.x, b.x), x1 = math.max(a.x, b.x);
    final y0 = math.min(a.y, b.y), y1 = math.max(a.y, b.y);
    bool inside(Vec2 p) => p.x >= x0 && p.x <= x1 && p.y >= y0 && p.y <= y1;
    final out = <int>[];
    for (final c in _s.curves.values) {
      final List<Vec2> probe = switch (c.type) {
        SkEntityType.line => [Vec2(c.g[0], c.g[1]), Vec2(c.g[2], c.g[3])],
        _ => [
            for (var k = 0; k < 8; k++)
              Vec2(c.g[0] + c.g[2] * math.cos(k * math.pi / 4),
                  c.g[1] + c.g[2] * math.sin(k * math.pi / 4))
          ],
      };
      if (window ? probe.every(inside) : probe.any(inside)) out.add(c.id);
    }
    for (final e in _s.points.entries) {
      if (inside(e.value)) out.add(e.key);
    }
    return out;
  }

  @override
  List<SkDimensionText> dimensions() => _dimensionsOf(_s, _doc);

  @override
  List<SkProfile> profiles() => _profiles(_s);

  @override
  String? profileAt(Vec2 at) {
    SkProfile? best;
    for (final p in profiles()) {
      if (_inPoly(at, p.outer) && (best == null || p.area < best.area)) {
        best = p;
      }
    }
    return best?.id;
  }

  static bool _inPoly(Vec2 p, List<Vec2> poly) {
    var inside = false;
    for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
      final a = poly[i], b = poly[j];
      if ((a.y > p.y) != (b.y > p.y) &&
          p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x) {
        inside = !inside;
      }
    }
    return inside;
  }

  @override
  void close({bool commit = true}) {
    if (_closed) return;
    _closed = true;
    _doc._session = null;
    if (commit && _undo.isNotEmpty) {
      _doc._edit('Скетч ${_f.name}', () {
        final f = _doc._s.features.firstWhere((x) => x.id == _f.id);
        f.sketch = _s;
      });
    } else if (!commit) {
      // правки параметров размеров в моке живут в документе; откатываем их
      _doc._changed();
    }
  }
}

SkSnapshot _snapshotOf(_SketchData s, MockDocument doc, int rev) {
    final dof = s.dof;
    final full = dof == 0 ? SkEntityFlags.fullyConstrained : 0;
    final ents = <SkEntity>[];
    final dep = s.dependentPoints();
    for (final c in s.curves.values) {
      final f = (c.construction ? SkEntityFlags.construction : 0) | full;
      ents.add(SkEntity(
          id: c.id, type: c.type, flags: f, pts: c.pts, g: List.of(c.g)));
    }
    for (final e in dep.entries) {
      ents.add(SkEntity(
          id: e.key,
          type: SkEntityType.point,
          flags: SkEntityFlags.dependent | full,
          g: [e.value.x, e.value.y]));
    }
    for (final e in s.points.entries) {
      ents.add(SkEntity(
          id: e.key,
          type: SkEntityType.point,
          flags: full,
          g: [e.value.x, e.value.y]));
    }
    final solver = _MockSolver(s, doc);
    return SkSnapshot(
      revision: rev,
      solveStatus: dof == 0 ? SolveStatus.ok : SolveStatus.under,
      dof: dof,
      entities: ents,
      constraints: [
        for (final c in s.cons.values)
          SkConstraint(
            id: c.id,
            type: c.type,
            flags: c.flags |
                (c.type.isDimension &&
                        MockDocument._isFormula(doc._s.params.where((p) => p.id == c.paramId).firstOrNull?.expr ?? '0')
                    ? SkConstraintFlags.formula
                    : 0),
            refs: c.refs,
            value: c.type.isDimension ? solver.measure(c.type, c.refs) : 0,
            label: c.label,
            paramId: c.paramId,
          )
      ],
      solveMs: 0.1,
    );
  }


List<SkDimensionText> _dimensionsOf(_SketchData s, MockDocument doc) => [
      for (final c in s.cons.values)
        if (c.type.isDimension)
          () {
            final p = doc._s.params.firstWhere((p) => p.id == c.paramId);
            final v = _MockSolver(s, doc).measure(c.type, c.refs);
            return SkDimensionText(
              id: c.id,
              paramId: p.id,
              name: p.name,
              expr: p.expr,
              value: v,
              display: doc.formatValue(v, p.dim),
              driving: c.flags & SkConstraintFlags.driving != 0,
              formula: MockDocument._isFormula(p.expr),
            );
          }()
    ];

// ---------------------------------------------------------------------------
// Ядро (мок)
// ---------------------------------------------------------------------------

/// Файловый ввод-вывод мока: в приложении — dart:io, в тестах — память.
abstract class FileStore {
  Future<void> write(String path, List<int> bytes);
  Future<List<int>> read(String path);
  Future<List<String>> list(String dir);
  Future<void> delete(String path);
}

class MemoryStore implements FileStore {
  final files = <String, List<int>>{};
  @override
  Future<void> write(String path, List<int> bytes) async =>
      files[path] = List.of(bytes);
  @override
  Future<List<int>> read(String path) async =>
      files[path] ?? _err(CoreStatus.io, 'Нет файла $path');
  @override
  Future<List<String>> list(String dir) async =>
      files.keys.where((k) => k.startsWith(dir)).toList();
  @override
  Future<void> delete(String path) async => files.remove(path);
}

class MockCore implements BlueSketchCore {
  /// Почему вместо настоящего ядра работает заглушка (ошибка загрузки);
  /// null — заглушку выбрали намеренно (тесты, веб, BLUESKETCH_MOCK).
  static String? fallbackReason;

  MockCore({FileStore? io}) : io = io ?? MemoryStore();

  final FileStore io;
  final _events = StreamController<CoreEvent>.broadcast(sync: false);
  int _nextDoc = 1;

  void _emit(CoreEventKind k, int doc, int a, int b) {
    if (!_events.isClosed) _events.add(CoreEvent(k, doc, a, b));
  }

  @override
  CorePicture openSvg(Uint8List text) => _err(CoreStatus.internal, 'Картинки работают только с настоящим ядром');
  @override
  CorePicture openPixels(Uint8List rgba, int width, int height) => openSvg(rgba);

  @override
  int get apiVersion => 100;
  @override
  bool get has3d => true;
  @override
  Future<void> init({String? cacheDir, bool lowMemory = false}) async {}
  @override
  void setLowMemoryMode(bool on) {}
  @override
  void trimMemory(int level) {}
  @override
  Stream<CoreEvent> get events => _events.stream;

  @override
  CoreDocument newDocument({String? name, String units = 'mm'}) =>
      MockDocument._(this, _DocState(name ?? 'Без имени', units), _nextDoc++);

  @override
  Future<(CoreDocument, OpenFlags)> open(String path) async =>
      openBuffer(Uint8List.fromList(await io.read(path)));

  @override
  Future<(CoreDocument, OpenFlags)> openBuffer(Uint8List bytes) async {
    try {
      final j = jsonDecode(utf8.decode(bytes)) as Map;
      if (j['format'] != 'bluesketch-mock') throw const FormatException();
      final doc = MockDocument._(this, _DocState.fromJson(j), _nextDoc++);
      return (doc, const OpenFlags(0));
    } on FormatException {
      throw const CoreException(CoreStatus.format, 'Не файл .bsk');
    }
  }

  @override
  Future<FileInfo> peek(String path) async {
    final j = jsonDecode(utf8.decode(await io.read(path))) as Map;
    final s = _DocState.fromJson(j);
    return FileInfo(
      name: s.name,
      units: s.units,
      modified: s.modified,
      featureCount: s.features.length,
      has3d: s.features.any((f) => f.type != FeatureType.sketch),
      hasThumbnail: s.thumbnail != null,
    );
  }

  @override
  Future<Uint8List?> thumbnail(String path) async {
    final j = jsonDecode(utf8.decode(await io.read(path))) as Map;
    final t = j['thumbnail'] as String?;
    return t == null ? null : base64Decode(t);
  }

  @override
  void shutdown() => _events.close();
}
