/// Dart-контракт интерфейса с ядром BlueSketch.
///
/// Повторяет C ABI v0.2.0 (bluesketch/core/include/bluesketch.h,
/// bluesketch/docs/ffi-api.md) по смыслу, но в идиомах Dart:
/// ошибки — [CoreException], JSON — разобранные классы, указатели
/// снимков — типизированные списки. Реализации:
/// * MockCore (mock_core.dart) — заглушка для разработки UI;
/// * FfiCore (позже) — dart:ffi + ffigen поверх libbluesketch.
///
/// Виджеты знают только этот файл.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'paint.dart';
import 'picture.dart';
export 'paint.dart';
export 'picture.dart';

// ---------------------------------------------------------------------------
// Общие типы
// ---------------------------------------------------------------------------

/// bs_status_e
enum CoreStatus {
  ok(0),
  invalidArg(-1),
  notFound(-2),
  parse(-3),
  units(-4),
  cycle(-5),
  forwardRef(-6),
  nameTaken(-7),
  inUse(-8),
  overconstrained(-9),
  redundant(-10),
  solveFailed(-11),
  dependency(-12),
  io(-13),
  format(-14),
  readOnly(-15),
  no3d(-16),
  busy(-17),
  cancelled(-18),
  state(-19),
  internal(-100);

  const CoreStatus(this.code);
  final int code;

  static CoreStatus of(int code) =>
      values.firstWhere((s) => s.code == code, orElse: () => internal);
}

/// Ошибка вызова ядра: bs_last_error_json.
class CoreException implements Exception {
  const CoreException(this.status, this.message,
      {this.pos, this.len, this.items = const []});
  final CoreStatus status;
  final String message;

  /// Позиция ошибки в выражении (UTF-16, как в Dart String).
  final int? pos;
  final int? len;

  /// Зависит от кода: места использования, конфликтующие ограничения,
  /// мешающие операции, цепочка цикла.
  final List<Map<String, Object?>> items;

  bool get notImplemented =>
      status == CoreStatus.internal && message.contains('not implemented');

  @override
  String toString() => 'CoreException(${status.name}): $message';
}

class Vec2 {
  const Vec2(this.x, this.y);
  final double x;
  final double y;

  static const zero = Vec2(0, 0);

  Vec2 operator +(Vec2 o) => Vec2(x + o.x, y + o.y);
  Vec2 operator -(Vec2 o) => Vec2(x - o.x, y - o.y);
  Vec2 operator *(double k) => Vec2(x * k, y * k);
  double get length => math.sqrt(x * x + y * y);
  double distanceTo(Vec2 o) => (this - o).length;

  @override
  bool operator ==(Object other) =>
      other is Vec2 && other.x == x && other.y == y;
  @override
  int get hashCode => Object.hash(x, y);
  @override
  String toString() => '(${x.toStringAsFixed(2)}, ${y.toStringAsFixed(2)})';
}

/// bs_dim_e
enum ValueDim {
  none(0),
  length(1),
  angle(2),
  any(-1);

  const ValueDim(this.code);
  final int code;
  static ValueDim of(int c) =>
      values.firstWhere((d) => d.code == c, orElse: () => none);
}

/// bs_value
class CoreValue {
  const CoreValue(this.value, this.dim);
  final double value; // мм или радианы
  final ValueDim dim;
}

// ---------------------------------------------------------------------------
// События
// ---------------------------------------------------------------------------

/// bs_event_e
enum CoreEventKind {
  docChanged(1),
  recomputeStarted(2),
  recomputeProgress(3),
  recomputeDone(4),
  sceneUpdated(5),
  jobProgress(6),
  jobDone(7),
  previewDone(8),
  log(9);

  const CoreEventKind(this.code);
  final int code;
  static CoreEventKind? of(int c) {
    for (final v in values) {
      if (v.code == c) return v;
    }
    return null;
  }
}

class CoreEvent {
  const CoreEvent(this.kind, this.docId, this.a, this.b);
  final CoreEventKind kind;
  final int docId;
  final int a;
  final int b;
}

// ---------------------------------------------------------------------------
// Файл и документ
// ---------------------------------------------------------------------------

/// bs_file_peek_json
class FileInfo {
  const FileInfo({
    required this.name,
    required this.units,
    required this.modified,
    this.formatVersion = 1,
    this.appVersion = '',
    this.featureCount = 0,
    this.has3d = false,
    this.hasThumbnail = false,
  });
  final String name;
  final String units;
  final DateTime modified;
  final int formatVersion;
  final String appVersion;
  final int featureCount;
  final bool has3d;
  final bool hasThumbnail;

  factory FileInfo.fromJson(Map<String, Object?> j) => FileInfo(
        name: j['name'] as String? ?? '',
        units: j['units'] as String? ?? 'mm',
        modified: DateTime.tryParse(j['modified'] as String? ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0),
        formatVersion: (j['format_version'] as num?)?.toInt() ?? 1,
        appVersion: j['app_version'] as String? ?? '',
        featureCount: (j['feature_count'] as num?)?.toInt() ?? 0,
        has3d: j['has_3d'] as bool? ?? false,
        hasThumbnail: j['has_thumbnail'] as bool? ?? false,
      );
}

class OpenFlags {
  const OpenFlags(this.bits);
  final int bits;
  bool get readOnlyNewer => bits & 1 != 0;
  bool get cacheUsed => bits & 2 != 0;
  bool get recovered => bits & 4 != 0;
  bool get migrated => bits & 8 != 0;
}

/// bs_doc_undo_state_json
class UndoState {
  const UndoState(
      {this.canUndo = false,
      this.canRedo = false,
      this.undoLabel,
      this.redoLabel});
  final bool canUndo;
  final bool canRedo;
  final String? undoLabel;
  final String? redoLabel;
}

// ---------------------------------------------------------------------------
// Таймлайн
// ---------------------------------------------------------------------------

enum FeatureType {
  sketch,
  extrude,
  revolve,
  fillet,
  chamfer,
  boolean,
  plane,
  axis,
  point,
  /// Фото на плоскости, образец для рисования (0.35).
  image,
  moveBody('move_body'),
  splitBody('split_body'),
  patternLinear('pattern_linear'),
  patternCircular('pattern_circular'),
  patternPath('pattern_path'),
  mirrorBody('mirror_body'),
  sweep,
  deleteBody('delete_body'),
  ucs,
  // 0.14
  primitive,
  shell,
  draft,
  offsetFace('offset_face'),
  thicken,
  scaleBody('scale_body'),
  loft,
  hole,
  coil,
  pipe,
  // 0.32
  light,
  // 0.34
  shadowCut('shadow_cut');

  const FeatureType([this._wire]);
  final String? _wire;
  String get wire => _wire ?? name;
  static FeatureType of(String s) =>
      values.firstWhere((t) => t.wire == s, orElse: () => sketch);
}

/// Статус операции в таймлайне.
enum FeatureStatus {
  ok,
  warning,
  error,
  dirty,
  computing,
  rolledBack('rolled_back'),
  suppressed;

  const FeatureStatus([this._wire]);
  final String? _wire;
  String get wire => _wire ?? name;
  static FeatureStatus of(String s) =>
      values.firstWhere((t) => t.wire == s, orElse: () => ok);
}

class FeatureInfo {
  const FeatureInfo({
    required this.id,
    required this.type,
    required this.name,
    required this.index,
    this.suppressed = false,
    this.hidden = false,
    this.status = FeatureStatus.ok,
    this.message,
    this.bodies = const [],
    this.refsBroken = 0,
    this.projectionsBroken = 0,
  });

  /// 0.29: сломанные проекции в скетче (ребро пропало) — жёлтый значок.
  final int projectionsBroken;

  /// Число сломанных ссылок (0.22): операция ждёт, что их выберут заново.
  final int refsBroken;
  final int id;
  final FeatureType type;
  final String name;
  final int index;
  final bool suppressed;

  /// Скрыта на виде (не влияет на расчёт).
  final bool hidden;
  final FeatureStatus status;
  final String? message;
  final List<int> bodies;

  factory FeatureInfo.fromJson(Map<String, Object?> j) => FeatureInfo(
        id: (j['id'] as num).toInt(),
        type: FeatureType.of(j['type'] as String),
        name: j['name'] as String? ?? '',
        index: (j['index'] as num?)?.toInt() ?? 0,
        suppressed: j['suppressed'] as bool? ?? false,
        hidden: j['visible'] == false,
        status: FeatureStatus.of(j['status'] as String? ?? 'ok'),
        message: j['message'] as String?,
        bodies: [
          for (final b in (j['bodies'] as List? ?? const [])) (b as num).toInt()
        ],
        refsBroken: (j['refs_broken'] as num?)?.toInt() ?? 0,
        projectionsBroken: (j['projections_broken'] as num?)?.toInt() ?? 0,
      );
}

extension FeatureRefs on CoreDocument {
  /// Состояние ссылок операции после пересчёта (0.22): сломанные — выбрать заново.
  List<FeatureRef> featureRefs(int featureId) => [
        for (final r in (getFeature(featureId)['refs'] as List? ?? const []))
          FeatureRef.fromJson((r as Map).cast()),
      ];
}

/// Ссылка в параметрах операции и её состояние (0.22).
class FeatureRef {
  const FeatureRef(this.path, this.ref, this.state, this.now);
  final String path;
  final String ref;

  /// ok | healed | broken | unknown
  final String state;
  final String? now;
  bool get broken => state == 'broken';

  factory FeatureRef.fromJson(Map<String, Object?> j) =>
      FeatureRef(j['path'] as String? ?? '', j['ref'] as String? ?? '', j['state'] as String? ?? 'ok', j['now'] as String?);
}

/// bs_doc_timeline_json
class Timeline {
  const Timeline(
      {this.revision = 0,
      int? computedRevision,
      this.rollback = -1,
      this.features = const []})
      : computedRevision = computedRevision ?? revision;
  final int revision;

  /// Ревизия, для которой опубликованы статусы и сцена (API 0.3.0).
  final int computedRevision;

  /// Идёт фоновый пересчёт.
  bool get computing => computedRevision < revision;

  /// Индекс последней активной операции; -1 — конец таймлайна.
  final int rollback;
  final List<FeatureInfo> features;

  int get effectiveRollback => rollback < 0 ? features.length - 1 : rollback;

  factory Timeline.fromJson(Map<String, Object?> j) => Timeline(
        revision: (j['revision'] as num?)?.toInt() ?? 0,
        computedRevision: (j['computed_revision'] as num?)?.toInt(),
        rollback: (j['rollback'] as num?)?.toInt() ?? -1,
        features: [
          for (final f in (j['features'] as List? ?? const []))
            FeatureInfo.fromJson((f as Map).cast())
        ],
      );
}

// ---------------------------------------------------------------------------
// Параметры
// ---------------------------------------------------------------------------

enum ParamKind { user, dimension, feature }

class Parameter {
  const Parameter({
    required this.id,
    required this.name,
    required this.kind,
    required this.expr,
    required this.value,
    required this.dim,
    required this.display,
    this.comment = '',
    this.owner = 0,
    this.formula = false,
    this.used = false,
  });
  final int id;
  final String name;
  final ParamKind kind;
  final String expr;
  final double value;
  final ValueDim dim;
  final String display;
  final String comment;
  final int owner;
  final bool formula;
  final bool used;

  factory Parameter.fromJson(Map<String, Object?> j) => Parameter(
        id: (j['id'] as num).toInt(),
        name: j['name'] as String,
        kind: ParamKind.values.byName(j['kind'] as String? ?? 'user'),
        expr: j['expr'] as String? ?? '',
        value: (j['value'] as num?)?.toDouble() ?? 0,
        dim: ValueDim.of((j['dim'] as num?)?.toInt() ?? 0),
        display: j['display'] as String? ?? '',
        comment: j['comment'] as String? ?? '',
        owner: (j['owner'] as num?)?.toInt() ?? 0,
        formula: j['formula'] as bool? ?? false,
        used: j['used'] as bool? ?? false,
      );
}

// ---------------------------------------------------------------------------
// Скетч
// ---------------------------------------------------------------------------

/// Встроенные сущности скетча.
const int kSkOrigin = -1;
const int kSkHAxis = -2;
const int kSkVAxis = -3;

/// bs_sk_entity_type_e
enum SkEntityType {
  point(1),
  line(2),
  circle(3),
  arc(4),
  ellipse(5),
  spline(6),
  ellipseArc(7);

  const SkEntityType(this.code);
  final int code;
  static SkEntityType of(int c) => values.firstWhere((t) => t.code == c);
}

/// Флаги сущности BS_SKE_*
/// Качество сетки STL.
enum StlQuality { coarse, normal, fine }

class StlOptions {
  const StlOptions({this.binary = true, this.quality = StlQuality.normal, this.inches = false, this.perBodyFiles = false});
  final bool binary;
  final StlQuality quality;
  final bool inches;
  final bool perBodyFiles;
}

/// Вершина тела (bs_doc_body_vertices_json, 0.15).
class BodyVertex {
  const BodyVertex(this.ref, this.bodyId, this.p);
  final String ref;
  final int bodyId;
  final List<double> p;

  factory BodyVertex.fromJson(Map<String, Object?> j) => BodyVertex(
        '${j['ref']}',
        (j['body'] as num?)?.toInt() ?? 0,
        [for (final x in (j['p'] as List? ?? const [0, 0, 0])) (x as num).toDouble()],
      );
}

/// Связанный массив чертежа (bs_sk_patterns_json).
class SkPattern {
  const SkPattern(this.id, this.kind, this.source, this.copies, {this.editable = false, this.def});
  final int id;
  final String kind; // grid | circular | path
  final List<int> source;
  final List<List<int>> copies;

  /// 0.28: определение можно править (bs_sk_pattern_update).
  final bool editable;
  final Map<String, Object?>? def;

  Iterable<int> get all => [...source, ...copies.expand((c) => c)];

  factory SkPattern.fromJson(Map<String, Object?> j) {
    List<int> ids(Object? v) => [for (final x in (v as List? ?? const [])) (x as num).toInt()];
    return SkPattern(
      (j['id'] as num).toInt(),
      '${j['kind']}',
      ids(j['source']),
      [for (final c in (j['copies'] as List? ?? const [])) ids(c)],
      editable: j['editable'] == true,
      def: (j['def'] as Map?)?.cast<String, Object?>(),
    );
  }
}

/// Итог bs_sk_replace_refs: перенесённые ограничения и пропущенные.
class ReplaceResult {
  const ReplaceResult(this.moved, this.skipped);
  final List<int> moved;
  final List<String> skipped;

  factory ReplaceResult.fromJson(Map<String, Object?> j) => ReplaceResult(
        [for (final v in (j['moved'] as List? ?? const [])) (v as num).toInt()],
        [for (final v in (j['skipped'] as List? ?? const [])) '${(v as Map)['reason'] ?? ''}'],
      );
}

/// Проекция скетча (bs_sk_projections_json, 0.29).
class SkProjection {
  const SkProjection(this.id, this.source, {this.passive = false, this.broken = false});
  final int id;
  final String source;
  final bool passive;
  final bool broken;

  factory SkProjection.fromJson(Map<String, Object?> j) => SkProjection(
        (j['id'] as num).toInt(),
        j['source'] as String? ?? '',
        passive: j['passive'] as bool? ?? false,
        broken: j['broken'] as bool? ?? false,
      );
}

/// Итог bs_sk_project_edges: созданные сущности и пропущенные рёбра.
class ProjectResult {
  const ProjectResult(this.created, this.skipped);
  final List<int> created;
  final List<String> skipped;

  factory ProjectResult.fromJson(Map<String, Object?> j) => ProjectResult(
        [for (final v in (j['created'] as List? ?? const [])) (v as num).toInt()],
        [for (final v in (j['skipped'] as List? ?? const [])) '${(v as Map)['reason'] ?? ''}'],
      );
}

class SkEntityFlags {
  static const construction = 1;
  static const fullyConstrained = 2;
  static const external = 4;
  static const conflict = 8;
  static const fixed = 16;
  static const dependent = 32;
  /// 0.25: точка слита с другой через COINCIDENT — не рисуется, не выбирается.
  static const merged = 64;
  /// 0.27: исходное ребро проекции пропало, на неё опирается геометрия.
  static const broken = 128;
  /// 0.29: пунктирная проекция — держит ограничения и привязки, в области
  /// не входит. Без флага проекция сплошная и ограничивает области.
  static const passive = 256;
  /// 0.35: линия картинки: стоит на месте, двигается только вся картинка.
  static const picture = 512;
}

/// bs_sk_entity — копия строки снимка. g: point x,y | line x1,y1,x2,y2 |
/// circle cx,cy,r | arc cx,cy,r,a0,a1 (против часовой).
class SkEntity {
  const SkEntity({
    required this.id,
    required this.type,
    required this.flags,
    this.pts = const [],
    required this.g,
    this.poly,
    this.poles,
  });

  /// Готовая полилиния эллипса, дуги эллипса, сплайна (bs_sk_curves_json).
  final List<Vec2>? poly;

  /// Полюса сплайна — контрольный многоугольник.
  final List<Vec2>? poles;

  SkEntity withCurve(List<Vec2>? poly, List<Vec2>? poles) =>
      SkEntity(id: id, type: type, flags: flags, pts: pts, g: g, poly: poly, poles: poles);

  /// Полилиния для рисования и выбора: из ядра или по g (эллипс).
  List<Vec2>? get polyline {
    if (poly != null) return poly;
    if (type == SkEntityType.ellipse || type == SkEntityType.ellipseArc) {
      final cx = g[0], cy = g[1], a = g[2], b = g[3], rot = g[4];
      final t0 = type == SkEntityType.ellipseArc ? g[5] : 0.0;
      final t1 = type == SkEntityType.ellipseArc ? t0 + math.pi : 2 * math.pi; // без t1 — половина
      final cr = math.cos(rot), sr = math.sin(rot);
      const n = 64;
      return [
        for (var k = 0; k <= n; k++)
          () {
            final t = t0 + (t1 - t0) * k / n;
            final x = a * math.cos(t), y = b * math.sin(t);
            return Vec2(cx + x * cr - y * sr, cy + x * sr + y * cr);
          }(),
      ];
    }
    return poles;
  }

  final int id;
  final SkEntityType type;
  final int flags;
  final List<int> pts;
  final List<double> g;

  bool get construction => flags & SkEntityFlags.construction != 0;
  bool get fullyConstrained => flags & SkEntityFlags.fullyConstrained != 0;
  bool get conflict => flags & SkEntityFlags.conflict != 0;
  bool get external => flags & SkEntityFlags.external != 0;
  bool get dependent => flags & SkEntityFlags.dependent != 0;
  bool get merged => flags & SkEntityFlags.merged != 0;
  bool get broken => flags & SkEntityFlags.broken != 0;
  bool get passive => flags & SkEntityFlags.passive != 0;
  bool get picture => flags & SkEntityFlags.picture != 0;

  /// Проекция ребра модели (не встроенная ось): пунктирная, сплошная или
  /// сломанная.
  bool get projection => external && id > 0;
  bool get isCurve => type != SkEntityType.point;

  Vec2 get p0 => Vec2(g[0], g[1]);
  Vec2 get p1 => Vec2(g[2], g[3]);
  double get radius => g[2];
}

/// bs_sk_constraint_type_e
enum SkConstraintType {
  coincident(1),
  horizontal(2),
  vertical(3),
  parallel(4),
  perpendicular(5),
  tangent(6),
  equal(7),
  concentric(8),
  midpoint(9),
  symmetric(10),
  collinear(11),
  pointOnCurve(12),
  fix(13),
  smooth(14),
  distance(100),
  distanceX(101),
  distanceY(102),
  radius(103),
  diameter(104),
  angle(105);

  const SkConstraintType(this.code);
  final int code;
  bool get isDimension => code >= 100;
  static SkConstraintType of(int c) => values.firstWhere((t) => t.code == c);
}

class SkConstraintFlags {
  static const driving = 1;
  static const conflict = 2;
  static const redundant = 4;
  static const formula = 8;
  static const auto = 16;

  /// 0.19: копия ограничения оригинала на экземпляре массива; правка
  /// размера меняет оригинал и все экземпляры. После unlink флаг пропадает.
  static const pattern = 32;
}

/// bs_sk_constraint
class SkConstraint {
  const SkConstraint({
    required this.id,
    required this.type,
    required this.flags,
    required this.refs,
    this.value = 0,
    this.label = Vec2.zero,
    this.paramId = 0,
  });
  final int id;
  final SkConstraintType type;
  final int flags;
  final List<int> refs;
  final double value;
  final Vec2 label;
  final int paramId;

  bool get driving => flags & SkConstraintFlags.driving != 0;
  bool get conflict => flags & SkConstraintFlags.conflict != 0;
  bool get formula => flags & SkConstraintFlags.formula != 0;
  bool get pattern => flags & SkConstraintFlags.pattern != 0;
}

enum SolveStatus { ok, under, conflict, failed }

/// bs_sk_snapshot
class SkSnapshot {
  const SkSnapshot({
    this.revision = 0,
    this.solveStatus = SolveStatus.ok,
    this.dof = 0,
    this.entities = const [],
    this.constraints = const [],
    this.solveMs = 0,
  });
  final int revision;
  final SolveStatus solveStatus;
  final int dof;
  final List<SkEntity> entities;
  final List<SkConstraint> constraints;
  final double solveMs;

  static const empty = SkSnapshot();

  /// Поиск по id через индекс (снимок неизменяемый; const-конструктор не
  /// даёт полей, поэтому индекс — в Expando по самому снимку).
  SkEntity? entity(int id) {
    if (entities.length < 32) {
      for (final e in entities) {
        if (e.id == id) return e;
      }
      return null;
    }
    return (_index[this] ??= {for (final e in entities) e.id: e})[id];
  }

  static final _index = Expando<Map<int, SkEntity>>();

  /// Ограничение по id (индекс, как у [entity]).
  SkConstraint? constraint(int id) =>
      (_cIndex[this] ??= {for (final c in constraints) c.id: c})[id];

  static final _cIndex = Expando<Map<int, SkConstraint>>();

  /// Кривые пользователя (без встроенных осей с флагом EXTERNAL).
  Iterable<SkEntity> get curves => entities.where((e) => e.isCurve && !e.external);
}

/// bs_sk_dimensions_json
class SkDimensionText {
  const SkDimensionText({
    required this.id,
    required this.paramId,
    required this.name,
    required this.expr,
    required this.value,
    required this.display,
    this.driving = true,
    this.formula = false,
  });
  final int id;
  final int paramId;
  final String name;
  final String expr;
  final double value;
  final String display;
  final bool driving;
  final bool formula;

  factory SkDimensionText.fromJson(Map<String, Object?> j) => SkDimensionText(
        id: (j['id'] as num).toInt(),
        paramId: (j['param_id'] as num?)?.toInt() ?? 0,
        name: j['name'] as String? ?? '',
        expr: j['expr'] as String? ?? '',
        value: (j['value'] as num?)?.toDouble() ?? 0,
        display: j['display'] as String? ?? '',
        driving: j['driving'] as bool? ?? true,
        formula: j['formula'] as bool? ?? false,
      );
}

/// Профиль (замкнутая область) — bs_sk_profiles_json.
class SkProfile {
  const SkProfile({
    required this.id,
    required this.area,
    required this.outer,
    this.holes = const [],
    this.picture = 0,
    this.material = false,
  });

  /// Картинка, контуры которой ограничивают область (0.35), и входит ли
  /// область в выбранную часть картинки (иначе это дыра или фон).
  final int picture;
  final bool material;

  /// Устойчивое имя области, кладётся в params выдавливания как есть.
  final String id;
  final double area;
  final List<Vec2> outer;
  final List<List<Vec2>> holes;

  factory SkProfile.fromJson(Map<String, Object?> j) {
    List<Vec2> poly(Object? l) => [
          for (final p in (l as List? ?? const []))
            Vec2(((p as List)[0] as num).toDouble(), (p[1] as num).toDouble())
        ];
    return SkProfile(
      id: j['id'] as String,
      area: (j['area'] as num?)?.toDouble() ?? 0,
      outer: poly(j['outer']),
      holes: [for (final h in (j['holes'] as List? ?? const [])) poly(h)],
      picture: (j['picture'] as num?)?.toInt() ?? 0,
      material: j['material'] == true,
    );
  }
}

/// bs_snap_kind_e
enum SnapKind {
  none,
  point,
  midpoint,
  center,
  onCurve,
  origin,
  horizontal,
  vertical,
  tangent,
  perpendicular,
  parallel,
}

/// bs_snap
class SketchRefs {
  const SketchRefs({this.revision = -1, this.edges = const [], this.section = const []});
  final int revision;

  /// Ломаные рёбер (рисуются пунктиром).
  final List<({String ref, List<Vec2> pts})> edges;

  /// Отрезки сечения парами точек.
  final List<Vec2> section;
  static const empty = SketchRefs();

  bool get isEmpty => edges.isEmpty && section.isEmpty;

  factory SketchRefs.fromJson(Map<String, Object?> j) {
    List<Vec2> pts(Object? v) {
      final l = (v as List? ?? const []).cast<num>();
      return [for (var i = 0; i + 1 < l.length; i += 2) Vec2(l[i].toDouble(), l[i + 1].toDouble())];
    }

    final sec = <Vec2>[];
    for (final s in (j['section'] as List? ?? const [])) {
      final p = pts((s as Map)['pts']);
      // ломаная → отрезки
      for (var i = 0; i + 1 < p.length; i++) {
        sec..add(p[i])..add(p[i + 1]);
      }
    }
    return SketchRefs(
      revision: (j['computed_revision'] as num?)?.toInt() ?? -1,
      edges: [
        for (final e in (j['edges'] as List? ?? const []))
          (ref: '${(e as Map)['ref']}', pts: pts(e['pts'])),
      ],
      section: sec,
    );
  }

  /// Ближайшая концевая точка ребра или сечения в радиусе [r].
  Vec2? nearestEnd(Vec2 at, double r) {
    Vec2? best;
    var bd = r;
    void test(Vec2 p) {
      final d = p.distanceTo(at);
      if (d <= bd) {
        bd = d;
        best = p;
      }
    }

    for (final e in edges) {
      if (e.pts.isEmpty) continue;
      test(e.pts.first);
      test(e.pts.last);
    }
    for (final p in section) {
      test(p);
    }
    return best;
  }
}

class Snap {
  const Snap(this.kind, this.target, this.at);
  final SnapKind kind;
  final int target;
  final Vec2 at;
  static const none = Snap(SnapKind.none, 0, Vec2.zero);
  bool get isNone => kind == SnapKind.none;
}

/// Встроенные оси скетча для зеркала (BS_SK_H_AXIS / BS_SK_V_AXIS).
class SketchAxis {
  static const horizontal = -2;
  static const vertical = -3;
}

class PickFilter {
  static const points = 1;
  static const curves = 2;
  static const constraints = 4;
  static const all = 7;
}

/// Плоскость скетча в мире: origin, xDir, yDir, normal (12 чисел).
class SketchPlane {
  const SketchPlane(this.m);
  final List<double> m;
  static const xy = SketchPlane([0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1]);

  List<double> get origin => m.sublist(0, 3);
  List<double> get xDir => m.sublist(3, 6);
  List<double> get yDir => m.sublist(6, 9);
  List<double> get normal => m.sublist(9, 12);
}

/// Сессия редактирования скетча (bs_sketch*). Синхронная, вызывать только из
/// UI-изолята. Ошибки — [CoreException].
abstract class SketchSession {
  int get featureId;
  SketchPlane get plane;

  /// Актуальный снимок; меняется после каждой правки.
  SkSnapshot get snapshot;

  void undo();
  void redo();
  ({bool canUndo, bool canRedo}) get undoState;

  // Картинки (0.35).
  List<SketchPicture> pictures();

  /// Контуры картинки — в чертёж, одним шагом отмены. [replace] — картинка,
  /// вместо которой они встают (её id сохраняется). Возвращает id.
  int setPicture(CorePicture picture, Map<String, Object?> options, {int replace = 0});

  /// Сделать линии картинки обычными.
  void unlinkPicture(int id);

  int addPoint(Vec2 p);
  int addLine(Vec2 a, Vec2 b);
  int addCircle(Vec2 c, double r);
  int addArc(Vec2 c, double r, double a0, double a1);
  int addArc3pt(Vec2 a, Vec2 mid, Vec2 b);

  /// [bottom, right, top, left]
  List<int> addRect(Vec2 a, Vec2 b);

  /// От центра: 4 стороны + точка-центр (bs_sk_add_rect_center).
  List<int> addRectCenter(Vec2 center, Vec2 corner);

  /// Повёрнутый: сторона по двум точкам, третья задаёт ширину.
  List<int> addRect3pt(Vec2 a, Vec2 b, Vec2 c);

  /// Правильный многоугольник (API 0.8): n отрезков против часовой, затем
  /// вспомогательная окружность. [inscribed]: [v] — вершина; иначе — середина
  /// первой стороны.
  List<int> addPolygon(Vec2 center, Vec2 v, int n, {bool inscribed = true});

  /// Паз по двум центрам: [отрезок, дуга у b, отрезок, дуга у a, средняя линия].
  List<int> addSlot(Vec2 a, Vec2 b, double width);

  /// Дуговой паз по средней дуге (против часовой a0 → a1): [внешняя, торец
  /// у a1, внутренняя, торец у a0, средняя дуга].
  List<int> addArcSlot(Vec2 center, double r, double a0, double a1, double width);

  // 0.17: эллипс и дуга эллипса — [эллипс, большая ось, малая ось].
  List<int> addEllipse(Vec2 center, Vec2 majorEnd, double minor);
  List<int> addEllipseArc(Vec2 center, Vec2 majorEnd, double minor, double t0, double t1);

  /// Сплайн через точки ([fit]) или по полюсам; id сплайна.
  int addSpline(List<Vec2> pts, {bool fit = true});

  /// Коническая кривая p0 → p1 с вершиной [apex]; id.
  int addConic(Vec2 p0, Vec2 p1, Vec2 apex, double rho);

  /// Плавный переход между концами двух кривых; id.
  int addBlend(int c1, Vec2 near1, int c2, Vec2 near2);

  /// Зеркальные копии относительно отрезка или оси ([SketchAxis]). Новые id.
  List<int> mirror(List<int> ids, int axisLine);

  /// Круговой массив: [count] экземпляров вместе с оригиналом на угле [angle].
  List<int> patternCircular(List<int> ids, Vec2 center, int count, double angle);

  /// Прямоугольный массив: n1 по d1 с шагом step1, n2 по d2 с шагом step2.
  List<int> patternGrid(List<int> ids, Vec2 d1, int n1, double step1, Vec2 d2, int n2, double step2);

  /// Массив вдоль пути (0.13): [count] экземпляров вместе с исходным,
  /// [spacing] 0 — равномерно по всему пути, [align] — поворачивать по пути.
  List<int> patternPath(List<int> ids, List<int> path, int count, double spacing, {bool align = false});

  /// Массив с определением и функциями на копию (0.28). [kind]: 0 сетка,
  /// 1 круговой, 2 по пути; [params] — см. bs_sk_pattern. Ответ:
  /// {created, copies, pattern, anchors?}.
  Map<String, Object?> pattern(List<int> ids, int kind, Map<String, Object?> params);

  /// Пересобрать массив с изменёнными параметрами (заплатка определения).
  Map<String, Object?> patternUpdate(int patternId, Map<String, Object?> patch);

  /// Связанные массивы чертежа (0.13).
  List<SkPattern> patterns();

  // Правка (0.16). [at] — точка касания на кривой в координатах чертежа.
  Map<String, Object?> trim(int curve, Vec2 at);
  Map<String, Object?> extend(int curve, Vec2 at);
  Map<String, Object?> breakAt(int curve, Vec2 at);
  List<int> filletCorner(int a, int b, double r);
  List<int> chamferCorner(int a, int b, double d1, double d2);

  /// Смещение цепочки или окружности в сторону [side]; 'created', 'dimension'.
  Map<String, Object?> offset(List<int> ids, double dist, Vec2 side);

  /// Масштаб и поворот вокруг [center], затем сдвиг; [copy] — копия.
  List<int> transform(List<int> ids, {Vec2 move, double angle, Vec2 center, double scale, bool copy});

  /// Разорвать связь массива: копии остаются. Один шаг отмены.
  void unlinkPattern(int patternId);

  /// Весь путь через элемент (кривые, соединённые концами).
  List<int> chain(int id);
  void delete(List<int> ids);
  void setConstruction(List<int> ids, bool on);

  /// Проекция рёбер модели (ref `edge:…`) в скетч неподвижными внешними
  /// сущностями (0.11). Один шаг отмены.
  /// 0.29: [passive] — пунктирные проекции (только для ограничений и привязок).
  ProjectResult projectEdges(List<String> refs, {bool passive = false});

  /// 0.27: проекции (кривые или их точки) — в обычную геометрию с FIX.
  void unexternal(List<int> ids);

  /// 0.29: пунктирные ([passive]) или сплошные проекции. Один шаг отмены.
  void setProjectionPassive(List<int> ids, bool passive);

  /// 0.29: все проекции скетча с их рёбрами.
  List<SkProjection> projections();

  /// 0.27: все ограничения и размеры с [from] — на [to], [from] удаляется.
  ReplaceResult replaceRefs(int from, int to);

  int addConstraint(SkConstraintType type, List<int> refs);

  /// [expr] == null — фиксировать текущее измеренное значение.
  int addDimension(SkConstraintType type, List<int> refs,
      {String? expr, bool driving = true, required Vec2 label});
  void setDimensionExpr(int constraintId, String expr);
  void setDimensionDriving(int constraintId, bool driving);
  void setDimensionLabel(int constraintId, Vec2 at);
  void deleteConstraints(List<int> ids);
  List<SkConstraintType> applicableConstraints(List<int> ids);

  void dragBegin(List<int> ids, Vec2 at);
  void dragMove(Vec2 at);
  void dragEnd({bool commit = true});

  Snap snap(Vec2 at, double radius,
      {Vec2? from, List<int> exclude = const []});
  int? applySnap(int pointId, Snap snap);
  List<int> pick(Vec2 at, double radius, {int filter = PickFilter.all});
  List<int> pickRect(Vec2 a, Vec2 b, {bool window = true});

  List<SkDimensionText> dimensions();
  List<SkProfile> profiles();
  String? profileAt(Vec2 at);

  /// commit = true: один шаг undo документа + пересчёт потомков.
  void close({bool commit = true});
}

// ---------------------------------------------------------------------------
// Сцена
// ---------------------------------------------------------------------------

class BodyFlags {
  static const visible = 1;
  static const preview = 2;
  static const previewCut = 4;
  static const coarse = 8;
  static const error = 16;

  /// Поддержка печати, которую отломают: видна насквозь, тени не даёт,
  /// выгружается как обычное тело.
  static const support = 32;
}

/// Непрозрачность поддержек печати в 3D (в ядре та же: `kVeil`).
const kSupportAlpha = 0.45;

/// bs_body_mesh — представления поверх памяти ядра (в FFI — asTypedList).
class BodyMesh {
  const BodyMesh({
    required this.bodyId,
    required this.flags,
    required this.colorRgba,
    required this.positions,
    required this.normals,
    required this.indices,
    required this.triFace,
    required this.edgePositions,
    required this.segEdge,
    required this.nFaces,
    required this.nEdges,
    required this.bboxMin,
    required this.bboxMax,
    this.triColor,
  });
  final int bodyId;
  final int flags;
  final int colorRgba;
  final Float32List positions;
  final Float32List normals;
  final Uint32List indices;
  final Int32List triFace;
  final Float32List edgePositions;
  final Int32List segEdge;
  final int nFaces;
  final int nEdges;
  final List<double> bboxMin;
  final List<double> bboxMax;

  /// Покраска (0.30): 0xRRGGBBAA на треугольник, 0 — [colorRgba]. null — тело
  /// не покрашено.
  final Uint32List? triColor;

  int get nTriangles => indices.length ~/ 3;
}

class SketchWire {
  const SketchWire(
      {required this.featureId,
      required this.flags,
      required this.positions,
      required this.segKind});
  final int featureId;
  final int flags;
  final Float32List positions; // 2 вершины xyz на отрезок
  final Uint8List segKind;
}

class Datum {
  const Datum({
    required this.featureId,
    required this.type,
    required this.flags,
    required this.origin,
    required this.dir1,
    required this.dir2,
    required this.size,
    required this.ref,
  });
  final int featureId;
  final int type; // 1 плоскость, 2 ось, 3 точка
  final int flags;
  final List<double> origin;
  final List<double> dir1;
  final List<double> dir2;
  final double size;
  final String ref;
}

/// bs_scene_face_info_json: тип грани, плоская ли, нормаль.
class FaceInfo {
  const FaceInfo({required this.type, required this.planar, this.origin, this.normal, this.area = 0});
  final String type;
  final bool planar;
  final List<double>? origin;
  final List<double>? normal;
  final double area;

  factory FaceInfo.fromJson(Map<String, Object?> j) {
    List<double>? v(Object? l) => l is List ? [for (final x in l) (x as num).toDouble()] : null;
    return FaceInfo(
      type: j['type'] as String? ?? '',
      planar: j['planar'] as bool? ?? false,
      origin: v(j['origin']),
      normal: v(j['normal']),
      area: (j['area'] as num?)?.toDouble() ?? 0,
    );
  }
}

/// Плоскость в пространстве: начало и единичные оси.
class LightPlane {
  const LightPlane(this.origin, this.x, this.y);
  final List<double> origin, x, y;

  List<double> get normal => [
        x[1] * y[2] - x[2] * y[1],
        x[2] * y[0] - x[0] * y[2],
        x[0] * y[1] - x[1] * y[0],
      ];

  static LightPlane? fromJson(Object? j) => j is Map
      ? LightPlane(_doubles(j['origin']), _doubles(j['x']), _doubles(j['y']))
      : null;
}

List<double> _doubles(Object? l) => [for (final x in l as List) (x as num).toDouble()];

/// Источник света сцены (bs_scene_lights_json, 0.32). Это не тело: его нет
/// среди [Scene.bodies], в экспорте и в булевых операциях.
class SceneLight {
  const SceneLight({
    required this.id,
    required this.kind,
    required this.on,
    required this.position,
    required this.direction,
    required this.x,
    required this.y,
    required this.shape,
    required this.screen,
    this.preset = '',
    this.diameter = 0,
    this.width = 0,
    this.length = 0,
    this.radius = 0,
    this.beam = 0,
    this.lumens = 0,
    this.rgb = 0xFFD9A8,
    this.body = 0,
    this.holderDiameter = 0,
    this.holderHeight = 0,
    this.holderGap = 0,
    this.screenSize = 0,
    this.place,
  });
  final int id;

  /// led | candle | object.
  final String kind;
  final String preset;
  final bool on;

  /// Середина светящей части, куда она светит и её оси.
  final List<double> position, direction, x, y;

  /// disc | rect | sphere | cylinder | body.
  final String shape;
  final double diameter, width, length;

  /// Радиус сферы вокруг светящей части, мм.
  final double radius;

  /// Полный угол света, радианы.
  final double beam;
  final double lumens;
  final int rgb;

  /// Светящееся тело (kind = object), иначе 0.
  final int body;

  /// Подставка свечи: цилиндр позади светящей части.
  final double holderDiameter, holderHeight, holderGap;

  /// Куда падает тень; размер 0 — выбирает ядро.
  final LightPlane screen;
  final double screenSize;

  /// Плоскость, от начала которой отсчитаны x, y и высота (не для тела).
  final LightPlane? place;

  factory SceneLight.fromJson(Map<String, Object?> j) {
    double n(Object? v) => (v as num?)?.toDouble() ?? 0;
    final h = j['holder'] as Map?, s = j['screen'] as Map;
    return SceneLight(
      id: (j['id'] as num).toInt(),
      kind: j['kind'] as String,
      preset: j['preset'] as String? ?? '',
      on: j['on'] != false,
      position: _doubles(j['position']),
      direction: _doubles(j['direction']),
      x: _doubles(j['x']),
      y: _doubles(j['y']),
      shape: j['shape'] as String,
      diameter: n(j['diameter']),
      width: n(j['width']),
      length: n(j['length']),
      radius: n(j['radius']),
      beam: n(j['beam']),
      lumens: n(j['lumens']),
      rgb: int.tryParse('${j['color']}'.replaceFirst('#', ''), radix: 16) ?? 0xFFFFFF,
      body: int.tryParse('${j['body'] ?? ''}'.replaceFirst('body:', '')) ?? 0,
      holderDiameter: n(h?['diameter']),
      holderHeight: n(h?['height']),
      holderGap: n(h?['gap']),
      screen: LightPlane.fromJson(s)!,
      screenSize: n(s['size']),
      place: LightPlane.fromJson(j['place']),
    );
  }
}

/// Вид сцены, освещённый её источниками, с тенями (bs_light_tracer_*).
/// Считает процессор в своём потоке; сцену держит сам.
abstract class LightTracer {
  /// Картинка [w]×[h] точек: RGBA с умноженной прозрачностью, сверху вниз.
  /// [m] — матрица вида (gpuViewMatrix) для окна [width]×[height], [fast] —
  /// грубее, пока вид движется. null — расчёт отменил более новый запрос
  /// или [dispose].
  Future<Uint8List?> render({
    required List<double> m,
    required double width,
    required double height,
    required int w,
    required int h,
    bool fast = false,
    List<String> selected = const [],
  });

  void dispose();
}

/// Тень модели на плоскости (bs_shadow_compute).
class ShadowMap {
  const ShadowMap({
    required this.plane,
    required this.rect,
    required this.w,
    required this.h,
    required this.lux,
    required this.openLux,
    this.outlines = const [],
  });
  final LightPlane plane;

  /// u0, v0, u1, v1 на плоскости, мм; строка 0 карты — у v0.
  final List<double> rect;
  final int w, h;

  /// Освещённость с моделью и без неё, люкс.
  final Float32List lux, openLux;

  /// Контуры тени от середины источника: [{light, tolerance, regions}].
  final List<Map<String, Object?>> outlines;

  /// Какая доля света закрыта в точке карты: 0 — светло, 1 — полная тень.
  double shade(int i) => openLux[i] <= 0 ? 0 : (1 - lux[i] / openLux[i]).clamp(0.0, 1.0);
}

/// Неизменяемая сцена со счётчиком ссылок (bs_scene*).
abstract class Scene {
  int get version;
  List<BodyMesh> get bodies;
  List<Datum> get datums;
  List<SketchWire> get sketches;

  /// Источники света (0.32), выключенные тоже.
  List<SceneLight> get lights;

  /// Освещённый вид этой сцены; null — ядро его не умеет.
  LightTracer? lightTracer();
  String bodyRef(int bodyIndex);
  String faceRef(int bodyIndex, int faceIndex);
  String edgeRef(int bodyIndex, int edgeIndex);
  FaceInfo faceInfo(int bodyIndex, int faceIndex);
  void release();
}

// ---------------------------------------------------------------------------
// Виды для чертежей (bs_view_project, API 0.4.0)
// ---------------------------------------------------------------------------

/// Стандартные виды. По ЕСКД (первый угол): сверху — под главным,
/// слева — справа от главного.
enum StdView { front, back, top, bottom, left, right, iso }

/// Плоскость разреза: материал со стороны [normal] удаляется.
class SectionPlane {
  const SectionPlane(this.origin, [this.normal]);
  final List<double> origin;

  /// null — направление вида (на зрителя).
  final List<double>? normal;
  Map<String, Object?> toJson() => {'origin': origin, 'normal': ?normal};
}

class ViewRequest {
  const ViewRequest({
    this.view = StdView.front,
    this.dir,
    this.up,
    this.bodies,
    this.hidden = true,
    this.smooth = false,
    this.deflection = 0.05,
    this.section,
  });
  final StdView view;
  final List<double>? dir;
  final List<double>? up;
  final List<int>? bodies;
  final bool hidden;
  final bool smooth;
  final double deflection;
  final SectionPlane? section;

  Map<String, Object?> toJson() => {
        if (dir == null) 'view': view.name else 'dir': dir,
        'up': ?up,
        'bodies': ?bodies,
        'hidden': hidden,
        'smooth': smooth,
        'deflection': deflection,
        if (section != null) 'section': section!.toJson(),
      };
}

/// Область сечения для штриховки: замкнутые многоугольники (u, v).
class SectionRegion {
  const SectionRegion(this.outer, this.holes);
  final Float64List outer;
  final List<Float64List> holes;
}

/// Результат проекции: 2D-линии в мм в плоскости вида. Начало — проекция
/// мирового нуля, поэтому виды одного тела совпадают по проекционной связи.
class ViewProjection {
  const ViewProjection({
    required this.u,
    required this.v,
    required this.dir,
    required this.bbox,
    this.visible = const [],
    this.hidden = const [],
    this.smooth = const [],
    this.smoothHidden = const [],
    this.sections = const [],
    this.centerMarks = const [],
    this.centerLines = const [],
  });
  final List<double> u, v, dir;

  /// [u0, v0, u1, v1]
  final List<double> bbox;

  /// Ломаные: u, v, u, v, …
  final List<Float64List> visible;
  final List<Float64List> hidden;
  final List<Float64List> smooth;
  final List<Float64List> smoothHidden;
  final List<SectionRegion> sections;

  /// Центровые метки отверстий, ось которых смотрит на зрителя: u, v, r.
  final List<List<double>> centerMarks;

  /// Осевые линии в плоскости вида: u0, v0, u1, v1 (от торца до торца).
  final List<List<double>> centerLines;

  bool get isEmpty => visible.isEmpty && hidden.isEmpty;

  /// Мировая точка → координаты вида.
  (double, double) project(List<double> p) =>
      (p[0] * u[0] + p[1] * u[1] + p[2] * u[2], p[0] * v[0] + p[1] * v[1] + p[2] * v[2]);

  factory ViewProjection.fromJson(Map<String, Object?> j) {
    List<double> vec(Object? l, List<double> d) => l is List ? [for (final x in l) (x as num).toDouble()] : d;
    Float64List poly(Object? l) => Float64List.fromList([for (final x in (l as List? ?? const [])) (x as num).toDouble()]);
    List<Float64List> polys(Object? l) => [for (final p in (l as List? ?? const [])) poly(p)];
    return ViewProjection(
      u: vec(j['u'], const [1, 0, 0]),
      v: vec(j['v'], const [0, 0, 1]),
      dir: vec(j['dir'], const [0, -1, 0]),
      bbox: vec(j['bbox'], const [0, 0, 0, 0]),
      visible: polys(j['visible']),
      hidden: polys(j['hidden']),
      smooth: polys(j['smooth']),
      smoothHidden: polys(j['smooth_hidden']),
      sections: [
        for (final s in (j['section'] as List? ?? const []))
          SectionRegion(poly((s as Map)['outer']), polys(s['holes']))
      ],
      centerMarks: [for (final m in (j['center_marks'] as List? ?? const [])) vec(m, const [])],
      centerLines: [for (final m in (j['center_lines'] as List? ?? const [])) vec(m, const [])],
    );
  }
}

// ---------------------------------------------------------------------------
// Документ
// ---------------------------------------------------------------------------

abstract class CoreDocument {
  int get id;
  int get revision;
  bool get isDirty;
  String get name;
  String get units;
  void rename(String name);

  Timeline timeline();
  List<Parameter> params();
  UndoState undoState();
  void undo();
  void redo();
  void beginGroup(String label);
  void endGroup();

  void setRollback(int index);
  int addFeature(FeatureType type, Map<String, Object?> params);
  void updateFeature(int featureId, Map<String, Object?> params);
  Map<String, Object?> getFeature(int featureId);

  /// Заменить ссылку [oldRef] на [newRef] (пусто — убрать) в операции
  /// [featureId] (0 — во всех). Число замен; один шаг отмены (0.22).
  int replaceRef(int featureId, String oldRef, String newRef);
  void deleteFeature(int featureId);
  void renameFeature(int featureId, String name);
  void suppressFeature(int featureId, bool suppressed);

  /// Видимость операции (тела, чертежа, опорной геометрии), в истории
  /// отмены. false — ядро ещё не поддерживает.
  bool get supportsVisibility;
  void setFeatureVisible(int featureId, bool visible);
  void moveFeature(int featureId, int newIndex);
  (int, int) moveRange(int featureId);

  int preview(FeatureType type, Map<String, Object?> params,
      {int replaceFeatureId = 0});
  void clearPreview();

  int addParam(String name, String expr, {String comment = ''});
  void setParamExpr(int paramId, String expr);
  void renameParam(int paramId, String name);
  void deleteParam(int paramId, {bool force = false});

  /// Проверка поля на лету (bs_expr_eval). Бросает [CoreException].
  CoreValue evalExpr(String expr,
      {int contextFeatureId = 0, ValueDim expected = ValueDim.any});
  String formatValue(double value, ValueDim dim);

  SketchSession openSketch(int sketchFeatureId);
  List<SkProfile> sketchProfiles(int sketchFeatureId);

  /// Скетч без сессии (bs_doc_sketch_snapshot, API 0.2.0): превью,
  /// экспорт синьки, размеры в режиме Модель. Для открытого скетча —
  /// последнее зафиксированное состояние.
  SkSnapshot sketchSnapshot(int sketchFeatureId);
  List<SkDimensionText> sketchDimensions(int sketchFeatureId);

  /// Рёбра тел, спроецированные на плоскость чертежа, и сечение тел
  /// этой плоскостью (bs_doc_sketch_refs_json, API 0.9.0). Координаты
  /// чертежа, мм. Пока только для показа и привязки на стороне UI.
  SketchRefs sketchRefs(int sketchFeatureId);

  /// Вершины тел (0.15): ссылка vertex:… и точка. [bodyId] 0 — все тела.
  List<BodyVertex> bodyVertices([int bodyId = 0]);
  SketchPlane sketchPlane(int sketchFeatureId);

  Scene acquireScene();

  /// Состояние модели непосредственно перед операцией (API 0.7.0,
  /// bs_scene_acquire_before): не трогает undo и маркер отката. Нужна,
  /// чтобы при правке скругления/фаски показать «съеденные» рёбра.
  /// Бросает [CoreException]: notFound, state (не пересчитано / за маркером).
  Scene acquireSceneBefore(int featureId);

  /// Вид для чертежа (bs_view_project). Считается в фоне; бросает
  /// [CoreException] (no3d, notFound, invalidArg).
  Future<ViewProjection> projectView(ViewRequest request);

  /// Тень последней рассчитанной модели (поля запроса — docs/ffi-api.md,
  /// раздел 12.2), в фоне.
  Future<ShadowMap> computeShadow(Map<String, Object?> request);

  Future<void> save(String path);

  /// Экспорт STL в фоне (bs_export_stl). Возвращает id задачи; ход —
  /// события jobProgress (промилле) и jobDone (статус). [bodyIds] пусто —
  /// все видимые тела. [perBodyFiles] — [path] это папка.
  int exportStl(String path, StlOptions opts, {List<int> bodyIds = const []});

  /// Цветной 3MF для многоцветной печати (bs_export_3mf, 0.30), в фоне, как
  /// [exportStl]. Тело режется на замкнутые части по цветам.
  int export3mf(String path, {StlQuality quality = StlQuality.normal, List<int> bodyIds = const []});

  /// Видимые фото на плоскостях (0.35). [params] — операция, которую сейчас
  /// ставят ([feature] 0) или правят.
  List<PlacedImage> images({Map<String, Object?>? params, int feature = 0});

  /// Правила покраски (0.30).
  List<PaintRule> paint();

  /// Расстояние в мм между `body:`, `face:`, `edge:`, `vertex:` (0.31).
  double distance(String refA, String refB);

  /// Заменить все правила, один шаг отмены.
  void setPaint(List<PaintRule> rules);

  /// Отменить фоновую задачу (bs_job_cancel).
  void cancelJob(int jobId);

  Future<Uint8List> saveBuffer();
  Future<void> saveRecovery(String path);
  void setThumbnailPng(Uint8List png);

  /// Записи интерфейса в .bsk (API 0.5.0): имена с префиксами drawings/,
  /// sections/, ui/. null — удалить. Вне undo, помечают документ изменённым.
  void setEntry(String name, Uint8List? data);

  /// null — записи нет.
  Uint8List? getEntry(String name);
  List<({String name, int size})> listEntries(String prefix);

  void close();
}

/// Библиотека ядра целиком (bs_init, события, открытие файлов).
abstract class BlueSketchCore {
  int get apiVersion;
  bool get has3d;
  Future<void> init({String? cacheDir, bool lowMemory = false});
  void setLowMemoryMode(bool on);
  void trimMemory(int level);

  /// Все события ядра (один глобальный колбэк).
  Stream<CoreEvent> get events;

  /// Открыть картинку для обводки (0.35): текст SVG или точки RGBA.
  CorePicture openSvg(Uint8List text);
  CorePicture openPixels(Uint8List rgba, int width, int height);

  CoreDocument newDocument({String? name, String units = 'mm'});
  Future<(CoreDocument, OpenFlags)> open(String path);
  Future<(CoreDocument, OpenFlags)> openBuffer(Uint8List bytes);
  Future<FileInfo> peek(String path);
  Future<Uint8List?> thumbnail(String path);

  void shutdown();
}
