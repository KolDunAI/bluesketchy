import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

import '../core/core_api.dart';
import 'section_state.dart';
import 'sketch_measure.dart';
import '../model/op_handles.dart';
import '../canvas/blueprint_painter.dart' show SheetImage;
import '../canvas/sketch_topology.dart';
import '../model/model_view.dart' show PickLine;
import '../model/pick.dart';
import '../model/section.dart';
import '../picture/picture_file.dart';
import 'geo_pick.dart';
import 'op_specs.dart';
import 'param_slider.dart';

/// Режимы редактора (план UI, «Конечный автомат режимов»).
enum EditorMode { sketch, model }

/// Инструменты режима Чертёж. Вариант — отдельное значение, последний
/// выбранный вариант группы становится основным.
enum SketchTool {
  select,
  line,
  lineMid,
  rect2pt,
  rectCenter,
  rect3pt,
  circleCenter,
  circle2pt,
  circle3pt,
  arc3pt,
  arcCenter,
  polygon,
  slot,
  arcSlot,
  point,
  ellipse,
  spline,
  conic,
  dimension;

  /// Сколько точек нужно поставить, чтобы создать элемент (сплайн —
  /// сколько угодно, завершается двойным касанием или кнопкой).
  int get points => switch (this) {
    select || dimension => 0,
    point => 1,
    line ||
    lineMid ||
    rect2pt ||
    rectCenter ||
    circleCenter ||
    circle2pt ||
    polygon => 2,
    rect3pt ||
    circle3pt ||
    arc3pt ||
    arcCenter ||
    slot ||
    ellipse ||
    conic => 3,
    arcSlot => 4,
    spline => 1000,
  };
}

enum ModelTool { none, extrude }

/// Видимость значков ограничений на холсте.
enum GlyphVisibility { all, selected, hidden }

/// Вид опоры для режима опорной геометрии.
enum DatumSlot {
  plane('плоская грань или плоскость'),
  axis('ребро, ось или отрезок'),
  point('круговое ребро, точка или отрезок (середина)'),
  curvedFace('цилиндрическая, коническая грань');

  const DatumSlot(this.hint);

  /// Что коснуться.
  final String hint;
}

/// Режим опорной плоскости, оси или точки (bs: plane/axis/point.mode).
class DatumMode {
  const DatumMode(this.type, this.mode, this.label, this.slots, {this.value});
  final FeatureType type;
  final String mode;
  final String label;
  final List<(DatumSlot, String)> slots;

  /// Числовой параметр: 'offset' (длина) или 'angle' (угол).
  final String? value;

  static const all = <DatumMode>[
    DatumMode(FeatureType.plane, 'angle', 'Плоскость под углом', [
      (DatumSlot.plane, 'Плоскость'),
      (DatumSlot.axis, 'Ось поворота'),
    ], value: 'angle'),
    // ядро 0.28: одна ссылка — ребро, линия или ось; основа — координатная
    // плоскость, к которой ребро ближе всего лежит
    DatumMode(FeatureType.plane, 'angle', 'Плоскость через ребро под углом', [
      (DatumSlot.axis, 'Ребро, линия или ось'),
    ], value: 'angle'),
    DatumMode(FeatureType.plane, 'midplane', 'Средняя плоскость', [
      (DatumSlot.plane, 'Первая плоскость'),
      (DatumSlot.plane, 'Вторая плоскость'),
    ]),
    DatumMode(FeatureType.plane, 'three_points', 'Плоскость через три точки', [
      (DatumSlot.point, 'Точка 1'),
      (DatumSlot.point, 'Точка 2'),
      (DatumSlot.point, 'Точка 3'),
    ]),
    DatumMode(
      FeatureType.plane,
      'edge_point',
      'Плоскость через ребро и точку',
      [(DatumSlot.axis, 'Ребро или ось'), (DatumSlot.point, 'Точка')],
    ),
    DatumMode(FeatureType.plane, 'tangent', 'Касательная плоскость', [
      (DatumSlot.curvedFace, 'Грань'),
      (DatumSlot.point, 'Точка'),
    ]),
    DatumMode(
      FeatureType.plane,
      'perpendicular',
      'Плоскость перпендикулярно кривой',
      [(DatumSlot.axis, 'Ребро, линия или дуга'), (DatumSlot.point, 'Точка')],
    ),
    DatumMode(FeatureType.plane, 'two_edges', 'Плоскость через два ребра', [
      (DatumSlot.axis, 'Ребро 1'),
      (DatumSlot.axis, 'Ребро 2'),
    ]),
    DatumMode(FeatureType.axis, 'cylinder', 'Ось цилиндра, конуса, тора', [
      (DatumSlot.curvedFace, 'Цилиндрическая грань'),
    ]),
    DatumMode(
      FeatureType.axis,
      'normal_at_point',
      'Ось перпендикулярно грани',
      [(DatumSlot.plane, 'Грань или плоскость'), (DatumSlot.point, 'Точка')],
    ),
    DatumMode(FeatureType.axis, 'two_planes', 'Ось через две плоскости', [
      (DatumSlot.plane, 'Первая плоскость'),
      (DatumSlot.plane, 'Вторая плоскость'),
    ]),
    DatumMode(FeatureType.axis, 'two_points', 'Ось через две точки', [
      (DatumSlot.point, 'Точка 1'),
      (DatumSlot.point, 'Точка 2'),
    ]),
    DatumMode(FeatureType.axis, 'edge', 'Ось по ребру', [
      (DatumSlot.axis, 'Ребро'),
    ]),
    DatumMode(FeatureType.point, 'vertex', 'Точка в вершине', [
      (DatumSlot.point, 'Вершина'),
    ]),
    DatumMode(FeatureType.point, 'three_planes', 'Точка: три плоскости', [
      (DatumSlot.plane, 'Плоскость 1'),
      (DatumSlot.plane, 'Плоскость 2'),
      (DatumSlot.plane, 'Плоскость 3'),
    ]),
    DatumMode(
      FeatureType.point,
      'two_edges',
      'Точка на пересечении двух рёбер',
      [(DatumSlot.axis, 'Ребро 1'), (DatumSlot.axis, 'Ребро 2')],
    ),
    DatumMode(FeatureType.point, 'center', 'Точка в центре окружности', [
      (DatumSlot.point, 'Круговое ребро'),
    ]),
    DatumMode(FeatureType.point, 'edge_plane', 'Точка: ребро и плоскость', [
      (DatumSlot.axis, 'Ребро или ось'),
      (DatumSlot.plane, 'Плоскость'),
    ]),
  ];

  /// [refs] — число ссылок сохранённой операции (у «под углом» их 1 или 2).
  static DatumMode? of(FeatureType t, String mode, {int? refs}) {
    final ms = all.where((m) => m.type == t && m.mode == mode);
    return (refs == null
            ? null
            : ms.where((m) => m.slots.length == refs).firstOrNull) ??
        ms.firstOrNull;
  }
}

/// Параметры активной операции (окно операции): выдавливание, вращение,
/// скругление, фаска. Числовое поле одно — [distance] (расстояние, угол
/// или радиус, по типу).
class FeatureOp {
  FeatureOp({
    required this.type,
    this.sketchId = 0,
    Set<String>? profiles,
    String? distance,
    this.direction = 'one',
    this.operation = 'new',
    this.flip = false,
    this.axis,
    this.angleType = 'full',
    this.startAngle = '0 deg',
    this.endAngle = '90 deg',
    this.reverse = false,
    List<ModelPick>? edges,
    this.face,
    this.target,
    List<ModelPick>? bodies,
    this.keepTools = false,
    this.copy = false,
    this.rotateOnly = false,
    List<String>? translate,
    this.rotAngle = '0 deg',
    this.taper = '0 deg',
    this.taperInner = '0 deg',
    this.taperLink = 'same',
    this.planeRef,
    this.count = '3',
    this.spacing = '20 mm',
    this.patAngle = '360 deg',
    this.patStart = '0 deg',
    this.patCw = false,
    this.thin = false,
    this.thickness = '1 mm',
    this.thinSide = 'inside',
    this.extent = 'distance',
    this.toRef,
    this.directionRef,
    this.datum,
    List<String?>? datumRefs,
    this.spec,
    Map<String, Object?>? values,
    List<String>? path,
    this.editingFeature = 0,
  }) : path = path ?? [],
       values = values ?? spec?.defaults() ?? {},
       datumRefs =
           datumRefs ?? List<String?>.filled(datum?.slots.length ?? 0, null),
       profiles = profiles ?? {},
       edges = edges ?? [],
       bodies = bodies ?? [],
       translate = translate ?? ['0 mm', '0 mm', '0 mm'],
       distance =
           distance ??
           switch (type) {
             FeatureType.revolve => '360 deg',
             FeatureType.fillet || FeatureType.chamfer => '1 mm',
             _ => '10 mm',
           };

  final FeatureType type;

  /// Чертёж профилей; меняется, если коснуться области другого чертежа.
  int sketchId;
  Set<String> profiles;
  String distance;
  String direction;
  String operation;
  bool flip;

  /// Вращение: ось (`origin/x|y|z` или `sketch:<id>/<line>`) и режим угла.
  String? axis;

  /// `full` | `angle` | `range` (от `startAngle` до `endAngle`,
  /// отсчёт от положения контура).
  String angleType;
  String startAngle;
  String endAngle;

  /// Вращение в обратную сторону (для любого режима угла).
  bool reverse;

  /// Выдавливание: уклон стенок (> 0 расширяет, < 0 сужает).
  String taper;

  bool get hasTaper =>
      !RegExp(r'^\s*[+-]?0*([.,]0*)?\s*(deg|°)?\s*$').hasMatch(taper);

  /// Уклон стенок отверстий профиля (0.23): `same` — как у внешнего
  /// контура, `opposite` — зеркально, `separate` — из [taperInner]
  /// (> 0 расширяет отверстие).
  String taperLink;
  String taperInner;

  bool get hasInnerTaper =>
      taperLink == 'separate' &&
      !RegExp(r'^\s*[+-]?0*([.,]0*)?\s*(deg|°)?\s*$').hasMatch(taperInner);

  /// Скругление и фаска: выбранные рёбра.
  List<ModelPick> edges;

  /// Плоскость: плоская грань тела (или опорная плоскость), от которой
  /// отсчитывается смещение.
  ModelPick? face;
  bool get usesFace => type == FeatureType.plane && datum == null;

  /// Булева операция и перемещение: тела. У булевой первое — цель,
  /// остальные — инструменты.
  List<ModelPick> bodies;
  bool get usesBodies => const {
    FeatureType.boolean,
    FeatureType.moveBody,
    FeatureType.splitBody,
    FeatureType.patternLinear,
    FeatureType.patternCircular,
    FeatureType.patternPath,
    FeatureType.mirrorBody,
  }.contains(type);

  /// Массив по пути: поворачивать копии по касательной.
  bool align = true;

  /// Разделение и зеркало: плоскость или плоская грань (`origin/xy`,
  /// `feature:<id>`, `face:…`), у разделения — также тело `body:<id>`.
  String? planeRef;
  bool get usesPlaneRef =>
      type == FeatureType.splitBody || type == FeatureType.mirrorBody;

  /// Следующее касание грани задаёт [planeRef], а не тело.
  bool pickingPlane = false;

  /// Массивы: число копий (включая исходное), шаг или угол.
  String count;
  String spacing;
  String patAngle;

  /// Круговой массив тел (0.28): поворот первого экземпляра и направление.
  String patStart;
  bool patCw;

  /// Функции на копию (0.28): scale, angle, x_offset, y_offset, z_offset.
  final Map<String, String> patFns = {};

  /// Функции самой операции extrude/revolve: scale, повороты вокруг
  /// локальных осей профиля и смещения по локальным X/Y — применяются
  /// ядром к телу-инструменту перед булевой операцией.
  final Map<String, String> fnFns = {};

  Map<String, Object?> get _fnJson => {
    for (final e in patFns.entries)
      if (e.value.trim().isNotEmpty) e.key: e.value.trim(),
  };

  /// Ось поворота / направление массива — касанием ребра или оси.
  bool get usesAxisPick =>
      type == FeatureType.moveBody ||
      type == FeatureType.patternLinear ||
      type == FeatureType.patternCircular;

  /// Выдавливание: тонкая стенка (0.11).
  bool thin;
  String thickness;
  String thinSide;

  /// Выдавливание вдоль ребра, линии, оси или нормали грани (0.12);
  /// null — по нормали профиля.
  String? directionRef;

  /// Что сейчас выбирают касания (кнопки выбора в окне операции):
  /// 'profiles' — области чертежей и плоские грани, 'direction', 'to',
  /// 'axis', 'path'.
  String pickTarget = 'profiles';

  /// Цели выбора операции для кнопок в окне операции.
  List<String> get pickTargets => switch (type) {
    FeatureType.extrude => ['profiles', 'direction', if (extent == 'to') 'to'],
    FeatureType.revolve => ['profiles', 'axis'],
    FeatureType.sweep => ['profiles', 'path'],
    _ => const [],
  };

  /// Следующее касание ребра, грани или линии задаёт [directionRef].
  bool get pickingDir =>
      type == FeatureType.extrude && pickTarget == 'direction';
  set pickingDir(bool v) => pickTarget = v ? 'direction' : 'profiles';

  /// Операция по таблице полей (0.14) и её значения.
  final OpSpec? spec;
  final Map<String, Object?> values;

  /// Поле, которое заполняют касания (null — первое незаполненное).
  String? pickField;

  /// Активные поля-ссылки по порядку.
  List<OpField> get pickFields => [
    for (final f in spec?.fields ?? const <OpField>[])
      if (f.isPick && f.active(values)) f,
  ];

  /// Чертежи, чьи области выбраны или были выбраны в этой операции: они
  /// видны и есть в списке областей, даже если скрыты.
  final Set<int> areaSketches = {};

  void noteAreaSketches() {
    final refs = <Object?>[
      if (spec == null) ...profiles,
      for (final f in spec?.fields ?? const <OpField>[])
        if (f.kind == FieldKind.profiles)
          ...(values[f.key] as List? ?? const []),
    ];
    for (final r in refs) {
      final m = RegExp(r'^sketch:(\d+)/').firstMatch('$r');
      if (m != null) areaSketches.add(int.parse(m[1]!));
    }
    if (spec == null &&
        sketchId != 0 &&
        profiles.any((x) => !x.startsWith('face:'))) {
      areaSketches.add(sketchId);
    }
  }

  OpField? get activePick {
    final fs = pickFields;
    return fs.where((f) => f.key == pickField).firstOrNull ??
        fs
            .where(
              (f) => f.isList
                  ? (values[f.key] as List? ?? const []).isEmpty
                  : values[f.key] == null,
            )
            .firstOrNull ??
        fs.where((f) => f.isList).firstOrNull ??
        fs.firstOrNull;
  }

  /// Режим опорной геометрии со слотами (null — прежние: смещение от
  /// грани, ось по ребру, точка в центре).
  final DatumMode? datum;
  final List<String?> datumRefs;

  /// Слот, который заполнит следующее касание.
  int get datumSlot {
    final i = datumRefs.indexOf(null);
    return i < 0 ? datumRefs.length - 1 : i;
  }

  /// Протягивание: путь — рёбра модели и кривые чертежей (0.12).
  List<String> path;

  /// Профили-грани тела (`face:…`) среди [profiles].
  Iterable<String> get faceProfiles =>
      profiles.where((p) => p.startsWith('face:'));

  /// Выдавливание: `distance` | `through_all` | `to` (до [toRef]).
  String extent;
  String? toRef;
  bool keepTools;

  /// Перемещение: сдвиг по X, Y, Z, поворот вокруг [axis] на [rotAngle],
  /// копия вместо переноса.
  List<String> translate;
  String rotAngle;
  bool copy;

  /// «Повернуть тело»: то же перемещение, но панель — только ось и угол.
  bool rotateOnly;

  /// Опорная ось / точка: ребро (прямое или круговое) или цилиндрическая грань.
  ModelPick? target;
  bool get usesTarget =>
      (type == FeatureType.axis || type == FeatureType.point) && datum == null;

  /// Смещение в другую сторону от грани: меняет знак выражения.
  static String negate(String e) {
    final t = e.trim();
    final m = RegExp(r'^-\((.*)\)$').firstMatch(t);
    if (m != null) return m.group(1)!;
    if (RegExp(r'^-\s*[\d.,]+\s*[a-zа-я]*$').hasMatch(t))
      return t.substring(1).trim();
    if (RegExp(r'^[\d.,]+\s*[a-zа-я]*$').hasMatch(t)) return '-$t';
    return '-($t)';
  }

  bool get negativeOffset {
    final t = distance.trim();
    return t.startsWith('-');
  }

  /// != 0 — редактирование существующей операции.
  final int editingFeature;
  String? error;

  /// Сообщение ядра об ошибке редактируемой операции (например,
  /// «модель изменилась, выберите заново»). Снимается после нового выбора.
  String? featureProblem;

  /// Ядро не смогло построить предпросмотр (BS_EV_PREVIEW_DONE с
  /// INVALID_ARG). Не блокирует «Готово»: показывается как подсказка.
  String? previewProblem;

  /// Токен последнего bs_preview; события со старым токеном игнорируются.
  int previewToken = 0;

  bool get usesProfiles =>
      type == FeatureType.extrude ||
      type == FeatureType.revolve ||
      type == FeatureType.sweep;
  bool get usesEdges =>
      type == FeatureType.fillet || type == FeatureType.chamfer;

  /// Размерность числового поля.
  ValueDim get valueDim =>
      type == FeatureType.revolve || datum?.value == 'angle'
      ? ValueDim.angle
      : ValueDim.length;

  /// Числовое поле участвует (у полного оборота угла нет).
  bool get hasValue =>
      !(type == FeatureType.revolve && angleType != 'angle') &&
      !(type == FeatureType.extrude && extent != 'distance') &&
      type != FeatureType.sweep &&
      !usesBodies &&
      spec == null &&
      (datum == null ? !usesTarget : datum!.value != null);

  String get valueLabel => datum?.value == 'angle'
      ? 'Угол'
      : switch (type) {
          FeatureType.revolve => 'Угол',
          FeatureType.fillet => 'Радиус',
          FeatureType.plane => 'Смещение',
          _ => 'Расстояние',
        };

  String get title => spec != null
      ? (editingFeature != 0
            ? 'Изменить: ${spec!.title.toLowerCase()}'
            : spec!.title)
      : datum != null
      ? (editingFeature != 0
            ? 'Изменить: ${datum!.label.toLowerCase()}'
            : datum!.label)
      : switch (type) {
          FeatureType.revolve =>
            editingFeature != 0 ? 'Изменить вращение' : 'Вращение',
          FeatureType.fillet =>
            editingFeature != 0 ? 'Изменить скругление' : 'Скругление',
          FeatureType.chamfer =>
            editingFeature != 0 ? 'Изменить фаску' : 'Фаска',
          FeatureType.plane =>
            editingFeature != 0 ? 'Изменить плоскость' : 'Плоскость',
          FeatureType.boolean =>
            editingFeature != 0 ? 'Изменить булеву' : 'Булева операция',
          FeatureType.moveBody =>
            rotateOnly
                ? (editingFeature != 0 ? 'Изменить поворот' : 'Повернуть тело')
                : (editingFeature != 0
                      ? 'Изменить перемещение'
                      : 'Переместить тело'),
          FeatureType.axis =>
            editingFeature != 0 ? 'Изменить ось' : 'Опорная ось',
          FeatureType.point =>
            editingFeature != 0 ? 'Изменить точку' : 'Опорная точка',
          FeatureType.splitBody =>
            editingFeature != 0 ? 'Изменить разделение' : 'Разделить тело',
          FeatureType.patternLinear =>
            editingFeature != 0 ? 'Изменить массив' : 'Линейный массив',
          FeatureType.patternCircular =>
            editingFeature != 0 ? 'Изменить массив' : 'Круговой массив',
          FeatureType.patternPath =>
            editingFeature != 0 ? 'Изменить массив' : 'Массив по пути',
          FeatureType.mirrorBody =>
            editingFeature != 0 ? 'Изменить зеркало' : 'Зеркало тела',
          FeatureType.sweep =>
            editingFeature != 0 ? 'Изменить протягивание' : 'Выдавить по пути',
          _ => editingFeature != 0 ? 'Изменить выдавливание' : 'Выдавить',
        };

  /// Хватает ли выбора для «Готово».
  bool get ready => spec != null
      ? spec!.fields.every(
          (f) =>
              !f.active(values) ||
              (!f.required ||
                      (f.isList
                          ? (values[f.key] as List? ?? const []).length >= f.min
                          : values[f.key] != null)) &&
                  (f.kind != FieldKind.sketch || values[f.key] != null),
        )
      : datum != null
      ? !datumRefs.contains(null)
      : switch (type) {
          FeatureType.revolve => profiles.isNotEmpty && axis != null,
          FeatureType.fillet || FeatureType.chamfer => edges.isNotEmpty,
          FeatureType.plane => face != null,
          FeatureType.boolean => bodies.length >= 2,
          FeatureType.moveBody => bodies.isNotEmpty,
          FeatureType.axis || FeatureType.point => target != null,
          FeatureType.splitBody => bodies.length == 1 && planeRef != null,
          FeatureType.mirrorBody => bodies.isNotEmpty && planeRef != null,
          FeatureType.patternLinear ||
          FeatureType.patternCircular => bodies.isNotEmpty && axis != null,
          FeatureType.sweep => profiles.isNotEmpty && path.isNotEmpty,
          FeatureType.patternPath => bodies.isNotEmpty && path.isNotEmpty,
          _ => profiles.isNotEmpty && (extent != 'to' || toRef != null),
        };

  Map<String, Object?> toParams() => spec != null
      ? {
          for (final f in spec!.fields)
            if (f.active(values) &&
                values.containsKey(f.key) &&
                values[f.key] != null)
              f.key: f.kind == FieldKind.position
                  ? [
                      for (final x in values[f.key] as List)
                        (x as num).toDouble(),
                    ]
                  : values[f.key],
        }
      : datum != null
      ? {
          'mode': datum!.mode,
          'refs': [for (final r in datumRefs) ?r],
          if (datum!.value == 'angle') 'angle': distance,
          if (datum!.value == 'offset') 'offset': distance,
        }
      : switch (type) {
          FeatureType.revolve => {
            'profiles': profiles.toList(),
            'axis': axis,
            'angle_type': angleType,
            if (angleType == 'angle') 'angle': distance,
            if (angleType == 'range') ...{
              'start_angle': startAngle,
              'end_angle': endAngle,
            },
            'reverse': reverse,
            'operation': operation,
          },
          FeatureType.boolean => {
            'target': bodies.isEmpty ? '' : bodies.first.ref,
            'tools': [for (final b in bodies.skip(1)) b.ref],
            'operation': operation == 'new' ? 'join' : operation,
            'keep_tools': keepTools,
          },
          FeatureType.moveBody => {
            'bodies': [for (final b in bodies) b.ref],
            'translate': translate,
            'rotate_axis': ?axis,
            'angle': axis == null ? '0 deg' : rotAngle,
            'copy': copy,
          },
          FeatureType.splitBody => {
            'body': bodies.isEmpty ? '' : bodies.first.ref,
            'tool': planeRef,
          },
          FeatureType.mirrorBody => {
            'bodies': [for (final b in bodies) b.ref],
            'plane': planeRef,
            'operation': operation == 'join' ? 'join' : 'new',
          },
          FeatureType.patternLinear => {
            'bodies': [for (final b in bodies) b.ref],
            'direction': axis,
            'count': count,
            'spacing': spacing,
            if (_fnJson.isNotEmpty) 'functions': _fnJson,
            'operation': operation == 'join' ? 'join' : 'new',
          },
          FeatureType.patternCircular => {
            'bodies': [for (final b in bodies) b.ref],
            'axis': axis,
            'count': count,
            'angle': patAngle,
            'start_angle': patStart,
            'direction': patCw ? 'cw' : 'ccw',
            if (_fnJson.isNotEmpty) 'functions': _fnJson,
            'operation': operation == 'join' ? 'join' : 'new',
          },
          FeatureType.patternPath => {
            'bodies': [for (final b in bodies) b.ref],
            'path': path,
            'count': count,
            'spacing': spacing,
            'align': align,
            if (_fnJson.isNotEmpty) 'functions': _fnJson,
            'operation': operation == 'join' ? 'join' : 'new',
          },
          FeatureType.sweep => {
            'profiles': profiles.toList(),
            'path': path,
            'operation': operation,
          },
          FeatureType.axis => {
            'mode': target?.kind == PickKind.face ? 'cylinder' : 'edge',
            'refs': [?target?.ref],
          },
          FeatureType.point => {
            'mode': 'center',
            'refs': [?target?.ref],
          },
          FeatureType.plane => {
            'mode': 'offset',
            'refs': [if (face != null) face!.ref],
            'offset': distance,
          },
          FeatureType.fillet => {
            'edges': [for (final e in edges) e.ref],
            'radius': distance,
          },
          FeatureType.chamfer => {
            'edges': [for (final e in edges) e.ref],
            'mode': 'distance',
            'distance': distance,
          },
          _ => {
            if (sketchId != 0) 'sketch': sketchId,
            'profiles': profiles.toList(),
            'direction': direction,
            'extent': extent,
            'distance': distance,
            if (extent == 'to') 'to': toRef,
            'operation': operation,
            'flip': flip,
            // update сливает параметры: сброс — явно; уклон с тонкой стенкой
            // или с направлением — ошибка
            'taper': hasTaper && !thin && directionRef == null
                ? taper
                : '0 deg',
            'taper_link': taperLink,
            'taper_inner':
                taperLink == 'separate' && !thin && directionRef == null
                ? taperInner
                : '0 deg',
            'thin': thin ? {'thickness': thickness, 'side': thinSide} : null,
            'direction_ref': directionRef,
            // функции extrude/revolve; у прочих типов — null (сброс)
            'functions':
                (type == FeatureType.extrude || type == FeatureType.revolve)
                ? (fnFns.isEmpty
                      ? null
                      : {
                          for (final e in fnFns.entries)
                            if (e.value.trim().isNotEmpty)
                              e.key: e.value.trim(),
                        })
                : null,
          },
        };
}

/// Прежнее имя (окно выдавливания).
typedef ExtrudeOp = FeatureOp;

/// Контроллер редактора: состояние экрана над деревом виджетов.
/// Документ и геометрия живут в ядре и приходят снимками.
class EditorController extends ChangeNotifier {
  EditorController({
    required this.core,
    required this.doc,
    required this.path,
    this.onSave,
  }) {
    _sub = core.events.where((e) => e.docId == doc.id).listen(_onEvent);
    _refreshDoc();
    _loadSliders();
    _autosave = Timer.periodic(
      const Duration(seconds: 60),
      (_) => save(recovery: true),
    );
  }

  final BlueSketchCore core;
  final CoreDocument doc;

  /// Есть ли отверстия у выбранных профилей операции (для поля уклона
  /// отверстия).
  bool get operationHasHoles {
    final op = operation;
    if (op == null || op.sketchId == 0 || op.profiles.isEmpty) return false;
    try {
      final ids = regionIds(op.sketchId, op.profiles);
      return regionsOf(
        op.sketchId,
      ).any((p) => ids.contains(p.id) && p.holes.isNotEmpty);
    } on CoreException {
      return false;
    }
  }

  final String path;
  final Future<void> Function(EditorController)? onSave;

  late final StreamSubscription<CoreEvent> _sub;
  Timer? _autosave;
  bool _disposed = false;

  // --- документ ---
  Timeline timeline = const Timeline();
  List<Parameter> params = const [];
  UndoState undoState = const UndoState();
  Scene? scene;
  bool saving = false;

  // --- режим ---
  EditorMode mode = EditorMode.sketch;
  SketchSession? session;
  SkSnapshot sketch = SkSnapshot.empty;
  List<SkDimensionText> dimensionTexts = const [];
  List<SkProfile> profiles = const [];

  /// Последний редактированный скетч — для кнопки «К чертежу».
  int lastSketchId = 0;

  // --- инструмент ---
  SketchTool tool = SketchTool.line;
  SketchTool lastTool = SketchTool.line;
  final Map<String, SketchTool> groupVariant = {};
  bool construction = false;
  bool snapObjects = true;
  bool snapGrid = true;
  bool showDimensionFields = true;
  GlyphVisibility glyphs = GlyphVisibility.all;

  /// Поставленные точки текущей фигуры (координаты скетча).
  final List<Vec2> placed = [];
  final List<Snap> placedSnaps = [];
  Vec2? cursor;
  Snap snap = Snap.none;

  /// Начало цепочки отрезков: id точки конца предыдущего отрезка.
  int? chainPoint;

  // --- выбор ---
  final Set<int> selection = {};
  List<SkConstraintType> applicable = const [];

  /// Размер, который сейчас редактируется на своей клавиатуре.
  int? editingDimension;

  // --- операция ---
  ExtrudeOp? operation;
  String? message; // плашка ошибки/конфликта

  /// Короткое сообщение без ошибки (пропадает само).
  String? notice;
  Timer? _noticeTimer;

  void showNotice(String text) {
    notice = text;
    _noticeTimer?.cancel();
    _noticeTimer = Timer(const Duration(milliseconds: 2500), () {
      notice = null;
      notifyListeners();
    });
    notifyListeners();
  }

  List<int> conflicting = const [];

  bool get inOperation => operation != null;
  int get bodyCount =>
      scene?.bodies
          .where(
            (b) => b.flags & (BodyFlags.preview | BodyFlags.previewCut) == 0,
          )
          .length ??
      0;

  // ---------------------------------------------------------------------
  // События ядра
  // ---------------------------------------------------------------------

  void _onEvent(CoreEvent e) {
    if (_disposed) return;
    switch (e.kind) {
      case CoreEventKind.docChanged:
        _refreshDoc();
        _saveSoon();
      case CoreEventKind.sceneUpdated:
        _refreshScene();
        if (session != null) _loadRefs();
        if (_saveAfterCompute) _saveSoon();
      case CoreEventKind.previewDone:
        final op = operation;
        if (op == null || e.a != op.previewToken) break;
        final st = CoreStatus.of(e.b);
        if (st == CoreStatus.ok) {
          op.previewProblem = null;
          _refreshScene();
        } else if (st == CoreStatus.invalidArg) {
          op.previewProblem = 'Тело с такими параметрами не строится';
        }
      case CoreEventKind.jobProgress:
        if (e.a == exportJob) exportProgress = (e.b / 1000).clamp(0.0, 1.0);
      case CoreEventKind.jobDone:
        if (e.a == exportJob) {
          exportJob = null;
          final st = CoreStatus.of(e.b);
          exportProgress = st == CoreStatus.ok ? 1 : null;
          exportStatus = switch (st) {
            CoreStatus.ok => '$_exportKind сохранён: $_exportPath',
            CoreStatus.cancelled => 'Экспорт $_exportKind отменён',
            _ => 'Не удалось сохранить $_exportKind (${st.name})',
          };
        }
      case CoreEventKind.recomputeStarted:
      case CoreEventKind.recomputeDone:
        // статусы операций и computed_revision; STARTED может прийти без DONE
        _refreshDoc();
        if (e.kind == CoreEventKind.recomputeDone) _refreshScene();
      default:
    }
    _applySlide();
    notifyListeners();
  }

  void _refreshDoc() {
    timeline = doc.timeline();
    params = doc.params();
    undoState = doc.undoState();
    usedSketches = _usedSketches();
  }

  /// Скетчи, на которые ссылаются объёмные операции: в 3D их приглушаем.
  Set<int> usedSketches = const {};

  Set<int> _usedSketches() {
    final out = <int>{};
    for (final f in timeline.features) {
      if (f.type == FeatureType.sketch) continue;
      try {
        final raw = doc.getFeature(f.id);
        final p = raw['params'] is Map
            ? (raw['params'] as Map).cast<String, Object?>()
            : raw;
        final sk = p['sketch'];
        if (sk is num) out.add(sk.toInt());
        for (final r in (p['profiles'] as List? ?? const [])) {
          final m = RegExp(r'^sketch:(\d+)/').firstMatch('$r');
          if (m != null) out.add(int.parse(m.group(1)!));
        }
      } on CoreException {
        // операция без параметров — пропускаем
      }
    }
    return out;
  }

  void _refreshScene() {
    final old = scene;
    scene = doc.acquireScene();
    _followSection();
    old?.release();
  }

  void _refreshSketch() {
    final s = session;
    if (s == null) {
      sketch = SkSnapshot.empty;
      dimensionTexts = const [];
      profiles = const [];
      patterns = const [];
      projections = const [];
      sketchPictures = const [];
      return;
    }
    final snap = s.snapshot;
    // тяжёлые запросы (профили, массивы, параметры) — только при смене
    // снимка и не на каждом кадре перетаскивания (после него — один раз)
    final changed = !identical(snap, sketch) || _sketchStale;
    sketch = snap;
    if (changed && !_dragging) {
      _sketchStale = false;
      try {
        patterns = s.patterns();
      } on CoreException {
        patterns = const [];
      }
      try {
        projections = s.projections();
      } on CoreException {
        projections = const [];
      }
      try {
        sketchPictures = snap.entities.any((e) => e.picture)
            ? s.pictures()
            : const [];
      } on CoreException {
        sketchPictures = const [];
      }
      profiles = s.profiles();
      params = doc.params();
    } else if (changed) {
      _sketchStale = true;
    }
    if (changed) dimensionTexts = s.dimensions();
    selection.removeWhere(
      (id) => sketch.entity(id) == null && sketch.constraint(id) == null,
    );
    // значки ограничений тоже выделяются — ядру отдаём только сущности
    final ents = selectedEntities;
    applicable = ents.isEmpty ? const [] : s.applicableConstraints(ents);
    conflicting = [
      for (final c in sketch.constraints)
        if (c.conflict) c.id,
    ];
  }

  /// Снимок изменился во время перетаскивания — профили и т. п. ждут конца.
  bool _sketchStale = false;

  /// Выполнить вызов ядра; ошибку показать плашкой, а не уронить UI.
  T? _guard<T>(T Function() f) {
    try {
      message = null;
      return f();
    } on CoreException catch (e) {
      message = e.message;
      if (e.status == CoreStatus.overconstrained) {
        conflicting = [
          for (final i in e.items)
            if (i['constraint'] != null) (i['constraint'] as num).toInt(),
        ];
      }
      return null;
    } finally {
      _refreshSketch();
      notifyListeners();
    }
  }

  void dismissMessage() {
    message = null;
    conflicting = const [];
    notifyListeners();
  }

  // ---------------------------------------------------------------------
  // Переходы режимов
  // ---------------------------------------------------------------------

  /// Новый проект открывается сразу на синем холсте (план UI).
  void startFirstSketch() {
    final sketches = timeline.features.where(
      (f) => f.type == FeatureType.sketch,
    );
    if (sketches.isEmpty) {
      final id = _guard(
        () => doc.addFeature(FeatureType.sketch, {'plane': 'origin/xy'}),
      );
      if (id != null) openSketch(id);
    } else if (timeline.features.every((f) => f.type == FeatureType.sketch)) {
      openSketch(sketches.last.id);
    } else {
      mode = EditorMode.model;
      lastSketchId = sketches.last.id;
      _refreshScene();
      notifyListeners();
    }
  }

  /// Восстановить режим после повторного открытия проекта: чертёж
  /// [sketchId] или модель.
  void restoreMode({required bool model, int sketchId = 0}) {
    if (model) {
      if (session != null && core.has3d) acceptSketch(autoExtrude: false);
      return;
    }
    if (sketchId == 0 ||
        !timeline.features.any(
          (f) => f.id == sketchId && f.type == FeatureType.sketch,
        ))
      return;
    if (session?.featureId == sketchId) return;
    if (session != null) acceptSketch(autoExtrude: false);
    openSketch(sketchId);
  }

  void openSketch(int featureId) {
    if (session != null) return;
    final s = _guard(() => doc.openSketch(featureId));
    if (s == null) return;
    session = s;
    lastSketchId = featureId;
    mode = EditorMode.sketch;
    measuring = false;
    _clearSketchMeasure();
    selectPanel = false;
    projecting = false;
    _endEdit();
    sketchRefs = SketchRefs.empty;
    _loadRefs();
    // без выбранного инструмента активно выделение (и в новом проекте)
    tool = SketchTool.select;
    _resetDraw();
    selection.clear();
    _refreshSketch();
    notifyListeners();
  }

  /// Новый чертёж на опорной плоскости (из режима Модель).
  void newSketch({String plane = 'origin/xy'}) {
    final id = _guard(
      () => doc.addFeature(FeatureType.sketch, {'plane': plane}),
    );
    if (id == null) return;
    openSketch(id);
    if (session == null) {
      // не открылся (например, грань не вычислена): не оставлять пустой чертёж
      final msg = message;
      try {
        doc.deleteFeature(id);
      } on CoreException {
        // оставим как есть
      }
      _refreshDoc();
      message = msg;
      notifyListeners();
    }
  }

  /// «Принять чертёж → к модели».
  void acceptSketch({required bool autoExtrude}) {
    if (measuring) {
      measuring = false;
      _clearSketchMeasure();
    }
    final s = session;
    if (s == null) return;
    final profs = s.profiles();
    final id = s.featureId;
    final closed = _guard(() {
      s.close(commit: true);
      session = null; // до обновления в _guard: закрытая сессия недействительна
      return true;
    });
    if (closed != true) return;
    mode = EditorMode.model;
    selectPanel = false;
    projecting = false;
    _endEdit();
    selection.clear();
    _resetDraw();
    _refreshDoc();
    _refreshScene();
    final noBodies = !timeline.features.any(
      (f) => f.type != FeatureType.sketch,
    );
    if (autoExtrude && core.has3d && noBodies && profs.isNotEmpty) {
      startExtrude(id, defaultRegions(id, profs));
    }
    save();
    notifyListeners();
  }

  /// «К чертежу»: последний редактированный или выбранный скетч.
  void toSketch() {
    var id = lastSketchId;
    if (id == 0) {
      final sk = timeline.features.where((f) => f.type == FeatureType.sketch);
      if (sk.isEmpty) {
        newSketch();
        return;
      }
      id = sk.last.id;
    }
    openSketch(id);
  }

  // ---------------------------------------------------------------------
  // Инструменты
  // ---------------------------------------------------------------------

  /// Открыта панель выделения (режимы и фильтры рамки).
  bool selectPanel = false;

  /// Инструмент выделения активен: выбран явно или идёт операция (там
  /// выделение включено всегда). Тогда показываются фильтры выделения.
  bool get selectionToolActive =>
      geoPick == null &&
      (selectPanel ||
          inOperation ||
          (mode == EditorMode.sketch &&
              tool == SketchTool.select &&
              !projecting &&
              !measuring &&
              editTool == null) ||
          (mode == EditorMode.model && !measuring));

  void openSelectPanel() {
    if (mode == EditorMode.sketch) setTool(SketchTool.select);
    projecting = false;
    _endEdit();
    selectPanel = true;
    notifyListeners();
  }

  /// Отмена инструмента: обратно к курсору, панель — к списку инструментов.
  void cancelTool() {
    if (mode == EditorMode.sketch) setTool(SketchTool.select);
    projecting = false;
    _endEdit();
    selectPanel = false;
    notifyListeners();
  }

  void setTool(SketchTool t, {String? group}) {
    // «Размер» при выбранных объектах — сразу ввод значения
    if (t == SketchTool.dimension &&
        mode == EditorMode.sketch &&
        _dimensionFromSelection()) {
      return;
    }
    if (t != SketchTool.select) selectPanel = false;
    projecting = false;
    _endEdit();
    if (group != null) groupVariant[group] = t;
    tool = t;
    if (t != SketchTool.select) lastTool = t;
    _resetDraw();
    if (t != SketchTool.select && t != SketchTool.dimension) selection.clear();
    // размер касаниями: выбранные значки ограничений мешают выбору сущностей
    if (t == SketchTool.dimension) {
      selection.removeWhere((id) => sketch.constraint(id) != null);
    }
    _refreshSketch();
    notifyListeners();
  }

  /// Сплайн: через точки (true) или по полюсам; коническая кривая: rho.
  bool splineFit = true;
  double conicRho = 0.5;

  void toggleSplineFit() {
    splineFit = !splineFit;
    notifyListeners();
  }

  /// Завершить сплайн (двойное касание, Enter, кнопка).
  void finishSpline() {
    if (tool != SketchTool.spline || session == null) return;
    // двойное касание ставит лишнюю точку рядом с последней
    final pts = <Vec2>[];
    for (final q in placed) {
      if (pts.isEmpty || (q - pts.last).length > 1e-3) pts.add(q);
    }
    if (pts.length < 2) {
      _resetDraw();
      notifyListeners();
      return;
    }
    placed
      ..clear()
      ..addAll(pts);
    placedSnaps
      ..clear()
      ..addAll(List.filled(pts.length, Snap.none));
    _commitShape();
    notifyListeners();
  }

  /// Пробел — повторить последний инструмент.
  void repeatLastTool() => setTool(lastTool);

  void _resetDraw() {
    placed.clear();
    placedSnaps.clear();
    chainPoint = null;
    snap = Snap.none;
  }

  /// Esc: отмена фигуры → снять выбор → выйти из инструмента.
  bool escape() {
    if (geoPick != null) {
      cancelGeoPick();
    } else if (sectionPick != null && !inOperation) {
      sectionPick = null;
    } else if (replacingFrom != null) {
      replacingFrom = null;
    } else if (editingDimension != null) {
      editingDimension = null;
    } else if (placed.isNotEmpty || chainPoint != null) {
      // отменить фигуру и сразу перейти к выделению
      _resetDraw();
      if (mode == EditorMode.sketch) tool = SketchTool.select;
    } else if (mode == EditorMode.sketch && tool != SketchTool.select) {
      tool = SketchTool.select;
    } else if (selection.isNotEmpty) {
      selection.clear();
      _refreshSketch();
    } else if (mode == EditorMode.sketch && tool != SketchTool.select) {
      tool = SketchTool.select;
    } else if (selectPanel) {
      selectPanel = false;
    } else if (painting && modelPicks.isEmpty) {
      stopPainting();
    } else if (projecting) {
      projecting = false;
      _endEdit();
    } else if (editTool != null) {
      if (editFirst != null || offsetIds.isNotEmpty) {
        editFirst = null;
        offsetIds = [];
        selection.clear();
        _refreshSketch();
      } else {
        _endEdit();
      }
    } else {
      return false;
    }
    notifyListeners();
    return true;
  }

  void toggleConstruction() {
    if (selection.isNotEmpty) {
      final ids = selection
          .where((id) => sketch.entity(id)?.isCurve ?? false)
          .toList();
      final allOn = ids.every((id) => sketch.entity(id)!.construction);
      _guard(() => session?.setConstruction(ids, !allOn));
      return;
    }
    construction = !construction;
    notifyListeners();
  }

  void setSnapObjects(bool v) {
    snapObjects = v;
    notifyListeners();
  }

  void setSnapGrid(bool v) {
    snapGrid = v;
    notifyListeners();
  }

  void setGlyphs(GlyphVisibility v) {
    glyphs = v;
    notifyListeners();
  }

  void setShowDimensionFields(bool v) {
    showDimensionFields = v;
    notifyListeners();
  }

  /// Текущая подсказка следующего шага.
  String? get hint {
    if (mode != EditorMode.sketch) return null;
    if (editHint != null) return editHint;
    if (replacingFrom != null)
      return 'Коснитесь линии или точки, на которую перенести зависимости';
    final n = placed.length;
    return switch (tool) {
      SketchTool.select =>
        selection.isEmpty ? 'Коснитесь элемента или протяните рамку' : null,
      SketchTool.line =>
        n == 0 && chainPoint == null
            ? 'Коснитесь начала отрезка'
            : 'Коснитесь конца отрезка или введите длину',
      SketchTool.lineMid =>
        n == 0
            ? 'Коснитесь середины отрезка'
            : 'Коснитесь конца отрезка или введите половину длины',
      SketchTool.rect2pt =>
        n == 0
            ? 'Коснитесь первого угла'
            : 'Коснитесь второго угла или введите размер',
      SketchTool.rectCenter => n == 0 ? 'Коснитесь центра' : 'Коснитесь угла',
      SketchTool.rect3pt =>
        n == 0
            ? 'Коснитесь начала первой стороны'
            : n == 1
            ? 'Коснитесь конца первой стороны'
            : 'Коснитесь точки, задающей ширину',
      SketchTool.circleCenter => n == 0 ? 'Коснитесь центра' : 'Задайте радиус',
      SketchTool.circle2pt =>
        n == 0 ? 'Коснитесь первой точки диаметра' : 'Коснитесь второй точки',
      SketchTool.circle3pt => 'Коснитесь точки ${n + 1} из 3',
      SketchTool.arc3pt =>
        n == 0
            ? 'Коснитесь начала дуги'
            : n == 1
            ? 'Коснитесь конца дуги'
            : 'Коснитесь точки на дуге',
      SketchTool.arcCenter =>
        n == 0
            ? 'Коснитесь центра дуги'
            : n == 1
            ? 'Коснитесь начала дуги'
            : 'Коснитесь конца дуги',
      SketchTool.ellipse =>
        n == 0
            ? 'Коснитесь центра эллипса'
            : n == 1
            ? 'Коснитесь конца большой полуоси'
            : 'Задайте малую полуось',
      SketchTool.spline =>
        n < 2
            ? 'Коснитесь точек сплайна по порядку'
            : 'Ещё точки; двойное касание или Enter — завершить',
      SketchTool.conic =>
        n == 0
            ? 'Коснитесь начала кривой'
            : n == 1
            ? 'Коснитесь конца кривой'
            : 'Коснитесь вершины — пересечения касательных',
      SketchTool.polygon =>
        n == 0
            ? 'Коснитесь центра многоугольника'
            : 'Коснитесь вершины ($polygonSides сторон)',
      SketchTool.slot =>
        n == 0
            ? 'Коснитесь центра первого торца слота'
            : n == 1
            ? 'Коснитесь центра второго торца'
            : 'Задайте ширину слота',
      SketchTool.arcSlot =>
        n == 0
            ? 'Коснитесь центра дуги слота'
            : n == 1
            ? 'Коснитесь начала средней линии'
            : n == 2
            ? 'Коснитесь конца средней линии'
            : 'Задайте ширину слота',
      SketchTool.point => 'Коснитесь места точки',
      SketchTool.dimension =>
        selection.isEmpty
            ? 'Коснитесь отрезка, окружности, дуги или точки'
            : 'Коснитесь второй сущности (расстояние, угол) или места подписи',
    };
  }

  /// Рёбра тел и сечение на плоскости открытого чертежа.
  SketchRefs sketchRefs = SketchRefs.empty;

  // ---------------------------------------------------------------------
  // Проекция рёбер модели в чертёж (0.11)
  // ---------------------------------------------------------------------

  /// Инструменты правки чертежа (ядро 0.16): 'trim', 'extend', 'break' —
  /// каждое касание кривой одна операция; 'fillet', 'chamfer' — два
  /// отрезка; 'offset' — цепочка (выделенная или касанием), затем сторона.
  String? editTool;
  int? editFirst;
  Vec2? _blendAt;
  List<int> offsetIds = [];

  /// Радиус скругления, катет фаски (выражение).
  String editValue = '2 mm';

  void setEditValue(String v) {
    editValue = v;
    notifyListeners();
  }

  void _endEdit() {
    editTool = null;
    editFirst = null;
    offsetIds = [];
  }

  void setEditTool(String t) {
    if (mode != EditorMode.sketch) return;
    final keep = t == 'offset'
        ? [...selection.where((id) => sketch.entity(id)?.isCurve ?? false)]
        : <int>[];
    setTool(SketchTool.select);
    editTool = t;
    selectPanel = false;
    if (keep.isNotEmpty) {
      offsetIds = keep;
      selection
        ..clear()
        ..addAll(keep);
    } else {
      selection.clear();
    }
    _refreshSketch();
    notifyListeners();
  }

  String? get editHint => switch (editTool) {
    'trim' => 'Коснитесь участка кривой, который нужно убрать',
    'extend' => 'Коснитесь конца отрезка или дуги, который нужно удлинить',
    'break' => 'Коснитесь кривой там, где её нужно разбить',
    'fillet' || 'chamfer' =>
      editFirst == null
          ? 'Коснитесь первого отрезка угла'
          : 'Коснитесь второго отрезка угла',
    'blend' =>
      editFirst == null
          ? 'Коснитесь первой кривой у нужного конца'
          : 'Коснитесь второй кривой у нужного конца',
    'offset' =>
      offsetIds.isEmpty
          ? 'Коснитесь кривой (берётся вся цепочка) или выделите её заранее'
          : 'Коснитесь стороны и расстояния смещения',
    _ => null,
  };

  double? _evalLen(String e) {
    try {
      return doc.evalExpr(e, expected: ValueDim.length).value;
    } on CoreException {
      return null;
    }
  }

  /// Расстояние от точки до кривой чертежа.
  double _curveDist(SkEntity e, Vec2 p) {
    switch (e.type) {
      case SkEntityType.line:
        return _segDist(p, e.p0, e.p1);
      case SkEntityType.circle || SkEntityType.arc:
        return ((p - Vec2(e.g[0], e.g[1])).length - e.g[2]).abs();
      default:
        return double.infinity;
    }
  }

  /// Касание в режиме правки.
  void editAt(Vec2 at, double radius) {
    final s = session;
    final t = editTool;
    if (s == null || t == null) return;
    final curves = [
      for (final id in s.pick(at, radius, filter: PickFilter.curves))
        if (sketch.entity(id)?.isCurve ?? false) id,
    ];
    final hit = curves
        .where((id) => !(sketch.entity(id)?.external ?? true))
        .firstOrNull;
    switch (t) {
      case 'trim' || 'extend' || 'break':
        if (hit == null) return;
        final ok = _guard(
          () => switch (t) {
            'trim' => s.trim(hit, at),
            'extend' => s.extend(hit, at),
            _ => s.breakAt(hit, at),
          },
        );
        if (ok != null) _afterEdit();
      case 'fillet' || 'chamfer':
        if (hit == null || sketch.entity(hit)?.type != SkEntityType.line) {
          message = 'Нужен отрезок';
          notifyListeners();
          return;
        }
        if (editFirst == null || editFirst == hit) {
          editFirst = hit;
          selection
            ..clear()
            ..add(hit);
          _refreshSketch();
          notifyListeners();
          return;
        }
        final a = editFirst!;
        final v = _evalLen(editValue) ?? 2;
        final r = _guard(
          () => t == 'fillet'
              ? s.filletCorner(a, hit, v)
              : s.chamferCorner(a, hit, v, v),
        );
        editFirst = null;
        selection.clear();
        if (r != null) _afterEdit();
        _refreshSketch();
        notifyListeners();
      case 'blend':
        if (hit == null) return;
        if (editFirst == null || editFirst == hit) {
          editFirst = hit;
          _blendAt = at;
          selection
            ..clear()
            ..add(hit);
          _refreshSketch();
          notifyListeners();
          return;
        }
        final a = editFirst!, pa = _blendAt ?? at;
        final r = _guard(() => s.addBlend(a, pa, hit, at));
        editFirst = null;
        selection.clear();
        if (r != null) _afterEdit();
        _refreshSketch();
        notifyListeners();
      case 'offset':
        if (offsetIds.isEmpty) {
          if (hit == null) return;
          List<int> chain;
          try {
            chain = s.chain(hit);
          } on CoreException {
            chain = [hit];
          }
          offsetIds = [
            for (final id in (chain.isEmpty ? [hit] : chain))
              if (sketch.entity(id)?.isCurve ?? false) id,
          ];
          selection
            ..clear()
            ..addAll(offsetIds);
          _refreshSketch();
          notifyListeners();
          return;
        }
        var d = double.infinity;
        for (final id in offsetIds) {
          final e = sketch.entity(id);
          if (e != null) d = math.min(d, _curveDist(e, at));
        }
        if (!d.isFinite || d < 1e-6) return;
        // расстояние — округлённое по сетке 0,1 мм; ведущий размер правится потом
        final dist = (d * 10).roundToDouble() / 10;
        final ids = offsetIds;
        final r = _guard(() => s.offset(ids, dist, at));
        offsetIds = [];
        selection.clear();
        if (r != null) {
          final created = [
            for (final v in (r['created'] as List? ?? const []))
              (v as num).toInt(),
          ];
          selection.addAll(
            created.where((id) => sketch.entity(id)?.isCurve ?? true),
          );
          _afterEdit();
        }
        _refreshSketch();
        notifyListeners();
    }
  }

  void _afterEdit() {
    _refreshSketch();
    _saveSoon();
    notifyListeners();
  }

  /// Перемещение, поворот, масштаб выделенного (или копия).
  bool transformSelection({
    Vec2 move = const Vec2(0, 0),
    double angleDeg = 0,
    double scale = 1,
    bool copy = false,
  }) {
    final s = session;
    final ids = [...selection];
    if (s == null || ids.isEmpty) return false;
    // центр — середина рамки выделенного
    var minX = double.infinity,
        minY = double.infinity,
        maxX = -double.infinity,
        maxY = -double.infinity;
    void add(double x, double y) {
      minX = math.min(minX, x);
      minY = math.min(minY, y);
      maxX = math.max(maxX, x);
      maxY = math.max(maxY, y);
    }

    for (final id in ids) {
      final e = sketch.entity(id);
      if (e == null) continue;
      switch (e.type) {
        case SkEntityType.point:
          add(e.g[0], e.g[1]);
        case SkEntityType.line:
          add(e.g[0], e.g[1]);
          add(e.g[2], e.g[3]);
        case SkEntityType.circle || SkEntityType.arc:
          add(e.g[0] - e.g[2], e.g[1] - e.g[2]);
          add(e.g[0] + e.g[2], e.g[1] + e.g[2]);
        default:
      }
    }
    final center = minX.isFinite
        ? Vec2((minX + maxX) / 2, (minY + maxY) / 2)
        : const Vec2(0, 0);
    final r = _guard(
      () => s.transform(
        ids,
        move: move,
        angle: angleDeg * math.pi / 180,
        center: center,
        scale: scale,
        copy: copy,
      ),
    );
    if (r == null) return false;
    if (copy) {
      selection
        ..clear()
        ..addAll(r);
    }
    _afterEdit();
    return true;
  }

  /// Инструмент «Проекция»: касание пунктирного ребра модели делает его
  /// неподвижной сущностью чертежа, к которой можно ставить ограничения.
  bool projecting = false;

  void toggleProject() {
    if (mode != EditorMode.sketch) return;
    final on = !projecting;
    if (on) setTool(SketchTool.select);
    selectPanel = false;
    projecting = on;
    selection.clear();
    notifyListeners();
  }

  /// Ссылка на ребро модели под точкой (ближайшее в пределах [radius]).
  String? refEdgeAt(Vec2 at, double radius) {
    String? best;
    var bestD = radius;
    for (final e in dashedRefEdges) {
      for (var i = 0; i + 1 < e.pts.length; i++) {
        final d = _segDist(at, e.pts[i], e.pts[i + 1]);
        if (d <= bestD) {
          bestD = d;
          best = e.ref;
        }
      }
    }
    return best;
  }

  static double _segDist(Vec2 p, Vec2 a, Vec2 b) {
    final ab = b - a;
    final l2 = ab.x * ab.x + ab.y * ab.y;
    var t = l2 == 0 ? 0.0 : ((p.x - a.x) * ab.x + (p.y - a.y) * ab.y) / l2;
    t = t.clamp(0.0, 1.0);
    final q = Vec2(a.x + ab.x * t, a.y + ab.y * t);
    return Vec2(p.x - q.x, p.y - q.y).length;
  }

  /// Касание в режиме проекции. true — ребро найдено (спроецировано или
  /// пропущено ядром с сообщением).
  bool projectAt(Vec2 at, double radius) {
    final dashed = passiveAt(at, radius);
    if (dashed != null) {
      solidifyProjections([dashed]);
      return true;
    }
    final ref = refEdgeAt(at, radius);
    if (ref == null) return false;
    projectRefs([ref]);
    return true;
  }

  /// Все рёбра модели, видимые в чертеже.
  List<int> projectAll() {
    final dashed = [
      for (final e in sketch.entities)
        if (e.projection && e.passive && e.isCurve) e.id,
    ];
    if (dashed.isNotEmpty) {
      _guard(() => session?.setProjectionPassive(dashed, false));
    }
    final created = projectRefs(
      {for (final e in dashedRefEdges) e.ref}.toList(),
    );
    return [...dashed, ...created];
  }

  // ------------------------------------------------ пунктирные проекции (0.29)
  //
  // Рёбра модели в чертеже — синий пунктир. Касание выделяет линию (она
  // становится пунктирной проекцией: к ней можно привязываться), двойное —
  // делает её сплошной проекцией (участвует в областях), тройное — выделяет
  // путь из пунктирных линий, четыре — все выделенные пунктирные становятся
  // сплошными. Сплошная проекция следует за ребром и не редактируется; если
  // ребро пропало, а от неё что-то зависит, она жёлтая (broken).

  SketchRefs? _visRefsOf;
  List<({String ref, List<Vec2> pts})>? _visRefsEdges;
  SketchRefs _visRefs = SketchRefs.empty;

  /// Фон чертежа: пунктирные рёбра модели (без спроецированных) и сечение.
  SketchRefs get visibleRefs {
    final edges = dashedRefEdges;
    if (identical(_visRefsOf, sketchRefs) && identical(_visRefsEdges, edges)) {
      return _visRefs;
    }
    _visRefsOf = sketchRefs;
    _visRefsEdges = edges;
    return _visRefs = SketchRefs(
      revision: sketchRefs.revision,
      edges: edges,
      section: sketchRefs.section,
    );
  }

  /// Проекции скетча с их рёбрами (обновляются со снимком).
  List<SkProjection> projections = const [];

  SketchRefs? _dashRefsOf;
  SkSnapshot? _dashSnapOf;
  List<({String ref, List<Vec2> pts})> _dashRefs = const [];

  /// Рёбра модели, которые рисуются пунктиром: ещё не спроецированные и без
  /// повторов по месту (верхнее и нижнее ребро тела проецируются в одну линию).
  List<({String ref, List<Vec2> pts})> get dashedRefEdges {
    if (identical(_dashRefsOf, sketchRefs) && identical(_dashSnapOf, sketch)) {
      return _dashRefs;
    }
    final taken = {for (final p in projections) p.source};
    final keys = <String>{
      for (final e in sketch.entities)
        if (e.projection && e.isCurve) ?_entityKey(e),
    };
    final out = <({String ref, List<Vec2> pts})>[];
    for (final e in sketchRefs.edges) {
      if (e.pts.length < 2 || taken.contains(e.ref)) continue;
      if (!keys.add(_polyKey(e.pts))) continue;
      out.add(e);
    }
    _dashRefsOf = sketchRefs;
    _dashSnapOf = sketch;
    return _dashRefs = out;
  }

  static String _k(double v) => (v * 100).round().toString();
  static String _ptKey(Vec2 p) => '${_k(p.x)},${_k(p.y)}';

  static String _shapeKey(
    Vec2 a,
    Vec2 b,
    double x0,
    double y0,
    double x1,
    double y1,
    bool closed,
  ) {
    final box = '${_k(x0)},${_k(y0)},${_k(x1)},${_k(y1)}';
    if (closed) return 'c$box';
    final ka = _ptKey(a), kb = _ptKey(b);
    return ka.compareTo(kb) <= 0 ? 'o$box|$ka|$kb' : 'o$box|$kb|$ka';
  }

  static String _polyKey(List<Vec2> pts) {
    var x0 = double.infinity, y0 = double.infinity;
    var x1 = -double.infinity, y1 = -double.infinity;
    for (final p in pts) {
      x0 = math.min(x0, p.x);
      y0 = math.min(y0, p.y);
      x1 = math.max(x1, p.x);
      y1 = math.max(y1, p.y);
    }
    return _shapeKey(
      pts.first,
      pts.last,
      x0,
      y0,
      x1,
      y1,
      pts.first.distanceTo(pts.last) < 1e-6,
    );
  }

  /// Концы кривой-проекции (null — замкнутая или не отрезок/дуга/окружность).
  static (Vec2, Vec2)? _entityEnds(SkEntity e) => switch (e.type) {
    SkEntityType.line => (e.p0, e.p1),
    SkEntityType.arc => (
      Vec2(
        e.g[0] + e.g[2] * math.cos(e.g[3]),
        e.g[1] + e.g[2] * math.sin(e.g[3]),
      ),
      Vec2(
        e.g[0] + e.g[2] * math.cos(e.g[4]),
        e.g[1] + e.g[2] * math.sin(e.g[4]),
      ),
    ),
    _ => null,
  };

  static String? _entityKey(SkEntity e) {
    switch (e.type) {
      case SkEntityType.line:
        return _shapeKey(
          e.p0,
          e.p1,
          math.min(e.g[0], e.g[2]),
          math.min(e.g[1], e.g[3]),
          math.max(e.g[0], e.g[2]),
          math.max(e.g[1], e.g[3]),
          false,
        );
      case SkEntityType.circle:
        final r = e.g[2];
        return _shapeKey(
          e.p0,
          e.p0,
          e.g[0] - r,
          e.g[1] - r,
          e.g[0] + r,
          e.g[1] + r,
          true,
        );
      case SkEntityType.arc:
        final (a, b) = _entityEnds(e)!;
        final pts = [a, b];
        final cx = e.g[0], cy = e.g[1], r = e.g[2], a0 = e.g[3];
        var a1 = e.g[4];
        while (a1 < a0) {
          a1 += 2 * math.pi;
        }
        for (var k = (a0 / (math.pi / 2)).ceil(); k * math.pi / 2 <= a1; k++) {
          final t = k * math.pi / 2;
          pts.add(Vec2(cx + r * math.cos(t), cy + r * math.sin(t)));
        }
        var x0 = double.infinity, y0 = double.infinity;
        var x1 = -double.infinity, y1 = -double.infinity;
        for (final p in pts) {
          x0 = math.min(x0, p.x);
          y0 = math.min(y0, p.y);
          x1 = math.max(x1, p.x);
          y1 = math.max(y1, p.y);
        }
        return _shapeKey(a, b, x0, y0, x1, y1, false);
      default:
        return null;
    }
  }

  /// Пунктирная проекция под точкой.
  int? passiveAt(Vec2 at, double radius) {
    final s = session;
    if (s == null) return null;
    for (final id in s.pick(at, radius, filter: PickFilter.curves)) {
      final e = sketch.entity(id);
      if (e != null && e.projection && e.passive) return id;
    }
    return null;
  }

  /// Пунктирные проекции → сплошные (входят в области). Один шаг отмены.
  void solidifyProjections(List<int> ids) {
    if (ids.isEmpty) return;
    final ok = _guard(() {
      session?.setProjectionPassive(ids, false);
      return true;
    });
    if (ok == true) {
      showNotice(
        ids.length == 1
            ? 'Проекция стала сплошной'
            : 'Сплошных проекций: ${ids.length}',
      );
    }
  }

  /// Выделенные пунктирные проекции.
  List<int> get selectedPassive => [
    for (final id in selection)
      if (sketch.entity(id) case final e?
          when e.projection && e.passive && e.isCurve)
        id,
  ];

  Timer? _dashTimer;

  /// Серия касаний по пунктирной линии ([count] — номер касания в серии).
  /// true — касание обработано здесь; false — обычное выделение.
  bool dashedTap(Vec2 at, double radius, int count) {
    _dashTimer?.cancel();
    _dashTimer = null;
    if (count < 2 || mode != EditorMode.sketch || replacingFrom != null) {
      return false;
    }
    final id = passiveAt(at, radius);
    if (id == null) return false;
    if (count == 2) {
      // ждём: третье касание выделит путь, а не сделает линию сплошной
      _dashTimer = Timer(const Duration(milliseconds: 320), () {
        _dashTimer = null;
        if (_disposed || sketch.entity(id)?.passive != true) return;
        solidifyProjections([id]);
      });
      return true;
    }
    if (count == 3) {
      selectDashedPath(id);
      return true;
    }
    final ids = selectedPassive;
    solidifyProjections(ids.isEmpty ? [id] : ids);
    return true;
  }

  /// Путь из пунктирных линий от проекции [id]: через вершины, где
  /// сходятся ровно две пунктирные линии. Ещё не спроецированные рёбра пути
  /// проецируются пунктиром; весь путь добавляется к выделению.
  void selectDashedPath(int id) {
    final s = session;
    if (s == null) return;
    // элементы: пунктирные проекции и пунктирные рёбра модели
    final items = <({int? id, String? ref, Vec2? a, Vec2? b})>[];
    for (final e in sketch.entities) {
      if (!e.projection || !e.passive || !e.isCurve) continue;
      final ends = _entityEnds(e);
      items.add((id: e.id, ref: null, a: ends?.$1, b: ends?.$2));
    }
    for (final e in dashedRefEdges) {
      final closed = e.pts.first.distanceTo(e.pts.last) < 1e-6;
      items.add((
        id: null,
        ref: e.ref,
        a: closed ? null : e.pts.first,
        b: closed ? null : e.pts.last,
      ));
    }
    final start = items.indexWhere((x) => x.id == id);
    if (start < 0) return;
    const tol = 1e-3;
    List<int> touching(Vec2 p) => [
      for (var i = 0; i < items.length; i++)
        if ((items[i].a?.distanceTo(p) ?? double.infinity) < tol ||
            (items[i].b?.distanceTo(p) ?? double.infinity) < tol)
          i,
    ];
    final seen = <int>{start};
    void walk(int cur, Vec2? from) {
      while (from != null) {
        final next = touching(from).where((i) => i != cur).toList();
        if (next.length != 1 || !seen.add(next.first)) return;
        cur = next.first;
        final it = items[cur];
        from = (it.a != null && it.a!.distanceTo(from) < tol) ? it.b : it.a;
      }
    }

    walk(start, items[start].a);
    walk(start, items[start].b);
    final ids = [for (final i in seen) ?items[i].id];
    final refs = [for (final i in seen) ?items[i].ref];
    if (refs.isNotEmpty) {
      final r = _guard(() => s.projectEdges(refs, passive: true));
      if (r != null) ids.addAll(r.created);
    }
    _refreshSketch();
    selection.addAll(ids.where((x) => sketch.entity(x)?.isCurve ?? false));
    notifyListeners();
  }

  List<int> projectRefs(List<String> refs) {
    final s = session;
    if (s == null || refs.isEmpty) return const [];
    final r = _guard(() => s.projectEdges(refs));
    if (r == null) return const [];
    _refreshSketch();
    selection
      ..clear()
      ..addAll(
        r.created.where(
          (id) => sketch.entities.any((e) => e.id == id && e.isCurve),
        ),
      );
    if (r.created.isEmpty && r.skipped.isNotEmpty) {
      message = 'Ребро не проецируется: ${r.skipped.first}';
    }
    notifyListeners();
    return r.created;
  }

  void _loadRefs() {
    try {
      final r = doc.sketchRefs(lastSketchId);
      if (r.revision != sketchRefs.revision || r.revision < 0) {
        sketchRefs = r;
        notifyListeners();
      }
    } on CoreException {
      // ядро без проекций или ещё не пересчитано: показываем что было
    }
  }

  /// Движение указателя над холстом (наведение или перетаскивание при
  /// рисовании). [radius] — радиус привязки в мм скетча.
  void pointerMove(Vec2 at, double radius, {double? gridStep}) {
    cursor = at;
    snap = _snapAt(at, radius, gridStep);
    _trackArc(_effective(at));
    notifyListeners();
  }

  /// Дуга от центра: по часовой стрелке. Направление задаётся тем, в
  /// какую сторону указатель ушёл от начальной точки, и меняется, когда
  /// он возвращается через неё и уходит в другую сторону.
  bool arcCw = false;
  double _arcSweep = 0;
  double? _arcLast;

  void _trackArc(Vec2 at) {
    if (!(tool == SketchTool.arcCenter || tool == SketchTool.arcSlot) ||
        placed.length != 2) {
      if (placed.length < 2) {
        _arcLast = null;
        _arcSweep = 0;
        arcCw = false;
      }
      return;
    }
    final c = placed[0];
    if (at.distanceTo(c) < 1e-9) return;
    double wrap(double a) => math.atan2(math.sin(a), math.cos(a));
    final a = math.atan2(at.y - c.y, at.x - c.x);
    final last = _arcLast;
    if (last == null) {
      final a0 = math.atan2(placed[1].y - c.y, placed[1].x - c.x);
      _arcSweep = wrap(a - a0);
    } else {
      _arcSweep = (_arcSweep + wrap(a - last)).clamp(-2 * math.pi, 2 * math.pi);
    }
    _arcLast = a;
    if (_arcSweep.abs() > 1e-6) arcCw = _arcSweep < 0;
  }

  Snap _snapAt(
    Vec2 at,
    double radius,
    double? gridStep, {
    List<int> exclude = const [],
    bool noFrom = false,
  }) {
    final s = session;
    if (s == null) return Snap.none;
    if (snapObjects) {
      final from = noFrom
          ? null
          : placed.isNotEmpty
          ? placed.last
          : chainPoint != null
          ? _pointPos(chainPoint!)
          : null;
      // приоритет ядра: точки и начало координат → центры → середины →
      // горизонталь/вертикаль → кривые и отрезки → оси; затем сетка
      final r = s.snap(at, radius, from: from, exclude: exclude);
      if (!r.isNone) return r;
      final rs = _refSnap(at, radius);
      if (rs != null) return rs;
    }
    if (snapGrid && gridStep != null) {
      final g = Vec2(
        (at.x / gridStep).roundToDouble() * gridStep,
        (at.y / gridStep).roundToDouble() * gridStep,
      );
      if (g.distanceTo(at) <= radius) {
        // привязка к сетке — только координаты, без ограничения
        return Snap(SnapKind.none, 0, g);
      }
    }
    return Snap.none;
  }

  Vec2 snapped(Vec2 at) => snap.at == Vec2.zero && snap.isNone ? at : snap.at;

  Vec2? _pointPos(int id) {
    final e = sketch.entity(id);
    return e == null ? null : Vec2(e.g[0], e.g[1]);
  }

  /// Касание/клик по холсту инструментом рисования.
  void place(Vec2 raw, double radius, {double? gridStep}) {
    if (session == null) return;
    snap = _snapAt(raw, radius, gridStep);
    final at = _effective(raw);
    final s = snap;
    if (tool == SketchTool.line && placed.isEmpty && chainPoint != null) {
      placed.add(_pointPos(chainPoint!)!);
      placedSnaps.add(Snap(SnapKind.point, chainPoint!, placed.last));
    }
    _trackArc(at);
    placed.add(at);
    placedSnaps.add(s);
    if (placed.length >= tool.points) {
      _commitShape();
    }
    notifyListeners();
  }

  Vec2 _effective(Vec2 raw) {
    if (snap.isNone && snap.target == 0 && snap.at == Vec2.zero) return raw;
    return snap.at;
  }

  /// Точное значение с клавиатуры для текущей фигуры (длина / размер).
  void placeWithValue({
    double? length,
    double? width,
    double? height,
    double? radius,
  }) {
    if (placed.isEmpty && chainPoint == null) return;
    final start = placed.isNotEmpty ? placed.first : _pointPos(chainPoint!)!;
    final c = cursor ?? start + const Vec2(10, 0);
    switch (tool) {
      case SketchTool.line when length != null:
        final d = c - start;
        final l = d.length == 0 ? 1.0 : d.length;
        final end = start + d * (length / l);
        if (placed.isEmpty) placed.add(start);
        placed.add(end);
        placedSnaps.addAll([Snap.none, Snap.none]);
        _commitShape(exactLength: length);
      case SketchTool.rect2pt:
        final w = width ?? (c.x - start.x).abs();
        final h = height ?? (c.y - start.y).abs();
        final sx = c.x >= start.x ? 1 : -1, sy = c.y >= start.y ? 1 : -1;
        placed.add(Vec2(start.x + sx * w, start.y + sy * h));
        placedSnaps.add(Snap.none);
        _commitShape(exactW: width, exactH: height);
      case SketchTool.circleCenter when radius != null:
        placed.add(start + Vec2(radius, 0));
        placedSnaps.add(Snap.none);
        _commitShape(exactR: radius);
      default:
    }
    notifyListeners();
  }

  String _num(double v) => '${(v * 1000).round() / 1000} mm';

  void _commitShape({
    double? exactLength,
    double? exactW,
    double? exactH,
    double? exactR,
  }) {
    final s = session!;
    final p = List.of(placed);
    final sn = List.of(placedSnaps);
    _guard(() {
      switch (tool) {
        case SketchTool.point:
          s.addPoint(p[0]);
        case SketchTool.line:
          final id = s.addLine(p[0], p[1]);
          final e = s.snapshot.entity(id)!;
          _applySnaps(s, [e.pts[0], e.pts[1]], sn);
          if (construction) s.setConstruction([id], true);
          if (exactLength != null) {
            s.addDimension(
              SkConstraintType.distance,
              [id],
              expr: _num(exactLength),
              label: _mid(p[0], p[1]),
            );
          }
          placed.clear();
          placedSnaps.clear();
          // конец пришёлся на уже существующую точку — контур замкнут
          if (sn.length > 1 &&
              (sn[1].kind == SnapKind.point || sn[1].kind == SnapKind.origin) &&
              sn[1].target != 0) {
            chainPoint = null;
            return;
          }
          // без автоперехода к выделению цепочка продолжается; с ним
          // _toolUsed ниже её сбросит (один отрезок — и к выделению)
          chainPoint = s.snapshot.entity(id)!.pts[1];
          return;
        case SketchTool.ellipse:
          // центр, конец большой полуоси, точка на малой полуоси
          final u = p[1] - p[0];
          final l = u.length == 0 ? 1.0 : u.length;
          final b =
              ((p[2].x - p[0].x) * -u.y + (p[2].y - p[0].y) * u.x).abs() / l;
          final ids = s.addEllipse(p[0], p[1], b < 1e-6 ? l / 2 : b);
          if (construction) s.setConstruction([ids.first], true);
        case SketchTool.conic:
          // начало, конец, вершина (пересечение касательных)
          final id = s.addConic(p[0], p[1], p[2], conicRho);
          if (construction && id != 0) s.setConstruction([id], true);
        case SketchTool.spline:
          final id = s.addSpline(p, fit: splineFit);
          if (construction && id != 0) s.setConstruction([id], true);
        case SketchTool.lineMid:
          // отрезок от середины: середина — точка с ограничением «середина»
          final a = p[0] * 2 - p[1];
          final id = s.addLine(a, p[1]);
          final mid = s.addPoint(p[0]);
          s.addConstraint(SkConstraintType.midpoint, [mid, id]);
          _applySnaps(s, [mid, s.snapshot.entity(id)!.pts[1]], sn);
          if (construction) s.setConstruction([id], true);
          if (exactLength != null) {
            s.addDimension(
              SkConstraintType.distance,
              [id],
              expr: _num(exactLength * 2),
              label: p[1],
            );
          }
        case SketchTool.rect2pt:
          final ids = s.addRect(p[0], p[1]);
          _afterRect(s, ids, sn, exactW, exactH, [p[0], p[1]]);
        case SketchTool.rectCenter:
          final ids = s.addRectCenter(p[0], p[1]);
          _afterRect(
            s,
            ids.sublist(0, 4),
            [Snap.none, sn[1]],
            null,
            null,
            [p[0], p[1]],
          );
          _applySnaps(s, [ids[4]], [sn[0]]);
        case SketchTool.rect3pt:
          final ids = s.addRect3pt(p[0], p[1], p[2]);
          if (construction) s.setConstruction(ids, true);
        case SketchTool.circleCenter:
          final id = s.addCircle(p[0], p[0].distanceTo(p[1]));
          final e = s.snapshot.entity(id)!;
          _applySnaps(s, [e.pts[0]], [sn[0]]);
          if (construction) s.setConstruction([id], true);
          if (exactR != null) {
            s.addDimension(
              SkConstraintType.diameter,
              [id],
              expr: _num(exactR * 2),
              label: p[0] + Vec2(exactR * 0.7, exactR * 0.7),
            );
          }
        case SketchTool.circle2pt:
          final c = _mid(p[0], p[1]);
          final id = s.addCircle(c, p[0].distanceTo(p[1]) / 2);
          if (construction) s.setConstruction([id], true);
        case SketchTool.circle3pt:
          final cc = _circumcenter(p[0], p[1], p[2]);
          if (cc == null)
            throw const CoreException(
              CoreStatus.invalidArg,
              'Точки на одной прямой',
            );
          final id = s.addCircle(cc, cc.distanceTo(p[0]));
          if (construction) s.setConstruction([id], true);
        case SketchTool.arc3pt:
          // точки: начало, конец, точка на дуге
          final id = s.addArc3pt(p[0], p[2], p[1]);
          if (construction) s.setConstruction([id], true);
        case SketchTool.arcCenter:
          final r = p[0].distanceTo(p[1]);
          final a0 = math.atan2(p[1].y - p[0].y, p[1].x - p[0].x);
          final a1 = math.atan2(p[2].y - p[0].y, p[2].x - p[0].x);
          // ядро строит дугу против часовой от a0 к a1
          final id = arcCw
              ? s.addArc(p[0], r, a1, a0)
              : s.addArc(p[0], r, a0, a1);
          if (construction) s.setConstruction([id], true);
        case SketchTool.polygon:
          final ids = s.addPolygon(
            p[0],
            p[1],
            polygonSides,
            inscribed: polygonInscribed,
          );
          if (construction)
            s.setConstruction(ids.sublist(0, polygonSides), true);
        case SketchTool.slot:
          final ids = s.addSlot(p[0], p[1], slotWidth(p[0], p[1], p[2]) * 2);
          if (construction) s.setConstruction(ids.sublist(0, 4), true);
        case SketchTool.arcSlot:
          final r = p[0].distanceTo(p[1]);
          final a0 = math.atan2(p[1].y - p[0].y, p[1].x - p[0].x);
          final a1 = math.atan2(p[2].y - p[0].y, p[2].x - p[0].x);
          final w = (p[0].distanceTo(p[3]) - r).abs() * 2;
          final ids = arcCw
              ? s.addArcSlot(p[0], r, a1, a0, w)
              : s.addArcSlot(p[0], r, a0, a1, w);
          if (construction) s.setConstruction(ids.sublist(0, 4), true);
        default:
      }
      placed.clear();
      placedSnaps.clear();
    });
    if (message != null) {
      placed.clear();
      placedSnaps.clear();
    } else if (autoSelectAfterTool) {
      _toolUsed();
    }
  }

  /// Фигура построена: назад к выделению (пробел повторит инструмент).
  bool autoSelectAfterTool = true;

  void _toolUsed() {
    if (mode != EditorMode.sketch || tool == SketchTool.select) return;
    _resetDraw();
    tool = SketchTool.select;
  }

  void _afterRect(
    SketchSession s,
    List<int> ids,
    List<Snap> sn,
    double? w,
    double? h,
    List<Vec2> at,
  ) {
    if (construction) s.setConstruction(ids, true);
    final snap = s.snapshot;
    final bottom = snap.entity(ids[0])!;
    // ядро упорядочивает углы (низ — по меньшему y), поэтому привязку
    // касания отдаём ближайшему к нему углу, а не углу по номеру
    final corners = {for (final id in ids) ...snap.entity(id)!.pts};
    int nearest(Vec2 q) {
      var best = corners.first;
      var bd = double.infinity;
      for (final c in corners) {
        final e = snap.entity(c);
        if (e == null) continue;
        final d = Vec2(e.g[0], e.g[1]).distanceTo(q);
        if (d < bd) {
          bd = d;
          best = c;
        }
      }
      return best;
    }

    _applySnaps(s, [for (final q in at) nearest(q)], sn);
    if (w != null) {
      s.addDimension(
        SkConstraintType.distance,
        [ids[0]],
        expr: _num(w),
        label: _mid(bottom.p0, bottom.p1) + const Vec2(0, -6),
      );
    }
    if (h != null) {
      final r = s.snapshot.entity(ids[1])!;
      s.addDimension(
        SkConstraintType.distance,
        [ids[1]],
        expr: _num(h),
        label: _mid(r.p0, r.p1) + const Vec2(6, 0),
      );
    }
  }

  // --- фоновые линии модели (sketch_refs) как цели привязки ---

  /// Привязки к фоновым линиям модели: место → ребро. Ребро проецируется
  /// в чертёж только когда привязка становится ограничением.
  final List<(Vec2, String)> _refSnaps = [];

  /// Конец (приоритет) или точка фоновой линии модели рядом с [at].
  Snap? _refSnap(Vec2 at, double radius) {
    if (sketchRefs.edges.isEmpty) return null;
    String? endRef, curveRef;
    Vec2? end, onCurve;
    var ed = radius, cd = radius;
    for (final e in sketchRefs.edges) {
      if (e.pts.isEmpty) continue;
      for (final q in [e.pts.first, e.pts.last]) {
        final d = q.distanceTo(at);
        if (d <= ed) {
          ed = d;
          end = q;
          endRef = e.ref;
        }
      }
      for (var i = 0; i + 1 < e.pts.length; i++) {
        final a = e.pts[i], b = e.pts[i + 1];
        final ab = b - a;
        final l2 = ab.x * ab.x + ab.y * ab.y;
        final t = l2 == 0
            ? 0.0
            : (((at.x - a.x) * ab.x + (at.y - a.y) * ab.y) / l2).clamp(
                0.0,
                1.0,
              );
        final q = Vec2(a.x + ab.x * t, a.y + ab.y * t);
        final d = q.distanceTo(at);
        if (d <= cd) {
          cd = d;
          onCurve = q;
          curveRef = e.ref;
        }
      }
    }
    if (_refSnaps.length > 64) _refSnaps.removeRange(0, 32);
    if (end != null) {
      _refSnaps.add((end, endRef!));
      return Snap(SnapKind.point, 0, end);
    }
    if (onCurve != null) {
      _refSnaps.add((onCurve, curveRef!));
      return Snap(SnapKind.onCurve, 0, onCurve);
    }
    return null;
  }

  /// Спроецировать ребро модели без смены выделения; созданные сущности
  /// (или уже спроецированные по этому ребру, если ядро его пропустило).
  List<int> _projectQuiet(SketchSession s, String ref) {
    try {
      final r = s.projectEdges([ref], passive: true);
      if (r.created.isNotEmpty) return r.created;
    } on CoreException {
      // ниже — поиск уже существующей проекции
    }
    return const [];
  }

  /// Привязка к фоновой линии модели → привязка к её проекции (ребро
  /// проецируется сейчас). null — не из фоновых линий или не вышло.
  Snap? _resolveRefSnap(SketchSession s, Snap sn) {
    if (sn.target != 0 ||
        (sn.kind != SnapKind.point && sn.kind != SnapKind.onCurve))
      return null;
    final rec = _refSnaps.lastWhere(
      (x) => x.$1.distanceTo(sn.at) < 1e-9,
      orElse: () => (Vec2.zero, ''),
    );
    if (rec.$2.isEmpty) return null;
    final created = _projectQuiet(s, rec.$2);
    if (created.isEmpty) return null;
    final snap = s.snapshot;
    int? best;
    var bd = double.infinity;
    for (final id in created) {
      final e = snap.entity(id);
      if (e == null) continue;
      final cands = sn.kind == SnapKind.point
          ? [
              for (final p in e.type == SkEntityType.point ? [e.id] : e.pts)
                if (snap.entity(p) case final q?
                    when q.type == SkEntityType.point)
                  q,
            ]
          : [if (e.isCurve) e];
      for (final c in cands) {
        final d = c.type == SkEntityType.point
            ? c.p0.distanceTo(sn.at)
            : _entityDist(c, sn.at);
        if (d < bd) {
          bd = d;
          best = c.id;
        }
      }
    }
    if (best == null || bd > 1e-3) return null;
    return Snap(sn.kind, best, sn.at);
  }

  static double _entityDist(SkEntity e, Vec2 p) => switch (e.type) {
    SkEntityType.line => _segDist(p, e.p0, e.p1),
    SkEntityType.circle ||
    SkEntityType.arc => (e.p0.distanceTo(p) - e.radius).abs(),
    _ => double.infinity,
  };

  /// Касание по фоновой линии модели: проецирует её ребро и выбирает
  /// получившуюся сущность. null — линии нет.
  int? _tapRef(Vec2 at, double radius, {bool select = true}) {
    final s = session;
    if (s == null || sketchRefs.edges.isEmpty) return null;
    final ref = refEdgeAt(at, radius);
    if (ref == null) return null;
    final created = _guard(() => _projectQuiet(s, ref)) ?? const [];
    _refreshSketch();
    final curve = created
        .where((id) => sketch.entity(id)?.isCurve ?? false)
        .firstOrNull;
    if (curve != null && select) {
      selection
        ..clear()
        ..add(curve);
    }
    return curve;
  }

  void _applySnaps(SketchSession s, List<int> pointIds, List<Snap> snaps) {
    for (var i = 0; i < pointIds.length && i < snaps.length; i++) {
      var sn = snaps[i];
      // target 0 — привязка к фоновой линии модели: ребро проецируется
      // и привязка становится ограничением к проекции
      if (sn.target == 0) sn = _resolveRefSnap(s, sn) ?? sn;
      if (sn.kind == SnapKind.none ||
          sn.target == 0 ||
          sn.target == pointIds[i])
        continue;
      try {
        s.applySnap(pointIds[i], sn);
      } on CoreException {
        // привязка не обязательна: элемент уже создан
      }
    }
  }

  /// Многоугольник: число сторон и вписанный/описанный.
  int polygonSides = 6;
  bool polygonInscribed = true;

  void setPolygonSides(int n) {
    polygonSides = n.clamp(3, 64);
    notifyListeners();
  }

  void togglePolygonInscribed() {
    polygonInscribed = !polygonInscribed;
    notifyListeners();
  }

  /// Половина ширины паза: расстояние от точки до оси a–b.
  static double slotWidth(Vec2 a, Vec2 b, Vec2 c) {
    final d = b - a;
    final l = d.length;
    if (l < 1e-12) return c.distanceTo(a);
    return ((c.x - a.x) * d.y - (c.y - a.y) * d.x).abs() / l;
  }

  // --- копии выбранного (API 0.8) ---

  List<int> get _selectedCurves => [
    for (final id in selection)
      if (sketch.entity(id)?.isCurve ?? false) id,
  ];

  /// Отрезки в выборе — кандидаты в ось зеркала.
  List<int> get selectedLines => [
    for (final id in selection)
      if (sketch.entity(id)?.type == SkEntityType.line) id,
  ];

  /// Зеркало: [axis] — отрезок скетча или [SketchAxis].
  void mirrorSelection(int axis) {
    final ids = _selectedCurves.where((i) => i != axis).toList();
    if (ids.isEmpty || session == null) return;
    final created = _guard(() => session!.mirror(ids, axis));
    if (created != null) {
      selection
        ..clear()
        ..addAll(created);
      _refreshSketch();
      notifyListeners();
    }
  }

  void patternCircularSelection(Vec2 center, int count, double angle) {
    final ids = _selectedCurves;
    if (ids.isEmpty || session == null) return;
    _guard(() => session!.patternCircular(ids, center, count, angle));
  }

  // ---------------------------------------------------------------------
  // Экспорт STL (фоновая задача ядра)
  // ---------------------------------------------------------------------

  int? exportJob;
  double? exportProgress;
  String? exportStatus;
  String _exportPath = '';
  String _exportKind = 'STL';

  /// Тела выбранного в 3D (для экспорта только их); пусто — все видимые.
  List<int> get pickedBodyIds => {
    for (final p in modelPicks)
      if (p.bodyId != 0) p.bodyId,
  }.toList();

  bool exportStl(String path, StlOptions o, {bool selectedOnly = false}) {
    final ids = selectedOnly ? pickedBodyIds : const <int>[];
    return _startExport('STL', path, () => doc.exportStl(path, o, bodyIds: ids));
  }

  /// Цветной 3MF для многоцветной печати (0.30).
  bool export3mf(
    String path, {
    StlQuality quality = StlQuality.normal,
    bool selectedOnly = false,
  }) {
    final ids = selectedOnly ? pickedBodyIds : const <int>[];
    return _startExport(
      '3MF',
      path,
      () => doc.export3mf(path, quality: quality, bodyIds: ids),
    );
  }

  bool _startExport(String kind, String path, int Function() start) {
    final job = _guard(start);
    if (job == null) return false;
    exportJob = job;
    _exportPath = path;
    _exportKind = kind;
    exportProgress = 0;
    exportStatus = 'Экспорт $kind…';
    notifyListeners();
    return true;
  }

  // ---------------------------------------------------------------------
  // Покраска (0.30)
  // ---------------------------------------------------------------------

  /// Открыта панель покраски.
  bool painting = false;
  PaintKind paintKind = PaintKind.body;

  /// Операция, выбранная не на модели, а в таймлайне или браузере.
  int? paintFeature;
  int _filterBeforePaint = 0;

  /// [body] — ссылка тела: сразу выбрать его.
  void startPainting({PaintKind? kind, int? feature, String? body}) {
    if (!painting) _filterBeforePaint = modelFilter;
    painting = true;
    final i = scene?.bodies.indexWhere((b) => 'body:${b.bodyId}' == body) ?? -1;
    if (i >= 0) {
      modelPicks = [
        ModelPick(PickKind.body, scene!.bodies[i].bodyId, i, -1, body!),
      ];
    }
    setPaintKind(kind ?? paintKind);
    paintFeature = feature;
    notifyListeners();
  }

  /// Операция, у которой есть свои грани (не чертёж и не плоскость).
  bool canPaintFeature(FeatureInfo f) => !const {
    FeatureType.sketch,
    FeatureType.plane,
    FeatureType.axis,
    FeatureType.point,
    FeatureType.ucs,
    FeatureType.light,
  }.contains(f.type);

  void stopPainting() {
    if (!painting) return;
    painting = false;
    geoPick = null;
    paintEnds = const [];
    paintFeature = null;
    modelFilter = _filterBeforePaint;
    notifyListeners();
  }

  void setPaintKind(PaintKind k) {
    paintKind = k;
    if (k != PaintKind.feature) paintFeature = null;
    // операции и грани выбирают касанием грани, а не тела целиком
    if (k != PaintKind.body) {
      modelFilter = modelFilter & ~ModelFilter.bodies | ModelFilter.faces;
    }
    notifyListeners();
  }

  (int, int, List<PaintRule>)? _paintCache;

  /// Правила покраски, снизу вверх: последнее главнее.
  List<PaintRule> get paintRules {
    final rev = doc.revision, ver = scene?.version ?? -1;
    final c = _paintCache;
    if (c != null && c.$1 == rev && c.$2 == ver) return c.$3;
    final r = doc.paint();
    _paintCache = (rev, ver, r);
    return r;
  }

  bool setPaint(List<PaintRule> rules) {
    final ok = _guard(() {
      doc.setPaint(rules);
      return true;
    });
    return ok ?? false;
  }

  /// Операция, создавшая грань: "face:133/f302.end" → 302.
  static int? faceFeature(String ref) =>
      int.tryParse(RegExp(r'^face:\d+/f(\d+)\.').firstMatch(ref)?.group(1) ?? '');

  /// Что покрасит кнопка при текущем выборе (кроме высоты).
  List<PaintRule> paintTargets(int? rgb) => switch (paintKind) {
    PaintKind.all => [PaintRule.all(rgb)],
    PaintKind.body => [
      for (final id in pickedBodyIds) PaintRule.body('body:$id', rgb),
    ],
    PaintKind.feature => [
      for (final id in {
        ?paintFeature,
        for (final p in modelPicks)
          if (p.kind == PickKind.face) ?faceFeature(p.ref),
      })
        PaintRule.feature(id, rgb),
    ],
    PaintKind.face => [
      for (final p in modelPicks)
        if (p.kind == PickKind.face) PaintRule.face(p.ref, rgb),
    ],
    PaintKind.height => const [],
  };

  /// Покрасить выбранное; выбор снимается, чтобы был виден цвет.
  bool paintPicked(int? rgb) {
    final t = paintTargets(rgb);
    if (t.isEmpty || !setPaint(paintOver(paintRules, t))) return false;
    paintFeature = null;
    clearSelection();
    return true;
  }

  /// Покрасить по высоте; [instead] — правило, которое меняют на месте.
  bool paintHeight(PaintRule r, {PaintRule? instead}) {
    final i = instead == null ? -1 : paintRules.indexWhere(instead.sameTarget);
    return setPaint(
      i < 0 ? paintOver(paintRules, [r]) : ([...paintRules]..[i] = r),
    );
  }

  (Object?, double, PrintPlan)? _planCache;

  /// Смены материала при печати слоями высотой [layer].
  PrintPlan printPlan(double layer) {
    final c = _planCache;
    if (c != null && identical(c.$1, scene) && c.$2 == layer) return c.$3;
    final p = PrintPlan.of(scene?.bodies ?? const [], layer: layer);
    _planCache = (scene, layer, p);
    return p;
  }

  void cancelExport() {
    final j = exportJob;
    if (j != null) doc.cancelJob(j);
  }

  void dismissExport() {
    if (exportJob != null) return;
    exportStatus = null;
    exportProgress = null;
    notifyListeners();
  }

  /// Связанные массивы открытого чертежа (0.13).
  List<SkPattern> patterns = const [];

  /// Массив, в который входит выбранное (для «Разорвать связь»).
  SkPattern? get selectedPattern {
    for (final p in patterns) {
      if (p.all.any(selection.contains)) return p;
    }
    return null;
  }

  /// Все экземпляры массивов, связанные с выбранным, — для подсветки.
  Set<int> get linkedToSelection {
    final out = <int>{...?selectedPicture?.ids};
    for (final p in patterns) {
      if (p.all.any(selection.contains)) out.addAll(p.all);
    }
    out.removeAll(selection);
    return out;
  }

  void unlinkSelectedPattern() {
    final p = selectedPattern;
    final s = session;
    if (p == null || s == null) return;
    _guard(() => s.unlinkPattern(p.id));
    _refreshSketch();
    notifyListeners();
  }

  /// Массив по пути (0.13): путь — весь путь через последний выбранный
  /// элемент, копируется остальное выбранное.
  void patternPathSelection(int count, double spacing, {bool align = false}) {
    final s = session;
    if (s == null) return;
    final curves = _selectedCurves;
    if (curves.length < 2) {
      message =
          'Выберите фигуру и последним — путь (отрезки, дуги или окружность)';
      notifyListeners();
      return;
    }
    final path = _guard(() => s.chain(curves.last)) ?? [curves.last];
    final ids = curves.where((i) => !path.contains(i)).toList();
    if (ids.isEmpty) {
      message = 'Копировать нечего: всё выбранное входит в путь';
      notifyListeners();
      return;
    }
    final created = _guard(
      () => s.patternPath(ids, path, count, spacing, align: align),
    );
    _refreshSketch();
    if (created != null) {
      selection
        ..clear()
        ..addAll(ids);
    }
    notifyListeners();
  }

  void patternGridSelection(int n1, double step1, int n2, double step2) {
    final ids = _selectedCurves;
    if (ids.isEmpty || session == null) return;
    _guard(
      () => session!.patternGrid(
        ids,
        const Vec2(1, 0),
        n1,
        step1,
        const Vec2(0, 1),
        n2,
        step2,
      ),
    );
  }

  // ---------------------------------------------------------------------
  // Массивы с определением (ядро 0.28): окно параметров, центр касанием,
  // стрелки на чертеже, функции на копию. Пока окно открыто, массив
  // пересобирается сразу (одна отмена на всё окно).
  // ---------------------------------------------------------------------

  ArrayEdit? arrayEdit;

  /// Открыть окно массива для выбранного ([kind]: grid | circular | path).
  void startArray(String kind) {
    final s = session;
    if (s == null) return;
    var ids = _selectedCurves;
    var path = <int>[];
    if (kind == 'path') {
      if (ids.length < 2) {
        message =
            'Выберите фигуру и последним — путь (отрезки, дуги или окружность)';
        notifyListeners();
        return;
      }
      path = _guard(() => s.chain(ids.last)) ?? [ids.last];
      ids = ids.where((i) => !path.contains(i)).toList();
    }
    if (ids.isEmpty) {
      message = kind == 'path'
          ? 'Копировать нечего: всё выбранное входит в путь'
          : 'Выберите, что копировать';
      notifyListeners();
      return;
    }
    final a = ArrayEdit(kind: kind, ids: ids, path: path);
    final ctr = selectedCenter;
    if (ctr != null) a.center = ctr;
    arrayEdit = a;
    _applyArray();
  }

  /// Править существующий массив (с определением 0.28).
  void editArray(SkPattern p) {
    final d = p.def;
    if (!p.editable || d == null) return;
    arrayEdit = ArrayEdit.fromDef(p.kind, p.source, p.id, d);
    notifyListeners();
  }

  /// Массив выбранного, который можно править.
  SkPattern? get editablePattern {
    final p = selectedPattern;
    return p != null && p.editable && p.def != null ? p : null;
  }

  void updateArray(void Function(ArrayEdit a) f) {
    final a = arrayEdit;
    if (a == null) return;
    f(a);
    _applyArray();
  }

  void _applyArray() {
    final a = arrayEdit;
    final s = session;
    if (a == null || s == null) return;
    final def = a.toDef();
    if (def == null) {
      a.error = a.invalid;
      notifyListeners();
      return;
    }
    if (a.applied) {
      _guard(s.undo);
      a.applied = false;
    }
    try {
      final r = a.patternId != null && a.existing
          ? s.patternUpdate(a.patternId!, def)
          : s.pattern(a.ids, a.kindCode, def);
      a.applied = true;
      a.error = null;
      final id = r['pattern'];
      if (id is num) a.patternId = id.toInt();
    } on CoreException catch (e) {
      a.error = e.message;
    }
    _refreshSketch();
    selection
      ..clear()
      ..addAll(a.ids);
    notifyListeners();
  }

  /// Закрыть окно: оставить массив.
  void finishArray() {
    arrayEdit = null;
    notifyListeners();
  }

  /// Закрыть окно: убрать то, что оно сделало.
  void cancelArray() {
    final a = arrayEdit;
    final s = session;
    if (a != null && a.applied && s != null) _guard(s.undo);
    arrayEdit = null;
    _refreshSketch();
    notifyListeners();
  }

  /// Ждать касания центра на чертеже.
  void pickArrayCenter() {
    final a = arrayEdit;
    if (a == null) return;
    a.pickingCenter = !a.pickingCenter;
    notifyListeners();
  }

  /// Касание при выборе центра: точка, центр окружности/дуги — с привязкой
  /// к ней (центр следует за точкой), иначе — координаты.
  void arrayCenterAt(Vec2 at, double r) {
    final a = arrayEdit;
    if (a == null) return;
    final hits = session?.pick(at, r) ?? const <int>[];
    int? point;
    Vec2? pos;
    for (final id in hits) {
      final e = sketch.entity(id);
      if (e == null || a.ids.contains(id)) continue;
      if (e.type == SkEntityType.point ||
          e.type == SkEntityType.circle ||
          e.type == SkEntityType.arc) {
        point = id;
        pos = e.p0;
        break;
      }
    }
    a.pickingCenter = false;
    a.centerPoint = point;
    a.center = pos ?? at;
    _applyArray();
  }

  /// Стрелки массива на чертеже (сетка: шаги или длины по двум
  /// направлениям; путь — шаг вдоль пути).
  List<ArrayHandle> get arrayHandles {
    final a = arrayEdit;
    if (a == null || a.kind == 'circular') return const [];
    final src = _bboxCenter(a.ids);
    if (src == null) return const [];
    if (a.kind == 'grid') {
      return [
        if (a.n1 > 1)
          ArrayHandle(
            'd1',
            src,
            const Vec2(1, 0),
            a.total1 ? a.len1 : a.len1 / (a.n1 - 1),
          ),
        if (a.n2 > 1)
          ArrayHandle(
            'd2',
            src,
            const Vec2(0, 1),
            a.total2 ? a.len2 : a.len2 / (a.n2 - 1),
          ),
      ];
    }
    // путь: к первой копии
    final p = patterns.where((x) => x.id == a.patternId).firstOrNull;
    final first = p == null || p.copies.isEmpty
        ? null
        : _bboxCenter(p.copies.first);
    if (first == null) return const [];
    final d = Vec2(first.x - src.x, first.y - src.y);
    final l = d.length;
    if (l < 1e-6) return const [];
    return [
      ArrayHandle(
        'path',
        src,
        Vec2(d.x / l, d.y / l),
        a.spacing > 0
            ? (a.totalPath ? a.spacing * (a.count - 1) : a.spacing)
            : l,
      ),
    ];
  }

  /// Стрелку потянули: значение — длина вдоль стрелки (мм).
  void dragArrayHandle(String id, double v, bool done) {
    final a = arrayEdit;
    if (a == null) return;
    final x = v.clamp(0.1, 1e6).toDouble();
    updateArray((a) {
      switch (id) {
        case 'd1':
          a.len1 = a.total1 ? x : x * (a.n1 - 1);
        case 'd2':
          a.len2 = a.total2 ? x : x * (a.n2 - 1);
        case 'path':
          a.spacing = a.totalPath ? x / math.max(1, a.count - 1) : x;
      }
    });
  }

  Vec2? _bboxCenter(List<int> ids) {
    var x0 = double.infinity,
        y0 = double.infinity,
        x1 = -double.infinity,
        y1 = -double.infinity;
    void add(Vec2 p) {
      x0 = math.min(x0, p.x);
      y0 = math.min(y0, p.y);
      x1 = math.max(x1, p.x);
      y1 = math.max(y1, p.y);
    }

    for (final id in ids) {
      final e = sketch.entity(id);
      if (e == null) continue;
      switch (e.type) {
        case SkEntityType.line:
          add(e.p0);
          add(e.p1);
        case SkEntityType.circle || SkEntityType.arc:
          add(Vec2(e.g[0] - e.g[2], e.g[1] - e.g[2]));
          add(Vec2(e.g[0] + e.g[2], e.g[1] + e.g[2]));
        default:
          add(e.p0);
      }
    }
    if (!x0.isFinite) return null;
    return Vec2((x0 + x1) / 2, (y0 + y1) / 2);
  }

  /// Центр выбранной окружности/дуги или точки — для кругового массива.
  Vec2? get selectedCenter {
    for (final id in selection) {
      final e = sketch.entity(id);
      if (e == null) continue;
      if (e.type == SkEntityType.circle ||
          e.type == SkEntityType.arc ||
          e.type == SkEntityType.point)
        return e.p0;
    }
    return null;
  }

  static Vec2 _mid(Vec2 a, Vec2 b) => Vec2((a.x + b.x) / 2, (a.y + b.y) / 2);

  static Vec2? _circumcenter(Vec2 a, Vec2 b, Vec2 c) {
    final d = 2 * (a.x * (b.y - c.y) + b.x * (c.y - a.y) + c.x * (a.y - b.y));
    if (d.abs() < 1e-9) return null;
    double sq(Vec2 p) => p.x * p.x + p.y * p.y;
    return Vec2(
      (sq(a) * (b.y - c.y) + sq(b) * (c.y - a.y) + sq(c) * (a.y - b.y)) / d,
      (sq(a) * (c.x - b.x) + sq(b) * (a.x - c.x) + sq(c) * (b.x - a.x)) / d,
    );
  }

  // ---------------------------------------------------------------------
  // Выбор и правка
  // ---------------------------------------------------------------------

  /// Касание в режиме выбора или размера. Возвращает id под пальцем.
  /// Открыть ввод значения размера (двойное касание по подписи).
  void editDimension(int id) {
    if (!(sketch.constraint(id)?.type.isDimension ?? false)) return;
    selection
      ..clear()
      ..add(id);
    editingDimension = id;
    notifyListeners();
  }

  /// Выбрать ограничение (касание его значка): дальше Delete, кнопка
  /// «Удалить» или меню.
  void selectConstraint(int id, {bool additive = false}) {
    if (additive) {
      selection.contains(id) ? selection.remove(id) : selection.add(id);
    } else {
      selection
        ..clear()
        ..add(id);
    }
    _refreshSketch();
    notifyListeners();
  }

  /// [prefer] — размер, попавший под касание по своей нарисованной
  /// геометрии (подпись, линии, стрелки): он важнее кривых под ним.
  int? tapSelect(Vec2 at, double radius, {bool additive = false, int? prefer}) {
    final s = session;
    if (s == null) return null;
    // фильтр выделения: только линии / только точки (подписи — всегда)
    final dimTool = tool == SketchTool.dimension;
    var pf = 0;
    if (dimTool ||
        selectFilter & (SelectFilter.dimensions | SelectFilter.constraints) !=
            0)
      pf |= PickFilter.constraints;
    if (dimTool ||
        selectFilter & (SelectFilter.edges | SelectFilter.contours) != 0)
      pf |= PickFilter.curves;
    if (dimTool || selectFilter & SelectFilter.vertices != 0)
      pf |= PickFilter.points;
    final hits = pf == 0
        ? const <int>[]
        : [
            for (final id in s.pick(at, radius, filter: pf))
              if (dimTool || _constraintAllowed(id, s.snapshot)) id,
          ];
    var hit = prefer != null && pf & PickFilter.constraints != 0 &&
            (dimTool || _constraintAllowed(prefer, s.snapshot))
        ? prefer
        : (hits.isEmpty ? null : hits.first);
    if (replacingFrom != null) {
      if (hit == null && !projecting) hit = _tapRef(at, radius, select: false);
      _replaceTap(
        hit ??
            (s
                .pick(at, radius, filter: PickFilter.curves | PickFilter.points)
                .firstOrNull),
      );
      return hit;
    }
    // мимо геометрии, но по фоновой линии модели — она становится проекцией
    if (hit == null &&
        (dimTool || (tool == SketchTool.select && sketchLinesOn)) &&
        !projecting) {
      final r = _tapRef(at, radius, select: !dimTool);
      if (r != null && !dimTool) {
        notifyListeners();
        return r;
      }
      hit = r;
    }
    if (tool == SketchTool.dimension) {
      _dimensionTap(hit, at);
      return hit;
    }
    if (hit != null && !additive && selectMode != SelectMode.replace) {
      _combine({hit}, selectMode);
    } else if (hit == null) {
      if (!additive && selectMode == SelectMode.replace) selection.clear();
    } else if (additive || selection.contains(hit)) {
      selection.contains(hit) ? selection.remove(hit) : selection.add(hit);
    } else {
      selection
        ..clear()
        ..add(hit);
    }
    _refreshSketch();
    notifyListeners();
    return hit;
  }

  /// Инструмент «Размер»: первое касание выбирает отрезок, окружность,
  /// дугу или точку; второе по другой сущности — размер между ними
  /// (два отрезка — угол, параллельные — расстояние; две окружности —
  /// расстояние, 0.25); касание пустого места — размер выбранной
  /// (длина отрезка, диаметр окружности, радиус дуги).
  /// Сущности выделения без ограничений и размеров (значки тоже выделяются).
  List<int> get selectedEntities => [
    for (final id in selection)
      if (sketch.constraint(id) == null && sketch.entity(id) != null) id,
  ];

  bool _measurable(SkEntity x) =>
      !x.merged &&
      (x.type == SkEntityType.point ||
          x.type == SkEntityType.line ||
          x.type == SkEntityType.circle ||
          x.type == SkEntityType.arc);

  bool _parallel(SkEntity a, SkEntity b) {
    final d1 = a.p1 - a.p0, d2 = b.p1 - b.p0;
    final cross = (d1.x * d2.y - d1.y * d2.x).abs();
    return cross <= 1e-6 * d1.length * d2.length;
  }

  Vec2 _anchorOf(SkEntity e) => e.type == SkEntityType.line
      ? Vec2((e.g[0] + e.g[2]) / 2, (e.g[1] + e.g[3]) / 2)
      : Vec2(e.g[0], e.g[1]);

  /// «Размер» при выбранных сущностях: две — размер между ними (два
  /// непараллельных отрезка — угол, иначе расстояние), одна линия,
  /// окружность или дуга — длина, диаметр или радиус; сразу открывается
  /// ввод значения. false — выделение не подошло.
  bool _dimensionFromSelection() {
    final s = session;
    if (s == null) return false;
    final ents = [
      for (final id in selectedEntities)
        if (sketch.entity(id) case final e? when _measurable(e)) e,
    ];
    int? id;
    if (ents.length == 2) {
      final a = ents[0], b = ents[1];
      var type = SkConstraintType.distance;
      if (a.type == SkEntityType.line &&
          b.type == SkEntityType.line &&
          !_parallel(a, b)) {
        type = SkConstraintType.angle;
      }
      final label = (_anchorOf(a) + _anchorOf(b)) * 0.5;
      id = _guard(() => s.addDimension(type, [a.id, b.id], label: label));
    } else if (ents.length == 1 && ents.first.type != SkEntityType.point) {
      final e = ents.first;
      final type = switch (e.type) {
        SkEntityType.line => SkConstraintType.distance,
        SkEntityType.circle => SkConstraintType.diameter,
        _ => SkConstraintType.radius,
      };
      final Vec2 label;
      if (e.type == SkEntityType.line) {
        final d = e.p1 - e.p0;
        final len = d.length;
        final off = math.max(3.0, len * 0.15);
        final n = len < 1e-9 ? const Vec2(0, 1) : Vec2(-d.y / len, d.x / len);
        label = _anchorOf(e) + n * off;
      } else {
        final r = e.g[2];
        label = Vec2(e.g[0] + r * 0.75, e.g[1] + r * 0.75);
      }
      id = _guard(() => s.addDimension(type, [e.id], label: label));
    } else {
      return false;
    }
    if (id == null) return false;
    selection.clear();
    editingDimension = id;
    lastTool = SketchTool.dimension;
    tool = autoSelectAfterTool ? SketchTool.select : SketchTool.dimension;
    _refreshSketch();
    notifyListeners();
    return true;
  }

  void _dimensionTap(int? hit, Vec2 at) {
    final s = session!;
    final e = hit == null ? null : sketch.entity(hit);
    if (e != null && _measurable(e)) {
      final first = selection.length == 1
          ? sketch.entity(selection.first)
          : null;
      if (first == null || first.id == e.id) {
        selection
          ..clear()
          ..add(e.id); // ждём вторую сущность или место подписи
      } else {
        selection.clear();
        var type = SkConstraintType.distance;
        if (first.type == SkEntityType.line &&
            e.type == SkEntityType.line &&
            !_parallel(first, e)) {
          type = SkConstraintType.angle;
        }
        editingDimension = _guard(
          () => s.addDimension(type, [first.id, e.id], label: at),
        );
        if (editingDimension != null && autoSelectAfterTool) _toolUsed();
      }
    } else if (hit != null &&
        (sketch.constraint(hit)?.type.isDimension ?? false)) {
      editingDimension = hit;
    } else if (selection.length == 1) {
      // пустое место — размер выбранной сущности
      final first = sketch.entity(selection.first);
      selection.clear();
      final type = switch (first?.type) {
        SkEntityType.line => SkConstraintType.distance,
        SkEntityType.circle => SkConstraintType.diameter,
        SkEntityType.arc => SkConstraintType.radius,
        _ => null,
      };
      if (first != null && type != null) {
        editingDimension = _guard(
          () => s.addDimension(type, [first.id], label: at),
        );
        if (editingDimension != null && autoSelectAfterTool) _toolUsed();
      }
    }
    _refreshSketch();
    notifyListeners();
  }

  /// Выделение рамкой: что выбирать и как объединять с текущим выбором
  /// (как режимы выделения в графических редакторах).
  SelectMode selectMode = SelectMode.replace;

  /// Фильтр выделения в модели (кнопки слева сверху): рёбра, грани, тела.
  int modelFilter =
      ModelFilter.edges | ModelFilter.faces | ModelFilter.sketches;

  /// Выбранные в 3D области и линии чертежей.
  List<SketchPick> sketchPicks = [];

  Scene? _s3dScene;
  final _s3dById = <int, Sketch3d?>{};
  List<int> _s3dIds = const [];
  List<Sketch3d> _s3d = const [];

  /// Видимые чертежи в 3D для выбора касанием (кэш по сцене) и чертежи,
  /// чьи области выбраны в текущей операции, даже скрытые.
  List<Sketch3d> get sketches3d {
    final sc = scene;
    if (sc == null) return const [];
    final fresh = !identical(sc, _s3dScene);
    if (fresh) {
      _s3dScene = sc;
      _s3dById.clear();
    }
    final ids = [for (final w in sc.sketches) w.featureId];
    for (final id in operation?.areaSketches ?? const <int>{}) {
      if (!ids.contains(id)) ids.add(id);
    }
    if (!fresh && listEquals(ids, _s3dIds)) return _s3d;
    _s3dIds = ids;
    return _s3d = [
      for (final id in ids) ?_s3dById.putIfAbsent(id, () => _sketch3d(id)),
    ];
  }

  Sketch3d? _sketch3d(int id) {
      try {
        final pl = doc.sketchPlane(id);
        List<double> wp(double x, double y) => [
          for (var i = 0; i < 3; i++)
            pl.origin[i] + pl.xDir[i] * x + pl.yDir[i] * y,
        ];
        List<List<double>> poly(List<Vec2> ps) => [
          for (final p in ps) wp(p.x, p.y),
        ];
        final curves =
            <({int id, bool construction, List<List<double>> pts})>[];
        final points = <({int id, List<double> p, bool own})>[];
        final snap = doc.sketchSnapshot(id);
        // точки, принадлежащие кривым (концы, центры)
        final owned = {
          for (final e in snap.entities)
            if (e.isCurve) ...e.pts,
        };
        for (final e in snap.entities) {
          if (e.external) continue;
          if (!e.isCurve) {
            if (e.g.length >= 2)
              points.add((
                id: e.id,
                p: wp(e.g[0], e.g[1]),
                own: !owned.contains(e.id),
              ));
            continue;
          }
          final pts = <List<double>>[];
          switch (e.type) {
            case SkEntityType.line:
              pts
                ..add(wp(e.g[0], e.g[1]))
                ..add(wp(e.g[2], e.g[3]));
            case SkEntityType.circle || SkEntityType.arc:
              final a0 = e.type == SkEntityType.arc ? e.g[3] : 0.0;
              var a1 = e.type == SkEntityType.arc ? e.g[4] : 2 * math.pi;
              while (a1 <= a0) {
                a1 += 2 * math.pi;
              }
              // мелкие дуги картинок — тысячами: точек по углу
              final n = (48 * (a1 - a0) / (2 * math.pi)).ceil().clamp(4, 48);
              for (var k = 0; k <= n; k++) {
                final a = a0 + (a1 - a0) * k / n;
                pts.add(
                  wp(
                    e.g[0] + e.g[2] * math.cos(a),
                    e.g[1] + e.g[2] * math.sin(a),
                  ),
                );
              }
            default:
              // эллипс и дуга эллипса — по g, сплайн — по полилинии, если есть
              final pl = e.polyline;
              if (pl == null || pl.length < 2) continue;
              for (final q in pl) {
                pts.add(wp(q.x, q.y));
              }
          }
          curves.add((id: e.id, construction: e.construction, pts: pts));
        }
        return Sketch3d(id, curves, [
          for (final pr in doc.sketchProfiles(id))
            (
              id: pr.id,
              outer: poly(pr.outer),
              holes: [for (final h in pr.holes) poly(h)],
            ),
        ], points);
      } on CoreException {
        return null;
      }
  }

  /// Чертежи, доступные для выбора касанием в 3D сейчас: без операции —
  /// при фильтре «Чертежи»; в выдавливании, вращении, протягивании —
  /// всегда. Использованные (скрытые) чертежи не выбираются.
  List<Sketch3d> get pickableSketches {
    final op = operation;
    if (mode != EditorMode.model || measuring || geoPick != null) {
      return const [];
    }
    if (sectionPick != null && !inOperation) {
      if (sectionPick != SectionKind.path) return const [];
      return [
        for (final s in sketches3d) Sketch3d(s.sketchId, s.curves, const []),
      ];
    }
    // пока поле операции ждёт оси, области или точки, из чертежей берётся
    // только то же самое (остальное временно не выбирается)
    bool regions, curves, points;
    if (op == null) {
      regions = curves = points = modelFilter & ModelFilter.sketches != 0;
    } else if (op.spec != null) {
      final k = op.activePick?.kind;
      regions = k == FieldKind.profiles;
      curves = k == FieldKind.path || k == FieldKind.axis;
      points = k == FieldKind.point;
    } else if (op.datum != null) {
      final a = op.datum!.slots[op.datumSlot].$1;
      regions = false;
      // точка: точка чертежа или отрезок (середина)
      curves = a == DatumSlot.axis || a == DatumSlot.point;
      points = a == DatumSlot.point;
    } else if (op.usesProfiles) {
      regions = op.pickTarget == 'profiles';
      curves =
          op.pickTarget == 'direction' ||
          op.pickTarget == 'axis' ||
          op.pickTarget == 'path';
      points = op.pickTarget == 'to';
    } else {
      regions = false;
      curves = op.usesAxisPick || op.type == FeatureType.patternPath;
      points = false;
    }
    if (replacingRef != null) {
      regions = curves = points = true;
    } else if (op != null && modelFilter & ModelFilter.sketches == 0) {
      regions = curves = points =
          false; // фильтр «Чертежи» выключен и в операции
    }
    if (!regions && !curves && !points) return const [];
    return [
      // использованные чертежи тоже: их области нужны следующим операциям
      for (final s in sketches3d)
        Sketch3d(
          s.sketchId,
          curves ? s.curves : const [],
          regions ? s.profiles : const [],
          [
            // без операции — только отдельные точки: концы и центры кривых
            // не мешают выбирать области и линии
            if (points)
              for (final pt in s.points)
                if (op != null || pt.own) pt,
          ],
        ),
    ];
  }

  /// Подсветка чертежей в 3D: выделенное или области текущей операции.
  List<SketchPick> get highlightedSketchPicks {
    final op = operation;
    if (op == null) return sketchPicks;
    if (op.spec != null) {
      final out = <SketchPick>[];
      for (final f in op.spec!.fields) {
        if (!f.isList || !f.active(op.values)) continue;
        final refs = (op.values[f.key] as List? ?? const []).cast<String>();
        for (final r
            in f.kind == FieldKind.profiles ? regionIds(0, {...refs}) : refs) {
          final sp = _sketchPickOfRef(r);
          if (sp != null) out.add(sp);
        }
      }
      return out;
    }
    if (!op.usesProfiles || op.sketchId == 0) return const [];
    return [
      for (final id in regionIds(op.sketchId, op.profiles))
        SketchPick.profile(op.sketchId, id),
    ];
  }

  /// Касание по чертежу в 3D. В выдавливании и вращении по этому чертежу —
  /// включить или выключить область; без операции — выделить.
  void pickSketch(SketchPick p) {
    if (geoPick != null) return;
    if (sectionPick == SectionKind.path && !inOperation) {
      if (p.entity != null) {
        _sectionByCurve(p);
        notifyListeners();
      }
      return;
    }
    if (_tryReplaceRef(p.profile ?? p.ref)) return;
    final op = operation;
    if (op?.spec != null) {
      final f = op!.activePick;
      if (f == null) return;
      final r = p.profile != null ? p.profile! : p.ref;
      if ((f.kind == FieldKind.profiles && p.profile != null) ||
          (f.kind == FieldKind.path && p.entity != null)) {
        setSpecRef(f, r);
      }
      return;
    }
    if (op != null) {
      if (p.profile != null && op.usesProfiles) {
        pickOperationRegion(p.sketchId, p.profile!);
      } else if (p.entity != null) {
        pickAxis(
          PickLine(p.ref, 'Кривая чертежа', const [0, 0, 0], const [0, 0, 0]),
        );
      }
      return;
    }
    final has = sketchPicks.contains(p);
    sketchPicks = has
        ? ([...sketchPicks]..remove(p))
        : [
            // области — только из одного чертежа
            ...sketchPicks.where(
              (x) =>
                  p.profile == null ||
                  x.profile == null ||
                  x.sketchId == p.sketchId,
            ),
            p,
          ];
    notifyListeners();
  }

  /// Выбранные в 3D области одного чертежа (для выдавливания, вращения).
  (int, Set<String>)? get pickedSketchProfiles {
    final ps = sketchPicks.where((x) => x.profile != null).toList();
    if (ps.isEmpty) return null;
    return (ps.first.sketchId, {for (final x in ps) x.profile!});
  }

  List<String> get pickedSketchCurves => [
    for (final x in sketchPicks)
      if (x.entity != null) x.ref,
  ];

  void toggleModelFilter(int bit) {
    final f = modelFilter ^ bit;
    modelFilter = f == 0 ? bit : f;
    if (modelFilter & ModelFilter.sketches == 0) sketchPicks = [];
    // тела и грани — касание по поверхности; тело важнее
    modelPicks = [
      for (final p in modelPicks)
        if ((p.kind == PickKind.edge && modelFilter & ModelFilter.edges != 0) ||
            (p.kind == PickKind.face && modelFilter & ModelFilter.faces != 0) ||
            (p.kind == PickKind.body && modelFilter & ModelFilter.bodies != 0))
          p,
    ];
    notifyListeners();
  }

  /// Фильтр чертежа: линии (кривые и контуры) или точки.
  bool get sketchLinesOn =>
      selectFilter & (SelectFilter.edges | SelectFilter.contours) != 0;
  bool get sketchPointsOn => selectFilter & SelectFilter.vertices != 0;

  bool get sketchDimsOn => selectFilter & SelectFilter.dimensions != 0;
  bool get sketchConstraintsOn => selectFilter & SelectFilter.constraints != 0;

  /// Переключить фильтр чертежа; хотя бы один остаётся включённым.
  void _toggleSketchFilter(int mask) {
    final f = selectFilter & mask != 0
        ? selectFilter & ~mask
        : selectFilter | mask;
    if (f == 0) return;
    selectFilter = f;
    _trimSelectionToFilter();
  }

  void toggleSketchLines() =>
      _toggleSketchFilter(SelectFilter.edges | SelectFilter.contours);
  void toggleSketchPoints() => _toggleSketchFilter(SelectFilter.vertices);
  void toggleSketchDims() => _toggleSketchFilter(SelectFilter.dimensions);
  void toggleSketchConstraints() =>
      _toggleSketchFilter(SelectFilter.constraints);

  /// Можно ли выбрать ограничение [id] при текущем фильтре.
  /// Не ограничение (кривая, точка) — true.
  bool _constraintAllowed(int id, [SkSnapshot? snap]) {
    final con = (snap ?? sketch).constraint(id);
    if (con == null) return true;
    return con.type.isDimension ? sketchDimsOn : sketchConstraintsOn;
  }

  void _trimSelectionToFilter() {
    selection.removeWhere((id) {
      final e = sketch.entity(id);
      if (e == null) return !_constraintAllowed(id);
      return e.type == SkEntityType.point ? !sketchPointsOn : !sketchLinesOn;
    });
    _refreshSketch();
    notifyListeners();
  }

  /// Выбор рёбер во время операции. По умолчанию касание включает и
  /// выключает ребро (XOR) — привычное поведение скругления и фаски.
  SelectMode opSelectMode = SelectMode.xor;

  void setOpSelectMode(SelectMode m) {
    opSelectMode = m;
    notifyListeners();
  }

  /// Что выбирает касание во время скругления/фаски: рёбра и/или грани
  /// (грань — все её рёбра).
  int opSelectFilter = SelectFilter.edges | SelectFilter.contours;

  void toggleOpSelectFilter(int bit) {
    final f = opSelectFilter ^ bit;
    opSelectFilter = f == 0 ? bit : f;
    notifyListeners();
  }

  /// Набор рёбер по режиму выделения (грань, путь).
  void _applyEdgeSet(List<ModelPick> set) {
    if (set.isEmpty) return;
    updateOperation((o) {
      switch (opSelectMode) {
        case SelectMode.replace:
          o.edges
            ..clear()
            ..addAll(set);
        case SelectMode.subtract:
          o.edges.removeWhere(set.contains);
        case SelectMode.intersect:
          o.edges.retainWhere(set.contains);
        case SelectMode.xor:
          // всё уже выбрано — снять, иначе добавить недостающее
          if (set.every(o.edges.contains)) {
            o.edges.removeWhere(set.contains);
          } else {
            o.edges.addAll(set.where((e) => !o.edges.contains(e)));
          }
        case SelectMode.add:
          o.edges.addAll(set.where((e) => !o.edges.contains(e)));
      }
      o.featureProblem = null;
    });
  }

  static String _key(double x, double y, double z) =>
      '${(x * 1000).round()},${(y * 1000).round()},${(z * 1000).round()}';

  /// Рёбра грани: те, у которых все точки — вершины треугольников грани.
  List<ModelPick> faceEdges(ModelPick f) {
    final s = editScene ?? scene;
    if (s == null || f.bodyIndex < 0 || f.bodyIndex >= s.bodies.length)
      return const [];
    final b = s.bodies[f.bodyIndex];
    final verts = <String>{};
    for (var t = 0; t < b.nTriangles; t++) {
      if (t >= b.triFace.length || b.triFace[t] != f.index) continue;
      for (var k = 0; k < 3; k++) {
        final i = b.indices[t * 3 + k] * 3;
        verts.add(_key(b.positions[i], b.positions[i + 1], b.positions[i + 2]));
      }
    }
    final inFace = <int, bool>{};
    final e = b.edgePositions;
    for (var sg = 0; sg < b.segEdge.length && sg * 6 + 5 < e.length; sg++) {
      final id = b.segEdge[sg];
      if (id < 0) continue;
      final ok =
          verts.contains(_key(e[sg * 6], e[sg * 6 + 1], e[sg * 6 + 2])) &&
          verts.contains(_key(e[sg * 6 + 3], e[sg * 6 + 4], e[sg * 6 + 5]));
      inFace[id] = (inFace[id] ?? true) && ok;
    }
    return [
      for (final MapEntry(key: id, value: ok) in inFace.entries)
        if (ok)
          ModelPick(
            PickKind.edge,
            b.bodyId,
            f.bodyIndex,
            id,
            s.edgeRef(f.bodyIndex, id),
          ),
    ];
  }

  /// Путь от ребра: соседние рёбра, стыкующиеся гладко (без излома).
  List<ModelPick> edgeChain(ModelPick p) {
    final s = editScene ?? scene;
    if (s == null || p.bodyIndex < 0 || p.bodyIndex >= s.bodies.length)
      return [p];
    final b = s.bodies[p.bodyIndex];
    final e = b.edgePositions;
    // концы рёбер: точка, встреченная у ребра один раз, и направление из неё
    final segs = <int, List<int>>{};
    for (var sg = 0; sg < b.segEdge.length && sg * 6 + 5 < e.length; sg++) {
      final id = b.segEdge[sg];
      if (id >= 0) (segs[id] ??= []).add(sg);
    }
    final ends = <int, List<(String, List<double>)>>{};
    final byVertex = <String, Set<int>>{};
    for (final MapEntry(key: id, value: list) in segs.entries) {
      final count = <String, int>{};
      final dir = <String, List<double>>{};
      for (final sg in list) {
        for (final (a, c) in [(0, 3), (3, 0)]) {
          final k = _key(e[sg * 6 + a], e[sg * 6 + a + 1], e[sg * 6 + a + 2]);
          count[k] = (count[k] ?? 0) + 1;
          final d = [
            for (var j = 0; j < 3; j++) e[sg * 6 + c + j] - e[sg * 6 + a + j],
          ];
          final l = math.sqrt(d[0] * d[0] + d[1] * d[1] + d[2] * d[2]);
          dir[k] = l < 1e-12
              ? const [0.0, 0.0, 0.0]
              : [d[0] / l, d[1] / l, d[2] / l];
        }
      }
      final out = [
        for (final MapEntry(key: k, value: n) in count.entries)
          if (n == 1) (k, dir[k]!),
      ];
      ends[id] = out;
      for (final (k, _) in out) {
        (byVertex[k] ??= {}).add(id);
      }
    }
    final seen = {p.index};
    final queue = [p.index];
    while (queue.isNotEmpty) {
      final id = queue.removeLast();
      for (final (k, d) in ends[id] ?? const <(String, List<double>)>[]) {
        for (final other in byVertex[k] ?? const <int>{}) {
          if (seen.contains(other)) continue;
          final od = ends[other]!.where((x) => x.$1 == k).firstOrNull?.$2;
          if (od == null) continue;
          // гладко: направления из общей вершины почти противоположны
          final dot = d[0] * od[0] + d[1] * od[1] + d[2] * od[2];
          if (dot < -0.97) {
            seen.add(other);
            queue.add(other);
          }
        }
      }
    }
    return [
      for (final id in seen)
        ModelPick(
          PickKind.edge,
          b.bodyId,
          p.bodyIndex,
          id,
          s.edgeRef(p.bodyIndex, id),
        ),
    ];
  }

  /// Двойное касание по ребру во время скругления/фаски — весь путь.
  void pickChain(ModelPick p) {
    final op = operation;
    if (op == null) {
      // без операции: путь добавляется к выбору в модели
      final chain = edgeChain(p);
      modelPicks = [
        ...modelPicks.where((x) => x.kind == PickKind.edge),
        ...chain.where((x) => !modelPicks.contains(x)),
      ];
      notifyListeners();
      return;
    }
    if (op.type == FeatureType.sweep || op.type == FeatureType.patternPath) {
      // двойное касание: весь гладкий путь рёбер
      final chain = edgeChain(p);
      updateOperation((o) {
        for (final e in chain) {
          if (!o.path.contains(e.ref)) o.path.add(e.ref);
        }
      });
      return;
    }
    if (!op.usesEdges) return;
    final chain = edgeChain(p);
    final mode = opSelectMode;
    // первое касание двойного уже переключило ребро: путь добавляем целиком
    if (mode == SelectMode.xor || mode == SelectMode.add) {
      updateOperation(
        (o) => o.edges.addAll(chain.where((x) => !o.edges.contains(x))),
      );
    } else {
      _applyEdgeSet(chain);
    }
  }

  /// Снять выбор операции: рёбра, грань или ось.
  void clearOpSelection() => updateOperation((o) {
    o.edges.clear();
    o.bodies.clear();
    o.target = null;
    if (o.usesAxisPick) o.axis = null;
    if (o.usesPlaneRef) {
      o.planeRef = null;
      o.pickingPlane = false;
    }
    if (o.usesFace) o.face = null;
    if (o.type == FeatureType.revolve) o.axis = null;
  });

  bool get opHasSelection {
    final o = operation;
    if (o == null) return false;
    return o.edges.isNotEmpty ||
        o.bodies.isNotEmpty ||
        o.target != null ||
        (o.usesFace && o.face != null) ||
        (o.usesPlaneRef && o.planeRef != null) ||
        ((o.type == FeatureType.revolve || o.usesAxisPick) && o.axis != null);
  }

  int selectFilter = SelectFilter.all;

  void setSelectMode(SelectMode m) {
    selectMode = m;
    notifyListeners();
  }

  void toggleSelectFilter(int bit) {
    final f = selectFilter ^ bit;
    selectFilter = f == 0 ? bit : f; // хотя бы один фильтр включён
    notifyListeners();
  }

  void selectRect(
    Vec2 a,
    Vec2 b, {
    bool additive = false,
    bool window = true,
    SelectMode? mode,
  }) {
    final s = session;
    if (s == null) return;
    final topo = SketchTopology.of(sketch);
    final picked = <int>{};
    for (final id in s.pickRect(a, b, window: window)) {
      final e = sketch.entity(id);
      if (e == null || e.merged) continue;
      final ok = e.isCurve
          ? (selectFilter & SelectFilter.edges != 0) ||
                (selectFilter & SelectFilter.contours != 0 &&
                    topo.closed.contains(id))
          : selectFilter & SelectFilter.vertices != 0;
      if (ok) picked.add(id);
    }
    // размеры — по подписи внутри рамки; ограничения — когда всё, что они
    // связывают, попало в рамку. Только если геометрия рамкой не берётся
    // (включены лишь кнопки размеров и ограничений): иначе рамка вокруг
    // фигуры захватывала бы и все её ограничения
    final onlyAnnotations = selectFilter & SelectFilter.geometry == 0;
    final inRect = s.pickRect(a, b, window: true).toSet();
    final r = Rect.fromPoints(Offset(a.x, a.y), Offset(b.x, b.y));
    for (final con in sketch.constraints) {
      if (con.type.isDimension) {
        if (onlyAnnotations &&
            sketchDimsOn &&
            r.contains(Offset(con.label.x, con.label.y)))
          picked.add(con.id);
      } else if (onlyAnnotations &&
          sketchConstraintsOn &&
          con.refs.isNotEmpty &&
          con.refs.every((x) => x < 0 || inRect.contains(x))) {
        picked.add(con.id);
      }
    }
    _combine(picked, mode ?? (additive ? SelectMode.add : selectMode));
    _refreshSketch();
    notifyListeners();
  }

  void _combine(Set<int> ids, SelectMode m) {
    switch (m) {
      case SelectMode.replace:
        selection
          ..clear()
          ..addAll(ids);
      case SelectMode.add:
        selection.addAll(ids);
      case SelectMode.subtract:
        selection.removeAll(ids);
      case SelectMode.intersect:
        selection.retainAll(ids);
      case SelectMode.xor:
        for (final id in ids) {
          if (!selection.remove(id)) selection.add(id);
        }
    }
  }

  /// Двойное касание по кривой: весь связанный путь.
  void selectPath(Vec2 at, double radius, {SelectMode? mode}) {
    final hits =
        session?.pick(at, radius, filter: PickFilter.curves) ?? const [];
    if (hits.isEmpty) return;
    Set<int> path;
    try {
      path = session!.chain(hits.first).toSet();
    } on CoreException {
      path = SketchTopology.of(sketch).pathOf(hits.first);
    }
    _combine(path, mode ?? selectMode);
    _refreshSketch();
    notifyListeners();
  }

  /// Выделено что-нибудь (в чертеже или в 3D).
  bool get hasSelection =>
      selection.isNotEmpty || modelPicks.isNotEmpty || sketchPicks.isNotEmpty;

  void clearSelection() {
    if (selection.isEmpty && modelPicks.isEmpty && sketchPicks.isEmpty) return;
    selection.clear();
    modelPicks = [];
    sketchPicks = [];
    _refreshSketch();
    notifyListeners();
  }

  void selectAll() {
    selection
      ..clear()
      ..addAll(sketch.curves.map((e) => e.id));
    _refreshSketch();
    notifyListeners();
  }

  void deleteSelection() {
    if (selection.isEmpty) return;
    final ids = selection.toList();
    final cons = ids.where((id) => sketch.constraint(id) != null).toList();
    // начало координат и оси (id < 0) не удаляются
    final ents = ids.where((id) => !cons.contains(id) && id > 0).toList();
    selection.clear();
    _guard(() {
      if (cons.isNotEmpty) session?.deleteConstraints(cons);
      if (ents.isNotEmpty) session?.delete(ents);
    });
  }

  /// Выбранные проекции (внешняя геометрия, в т.ч. сломанная) — для меню.
  List<int> get selectedProjections => [
    for (final id in selection)
      if (sketch.entity(id) case final e? when e.external || e.broken) id,
  ];

  /// Проекции → обычная геометрия (закреплённая FIX).
  void unexternalSelection() {
    final ids = selectedProjections;
    if (ids.isEmpty) return;
    final ok = _guard(() {
      session?.unexternal(ids);
      return true;
    });
    if (ok == true) showNotice('Проекция стала обычной геометрией');
  }

  /// «Перенести зависимое…»: следующее касание выбирает новую опору.
  int? replacingFrom;

  void startReplaceRefs() {
    final ids = selectedProjections;
    if (ids.length != 1) return;
    replacingFrom = ids.first;
    tool = SketchTool.select;
    notifyListeners();
  }

  void cancelReplaceRefs() {
    if (replacingFrom == null) return;
    replacingFrom = null;
    notifyListeners();
  }

  /// Касание в режиме переноса: [to] — линия или точка (или null — мимо).
  void _replaceTap(int? to) {
    final from = replacingFrom;
    if (from == null ||
        to == null ||
        to == from ||
        sketch.constraint(to) != null) {
      showNotice('Коснитесь линии или точки — Esc отменяет');
      return;
    }
    replacingFrom = null;
    final r = _guard(() => session?.replaceRefs(from, to));
    selection
      ..clear()
      ..add(to);
    _refreshSketch();
    if (r != null) {
      showNotice(
        r.skipped.isEmpty
            ? 'Перенесено зависимостей: ${r.moved.length}'
            : 'Перенесено: ${r.moved.length}, удалено: ${r.skipped.length} (не подходят к новой опоре)',
      );
    }
    notifyListeners();
  }

  void deleteAt(Vec2 at, double radius) {
    final hits =
        (session?.pick(
                  at,
                  radius,
                  filter: PickFilter.curves | PickFilter.points,
                ) ??
                const <int>[])
            .where((id) => id > 0)
            .toList();
    if (hits.isEmpty) return;
    _guard(() => session!.delete([hits.first]));
  }

  void applyConstraint(SkConstraintType t) {
    if (t.isDimension) {
      if (_dimensionFromSelection()) return;
      final ids = selectedEntities;
      final label = cursor ?? Vec2.zero;
      final id = _guard(() => session?.addDimension(t, ids, label: label));
      editingDimension = id;
      notifyListeners();
      return;
    }
    final id = _guard(() => session?.addConstraint(t, selectedEntities));
    // 0.21: id 0 — ядро решило систему без нового ограничения (оно уже
    // следовало из других), значка нет
    if (id == 0 && message == null) {
      _refreshSketch();
      showNotice('Готово: уже следовало из других ограничений');
    }
  }

  /// Ввод выражения в размер. Возвращает текст ошибки или null.
  String? setDimensionExpr(int id, String expr) {
    final s = session;
    if (s == null) return null;
    try {
      s.setDimensionExpr(id, expr);
      editingDimension = null;
      _refreshSketch();
      notifyListeners();
      return null;
    } on CoreException catch (e) {
      return e.message;
    }
  }

  /// Удалить конфликтующее ограничение или сделать размер справочным.
  void resolveConflict({required bool makeReference}) {
    final s = session;
    if (s == null || conflicting.isEmpty) return;
    final id = conflicting.last;
    _guard(() {
      final c = sketch.constraints.where((c) => c.id == id).firstOrNull;
      if (makeReference && c != null && c.type.isDimension) {
        s.setDimensionDriving(id, false);
      } else {
        s.deleteConstraints([id]);
      }
    });
    conflicting = const [];
    message = null;
    notifyListeners();
  }

  // --- перетаскивание геометрии ---
  bool _dragging = false;
  bool get dragging => _dragging;

  /// Точки перетаскиваемого (концы отрезков, центры, сами точки): та, что
  /// ближе всех к цели привязки, примагничивается, а на отпускании
  /// получает ограничение по привязке (совпадение, на кривой, середина).
  List<(int, Vec2)> _dragHandles = const [];
  List<int> _dragExclude = const [];
  int? _dragSnapPoint;

  bool dragBegin(Vec2 at, double radius) {
    final s = session;
    if (s == null) return false;
    final hits = s
        .pick(at, radius, filter: PickFilter.points | PickFilter.curves)
        .where((id) => id > 0)
        .toList();
    if (hits.isEmpty) return false;
    final ids = selection.contains(hits.first) && selection.length > 1
        ? selection.where((id) => id > 0 && sketch.entity(id) != null).toList()
        : [hits.first];
    try {
      s.dragBegin(ids, at);
      _dragging = true;
    } on CoreException {
      return false;
    }
    final snap0 = s.snapshot;
    final handles = <int>{};
    for (final id in ids) {
      final e = snap0.entity(id);
      if (e == null) continue;
      if (e.type == SkEntityType.point) {
        handles.add(e.id);
      } else {
        handles.addAll(e.pts);
      }
    }
    _dragHandles = [
      for (final h in handles.take(32))
        if (snap0.entity(h) case final p?
            when p.type == SkEntityType.point && !p.merged)
          (h, p.p0),
    ];
    // само перетаскиваемое и всё, что к нему крепится, — не цели привязки
    final ex = {...ids, ...handles};
    for (final c in snap0.entities) {
      if (c.pts.any(handles.contains)) ex.add(c.id);
    }
    _dragExclude = ex.toList();
    _dragSnapPoint = null;
    snap = Snap.none;
    return true;
  }

  static int _snapRank(Snap s) => switch (s.kind) {
    SnapKind.point || SnapKind.origin => 0,
    SnapKind.center => 1,
    SnapKind.midpoint => 2,
    SnapKind.onCurve || SnapKind.tangent || SnapKind.perpendicular => 3,
    SnapKind.horizontal || SnapKind.vertical || SnapKind.parallel => 4,
    SnapKind.none => 5,
  };

  void dragMove(Vec2 at, {double radius = 0, double? gridStep}) {
    if (!_dragging) return;
    final s = session;
    try {
      s?.dragMove(at);
    } on CoreException {
      // решатель не сошёлся — геометрия на последнем хорошем состоянии
    }
    snap = Snap.none;
    _dragSnapPoint = null;
    if (s != null && radius > 0 && _dragHandles.isNotEmpty) {
      // где точки оказались после хода; неподвижные (центр окружности,
      // у которой тянут радиус) не примагничиваем
      final now = s.snapshot;
      Snap? best;
      int? bestId;
      var bestD = double.infinity;
      Vec2 bestFrom = Vec2.zero;
      for (final (id, p0) in _dragHandles) {
        final p = now.entity(id)?.p0;
        if (p == null || p.distanceTo(p0) < 1e-9) continue;
        final r = _snapAt(
          p,
          radius,
          gridStep,
          exclude: _dragExclude,
          noFrom: true,
        );
        if (r.isNone && r.at == Vec2.zero) continue;
        // как в ядре: точки важнее центров и середин, те — кривых и осей,
        // сетка — последней; при равенстве — ближайшая
        final d = _snapRank(r) * 1e6 + r.at.distanceTo(p);
        if (d < bestD) {
          bestD = d;
          best = r;
          bestId = id;
          bestFrom = p;
        }
      }
      if (best != null && best.at.distanceTo(bestFrom) > 1e-9) {
        try {
          s.dragMove(at + (best.at - bestFrom));
          snap = best;
          _dragSnapPoint = bestId;
        } on CoreException {
          // не сошлось — остаёмся без привязки
        }
      } else if (best != null) {
        snap = best;
        _dragSnapPoint = bestId;
      }
    }
    _refreshSketch();
    notifyListeners();
  }

  // --- перетаскивание подписи размера ---
  int? _labelDrag;
  Vec2 _labelGrab = Vec2.zero;
  Vec2? _labelAt;

  /// Начать перетаскивание подписи размера под [at]. Пока тянут, подпись
  /// двигается только в снимке; в ядро уходит одно изменение в конце
  /// (один шаг отмены, 0.24).
  bool labelDragBegin(Vec2 at, double radius, {int? dim}) {
    final s = session;
    if (s == null) return false;
    if (dim != null && (sketch.constraint(dim)?.type.isDimension ?? false)) {
      _labelDrag = dim;
      _labelGrab = sketch.constraint(dim)!.label - at;
      _labelAt = null;
      return true;
    }
    final List<int> hits;
    try {
      hits = s.pick(at, radius, filter: PickFilter.constraints);
    } on CoreException {
      return false;
    }
    final id = hits
        .where((id) => sketch.constraint(id)?.type.isDimension ?? false)
        .firstOrNull;
    if (id == null) return false;
    _labelDrag = id;
    _labelGrab = sketch.constraint(id)!.label - at;
    _labelAt = null;
    return true;
  }

  void labelDragMove(Vec2 at) {
    final id = _labelDrag;
    if (id == null) return;
    final pos = at + _labelGrab;
    _labelAt = pos;
    final s = sketch;
    sketch = SkSnapshot(
      revision: s.revision,
      solveStatus: s.solveStatus,
      dof: s.dof,
      entities: s.entities,
      solveMs: s.solveMs,
      constraints: [
        for (final k in s.constraints)
          k.id == id
              ? SkConstraint(
                  id: k.id,
                  type: k.type,
                  flags: k.flags,
                  refs: k.refs,
                  value: k.value,
                  label: pos,
                  paramId: k.paramId,
                )
              : k,
      ],
    );
    notifyListeners();
  }

  void labelDragEnd({bool commit = true}) {
    final id = _labelDrag, pos = _labelAt;
    _labelDrag = null;
    _labelAt = null;
    if (id == null) return;
    if (commit && pos != null)
      _guard(() => session?.setDimensionLabel(id, pos));
    _refreshSketch();
    notifyListeners();
  }

  void dragEnd({bool commit = true}) {
    if (!_dragging) return;
    _dragging = false;
    final p = _dragSnapPoint, sn = snap;
    _dragSnapPoint = null;
    _dragHandles = const [];
    snap = Snap.none;
    _guard(() {
      session?.dragEnd(commit: commit);
      // привязка → ограничение (совпадение, середина, на кривой)
      final s = session;
      if (commit && p != null && s != null && !sn.isNone) {
        final r = sn.target == 0 ? _resolveRefSnap(s, sn) : sn;
        if (r != null && r.target != 0) s.applySnap(p, r);
      }
    });
    _refreshSketch();
    notifyListeners();
  }

  // ---------------------------------------------------------------------
  // Отмена
  // ---------------------------------------------------------------------

  bool get canUndo =>
      session != null ? session!.undoState.canUndo : undoState.canUndo;
  bool get canRedo =>
      session != null ? session!.undoState.canRedo : undoState.canRedo;

  void undo() {
    endSlide();
    if (placed.isNotEmpty || chainPoint != null) {
      _resetDraw();
      notifyListeners();
      return;
    }
    // во время сессии скетча — свой undo (API 0.2.0: doc undo = BUSY)
    _guard(() => session != null ? session!.undo() : doc.undo());
    _refreshDoc();
  }

  void redo() {
    endSlide();
    _guard(() => session != null ? session!.redo() : doc.redo());
    _refreshDoc();
  }

  // ---------------------------------------------------------------------
  // Операции
  // ---------------------------------------------------------------------

  /// Причина недоступности 3D от ядра (текст ошибки 3D-операции в
  /// таймлайне, с именем ненайденной DLL) — показываем как есть.
  String? get no3dReason {
    if (core.has3d) return null;
    for (final f in timeline.features) {
      final m = f.message;
      if (f.status == FeatureStatus.error && m != null && m.contains('3D'))
        return m;
    }
    return null;
  }

  bool _need3d() {
    if (core.has3d) return true;
    message =
        no3dReason ??
        'Объёмные операции станут доступны, когда в ядре появится 3D-модуль';
    notifyListeners();
    return false;
  }

  /// Сцена «до операции» при правке скругления/фаски: в ней видны и
  /// выбираются рёбра, которые сама операция убрала (API 0.7.0).
  Scene? editScene;

  /// Рёбра [editScene], которых нет в текущей модели (bodyId → индексы
  /// рёбер): их и показываем пунктиром.
  Map<int, Set<int>> editOnlyEdges = const {};

  void _setEditScene(Scene? s) {
    final old = editScene;
    editScene = s;
    old?.release();
    final cur = scene;
    if (s == null) {
      editOnlyEdges = const {};
      return;
    }
    final have = <String>{};
    if (cur != null) {
      for (var bi = 0; bi < cur.bodies.length; bi++) {
        for (var e = 0; e < cur.bodies[bi].nEdges; e++) {
          have.add(cur.edgeRef(bi, e));
        }
      }
    }
    editOnlyEdges = {
      for (var bi = 0; bi < s.bodies.length; bi++)
        s.bodies[bi].bodyId: {
          for (var e = 0; e < s.bodies[bi].nEdges; e++)
            if (!have.contains(s.edgeRef(bi, e))) e,
        },
    };
  }

  void _endOp() {
    geoPick = null;
    operation = null;
    _setEditScene(null);
  }

  void _startOp(FeatureOp op) {
    geoPick = null;
    if (op.editingFeature == 0 || !(op.usesEdges || op.usesBodies))
      _setEditScene(null);
    modelPicks = [];
    sketchPicks = [];
    operation = op..noteAreaSketches();
    // выбора ещё не хватает — сначала модель, окно полоской
    opCompact = !op.ready && opPick != null;
    _preview();
    notifyListeners();
  }

  void startExtrude(int sketchId, Set<String> profileIds) {
    if (!_need3d()) return;
    _startOp(
      FeatureOp(
        type: FeatureType.extrude,
        sketchId: sketchId,
        profiles: profileIds,
      ),
    );
  }

  /// Вращение: профили последнего чертежа, ось по умолчанию — первая
  /// подходящая ось начала координат в плоскости чертежа.
  void startRevolve(int sketchId, Set<String> profileIds) {
    if (!_need3d()) return;
    _startOp(
      FeatureOp(
        type: FeatureType.revolve,
        sketchId: sketchId,
        profiles: profileIds,
        axis:
            pickedSketchCurves.firstOrNull ??
            (sketchId == 0 ? null : revolveAxes(sketchId).firstOrNull?.ref),
      ),
    );
  }

  /// Протягивание (0.12): профили чертежа, путь — касанием рёбер или
  /// кривыми другого чертежа.
  void startSweep(int sketchId, Set<String> profileIds) {
    if (!_need3d()) return;
    final pre = [
      for (final p in modelPicks)
        if (p.kind == PickKind.edge) p.ref,
      ...pickedSketchCurves,
    ];
    _startOp(
      FeatureOp(
        type: FeatureType.sweep,
        sketchId: sketchId,
        profiles: profileIds,
        path: pre,
      ),
    );
  }

  /// Выдавливание или вращение от плоских граней тела, выбранных в 3D.
  List<String> get pickedPlanarFaceRefs {
    final s = scene;
    if (s == null) return const [];
    final out = <String>[];
    for (final f in modelPicks) {
      if (f.kind != PickKind.face || f.bodyIndex >= s.bodies.length) continue;
      try {
        if (s.faceInfo(f.bodyIndex, f.index).planar) out.add(f.ref);
      } on CoreException {
        // пропускаем
      }
    }
    return out;
  }

  /// Кривые чертежа (без вспомогательных) — как путь протягивания.
  List<String> sketchPathRefs(int sketchId) {
    try {
      return [
        for (final e in doc.sketchSnapshot(sketchId).entities)
          if (e.isCurve && !e.external && !e.construction)
            'sketch:$sketchId/${e.id}',
      ];
    } on CoreException {
      return const [];
    }
  }

  /// Опорная плоскость со смещением от плоской грани тела. Грань берётся
  /// из выбора в 3D, если он есть, иначе выбирается касанием.
  void startPlane() {
    if (!_need3d()) return;
    _startOp(
      FeatureOp(
        type: FeatureType.plane,
        face: pickedPlanarFace,
        distance: '10 mm',
      ),
    );
  }

  /// Предпросмотр плоскости: грань + смещение по её нормали (рисуется
  /// UI, пока ядро не пересчитало операцию).
  Datum? get planePreview {
    final op = operation;
    final f = op?.face;
    final s = scene;
    if (op == null || op.type != FeatureType.plane || f == null || s == null)
      return null;
    if (f.bodyIndex < 0 || f.bodyIndex >= s.bodies.length) return null;
    try {
      final info = s.faceInfo(f.bodyIndex, f.index);
      final o = info.origin, n = info.normal;
      if (!info.planar || o == null || n == null) return null;
      final off = doc.evalExpr(op.distance, expected: ValueDim.length).value;
      // произвольная пара осей в плоскости
      final ref = n[2].abs() < 0.9
          ? const [0.0, 0.0, 1.0]
          : const [1.0, 0.0, 0.0];
      var d1 = [
        n[1] * ref[2] - n[2] * ref[1],
        n[2] * ref[0] - n[0] * ref[2],
        n[0] * ref[1] - n[1] * ref[0],
      ];
      final l = math.sqrt(d1[0] * d1[0] + d1[1] * d1[1] + d1[2] * d1[2]);
      d1 = [d1[0] / l, d1[1] / l, d1[2] / l];
      final d2 = [
        n[1] * d1[2] - n[2] * d1[1],
        n[2] * d1[0] - n[0] * d1[2],
        n[0] * d1[1] - n[1] * d1[0],
      ];
      final size = math.max(15.0, math.sqrt(info.area) * 0.75);
      return Datum(
        featureId: -1,
        type: 1,
        flags: 1,
        origin: [o[0] + n[0] * off, o[1] + n[1] * off, o[2] + n[2] * off],
        dir1: d1,
        dir2: d2,
        size: size,
        ref: '',
      );
    } on CoreException {
      return null;
    }
  }

  /// Скругление / фаска: рёбра выбираются касанием в 3D-виде.
  void startEdgeOp(FeatureType type) {
    if (!_need3d()) return;
    final pre = modelPicks.where((p) => p.kind == PickKind.edge).toList();
    _startOp(FeatureOp(type: type, edges: pre));
  }

  /// Оси для вращения: оси начала координат в плоскости чертежа и отрезки
  /// самого чертежа (сначала вспомогательные).
  List<({String ref, String label})> revolveAxes(int sketchId) {
    final out = <({String ref, String label})>[];
    SketchPlane plane;
    try {
      plane = doc.sketchPlane(sketchId);
    } on CoreException {
      plane = SketchPlane.xy;
    }
    final n = plane.normal;
    for (final (ref, label, v) in const [
      ('origin/x', 'Ось X', [1.0, 0.0, 0.0]),
      ('origin/y', 'Ось Y', [0.0, 1.0, 0.0]),
      ('origin/z', 'Ось Z', [0.0, 0.0, 1.0]),
    ]) {
      final dot = n[0] * v[0] + n[1] * v[1] + n[2] * v[2];
      if (dot.abs() < 1e-6) out.add((ref: ref, label: label));
    }
    try {
      final snap = doc.sketchSnapshot(sketchId);
      final lines =
          snap.entities
              .where((e) => e.type == SkEntityType.line && !e.external)
              .toList()
            ..sort(
              (a, b) => (b.construction ? 1 : 0) - (a.construction ? 1 : 0),
            );
      var i = 0;
      for (final e in lines) {
        i++;
        out.add((
          ref: 'sketch:$sketchId/${e.id}',
          label: e.construction ? 'Вспом. отрезок $i' : 'Отрезок $i',
        ));
      }
    } on CoreException {
      // без снимка — только оси
    }
    return out;
  }

  void editExtrude(int featureId) =>
      editOperation(featureId, FeatureType.extrude);

  void editOperation(int featureId, FeatureType type) {
    final raw = _guard(() => doc.getFeature(featureId));
    if (raw == null) return;
    // ядро кладёт поля в "params", заглушка — на верхний уровень
    final f = raw['params'] is Map
        ? (raw['params'] as Map).cast<String, Object?>()
        : raw;
    String expr(Object? v, String d) => v is Map ? '${v['expr']}' : '${v ?? d}';
    final profs = {...(f['profiles'] as List? ?? const []).cast<String>()};
    final sketchId = (f['sketch'] as num?)?.toInt() ?? _sketchOfProfiles(profs);
    FeatureOp op;
    final spec = OpSpec.of(type);
    switch (type) {
      case _ when spec != null:
        op = FeatureOp(
          type: type,
          spec: spec,
          values: {
            ...spec.defaults(),
            for (final fl in spec.fields)
              if (f.containsKey(fl.key))
                fl.key: switch (fl.kind) {
                  FieldKind.length ||
                  FieldKind.angle ||
                  FieldKind.number => expr(f[fl.key], '${fl.def ?? ''}'),
                  FieldKind.faces ||
                  FieldKind.bodies ||
                  FieldKind.path ||
                  FieldKind.profiles =>
                    (f[fl.key] as List? ?? const []).map((x) => '$x').toList(),
                  FieldKind.position => [
                    for (final x in (f[fl.key] as List? ?? const [0, 0]))
                      (x as num).toDouble(),
                  ],
                  FieldKind.sketch => (f[fl.key] as num?)?.toInt(),
                  _ => f[fl.key],
                },
          },
          editingFeature: featureId,
        );
      case FeatureType.revolve:
        op = FeatureOp(
          type: type,
          sketchId: sketchId,
          profiles: profs,
          axis: f['axis'] as String?,
          angleType: f['angle_type'] as String? ?? 'full',
          distance: expr(f['angle'], '360 deg'),
          startAngle: expr(f['start_angle'], '0 deg'),
          endAngle: expr(f['end_angle'], '90 deg'),
          reverse: f['reverse'] == true,
          operation: f['operation'] as String? ?? 'new',
          editingFeature: featureId,
        );
      case FeatureType.boolean:
        _setEditScene(_before(featureId));
        op = FeatureOp(
          type: type,
          bodies: [
            if (f['target'] is String) _bodyFromRef(f['target'] as String),
            for (final r in (f['tools'] as List? ?? const []).cast<String>())
              _bodyFromRef(r),
          ],
          operation: f['operation'] as String? ?? 'join',
          keepTools: f['keep_tools'] == true,
          editingFeature: featureId,
        );
      case FeatureType.moveBody:
        _setEditScene(_before(featureId));
        final tr = (f['translate'] as List?) ?? const ['0 mm', '0 mm', '0 mm'];
        op = FeatureOp(
          type: type,
          bodies: [
            for (final r in (f['bodies'] as List? ?? const []).cast<String>())
              _bodyFromRef(r),
          ],
          translate: [
            for (var i = 0; i < 3; i++)
              i < tr.length ? expr(tr[i], '0 mm') : '0 mm',
          ],
          axis: f['rotate_axis'] as String?,
          rotAngle: expr(f['angle'], '0 deg'),
          copy: f['copy'] == true,
          rotateOnly:
              f['rotate_axis'] != null &&
              tr.every(
                (t) => RegExp(r'^\s*0(\.0*)?\s*(mm)?\s*$').hasMatch('$t'),
              ),
          editingFeature: featureId,
        );
      case FeatureType.sweep:
        op = FeatureOp(
          type: type,
          sketchId: sketchId,
          profiles: profs,
          path: (f['path'] as List? ?? const []).cast<String>().toList(),
          operation: f['operation'] as String? ?? 'new',
          editingFeature: featureId,
        );
      case FeatureType.splitBody:
        _setEditScene(_before(featureId));
        op = FeatureOp(
          type: type,
          bodies: [if (f['body'] is String) _bodyFromRef(f['body'] as String)],
          planeRef: f['tool'] as String?,
          editingFeature: featureId,
        );
      case FeatureType.mirrorBody:
      case FeatureType.patternLinear:
      case FeatureType.patternCircular:
      case FeatureType.patternPath:
        _setEditScene(_before(featureId));
        op = FeatureOp(
          path: (f['path'] as List? ?? const []).cast<String>().toList(),
          type: type,
          bodies: [
            for (final r in (f['bodies'] as List? ?? const []).cast<String>())
              _bodyFromRef(r),
          ],
          planeRef: f['plane'] as String?,
          // у кругового `direction` — ccw/cw, ось — в `axis`
          axis: (f['axis'] ?? f['direction']) as String?,
          count: expr(f['count'], '3'),
          spacing: expr(f['spacing'], '20 mm'),
          patAngle: expr(f['angle'], '360 deg'),
          patStart: expr(f['start_angle'], '0 deg'),
          patCw: f['direction'] == 'cw',
          operation: f['operation'] as String? ?? 'new',
          editingFeature: featureId,
        );
        op.align = f['align'] != false;
        for (final e in ((f['functions'] as Map?) ?? const {}).entries) {
          op.patFns['${e.key}'] = '${e.value}';
        }
      case FeatureType.axis || FeatureType.plane || FeatureType.point
          when !const [
                'offset',
                'edge',
                'cylinder',
                'center',
                null,
              ].contains(f['mode']) &&
              DatumMode.of(type, f['mode'] as String) != null:
        final refs = (f['refs'] as List? ?? const []).cast<String?>().toList();
        final m = DatumMode.of(type, f['mode'] as String, refs: refs.length)!;
        while (refs.length < m.slots.length) {
          refs.add(null);
        }
        op = FeatureOp(
          type: type,
          datum: m,
          datumRefs: refs.take(m.slots.length).toList(),
          distance: expr(
            f[m.value ?? 'offset'],
            m.value == 'angle' ? '90 deg' : '10 mm',
          ),
          editingFeature: featureId,
        );
      case FeatureType.axis:
      case FeatureType.point:
        final refs = (f['refs'] as List? ?? const []).cast<String>();
        op = FeatureOp(
          type: type,
          target: refs.isEmpty
              ? null
              : f['mode'] == 'cylinder'
              ? _facePickFromRef(refs.first)
              : _pickFromRef(refs.first),
          editingFeature: featureId,
        );
      case FeatureType.plane:
        final refs = (f['refs'] as List? ?? const []).cast<String>();
        op = FeatureOp(
          type: type,
          face: refs.isEmpty ? null : _facePickFromRef(refs.first),
          distance: expr(f['offset'], '0 mm'),
          editingFeature: featureId,
        );
      case FeatureType.fillet:
      case FeatureType.chamfer:
        Scene? before;
        try {
          before = doc.acquireSceneBefore(featureId);
        } on CoreException {
          before = null; // не пересчитано или за маркером: рёбра без подсветки
        }
        _setEditScene(before);
        op = FeatureOp(
          type: type,
          distance: expr(
            f[type == FeatureType.fillet ? 'radius' : 'distance'],
            '1 mm',
          ),
          edges: [
            for (final r in (f['edges'] as List? ?? const []).cast<String>())
              _pickFromRef(r),
          ],
          editingFeature: featureId,
        );
      default:
        op = FeatureOp(
          type: FeatureType.extrude,
          sketchId: sketchId,
          profiles: profs,
          distance: expr(f['distance'], '10 mm'),
          direction: f['direction'] as String? ?? 'one',
          operation: f['operation'] as String? ?? 'new',
          flip: f['flip'] as bool? ?? false,
          taper: f['taper'] == null ? '0 deg' : expr(f['taper'], '0 deg'),
          taperInner: f['taper_inner'] == null
              ? '0 deg'
              : expr(f['taper_inner'], '0 deg'),
          taperLink: f['taper_link'] as String? ?? 'same',
          thin: f['thin'] is Map,
          thickness: f['thin'] is Map
              ? expr((f['thin'] as Map)['thickness'], '1 mm')
              : '1 mm',
          thinSide: f['thin'] is Map
              ? '${(f['thin'] as Map)['side'] ?? 'inside'}'
              : 'inside',
          extent: f['extent'] as String? ?? 'distance',
          toRef: f['to'] as String?,
          directionRef: f['direction_ref'] as String?,
          editingFeature: featureId,
        );
    }
    if (op.type == FeatureType.extrude || op.type == FeatureType.revolve) {
      for (final e in ((f['functions'] as Map?) ?? const {}).entries) {
        op.fnFns['${e.key}'] = '${e.value}';
      }
    }
    final info = timeline.features.where((x) => x.id == featureId).firstOrNull;
    if (info != null && info.status == FeatureStatus.error)
      op.featureProblem = info.message;
    _startOp(op);
  }

  /// id скетча из ссылки профиля `sketch:<id>/region:…` (формат 7.2).
  int _sketchOfProfiles(Set<String> profs) {
    for (final p in profs) {
      final m = RegExp(r'^sketch:(\d+)/').firstMatch(p);
      if (m != null) return int.parse(m.group(1)!);
    }
    return lastSketchId;
  }

  /// Ребро из сохранённой ссылки: ищем его в текущей сцене для подсветки.
  ModelPick _pickFromRef(String ref) {
    final s = editScene ?? scene;
    if (s != null) {
      for (var bi = 0; bi < s.bodies.length; bi++) {
        for (var e = 0; e < s.bodies[bi].nEdges; e++) {
          if (s.edgeRef(bi, e) == ref)
            return ModelPick(PickKind.edge, s.bodies[bi].bodyId, bi, e, ref);
        }
      }
    }
    return ModelPick(PickKind.edge, 0, -1, -1, ref);
  }

  String _faceType(Scene s, ModelPick p) {
    try {
      return s.faceInfo(p.bodyIndex, p.index).type;
    } on CoreException {
      return '';
    }
  }

  Scene? _before(int featureId) {
    try {
      return doc.acquireSceneBefore(featureId);
    } on CoreException {
      return null;
    }
  }

  /// Тело по касанию (грань → её тело).
  ModelPick? _bodyPick(ModelPick p) {
    final s = editScene ?? scene;
    if (s == null || p.bodyIndex < 0 || p.bodyIndex >= s.bodies.length)
      return null;
    if (p.kind == PickKind.body) return p;
    return ModelPick(
      PickKind.body,
      p.bodyId,
      p.bodyIndex,
      -1,
      s.bodyRef(p.bodyIndex),
    );
  }

  /// Тело по сохранённой ссылке.
  ModelPick _bodyFromRef(String ref) {
    final s = editScene ?? scene;
    if (s != null) {
      for (var i = 0; i < s.bodies.length; i++) {
        if (s.bodyRef(i) == ref)
          return ModelPick(PickKind.body, s.bodies[i].bodyId, i, -1, ref);
      }
    }
    return ModelPick(PickKind.body, 0, -1, -1, ref);
  }

  void startBoolean() {
    if (!_need3d()) return;
    final pre = [for (final p in modelPicks) ?_bodyPick(p)];
    _startOp(
      FeatureOp(
        type: FeatureType.boolean,
        bodies: {...pre}.toList(),
        operation: 'join',
      ),
    );
  }

  void startMove() {
    if (!_need3d()) return;
    final pre = [for (final p in modelPicks) ?_bodyPick(p)];
    _startOp(FeatureOp(type: FeatureType.moveBody, bodies: {...pre}.toList()));
  }

  /// Повернуть тела вокруг оси (как перемещение): ось по умолчанию — Z или
  /// выбранное прямое ребро.
  void startRotate() {
    if (!_need3d()) return;
    final pre = [for (final p in modelPicks) ?_bodyPick(p)];
    final edge = modelPicks.where((p) => p.kind == PickKind.edge).firstOrNull;
    _startOp(
      FeatureOp(
        type: FeatureType.moveBody,
        bodies: {...pre}.toList(),
        axis: edge?.ref ?? 'origin/z',
        rotAngle: '90 deg',
        rotateOnly: true,
      ),
    );
  }

  /// Разделить тело, массивы, зеркало (0.11): тела — из выбора, если есть.
  void startBodyOp(FeatureType type) {
    if (!_need3d()) return;
    final pre = {for (final p in modelPicks) ?_bodyPick(p)}.toList();
    final op = FeatureOp(
      type: type,
      bodies: type == FeatureType.splitBody ? pre.take(1).toList() : pre,
      spacing: type == FeatureType.patternPath ? '0 mm' : '20 mm',
      path: type == FeatureType.patternPath
          ? [
              for (final p in modelPicks)
                if (p.kind == PickKind.edge) p.ref,
            ]
          : null,
    );
    // разделение: после выбора тела касание грани — инструмент
    op.pickingPlane = type == FeatureType.splitBody && op.bodies.isNotEmpty;
    _startOp(op);
  }

  /// Плоскости для разделения и зеркала: координатные и опорные.
  List<(String, String)> get planeChoices {
    final out = <(String, String)>[
      ('origin/xy', 'XY'),
      ('origin/xz', 'XZ'),
      ('origin/yz', 'YZ'),
    ];
    final names = {for (final f in timeline.features) f.id: f.name};
    for (final d in scene?.datums ?? const <Datum>[]) {
      if (d.type == 1 && d.featureId != 0)
        out.add((d.ref, names[d.featureId] ?? 'Плоскость ${d.featureId}'));
    }
    return out;
  }

  /// Точки для выдавливания «до»: начало координат и опорные точки.
  List<(String, String)> get pointChoices {
    final names = {for (final f in timeline.features) f.id: f.name};
    return [
      ('origin', 'Начало координат'),
      for (final d in scene?.datums ?? const <Datum>[])
        if (d.type == 3 && d.ref != 'origin')
          (d.ref, names[d.featureId] ?? 'Точка ${d.featureId}'),
    ];
  }

  /// Источники света модели.
  List<(String, String)> get lightChoices => [
    for (final f in timeline.features)
      if (f.type == FeatureType.light &&
          f.status != FeatureStatus.suppressed &&
          f.status != FeatureStatus.rolledBack)
        ('feature:${f.id}', f.name),
  ];

  String planeRefLabel(String? ref) {
    for (final (r, l) in pointChoices) {
      if (r == ref) return l;
    }
    if (ref != null && ref.startsWith('edge:')) return 'кромка модели';
    if (ref == null) return 'не выбрана';
    for (final (r, l) in planeChoices) {
      if (r == ref) return l;
    }
    if (ref.startsWith('face:')) return 'грань модели';
    if (ref.startsWith('body:')) return 'тело';
    return ref;
  }

  /// Ссылка профиля или кривой чертежа → выбор в 3D (для подсветки).
  SketchPick? _sketchPickOfRef(String r) {
    if (r.startsWith('sketch:')) {
      final m = RegExp(r'^sketch:(\d+)/(\d+)$').firstMatch(r);
      if (m != null) {
        return SketchPick.curve(int.parse(m[1]!), int.parse(m[2]!));
      }
      // иначе область: sketch:N/region:…
    }
    if (r.startsWith('face:') || r.startsWith('edge:') || r.startsWith('body:'))
      return null;
    for (final s3 in sketches3d) {
      if (s3.profiles.any((x) => x.id == r))
        return SketchPick.profile(s3.sketchId, r);
    }
    return null;
  }

  /// Выдавливание по пути: та же операция становится протягиванием с
  /// теми же областями; дальше касания выбирают путь.
  void extrudeAlongPath() {
    final op = operation;
    if (op == null || op.type != FeatureType.extrude) return;
    _startOp(
      FeatureOp(
        type: FeatureType.sweep,
        sketchId: op.sketchId,
        profiles: {...op.profiles},
        operation: op.operation,
        path: [
          if (op.directionRef != null &&
              !op.directionRef!.startsWith('origin') &&
              !op.directionRef!.startsWith('face:'))
            op.directionRef!,
        ],
      )..pickTarget = 'path',
    );
  }

  /// Операция по таблице полей (ядро 0.14). Уже выбранное подставляется:
  /// грани, тела, рёбра и линии (путь), области (профили лофта).
  void startSpec(OpSpec spec, {Map<String, Object?> preset = const {}}) {
    if (!_need3d()) return;
    final v = spec.defaults(preset: preset);
    final sc = scene;
    String bodyRef(ModelPick p) =>
        sc != null && p.bodyIndex >= 0 && p.bodyIndex < sc.bodies.length
        ? sc.bodyRef(p.bodyIndex)
        : 'body:${p.bodyId}';
    for (final f in spec.fields) {
      switch (f.kind) {
        case FieldKind.faces:
          v[f.key] = [
            for (final p in modelPicks)
              if (p.kind == PickKind.face) p.ref,
          ];
        case FieldKind.bodies:
          v[f.key] = {
            for (final p in modelPicks)
              if (p.kind != PickKind.edge) bodyRef(p),
          }.toList();
        case FieldKind.path:
          v[f.key] = [
            for (final p in modelPicks)
              if (p.kind == PickKind.edge) p.ref,
            ...pickedSketchCurves,
          ];
        case FieldKind.profiles:
          v[f.key] = [
            for (final x in sketchPicks)
              if (x.profile != null) x.profile!,
          ];
        case FieldKind.point when f.lights:
          final l = lightChoices.lastOrNull;
          if (l != null) v[f.key] = l.$1;
        case FieldKind.plane:
          // выбранная грань — место операции; экран для тени (второе поле
          // источника света) остаётся своим
          final face = pickedPlanarFace;
          if (face != null &&
              identical(
                f,
                spec.fields.firstWhere((x) => x.kind == FieldKind.plane),
              )) {
            v[f.key] = face.ref;
          }
        case FieldKind.body:
          final p = modelPicks
              .where((p) => p.kind != PickKind.edge)
              .firstOrNull;
          if (p != null) v[f.key] ??= bodyRef(p);
        case FieldKind.sketch:
          final sks = timeline.features
              .where((x) => x.type == FeatureType.sketch)
              .toList();
          final sel = sks.where((x) => x.id == selectedFeature).firstOrNull;
          final id =
              sel?.id ??
              (lastSketchId != 0 ? lastSketchId : sks.lastOrNull?.id);
          if (id != null) v[f.key] = id;
        default:
      }
    }
    // резать можно только одно тело — спрашивать нечего
    if (spec.type == FeatureType.shadowCut &&
        (v['bodies'] as List).isEmpty &&
        sc != null &&
        sc.bodies.length == 1) {
      v['bodies'] = [sc.bodyRef(0)];
    }
    _startOp(FeatureOp(type: spec.type, spec: spec, values: v));
  }

  /// Значение поля операции по таблице.
  void setSpecValue(String key, Object? value) => updateOperation((o) {
    o.values[key] = value;
    if (o.type == FeatureType.light) {
      if (key == 'kind') {
        o.pickField = null;
        o.values.addAll(lightKind('$value'));
      }
      if (key == 'preset') o.values.addAll(lightPreset('$value'));
    }
    o.featureProblem = null;
  });

  /// Ссылка в поле: список — добавить или убрать, одиночное — заменить.
  void setSpecRef(OpField f, String ref) => updateOperation((o) {
    if (f.isList) {
      final l = [...(o.values[f.key] as List? ?? const []).cast<String>()];
      if (f.oneSketch) {
        l.removeWhere(
          (r) => _sketchOfProfiles({r}) != _sketchOfProfiles({ref}),
        );
      }
      if (f.kind == FieldKind.profiles && !ref.startsWith('face:')) {
        toggleRegion(l, _sketchOfProfiles({ref}), ref);
      } else {
        l.contains(ref) ? l.remove(ref) : l.add(ref);
      }
      o.values[f.key] = l;
      // всё выбрано: следующие касания дополняют этот же список
      if (o.pickFields.every(
        (x) => x.isList
            ? (o.values[x.key] as List? ?? const []).isNotEmpty
            : o.values[x.key] != null,
      )) {
        o.pickField = f.key;
      }
    } else {
      o.values[f.key] = ref;
    }
    o.featureProblem = null;
  });

  /// Чертёж, все области которого можно взять разом в поле [f]: уже
  /// выбранный или последний с областями.
  Sketch3d? allRegionsSketch(OpField f) {
    final cur = (operation?.values[f.key] as List? ?? const []).cast<String>();
    final id = cur.isEmpty ? 0 : _sketchOfProfiles({cur.first});
    final all = sketches3d.where((s) => s.profiles.isNotEmpty);
    return all.where((s) => s.sketchId == id).firstOrNull ?? all.lastOrNull;
  }

  /// Все области чертежа поля [f]; у картинки — весь её материал одной
  /// ссылкой, без дыр и фона.
  Set<String> allRegions(OpField f) {
    final s = allRegionsSketch(f);
    if (s == null) return const {};
    try {
      return defaultRegions(s.sketchId, regionsOf(s.sketchId));
    } on CoreException {
      return const {};
    }
  }

  /// Взять все области чертежа.
  void pickAllRegions(OpField f) {
    final all = allRegions(f);
    if (all.isEmpty) return;
    updateOperation((o) {
      o.values[f.key] = all.toList();
      o.pickField = f.key;
      o.featureProblem = null;
    });
  }

  /// Касание в модели для операции по таблице.
  void _pickSpec(FeatureOp op, ModelPick? p) {
    final f = op.activePick;
    if (p == null || f == null) return;
    final s = scene;
    bool planar() {
      try {
        return s != null &&
            p.kind == PickKind.face &&
            s.faceInfo(p.bodyIndex, p.index).planar;
      } on CoreException {
        return false;
      }
    }

    String? ref;
    String? why;
    switch (f.kind) {
      case FieldKind.faces:
        if (p.kind == PickKind.face) ref = p.ref;
      case FieldKind.bodies:
        if (p.kind != PickKind.edge &&
            s != null &&
            p.bodyIndex >= 0 &&
            p.bodyIndex < s.bodies.length) {
          ref = s.bodyRef(p.bodyIndex);
        }
      case FieldKind.body:
        if (p.kind != PickKind.edge &&
            s != null &&
            p.bodyIndex >= 0 &&
            p.bodyIndex < s.bodies.length) {
          ref = s.bodyRef(p.bodyIndex);
        }
      case FieldKind.plane:
        if (planar()) ref = p.ref;
        why = 'Нужна плоская грань или плоскость';
      case FieldKind.profiles:
        if (planar()) ref = p.ref;
        why = 'Нужно: ${f.hint}';
      case FieldKind.point || FieldKind.path:
        if (p.kind == PickKind.edge) ref = p.ref;
      case FieldKind.axis:
        if (p.kind == PickKind.edge || planar()) ref = p.ref;
      default:
    }
    if (ref == null) {
      message = why ?? 'Нужно: ${f.hint ?? f.label.toLowerCase()}';
      notifyListeners();
      return;
    }
    setSpecRef(f, ref);
  }

  /// Опорная геометрия по режиму со слотами (0.8.2: плоскость под углом,
  /// средняя, через три точки, ось через две точки и т. д.).
  void startDatumMode(DatumMode m) {
    if (!_need3d()) return;
    _startOp(
      FeatureOp(
        type: m.type,
        datum: m,
        distance: m.value == 'angle' ? '90 deg' : '10 mm',
      ),
    );
  }

  /// Заполнить слот опоры (касанием, линией или чипом). [slot] null —
  /// первый пустой подходящий.
  bool fillDatum(String ref, DatumSlot kind, {int? slot}) {
    final op = operation;
    final m = op?.datum;
    if (op == null || m == null) return false;
    var i = slot ?? -1;
    if (i < 0) {
      // активный слот, если подходит, иначе первый пустой подходящий
      final a = op.datumSlot;
      if (m.slots[a].$1 == kind && op.datumRefs[a] == null) {
        i = a;
      } else {
        i = [for (var k = 0; k < m.slots.length; k++) k].firstWhere(
          (k) => m.slots[k].$1 == kind && op.datumRefs[k] == null,
          orElse: () =>
              [for (var k = 0; k < m.slots.length; k++) k]
                  .lastWhere((k) => m.slots[k].$1 == kind, orElse: () => -1),
        );
      }
    }
    if (i < 0) return false;
    updateOperation((o) {
      o.datumRefs[i] = ref;
      o.featureProblem = null;
    });
    return true;
  }

  /// Выбор для слотов: плоскости, оси, точки (координатные и опорные).
  List<(String, String)> datumChoices(DatumSlot k) => switch (k) {
    DatumSlot.plane => planeChoices,
    DatumSlot.point => pointChoices,
    DatumSlot.axis => [
      ('origin/x', 'Ось X'),
      ('origin/y', 'Ось Y'),
      ('origin/z', 'Ось Z'),
      for (final d in scene?.datums ?? const <Datum>[])
        if (d.type == 2)
          (
            d.ref,
            timeline.features
                    .where((f) => f.id == d.featureId)
                    .firstOrNull
                    ?.name ??
                'Ось',
          ),
    ],
    DatumSlot.curvedFace => const [],
  };

  String datumRefLabel(String? ref) {
    if (ref == null) return 'не выбрано';
    if (ref.startsWith('face:')) return 'грань модели';
    if (ref.startsWith('edge:')) return 'ребро модели';
    if (ref.startsWith('vertex:')) return 'вершина тела';
    if (ref.startsWith('sketch:')) return 'отрезок чертежа';
    for (final (r, l) in lightChoices) {
      if (r == ref) return l;
    }
    for (final k in DatumSlot.values) {
      for (final (r, l) in datumChoices(k)) {
        if (r == ref) return l;
      }
    }
    return ref;
  }

  void startDatum(FeatureType type) {
    if (!_need3d()) return;
    final pre = modelPicks.where((p) => p.kind == PickKind.edge).firstOrNull;
    _startOp(FeatureOp(type: type, target: pre));
  }

  /// Грань из сохранённой ссылки (для подсветки при правке плоскости).
  /// Грани, созданные или изменённые выбранной в истории операцией
  /// (по устойчивым именам `f<id>.…`), — подсветка её результата.
  List<ModelPick> get featureResultPicks {
    final id = selectedFeature, s = scene;
    if (id == null || s == null || mode != EditorMode.model) return const [];
    final key = (id, s);
    if (_resultKey == key) return _resultPicks;
    final out = <ModelPick>[];
    final tag = 'f$id.';
    try {
      for (var bi = 0; bi < s.bodies.length; bi++) {
        for (var fi = 0; fi < s.bodies[bi].nFaces; fi++) {
          final r = s.faceRef(bi, fi);
          final slash = r.indexOf('/');
          final name = slash < 0 ? r : r.substring(slash + 1);
          if (name.startsWith(tag))
            out.add(ModelPick(PickKind.face, s.bodies[bi].bodyId, bi, fi, r));
        }
      }
    } on CoreException {
      // сцена устарела — без подсветки
    }
    _resultKey = key;
    _resultPicks = out;
    return out;
  }

  Object? _resultKey;
  List<ModelPick> _resultPicks = const [];

  ModelPick _facePickFromRef(String ref) {
    final s = scene;
    if (s != null) {
      for (var bi = 0; bi < s.bodies.length; bi++) {
        for (var fi = 0; fi < s.bodies[bi].nFaces; fi++) {
          if (s.faceRef(bi, fi) == ref)
            return ModelPick(PickKind.face, s.bodies[bi].bodyId, bi, fi, ref);
        }
      }
    }
    return ModelPick(PickKind.face, 0, -1, -1, ref);
  }

  void updateOperation(void Function(FeatureOp op) f) {
    final op = operation;
    if (op == null) return;
    f(op);
    op.noteAreaSketches();
    _preview();
    notifyListeners();
  }

  /// Узкий экран: окно операции свёрнуто в полоску, чтобы касаться модели.
  bool opCompact = false;

  void setOpCompact(bool v) {
    if (opCompact == v) return;
    opCompact = v;
    notifyListeners();
  }

  /// Что сейчас выбирают касания по модели: подпись поля, сколько выбрано и
  /// что коснуться. null — операции выбирать на модели нечего.
  ({String label, String value, String hint, bool empty})? get opPick {
    final op = operation;
    if (op == null) return null;
    ({String label, String value, String hint, bool empty}) one(
      String label,
      bool set,
      String hint,
    ) => (label: label, value: set ? '✓' : '—', hint: hint, empty: !set);
    ({String label, String value, String hint, bool empty}) many(
      String label,
      int n,
      String hint,
    ) => (label: label, value: '$n', hint: hint, empty: n == 0);

    if (replacingRef != null) {
      return one('Новая ссылка', false, 'грань, ребро, линию или область');
    }
    if (op.spec != null) {
      final f = op.activePick;
      if (f == null) return null;
      final hint = f.hint ?? f.label.toLowerCase();
      final v = op.values[f.key];
      if (!f.isList) return one(f.label, v != null, hint);
      final refs = (v as List? ?? const []).cast<String>().toSet();
      return many(f.label, regionIds(0, refs).length, hint);
    }
    if (op.datum != null) {
      final (kind, label) = op.datum!.slots[op.datumSlot];
      return one(label, op.datumRefs[op.datumSlot] != null, kind.hint);
    }
    if (op.usesProfiles) {
      return switch (op.pickTarget) {
        'direction' => one(
          'Направление',
          op.directionRef != null,
          'ребро, линия, ось или плоская грань',
        ),
        'to' => one('До объекта', op.toRef != null, 'плоская грань или кромка'),
        'axis' => one(
          'Ось',
          op.axis != null,
          'ось, отрезок чертежа или ребро',
        ),
        'path' => many('Путь', op.path.length, 'рёбра модели или отрезки'),
        _ => many(
          'Контур',
          regionIds(op.sketchId, op.profiles).length,
          'области чертежей или плоские грани',
        ),
      };
    }
    if (op.usesEdges) return many('Рёбра', op.edges.length, 'рёбра модели');
    if (op.usesFace) {
      return one('Грань', op.face != null, 'плоская грань тела');
    }
    if (op.usesTarget) {
      return one(
        op.type == FeatureType.axis ? 'Опора оси' : 'Опора точки',
        op.target != null,
        op.type == FeatureType.axis
            ? 'ребро или цилиндрическая грань'
            : 'круговая кромка',
      );
    }
    if (op.usesBodies) {
      if (op.usesPlaneRef && op.pickingPlane) {
        return one('Плоскость', op.planeRef != null, 'плоская грань');
      }
      return many(
        op.type == FeatureType.splitBody ? 'Тело' : 'Тела',
        op.bodies.length,
        switch (op.type) {
          FeatureType.boolean => 'сначала цель, затем инструменты',
          FeatureType.patternPath => 'тела и рёбра пути',
          FeatureType.patternLinear ||
          FeatureType.patternCircular ||
          FeatureType.moveBody => 'тела, а также ось или ребро',
          _ => 'тела модели',
        },
      );
    }
    return null;
  }

  /// Выбранные области и грани: поле [field] операции по таблице или контур
  /// выдавливания, вращения, протягивания.
  Set<String> areaRefs([OpField? field]) {
    final op = operation;
    if (op == null) return const {};
    if (field == null) return op.profiles;
    return (op.values[field.key] as List? ?? const []).cast<String>().toSet();
  }

  /// Область [ref] чертежа [sketchId] из списка — в операцию или из неё.
  void pickArea(int sketchId, String ref, [OpField? field]) {
    if (field == null) return pickOperationRegion(sketchId, ref);
    operation?.pickField = field.key;
    setSpecRef(field, ref);
  }

  void _preview() {
    final op = operation!;
    if (op.hasValue) {
      try {
        doc.evalExpr(op.distance, expected: op.valueDim);
        if (op.type == FeatureType.extrude && op.hasTaper)
          doc.evalExpr(op.taper, expected: ValueDim.angle);
        if (op.type == FeatureType.extrude && op.hasInnerTaper)
          doc.evalExpr(op.taperInner, expected: ValueDim.angle);
        op.error = null;
      } on CoreException catch (e) {
        op.error = e.message;
        return;
      }
    } else {
      op.error = null;
    }
    if (op.type == FeatureType.moveBody) {
      try {
        for (final t in op.translate) {
          doc.evalExpr(t, expected: ValueDim.length);
        }
        if (op.axis != null)
          doc.evalExpr(op.rotAngle, expected: ValueDim.angle);
        op.error = null;
      } on CoreException catch (e) {
        op.error = e.message;
        return;
      }
    }
    if (op.type == FeatureType.patternLinear ||
        op.type == FeatureType.patternCircular ||
        op.type == FeatureType.patternPath) {
      try {
        doc.evalExpr(op.count, expected: ValueDim.none);
        op.type != FeatureType.patternCircular
            ? doc.evalExpr(op.spacing, expected: ValueDim.length)
            : doc.evalExpr(op.patAngle, expected: ValueDim.angle);
        op.error = null;
      } on CoreException catch (e) {
        op.error = e.message;
        return;
      }
    }
    if (op.type == FeatureType.extrude && op.thin) {
      try {
        doc.evalExpr(op.thickness, expected: ValueDim.length);
      } on CoreException catch (e) {
        op.error = e.message;
        return;
      }
    }
    if (op.type == FeatureType.revolve && op.angleType == 'range') {
      try {
        doc.evalExpr(op.startAngle, expected: ValueDim.angle);
        doc.evalExpr(op.endAngle, expected: ValueDim.angle);
      } on CoreException catch (e) {
        op.error = e.message;
        return;
      }
    }
    if (!op.ready) {
      _clearPreview();
      return;
    }
    try {
      op.previewToken = doc.preview(
        op.type,
        op.toParams(),
        replaceFeatureId: op.editingFeature,
      );
    } on CoreException {
      // Предпросмотр необязателен: тело появится после «Готово».
    }
  }

  // ---------------------------------------------------------------------
  // Выбор в 3D
  // ---------------------------------------------------------------------

  /// Выбранные в 3D грани и рёбра вне операции (для «Чертёж на грани»,
  /// скругления выбранных рёбер).
  List<ModelPick> modelPicks = [];

  /// Что выбирать касанием в 3D-виде сейчас.
  bool get pickEdges {
    if (geoPick != null) return geoKind == GeoKind.edge;
    if (sectionPick != null && !inOperation) return false;
    if (replacingRef != null) return true;
    final op = operation;
    if (op == null) return modelFilter & ModelFilter.edges != 0;
    if (op.spec != null) {
      final k = op.activePick?.kind;
      return k == FieldKind.path || k == FieldKind.point || k == FieldKind.axis;
    }
    if (op.datum != null) {
      // только то, что ждёт активное поле
      final a = op.datum!.slots[op.datumSlot].$1;
      return a == DatumSlot.axis || a == DatumSlot.point;
    }
    // области: рёбра не выбираются, пока не нажата цель «ось / путь / направление»
    if (op.usesProfiles && op.pickTarget == 'profiles') return false;
    return op.usesTarget ||
        op.usesAxisPick ||
        (op.usesEdges && opSelectFilter & SelectFilter.edges != 0) ||
        op.type == FeatureType.revolve ||
        op.type == FeatureType.sweep ||
        op.type == FeatureType.patternPath ||
        (op.type == FeatureType.extrude &&
            (op.extent == 'to' || op.pickingDir));
  }

  bool get pickFaces => geoPick != null
      ? geoKind == GeoKind.face || geoKind == GeoKind.object
      : sectionPick != null && !inOperation
      ? sectionPick == SectionKind.face
      : _pickFaces;

  bool get _pickFaces =>
      replacingRef != null ||
      (operation?.spec != null &&
          operation!.activePick?.oneSketch != true &&
          const [
            FieldKind.faces,
            FieldKind.bodies,
            FieldKind.body,
            FieldKind.plane,
            FieldKind.profiles,
          ].contains(operation!.activePick?.kind)) ||
      (operation?.datum != null &&
          const [
            DatumSlot.plane,
            DatumSlot.curvedFace,
          ].contains(operation!.datum!.slots[operation!.datumSlot].$1)) ||
      (operation == null &&
          modelFilter & (ModelFilter.faces | ModelFilter.bodies) != 0) ||
      (operation != null &&
          (operation!.usesFace ||
              operation!.usesBodies ||
              operation!.type == FeatureType.axis ||
              (operation!.usesProfiles &&
                  operation!.pickTarget !=
                      'path') || // плоские грани — профили (0.12)
              (operation!.usesEdges &&
                  opSelectFilter & SelectFilter.contours != 0)));

  /// Подсветка: рёбра операции или свободный выбор.
  List<ModelPick> get highlighted {
    final op = operation;
    final marks = geoPick != null
        ? [...geoPick!.refs, if (op == null) ...paintEnds]
        : op == null && painting && paintKind == PaintKind.height
        ? paintEnds
        : null;
    if (marks != null) {
      return [
        for (final r in marks)
          ...[
            if (r.startsWith('face:')) _facePickFromRef(r),
            if (r.startsWith('edge:')) _pickFromRef(r),
            if (r.startsWith('body:')) _bodyFromRef(r),
          ].where((p) => p.bodyIndex >= 0),
      ];
    }
    if (op == null) return modelPicks.isEmpty ? featureResultPicks : modelPicks;
    if (op.spec != null) {
      return [
        for (final f in op.spec!.fields)
          // подсветка грани мешала бы смотреть на тень: у источника света
          // видно только то поле, которое выбирают
          if (f.isPick &&
              f.active(op.values) &&
              (op.type != FeatureType.light || f.key == op.pickField))
            for (final r
                in f.isList
                    ? (op.values[f.key] as List? ?? const []).cast<String>()
                    : [
                        if (op.values[f.key] is String)
                          op.values[f.key] as String,
                      ])
              ...[
                if (r.startsWith('face:')) _facePickFromRef(r),
                if (r.startsWith('edge:')) _pickFromRef(r),
                if (r.startsWith('body:')) _bodyFromRef(r),
              ].where((p) => p.bodyIndex >= 0),
      ];
    }
    if (op.datum != null) {
      return [
        for (final r in op.datumRefs)
          if (r != null)
            ...[
              if (r.startsWith('face:')) _facePickFromRef(r),
              if (r.startsWith('edge:')) _pickFromRef(r),
            ].where((p) => p.bodyIndex >= 0),
      ];
    }
    if (op.usesEdges) return op.edges;
    if (op.usesFace)
      return [if (op.face != null && op.face!.bodyIndex >= 0) op.face!];
    if (op.usesTarget)
      return [if (op.target != null && op.target!.bodyIndex >= 0) op.target!];
    // ось вращения (или поворота при перемещении) — ребро модели
    final ax = op.axis;
    if (op.usesBodies) {
      final pr = op.planeRef;
      return [
        ...op.bodies.where((b) => b.bodyIndex >= 0),
        if (pr != null && pr.startsWith('face:'))
          ...[_facePickFromRef(pr)].where((p) => p.bodyIndex >= 0),
        if (pr != null && pr.startsWith('body:'))
          ...[_bodyFromRef(pr)].where((p) => p.bodyIndex >= 0),
        for (final e in op.path)
          if (e.startsWith('edge:'))
            ...[_pickFromRef(e)].where((p) => p.bodyIndex >= 0),
        if (ax != null && ax.startsWith('edge:'))
          ...[_pickFromRef(ax)].where((p) => p.bodyIndex >= 0),
      ];
    }
    if (op.usesProfiles) {
      ModelPick? ref(String? r) {
        if (r == null) return null;
        final p = r.startsWith('face:')
            ? _facePickFromRef(r)
            : r.startsWith('edge:')
            ? _pickFromRef(r)
            : null;
        return p != null && p.bodyIndex >= 0 ? p : null;
      }

      return [
        for (final f in op.faceProfiles) ?ref(f),
        if (op.type == FeatureType.extrude && op.extent == 'to') ?ref(op.toRef),
        if (op.type == FeatureType.extrude) ?ref(op.directionRef),
        if (op.type == FeatureType.revolve) ?ref(ax),
        if (op.type == FeatureType.sweep)
          for (final e in op.path) ?ref(e),
      ];
    }
    return const [];
  }

  /// Кандидаты в ось вращения для выбора касанием в 3D: оси начала
  /// координат в плоскости чертежа и отрезки самого чертежа.
  List<PickLine> get axisCandidates {
    if (geoPick != null) {
      return geoKind == GeoKind.point ? _geoPoints() : const [];
    }
    final op = operation;
    if (op == null) return const [];
    final names = {for (final f in timeline.features) f.id: f.name};
    // опорные оси (feature:<id>) — для всех операций с осью
    final datums = [
      for (final d in scene?.datums ?? const <Datum>[])
        if (d.type == 2)
          PickLine(
            d.ref,
            names[d.featureId] ?? 'Ось ${d.featureId}',
            d.origin,
            [for (var i = 0; i < 3; i++) d.origin[i] + d.dir1[i]],
            infinite: true,
          ),
    ];
    if ((op.type == FeatureType.revolve || op.type == FeatureType.sweep) &&
        op.pickTarget == 'profiles')
      return const [];
    final specK = op.spec != null ? op.activePick?.kind : null;
    if (op.datum != null ||
        specK == FieldKind.axis ||
        specK == FieldKind.point) {
      // режимы опор и поля «ось»/«точка»: оси, опорные оси, отрезки
      // чертежей (ось или середина), вершины тел
      final wantAxis = op.datum != null
          ? op.datum!.slots.any((x) => x.$1 == DatumSlot.axis)
          : specK == FieldKind.axis;
      final wantPoint = op.datum != null
          ? op.datum!.slots.any((x) => x.$1 == DatumSlot.point)
          : specK == FieldKind.point;
      if (!wantAxis && !wantPoint) return const [];
      return [
        if (wantAxis) ...[
          const PickLine(
            'origin/x',
            'Ось X',
            [0, 0, 0],
            [1, 0, 0],
            infinite: true,
          ),
          const PickLine(
            'origin/y',
            'Ось Y',
            [0, 0, 0],
            [0, 1, 0],
            infinite: true,
          ),
          const PickLine(
            'origin/z',
            'Ось Z',
            [0, 0, 0],
            [0, 0, 1],
            infinite: true,
          ),
          ...datums,
        ],
        ..._sketchLines(),
        if (wantPoint) ..._vertexCandidates(),
      ];
    }
    if ((op.type == FeatureType.extrude && op.pickingDir) ||
        op.type == FeatureType.sweep ||
        op.type == FeatureType.patternPath) {
      // направление выдавливания или путь: оси и отрезки чертежей
      return [
        if (op.type == FeatureType.extrude) ...[
          const PickLine(
            'origin/x',
            'Ось X',
            [0, 0, 0],
            [1, 0, 0],
            infinite: true,
          ),
          const PickLine(
            'origin/y',
            'Ось Y',
            [0, 0, 0],
            [0, 1, 0],
            infinite: true,
          ),
          const PickLine(
            'origin/z',
            'Ось Z',
            [0, 0, 0],
            [0, 0, 1],
            infinite: true,
          ),
          ...datums,
        ],
        ..._sketchLines(
          exclude: op.type == FeatureType.sweep ? op.sketchId : 0,
        ),
      ];
    }
    if (op.usesAxisPick) {
      // поворот при перемещении, направление/ось массива: оси начала
      // координат, опорные оси, отрезки чертежей
      return [
        const PickLine(
          'origin/x',
          'Ось X',
          [0, 0, 0],
          [1, 0, 0],
          infinite: true,
        ),
        const PickLine(
          'origin/y',
          'Ось Y',
          [0, 0, 0],
          [0, 1, 0],
          infinite: true,
        ),
        const PickLine(
          'origin/z',
          'Ось Z',
          [0, 0, 0],
          [0, 0, 1],
          infinite: true,
        ),
        ...datums,
        ..._sketchLines(),
      ];
    }
    if (op.type != FeatureType.revolve) return const [];
    if (op.sketchId == 0) {
      // профили — грани тела: любые оси и отрезки (проверяет ядро)
      return [
        const PickLine(
          'origin/x',
          'Ось X',
          [0, 0, 0],
          [1, 0, 0],
          infinite: true,
        ),
        const PickLine(
          'origin/y',
          'Ось Y',
          [0, 0, 0],
          [0, 1, 0],
          infinite: true,
        ),
        const PickLine(
          'origin/z',
          'Ось Z',
          [0, 0, 0],
          [0, 0, 1],
          infinite: true,
        ),
        ...datums,
        ..._sketchLines(),
      ];
    }
    SketchPlane plane;
    try {
      plane = doc.sketchPlane(op.sketchId);
    } on CoreException {
      plane = SketchPlane.xy;
    }
    final out = <PickLine>[];
    final n = plane.normal;
    double dot(List<double> a, List<double> b) =>
        a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
    for (final (ref, label, v) in const [
      ('origin/x', 'Ось X', [1.0, 0.0, 0.0]),
      ('origin/y', 'Ось Y', [0.0, 1.0, 0.0]),
      ('origin/z', 'Ось Z', [0.0, 0.0, 1.0]),
    ]) {
      if (dot(n, v).abs() < 1e-6)
        out.add(PickLine(ref, label, const [0.0, 0.0, 0.0], v, infinite: true));
    }
    // опорные оси в плоскости контура
    for (final d in datums) {
      final dir = [for (var i = 0; i < 3; i++) d.b[i] - d.a[i]];
      final rel = [for (var i = 0; i < 3; i++) d.a[i] - plane.origin[i]];
      if (dot(n, dir).abs() < 1e-6 && dot(n, rel).abs() < 1e-6) out.add(d);
    }
    // отрезки этого и других чертежей, лежащие в плоскости контура
    for (final f in timeline.features) {
      if (f.type != FeatureType.sketch || f.hidden) continue;
      SketchPlane pl;
      try {
        pl = f.id == op.sketchId ? plane : doc.sketchPlane(f.id);
      } on CoreException {
        continue;
      }
      List<double> w(Vec2 p) {
        final o = pl.origin, x = pl.xDir, y = pl.yDir;
        return [for (var i = 0; i < 3; i++) o[i] + x[i] * p.x + y[i] * p.y];
      }

      try {
        for (final e in doc.sketchSnapshot(f.id).entities) {
          if ((e.type == SkEntityType.arc || e.type == SkEntityType.circle) &&
              !e.external &&
              f.id != op.sketchId) {
            // 0.12: ось дуги/окружности чертежа — через центр по нормали
            final a = w(e.p0);
            final pn = pl.normal;
            final rel = [for (var i = 0; i < 3; i++) a[i] - plane.origin[i]];
            if (dot(n, pn).abs() < 1e-6 && dot(n, rel).abs() < 1e-6) {
              out.add(
                PickLine(
                  'sketch:${f.id}/${e.id}',
                  'Ось дуги «${names[f.id] ?? f.id}»',
                  a,
                  [
                    for (var i = 0; i < 3; i++)
                      a[i] + pn[i] * math.max(e.radius, 1),
                  ],
                  infinite: true,
                ),
              );
            }
            continue;
          }
          if (e.type != SkEntityType.line || e.external) continue;
          final a = w(e.p0), b = w(e.p1);
          if (f.id != op.sketchId) {
            final rel = [for (var i = 0; i < 3; i++) a[i] - plane.origin[i]];
            final dir = [for (var i = 0; i < 3; i++) b[i] - a[i]];
            if (dot(n, rel).abs() > 1e-6 || dot(n, dir).abs() > 1e-6) continue;
          }
          final own = f.id == op.sketchId;
          out.add(
            PickLine(
              'sketch:${f.id}/${e.id}',
              own
                  ? (e.construction
                        ? 'Вспомогательный отрезок'
                        : 'Отрезок чертежа')
                  : 'Отрезок «${names[f.id] ?? f.id}»',
              a,
              b,
            ),
          );
        }
      } on CoreException {
        // без снимка — пропускаем
      }
    }
    return out;
  }

  /// Отрезки всех видимых чертежей в 3D (кроме [exclude]).
  Scene? _vxScene;
  List<PickLine> _vx = const [];

  /// Вершины тел как точки-кандидаты (0.15), кэш по сцене.
  List<PickLine> _vertexCandidates() {
    final sc = scene;
    if (sc == null) return const [];
    if (identical(sc, _vxScene)) return _vx;
    _vxScene = sc;
    try {
      return _vx = [
        for (final v in doc.bodyVertices())
          PickLine(v.ref, 'Вершина', v.p, v.p),
      ];
    } on CoreException {
      return _vx = const [];
    }
  }

  List<PickLine> _sketchLines({int exclude = 0}) {
    final names = {for (final f in timeline.features) f.id: f.name};
    final out = <PickLine>[];
    for (final f in timeline.features) {
      if (f.type != FeatureType.sketch || f.hidden || f.id == exclude) continue;
      try {
        final pl = doc.sketchPlane(f.id);
        List<double> w(Vec2 p) => [
          for (var i = 0; i < 3; i++)
            pl.origin[i] + pl.xDir[i] * p.x + pl.yDir[i] * p.y,
        ];
        for (final e in doc.sketchSnapshot(f.id).entities) {
          if (e.type != SkEntityType.line || e.external) continue;
          out.add(
            PickLine(
              'sketch:${f.id}/${e.id}',
              'Отрезок «${names[f.id] ?? f.id}»',
              w(e.p0),
              w(e.p1),
            ),
          );
        }
      } on CoreException {
        continue;
      }
    }
    return out;
  }

  /// Подпись направления выдавливания.
  String directionLabel(FeatureOp op) {
    final d = op.directionRef;
    if (d == null) return 'по нормали профиля';
    if (d.startsWith('edge:')) return 'вдоль ребра модели';
    if (d.startsWith('face:')) return 'по нормали грани';
    const origin = {
      'origin/x': 'Ось X',
      'origin/y': 'Ось Y',
      'origin/z': 'Ось Z',
    };
    if (origin[d] != null) return origin[d]!;
    final names = {for (final f in timeline.features) f.id: f.name};
    for (final x in scene?.datums ?? const <Datum>[]) {
      if (x.ref == d) return names[x.featureId] ?? d;
    }
    if (d.startsWith('sketch:')) return 'вдоль отрезка чертежа';
    for (final (r, l) in planeChoices) {
      if (r == d) return 'по нормали $l';
    }
    return d;
  }

  /// Подпись выбранной оси для панели.
  String axisLabel(FeatureOp op) {
    final ax = op.axis;
    if (ax == null) return 'не выбрана';
    if (ax.startsWith('edge:')) return 'ребро модели';
    if (ax.startsWith('face:')) return 'ось цилиндрической грани';
    for (final l in axisCandidates) {
      if (l.ref == ax) return l.label;
    }
    return ax;
  }

  void pickAxis(PickLine l) {
    if (geoPick != null) return _takeGeo(l.ref);
    if (_tryReplaceRef(l.ref)) return;
    final op = operation;
    if (op?.spec != null) {
      final f = op!.activePick;
      if (f != null &&
          (f.kind == FieldKind.axis ||
              f.kind == FieldKind.point ||
              f.kind == FieldKind.path))
        setSpecRef(f, l.ref);
      return;
    }
    if (op?.datum != null) {
      final a = op!.datum!.slots[op.datumSlot].$1;
      if (!fillDatum(
        l.ref,
        a == DatumSlot.point ? DatumSlot.point : DatumSlot.axis,
      )) {
        fillDatum(
          l.ref,
          a == DatumSlot.point ? DatumSlot.axis : DatumSlot.point,
        );
      }
      return;
    }
    _pickAxisOp(l);
  }

  void _pickAxisOp(PickLine l) => updateOperation((o) {
    if (o.type == FeatureType.extrude) {
      o.directionRef = l.ref;
      o.pickingDir = false;
    } else if (o.type == FeatureType.sweep ||
        o.type == FeatureType.patternPath) {
      o.path.contains(l.ref) ? o.path.remove(l.ref) : o.path.add(l.ref);
    } else {
      o.axis = l.ref;
    }
  });

  // --- выбор на модели для поля ввода ------------------------------------

  /// Поле ввода ждёт касаний модели; остальной выбор пока не работает.
  GeoPick? geoPick;

  /// Что берёт касание; запоминается между выборами.
  GeoKind geoKind = GeoKind.face;

  /// Начало и конец диапазона покраски: подсвечены, пока открыто окно.
  List<String> paintEnds = const [];

  bool get canGeoPick => mode == EditorMode.model && core.has3d;

  void startGeoPick(GeoPick p) {
    if (!canGeoPick) return;
    geoPick = p;
    message = null;
    notifyListeners();
  }

  void cancelGeoPick() {
    if (geoPick == null) return;
    geoPick = null;
    notifyListeners();
  }

  void setGeoKind(GeoKind k) {
    geoKind = k;
    notifyListeners();
  }

  void _takeGeo(String ref) {
    final g = geoPick!;
    if (g.refs.contains(ref)) return;
    g.refs.add(ref);
    message = null;
    if (g.refs.length >= g.need) {
      geoPick = null;
      g.onDone(g.refs);
    }
    notifyListeners();
  }

  /// Расстояние между двумя касаниями модели, мм, для поля [title].
  void measureFor(String title, ValueChanged<String> onValue) => startGeoPick(
    GeoPick(
      title: title,
      need: 2,
      onDone: (r) {
        try {
          final v = doc.distance(r[0], r[1]);
          onValue('${(v * 1000).round() / 1000}'.replaceFirst(RegExp(r'\.0$'), ''));
        } on CoreException catch (e) {
          message = e.message;
        }
      },
    ),
  );

  /// Высоты, между которыми лежит выбранное; null — точка, плоскость или
  /// уже нет на модели.
  (double, double)? refHeights(String ref) {
    final s = scene;
    if (s == null) return null;
    double? lo, hi;
    void add(double z) {
      if (lo == null || z < lo!) lo = z;
      if (hi == null || z > hi!) hi = z;
    }

    final p = ref.startsWith('body:')
        ? _bodyFromRef(ref)
        : ref.startsWith('face:')
        ? _facePickFromRef(ref)
        : ref.startsWith('edge:')
        ? _pickFromRef(ref)
        : null;
    if (p == null || p.bodyIndex < 0 || p.bodyIndex >= s.bodies.length) {
      return null;
    }
    final b = s.bodies[p.bodyIndex];
    if (p.kind == PickKind.edge) {
      for (final q in _pickPoints(s, p)) {
        add(q[2]);
      }
    } else {
      for (var t = 0; t < b.nTriangles; t++) {
        if (p.kind == PickKind.face && b.triFace[t] != p.index) continue;
        for (var k = 0; k < 3; k++) {
          add(b.positions[b.indices[t * 3 + k] * 3 + 2]);
        }
      }
    }
    return lo == null ? null : (lo!, hi!);
  }

  /// Подпись ссылки: «Грань, «Корпус»»; [of] — «грани «Корпус»».
  String geoLabel(String ref, {bool of = false}) {
    final (a, b) = switch (ref.split(':').first) {
      'face' => ('Грань', 'грани'),
      'edge' => ('Ребро', 'ребра'),
      'vertex' => ('Вершина', 'вершины'),
      'body' => ('Объект', 'объекта'),
      'feature' => ('', ''),
      _ => ('Начало координат', 'начала координат'),
    };
    final id = int.tryParse(
      RegExp(r'^\w+:(\d+)').firstMatch(ref)?.group(1) ?? '',
    );
    // у копий массива номер тела составной (см. ядро)
    final owner =
        (ref.startsWith('face:') ? faceFeature(ref) : null) ??
        (id != null && id >= 1 << 40 ? (id - (1 << 40)) ~/ 1024 : id);
    final f = timeline.features.where((x) => x.id == owner).firstOrNull;
    return '${of ? b : a}${f == null ? '' : ' «${f.name}»'}'.trim();
  }

  /// Точки для выбора: вершины тел, опорные точки, начало координат.
  List<PickLine> _geoPoints() => [
    // измерение понимает только точки тел
    if (geoPick!.need == 1) ...[
      const PickLine('origin', 'Начало координат', [0, 0, 0], [0, 0, 0]),
      for (final d in scene?.datums ?? const <Datum>[])
        if (d.type == 3 && !d.ref.startsWith('origin'))
          PickLine(d.ref, 'Точка', d.origin, d.origin),
    ],
    ..._vertexCandidates(),
  ];

  void pickInModel(ModelPick? p) {
    final g = geoPick;
    if (g != null) {
      final b = p == null || geoKind != GeoKind.object ? p : _bodyPick(p);
      if (b != null) _takeGeo(b.ref);
      return;
    }
    if (sectionPick != null && !inOperation) {
      if (sectionPick == SectionKind.face && p?.kind == PickKind.face) {
        _sectionByFace(p!);
        notifyListeners();
      }
      return;
    }
    if (p != null && _tryReplaceRef(p.ref)) return;
    final op = operation;
    // фильтры выделения действуют и в операции: выключенные рёбра или
    // грани касание не берёт (тела операция выбирает сама)
    if (op != null && p != null) {
      final off =
          (p.kind == PickKind.edge && modelFilter & ModelFilter.edges == 0) ||
          (p.kind == PickKind.face &&
              !op.usesBodies &&
              modelFilter & ModelFilter.faces == 0);
      if (off) return;
    }
    if (op != null && op.spec != null) {
      _pickSpec(op, p);
      return;
    }
    if (op != null && op.datum != null) {
      if (p == null || p.kind == PickKind.body) return;
      final m = op.datum!;
      final active = m.slots[op.datumSlot].$1;
      var ok = false;
      if (p.kind == PickKind.edge) {
        // ребро: прямое — ось, круговое — точка (центр); решает активный слот
        final kinds = active == DatumSlot.point
            ? [DatumSlot.point, DatumSlot.axis]
            : [DatumSlot.axis, DatumSlot.point];
        for (final k in kinds) {
          if (fillDatum(p.ref, k)) {
            ok = true;
            break;
          }
        }
      } else {
        final s = scene;
        var planar = false;
        try {
          planar = s != null && s.faceInfo(p.bodyIndex, p.index).planar;
        } on CoreException {
          planar = false;
        }
        ok = fillDatum(p.ref, planar ? DatumSlot.plane : DatumSlot.curvedFace);
      }
      if (!ok) {
        message = 'Нужно: ${m.slots[op.datumSlot].$2.toLowerCase()}';
        notifyListeners();
      }
      return;
    }
    if (op != null) {
      if (op.usesProfiles) {
        if (p == null || p.kind == PickKind.body) return;
        final s = scene;
        bool planar() {
          try {
            return s != null &&
                p.kind == PickKind.face &&
                s.faceInfo(p.bodyIndex, p.index).planar;
          } on CoreException {
            return false;
          }
        }

        // направление выдавливания: ребро, грань (нормаль)
        if (op.type == FeatureType.extrude && op.pickingDir) {
          if (p.kind == PickKind.face && !planar()) {
            message =
                'Направление — прямое ребро, линия, ось или плоская грань';
            notifyListeners();
            return;
          }
          updateOperation((o) {
            o.directionRef = p.ref;
            o.pickingDir = false;
          });
          return;
        }
        // «до объекта»: плоская грань или кромка (вершина, центр окружности)
        if (op.type == FeatureType.extrude &&
            op.extent == 'to' &&
            op.pickTarget == 'to') {
          if (p.kind == PickKind.face && !planar()) {
            message = 'Выдавливание «до» — плоская грань, параллельная чертежу';
            notifyListeners();
            return;
          }
          updateOperation((o) {
            o.toRef = p.ref;
            o.pickTarget = 'profiles';
          });
          return;
        }
        if (p.kind == PickKind.edge) {
          if (op.type == FeatureType.revolve) {
            updateOperation((o) {
              o.axis = p.ref; // прямое ребро или дуга
              o.pickTarget = 'axis';
            });
          } else if (op.type == FeatureType.sweep) {
            updateOperation((o) {
              o.path.contains(p.ref) ? o.path.remove(p.ref) : o.path.add(p.ref);
              o.pickTarget = 'path';
            });
          }
          return;
        }
        // грань: плоская — профиль (0.12), цилиндрическая — ось вращения
        if (planar() && op.pickTarget == 'profiles') {
          toggleOperationProfile(p.ref);
          return;
        }
        if (planar() && op.pickTarget == 'path') {
          message = 'Сейчас выбирается путь. Нажмите «Контур», чтобы выбрать области и грани';
          notifyListeners();
          return;
        }
        if (op.type == FeatureType.revolve && s != null) {
          final t = _faceType(s, p);
          if (t.contains('cyl') ||
              t.contains('con') ||
              t.contains('sph') ||
              t.contains('tor')) {
            updateOperation((o) => o.axis = p.ref);
            return;
          }
        }
        message = 'Профиль — плоская грань тела';
        notifyListeners();
        return;
      }
      if (op.usesBodies) {
        if (p == null) return;
        if (p.kind == PickKind.edge) {
          // ребро при перемещении и массиве — ось / направление; путь
          if (op.usesAxisPick) updateOperation((o) => o.axis = p.ref);
          if (op.type == FeatureType.patternPath) {
            updateOperation(
              (o) => o.path.contains(p.ref)
                  ? o.path.remove(p.ref)
                  : o.path.add(p.ref),
            );
          }
          return;
        }
        if (op.usesPlaneRef && op.pickingPlane && p.kind == PickKind.face) {
          final s = editScene ?? scene;
          var planar = false;
          try {
            planar = s != null && s.faceInfo(p.bodyIndex, p.index).planar;
          } on CoreException {
            planar = false;
          }
          final other = op.bodies.every((b) => b.bodyId != p.bodyId);
          if (planar) {
            updateOperation((o) {
              o.planeRef = p.ref;
              o.pickingPlane = false;
              o.featureProblem = null;
            });
          } else if (op.type == FeatureType.splitBody && other && s != null) {
            // разделение другим телом
            updateOperation((o) {
              o.planeRef = s.bodyRef(p.bodyIndex);
              o.pickingPlane = false;
              o.featureProblem = null;
            });
          } else {
            message = op.type == FeatureType.splitBody
                ? 'Режущий инструмент — плоская грань, плоскость или другое тело'
                : 'Зеркало — относительно плоской грани или плоскости';
            notifyListeners();
          }
          return;
        }
        final b = _bodyPick(p);
        if (b == null) return;
        if (op.type == FeatureType.splitBody) {
          updateOperation((o) {
            o.bodies
              ..clear()
              ..add(b);
            o.pickingPlane = o.planeRef == null;
            o.featureProblem = null;
          });
          return;
        }
        updateOperation((o) {
          if (o.bodies.contains(b)) {
            o.bodies.remove(b);
          } else {
            o.bodies.add(b); // у булевой первое касание — цель
          }
          o.featureProblem = null;
        });
        return;
      }
      if (op.usesTarget) {
        if (p == null) return;
        if (p.kind == PickKind.face) {
          final s = scene;
          final t = s == null ? '' : _faceType(s, p);
          if (op.type == FeatureType.point ||
              !(t.contains('cyl') ||
                  t.contains('con') ||
                  t.contains('sph') ||
                  t.contains('tor'))) {
            message = op.type == FeatureType.point
                ? 'Точка — в центре круговой кромки: коснитесь ребра'
                : 'Ось — по прямому или круговому ребру либо цилиндрической грани';
            notifyListeners();
            return;
          }
        }
        updateOperation((o) {
          o.target = p;
          o.featureProblem = null;
        });
        return;
      }
      if (op.usesFace) {
        if (p == null || p.kind != PickKind.face) return;
        final s = scene;
        try {
          if (s != null && !s.faceInfo(p.bodyIndex, p.index).planar) {
            message = 'Плоскость строится от плоской грани';
            notifyListeners();
            return;
          }
        } on CoreException {
          return;
        }
        updateOperation((o) {
          o.face = p;
          o.featureProblem = null;
        });
        return;
      }
      if (!op.usesEdges || p == null) return;
      if (p.kind == PickKind.face) {
        // грань → все её рёбра
        _applyEdgeSet(faceEdges(p));
        return;
      }
      if (p.kind != PickKind.edge) return;
      updateOperation((o) {
        final has = o.edges.contains(p);
        switch (opSelectMode) {
          case SelectMode.replace:
            o.edges
              ..clear()
              ..add(p);
          case SelectMode.add:
            if (!has) o.edges.add(p);
          case SelectMode.subtract:
            o.edges.remove(p);
          case SelectMode.intersect:
            o.edges.retainWhere((e) => e == p);
          case SelectMode.xor:
            has ? o.edges.remove(p) : o.edges.add(p);
        }
        o.featureProblem = null;
      });
      return;
    }
    if (measuring) {
      // измерение: последние два касания (рёбра и грани)
      if (p == null) {
        modelPicks = [];
      } else if (modelPicks.contains(p)) {
        modelPicks = [...modelPicks]..remove(p);
      } else {
        modelPicks = [...modelPicks.where((x) => x.kind != PickKind.body), p];
        if (modelPicks.length > 2)
          modelPicks = modelPicks.sublist(modelPicks.length - 2);
      }
      notifyListeners();
      return;
    }
    // фильтр «тела»: касание по поверхности выбирает тело целиком
    var pk = p;
    if (pk != null &&
        pk.kind == PickKind.face &&
        modelFilter & ModelFilter.bodies != 0) {
      final sc = scene;
      final ref =
          sc != null && pk.bodyIndex >= 0 && pk.bodyIndex < sc.bodies.length
          ? sc.bodyRef(pk.bodyIndex)
          : '';
      pk = ModelPick(
        PickKind.body,
        pk.bodyId,
        pk.bodyIndex,
        -1,
        ref.isEmpty ? 'body:${pk.bodyId}' : ref,
      );
    }
    if (pk == null) {
      modelPicks = [];
      sketchPicks = [];
    } else {
      // режимы сложения выделений, как в чертеже (панель фильтров)
      final has = modelPicks.contains(pk);
      modelPicks = switch (modelSelectMode) {
        SelectMode.replace => [pk],
        SelectMode.add => has ? modelPicks : [...modelPicks, pk],
        SelectMode.subtract => [...modelPicks]..remove(pk),
        SelectMode.intersect => has ? [pk] : const [],
        SelectMode.xor =>
          has ? ([...modelPicks]..remove(pk)) : [...modelPicks, pk],
      };
    }
    notifyListeners();
  }

  /// Режим сложения выделений в 3D (без операции). По умолчанию касание
  /// включает и выключает (XOR) — как было.
  SelectMode modelSelectMode = SelectMode.xor;

  void setModelSelectMode(SelectMode m) {
    modelSelectMode = m;
    notifyListeners();
  }

  /// Выбранная плоская грань, на которой можно начать чертёж.
  ModelPick? get pickedPlanarFace {
    final f = modelPicks.where((p) => p.kind == PickKind.face).firstOrNull;
    final s = scene;
    if (f == null || s == null || f.bodyIndex >= s.bodies.length) return null;
    try {
      return s.faceInfo(f.bodyIndex, f.index).planar ? f : null;
    } on CoreException {
      return null;
    }
  }

  /// Область [profile] чертежа [sketchId] — в контур операции или из него.
  /// Область другого чертежа переводит операцию на этот чертёж.
  void pickOperationRegion(int sketchId, String profile) {
    final op = operation;
    if (op == null || !op.usesProfiles) return;
    if (op.sketchId == sketchId) {
      toggleOperationProfile(profile);
      return;
    }
    updateOperation((o) {
      o.sketchId = sketchId;
      o.profiles
        ..removeWhere((x) => !x.startsWith('face:'))
        ..add(profile);
      o.featureProblem = null;
    });
  }

  (int, int, Scene?, int) _regionsKey = (-1, 0, null, 0);
  List<(FeatureInfo, List<SkProfile>)> _regions = const [];

  /// Видимые чертежи модели и их замкнутые области (списки в окне
  /// операции); чертежи с выбранными областями — и скрытые. Пересчитывается при смене ревизии документа.
  List<(FeatureInfo, List<SkProfile>)> get sketchRegions {
    final taken = operation?.areaSketches ?? const <int>{};
    final key = (
      timeline.revision,
      operation?.editingFeature ?? 0,
      scene,
      Object.hashAllUnordered(taken),
    );
    if (key == _regionsKey) return _regions;
    final shown = {
      for (final w in scene?.sketches ?? const <SketchWire>[]) w.featureId,
    };
    final out = <(FeatureInfo, List<SkProfile>)>[];
    final editing = operation?.editingFeature ?? 0;
    for (final f in timeline.features) {
      if (editing != 0 && f.id == editing)
        break; // правка: только чертежи до операции
      if (f.type != FeatureType.sketch || f.suppressed) continue;
      if (!taken.contains(f.id) &&
          (f.hidden || shown.isNotEmpty && !shown.contains(f.id))) {
        continue;
      }
      try {
        out.add((f, regionsOf(f.id)));
      } on CoreException {
        continue;
      }
    }
    _regionsKey = key;
    return _regions = out;
  }

  // ---------------------------------------------------------------------
  // Стрелки операций на модели
  // ---------------------------------------------------------------------

  double? _evalNum(String expr, ValueDim dim) {
    try {
      return doc.evalExpr(expr, expected: dim).value;
    } on CoreException {
      return null;
    }
  }

  String _fmtLen(double v) => '${(v * 100).round() / 100} mm';
  String _fmtAng(double v) => '${(v * 180 / math.pi * 10).round() / 10} deg';

  PickLine? _axisLine(String? ref) {
    if (ref == null) return null;
    const std = {
      'origin/x': PickLine('origin/x', 'X', [0, 0, 0], [1, 0, 0]),
      'origin/y': PickLine('origin/y', 'Y', [0, 0, 0], [0, 1, 0]),
      'origin/z': PickLine('origin/z', 'Z', [0, 0, 0], [0, 0, 1]),
    };
    if (std[ref] != null) return std[ref];
    for (final d in scene?.datums ?? const <Datum>[]) {
      if (d.ref == ref)
        return PickLine(d.ref, '', d.origin, [
          for (var i = 0; i < 3; i++) d.origin[i] + d.dir1[i],
        ]);
    }
    return _sketchLines().where((l) => l.ref == ref).firstOrNull;
  }

  /// Центр выбранных областей чертежа операции в мире и плоскость чертежа.
  (List<double>, SketchPlane)? _profileCenter(FeatureOp op) {
    if (op.sketchId == 0) return null;
    try {
      final pl = doc.sketchPlane(op.sketchId);
      final ids = regionIds(op.sketchId, op.profiles);
      final profs = regionsOf(
        op.sketchId,
      ).where((p) => ids.contains(p.id)).toList();
      if (profs.isEmpty) return null;
      var sx = 0.0, sy = 0.0, n = 0;
      for (final p in profs) {
        for (final q in p.outer) {
          sx += q.x;
          sy += q.y;
          n++;
        }
      }
      if (n == 0) return null;
      final cx = sx / n, cy = sy / n;
      return (
        [
          for (var i = 0; i < 3; i++)
            pl.origin[i] + pl.xDir[i] * cx + pl.yDir[i] * cy,
        ],
        pl,
      );
    } on CoreException {
      return null;
    }
  }

  /// Стрелки текущей операции: тянут — меняется параметр.
  List<OpHandle> get opHandles {
    final op = operation;
    if (op == null || mode != EditorMode.model) return const [];
    final base = editScene ?? scene;
    switch (op.type) {
      case FeatureType.extrude
          when op.extent == 'distance' && op.directionRef == null:
        final pc = _profileCenter(op);
        final v = _evalNum(op.distance, ValueDim.length);
        if (pc == null || v == null) return const [];
        final n = op.flip ? OpHandle.scale(pc.$2.normal, -1) : pc.$2.normal;
        return [
          OpHandle(
            id: 'distance',
            kind: HandleKind.linear,
            origin: pc.$1,
            dir: OpHandle.unit(n),
            value: v,
            label: 'Расстояние',
          ),
        ];
      case FeatureType.revolve when op.angleType == 'angle':
        final pc = _profileCenter(op);
        final ax = _axisLine(op.axis);
        final v = _evalNum(op.distance, ValueDim.angle);
        if (pc == null || ax == null || v == null) return const [];
        var d = OpHandle.unit(OpHandle.sub(ax.b, ax.a));
        if (op.reverse) d = OpHandle.scale(d, -1);
        final rel = OpHandle.sub(pc.$1, ax.a);
        final foot = OpHandle.add(
          ax.a,
          OpHandle.scale(d, OpHandle.dot(rel, d)),
        );
        final r = OpHandle.sub(pc.$1, foot);
        final rl = math.sqrt(OpHandle.dot(r, r));
        if (rl < 1e-6) return const [];
        return [
          OpHandle(
            id: 'angle',
            kind: HandleKind.rotary,
            origin: foot,
            dir: d,
            ref: OpHandle.scale(r, 1 / rl),
            radius: rl,
            value: v,
            min: 0,
            max: 2 * math.pi,
            label: 'Угол',
          ),
        ];
      case FeatureType.fillet || FeatureType.chamfer:
        final e = op.edges.firstOrNull;
        final v = _evalNum(op.distance, ValueDim.length);
        if (e == null ||
            base == null ||
            v == null ||
            e.bodyIndex >= base.bodies.length)
          return const [];
        final pts = _pickPoints(base, e);
        if (pts.length < 2) return const [];
        final mid = pts[pts.length ~/ 2 - (pts.length ~/ 2) % 2];
        final mid2 = pts[pts.length ~/ 2 - (pts.length ~/ 2) % 2 + 1];
        final m = [for (var i = 0; i < 3; i++) (mid[i] + mid2[i]) / 2];
        final along = OpHandle.unit(OpHandle.sub(mid2, mid));
        final b = base.bodies[e.bodyIndex];
        final c = [
          for (var i = 0; i < 3; i++) (b.bboxMin[i] + b.bboxMax[i]) / 2,
        ];
        var out = OpHandle.sub(m, c);
        out = OpHandle.sub(
          out,
          OpHandle.scale(along, OpHandle.dot(out, along)),
        );
        final dir = OpHandle.dot(out, out) < 1e-9
            ? OpHandle.perp(along)
            : OpHandle.unit(out);
        return [
          OpHandle(
            id: 'distance',
            kind: HandleKind.linear,
            origin: m,
            dir: dir,
            value: v,
            min: 0.01,
            label: 'Размер',
          ),
        ];
      case FeatureType.moveBody when op.bodies.isNotEmpty && base != null:
        var mn = [double.infinity, double.infinity, double.infinity];
        var mx = [-double.infinity, -double.infinity, -double.infinity];
        for (final p in op.bodies) {
          if (p.bodyIndex >= base.bodies.length) continue;
          final b = base.bodies[p.bodyIndex];
          for (var i = 0; i < 3; i++) {
            mn[i] = math.min(mn[i], b.bboxMin[i]);
            mx[i] = math.max(mx[i], b.bboxMax[i]);
          }
        }
        if (mn[0] == double.infinity) return const [];
        final c = [for (var i = 0; i < 3; i++) (mn[i] + mx[i]) / 2];
        const axes = [
          ('x', [1.0, 0.0, 0.0], HandleColors.x),
          ('y', [0.0, 1.0, 0.0], HandleColors.y),
          ('z', [0.0, 0.0, 1.0], HandleColors.z),
        ];
        // поворот: дуга вокруг выбранной оси через центр тел
        OpHandle? rot;
        final ax = _axisLine(op.axis);
        final av = op.axis == null
            ? null
            : _evalNum(op.rotAngle, ValueDim.angle);
        if (ax != null && av != null) {
          final d = OpHandle.unit(OpHandle.sub(ax.b, ax.a));
          final rel = OpHandle.sub(c, ax.a);
          final foot = OpHandle.add(
            ax.a,
            OpHandle.scale(d, OpHandle.dot(rel, d)),
          );
          var r = OpHandle.sub(c, foot);
          var rl = math.sqrt(OpHandle.dot(r, r));
          final diag = math.sqrt(
            [for (var i = 0; i < 3; i++) (mx[i] - mn[i]) * (mx[i] - mn[i])]
                .reduce((a, b) => a + b),
          );
          if (rl < 1e-6) {
            r = OpHandle.perp(d);
            rl = 1;
          }
          rot = OpHandle(
            id: 'rotate',
            kind: HandleKind.rotary,
            origin: foot,
            dir: d,
            ref: OpHandle.scale(r, 1 / rl),
            radius: math.max(rl, diag * 0.6).clamp(5.0, 1e6).toDouble(),
            value: av,
            label: 'Угол',
          );
        }
        return [
          if (!op.rotateOnly)
            for (final (i, (name, d, col)) in axes.indexed)
              if (_evalNum(op.translate[i], ValueDim.length) case final v?)
                OpHandle(
                  id: 'move.$i',
                  kind: HandleKind.linear,
                  origin: c,
                  dir: d,
                  value: v,
                  color: col,
                  label: name.toUpperCase(),
                ),
          ?rot,
        ];
      case FeatureType.plane
          when op.face != null && base != null && op.datum == null:
        final f = op.face!;
        final v = _evalNum(op.distance, ValueDim.length);
        if (v == null || f.bodyIndex >= base.bodies.length) return const [];
        try {
          final info = base.faceInfo(f.bodyIndex, f.index);
          if (info.origin == null || info.normal == null) return const [];
          return [
            OpHandle(
              id: 'distance',
              kind: HandleKind.linear,
              origin: info.origin!,
              dir: OpHandle.unit(info.normal!),
              value: v,
              label: 'Смещение',
            ),
          ];
        } on CoreException {
          return const [];
        }
      case FeatureType.light:
        final l = operationLight, f = l?.place;
        if (l == null || f == null) return const [];
        return [
          for (final (key, label, dir, col) in [
            ('x', 'X', f.x, HandleColors.x),
            ('y', 'Y', f.y, HandleColors.y),
            ('height', 'Высота', f.normal, HandleColors.z),
          ])
            if (_evalNum('${op.values[key]}', ValueDim.length) case final v?)
              OpHandle(
                id: 'light.$key',
                kind: HandleKind.linear,
                origin: OpHandle.sub(l.position, OpHandle.scale(dir, v)),
                dir: dir,
                value: v,
                color: col,
                label: label,
              ),
        ];
      default:
        return const [];
    }
  }

  /// Есть включённый источник света (и в предпросмотре).
  bool get hasLight => scene?.lights.any((l) => l.on) ?? false;

  /// Источник света, который ставит или правит текущая операция (0 — новый).
  SceneLight? get operationLight {
    final op = operation;
    if (op?.type != FeatureType.light) return null;
    return scene?.lights.where((l) => l.id == op!.editingFeature).firstOrNull;
  }

  /// Источник, выделенный в 3D: правится или выбран в истории.
  int? get selectedLight => operation == null
      ? scene?.lights.where((l) => l.id == selectedFeature).firstOrNull?.id
      : operationLight?.id ?? _lightOfOperation;

  /// Источник, выбранный в поле операции («Вырез тенью»).
  int? get _lightOfOperation {
    final op = operation;
    final f = op?.spec?.fields.where((f) => f.lights).firstOrNull;
    final r = f == null ? null : op!.values[f.key];
    return scene?.lights.where((l) => 'feature:${l.id}' == r).firstOrNull?.id;
  }

  /// Касание источника света в 3D, когда операция ждёт его.
  void pickLight(int id) {
    final f = operation?.activePick;
    if (f != null && f.lights) setSpecRef(f, 'feature:$id');
  }

  /// Двойное касание по источнику в 3D — его окно.
  void openLight(int id) {
    final f = timeline.features.where((x) => x.id == id).firstOrNull;
    if (f != null) editFeature(f);
  }

  DateTime _handlePreviewAt = DateTime(0);

  /// Стрелку потянули: значение в параметр операции. Пока тянут —
  /// предпросмотр не чаще раза в 80 мс, на отпускании — сразу.
  // --- разрез: вид изнутри, модель не меняется ---

  /// Включённый разрез; null — модель целая.
  SectionState? section;

  /// Ждём касания: плоской грани или линии чертежа.
  SectionKind? sectionPick;

  /// Разрез двигают прямо сейчас.
  bool sectionMoving = false;

  final _cutScenes = <SectionScene>[];

  /// [s] с учётом разреза — только для показа и выбора на экране.
  Scene? sectioned(Scene? s) {
    final cut = section?.cut;
    if (s == null || cut == null) {
      if (cut == null) _cutScenes.clear();
      return s;
    }
    for (final k in _cutScenes) {
      if (identical(k.source, s) && k.cut == cut) return k;
    }
    // сцена и сцена «до операции»: больше двух сразу не показываем
    if (_cutScenes.length > 1) _cutScenes.removeAt(0);
    final k = SectionScene(s, cut);
    _cutScenes.add(k);
    return k;
  }

  /// Включить разрез; [view] — направление на зрителя: снимается ближняя к
  /// нему половина. Для грани и пути, если ничего не выбрано, ждём касания.
  void startSection(SectionKind kind, {List<double>? view}) {
    final s = scene;
    if (s == null || mode != EditorMode.model) return;
    _sectionView = view;
    sectionPick = null;
    switch (kind) {
      case SectionKind.x || SectionKind.y || SectionKind.z:
        final n = [0.0, 0.0, 0.0]..[kind.index] = 1;
        final (lo, hi) = SectionState.boundsOf(s);
        final i = kind.index;
        section = SectionState(
          kind,
          SectionCut.plane(const [0, 0, 0], n),
          offset: _tenth((lo[i] + hi[i]) / 2),
          flip: view != null && view[i] < -1e-6,
        );
      case SectionKind.face:
        final p = modelPicks.where((p) => p.kind == PickKind.face).firstOrNull;
        if (p == null || !_sectionByFace(p)) sectionPick = kind;
      case SectionKind.path:
        final p = sketchPicks.where((p) => p.entity != null).firstOrNull;
        if (p == null || !_sectionByCurve(p)) sectionPick = kind;
    }
    notifyListeners();
  }

  List<double>? _sectionView;

  static double _tenth(double v) => (v * 10).round() / 10;

  void stopSection() {
    section = null;
    sectionPick = null;
    sectionMoving = false;
    _cutScenes.clear();
    notifyListeners();
  }

  bool _sectionByFace(ModelPick p) {
    final s = scene;
    if (s == null) return false;
    FaceInfo? f;
    try {
      f = s.faceInfo(p.bodyIndex, p.index);
    } on CoreException {
      f = null;
    }
    final o = f?.origin, n = f?.normal;
    if (f == null || !f.planar || o == null || n == null) {
      showNotice('Нужна плоская грань');
      return false;
    }
    final st = SectionState(SectionKind.face, SectionCut.plane(o, n));
    // на самой грани снимать нечего: начинаем с середины модели под ней
    final (lo, hi) = st.range(s);
    section = st.copyWith(offset: _tenth(lo < -1e-3 ? lo / 2 : hi / 2));
    sectionPick = null;
    return true;
  }

  bool _sectionByCurve(SketchPick p) {
    final base = _curveCut(p.sketchId, p.entity!);
    if (base == null) {
      showNotice('По этой линии разрезать нельзя');
      return false;
    }
    final v = _sectionView;
    final st = SectionState(
      SectionKind.path,
      base,
      sketchId: p.sketchId,
      curveId: p.entity!,
    );
    section = st.copyWith(
      // замкнутый путь снимает то, что внутри
      flip: !base.closed && v != null && OpHandle.dot(st.dir, v) < -1e-6,
    );
    sectionPick = null;
    return true;
  }

  SectionCut? _curveCut(int sketchId, int curveId) {
    final sk = sketches3d.where((s) => s.sketchId == sketchId).firstOrNull;
    if (sk == null) return null;
    try {
      final pl = doc.sketchPlane(sketchId);
      final path = sectionPath(
        [for (final c in sk.curves) (id: c.id, pts: c.pts)],
        curveId,
        pl,
      );
      if (path == null) return null;
      final cut = SectionCut(
        origin: pl.origin,
        u: pl.xDir,
        v: pl.yDir,
        path: path.$1,
        closed: path.$2,
      );
      return cut.valid ? cut : null;
    } on CoreException {
      return null;
    }
  }

  /// Чертёж поправили — разрез идёт за линией. Чертёж скрыт или линии
  /// больше нет — остаётся прежний путь.
  void _followSection() {
    final st = section;
    if (st == null || st.kind != SectionKind.path) return;
    final base = _curveCut(st.sketchId, st.curveId);
    if (base != null) section = st.copyWith(base: base);
  }

  void setSectionOffset(double v, {bool moving = false}) {
    final st = section;
    if (st == null || !v.isFinite) return;
    section = st.copyWith(offset: v);
    sectionMoving = moving;
    notifyListeners();
  }

  void flipSection() {
    final st = section;
    if (st == null) return;
    section = st.copyWith(flip: !st.flip);
    notifyListeners();
  }

  /// Стрелка разреза; во время операции место занимают её стрелки.
  List<OpHandle> get sectionHandles {
    final s = scene, st = section;
    if (s == null || st == null || inOperation || sectionPick != null) {
      return const [];
    }
    return [st.handle(s)];
  }

  void dragHandle(OpHandle h, double v, bool done) {
    if (h.id == 'section') {
      setSectionOffset((v * 1000).round() / 1000, moving: !done);
      return;
    }
    final op = operation;
    if (op == null) return;
    void apply(FeatureOp o) {
      if (h.id == 'distance') {
        o.distance = _fmtLen(v);
      } else if (h.id == 'angle') {
        o.distance = _fmtAng(v);
      } else if (h.id == 'rotate') {
        o.rotAngle = _fmtAng(v);
      } else if (h.id.startsWith('move.')) {
        o.translate[int.parse(h.id.substring(5))] = _fmtLen(v);
      } else if (h.id.startsWith('light.')) {
        o.values[h.id.substring(6)] = _fmtLen(v);
      }
    }

    final now = DateTime.now();
    if (done ||
        now.difference(_handlePreviewAt) > const Duration(milliseconds: 80)) {
      _handlePreviewAt = now;
      updateOperation(apply);
    } else {
      apply(op);
      notifyListeners();
    }
  }

  /// Привязка протяжки поля значения к модели: значения, при которых
  /// стрелка [id] проходит через вершину тела (для «прилипания»).
  List<double> handleSnapValues(String id) {
    final h = opHandles.where((x) => x.id == id).firstOrNull;
    final base = editScene ?? scene;
    if (h == null || base == null) return const [];
    final out = <double>{};
    for (final b in base.bodies) {
      if (b.flags & (BodyFlags.preview | BodyFlags.previewCut) != 0) continue;
      final e = b.edgePositions;
      for (var i = 0; i + 2 < e.length; i += 3) {
        final v = h.valueOf([e[i], e[i + 1], e[i + 2]], near: h.value);
        if (h.min != null && v < h.min!) continue;
        out.add((v * 1000).round() / 1000);
      }
    }
    return out.toList()..sort();
  }

  void toggleOperationProfile(String id) => updateOperation((op) {
    final l = op.profiles.toList();
    toggleRegion(l, op.sketchId, id);
    op.profiles
      ..clear()
      ..addAll(l);
  });

  /// Включить или выключить область [id] среди ссылок контура [refs]. Вся
  /// картинка заменяет свои отдельные области, а без одной области
  /// берётся по областям.
  void toggleRegion(List<String> refs, int sketchId, String id) {
    if (id.contains('/picture:')) {
      final on = refs.contains(id);
      final own = regionIds(sketchId, {id});
      refs.removeWhere(own.contains);
      on ? refs.remove(id) : refs.add(id);
      return;
    }
    for (final r in refs.where((r) => r.contains('/picture:')).toList()) {
      final own = regionIds(sketchId, {r});
      if (!own.contains(id)) continue;
      refs
        ..remove(r)
        ..addAll(own.where((x) => x != id));
      return;
    }
    refs.contains(id) ? refs.remove(id) : refs.add(id);
  }

  // ---------------------------------------------------------------------
  // Картинки (0.35)
  // ---------------------------------------------------------------------

  /// Исходники картинок проекта и фото для показа.
  late final PictureStore pictures = PictureStore(core, () => doc, () {
    if (!_disposed) notifyListeners();
  });

  /// Картинки открытого чертежа.
  List<SketchPicture> sketchPictures = const [];

  /// Картинка, к которой относится выделение.
  SketchPicture? get selectedPicture => selection.isEmpty
      ? null
      : sketchPictures.where((p) => selection.any(p.ids.contains)).firstOrNull;

  /// Контуры картинки — в открытый чертёж ([replace] — вместо прежних).
  bool putPicture(
    CorePicture picture,
    Map<String, Object?> options, {
    int replace = 0,
  }) {
    final s = session;
    if (s == null) return false;
    final id = _guard(() {
      final id = s.setPicture(picture, options, replace: replace);
      pictures.commit('${options['source']}');
      return id;
    });
    if (id == null) return false;
    // линии картинки стоят на месте сами: выделение для них не нужно
    selection.clear();
    notifyListeners();
    return true;
  }

  void unlinkSelectedPicture() {
    final p = selectedPicture, s = session;
    if (p == null || s == null) return;
    _guard(() => s.unlinkPicture(p.id));
  }

  /// Поставить фото на плоскость: дальше — панель операции.
  void startImage(PictureFile f, double aspect) {
    pictures.add(f);
    final face = pickedPlanarFace;
    startSpec(
      OpSpec.of(FeatureType.image)!,
      preset: {
        'source': f.source,
        'aspect': aspect,
        'plane': face?.ref ?? 'origin/xy',
      },
    );
  }

  String _imagesKey = '';
  List<PlacedImage> _images = const [];

  /// Фото на плоскостях, вместе с тем, которое сейчас ставят.
  List<PlacedImage> get placedImages {
    final op = operation?.type == FeatureType.image ? operation : null;
    if (op == null &&
        !timeline.features.any((f) => f.type == FeatureType.image)) {
      return const [];
    }
    final params = op?.toParams();
    final key =
        '${timeline.revision}|${identityHashCode(scene)}|'
        '${op?.editingFeature}|${params == null ? '' : jsonEncode(params)}';
    if (key == _imagesKey) return _images;
    try {
      _images = doc.images(params: params, feature: op?.editingFeature ?? 0);
      _imagesKey = key;
    } on CoreException {
      // недописанное число: пока видно прежнее положение
    }
    return _images;
  }

  /// Фото, лежащие в плоскости открытого чертежа, в его осях.
  List<SheetImage> get sheetImages {
    final s = session;
    if (s == null) return const [];
    final placed = placedImages;
    if (placed.isEmpty) return const [];
    final SketchPlane pl;
    try {
      pl = doc.sketchPlane(s.featureId);
    } on CoreException {
      return const [];
    }
    double dot(List<double> a, List<double> b) =>
        a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
    final x = pl.xDir, y = pl.yDir;
    final n = [
      x[1] * y[2] - x[2] * y[1],
      x[2] * y[0] - x[0] * y[2],
      x[0] * y[1] - x[1] * y[0],
    ];
    final out = <SheetImage>[];
    for (final im in placed) {
      final d = [for (var i = 0; i < 3; i++) im.o[i] - pl.origin[i]];
      if (dot(d, n).abs() > 1e-3 ||
          dot(im.x, n).abs() > 1e-4 ||
          dot(im.y, n).abs() > 1e-4) {
        continue;
      }
      final pic = pictures.image(im.source);
      if (pic == null) continue;
      out.add((
        image: pic,
        center: Vec2(dot(d, x), dot(d, y)),
        x: Vec2(dot(im.x, x), dot(im.x, y)),
        y: Vec2(dot(im.y, x), dot(im.y, y)),
        width: im.width,
        height: im.height,
        opacity: im.opacity,
      ));
    }
    return out;
  }

  final _regionCache = <int, List<SkProfile>>{};
  Object? _regionCacheKey;

  /// Области чертежа; у картинки их сотни, поэтому с кэшем по истории.
  List<SkProfile> regionsOf(int sketchId) {
    final key = (timeline.revision, scene);
    if (key != _regionCacheKey) {
      _regionCacheKey = key;
      _regionCache.clear();
    }
    return _regionCache[sketchId] ??= doc.sketchProfiles(sketchId);
  }

  static String pictureRef(int sketchId, int picture) =>
      'sketch:$sketchId/picture:$picture';

  /// Ссылки контура → области: «вся картинка» — все области её материала.
  Set<String> regionIds(int sketchId, Set<String> refs) {
    if (!refs.any((r) => r.contains('/picture:'))) return refs;
    final out = <String>{};
    for (final r in refs) {
      final m = RegExp(r'^sketch:(\d+)/picture:(\d+)$').firstMatch(r);
      if (m == null) {
        out.add(r);
        continue;
      }
      final pic = int.parse(m[2]!);
      try {
        out.addAll([
          for (final p in regionsOf(int.parse(m[1]!)))
            if (p.picture == pic && p.material) p.id,
        ]);
      } on CoreException {
        // чертежа уже нет
      }
    }
    return out;
  }

  /// Контур по умолчанию: картинки целиком (без их дыр) и все остальные
  /// области.
  static Set<String> defaultRegions(int sketchId, List<SkProfile> regions) => {
    for (final p in regions)
      if (p.picture == 0)
        p.id
      else if (p.material)
        pictureRef(sketchId, p.picture),
  };

  /// Картинки чертежа среди его областей.
  static Set<int> picturesIn(List<SkProfile> regions) => {
    for (final p in regions)
      if (p.picture != 0 && p.material) p.picture,
  };

  bool commitOperation() {
    final op = operation;
    if (op == null || op.error != null || !op.ready) return false;
    final ok = _guard(() {
      if (op.type == FeatureType.image) {
        pictures.commit('${op.values['source']}');
      }
      if (op.editingFeature != 0) {
        // потерянные ссылки, вместо которых уже выбрано новое, из списков
        // убираем: иначе операция так и остаётся красной
        final bad = {for (final r in brokenRefs) r.ref};
        final params = op.toParams();
        doc.updateFeature(
          op.editingFeature,
          bad.isEmpty
              ? params
              : _withoutRefs(params, bad) as Map<String, Object?>,
        );
      } else {
        doc.addFeature(op.type, op.toParams());
      }
      return true;
    });
    if (ok != true) return false;
    _clearPreview();
    _endOp();
    _refreshDoc();
    save();
    notifyListeners();
    return true;
  }

  /// Копия параметров без ссылок [bad] в списках (на любой глубине).
  static Object? _withoutRefs(Object? v, Set<String> bad) => switch (v) {
    Map() => {
      for (final e in v.entries) e.key as String: _withoutRefs(e.value, bad),
    },
    List() => [
      for (final x in v)
        if (!(x is String && bad.contains(x))) _withoutRefs(x, bad),
    ],
    _ => v,
  };

  void _clearPreview() {
    try {
      doc.clearPreview();
    } on CoreException {
      // нечего убирать
    }
  }

  // ---------------------------------------------------------------------
  // Потерянные ссылки (0.22): выбрать заново
  // ---------------------------------------------------------------------

  /// Какая потерянная ссылка ждёт новой (касание в 3D или по чертежу).
  String? replacingRef;
  List<FeatureRef> _brokenRefs = const [];
  (int, Timeline?)? _brokenFor;

  /// Потерянные ссылки редактируемой операции.
  List<FeatureRef> get brokenRefs {
    final id = operation?.editingFeature ?? 0;
    if (id == 0) return const [];
    if (_brokenFor == null ||
        _brokenFor!.$1 != id ||
        !identical(_brokenFor!.$2, timeline)) {
      _brokenFor = (id, timeline);
      try {
        _brokenRefs = doc.featureRefs(id).where((r) => r.broken).toList();
      } on CoreException {
        _brokenRefs = const [];
      }
    }
    return _brokenRefs;
  }

  /// Подпись потерянной ссылки по пути в параметрах.
  static String refLabel(FeatureRef r) {
    final key = r.path.split('/').where((x) => x.isNotEmpty).firstOrNull ?? '';
    final n = int.tryParse(r.path.split('/').last);
    final name = switch (key) {
      'profiles' => 'Область',
      'edges' => 'Ребро',
      'faces' => 'Грань',
      'axis' => 'Ось',
      'path' => 'Путь',
      'to' => 'Граница «до»',
      'direction_ref' => 'Направление',
      'plane' => 'Плоскость',
      'bodies' || 'targets' => 'Тело',
      'face' => 'Грань',
      _ => key.isEmpty ? 'Ссылка' : key,
    };
    return n == null ? name : '$name ${n + 1}';
  }

  void startReplaceRef(String? ref) {
    replacingRef = ref;
    opCompact = ref != null;
    message = ref == null
        ? null
        : 'Коснитесь нового объекта в 3D или линии/области чертежа';
    notifyListeners();
  }

  /// Убрать потерянную ссылку из операции.
  void dropBrokenRef(String ref) => _replaceRef(ref, '');

  /// Подставить [newRef] вместо ожидающей замены ссылки. true — касание
  /// использовано.
  bool _tryReplaceRef(String newRef) {
    final old = replacingRef;
    if (old == null) return false;
    _replaceRef(old, newRef);
    return true;
  }

  void _replaceRef(String old, String newRef) {
    final op = operation;
    if (op == null || op.editingFeature == 0) return;
    final id = op.editingFeature;
    replacingRef = null;
    final n = _guard(() => doc.replaceRef(id, old, newRef));
    if (n == null) {
      notifyListeners();
      return;
    }
    // параметры поменялись в ядре — окно операции открываем заново
    _brokenFor = null;
    cancelOperation();
    final f = timeline.features.where((x) => x.id == id).firstOrNull;
    if (f != null) editFeature(f);
    message = null;
    notifyListeners();
  }

  void cancelOperation() {
    replacingRef = null;
    if (operation == null) return;
    _endOp();
    _clearPreview();
    notifyListeners();
  }

  // ---------------------------------------------------------------------
  // Таймлайн
  // ---------------------------------------------------------------------

  int? selectedFeature;

  void selectFeature(int? id) {
    selectedFeature = id;
    notifyListeners();
  }

  /// Чертёж под указателем в 3D (наведение).
  int? hoverSketch;

  void setHoverSketch(int? id) {
    if (hoverSketch == id) return;
    hoverSketch = id;
    notifyListeners();
  }

  /// Невидимые рёбра пунктиром в 3D.
  bool showHiddenEdges = false;

  void toggleHiddenEdges() {
    showHiddenEdges = !showHiddenEdges;
    notifyListeners();
  }

  /// Чертёж, который подсвечивается в 3D синим листом с сеткой: под
  /// указателем, выбранный в истории/браузере, чертёж выделенных линий
  /// или областей, чертёж текущей операции.
  int? get focusSketch {
    if (mode != EditorMode.model) return null;
    if (hoverSketch != null) return hoverSketch;
    final sel = selectedFeature;
    if (sel != null &&
        timeline.features.any(
          (f) => f.id == sel && f.type == FeatureType.sketch,
        ))
      return sel;
    final sp = sketchPicks.firstOrNull;
    if (sp != null) return sp.sketchId;
    final op = operation;
    if (op != null && op.usesProfiles && op.sketchId != 0) return op.sketchId;
    return null;
  }

  final Map<int, SketchPlane> _planeCache = {};
  Timeline? _planeCacheFor;

  /// Плоскость чертежа (кэш до смены истории).
  SketchPlane? sketchPlaneOf(int id) {
    if (!identical(_planeCacheFor, timeline)) {
      _planeCache.clear();
      _planeCacheFor = timeline;
    }
    final hit = _planeCache[id];
    if (hit != null) return hit;
    try {
      return _planeCache[id] = doc.sketchPlane(id);
    } on CoreException {
      return null;
    }
  }

  /// Открыть чертёж (двойное касание по нему в 3D).
  void openSketchById(int id) {
    final f = timeline.features
        .where((x) => x.id == id && x.type == FeatureType.sketch)
        .firstOrNull;
    if (f == null || inOperation) return;
    hoverSketch = null;
    editFeature(f);
  }

  void editFeature(FeatureInfo f) {
    if (inOperation) return;
    if (f.type == FeatureType.sketch) {
      if (session != null) acceptSketch(autoExtrude: false);
      openSketch(f.id);
    } else if (OpSpec.of(f.type) != null || const [
      FeatureType.extrude,
      FeatureType.revolve,
      FeatureType.fillet,
      FeatureType.chamfer,
      FeatureType.plane,
      FeatureType.boolean,
      FeatureType.moveBody,
      FeatureType.splitBody,
      FeatureType.patternLinear,
      FeatureType.patternCircular,
      FeatureType.mirrorBody,
      FeatureType.sweep,
      FeatureType.patternPath,
      FeatureType.axis,
      FeatureType.point,
      FeatureType.light,
    ].contains(f.type)) {
      if (session != null) acceptSketch(autoExtrude: false);
      editOperation(f.id, f.type);
    }
  }

  void setRollback(int index) => _guard(() => doc.setRollback(index));
  // ---------------------------------------------------------------------
  // Параметры (браузер)
  // ---------------------------------------------------------------------

  /// Правка параметра: null — успех, иначе текст ошибки ядра.
  String? _paramEdit(void Function() f) {
    try {
      f();
      return null;
    } on CoreException catch (e) {
      return e.message;
    } finally {
      _refreshDoc();
      _refreshSketch();
      notifyListeners();
    }
  }

  String? addParam(String name, String expr, {String comment = ''}) =>
      _paramEdit(() => doc.addParam(name, expr, comment: comment));
  String? setParamExpr(int id, String expr) =>
      _paramEdit(() => doc.setParamExpr(id, expr));
  String? renameParam(int id, String name) =>
      _paramEdit(() => doc.renameParam(id, name));

  /// Удаление: при BS_ERR_IN_USE возвращает исключение со списком мест
  /// использования, чтобы UI спросил про замену значениями (force).
  CoreException? deleteParam(int id, {bool force = false}) {
    try {
      doc.deleteParam(id, force: force);
      return null;
    } on CoreException catch (e) {
      return e;
    } finally {
      _refreshDoc();
      _refreshSketch();
      notifyListeners();
    }
  }

  // ---------------------------------------------------------------------
  // Слайдеры параметров
  // ---------------------------------------------------------------------

  Map<int, ParamSlider> _sliders = {};

  ParamSlider? sliderOf(int param) => _sliders[param];

  /// Включённые слайдеры в порядке таблицы параметров. Слайдер удалённого
  /// параметра не показывается, но вернётся вместе с ним после отмены.
  List<(Parameter, ParamSlider)> get sliders => [
    for (final kind in ParamKind.values)
      for (final p in params)
        if (_sliders[p.id] case final s? when p.kind == kind) (p, s),
  ];

  /// Слайдеры, которые показаны поверх модели.
  List<(Parameter, ParamSlider)> get floatingSliders => [
    for (final x in sliders)
      if (x.$2.floating) x,
  ];

  void _loadSliders() {
    try {
      final data = doc.getEntry(ParamSlider.entryName);
      if (data == null) return;
      final j = jsonDecode(utf8.decode(data));
      if (j is! List) return;
      _sliders = {
        for (final s in j.map(ParamSlider.fromJson).nonNulls) s.param: s,
      };
    } on Object {
      // повреждённая запись — без слайдеров
    }
  }

  void _storeSliders(Map<int, ParamSlider> next) {
    try {
      doc.setEntry(
        ParamSlider.entryName,
        next.isEmpty
            ? null
            : utf8.encode(jsonEncode([for (final s in next.values) s.toJson()])),
      );
      _sliders = next;
      _saveSoon();
    } on CoreException catch (e) {
      message = e.message;
    }
    notifyListeners();
  }

  /// Включить или убрать слайдер параметра.
  void toggleSlider(Parameter p) {
    if (_sliders.containsKey(p.id)) {
      if (_slide?.param == p.id) endSlide();
      _storeSliders({..._sliders}..remove(p.id));
      return;
    }
    if (_measuredOnly(p)) {
      showNotice('${p.name} — справочный размер: его можно только измерить');
      return;
    }
    _storeSliders({..._sliders, p.id: ParamSlider.around(p)});
  }

  void updateSlider(ParamSlider s) => updateSliders([s]);
  void updateSliders(Iterable<ParamSlider> list) =>
      _storeSliders({..._sliders, for (final s in list) s.param: s});

  /// Справочный размер чертежа: значение задаёт геометрия.
  bool _measuredOnly(Parameter p) {
    if (p.kind != ParamKind.dimension) return false;
    try {
      final snap = session?.featureId == p.owner
          ? sketch
          : doc.sketchSnapshot(p.owner);
      return snap.constraints.any((x) => x.paramId == p.id && !x.driving);
    } on CoreException {
      return false;
    }
  }

  /// Параметр, который сейчас тянут: все значения — один шаг отмены.
  ({int param, String before})? _slide;
  String? _slideExpr; // ещё не отдано ядру

  /// Начать протяжку слайдера [param].
  void startSlide(int param) {
    endSlide();
    final p = params.where((x) => x.id == param).firstOrNull;
    if (p == null || p.formula || inOperation) return;
    message = null;
    try {
      doc.beginGroup('Слайдер ${p.name}');
      _slide = (param: param, before: p.expr);
    } on CoreException catch (e) {
      message = e.message;
      notifyListeners();
    }
  }

  /// Новое число (мм, градусы) во время протяжки. Тяжёлая модель не
  /// пересчитывается на каждый пиксель: следующее значение ждёт конца
  /// пересчёта, промежуточные пропускаются.
  void slideTo(double value) {
    final p = params.where((x) => x.id == _slide?.param).firstOrNull;
    if (p == null) return;
    final e = sliderExpr(p, value);
    _slideExpr = e == p.expr ? null : e;
    _applySlide();
  }

  void _applySlide({bool now = false}) {
    final e = _slideExpr, s = _slide;
    if (e == null || s == null) return;
    // размеры открытого чертежа решаются сразу, модель подождёт
    if (!now && session == null && timeline.computing) return;
    _slideExpr = null;
    final err = setParamExpr(s.param, e);
    if (err == null) return;
    message = err;
    // ядро отменило всю группу: продолжаем с новой
    _endGroup();
    try {
      doc.beginGroup('Слайдер');
    } on CoreException {
      _slide = null;
    }
  }

  void _endGroup() {
    try {
      doc.endGroup();
    } on CoreException {
      // группы уже нет: ядро закрыло её при ошибке
    }
  }

  /// Конец протяжки: последнее значение — в модель, шаг — в историю.
  void endSlide() {
    final s = _slide;
    if (s == null || _disposed) return;
    _applySlide(now: true);
    final p = params.where((x) => x.id == s.param).firstOrNull;
    final own = p == null || p.owner != session?.featureId
        ? null
        : sketch.constraints
              .where((x) => x.paramId == p.id && x.driving)
              .firstOrNull;
    if (own != null && p!.expr != s.before) {
      // размер открытого чертежа: у него своя история отмены
      setParamExpr(s.param, s.before);
      _endGroup();
      final keep = editingDimension;
      final err = setDimensionExpr(own.id, p.expr);
      editingDimension = keep;
      if (err != null) message = err;
    } else {
      _endGroup();
    }
    _slide = null;
    _slideExpr = null;
    _refreshDoc();
    _refreshSketch();
    _saveSoon();
    notifyListeners();
  }

  void suppress(FeatureInfo f) =>
      _guard(() => doc.suppressFeature(f.id, !f.suppressed));
  void deleteFeature(FeatureInfo f) => _guard(() => doc.deleteFeature(f.id));
  void renameFeature(FeatureInfo f, String name) =>
      _guard(() => doc.renameFeature(f.id, name));

  /// Видимость объектов. Ядро ещё не умеет скрывать с отменой — пока
  /// пункт неактивен (см. [canHide]).
  bool get canHide => doc.supportsVisibility;
  bool isHidden(int featureId) =>
      timeline.features.where((x) => x.id == featureId).firstOrNull?.hidden ??
      false;
  void setHidden(int featureId, bool hidden) =>
      _guard(() => doc.setFeatureVisible(featureId, !hidden));

  /// Операция, имя которой сейчас редактируется на месте (в браузере или
  /// таймлайне). Id в ядре не меняется — только имя.
  int? renaming;

  void startRename(int featureId) {
    renaming = featureId;
    notifyListeners();
  }

  void finishRename(int featureId, String name) {
    renaming = null;
    final f = timeline.features.where((x) => x.id == featureId).firstOrNull;
    if (f != null && name.trim().isNotEmpty && name.trim() != f.name) {
      renameFeature(f, name.trim());
    } else {
      notifyListeners();
    }
  }

  void cancelRename() {
    renaming = null;
    notifyListeners();
  }

  // --- измерение -------------------------------------------------------

  bool measuring = false;

  void toggleMeasure() {
    measuring = !measuring;
    modelPicks = [];
    _clearSketchMeasure();
    if (mode == EditorMode.sketch) {
      // в чертеже измерение — свой режим касаний поверх выделения
      if (measuring) {
        _resetDraw();
        _endEdit();
        projecting = false;
        tool = SketchTool.select;
      }
      selection.clear();
    }
    notifyListeners();
  }

  // --- измерение в чертеже ---
  List<int> measureIds = [];
  String? measureRegion;
  bool measureChain = false;

  void _clearSketchMeasure() {
    measureIds = [];
    measureRegion = null;
    measureChain = false;
  }

  /// Касание в режиме измерения чертежа: кривая или точка — добавить (до
  /// двух; дальше — заново), двойное касание по кривой — вся цепочка,
  /// касание внутри замкнутой области — её площадь.
  void measureTap(Vec2 at, double radius, {bool chain = false}) {
    final s = session;
    if (s == null) return;
    final hits = s
        .pick(at, radius, filter: PickFilter.points | PickFilter.curves)
        .where((id) => id > 0)
        .toList();
    if (chain && hits.isNotEmpty) {
      selectPath(at, radius);
      measureIds = [
        for (final id in selection)
          if (sketch.entity(id)?.isCurve ?? false) id,
      ];
      measureChain = true;
      measureRegion = null;
    } else if (hits.isNotEmpty) {
      final id = hits.first;
      if (measureRegion != null || measureChain || measureIds.length >= 2)
        _clearSketchMeasure();
      if (measureIds.contains(id)) {
        measureIds = [...measureIds]..remove(id);
      } else {
        measureIds = [...measureIds, id];
      }
    } else {
      _clearSketchMeasure();
      try {
        measureRegion = s.profileAt(at);
      } on CoreException {
        measureRegion = null;
      }
    }
    selection
      ..clear()
      ..addAll(measureIds);
    notifyListeners();
  }

  SketchMeasure? get sketchMeasure {
    if (!measuring || mode != EditorMode.sketch) return null;
    final region = measureRegion == null
        ? null
        : profiles.where((p) => p.id == measureRegion).firstOrNull;
    if (region == null && measureIds.isEmpty) return null;
    return measureSketch(
      sketch,
      measureIds,
      region: region,
      chain: measureChain,
      mm: _mm,
    );
  }

  List<List<double>> _pickPoints(Scene s, ModelPick p) {
    final b = s.bodies[p.bodyIndex];
    final out = <List<double>>[];
    if (p.kind == PickKind.edge) {
      final e = b.edgePositions;
      for (var sg = 0; sg < b.segEdge.length && sg * 6 + 5 < e.length; sg++) {
        if (b.segEdge[sg] != p.index) continue;
        out
          ..add([e[sg * 6], e[sg * 6 + 1], e[sg * 6 + 2]])
          ..add([e[sg * 6 + 3], e[sg * 6 + 4], e[sg * 6 + 5]]);
      }
    } else if (p.kind == PickKind.face) {
      for (var t = 0; t < b.nTriangles && t < b.triFace.length; t++) {
        if (b.triFace[t] != p.index) continue;
        for (var k = 0; k < 3; k++) {
          final i = b.indices[t * 3 + k] * 3;
          out.add([b.positions[i], b.positions[i + 1], b.positions[i + 2]]);
        }
      }
    }
    return out;
  }

  static double _dist(List<double> a, List<double> b) => math.sqrt(
    math.pow(a[0] - b[0], 2) +
        math.pow(a[1] - b[1], 2) +
        math.pow(a[2] - b[2], 2),
  );

  String _mm(double v) => doc.formatValue(v, ValueDim.length);

  /// Результат измерения по выбранным рёбрам и граням (по сетке сцены —
  /// точность как у отображения): все применимые величины, по строке.
  String? get measureText {
    if (mode == EditorMode.sketch) {
      final m = sketchMeasure;
      return m == null || m.lines.isEmpty ? null : m.lines.join('\n');
    }
    final l = measureLines;
    return l.isEmpty ? null : l.join('\n');
  }

  List<String> get measureLines {
    final s = scene;
    if (!measuring || s == null || modelPicks.isEmpty) return const [];
    final ps = modelPicks
        .where((p) => p.bodyIndex >= 0 && p.bodyIndex < s.bodies.length)
        .toList();
    if (ps.isEmpty) return const [];
    try {
      final g = [for (final p in ps.take(2)) _measureGeom(s, p)];
      final out = <String>[];
      String deg(double r) => '${(r * 180 / math.pi).toStringAsFixed(2)}°';
      if (g.length == 1) {
        final a = g.first;
        if (a.edge) {
          out.add('Длина ребра: ${_mm(a.length)}');
          if (a.circle != null) {
            final (_, r, closed) = a.circle!;
            out.add(
              closed
                  ? 'Диаметр: ${_mm(2 * r)} · радиус ${_mm(r)}'
                  : 'Радиус дуги: ${_mm(r)} · диаметр ${_mm(2 * r)}',
            );
          }
          if (a.dir != null)
            out.add(
              'Направление: ${a.dir!.map((x) => x.toStringAsFixed(3)).join(', ')}',
            );
        } else {
          out.add('Площадь грани: ${a.area.toStringAsFixed(2)} мм²');
          out.add('Периметр: ${_mm(a.length)}');
          out.add(a.normal != null ? 'Плоская грань' : 'Грань: ${a.type}');
        }
        return out;
      }
      final a = g[0], b = g[1];
      // кратчайшее расстояние между точками сеток (до 1500 на объект)
      List<List<double>> thin(List<List<double>> l) {
        if (l.length <= 1500) return l;
        final k = l.length / 1500;
        return [for (var i = 0; i < 1500; i++) l[(i * k).floor()]];
      }

      var best = double.infinity;
      for (final x in thin(a.pts)) {
        for (final y in thin(b.pts)) {
          final d = _dist(x, y);
          if (d < best) best = d;
        }
      }
      double dot(List<double> u, List<double> v) =>
          u[0] * v[0] + u[1] * v[1] + u[2] * v[2];
      // направления: прямая — вдоль, плоскость — нормаль
      final da = a.dir, db = b.dir, na = a.normal, nb = b.normal;
      if (da != null && db != null) {
        final ang = math.acos(dot(da, db).abs().clamp(0.0, 1.0));
        out.add(
          'Угол между рёбрами: ${deg(ang)} (смежный ${deg(math.pi - ang)})',
        );
        if (ang < 1e-4)
          out.add(
            'Расстояние между параллельными: ${_mm(_lineDist(a.pts.first, b.pts.first, da))}',
          );
      } else if (na != null && nb != null) {
        final ang = math.acos(dot(na, nb).abs().clamp(0.0, 1.0));
        if (ang < 1e-4) {
          final d =
              ((b.origin![0] - a.origin![0]) * na[0] +
                      (b.origin![1] - a.origin![1]) * na[1] +
                      (b.origin![2] - a.origin![2]) * na[2])
                  .abs();
          out.add('Расстояние между гранями: ${_mm(d)}');
        } else {
          out.add(
            'Угол между гранями: ${deg(ang)} (смежный ${deg(math.pi - ang)})',
          );
        }
      } else if ((da != null && nb != null) || (db != null && na != null)) {
        final d = da ?? db!, n = nb ?? na!;
        final ang = math.asin(dot(d, n).abs().clamp(0.0, 1.0));
        out.add('Угол ребра к грани: ${deg(ang)}');
        if (ang < 1e-4) {
          final e = da != null ? a : b, f = da != null ? b : a;
          final dd =
              ((e.pts.first[0] - f.origin![0]) * n[0] +
                      (e.pts.first[1] - f.origin![1]) * n[1] +
                      (e.pts.first[2] - f.origin![2]) * n[2])
                  .abs();
          out.add('Расстояние от ребра до грани: ${_mm(dd)}');
        }
      }
      if (a.circle != null && b.circle != null) {
        out.add('Между центрами: ${_mm(_dist(a.circle!.$1, b.circle!.$1))}');
      }
      out.add('Кратчайшее расстояние: ${_mm(best)}');
      for (final (i, x) in g.indexed) {
        final n = i + 1;
        out.add(
          x.edge
              ? 'Ребро $n: длина ${_mm(x.length)}${x.circle != null ? ', R ${_mm(x.circle!.$2)}' : ''}'
              : 'Грань $n: площадь ${x.area.toStringAsFixed(2)} мм², периметр ${_mm(x.length)}',
        );
      }
      return out;
    } on CoreException {
      return const [];
    }
  }

  static double _lineDist(List<double> p, List<double> q, List<double> dir) {
    final w = [q[0] - p[0], q[1] - p[1], q[2] - p[2]];
    final t = w[0] * dir[0] + w[1] * dir[1] + w[2] * dir[2];
    final r = [w[0] - dir[0] * t, w[1] - dir[1] * t, w[2] - dir[2] * t];
    return math.sqrt(r[0] * r[0] + r[1] * r[1] + r[2] * r[2]);
  }

  /// Геометрия выбранного для измерения: точки, длина (ребра или периметр
  /// грани), прямая (направление), окружность (центр, радиус, замкнута),
  /// площадь и нормаль плоской грани.
  ({
    bool edge,
    List<List<double>> pts,
    double length,
    List<double>? dir,
    (List<double>, double, bool)? circle,
    double area,
    List<double>? normal,
    List<double>? origin,
    String type,
  })
  _measureGeom(Scene s, ModelPick p) {
    final pts = _pickPoints(s, p);
    if (p.kind == PickKind.edge) {
      var len = 0.0;
      for (var i = 0; i + 1 < pts.length; i += 2) {
        len += _dist(pts[i], pts[i + 1]);
      }
      List<double>? dir;
      (List<double>, double, bool)? circle;
      if (pts.length >= 2) {
        // прямая: все точки на отрезке между самыми далёкими
        final a = pts.first;
        var far = pts.first;
        for (final q in pts) {
          if (_dist(a, q) > _dist(a, far)) far = q;
        }
        final l = _dist(a, far);
        if (l > 1e-9) {
          final u = [
            (far[0] - a[0]) / l,
            (far[1] - a[1]) / l,
            (far[2] - a[2]) / l,
          ];
          if (pts.every((q) => _lineDist(a, q, u) < 1e-4 * math.max(1, l)))
            dir = u;
        }
        if (dir == null && pts.length >= 6) {
          // окружность по трём точкам, проверка остальных
          final p0 = pts.first,
              p1 = pts[pts.length ~/ 2],
              p2 = pts[pts.length - 1 - (pts.length ~/ 4)];
          final c = _circumcenter3(p0, p1, p2);
          if (c != null) {
            final r = _dist(c, p0);
            if (pts.every(
              (q) => (_dist(c, q) - r).abs() < 1e-3 * math.max(1, r),
            )) {
              circle = (c, r, (len - 2 * math.pi * r).abs() < 1e-2 * r);
            }
          }
        }
      }
      return (
        edge: true,
        pts: pts,
        length: len,
        dir: dir,
        circle: circle,
        area: 0,
        normal: null,
        origin: null,
        type: 'edge',
      );
    }
    final info = s.faceInfo(p.bodyIndex, p.index);
    // периметр: рёбра треугольников грани, встречающиеся один раз
    final b = s.bodies[p.bodyIndex];
    final cnt = <(int, int), int>{};
    for (var t = 0; t < b.nTriangles && t < b.triFace.length; t++) {
      if (b.triFace[t] != p.index) continue;
      for (var k = 0; k < 3; k++) {
        final i = b.indices[t * 3 + k], j = b.indices[t * 3 + (k + 1) % 3];
        final key = i < j ? (i, j) : (j, i);
        cnt[key] = (cnt[key] ?? 0) + 1;
      }
    }
    List<double> v(int i) => [
      b.positions[i * 3],
      b.positions[i * 3 + 1],
      b.positions[i * 3 + 2],
    ];
    var per = 0.0;
    cnt.forEach((k, n) {
      if (n == 1) per += _dist(v(k.$1), v(k.$2));
    });
    return (
      edge: false,
      pts: pts,
      length: per,
      dir: null,
      circle: null,
      area: info.area,
      normal: info.planar ? info.normal : null,
      origin: info.origin,
      type: info.type,
    );
  }

  static List<double>? _circumcenter3(
    List<double> a,
    List<double> b,
    List<double> c,
  ) {
    final ab = [b[0] - a[0], b[1] - a[1], b[2] - a[2]];
    final ac = [c[0] - a[0], c[1] - a[1], c[2] - a[2]];
    final n = [
      ab[1] * ac[2] - ab[2] * ac[1],
      ab[2] * ac[0] - ab[0] * ac[2],
      ab[0] * ac[1] - ab[1] * ac[0],
    ];
    final n2 = n[0] * n[0] + n[1] * n[1] + n[2] * n[2];
    if (n2 < 1e-12) return null;
    final ab2 = ab[0] * ab[0] + ab[1] * ab[1] + ab[2] * ab[2];
    final ac2 = ac[0] * ac[0] + ac[1] * ac[1] + ac[2] * ac[2];
    // a + ((|ac|²(n×ab)... ) стандартная формула центра описанной окружности
    final nab = [
      n[1] * ab[2] - n[2] * ab[1],
      n[2] * ab[0] - n[0] * ab[2],
      n[0] * ab[1] - n[1] * ab[0],
    ];
    final acn = [
      ac[1] * n[2] - ac[2] * n[1],
      ac[2] * n[0] - ac[0] * n[2],
      ac[0] * n[1] - ac[1] * n[0],
    ];
    return [
      for (var i = 0; i < 3; i++)
        a[i] + (ac2 * nab[i] + ab2 * acn[i]) / (2 * n2),
    ];
  }

  /// Удалить объект: тело — операцией «удалить тело» (история не
  /// ломается), остальное — удалением операции. Отменяется undo.
  void deleteObject(int featureId, {String? bodyRef}) {
    if (bodyRef != null && bodyRef.isNotEmpty) {
      _guard(
        () => doc.addFeature(FeatureType.deleteBody, {
          'bodies': [bodyRef],
        }),
      );
      return;
    }
    final f = timeline.features.where((x) => x.id == featureId).firstOrNull;
    if (f != null) deleteFeature(f);
  }

  // ---------------------------------------------------------------------
  // Сохранение
  // ---------------------------------------------------------------------

  Timer? _saveTimer;
  bool _saveAfterCompute = false;
  int _saveDeferrals = 0;

  /// Автосохранение после каждой правки документа (операция, принятый
  /// чертёж, параметр, отмена): с задержкой, чтобы пачка правок дала одну
  /// запись. Раз в минуту дополнительно пишется файл восстановления.
  void _saveSoon() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 1500), () {
      if (_disposed) return;
      // 0.11: сохранённый после пересчёта файл несёт кэш геометрии и
      // открывается без перестроения. Пока идёт пересчёт — ждём
      // BS_EV_SCENE_UPDATED, но не дольше ~15 с.
      if (timeline.computing && _saveDeferrals < 10) {
        _saveDeferrals++;
        _saveAfterCompute = true;
        _saveSoon();
        return;
      }
      _saveDeferrals = 0;
      _saveAfterCompute = false;
      bool dirty;
      try {
        dirty = doc.isDirty;
      } on Object {
        dirty = true;
      }
      if (dirty) save();
    });
  }

  /// Очередь сохранений: следующее ждёт предыдущее (последнее состояние
  /// всегда попадает в файл, даже если автосохранение ещё пишется).
  Future<void> _saveQueue = Future<void>.value();
  int _savesQueued = 0;

  /// Сохранение при закрытии проекта (идёт в фоне).
  Future<void>? pendingSave;

  /// [thumbnail] — обновить превью проекта (при закрытии; при
  /// автосохранении в файл идёт прежнее).
  Future<void> save({bool recovery = false, bool thumbnail = false}) {
    if (recovery) return _saveOnce(recovery: true);
    _savesQueued++;
    final next = _saveQueue.then((_) => _saveOnce(thumbnail: thumbnail));
    _saveQueue = next;
    return next;
  }

  Future<void> _saveOnce({
    bool recovery = false,
    bool thumbnail = false,
  }) async {
    if (!recovery) _savesQueued--;
    saving = true;
    if (!_disposed) notifyListeners();
    try {
      if (recovery) {
        await doc.saveRecovery('$path.recovery');
      } else {
        if (thumbnail) await onSave?.call(this);
        await doc.save(path);
      }
    } on CoreException catch (e) {
      message = 'Не удалось сохранить: ${e.message}';
    } finally {
      saving = _savesQueued > 0;
      if (!_disposed) notifyListeners();
    }
  }

  /// Закрыть проект: зафиксировать скетч и сохранить в фоне ([pendingSave]):
  /// окно закрывается сразу, документ закроется после записи.
  Future<void> closeProject() {
    endSlide();
    if (operation != null) cancelOperation();
    if (session != null) {
      final s = session!;
      session = null;
      try {
        s.close(commit: true);
      } on CoreException {
        // скетч мог быть пуст
      }
    }
    return pendingSave = save(thumbnail: true);
  }

  @override
  void dispose() {
    _noticeTimer?.cancel();
    _dashTimer?.cancel();
    _disposed = true;
    _autosave?.cancel();
    _saveTimer?.cancel();
    _sub.cancel();
    pictures.dispose();
    scene?.release();
    editScene?.release();
    // документ закрывается после начатых сохранений (они идут в фоне)
    final d = doc;
    _saveQueue.whenComplete(d.close);
    super.dispose();
  }
}

/// Как выделение рамкой объединяется с текущим выбором.
enum SelectMode { replace, add, subtract, intersect, xor }

/// Что выбирает рамка в скетче.
class ModelFilter {
  static const edges = 1;
  static const faces = 2;
  static const bodies = 4;
  static const sketches = 8; // области и линии чертежей в 3D
}

/// Выбор чертежа в 3D: замкнутая область ([profile]) или линия ([entity]).
@immutable
class SketchPick {
  const SketchPick.profile(this.sketchId, String this.profile) : entity = null;
  const SketchPick.curve(this.sketchId, int this.entity) : profile = null;
  final int sketchId;
  final String? profile;
  final int? entity;

  /// Ссылка ядра на кривую (путь, ось, направление).
  String get ref => 'sketch:$sketchId/$entity';

  @override
  bool operator ==(Object other) =>
      other is SketchPick &&
      other.sketchId == sketchId &&
      other.profile == profile &&
      other.entity == entity;
  @override
  int get hashCode => Object.hash(sketchId, profile, entity);
}

/// Чертёж в мировых координатах: кривые (ломаные) и области.
class Sketch3d {
  Sketch3d(this.sketchId, this.curves, this.profiles, [this.points = const []]);
  final int sketchId;
  final List<({int id, bool construction, List<List<double>> pts})> curves;
  final List<
    ({String id, List<List<double>> outer, List<List<List<double>>> holes})
  >
  profiles;

  /// Точки чертежа в мире (видны в 3D, выбираются как `sketch:<id>/<точка>`).
  /// [own] — отдельная точка (не конец и не центр кривой).
  final List<({int id, List<double> p, bool own})> points;
}

class SelectFilter {
  static const edges = 1; // кривые
  static const contours = 2; // кривые замкнутых контуров («грани»)
  static const vertices = 4; // точки
  static const dimensions = 8; // размеры (подписи)
  static const constraints = 16; // ограничения (значки)
  static const all = 31;
  static const geometry = 7;
}

/// Стрелка массива на чертеже: от [origin] по [dir] на [value] мм.
class ArrayHandle {
  const ArrayHandle(this.id, this.origin, this.dir, this.value);
  final String id;
  final Vec2 origin;
  final Vec2 dir;
  final double value;
}

/// Функции тела extrude/revolve: масштаб, повороты вокруг локальных
/// осей контура и смещения по локальным X/Y (ключ ядра, подпись, единицы).
const kBodyFunctions = [
  ('scale', 'Масштаб', ''),
  ('angle_x', 'Поворот вокруг локальной X', '°'),
  ('angle_y', 'Поворот вокруг локальной Y', '°'),
  ('angle_z', 'Поворот вокруг локальной Z', '°'),
  ('x_offset', 'Смещение по локальной X', 'мм'),
  ('y_offset', 'Смещение по локальной Y', 'мм'),
];

/// Функции на копию: ключ ядра, подпись, единицы.
const kArrayFunctions = [
  ('scale', 'Масштаб', ''),
  ('angle', 'Поворот', '°'),
  ('angle_x', 'Поворот вокруг X', '°'),
  ('angle_y', 'Поворот вокруг Y', '°'),
  ('angle_z', 'Поворот вокруг Z', '°'),
  ('x_offset', 'Смещение X', 'мм'),
  ('y_offset', 'Смещение Y', 'мм'),
];

/// Окно массива: параметры как в определении ядра (bs_sk_pattern).
class ArrayEdit {
  ArrayEdit({required this.kind, required this.ids, this.path = const []});

  /// Открыть существующий массив по его определению.
  factory ArrayEdit.fromDef(
    String kind,
    List<int> ids,
    int patternId,
    Map<String, Object?> d,
  ) {
    double n(Object? v, double def) => (v as num?)?.toDouble() ?? def;
    final a =
        ArrayEdit(
            kind: kind,
            ids: ids,
            path: [
              for (final x in (d['path'] as List? ?? const []))
                (x as num).toInt(),
            ],
          )
          ..patternId = patternId
          ..existing = true;
    switch (kind) {
      case 'grid':
        a.n1 = n(d['count1'], 1).round();
        a.n2 = n(d['count2'], 1).round();
        a.len1 = n(d['step1'], 20) * math.max(1, a.n1 - 1);
        a.len2 = n(d['step2'], 20) * math.max(1, a.n2 - 1);
      case 'circular':
        a.count = n(d['count'], 6).round();
        a.startDeg = n(d['start_angle'], 0) * 180 / math.pi;
        final sweep = d['end_angle'] != null
            ? n(d['end_angle'], 0) - n(d['start_angle'], 0)
            : n(d['angle'], 2 * math.pi);
        a.cw = d['direction'] == 'cw';
        a.endDeg = a.startDeg + sweep.abs() * 180 / math.pi;
        final c = d['center'];
        if (c is List && c.length == 2)
          a.center = Vec2((c[0] as num).toDouble(), (c[1] as num).toDouble());
        a.centerPoint = (d['center_point'] as num?)?.toInt();
      case 'path':
        a.count = n(d['count'], 5).round();
        a.spacing = n(d['spacing'], 0);
        a.align = d['align'] != false;
        a.reverse = d['reverse'] == true;
    }
    final f = (d['functions'] as Map?) ?? const {};
    for (final (k, _, _) in kArrayFunctions) {
      final v = f[k];
      if (v != null) a.functions[k] = '$v';
    }
    return a;
  }

  final String kind; // grid | circular | path
  final List<int> ids;
  final List<int> path;

  int get kindCode => switch (kind) {
    'grid' => 0,
    'circular' => 1,
    _ => 2,
  };

  /// Массив создан этим окном (или пересобран) — одна отмена.
  bool applied = false;
  int? patternId;

  /// Правка готового массива (bs_sk_pattern_update), а не новый.
  bool existing = false;
  String? error;
  bool pickingCenter = false;

  // сетка: число по направлениям и длина (от первого до последнего)
  int n1 = 3, n2 = 1;
  double len1 = 40, len2 = 40;

  /// Поле — общая длина (true) или шаг между центрами.
  bool total1 = false, total2 = false;

  // круговой
  int count = 6;
  Vec2 center = Vec2.zero;
  int? centerPoint;
  double startDeg = 0, endDeg = 360;
  bool cw = false;

  // путь
  double spacing = 0; // 0 — равномерно по всему пути
  bool totalPath = false;
  bool align = true, reverse = false;

  /// Функции на копию (пустая строка — нет).
  final Map<String, String> functions = {
    for (final (k, _, _) in kArrayFunctions) k: '',
  };

  String? get invalid {
    if (kind == 'grid' && (n1 < 1 || n2 < 1 || n1 * n2 < 2))
      return 'Нужно хотя бы 2 экземпляра';
    if (kind != 'grid' && count < 2) return 'Нужно хотя бы 2 экземпляра';
    if ((kind == 'grid' ? n1 * n2 : count) > 2000)
      return 'Не больше 2000 экземпляров';
    if (kind == 'circular' && (endDeg - startDeg).abs() < 1e-9)
      return 'Начальный и конечный угол совпадают';
    return null;
  }

  Map<String, Object?>? toDef() {
    if (invalid != null) return null;
    final fn = {
      for (final e in functions.entries)
        if (e.value.trim().isNotEmpty) e.key: e.value.trim(),
    };
    final out = <String, Object?>{'functions': fn};
    switch (kind) {
      case 'grid':
        out.addAll({
          'dir1': [1, 0],
          'count1': n1,
          'step1': n1 > 1 ? len1 / (n1 - 1) : 0,
          'dir2': [0, 1],
          'count2': n2,
          'step2': n2 > 1 ? len2 / (n2 - 1) : 0,
        });
      case 'circular':
        final sweep = (endDeg - startDeg).abs();
        out.addAll({
          if (centerPoint != null)
            'center_point': centerPoint
          else
            'center': [center.x, center.y],
          'count': count,
          'start_angle': startDeg * math.pi / 180,
          if ((sweep - 360).abs() < 1e-9)
            'angle': 2 * math.pi
          else
            'end_angle': (startDeg + sweep) * math.pi / 180,
          'direction': cw ? 'cw' : 'ccw',
        });
        // заплатка определения: убрать конкурирующий ключ
        if (existing) {
          if (out.containsKey('angle')) out['end_angle'] = null;
          if (out.containsKey('end_angle')) out['angle'] = null;
          if (centerPoint != null) out['center'] = null;
          if (centerPoint == null) out['center_point'] = null;
        }
      case 'path':
        out.addAll({
          if (!existing) 'path': path,
          'count': count,
          'spacing': spacing,
          'align': align,
          'reverse': reverse,
        });
    }
    return out;
  }
}
