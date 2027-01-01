import '../core/core_api.dart';

/// Вид поля операции, описанной таблицей (инструменты ядра 0.14).
enum FieldKind {
  /// Выражение длины, угла или числа (строка для ядра).
  length,
  angle,
  number,
  toggle,
  choice,

  /// Ссылки, выбираемые касанием: грани, тела, плоскость, точка, путь,
  /// профили (области чертежей и плоские грани, по порядку).
  faces,
  bodies,
  plane,
  point,
  path,
  profiles,

  /// Направление: ось, прямое ребро, отрезок чертежа.
  axis,

  /// Чертёж (id) — выбор чипом.
  sketch,

  /// Точка на плоскости (u, v), два числа.
  position,

  /// Доля от 0 до 1 (ползунок).
  share,

  /// Хранится, но не показывается.
  hidden,

  /// Одно тело (0.32).
  body,

  /// Цвет света, #RRGGBB.
  color,
}

class OpField {
  const OpField(this.key, this.label, this.kind,
      {this.def, this.choices = const [], this.when, this.shown, this.required = false, this.hint,
      this.min = 1, this.lights = false, this.oneSketch = false, this.half = false, this.section});
  final String key;
  final String label;
  final FieldKind kind;
  final Object? def;
  final List<(String, String)> choices;

  /// Поле участвует, только если выполнено условие (по текущим значениям).
  final bool Function(Map<String, Object?> v)? when;

  /// Показывать в панели; скрытое поле всё равно уходит в ядро.
  final bool Function(Map<String, Object?> v)? shown;

  /// Без него операция не готова (для ссылок).
  final bool required;

  /// Подсказка, что коснуться.
  final String? hint;

  /// Сколько ссылок нужно списку, чтобы операция была готова.
  final int min;

  /// Точка: предлагать и источники света.
  final bool lights;

  /// Области только одного чертежа (без граней): область другого чертежа
  /// заменяет выбор.
  final bool oneSketch;

  /// Поле в половину ширины: соседние такие поля идут парами.
  final bool half;

  /// Заголовок над полем.
  final String? section;

  bool get isPick => switch (kind) {
        FieldKind.faces ||
        FieldKind.bodies ||
        FieldKind.body ||
        FieldKind.plane ||
        FieldKind.point ||
        FieldKind.axis ||
        FieldKind.path ||
        FieldKind.profiles =>
          true,
        _ => false,
      };

  bool get isList => kind == FieldKind.faces || kind == FieldKind.bodies || kind == FieldKind.path || kind == FieldKind.profiles;

  bool active(Map<String, Object?> v) => when?.call(v) ?? true;
}

const _ops = [('new', 'Новое тело'), ('join', 'Объединить'), ('cut', 'Вычесть'), ('intersect', 'Пересечь')];

bool _shape(Map<String, Object?> v, List<String> s) => s.contains(v['shape']);

/// Операция ядра, панель которой строится по таблице полей.
class OpSpec {
  const OpSpec(this.type, this.title, this.fields);
  final FeatureType type;
  final String title;
  final List<OpField> fields;

  Map<String, Object?> defaults({Map<String, Object?> preset = const {}}) => {
        for (final f in fields)
          if (f.def != null) f.key: f.def is List ? [...(f.def as List)] : f.def
          else if (f.isList) f.key: <String>[],
        ...preset,
      };

  static OpSpec? of(FeatureType t) => all.where((s) => s.type == t).firstOrNull;

  static const all = <OpSpec>[
    OpSpec(FeatureType.ucs, 'Система координат', [
      OpField('origin', 'Начало', FieldKind.point, def: 'origin', hint: 'вершина, центр кругового ребра или точка'),
      OpField('z', 'Ось Z', FieldKind.axis, hint: 'ребро, ось или отрезок (необязательно)'),
      OpField('x', 'Ось X', FieldKind.axis, hint: 'ребро, ось или отрезок (необязательно)'),
      OpField('flip_x', 'Развернуть X', FieldKind.toggle, def: false),
    ]),
    OpSpec(FeatureType.primitive, 'Примитив', [
      OpField('shape', 'Форма', FieldKind.choice, def: 'box', choices: [
        ('box', 'Параллелепипед'),
        ('cylinder', 'Цилиндр'),
        ('sphere', 'Сфера'),
        ('torus', 'Тор'),
        ('cone', 'Конус'),
      ]),
      OpField('plane', 'Плоскость', FieldKind.plane, def: 'origin/xy', hint: 'плоская грань или плоскость'),
      OpField('position', 'Положение на плоскости (u, v)', FieldKind.position, def: [0.0, 0.0]),
      OpField('centered', 'От центра основания', FieldKind.toggle, def: false, when: _isBox),
      OpField('width', 'Ширина', FieldKind.length, def: '20 mm', when: _isBox),
      OpField('length', 'Длина', FieldKind.length, def: '20 mm', when: _isBox),
      OpField('height', 'Высота', FieldKind.length, def: '20 mm', when: _hasHeight),
      OpField('radius', 'Радиус', FieldKind.length, def: '10 mm', when: _hasRadius),
      OpField('radius2', 'Радиус 2', FieldKind.length, def: '3 mm', when: _hasRadius2),
      OpField('flip', 'В другую сторону', FieldKind.toggle, def: false),
      OpField('operation', 'Результат', FieldKind.choice, def: 'new', choices: _ops),
    ]),
    OpSpec(FeatureType.shell, 'Оболочка', [
      OpField('faces', 'Убрать грани', FieldKind.faces, required: true, hint: 'грани, которые станут открытыми'),
      OpField('thickness', 'Толщина стенки', FieldKind.length, def: '1 mm'),
      OpField('direction', 'Стенки', FieldKind.choice, def: 'inside', choices: [('inside', 'Внутрь'), ('outside', 'Наружу')]),
    ]),
    OpSpec(FeatureType.draft, 'Уклон', [
      OpField('faces', 'Грани', FieldKind.faces, required: true, hint: 'боковые грани'),
      OpField('plane', 'Нейтральная плоскость', FieldKind.plane, def: 'origin/xy', hint: 'плоская грань или плоскость'),
      OpField('angle', 'Угол', FieldKind.angle, def: '3 deg'),
      OpField('flip', 'Обратное направление', FieldKind.toggle, def: false),
    ]),
    OpSpec(FeatureType.offsetFace, 'Сместить грань', [
      OpField('faces', 'Грани', FieldKind.faces, required: true, hint: 'плоские грани'),
      OpField('distance', 'Смещение', FieldKind.length, def: '1 mm'),
    ]),
    OpSpec(FeatureType.thicken, 'Придать толщину', [
      OpField('faces', 'Грани', FieldKind.faces, required: true, hint: 'грани тела'),
      OpField('thickness', 'Толщина', FieldKind.length, def: '2 mm'),
      OpField('direction', 'Сторона', FieldKind.choice, def: 'one', choices: [('one', 'В одну'), ('symmetric', 'Симметрично')]),
      OpField('operation', 'Результат', FieldKind.choice, def: 'new', choices: _ops),
    ]),
    OpSpec(FeatureType.scaleBody, 'Масштаб тела', [
      OpField('bodies', 'Тела', FieldKind.bodies, required: true, hint: 'тела'),
      OpField('point', 'Центр', FieldKind.point, def: 'origin', hint: 'вершина или центр кругового ребра'),
      OpField('nonuniform', 'По осям отдельно', FieldKind.toggle, def: false),
      OpField('scale', 'Масштаб', FieldKind.number, def: '2', when: _uniform),
      OpField('scale_x', 'Масштаб X', FieldKind.number, def: '1', when: _nonuniform),
      OpField('scale_y', 'Масштаб Y', FieldKind.number, def: '1', when: _nonuniform),
      OpField('scale_z', 'Масштаб Z', FieldKind.number, def: '1', when: _nonuniform),
    ]),
    OpSpec(FeatureType.loft, 'Лофт', [
      OpField('profiles', 'Профили по порядку', FieldKind.profiles, required: true, min: 2,
          hint: 'области чертежей или плоские грани, по порядку'),
      OpField('ruled', 'Прямые переходы', FieldKind.toggle, def: false),
      OpField('closed', 'Замкнуть', FieldKind.toggle, def: false),
      OpField('operation', 'Результат', FieldKind.choice, def: 'new', choices: _ops),
    ]),
    OpSpec(FeatureType.hole, 'Отверстие', [
      OpField('sketch', 'Центры — точки чертежа', FieldKind.sketch),
      OpField('type', 'Вид', FieldKind.choice, def: 'simple', choices: [
        ('simple', 'Простое'),
        ('counterbore', 'С цековкой'),
        ('countersink', 'С зенковкой'),
      ]),
      OpField('diameter', 'Диаметр', FieldKind.length, def: '5 mm'),
      OpField('extent', 'Глубина', FieldKind.choice, def: 'distance', choices: [('distance', 'На глубину'), ('through_all', 'Насквозь')]),
      OpField('depth', 'Глубина', FieldKind.length, def: '10 mm', when: _notThrough),
      OpField('tip_angle', 'Угол конца', FieldKind.angle, def: '118 deg', when: _notThrough),
      OpField('cb_diameter', 'Диаметр цековки', FieldKind.length, def: '9 mm', when: _cb),
      OpField('cb_depth', 'Глубина цековки', FieldKind.length, def: '3 mm', when: _cb),
      OpField('cs_diameter', 'Диаметр зенковки', FieldKind.length, def: '10 mm', when: _cs),
      OpField('cs_angle', 'Угол зенковки', FieldKind.angle, def: '90 deg', when: _cs),
      OpField('flip', 'По нормали чертежа', FieldKind.toggle, def: false),
    ]),
    OpSpec(FeatureType.coil, 'Пружина', [
      OpField('plane', 'Плоскость основания', FieldKind.plane, def: 'origin/xy', hint: 'плоская грань или плоскость'),
      OpField('position', 'Центр на плоскости (u, v)', FieldKind.position, def: [0.0, 0.0]),
      OpField('diameter', 'Диаметр', FieldKind.length, def: '20 mm'),
      OpField('pitch', 'Шаг', FieldKind.length, def: '5 mm'),
      OpField('turns', 'Витки', FieldKind.number, def: '5'),
      OpField('section', 'Диаметр сечения', FieldKind.length, def: '2 mm'),
      OpField('operation', 'Результат', FieldKind.choice, def: 'new', choices: _ops),
    ]),
    OpSpec(FeatureType.image, 'Фото на плоскости', [
      OpField('source', '', FieldKind.hidden),
      OpField('aspect', '', FieldKind.hidden, def: 1.0),
      OpField('plane', 'Плоскость', FieldKind.plane, def: 'origin/xy', hint: 'плоская грань или плоскость'),
      OpField('width', 'Ширина', FieldKind.length, def: '100 mm'),
      OpField('x', 'Сдвиг по X', FieldKind.length, def: '0 mm'),
      OpField('y', 'Сдвиг по Y', FieldKind.length, def: '0 mm'),
      OpField('angle', 'Поворот', FieldKind.angle, def: '0 deg'),
      OpField('opacity', 'Плотность', FieldKind.share, def: 0.6),
      OpField('flip', 'Зеркально', FieldKind.toggle, def: false),
    ]),
    OpSpec(FeatureType.pipe, 'Труба', [
      OpField('path', 'Путь', FieldKind.path, required: true, hint: 'рёбра или линии чертежей одной цепочкой'),
      OpField('diameter', 'Диаметр', FieldKind.length, def: '5 mm'),
      OpField('inner_diameter', 'Внутренний диаметр', FieldKind.length, def: '0 mm'),
      OpField('operation', 'Результат', FieldKind.choice, def: 'new', choices: _ops),
    ]),
    OpSpec(FeatureType.shadowCut, 'Вырез тенью', [
      OpField('bodies', 'Что резать', FieldKind.bodies, required: true, hint: 'тело, сквозь которое пройдёт свет'),
      OpField('light', 'Источник света', FieldKind.point, required: true, lights: true,
          hint: 'вершина, точка чертежа или источник света'),
      OpField('profiles', 'Рисунок тени', FieldKind.profiles, required: true, oneSketch: true,
          hint: 'области чертежа на стене, куда падает тень'),
      OpField('area', 'Выбранные области', FieldKind.choice, def: 'shadow', choices: [('shadow', 'Тень'), ('light', 'Свет')]),
      OpField('keep_bottom', 'Снизу (−Z)', FieldKind.length, def: '3 mm', half: true, section: 'Не трогать от края тела'),
      OpField('keep_top', 'Сверху (+Z)', FieldKind.length, def: '0 mm', half: true),
      OpField('keep_left', 'Слева (−X)', FieldKind.length, def: '0 mm', half: true),
      OpField('keep_right', 'Справа (+X)', FieldKind.length, def: '0 mm', half: true),
      OpField('keep_front', 'Спереди (−Y)', FieldKind.length, def: '0 mm', half: true),
      OpField('keep_back', 'Сзади (+Y)', FieldKind.length, def: '0 mm', half: true),
      OpField('loose', 'Отрезанные куски', FieldKind.choice, def: 'bridge', choices: [
        ('bridge', 'Держать перемычками'),
        ('remove', 'Убрать'),
        ('keep', 'Оставить'),
      ]),
      OpField('overhangs', 'Нависания при печати', FieldKind.choice, def: 'supports', choices: [
        ('supports', 'Поддержки'),
        ('bridges', 'Перемычки'),
        ('none', 'Не трогать'),
      ]),
      OpField('bridge_width', 'Толщина перемычки', FieldKind.length, def: '0.8 mm', when: _hasBars),
      OpField('support_gap', 'Зазор поддержки сверху и снизу', FieldKind.length, def: '0.2 mm', when: _supports),
      OpField('overhang_angle', 'Допустимый наклон от вертикали', FieldKind.angle, def: '60 deg', when: _hangs),
      OpField('bridge_span', 'Пролёт, который печатается без опоры', FieldKind.length, def: '10 mm', when: _hangs),
      OpField('print_up', 'Верх при печати', FieldKind.axis, def: 'origin/z', when: _hangs, hint: 'ось или ребро'),
      OpField('print_flip', 'Печатать вверх ногами', FieldKind.toggle, def: false, when: _hangs),
    ]),
    OpSpec(FeatureType.light, 'Источник света', [
      OpField('kind', 'Вид', FieldKind.choice, def: 'led', choices: [
        ('led', 'Светодиод'),
        ('candle', 'Свеча'),
        ('object', 'Тело модели'),
      ]),
      OpField('preset', 'Светодиод', FieldKind.choice, def: 'led5', when: _isLed, choices: [
        ('led3', '3 мм'),
        ('led5', '5 мм'),
        ('smd2835', 'SMD 2835'),
        ('smd5050', 'SMD 5050'),
        ('led1w', 'Мощный 1 Вт'),
        ('led3w', 'Мощный 3 Вт'),
        ('', 'Свой'),
      ]),
      OpField('preset', 'Свеча', FieldKind.choice, def: 'led5', when: _isCandle, choices: [
        ('tealight', 'Чайная'),
        ('pillar', 'Столбик'),
        ('', 'Своя'),
      ]),
      OpField('body', 'Тело', FieldKind.body, when: _isGlowing, required: true, hint: 'тело, которое будет светиться'),
      OpField('on', 'Включён', FieldKind.toggle, def: true),
      OpField('plane', 'Стоит на плоскости', FieldKind.plane, def: 'origin/xy', when: _isLamp, hint: 'плоская грань или плоскость'),
      OpField('x', 'Сдвиг X', FieldKind.length, def: '0 mm', when: _isLamp),
      OpField('y', 'Сдвиг Y', FieldKind.length, def: '0 mm', when: _isLamp),
      OpField('height', 'Высота над плоскостью', FieldKind.length, def: '50 mm', when: _isLamp),
      OpField('flip', 'Светит к плоскости', FieldKind.toggle, def: true, when: _isLed),
      OpField('tilt', 'Наклон', FieldKind.angle, def: '0 deg', when: _isLamp),
      OpField('turn', 'Поворот наклона', FieldKind.angle, def: '0 deg', when: _isLamp),
      OpField('shape', 'Светящая часть', FieldKind.choice, def: 'disc', when: _isLamp, shown: _isCustom, choices: [
        ('disc', 'Круг'),
        ('rect', 'Прямоугольник'),
        ('sphere', 'Шар'),
        ('cylinder', 'Цилиндр'),
      ]),
      OpField('diameter', 'Диаметр светящей части', FieldKind.length, def: '5 mm', when: _isLamp, shown: _isCustomRound),
      OpField('width', 'Ширина', FieldKind.length, def: '3 mm', when: _isLamp, shown: _isCustomRect),
      OpField('length', 'Длина', FieldKind.length, def: '3 mm', when: _isLamp, shown: _isCustomLong),
      OpField('holder_diameter', 'Диаметр подставки', FieldKind.length, def: '0 mm', when: _isLamp, shown: _isCustomCandle),
      OpField('holder_height', 'Высота подставки', FieldKind.length, def: '0 mm', when: _isLamp, shown: _isCustomCandle),
      OpField('beam', 'Угол света', FieldKind.angle, def: '30 deg', when: _isLamp, shown: _hasBeam),
      OpField('lumens', 'Яркость, лм', FieldKind.number, def: '2'),
      OpField('color', 'Цвет света', FieldKind.color, def: '#FFD9A8'),
      OpField('screen', 'Тень падает на', FieldKind.plane, def: 'origin/xy', hint: 'плоская грань или плоскость'),
      OpField('screen_size', 'Размер экрана (0 — сам)', FieldKind.length, def: '0 mm'),
    ]),
  ];
}

bool _supports(Map<String, Object?> v) => v['overhangs'] == 'supports';
bool _hangs(Map<String, Object?> v) => v['overhangs'] != 'none';
bool _hasBars(Map<String, Object?> v) => v['loose'] == 'bridge' || v['overhangs'] == 'bridges';

/// Типовые источники света: размеры и яркость обычных деталей этого вида, их
/// можно поправить под свою (в панели — «Свой»). Ключ — поле `preset`.
const lightPresets = <String, Map<String, Object?>>{
  'led3': {
    'kind': 'led', 'shape': 'disc', 'diameter': '3 mm', 'beam': '30 deg', 'lumens': '1', //
  },
  'led5': {
    'kind': 'led', 'shape': 'disc', 'diameter': '5 mm', 'beam': '30 deg', 'lumens': '2', //
  },
  'smd2835': {
    'kind': 'led', 'shape': 'rect', 'width': '2.8 mm', 'length': '3.5 mm', 'beam': '120 deg', 'lumens': '22', //
  },
  'smd5050': {
    'kind': 'led', 'shape': 'rect', 'width': '5 mm', 'length': '5 mm', 'beam': '120 deg', 'lumens': '18', //
  },
  'led1w': {
    'kind': 'led', 'shape': 'disc', 'diameter': '5 mm', 'beam': '120 deg', 'lumens': '100', //
  },
  'led3w': {
    'kind': 'led', 'shape': 'disc', 'diameter': '5 mm', 'beam': '120 deg', 'lumens': '200', //
  },
  'tealight': {
    'kind': 'candle', 'shape': 'cylinder', 'diameter': '6 mm', 'length': '12 mm', 'lumens': '5', //
    'holder_diameter': '38 mm', 'holder_height': '18 mm',
  },
  'pillar': {
    'kind': 'candle', 'shape': 'cylinder', 'diameter': '8 mm', 'length': '18 mm', 'lumens': '10', //
    'holder_diameter': '75 mm', 'holder_height': '100 mm',
  },
};

/// Поля нового источника вида [kind]: первый типовой, обычные место и цвет.
Map<String, Object?> lightKind(String kind) => switch (kind) {
      'candle' => {...lightPreset('tealight'), 'height': '0 mm', 'color': '#FFB46B'},
      'led' => {...lightPreset('led5'), 'height': '50 mm', 'color': '#FFD9A8'},
      _ => {'preset': '', 'lumens': '20'},
    };

/// Поля источника света, которые меняет выбор типа.
Map<String, Object?> lightPreset(String id) => {
      if (lightPresets[id]?['kind'] != 'candle') ...{'holder_diameter': '0 mm', 'holder_height': '0 mm'},
      ...?lightPresets[id],
      'preset': id,
    };

bool _isLed(Map<String, Object?> v) => v['kind'] == 'led';
bool _isCandle(Map<String, Object?> v) => v['kind'] == 'candle';
bool _isGlowing(Map<String, Object?> v) => v['kind'] == 'object';
bool _isLamp(Map<String, Object?> v) => !_isGlowing(v);
bool _isCustom(Map<String, Object?> v) => _isLamp(v) && !lightPresets.containsKey(v['preset']);
bool _isCustomRound(Map<String, Object?> v) => _isCustom(v) && !_shape(v, ['rect']);
bool _isCustomRect(Map<String, Object?> v) => _isCustom(v) && _shape(v, ['rect']);
bool _isCustomLong(Map<String, Object?> v) => _isCustom(v) && _shape(v, ['rect', 'cylinder']);
bool _isCustomCandle(Map<String, Object?> v) => _isCustom(v) && _isCandle(v);
bool _hasBeam(Map<String, Object?> v) => _isLamp(v) && _shape(v, ['disc', 'rect']);

bool _isBox(Map<String, Object?> v) => _shape(v, ['box']);
bool _hasHeight(Map<String, Object?> v) => _shape(v, ['box', 'cylinder', 'cone']);
bool _hasRadius(Map<String, Object?> v) => _shape(v, ['cylinder', 'sphere', 'torus', 'cone']);
bool _hasRadius2(Map<String, Object?> v) => _shape(v, ['torus', 'cone']);
bool _uniform(Map<String, Object?> v) => v['nonuniform'] != true;
bool _nonuniform(Map<String, Object?> v) => v['nonuniform'] == true;
bool _notThrough(Map<String, Object?> v) => v['extent'] != 'through_all';
bool _cb(Map<String, Object?> v) => v['type'] == 'counterbore';
bool _cs(Map<String, Object?> v) => v['type'] == 'countersink';
