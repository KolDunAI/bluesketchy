/// Вид и отображение в открытом окне: агент поворачивает камеру и меняет
/// режим у пользователя на экране. Саму модель это не меняет.
library;

import 'dart:async';
import 'dart:math' as math;

import '../model/model_view.dart' show Camera, ModelDisplay;
import '../state/section_state.dart';
import 'mcp_server.dart';
import 'model_render.dart' show kAgentViews;
import 'model_tools.dart' show ModelToolHost;

/// Открытый редактор; null — проект закрыт.
abstract class EditorViewHost {
  static EditorViewHost? current;

  Camera get camera;
  ModelDisplay get display;
  bool get inSketch;

  /// Точка мира в середине свободной от панелей части окна.
  List<double> get center;

  void setDisplay(ModelDisplay d);

  /// Включённый разрез; null — модель целая.
  SectionState? get section;

  /// Разрезать показанную модель плоскостью поперёк оси ([offset] —
  /// координата на ней); null — убрать разрез.
  void setSection(SectionKind? kind, {double? offset, bool? flip});

  /// Плавно повернуть камеру; завершается, когда она доехала. [dir] — откуда
  /// смотрим, [fit] — вписать модель, [center] — что поставить в середину,
  /// [zoom] — во сколько раз приблизить.
  Future<void> moveCamera({List<double>? dir, bool fit = false, List<double>? center, double zoom = 1});

  /// Чертёж закрыт, камера вернулась к модели.
  Future<void> modelShown();
}

const _displays = {
  'shaded': ModelDisplay.shaded,
  'hidden_edges': ModelDisplay.hiddenLines,
  'drawing': ModelDisplay.drawing,
  'no_edges': ModelDisplay.noEdges,
  'light': ModelDisplay.light,
};

double _r(double v) => (v * 1000).round() / 1000;

List<double>? _vec(Object? v, String name) {
  if (v == null) return null;
  if (v is List && v.length == 3 && v.every((x) => x is num && x.isFinite)) {
    return [for (final x in v) (x as num).toDouble()];
  }
  throw ArgumentError('$name: нужны три числа [x, y, z]');
}

McpTool viewTool(ModelToolHost host) => McpTool(
  'set_view',
  'Вид в открытом окне у пользователя: повернуть камеру, приблизить, вписать модель, сменить отображение. Модель не меняется. '
      'Открытый чертёж при повороте камеры закрывается с сохранением. Без полей возвращает текущий вид. '
      'Результат на экране показывает screenshot.',
  {
    'view': {'type': 'string', 'enum': kAgentViews.keys.toList(), 'description': 'стандартный вид: front — спереди, iso — изометрия'},
    'direction': {
      'type': 'array',
      'items': {'type': 'number'},
      'description': 'вместо view: [x, y, z] — с какой стороны смотреть, [0,-1,0] — спереди',
    },
    'fit': {'type': 'boolean', 'description': 'вписать всю модель; при смене вида по умолчанию true'},
    'center': {
      'type': 'array',
      'items': {'type': 'number'},
      'description': 'точка модели [x, y, z] в мм, которую поставить в середину',
    },
    'zoom': {'type': 'number', 'description': 'во сколько раз приблизить (меньше 1 — отдалить), после fit'},
    'display': {
      'type': 'string',
      'enum': _displays.keys.toList(),
      'description': 'shaded — обычный, hidden_edges — с невидимыми рёбрами, drawing — чертёж, no_edges — без рёбер, light — свет и тени от источников модели',
    },
    'section': {
      'type': 'object',
      'properties': {
        'axis': {'type': 'string', 'enum': ['x', 'y', 'z', 'off']},
        'offset': {'type': 'number', 'description': 'координата плоскости на оси, мм; по умолчанию середина модели'},
        'flip': {'type': 'boolean', 'description': 'false — снята сторона с большей координатой, true — с меньшей; по умолчанию ближняя к зрителю'},
      },
      'required': ['axis'],
      'description': 'разрез: посмотреть внутрь модели, сама модель не меняется; axis=off убирает',
    },
  },
  (a) async {
    EditorViewHost need() => EditorViewHost.current ?? (throw StateError('Проект не открыт'));
    need();
    // сначала все проверки: неверное поле не должно сменить вид наполовину
    var dir = _vec(a['direction'], 'direction');
    if (a['view'] != null) {
      if (dir != null) throw ArgumentError('Укажите что-то одно: view или direction');
      dir = kAgentViews[a['view']]?.$1 ?? (throw ArgumentError('нет вида "${a['view']}"; есть ${kAgentViews.keys.join(', ')}'));
    }
    if (dir != null) {
      final l = math.sqrt(dir[0] * dir[0] + dir[1] * dir[1] + dir[2] * dir[2]);
      if (l < 1e-9) throw ArgumentError('direction: нулевое направление');
      dir = [for (final x in dir) x / l];
    }
    final center = _vec(a['center'], 'center');
    final zoom = a['zoom'] ?? 1;
    if (zoom is! num || !(zoom > 0) || !zoom.isFinite) throw ArgumentError('zoom: нужно число больше нуля');
    final fit = a['fit'] ?? (dir != null);
    if (fit is! bool) throw ArgumentError('fit: нужно true или false');
    final display = a['display'] == null
        ? null
        : _displays[a['display']] ??
              (throw ArgumentError('нет отображения "${a['display']}"; есть ${_displays.keys.join(', ')}'));

    final sec = a['section'];
    SectionKind? axis;
    if (sec != null) {
      const axes = {'x': SectionKind.x, 'y': SectionKind.y, 'z': SectionKind.z, 'off': null};
      if (sec is! Map || !axes.containsKey(sec['axis'])) throw ArgumentError('section.axis: нужно x, y, z или off');
      if (sec['offset'] is! num? || sec['flip'] is! bool?) throw ArgumentError('section: offset — число, flip — true или false');
      axis = axes[sec['axis']];
    }

    final moves = dir != null || fit || center != null || zoom != 1;
    if ((moves || display != null || axis != null) && need().inSketch) {
      host.beforeEdit();
      await need().modelShown();
    }
    if (display != null) need().setDisplay(display);
    if (moves) await need().moveCamera(dir: dir, fit: fit, center: center, zoom: zoom.toDouble());
    // после поворота: снимается ближняя к зрителю сторона
    if (sec is Map) {
      need().setSection(axis, offset: (sec['offset'] as num?)?.toDouble(), flip: sec['flip'] as bool?);
    }

    final h = need();
    final c = h.camera, cp = math.cos(c.pitch);
    final d = [-math.sin(c.yaw) * cp, -math.cos(c.yaw) * cp, math.sin(c.pitch)];
    final named = kAgentViews.entries.where((e) {
      final v = e.value.$1, l = math.sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
      return [for (var i = 0; i < 3; i++) (v[i] / l - d[i]).abs()].every((x) => x < 1e-3);
    }).firstOrNull;
    return McpResult({
      'mode': h.inSketch ? 'sketch' : 'model',
      'view': named?.key,
      'direction': [for (final x in d) _r(x)],
      'center': [for (final x in h.center) _r(x)],
      'points_per_mm': _r(c.scale),
      'display': _displays.entries.firstWhere((e) => e.value == h.display).key,
      if (h.section case final s?) 'section': {'by': s.kind.name, 'offset': _r(s.offset), 'flip': s.flip},
    });
  },
  readOnly: true,
);
