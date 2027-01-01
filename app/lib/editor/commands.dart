import 'package:flutter/services.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../core/core_api.dart';
import '../model/model_view.dart' show ModelDisplay;
import '../state/editor_controller.dart';
import '../state/op_specs.dart';
import '../widgets/shape_icons.dart';

/// Команда редактора: одна для кнопки, пункта меню, горячей клавиши и окна
/// со списком клавиш (план UI: «действия общие для кнопок и клавиш»).
class Command {
  const Command({
    required this.id,
    required this.label,
    required this.icon,
    this.run,
    this.keys = const [],
    this.keyLabel,
    this.active = false,
    this.unavailable,
    this.group = '',
    this.shape,
    this.glyph,
    this.danger = false,
  });

  /// Текст вместо значка (число сторон и т. п.).
  final String? glyph;

  /// Разрушительное действие: тёмно-красная кнопка.
  final bool danger;

  /// Нарисованный значок (дуга, слот) вместо [icon].
  final ShapeIcon? shape;

  final String id;
  final String label;
  final IconData icon;
  final VoidCallback? run;
  final List<SingleActivator> keys;
  final String? keyLabel;
  final bool active;

  /// Почему недоступна (нет в API ядра этого этапа) — текст подсказки.
  final String? unavailable;
  final String group;

  bool get enabled => run != null && unavailable == null;
  String get tooltip {
    final k = keyLabel == null ? '' : ' ($keyLabel)';
    return unavailable == null ? '$label$k' : '$label — $unavailable';
  }
}

const kNeedsCore = 'появится вместе с функцией ядра';

/// Группа верхней панели (как в Fusion: кнопка с выпадающим списком).
class CommandGroup {
  const CommandGroup(
    this.title,
    this.icon,
    this.commands, {
    this.featured = const [],
    this.sections = const [],
    this.tab = '',
  });

  /// Группа ленты: крупные кнопки и меню с разделами и подменю.
  CommandGroup.ribbon(
    this.title,
    this.icon, {
    required this.tab,
    required this.featured,
    required this.sections,
  }) : commands = [
         for (final sec in sections)
           for (final it in sec.items) ...it.sub ?? [?it.cmd],
       ];
  final String title;
  final IconData icon;
  final List<Command> commands;

  /// Крупные кнопки на ленте.
  final List<Command> featured;

  /// Меню группы (по ▾): разделы с подменю.
  final List<MenuSection> sections;

  /// Вкладка ленты.
  final String tab;
}

/// Раздел меню группы ленты.
class MenuSection {
  const MenuSection(this.items, {this.title});
  final String? title;
  final List<MenuEntry> items;
}

/// Пункт меню: команда или подменю.
class MenuEntry {
  const MenuEntry(Command this.cmd) : sub = null, label = '', icon = null;
  const MenuEntry.sub(this.label, this.icon, List<Command> this.sub)
    : cmd = null;
  final Command? cmd;
  final List<Command>? sub;
  final String label;
  final IconData? icon;
}

IconData toolIcon(SketchTool t) => switch (t) {
  SketchTool.select => Icons.near_me_outlined,
  SketchTool.line => Icons.show_chart,
  SketchTool.lineMid => TablerIcons.separator_vertical,
  SketchTool.rect2pt => Icons.crop_square,
  SketchTool.rectCenter => Icons.center_focus_strong_outlined,
  SketchTool.rect3pt => Icons.rotate_90_degrees_cw_outlined,
  SketchTool.circleCenter => Icons.radio_button_unchecked,
  SketchTool.circle2pt => Icons.panorama_fish_eye,
  SketchTool.circle3pt => Icons.blur_circular,
  SketchTool.arc3pt => Icons.architecture,
  SketchTool.arcCenter => Icons.pie_chart_outline,
  SketchTool.polygon => Icons.hexagon_outlined,
  SketchTool.slot => Icons.toggle_off_outlined,
  SketchTool.arcSlot => Icons.rotate_right,
  SketchTool.point => Icons.fiber_manual_record_outlined,
  SketchTool.ellipse => TablerIcons.oval_vertical,
  SketchTool.spline => TablerIcons.vector_spline,
  SketchTool.conic => TablerIcons.vector_bezier_2,
  SketchTool.dimension => Icons.straighten,
};

ShapeIcon? toolShape(SketchTool t) => switch (t) {
  SketchTool.arc3pt => ShapeIcon.arc3pt,
  SketchTool.arcCenter => ShapeIcon.arcCenter,
  SketchTool.slot => ShapeIcon.slot,
  SketchTool.arcSlot => ShapeIcon.arcSlot,
  _ => null,
};

String toolLabel(SketchTool t) => switch (t) {
  SketchTool.select => 'Выбор',
  SketchTool.line => 'Линия',
  SketchTool.lineMid => 'Отрезок от середины',
  SketchTool.rect2pt => 'Прямоугольник по углам',
  SketchTool.rectCenter => 'Прямоугольник от центра',
  SketchTool.rect3pt => 'Повёрнутый прямоугольник',
  SketchTool.circleCenter => 'Окружность: центр и радиус',
  SketchTool.circle2pt => 'Окружность по 2 точкам',
  SketchTool.circle3pt => 'Окружность по 3 точкам',
  SketchTool.arc3pt => 'Дуга по 3 точкам',
  SketchTool.arcCenter => 'Дуга от центра',
  SketchTool.polygon => 'Многоугольник',
  SketchTool.slot => 'Слот',
  SketchTool.arcSlot => 'Дуговой слот',
  SketchTool.point => 'Точка',
  SketchTool.ellipse => 'Эллипс',
  SketchTool.spline => 'Сплайн',
  SketchTool.conic => 'Коническая кривая',
  SketchTool.dimension => 'Размер',
};

String constraintLabel(SkConstraintType t) => switch (t) {
  SkConstraintType.coincident => 'Совпадение',
  SkConstraintType.horizontal => 'Горизонтально',
  SkConstraintType.vertical => 'Вертикально',
  SkConstraintType.parallel => 'Параллельно',
  SkConstraintType.perpendicular => 'Перпендикулярно',
  SkConstraintType.tangent => 'Касательно',
  SkConstraintType.equal => 'Равны',
  SkConstraintType.concentric => 'Концентрично',
  SkConstraintType.midpoint => 'Середина',
  SkConstraintType.symmetric => 'Симметрично',
  SkConstraintType.collinear => 'Коллинеарно',
  SkConstraintType.pointOnCurve => 'Точка на кривой',
  SkConstraintType.fix => 'Зафиксировать',
  SkConstraintType.smooth => 'Гладкость G2',
  SkConstraintType.angle => 'Угол',
  _ => 'Размер',
};

IconData constraintIcon(SkConstraintType t) => switch (t) {
  SkConstraintType.coincident => Icons.adjust,
  SkConstraintType.horizontal => Icons.horizontal_rule,
  SkConstraintType.vertical => Icons.more_vert,
  SkConstraintType.parallel => Icons.drag_handle,
  SkConstraintType.perpendicular => Icons.turn_right,
  SkConstraintType.tangent => Icons.trip_origin,
  SkConstraintType.equal => Icons.drag_handle_outlined,
  SkConstraintType.concentric => Icons.album_outlined,
  SkConstraintType.midpoint => Icons.change_history,
  SkConstraintType.symmetric => Icons.compare_arrows,
  SkConstraintType.collinear => Icons.linear_scale,
  SkConstraintType.pointOnCurve => Icons.gps_fixed,
  SkConstraintType.fix => Icons.lock_outline,
  SkConstraintType.angle => Icons.square_foot,
  _ => Icons.straighten,
};

/// Все команды текущего состояния редактора.
class EditorCommands {
  EditorCommands(
    this.c, {
    this.onCopy,
    this.onPolygonSides,
    required this.onAccept,
    required this.onExport,
    required this.onShortcuts,
    required this.onSettings,
    required this.onFit,
    this.onRealSize,
    required this.onBack,
    this.onBrowser,
    this.onAgent,
    this.agentOpen = false,
    this.onParams,
    this.onSliders,
    this.onSection,
    this.browserOpen = false,
    this.onDrawing,
    this.onExportStl,
    this.onExport3mf,
    this.onPicture,
    this.onImage,
    this.onModelText,
    this.onProjectFile,
    this.onCycleDisplay,
    this.onShowLight,
    this.display = ModelDisplay.shaded,
  });

  final EditorController c;

  /// Диалог копий: 'mirror', 'circular', 'grid'.
  final void Function(String kind)? onCopy;
  final VoidCallback? onPolygonSides;
  final VoidCallback onAccept;
  final VoidCallback onExport;
  final VoidCallback onShortcuts;
  final VoidCallback onSettings;
  final VoidCallback onFit;

  /// Натуральная величина на экране (калибровка).
  final VoidCallback? onRealSize;

  /// Сменить отображение модели по кругу (Shift+V).
  final VoidCallback? onCycleDisplay;

  /// Показать модель освещённой её источниками.
  final VoidCallback? onShowLight;
  final ModelDisplay display;
  final VoidCallback onBack;

  /// Браузер модели и таблица параметров (выдвижная панель слева).
  final VoidCallback? onBrowser;

  /// null — панели агента нет.
  final VoidCallback? onAgent;
  final bool agentOpen;
  final VoidCallback? onParams;

  /// Меню слайдеров поверх модели.
  final VoidCallback? onSliders;

  /// Включить или убрать разрез.
  final VoidCallback? onSection;
  final bool browserOpen;

  /// Лист с видами модели.
  final VoidCallback? onDrawing;
  final VoidCallback? onExportStl;
  final VoidCallback? onExport3mf;

  /// Картинка в чертёж; id — настроить уже вставленную (0 — новая).
  final void Function(int picture)? onPicture;

  /// Фото на плоскость как образец.
  final VoidCallback? onImage;

  Command get picture => Command(
    id: 'picture',
    label: 'Картинка в чертёж',
    icon: Icons.image_search,
    keyLabel: 'Shift+P',
    keys: const [SingleActivator(LogicalKeyboardKey.keyP, shift: true)],
    run: onPicture == null || (!sketch && c.inOperation)
        ? null
        : () => onPicture!(0),
  );

  Command get editPicture => Command(
    id: 'editPicture',
    label: 'Изменить картинку',
    icon: Icons.tune,
    run: onPicture == null || c.selectedPicture == null
        ? null
        : () => onPicture!(c.selectedPicture!.id),
  );

  Command get unlinkPicture => Command(
    id: 'unlinkPicture',
    label: 'Сделать линии картинки обычными',
    icon: Icons.link_off,
    run: c.selectedPicture == null ? null : c.unlinkSelectedPicture,
  );

  Command get image => Command(
    id: 'image',
    label: 'Фото на плоскость',
    icon: Icons.add_photo_alternate_outlined,
    run: onImage == null || sketch || c.inOperation ? null : onImage,
  );

  /// Текстовое описание модели (история, параметры, чертежи).
  final VoidCallback? onModelText;

  /// Сохранить файл проекта .bsk наружу (передать модель, ИИ через MCP).
  final VoidCallback? onProjectFile;

  Command get modelText => Command(
    id: 'modelText',
    label: 'Модель текстом',
    icon: Icons.notes,
    keyLabel: 'Ctrl+Shift+T',
    keys: const [
      SingleActivator(LogicalKeyboardKey.keyT, control: true, shift: true),
    ],
    run: onModelText,
  );

  Command get projectFile => Command(
    id: 'projectFile',
    label: 'Файл проекта (.bsk)…',
    icon: Icons.save_alt,
    keyLabel: 'Ctrl+Shift+S',
    keys: const [
      SingleActivator(LogicalKeyboardKey.keyS, control: true, shift: true),
    ],
    run: onProjectFile,
  );

  /// Покраска: объект, операция, грани, высота (0.30).
  Command get paint => Command(
    id: 'paint',
    label: 'Покраска',
    icon: Icons.format_paint_outlined,
    keyLabel: 'Shift+C',
    keys: const [SingleActivator(LogicalKeyboardKey.keyC, shift: true)],
    active: c.painting,
    run: sketch || c.inOperation || c.bodyCount == 0
        ? null
        : () => c.painting ? c.stopPainting() : c.startPainting(),
  );

  /// Цветной 3MF: по части на каждый цвет.
  Command get export3mf => Command(
    id: 'export3mf',
    label: 'Экспорт 3MF с цветами',
    icon: Icons.palette_outlined,
    run: sketch || c.inOperation || c.bodyCount == 0 || c.exportJob != null
        ? null
        : onExport3mf,
  );

  /// Экспорт тел в STL (выбранных или всех видимых).
  Command get exportStl => Command(
    id: 'exportStl',
    label: c.pickedBodyIds.isEmpty
        ? 'Экспорт STL'
        : 'Экспорт STL (выбрано тел: ${c.pickedBodyIds.length})',
    icon: Icons.file_download_outlined,
    keyLabel: 'Ctrl+Shift+E',
    keys: const [
      SingleActivator(LogicalKeyboardKey.keyE, control: true, shift: true),
    ],
    run: sketch || c.inOperation || c.bodyCount == 0 || c.exportJob != null
        ? null
        : onExportStl,
  );

  Command get drawing => Command(
    id: 'drawing',
    label: 'Лист с видами',
    icon: Icons.description_outlined,
    keyLabel: 'Shift+D',
    keys: const [SingleActivator(LogicalKeyboardKey.keyD, shift: true)],
    run: sketch || c.inOperation || c.bodyCount == 0 ? null : onDrawing,
  );

  bool get sketch => c.mode == EditorMode.sketch;

  Command tool(
    SketchTool t, {
    String? group,
    String? key,
    LogicalKeyboardKey? k,
  }) => Command(
    id: 'tool.${t.name}',
    label: toolLabel(t),
    icon: toolIcon(t),
    shape: toolShape(t),
    active: c.tool == t,
    keyLabel: key,
    keys: k == null ? const [] : [SingleActivator(k)],
    run: () => c.setTool(t, group: group),
    group: group ?? '',
  );

  /// Основная команда группы: последний выбранный вариант.
  Command variant(
    String group,
    List<SketchTool> tools, {
    String? key,
    LogicalKeyboardKey? k,
  }) {
    final t = c.groupVariant[group] ?? tools.first;
    final active = tools.contains(c.tool);
    return Command(
      id: 'group.$group',
      label: group,
      icon: toolIcon(active ? c.tool : t),
      shape: toolShape(active ? c.tool : t),
      active: active,
      keyLabel: key,
      keys: k == null ? const [] : [SingleActivator(k)],
      run: () => c.setTool(active ? c.tool : t, group: group),
      group: group,
    );
  }

  /// Группы фигур с вариантами построения.
  static const shapeGroups = <String, List<SketchTool>>{
    'Прямоугольник': rectTools,
    'Окружность': circleTools,
    'Дуга': arcTools,
    'Слот': [SketchTool.slot, SketchTool.arcSlot],
  };

  static String? groupOf(SketchTool t) {
    for (final e in shapeGroups.entries) {
      if (e.value.contains(t)) return e.key;
    }
    return null;
  }

  /// Варианты группы — для круговой раскладки вокруг кнопки.
  List<Command> variantsOf(String group) => [
    for (final t in shapeGroups[group]!) tool(t, group: group),
  ];

  Command get selectTool => Command(
    id: 'selectPanel',
    label: 'Выделение',
    icon: Icons.near_me_outlined,
    keyLabel: 'S',
    active: c.selectionToolActive && !c.inOperation,
    run: c.openSelectPanel,
  );

  Command get cancelTool => Command(
    id: 'cancelTool',
    label: 'Отменить инструмент — к курсору',
    icon: Icons.close,
    danger: true,
    keyLabel: 'Esc',
    run: c.cancelTool,
  );

  static const rectTools = [
    SketchTool.rect2pt,
    SketchTool.rectCenter,
    SketchTool.rect3pt,
  ];
  static const circleTools = [
    SketchTool.circleCenter,
    SketchTool.circle2pt,
    SketchTool.circle3pt,
  ];
  static const arcTools = [SketchTool.arc3pt, SketchTool.arcCenter];

  Command get undo => Command(
    id: 'undo',
    label: 'Отменить',
    icon: Icons.undo,
    keyLabel: 'Ctrl+Z',
    keys: const [
      SingleActivator(LogicalKeyboardKey.keyZ, control: true),
      SingleActivator(LogicalKeyboardKey.keyZ, meta: true),
    ],
    run: c.canUndo || c.placed.isNotEmpty ? c.undo : null,
  );

  Command get redo => Command(
    id: 'redo',
    label: 'Повторить',
    icon: Icons.redo,
    keyLabel: 'Ctrl+Shift+Z',
    keys: const [
      SingleActivator(LogicalKeyboardKey.keyZ, control: true, shift: true),
      SingleActivator(LogicalKeyboardKey.keyY, control: true),
      SingleActivator(LogicalKeyboardKey.keyZ, meta: true, shift: true),
    ],
    run: c.canRedo ? c.redo : null,
  );

  Command get transition => sketch
      ? Command(
          id: 'accept',
          label: 'Принять чертёж → к модели',
          icon: Icons.view_in_ar,
          keyLabel: 'Ctrl+Enter',
          keys: const [
            SingleActivator(LogicalKeyboardKey.enter, control: true),
          ],
          run: c.inOperation ? null : onAccept,
        )
      : Command(
          id: 'toSketch',
          label: 'К чертежу',
          icon: Icons.draw_outlined,
          keyLabel: 'Ctrl+Enter',
          keys: const [
            SingleActivator(LogicalKeyboardKey.enter, control: true),
          ],
          run: c.inOperation ? null : c.toSketch,
        );

  Command get construction => Command(
    id: 'construction',
    label: c.selection.isNotEmpty
        ? 'Сплошная / пунктир для выбранного'
        : 'Пунктир (вспомогательная)',
    icon: Icons.more_horiz,
    active: c.selection.isEmpty
        ? c.construction
        : c.selection.every((id) => c.sketch.entity(id)?.construction ?? false),
    keyLabel: 'X',
    keys: const [SingleActivator(LogicalKeyboardKey.keyX)],
    run: c.toggleConstruction,
  );

  Command get snapObjects => Command(
    id: 'snapObjects',
    label: 'Привязка к объектам',
    icon: Icons.my_location,
    active: c.snapObjects,
    run: () => c.setSnapObjects(!c.snapObjects),
  );

  Command get snapGrid => Command(
    id: 'snapGrid',
    label: 'Привязка к сетке',
    icon: Icons.grid_4x4,
    active: c.snapGrid,
    run: () => c.setSnapGrid(!c.snapGrid),
  );

  Command get dimFields => Command(
    id: 'dimFields',
    label: 'Поля размеров',
    icon: Icons.pin_outlined,
    active: c.showDimensionFields,
    run: () => c.setShowDimensionFields(!c.showDimensionFields),
  );

  Command get clearSelection => Command(
    id: 'clearSelection',
    label: 'Снять выделение',
    icon: Icons.deselect,
    keyLabel: 'Esc',
    danger: true,
    run: c.selection.isNotEmpty || c.modelPicks.isNotEmpty
        ? c.clearSelection
        : null,
  );

  /// Режимы выделения рамкой: новое, добавить, вычесть, пересечь, XOR.
  List<Command> get selectModes => [
    for (final (m, label, icon) in const [
      (SelectMode.replace, 'Новое выделение', Icons.crop_square),
      (
        SelectMode.add,
        'Добавить к выделению (Shift)',
        Icons.library_add_outlined,
      ),
      (
        SelectMode.subtract,
        'Вычесть из выделения (Alt)',
        Icons.remove_circle_outline,
      ),
      (SelectMode.intersect, 'Пересечение с выделением', Icons.join_inner),
      (SelectMode.xor, 'Исключающее (XOR)', Icons.join_full),
    ])
      Command(
        id: 'selMode.${m.name}',
        label: label,
        icon: icon,
        active: c.selectMode == m,
        run: () => c.setSelectMode(m),
      ),
  ];

  /// Режимы сложения выделений в 3D (рядом с фильтрами рёбер/граней/тел).
  List<Command> get modelSelectModes => [
    for (final (m, label, icon) in const [
      (
        SelectMode.replace,
        'Новое выделение: касание заменяет выбор',
        Icons.crop_square,
      ),
      (SelectMode.add, 'Добавить к выделению', Icons.library_add_outlined),
      (
        SelectMode.subtract,
        'Вычесть из выделения',
        Icons.remove_circle_outline,
      ),
      (SelectMode.intersect, 'Пересечение с выделением', Icons.join_inner),
      (
        SelectMode.xor,
        'Исключающее (XOR): касание включает и выключает',
        Icons.join_full,
      ),
    ])
      Command(
        id: 'modelSelMode.${m.name}',
        label: label,
        icon: icon,
        active: c.modelSelectMode == m,
        run: () => c.setModelSelectMode(m),
      ),
  ];

  /// Выделение во время операции (панель под окном операции): инструмент
  /// выделения всегда активен.
  Command get opSelectTool => Command(
    id: 'opSelect',
    label: switch (c.operation?.type) {
      FeatureType.fillet ||
      FeatureType.chamfer => 'Выделение: касайтесь рёбер модели',
      FeatureType.plane => 'Выделение: коснитесь плоской грани',
      FeatureType.revolve => 'Выделение: коснитесь линии — оси вращения',
      _ => 'Выделение: коснитесь контура',
    },
    icon: Icons.near_me_outlined,
    active: true,
    run: () {},
  );

  List<Command> get opSelectModes => [
    for (final (m, label, icon) in const [
      (
        SelectMode.replace,
        'Новое выделение: касание заменяет выбор',
        Icons.crop_square,
      ),
      (SelectMode.add, 'Добавить к выделению', Icons.library_add_outlined),
      (
        SelectMode.subtract,
        'Вычесть из выделения',
        Icons.remove_circle_outline,
      ),
      (SelectMode.intersect, 'Пересечение с выделением', Icons.join_inner),
      (
        SelectMode.xor,
        'Исключающее (XOR): касание включает и выключает',
        Icons.join_full,
      ),
    ])
      Command(
        id: 'opSelMode.${m.name}',
        label: label,
        icon: icon,
        active: c.opSelectMode == m,
        run: () => c.setOpSelectMode(m),
      ),
  ];

  /// Что выбирает касание при скруглении/фаске: рёбра, грани (их рёбра).
  List<Command> get opSelectFilters => [
    for (final (bit, label, icon) in const [
      (
        SelectFilter.edges,
        'Касание выбирает рёбра; двойное — путь',
        Icons.timeline,
      ),
      (
        SelectFilter.contours,
        'Касание по грани выбирает все её рёбра',
        Icons.pentagon_outlined,
      ),
    ])
      Command(
        id: 'opSelFilter.$bit',
        label: label,
        icon: icon,
        active: c.opSelectFilter & bit != 0,
        run: () => c.toggleOpSelectFilter(bit),
      ),
  ];

  /// Фильтры выделения (кнопки слева сверху). Чертёж: линии, точки.
  /// Модель: рёбра, грани, тела.
  List<Command> get selectionFilters => c.mode == EditorMode.sketch
      ? [
          Command(
            id: 'flt.lines',
            label: 'Выделять линии и контуры',
            icon: Icons.timeline,
            active: c.sketchLinesOn,
            run: c.toggleSketchLines,
          ),
          Command(
            id: 'flt.points',
            label: 'Выделять точки и вершины',
            icon: TablerIcons.point_filled,
            active: c.sketchPointsOn,
            run: c.toggleSketchPoints,
          ),
          Command(
            id: 'flt.dims',
            label: 'Выделять размеры',
            icon: Icons.straighten,
            active: c.sketchDimsOn,
            run: c.toggleSketchDims,
          ),
          Command(
            id: 'flt.constraints',
            label: 'Выделять ограничения',
            icon: constraintIcon(SkConstraintType.perpendicular),
            active: c.sketchConstraintsOn,
            run: c.toggleSketchConstraints,
          ),
        ]
      : [
          for (final (bit, label, icon) in const [
            (ModelFilter.edges, 'Выделять рёбра', Icons.timeline),
            (
              ModelFilter.faces,
              'Выделять грани (поверхности)',
              Icons.crop_square,
            ),
            (
              ModelFilter.bodies,
              'Выделять тела целиком',
              Icons.view_in_ar_outlined,
            ),
            (
              ModelFilter.sketches,
              'Выделять области и линии чертежей',
              Icons.draw_outlined,
            ),
          ])
            Command(
              id: 'flt.m$bit',
              label: label,
              icon: icon,
              active: c.modelFilter & bit != 0,
              run: () => c.toggleModelFilter(bit),
            ),
        ];

  Command get opClearSelection => Command(
    id: 'opClearSelection',
    label: 'Снять выделение',
    icon: Icons.deselect,
    run: c.opHasSelection ? c.clearOpSelection : null,
  );

  /// Что выбирает рамка: рёбра (кривые), грани (замкнутые контуры), вершины.
  List<Command> get selectFilters => [
    for (final (bit, label, icon) in const [
      (SelectFilter.edges, 'Рамка выбирает рёбра (кривые)', Icons.timeline),
      (
        SelectFilter.contours,
        'Рамка выбирает грани (замкнутые контуры)',
        Icons.pentagon_outlined,
      ),
      (
        SelectFilter.vertices,
        'Рамка выбирает вершины (точки)',
        TablerIcons.point_filled,
      ),
    ])
      Command(
        id: 'selFilter.$bit',
        label: label,
        icon: icon,
        active: c.selectFilter & bit != 0,
        run: () => c.toggleSelectFilter(bit),
      ),
  ];

  Command get glyphs => Command(
    id: 'glyphs',
    label: switch (c.glyphs) {
      GlyphVisibility.all => 'Значки ограничений: все',
      GlyphVisibility.selected => 'Значки ограничений: у выбранного',
      GlyphVisibility.hidden => 'Значки ограничений: скрыты',
    },
    icon: c.glyphs == GlyphVisibility.hidden
        ? Icons.visibility_off_outlined
        : Icons.visibility_outlined,
    active: c.glyphs != GlyphVisibility.hidden,
    run: () => c.setGlyphs(GlyphVisibility.values[(c.glyphs.index + 1) % 3]),
  );

  /// Зеркало, круговой и прямоугольный массив выбранного (диалог).
  Command get mirror => Command(
    id: 'mirror',
    label: 'Зеркало',
    icon: Icons.flip,
    keyLabel: 'Shift+M',
    keys: const [SingleActivator(LogicalKeyboardKey.keyM, shift: true)],
    run: _hasCurves && onCopy != null ? () => onCopy!('mirror') : null,
  );

  Command get patternCircular => Command(
    id: 'patternCircular',
    label: 'Круговой массив',
    icon: Icons.motion_photos_on_outlined,
    run: _hasCurves && onCopy != null ? () => onCopy!('circular') : null,
  );

  Command get patternGrid => Command(
    id: 'patternGrid',
    label: 'Прямоугольный массив',
    icon: Icons.apps,
    run: _hasCurves && onCopy != null ? () => onCopy!('grid') : null,
  );

  Command get patternPath => Command(
    id: 'patternPath',
    label: 'Массив по пути (последним выберите путь)',
    icon: Icons.timeline,
    run: _hasCurves && onCopy != null ? () => onCopy!('path') : null,
  );

  Command get unlinkPattern {
    final p = c.selectedPattern;
    return Command(
      id: 'unlinkPattern',
      label: p == null
          ? 'Разорвать связь массива'
          : 'Разорвать связь массива (${p.copies.length + 1} экз.)',
      icon: Icons.link_off,
      run: p == null ? null : c.unlinkSelectedPattern,
    );
  }

  Command get editPattern {
    final p = c.editablePattern;
    return Command(
      id: 'editPattern',
      label: 'Изменить массив',
      icon: Icons.tune,
      run: p == null || c.arrayEdit != null ? null : () => c.editArray(p),
    );
  }

  bool get _hasCurves =>
      c.selection.any((id) => c.sketch.entity(id)?.isCurve ?? false);

  /// Многоугольник: число сторон и способ построения.
  Command get polygonSides => Command(
    id: 'polygonSides',
    label: 'Число сторон: ${c.polygonSides} (нажмите, чтобы ввести)',
    icon: Icons.hexagon_outlined,
    glyph: '${c.polygonSides}',
    run: () => onPolygonSides?.call(),
  );

  Command get polygonInscribed => Command(
    id: 'polygonInscribed',
    label: c.polygonInscribed
        ? 'Вписанный (по вершине)'
        : 'Описанный (по середине стороны)',
    icon: c.polygonInscribed
        ? Icons.radio_button_checked
        : Icons.radio_button_unchecked,
    active: c.polygonInscribed,
    run: c.togglePolygonInscribed,
  );

  Command get delete => Command(
    id: 'delete',
    label: 'Удалить',
    icon: Icons.delete_outline,
    danger: true,
    keyLabel: 'Delete',
    keys: const [
      SingleActivator(LogicalKeyboardKey.delete),
      SingleActivator(LogicalKeyboardKey.backspace),
    ],
    run: c.selection.isEmpty ? null : c.deleteSelection,
  );

  Command get dimension =>
      tool(SketchTool.dimension, key: 'D', k: LogicalKeyboardKey.keyD);

  Command constraint(SkConstraintType t) => Command(
    id: 'con.${t.name}',
    label: constraintLabel(t),
    icon: constraintIcon(t),
    run: c.applicable.contains(t) ? () => c.applyConstraint(t) : null,
    unavailable: c.applicable.contains(t) || c.selection.isNotEmpty
        ? null
        : 'выберите элементы',
  );

  Command get extrude => Command(
    id: 'extrude',
    label: 'Выдавить',
    icon: Icons.unfold_more_double,
    keyLabel: 'E',
    keys: const [SingleActivator(LogicalKeyboardKey.keyE)],
    run: _profileOp((id, profs) => c.startExtrude(id, profs)),
  );

  Command get newSketch {
    final face = sketch ? null : c.pickedPlanarFace;
    return Command(
      id: 'newSketch',
      label: face != null ? 'Чертёж на грани' : 'Новый чертёж',
      icon: Icons.note_add_outlined,
      keyLabel: 'Shift+S',
      keys: const [SingleActivator(LogicalKeyboardKey.keyS, shift: true)],
      run: c.inOperation || c.session != null
          ? null
          : face != null
          ? () => c.newSketch(plane: face.ref)
          : () => c.newSketch(),
    );
  }

  Command get revolve => Command(
    id: 'revolve',
    label: 'Вращение',
    icon: Icons.threesixty,
    keyLabel: 'V',
    keys: const [SingleActivator(LogicalKeyboardKey.keyV)],
    run: _profileOp((id, profs) => c.startRevolve(id, profs)),
  );

  Command get plane => Command(
    id: 'plane',
    label: 'Плоскость на грани',
    icon: Icons.layers_outlined,
    keyLabel: 'P',
    keys: const [SingleActivator(LogicalKeyboardKey.keyP)],
    run: c.inOperation || c.bodyCount == 0 ? null : c.startPlane,
  );

  Command get fillet => Command(
    id: 'fillet',
    label: 'Скругление',
    icon: Icons.rounded_corner,
    keyLabel: 'F',
    keys: const [SingleActivator(LogicalKeyboardKey.keyF)],
    run: c.inOperation || c.bodyCount == 0
        ? null
        : () => c.startEdgeOp(FeatureType.fillet),
  );

  Command get measure => Command(
    id: 'measure',
    label: 'Измерить: длина, площадь, расстояние, угол',
    icon: Icons.square_foot,
    keyLabel: 'I',
    keys: const [SingleActivator(LogicalKeyboardKey.keyI)],
    active: c.measuring,
    run: c.mode == EditorMode.sketch
        ? c.toggleMeasure
        : c.inOperation || c.bodyCount == 0
        ? null
        : c.toggleMeasure,
  );

  Command get section => Command(
    id: 'section',
    label: 'Разрез',
    icon: TablerIcons.slice,
    keyLabel: 'Shift+X',
    keys: const [SingleActivator(LogicalKeyboardKey.keyX, shift: true)],
    active: c.section != null || c.sectionPick != null,
    run: c.bodyCount == 0 ? null : onSection,
  );

  Command get boolean => Command(
    id: 'boolean',
    label: 'Булева операция',
    icon: Icons.join_full,
    keyLabel: 'B',
    keys: const [SingleActivator(LogicalKeyboardKey.keyB)],
    run: c.inOperation || c.bodyCount < 2 ? null : c.startBoolean,
  );

  Command get move => Command(
    id: 'move',
    label: 'Переместить тело',
    icon: Icons.open_with,
    keyLabel: 'M',
    keys: const [SingleActivator(LogicalKeyboardKey.keyM)],
    run: c.inOperation || c.bodyCount == 0 ? null : c.startMove,
  );

  Command get rotateBody => Command(
    id: 'rotateBody',
    label: 'Повернуть тело',
    icon: Icons.rotate_90_degrees_ccw,
    keyLabel: 'Shift+O',
    keys: const [SingleActivator(LogicalKeyboardKey.keyO, shift: true)],
    run: c.inOperation || c.bodyCount == 0 ? null : c.startRotate,
  );

  Command get sweep => Command(
    id: 'sweep',
    label: 'Выдавить по пути',
    icon: Icons.gesture,
    run: _profileOp((id, profs) => c.startSweep(id, profs)),
  );

  Command get split => Command(
    id: 'split',
    label: 'Разделить тело',
    icon: Icons.vertical_split_outlined,
    run: c.inOperation || c.bodyCount == 0
        ? null
        : () => c.startBodyOp(FeatureType.splitBody),
  );

  Command get patternLinear => Command(
    id: 'patternLinear',
    label: 'Линейный массив тел',
    icon: Icons.view_week_outlined,
    run: c.inOperation || c.bodyCount == 0
        ? null
        : () => c.startBodyOp(FeatureType.patternLinear),
  );

  Command get patternCircularBody => Command(
    id: 'patternCircularBody',
    label: 'Круговой массив тел',
    icon: Icons.radar,
    run: c.inOperation || c.bodyCount == 0
        ? null
        : () => c.startBodyOp(FeatureType.patternCircular),
  );

  Command get patternPathBody => Command(
    id: 'patternPathBody',
    label: 'Массив тел по пути',
    icon: Icons.timeline,
    run: c.inOperation || c.bodyCount == 0
        ? null
        : () => c.startBodyOp(FeatureType.patternPath),
  );

  Command get mirrorBody => Command(
    id: 'mirrorBody',
    label: 'Зеркало тела',
    icon: Icons.flip,
    run: c.inOperation || c.bodyCount == 0
        ? null
        : () => c.startBodyOp(FeatureType.mirrorBody),
  );

  /// Операция по таблице полей (ядро 0.14).
  Command spec(
    FeatureType t,
    String id,
    String label,
    IconData icon, {
    Map<String, Object?> preset = const {},
  }) => Command(
    id: id,
    label: label,
    icon: icon,
    run: c.inOperation || OpSpec.of(t) == null
        ? null
        : () => c.startSpec(OpSpec.of(t)!, preset: preset),
  );

  /// Правка чертежа (0.16).
  Command edit(String t, String label, IconData icon) => Command(
    id: 'sk.$t',
    label: label,
    icon: icon,
    active: c.editTool == t,
    run: !sketch || c.session == null
        ? null
        : () => c.editTool == t ? c.cancelTool() : c.setEditTool(t),
  );

  Command get skTrim => edit('trim', 'Обрезать', TablerIcons.scissors);
  Command get skExtend =>
      edit('extend', 'Удлинить', TablerIcons.arrow_bar_right);
  Command get skBreak =>
      edit('break', 'Разбить', TablerIcons.separator_vertical);
  Command get skFillet =>
      edit('fillet', 'Скругление угла', TablerIcons.border_radius);
  Command get skChamfer =>
      edit('chamfer', 'Фаска угла', TablerIcons.border_corners);
  Command get skOffset => edit('offset', 'Смещение', TablerIcons.layers_linked);
  Command get skBlend =>
      edit('blend', 'Сопрягающая кривая', TablerIcons.line_dashed);

  Command get splineFinish => Command(
    id: 'spline.finish',
    label: 'Завершить сплайн',
    icon: Icons.check,
    keyLabel: 'Enter',
    run: c.tool == SketchTool.spline && c.placed.length >= 2
        ? c.finishSpline
        : null,
  );

  Command get splineMode => Command(
    id: 'spline.mode',
    label: c.splineFit
        ? 'Сплайн через точки (переключить на полюса)'
        : 'Сплайн по полюсам (переключить на точки)',
    icon: c.splineFit ? TablerIcons.vector_spline : TablerIcons.vector_triangle,
    active: !c.splineFit,
    run: c.toggleSplineFit,
  );

  Command get skEditValue => Command(
    id: 'sk.value',
    label: c.editTool == 'chamfer' ? 'Катет фаски' : 'Радиус скругления',
    icon: Icons.straighten,
    glyph: c.editValue.replaceAll(RegExp(r'\s*mm'), ''),
    run: onCopy == null ? null : () => onCopy!('editValue'),
  );

  Command get skMove => Command(
    id: 'sk.move',
    label: 'Переместить или копировать',
    icon: TablerIcons.arrows_move,
    run: sketch && c.selection.isNotEmpty && onCopy != null
        ? () => onCopy!('transform')
        : null,
  );

  Command get skScale => Command(
    id: 'sk.scale',
    label: 'Масштаб чертежа',
    icon: TablerIcons.resize,
    run: sketch && c.selection.isNotEmpty && onCopy != null
        ? () => onCopy!('scale')
        : null,
  );

  Command get box => spec(
    FeatureType.primitive,
    'box',
    'Параллелепипед',
    TablerIcons.cube,
    preset: const {'shape': 'box'},
  );
  Command get cylinder => spec(
    FeatureType.primitive,
    'cylinder',
    'Цилиндр',
    TablerIcons.cylinder,
    preset: const {'shape': 'cylinder'},
  );
  Command get sphere => spec(
    FeatureType.primitive,
    'sphere',
    'Сфера',
    TablerIcons.sphere,
    preset: const {'shape': 'sphere'},
  );
  Command get torus => spec(
    FeatureType.primitive,
    'torus',
    'Тор',
    TablerIcons.chart_donut,
    preset: const {'shape': 'torus'},
  );
  Command get cone => spec(
    FeatureType.primitive,
    'cone',
    'Конус',
    TablerIcons.cone,
    preset: const {'shape': 'cone'},
  );
  Command get shell =>
      spec(FeatureType.shell, 'shell', 'Оболочка', TablerIcons.box_model);
  Command get draft =>
      spec(FeatureType.draft, 'draft', 'Уклон', TablerIcons.triangle_inverted);
  Command get offsetFace => spec(
    FeatureType.offsetFace,
    'offsetFace',
    'Сместить грань',
    TablerIcons.arrow_bar_up,
  );
  Command get thicken =>
      spec(FeatureType.thicken, 'thicken', 'Придать толщину', TablerIcons.wall);
  Command get scaleBody => spec(
    FeatureType.scaleBody,
    'scaleBody',
    'Масштаб тела',
    TablerIcons.resize,
  );
  Command get loft =>
      spec(FeatureType.loft, 'loft', 'Лофт', TablerIcons.cone_2);
  Command get hole =>
      spec(FeatureType.hole, 'hole', 'Отверстие', TablerIcons.circle_dot);
  Command get coil =>
      spec(FeatureType.coil, 'coil', 'Пружина', TablerIcons.spiral);
  Command get pipe =>
      spec(FeatureType.pipe, 'pipe', 'Труба', TablerIcons.route);
  Command get shadowCut => spec(
    FeatureType.shadowCut,
    'shadowCut',
    'Вырез тенью',
    TablerIcons.shadow,
  );

  /// Источник света: вид и типовая деталь (0.32).
  Command light(
    String id,
    String label,
    IconData icon, {
    required String kind,
    String? preset,
  }) => spec(
    FeatureType.light,
    'light.$id',
    label,
    icon,
    preset: {
      'kind': kind,
      ...lightKind(kind),
      if (preset != null) ...lightPreset(preset),
    },
  );
  Command get lightLed =>
      light('led', 'Светодиод', TablerIcons.bulb, kind: 'led');
  Command get lightCandle =>
      light('candle', 'Свеча', TablerIcons.candle, kind: 'candle');
  Command get lightBody => light(
    'object',
    'Светящееся тело',
    TablerIcons.cube_spark,
    kind: 'object',
  );
  Command get lightView => Command(
    id: 'light.view',
    label: 'Показать свет и тени',
    icon: Icons.light_mode_outlined,
    active: display == ModelDisplay.light,
    run: onShowLight,
  );

  Command datumMode(DatumMode m) => Command(
    id: 'datum.${m.type.name}.${m.mode}${m.mode == 'angle' && m.slots.length == 1 ? '.edge' : ''}',
    label: m.label,
    icon: switch (m.type) {
      FeatureType.plane => TablerIcons.square_rotated,
      FeatureType.axis => TablerIcons.axis_x,
      _ => TablerIcons.point,
    },
    run: c.inOperation ? null : () => c.startDatumMode(m),
  );

  List<Command> datumModes(FeatureType t) => [
    for (final m in DatumMode.all)
      if (m.type == t && !const ['edge', 'cylinder', 'center'].contains(m.mode))
        datumMode(m),
  ];

  Command get ucs =>
      spec(FeatureType.ucs, 'ucs', 'Система координат', Icons.control_camera);

  Command get axis => Command(
    id: 'axis',
    label: 'Опорная ось',
    icon: Icons.straight,
    run: c.inOperation || c.bodyCount == 0
        ? null
        : () => c.startDatum(FeatureType.axis),
  );

  Command get datumPoint => Command(
    id: 'dpoint',
    label: 'Опорная точка',
    icon: Icons.scatter_plot_outlined,
    run: c.inOperation || c.bodyCount == 0
        ? null
        : () => c.startDatum(FeatureType.point),
  );

  Command get chamfer => Command(
    id: 'chamfer',
    label: 'Фаска',
    icon: Icons.signal_cellular_null,
    keyLabel: 'Shift+F',
    keys: const [SingleActivator(LogicalKeyboardKey.keyF, shift: true)],
    run: c.inOperation || c.bodyCount == 0
        ? null
        : () => c.startEdgeOp(FeatureType.chamfer),
  );

  /// Операция над профилями последнего (или выбранного) чертежа.
  VoidCallback? _profileOp(
    void Function(int sketchId, Set<String> profiles) start,
  ) {
    if (c.inOperation) return null;
    final faces = sketch ? const <String>[] : c.pickedPlanarFaceRefs;
    if (faces.isNotEmpty)
      return () => start(0, faces.toSet()); // от граней (0.12)
    final picked = sketch
        ? null
        : c.pickedSketchProfiles; // области, выбранные в 3D
    if (picked != null) return () => start(picked.$1, picked.$2);
    final sketches = c.timeline.features
        .where((f) => f.type == FeatureType.sketch)
        .toList();
    if (sketches.isEmpty) return null;
    return () {
      if (c.session != null) c.acceptSketch(autoExtrude: false);
      final sel = sketches.where((f) => f.id == c.selectedFeature).firstOrNull;
      final id =
          sel?.id ?? (c.lastSketchId != 0 ? c.lastSketchId : sketches.last.id);
      start(
        id,
        EditorController.defaultRegions(id, c.doc.sketchProfiles(id)),
      );
    };
  }

  /// Проекция рёбер модели в чертёж: касание пунктирного ребра.
  Command get project => Command(
    id: 'project',
    label: 'Проекция рёбер модели',
    icon: Icons.call_received,
    keyLabel: 'P',
    keys: const [SingleActivator(LogicalKeyboardKey.keyP)],
    active: c.projecting,
    run: c.sketchRefs.edges.isNotEmpty || c.projecting ? c.toggleProject : null,
  );

  Command get projectAll => Command(
    id: 'projectAll',
    label: 'Спроецировать все рёбра',
    icon: Icons.select_all,
    run: c.sketchRefs.edges.isNotEmpty ? () => c.projectAll() : null,
  );

  Command stub(String id, String label, IconData icon, {String? key}) =>
      Command(
        id: id,
        label: label,
        icon: icon,
        keyLabel: key,
        run: () {},
        unavailable: kNeedsCore,
      );

  Command get exportJpeg => Command(
    id: 'export',
    label: c.mode == EditorMode.model
        ? 'Лист с видами модели (JPEG)'
        : 'Сохранить JPEG',
    icon: Icons.image_outlined,
    keyLabel: 'Ctrl+E',
    keys: const [SingleActivator(LogicalKeyboardKey.keyE, control: true)],
    run: onExport,
  );

  Command get shortcutsHelp => Command(
    id: 'help',
    label: 'Все клавиши',
    icon: Icons.keyboard_outlined,
    keyLabel: 'F1',
    keys: const [
      SingleActivator(LogicalKeyboardKey.f1),
      SingleActivator(LogicalKeyboardKey.slash, control: true),
    ],
    run: onShortcuts,
  );

  Command get settings => Command(
    id: 'settings',
    label: 'Настройки',
    icon: Icons.tune,
    keyLabel: 'Ctrl+,',
    keys: const [SingleActivator(LogicalKeyboardKey.comma, control: true)],
    run: onSettings,
  );

  Command get browser => Command(
    id: 'browser',
    label: 'Браузер модели',
    icon: Icons.account_tree_outlined,
    keyLabel: 'Ctrl+B',
    keys: const [SingleActivator(LogicalKeyboardKey.keyB, control: true)],
    active: browserOpen,
    run: onBrowser,
  );

  Command get agent => Command(
    id: 'agent',
    label: 'Агент',
    icon: Icons.smart_toy_outlined,
    keyLabel: 'Ctrl+Shift+A',
    keys: const [
      SingleActivator(LogicalKeyboardKey.keyA, control: true, shift: true),
    ],
    active: agentOpen,
    run: onAgent,
  );

  Command get parameters => Command(
    id: 'params',
    label: 'Параметры',
    icon: Icons.functions,
    keyLabel: 'Ctrl+P',
    keys: const [SingleActivator(LogicalKeyboardKey.keyP, control: true)],
    run: onParams,
  );

  Command get sliders => Command(
    id: 'sliders',
    label: 'Слайдеры параметров',
    icon: TablerIcons.adjustments,
    keyLabel: 'Ctrl+L',
    keys: const [SingleActivator(LogicalKeyboardKey.keyL, control: true)],
    active: c.floatingSliders.isNotEmpty,
    run: c.inOperation ? null : onSliders,
  );

  Command get fit => Command(
    id: 'fit',
    label: 'Показать всё',
    icon: Icons.fit_screen_outlined,
    keyLabel: 'Home',
    keys: const [SingleActivator(LogicalKeyboardKey.home)],
    run: onFit,
  );

  /// Отображение модели: обычный / с невидимыми рёбрами / чертёж.
  Command get displayCycle => Command(
    id: 'display',
    label: 'Отображение: ${display.label}',
    icon: display.icon,
    keyLabel: 'Shift+V',
    keys: const [SingleActivator(LogicalKeyboardKey.keyV, shift: true)],
    active: display != ModelDisplay.shaded,
    run: c.mode == EditorMode.model ? onCycleDisplay : null,
  );

  Command get realSize => Command(
    id: 'realSize',
    label: 'Натуральная величина',
    icon: Icons.straighten,
    keyLabel: 'Shift+1',
    keys: const [SingleActivator(LogicalKeyboardKey.digit1, shift: true)],
    run: onRealSize,
  );

  Command get save => Command(
    id: 'save',
    label: 'Сохранить',
    icon: Icons.save_outlined,
    keyLabel: 'Ctrl+S',
    keys: const [SingleActivator(LogicalKeyboardKey.keyS, control: true)],
    run: () => c.save(),
  );

  Command get back => Command(
    id: 'back',
    label: 'К проектам',
    icon: Icons.arrow_back,
    run: onBack,
  );

  Command get repeat => Command(
    id: 'repeat',
    label: 'Повторить инструмент',
    icon: Icons.replay,
    keyLabel: 'Пробел',
    keys: const [SingleActivator(LogicalKeyboardKey.space)],
    run: sketch ? c.repeatLastTool : null,
  );

  /// Группы ленты (вкладки, крупные кнопки, меню с разделами и подменю).
  List<CommandGroup> get groups {
    MenuEntry e(Command c) => MenuEntry(c);
    Command st(String id, String label, IconData icon) => stub(id, label, icon);
    if (sketch) {
      return [
        CommandGroup.ribbon(
          'Создать',
          Icons.add_box_outlined,
          tab: 'Чертёж',
          featured: [
            tool(SketchTool.line, key: 'L', k: LogicalKeyboardKey.keyL),
            variant('Прямоугольник', rectTools),
            variant('Окружность', circleTools),
            variant('Дуга', arcTools),
            dimension,
            picture,
          ],
          sections: [
            MenuSection([
              e(tool(SketchTool.line, key: 'L')),
              e(tool(SketchTool.lineMid)),
            ]),
            MenuSection([
              MenuEntry.sub('Прямоугольник', TablerIcons.rectangle, [
                for (final t in rectTools) tool(t, group: 'Прямоугольник'),
              ]),
              MenuEntry.sub('Окружность', TablerIcons.circle, [
                for (final t in circleTools) tool(t, group: 'Окружность'),
              ]),
              MenuEntry.sub('Дуга', TablerIcons.vector_bezier, [
                for (final t in arcTools) tool(t, group: 'Дуга'),
              ]),
              MenuEntry.sub('Многоугольник', TablerIcons.hexagon, [
                tool(SketchTool.polygon, key: 'G'),
              ]),
              e(tool(SketchTool.ellipse)),
              MenuEntry.sub('Паз', TablerIcons.pill, [
                tool(SketchTool.slot, group: 'Слот'),
                tool(SketchTool.arcSlot, group: 'Слот'),
              ]),
              e(tool(SketchTool.spline)),
              e(tool(SketchTool.conic)),
              e(tool(SketchTool.point)),
              e(st('text', 'Текст', TablerIcons.typography)),
            ]),
            MenuSection([
              e(mirror),
              e(patternCircular),
              e(patternGrid),
              e(patternPath),
            ]),
            MenuSection([
              MenuEntry.sub('Проекция', TablerIcons.arrow_bar_to_down, [
                project,
                projectAll,
              ]),
              e(picture),
            ]),
            MenuSection([e(dimension)]),
          ],
        ),
        CommandGroup.ribbon(
          'Изменить',
          Icons.content_cut,
          tab: 'Чертёж',
          featured: [skFillet, skTrim, skOffset, construction, delete],
          sections: [
            MenuSection([e(skFillet), e(skChamfer), e(skBlend), e(skOffset)]),
            MenuSection([e(skTrim), e(skExtend), e(skBreak)]),
            MenuSection([e(skScale), e(skMove)]),
            MenuSection([
              e(construction),
              e(editPattern),
              e(unlinkPattern),
              e(editPicture),
              e(unlinkPicture),
              e(delete),
            ]),
          ],
        ),
        CommandGroup.ribbon(
          'Ограничения',
          Icons.link,
          tab: 'Чертёж',
          featured: [
            for (final t in const [
              SkConstraintType.coincident,
              SkConstraintType.horizontal,
              SkConstraintType.vertical,
              SkConstraintType.tangent,
            ])
              constraint(t),
          ],
          sections: [
            MenuSection([
              for (final t in const [
                SkConstraintType.coincident,
                SkConstraintType.horizontal,
                SkConstraintType.vertical,
                SkConstraintType.parallel,
                SkConstraintType.perpendicular,
                SkConstraintType.tangent,
                SkConstraintType.equal,
                SkConstraintType.concentric,
                SkConstraintType.midpoint,
                SkConstraintType.symmetric,
                SkConstraintType.collinear,
                SkConstraintType.pointOnCurve,
                SkConstraintType.fix,
              ])
                e(constraint(t)),
            ]),
          ],
        ),
        CommandGroup.ribbon(
          'Проверить',
          Icons.rule,
          tab: 'Чертёж',
          featured: [measure],
          sections: [
            MenuSection([e(measure)]),
          ],
        ),
        CommandGroup.ribbon(
          'Завершить чертёж',
          Icons.check,
          tab: 'Чертёж',
          featured: [transition],
          sections: const [],
        ),
      ];
    }
    return [
      CommandGroup.ribbon(
        'Создать',
        Icons.add_box_outlined,
        tab: 'Тело',
        featured: [newSketch, extrude, revolve, hole, box],
        sections: [
          MenuSection([e(newSketch)]),
          MenuSection([
            e(extrude),
            e(revolve),
            e(sweep),
            e(loft),
            e(st('rib', 'Ребро жёсткости', TablerIcons.wall)),
            e(st('web', 'Сетка рёбер', TablerIcons.grid_dots)),
            e(st('emboss', 'Тиснение', TablerIcons.letter_t)),
          ]),
          MenuSection([
            e(hole),
            e(st('thread', 'Резьба', TablerIcons.wave_sine)),
          ]),
          MenuSection([
            MenuEntry.sub('Примитив', TablerIcons.cube, [
              box,
              cylinder,
              sphere,
              torus,
              cone,
            ]),
            e(coil),
            e(pipe),
          ]),
          MenuSection([
            MenuEntry.sub('Массив', TablerIcons.grid_dots, [
              patternLinear,
              patternCircularBody,
              patternPathBody,
            ]),
            e(mirrorBody),
            e(thicken),
          ]),
        ],
      ),
      CommandGroup.ribbon(
        'Изменить',
        Icons.auto_fix_normal_outlined,
        tab: 'Тело',
        featured: [offsetFace, fillet, chamfer, shell, move, paint],
        sections: [
          MenuSection([e(offsetFace)]),
          MenuSection([e(fillet), e(chamfer), e(shell), e(draft)]),
          MenuSection([
            e(scaleBody),
            e(boolean),
            e(st('replaceFace', 'Заменить грань', TablerIcons.replace)),
            e(st('splitFace', 'Разделить грань', TablerIcons.slice)),
            e(split),
            e(
              st('silhouette', 'Разделить по силуэту', TablerIcons.perspective),
            ),
          ]),
          MenuSection([
            e(move),
            e(st('align', 'Выровнять', TablerIcons.layout_align_left)),
          ]),
          MenuSection([e(paint)]),
        ],
      ),
      CommandGroup.ribbon(
        'Построить',
        Icons.layers_outlined,
        tab: 'Тело',
        featured: [plane, axis, datumPoint],
        sections: [
          MenuSection([e(ucs)]),
          MenuSection([
            e(plane),
            for (final c in datumModes(FeatureType.plane)) e(c),
          ], title: 'Плоскости'),
          MenuSection([
            e(axis),
            for (final c in datumModes(FeatureType.axis)) e(c),
          ], title: 'Оси'),
          MenuSection([
            e(datumPoint),
            for (final c in datumModes(FeatureType.point)) e(c),
          ], title: 'Точки'),
        ],
      ),
      CommandGroup.ribbon(
        'Свет',
        Icons.light_mode_outlined,
        tab: 'Тело',
        featured: [lightLed, lightCandle, lightBody, lightView, shadowCut],
        sections: [
          MenuSection([e(shadowCut)]),
          MenuSection([
            e(lightLed),
            for (final (id, label) in const [
              ('led3', 'Светодиод 3 мм'),
              ('led5', 'Светодиод 5 мм'),
              ('smd2835', 'Светодиод SMD 2835'),
              ('smd5050', 'Светодиод SMD 5050'),
              ('led1w', 'Мощный светодиод 1 Вт'),
              ('led3w', 'Мощный светодиод 3 Вт'),
            ])
              e(light(id, label, TablerIcons.bulb, kind: 'led', preset: id)),
          ], title: 'Светодиоды'),
          MenuSection([
            for (final (id, label) in const [
              ('tealight', 'Чайная свеча'),
              ('pillar', 'Свеча-столбик'),
            ])
              e(
                light(id, label, TablerIcons.candle, kind: 'candle', preset: id),
              ),
          ], title: 'Светодиодные свечи'),
          MenuSection([e(lightBody)], title: 'Из модели'),
          MenuSection([e(lightView)]),
        ],
      ),
      CommandGroup.ribbon(
        'Проверить',
        Icons.rule,
        tab: 'Тело',
        featured: [measure, section],
        sections: [
          MenuSection([
            e(measure),
            e(section),
          ]),
        ],
      ),
      CommandGroup.ribbon(
        'Вставить',
        Icons.input,
        tab: 'Тело',
        featured: [picture, drawing, exportStl],
        sections: [
          MenuSection([e(picture), e(image)]),
          MenuSection([
            e(st('import', 'Импорт STL или STEP', TablerIcons.file_import)),
          ]),
          MenuSection([e(drawing), e(exportStl), e(export3mf)]),
          MenuSection([e(modelText), e(projectFile)]),
        ],
      ),
    ];
  }

  /// Все команды с клавишами — для Shortcuts и окна F1.
  List<Command> get all => [
    undo,
    redo,
    transition,
    save,
    exportJpeg,
    modelText,
    projectFile,
    settings,
    shortcutsHelp,
    fit,
    browser,
    if (onAgent != null) agent,
    parameters,
    if (onSliders != null) sliders,
    picture,
    if (sketch) ...[
      tool(SketchTool.select, key: 'S', k: LogicalKeyboardKey.keyS),
      tool(SketchTool.line, key: 'L', k: LogicalKeyboardKey.keyL),
      variant('Прямоугольник', rectTools, key: 'R', k: LogicalKeyboardKey.keyR),
      variant('Окружность', circleTools, key: 'C', k: LogicalKeyboardKey.keyC),
      variant('Дуга', arcTools, key: 'A', k: LogicalKeyboardKey.keyA),
      dimension,
      construction,
      delete,
      repeat,
      project,
      measure,
    ] else ...[
      newSketch,
      extrude,
      revolve,
      fillet,
      chamfer,
      plane,
      measure,
      section,
      drawing,
      paint,
      exportStl,
      export3mf,
    ],
  ];
}
