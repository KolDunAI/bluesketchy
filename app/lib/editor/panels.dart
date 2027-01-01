import 'package:flutter/rendering.dart'
    show BoxHitTestResult, RenderProxyBox, TransformLayer;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;

import 'package:material_ui/material_ui.dart';

import '../core/core_api.dart';
import '../model/pick.dart';
import '../state/editor_controller.dart';
import '../state/op_specs.dart';
import '../theme/palette.dart';
import '../widgets/glass.dart';
import '../widgets/scrub.dart';
import 'value_field.dart';
import 'array_panel.dart' show ArrayPreset;
import 'commands.dart';
import 'paint_panel.dart' show ColorSwatchButton;
import '../widgets/bs_icons.dart';

/// Кнопка команды: подпись — если есть место, иначе только значок
/// (лестница сжатия гайда 5.2).
class CommandButton extends StatelessWidget {
  const CommandButton(
    this.cmd, {
    super.key,
    this.showLabel = false,
    this.primary = false,
    this.small = false,
    this.expand = false,
    this.trailing,
  });
  final Command cmd;
  final bool showLabel;
  final bool primary;
  final bool small;
  final bool expand;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => GlassButton(
    icon: cmd.icon,
    glyph: cmd.glyph,
    danger: cmd.danger,
    glow: cmd.id == 'accept',
    tooltip: cmd.tooltip,
    label: showLabel ? cmd.label : null,
    active: cmd.active,
    primary: primary,
    small: small,
    expand: expand,
    trailing: trailing,
    onPressed: cmd.enabled ? cmd.run : null,
  );
}

// ---------------------------------------------------------------------------
// Шапка
// ---------------------------------------------------------------------------

class EditorHeader extends StatelessWidget {
  const EditorHeader({
    super.key,
    required this.cmds,
    required this.c,
    required this.wc,
    required this.toolbarOpen,
    required this.toolbarPinned,
    required this.onToggleToolbar,
    required this.onTogglePin,
    required this.showTransitionInHeader,
  });

  final EditorCommands cmds;
  final EditorController c;
  final WidthClass wc;
  final bool toolbarOpen;
  final bool toolbarPinned;
  final VoidCallback onToggleToolbar;
  final VoidCallback onTogglePin;

  /// Верхняя панель закреплена открытой: «Назад», «Вперёд» и переход — здесь.
  final bool showTransitionInHeader;

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    return LayoutBuilder(
      builder: (context, cons) {
        final w = cons.maxWidth;
        // что влезает: подписи → имя проекта (самый низкий приоритет)
        final labels = w >= 1040;
        final showName = w >= 640;
        final saveLabel = c.saving
            ? 'Сохраняется…'
            : c.doc.isDirty
            ? 'Изменён'
            : 'Сохранено';
        return SizedBox(
          height: 56,
          child: Row(
            children: [
              CommandButton(cmds.back),
              const SizedBox(width: 4),
              // обозреватель открывается слева — и кнопка слева, над ним
              CommandButton(cmds.browser),
              if (cmds.onAgent != null) CommandButton(cmds.agent),
              const SizedBox(width: 4),
              GlassButton(
                icon: toolbarOpen ? StdIcons.expandLess : BsIcons.tools,
                label: labels ? 'Инструменты' : null,
                tooltip: toolbarOpen ? 'Свернуть инструменты' : 'Инструменты',
                active: toolbarOpen,
                onPressed: c.inOperation ? null : onToggleToolbar,
              ),
              if (toolbarOpen && wc != WidthClass.narrow)
                GlassButton(
                  icon: toolbarPinned
                      ? BsIcons.pinned
                      : BsIcons.pin,
                  tooltip: toolbarPinned
                      ? 'Открепить панель'
                      : 'Закрепить панель',
                  active: toolbarPinned,
                  small: true,
                  onPressed: onTogglePin,
                ),
              const SizedBox(width: 8),
              if (showName)
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      c.doc.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: p.text,
                        shadows: p.isOverlay
                            ? const [
                                Shadow(color: Color(0x66000000), blurRadius: 6),
                              ]
                            : null,
                      ),
                    ),
                  ),
                )
              else
                const Spacer(),
              Tooltip(
                message: saveLabel,
                child: BsIconView(
                  c.saving
                      ? BsIcons.cloudSync
                      : c.doc.isDirty
                      ? BsIcons.cloudDirty
                      : BsIcons.cloudOk,
                  size: 18,
                  color: p.textMuted,
                  semanticLabel: saveLabel,
                ),
              ),
              const SizedBox(width: 4),
              // на телефоне — в нижней полосе
              if (wc != WidthClass.narrow && cmds.onSliders != null)
                CommandButton(cmds.sliders),
              if (showTransitionInHeader) ...[
                CommandButton(cmds.undo),
                CommandButton(cmds.redo),
                CommandButton(
                  cmds.transition,
                  showLabel: labels,
                  primary: true,
                ),
              ],
              CommandButton(
                cmds.exportJpeg,
                showLabel: labels && !showTransitionInHeader,
              ),
              CommandButton(cmds.settings),
            ],
          ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Верхняя панель инструментов
// ---------------------------------------------------------------------------

/// Группы как в Fusion: кнопка с выпадающим списком. На узком экране —
/// шторка сверху со списком групп.
class TopToolbar extends StatelessWidget {
  const TopToolbar({
    super.key,
    required this.groups,
    required this.wc,
    required this.onPicked,
    required this.quick,
    this.pinned = false,
    this.onTogglePin,
  });
  final List<CommandGroup> groups;
  final WidthClass wc;
  final VoidCallback onPicked;

  /// Закреплена: не сворачивается после выбора инструмента.
  final bool pinned;
  final VoidCallback? onTogglePin;

  Widget? _pin() => onTogglePin == null
      ? null
      : GlassButton(
          key: const ValueKey('toolbarPin'),
          icon: pinned ? BsIcons.pinned : BsIcons.pin,
          tooltip: pinned ? 'Открепить панель' : 'Закрепить панель',
          active: pinned,
          small: true,
          onPressed: onTogglePin,
        );

  /// Быстрые кнопки рядом с группами (выбор, размер, назад/вперёд).
  final List<Command> quick;

  @override
  Widget build(BuildContext context) {
    if (wc == WidthClass.narrow) return _sheet(context);
    if (groups.any((g) => g.featured.isNotEmpty))
      return Ribbon(
        groups: groups,
        quick: quick,
        onPicked: onPicked,
        pin: _pin(),
      );
    final labels = wc == WidthClass.wide;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      physics: const ClampingScrollPhysics(),
      child: Row(
        children: [
          for (final (i, cmd) in quick.indexed)
            StaggerIn(
              key: ValueKey('q${cmd.id}'),
              delay: Duration(milliseconds: 120 + 30 * i),
              child: CommandButton(cmd),
            ),
          const SizedBox(width: 8),
          for (final (i, g) in groups.indexed)
            StaggerIn(
              key: ValueKey('g${g.title}'),
              delay: Duration(milliseconds: 120 + 30 * (i + quick.length)),
              child: _GroupMenu(
                group: g,
                showLabel: labels,
                onPicked: onPicked,
              ),
            ),
        ],
      ),
    );
  }

  Widget _sheet(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    return GlassCard(
      solid: true,
      padding: const EdgeInsets.all(8),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 420),
        child: SingleChildScrollView(
          physics: const ClampingScrollPhysics(),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Wrap(
                      children: [for (final q in quick) CommandButton(q)],
                    ),
                  ),
                  ?_pin(),
                ],
              ),
              for (final g in groups) ...[
                PanelLabel(g.title),
                Wrap(
                  spacing: 2,
                  children: [
                    for (final cmd in g.commands)
                      GlassButton(
                        icon: cmd.icon,
                        tooltip: cmd.tooltip,
                        active: cmd.active,
                        onPressed: cmd.enabled
                            ? () {
                                cmd.run!();
                                onPicked();
                              }
                            : null,
                      ),
                  ],
                ),
              ],
              Text(
                'Неактивные кнопки появятся вместе с функциями ядра',
                style: TextStyle(fontSize: 12, color: p.textMuted),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Лента инструментов: вкладки, группы с крупными кнопками и подписью ▾,
/// по которой открывается меню группы с разделами и подменю. Стекло,
/// как и остальные панели.
const _kRibbonAccent = Color(0xFF5B9BFF);

class Ribbon extends StatefulWidget {
  const Ribbon({
    super.key,
    required this.groups,
    required this.quick,
    required this.onPicked,
    this.pin,
  });
  final List<CommandGroup> groups;
  final List<Command> quick;
  final VoidCallback onPicked;

  /// Кнопка закрепления в строке вкладок.
  final Widget? pin;

  @override
  State<Ribbon> createState() => _RibbonState();
}

class _RibbonState extends State<Ribbon> {
  String? _tab;

  @override
  Widget build(BuildContext context) {
    final p = GlassPalette.of(context);
    final tabs = <String>{
      for (final g in widget.groups)
        if (g.tab.isNotEmpty) g.tab,
    }.toList();
    final tab = tabs.contains(_tab) ? _tab! : (tabs.firstOrNull ?? '');
    final groups = widget.groups
        .where((g) => g.tab == tab || g.tab.isEmpty)
        .toList();
    Widget divider() => Container(
      width: 1,
      height: 64,
      margin: const EdgeInsets.symmetric(horizontal: 8),
      color: p.glassBorder,
    );
    return GlassCard(
      radius: 16,
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Подписи «Тело»/«Чертёж» — только если вкладок несколько:
          // обычно групп одного режима одна вкладка, и её строка
          // впустую занимала высоту по центру верха ленты.
          if (tabs.length > 1)
            Row(
              children: [
                for (final t in tabs)
                  _RibbonTab(
                    label: t,
                    active: t == tab,
                    onTap: () => setState(() => _tab = t),
                  ),
                const Spacer(),
                if (widget.pin != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: widget.pin,
                  ),
              ],
            ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: const ClampingScrollPhysics(),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (widget.quick.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Row(
                      children: [
                        for (final q in widget.quick) CommandButton(q),
                      ],
                    ),
                  ),
                  divider(),
                ],
                for (final (i, g) in groups.indexed) ...[
                  if (i > 0) divider(),
                  StaggerIn(
                    key: ValueKey('rg${g.title}'),
                    delay: Duration(milliseconds: 80 + 30 * i),
                    child: _RibbonGroup(group: g, onPicked: widget.onPicked),
                  ),
                ],
                // булавка — ниже, в ряду групп (вместо строки вкладок)
                if (tabs.length <= 1 && widget.pin != null) ...[
                  divider(),
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: widget.pin,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _RibbonTab extends StatelessWidget {
  const _RibbonTab({
    required this.label,
    required this.active,
    required this.onTap,
  });
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = GlassPalette.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 4, 10, 4),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: active ? _kRibbonAccent : Colors.transparent,
              width: 2,
            ),
          ),
        ),
        child: Text(
          label.toUpperCase(),
          style: TextStyle(
            fontSize: 12,
            letterSpacing: 0.8,
            fontWeight: active ? FontWeight.w800 : FontWeight.w600,
            color: active ? p.text : p.textMuted,
          ),
        ),
      ),
    );
  }
}

class _RibbonGroup extends StatelessWidget {
  const _RibbonGroup({required this.group, required this.onPicked});
  final CommandGroup group;
  final VoidCallback onPicked;

  VoidCallback? _run(Command c) => c.enabled
      ? () {
          c.run!();
          onPicked();
        }
      : null;

  Widget _item(BuildContext context, Command c) => MenuItemButton(
    leadingIcon: BsIconView(c.icon, size: 20),
    trailingIcon: c.keyLabel == null
        ? null
        : Text(c.keyLabel!, style: const TextStyle(fontSize: 12)),
    style: const ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(240, 44)),
    ),
    onPressed: _run(c),
    child: Tooltip(
      message: c.unavailable ?? '',
      child: Text(
        c.unavailable == null ? c.label : '${c.label} · нужно ядро',
        style: TextStyle(
          fontWeight: c.active ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final p = GlassPalette.of(context);
    final style = MenuStyle(
      backgroundColor: WidgetStatePropertyAll(p.solidFill),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Dims.fieldRadius),
        ),
      ),
    );
    final menu = <Widget>[];
    for (final (i, sec) in group.sections.indexed) {
      if (i > 0) menu.add(const Divider(height: 8));
      if (sec.title != null) {
        menu.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 6, 14, 2),
            child: Text(
              sec.title!.toUpperCase(),
              style: TextStyle(
                fontSize: 11,
                letterSpacing: 0.8,
                fontWeight: FontWeight.w700,
                color: p.textMuted,
              ),
            ),
          ),
        );
      }
      for (final it in sec.items) {
        if (it.sub != null) {
          menu.add(
            SubmenuButton(
              menuStyle: style,
              leadingIcon: BsIconView(it.icon!, size: 20),
              style: const ButtonStyle(
                minimumSize: WidgetStatePropertyAll(Size(240, 44)),
              ),
              menuChildren: [for (final c in it.sub!) _item(context, c)],
              child: Text(it.label),
            ),
          );
        } else {
          menu.add(_item(context, it.cmd!));
        }
      }
    }
    final active = group.commands.any(
      (c) => c.active && c.id.startsWith('tool.'),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final c in group.featured)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 1),
                child: GlassButton(
                  icon: c.icon,
                  glyph: c.glyph,
                  danger: c.danger,
                  glow: c.id == 'accept',
                  label: c.id == 'accept' ? 'Завершить' : null,
                  tooltip: c.tooltip,
                  active: c.active,
                  onPressed: _run(c),
                ),
              ),
          ],
        ),
        if (menu.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 4),
            child: Text(
              group.title.toUpperCase(),
              style: TextStyle(
                fontSize: 10.5,
                letterSpacing: 0.8,
                fontWeight: FontWeight.w700,
                color: p.textMuted,
              ),
            ),
          )
        else
          MenuAnchor(
            style: style,
            menuChildren: menu,
            builder: (context, ctl, _) => InkWell(
              key: ValueKey('ribbon-menu-${group.title}'),
              borderRadius: BorderRadius.circular(6),
              onTap: () => ctl.isOpen ? ctl.close() : ctl.open(),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(6, 2, 2, 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      group.title.toUpperCase(),
                      style: TextStyle(
                        fontSize: 10.5,
                        letterSpacing: 0.8,
                        fontWeight: FontWeight.w700,
                        color: ctl.isOpen || active
                            ? _kRibbonAccent
                            : p.textMuted,
                      ),
                    ),
                    Icon(Icons.arrow_drop_down, size: 18, color: p.textMuted),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _GroupMenu extends StatelessWidget {
  const _GroupMenu({
    required this.group,
    required this.showLabel,
    required this.onPicked,
  });
  final CommandGroup group;
  final bool showLabel;
  final VoidCallback onPicked;

  @override
  Widget build(BuildContext context) {
    final active = group.commands.any(
      (c) => c.active && c.id.startsWith('tool.'),
    );
    return MenuAnchor(
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(
          GlassPalette.of(context).solidFill,
        ),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(Dims.fieldRadius),
          ),
        ),
      ),
      menuChildren: [
        for (final cmd in group.commands)
          MenuItemButton(
            leadingIcon: BsIconView(cmd.icon, size: 20),
            trailingIcon: cmd.keyLabel == null
                ? null
                : Text(cmd.keyLabel!, style: const TextStyle(fontSize: 12)),
            style: const ButtonStyle(
              minimumSize: WidgetStatePropertyAll(Size(220, 48)),
            ),
            onPressed: cmd.enabled
                ? () {
                    cmd.run!();
                    onPicked();
                  }
                : null,
            child: Tooltip(
              message: cmd.unavailable ?? '',
              child: Text(
                cmd.label,
                style: TextStyle(
                  fontWeight: cmd.active ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
          ),
      ],
      builder: (context, ctl, _) => GlassButton(
        icon: group.icon,
        label: showLabel ? group.title : null,
        tooltip: group.title,
        active: active || ctl.isOpen,
        trailing: showLabel ? const Icon(Icons.arrow_drop_down) : null,
        onPressed: () => ctl.isOpen ? ctl.close() : ctl.open(),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Адаптивная панель
// ---------------------------------------------------------------------------

/// Правая панель: назад/вперёд, 3–6 инструментов текущего состояния,
/// настройки, главная кнопка. Неприменимое не показывается (план UI).
/// Панель выделения под окном операции: те же правила, что у правой
/// панели чертежа — выбрано выделение, значит видны его режимы и «снять».
/// Фильтры выделения слева сверху, под шапкой.
class SelectionFilterBar extends StatelessWidget {
  const SelectionFilterBar({
    super.key,
    required this.cmds,
    this.vertical = false,
  });
  final EditorCommands cmds;

  /// Вертикальная колонка у левого края — как правая док-панель,
  /// когда слева свободно (браузер закрыт).
  final bool vertical;

  @override
  Widget build(BuildContext context) {
    // в чертеже рядом с фильтрами — режимы сложения выделений
    final modes = cmds.c.mode == EditorMode.sketch
        ? cmds.selectModes
        : cmds.c.inOperation || cmds.c.measuring
        ? const <Command>[]
        : cmds.modelSelectModes;
    final items = <Widget>[
      for (final f in cmds.selectionFilters) CommandButton(f, small: true),
      if (modes.isNotEmpty)
        Container(
          width: vertical ? 24 : 1,
          height: vertical ? 1 : 24,
          margin: EdgeInsets.symmetric(
            horizontal: vertical ? 0 : 6,
            vertical: vertical ? 6 : 0,
          ),
          color: GlassScope.paletteOf(context).glassBorder,
        ),
      for (final m in modes) CommandButton(m, small: true),
      // красная «снять выделение» — только когда что-то выделено
      if (cmds.c.hasSelection)
        GlassButton(
          key: const ValueKey('clearSelection'),
          icon: BsIcons.clearSelection,
          tooltip: 'Снять выделение',
          small: true,
          danger: true,
          onPressed: cmds.c.clearSelection,
        ),
    ];
    Widget gap() => SizedBox(width: vertical ? 0 : 4, height: vertical ? 4 : 0);
    final row = vertical
        ? Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (i, w) in items.indexed) ...[if (i > 0) gap(), w],
            ],
          )
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (i, w) in items.indexed) ...[if (i > 0) gap(), w],
            ],
          );
    if (vertical) {
      return GlassCard(
        radius: 14,
        padding: const EdgeInsets.all(4),
        child: row,
      );
    }
    // не влезает по ширине — значки уменьшаются до 70 %, дальше прокрутка
    return LayoutBuilder(
      builder: (context, cons) {
        final avail = cons.maxWidth.isFinite
            ? cons.maxWidth - 8
            : double.infinity;
        final Widget body = avail.isFinite
            ? SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: ScaleDownToWidth(
                  maxWidth: avail,
                  minScale: 0.7,
                  child: row,
                ),
              )
            : row;
        return GlassCard(
          radius: 14,
          padding: const EdgeInsets.all(4),
          child: body,
        );
      },
    );
  }
}

class OperationSelectBar extends StatelessWidget {
  const OperationSelectBar({super.key, required this.cmds, required this.c});
  final EditorCommands cmds;
  final EditorController c;

  @override
  Widget build(BuildContext context) {
    final op = c.operation;
    if (op == null) return const SizedBox.shrink();
    final multi = op.usesEdges; // режимы — там, где выбирается несколько
    return GlassCard(
      radius: Dims.sideRadius,
      padding: const EdgeInsets.all(6),
      child: Wrap(
        alignment: WrapAlignment.end,
        spacing: 4,
        runSpacing: 4,
        children: [
          CommandButton(cmds.opSelectTool, small: true),
          if (multi) ...[
            for (final m in cmds.opSelectModes) CommandButton(m, small: true),
            for (final f in cmds.opSelectFilters) CommandButton(f, small: true),
          ],
          CommandButton(cmds.opClearSelection, small: true),
        ],
      ),
    );
  }
}

class AdaptivePanel extends StatelessWidget {
  const AdaptivePanel({
    super.key,
    required this.cmds,
    required this.c,
    required this.labels,
    required this.horizontal,
    this.pointer,
  });

  /// Положение мыши/пера на экране — для увеличения кнопок «дока».
  final ValueListenable<Offset?>? pointer;
  final EditorCommands cmds;
  final EditorController c;
  final bool labels;

  /// < 600 dp: нижняя полоса над таймлайном.
  final bool horizontal;

  /// Ключ состояния: смена набора анимируется.
  String get stateKey {
    if (c.mode == EditorMode.model) return 'model${c.modelPicks.length}';
    if (c.projecting) return 'project';
    if (c.editTool != null) return 'edit${c.editTool}';
    if (c.selection.isNotEmpty) return 'sel${c.applicable.length}';
    if (c.tool != SketchTool.select)
      return 'tool${EditorCommands.groupOf(c.tool) ?? c.tool.name}';
    return 'idle';
  }

  bool get _drawingTool =>
      c.tool != SketchTool.select && c.tool != SketchTool.dimension;

  /// Инструменты. Выбрана фигура — только её варианты и «отмена»; выбрано
  /// выделение — только относящееся к выделению.
  /// Без повторов: одинаковые команды и одинаковые значки не допускаются
  /// (первое вхождение остаётся).
  static List<Command> unique(Iterable<Command> list) {
    final ids = <String>{};
    final looks = <Object>{};
    return [
      for (final c in list)
        if (ids.add(c.id) && looks.add(c.glyph ?? c.icon)) c,
    ];
  }

  List<Command> get tools => unique(_tools);

  List<Command> get _tools {
    if (c.mode == EditorMode.model) {
      return [
        cmds.selectTool,
        cmds.newSketch,
        cmds.extrude,
        cmds.revolve,
        cmds.sweep,
        cmds.fillet,
        cmds.chamfer,
        cmds.plane,
        cmds.boolean,
        cmds.move,
        cmds.rotateBody,
        cmds.split,
        cmds.patternLinear,
        cmds.patternCircularBody,
        cmds.patternPathBody,
        cmds.mirrorBody,
        cmds.measure,
        cmds.section,
        cmds.drawing,
        cmds.paint,
        cmds.exportStl,
      ];
    }
    if (c.projecting) return [cmds.project, cmds.projectAll, cmds.cancelTool];
    if (c.measuring) return [cmds.measure];
    if (c.editTool != null) {
      return [
        for (final x in [
          cmds.skTrim,
          cmds.skExtend,
          cmds.skBreak,
          cmds.skFillet,
          cmds.skChamfer,
          cmds.skOffset,
          cmds.skBlend,
        ])
          if (x.active) x,
        if (c.editTool == 'fillet' || c.editTool == 'chamfer') cmds.skEditValue,
        cmds.cancelTool,
      ];
    }
    // выбраны только ограничения/размеры (касание значка) — удалить
    if (c.selection.isNotEmpty &&
        c.selection.every((id) => c.sketch.constraint(id) != null)) {
      return [cmds.delete];
    }
    if (c.selection.isNotEmpty) {
      return [
        // размеры — одной кнопкой «Размер», без повторов по типам
        for (final t in c.applicable)
          if (!t.isDimension) cmds.constraint(t),
        cmds.dimension,
        if (cmds.mirror.enabled) ...[
          cmds.mirror,
          cmds.patternCircular,
          cmds.patternGrid,
          cmds.patternPath,
        ],
        if (c.editablePattern != null) cmds.editPattern,
        if (c.selectedPattern != null) cmds.unlinkPattern,
        if (c.selectedPicture != null) ...[
          cmds.editPicture,
          cmds.unlinkPicture,
        ],
        cmds.skMove,
        cmds.skOffset,
        cmds.delete,
      ];
    }
    if (_drawingTool) {
      final g = EditorCommands.groupOf(c.tool);
      return [
        if (g != null) ...cmds.variantsOf(g) else cmds.tool(c.tool),
        cmds.cancelTool,
      ];
    }
    if (c.tool == SketchTool.dimension)
      return [cmds.dimension, cmds.cancelTool];
    return [
      cmds.selectTool,
      cmds.tool(SketchTool.line, key: 'L'),
      cmds.variant('Прямоугольник', EditorCommands.rectTools, key: 'R'),
      cmds.variant('Окружность', EditorCommands.circleTools, key: 'C'),
      cmds.variant('Дуга', EditorCommands.arcTools, key: 'A'),
      cmds.tool(SketchTool.polygon, key: 'G'),
      cmds.variant('Слот', const [SketchTool.slot, SketchTool.arcSlot]),
      cmds.dimension,
      if (c.sketchRefs.edges.isNotEmpty) cmds.project,
      cmds.measure,
    ];
  }

  List<Command> get settings {
    final t = {for (final c in tools) c.glyph ?? c.icon};
    return unique([
      // на телефоне в шапке нет места: слайдеры — первыми в полосе
      if (horizontal && cmds.onSliders != null) cmds.sliders,
      ..._settings.where((c) => !t.contains(c.glyph ?? c.icon)),
    ]);
  }

  List<Command> get _settings {
    if (c.mode == EditorMode.model) {
      return [
        cmds.fit,
        if (cmds.onCycleDisplay != null) cmds.displayCycle,
      ];
    }
    if (c.projecting || c.editTool != null) return const [];
    // «Снять выделение» — закреплённой красной кнопкой сверху (pinned)
    if (c.selection.isNotEmpty) return [cmds.construction, cmds.glyphs];
    if (_drawingTool) {
      return [
        if (c.tool == SketchTool.polygon) ...[
          cmds.polygonSides,
          cmds.polygonInscribed,
        ],
        if (c.tool == SketchTool.spline) ...[
          cmds.splineFinish,
          cmds.splineMode,
        ],
        cmds.construction,
        cmds.snapObjects,
        cmds.snapGrid,
        if (c.placed.isNotEmpty || c.chainPoint != null) cmds.dimFields,
      ];
    }
    if (c.tool == SketchTool.dimension) return [cmds.glyphs];
    return [
      cmds.construction,
      cmds.glyphs,
      if (cmds.onRealSize != null) cmds.realSize,
    ];
  }

  /// Выделение рамкой: режим и фильтр — только когда выбрано выделение.
  List<Command> get selection =>
      c.mode == EditorMode.sketch &&
          c.tool == SketchTool.select &&
          !c.projecting &&
          c.editTool == null &&
          c.selection.isEmpty
      ? cmds
            .selectFilters // режимы — в панели фильтров слева сверху
      : const [];

  /// Красная «Снять выделение» — первой, закреплённой над прокруткой;
  /// только когда что-то выделено.
  Command? get pinned => c.hasSelection ? cmds.clearSelection : null;

  /// Назад/вперёд показываем, только когда есть куда.
  List<Command> get history => [
    if (cmds.undo.enabled) cmds.undo,
    if (cmds.redo.enabled) cmds.redo,
  ];

  /// Кнопка инструмента; у групп фигур — круговые варианты по наведению
  /// или удержанию.
  Widget _toolButton(Command t) {
    final group = t.group;
    final btn = CommandButton(t, showLabel: labels, expand: labels);
    if (c.mode != EditorMode.sketch ||
        !t.id.startsWith('group.') ||
        !EditorCommands.shapeGroups.containsKey(group)) {
      return btn;
    }
    return RadialVariants(cmd: t, variants: cmds.variantsOf(group));
  }

  @override
  Widget build(BuildContext context) {
    final items = <Widget>[
      for (final (i, t) in tools.indexed)
        StaggerIn(
          key: ValueKey('$stateKey.${t.id}'),
          delay: Duration(milliseconds: 40 * i),
          child: _toolButton(t),
        ),
    ];
    final sets = [
      for (final s in settings)
        StaggerIn(
          key: ValueKey('$stateKey.s.${s.id}'),
          delay: const Duration(milliseconds: 90),
          child: CommandButton(
            s,
            showLabel: labels,
            expand: labels,
            small: !labels,
          ),
        ),
    ];
    final primary = CommandButton(
      cmds.transition,
      showLabel: labels,
      primary: true,
      expand: labels,
    );
    final selItems = [
      for (final s in selection)
        StaggerIn(
          key: ValueKey('$stateKey.sel.${s.id}'),
          delay: const Duration(milliseconds: 90),
          child: CommandButton(
            s,
            showLabel: labels,
            expand: labels,
            small: true,
          ),
        ),
    ];

    if (horizontal) {
      return SizedBox(
        height: 56,
        child: Row(
          children: [
            if (pinned case final p?) CommandButton(p),
            for (final h in history) CommandButton(h),
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                physics: const ClampingScrollPhysics(),
                child: Row(
                  children: [
                    ...items,
                    const SizedBox(width: 8),
                    ...sets,
                    const SizedBox(width: 8),
                    ...selItems,
                  ],
                ),
              ),
            ),
            primary,
          ],
        ),
      );
    }

    // вертикальный «док»: одинаковые маленькие кнопки у правого края,
    // подписи — в подсказках; у указателя кнопки плавно растягиваются
    DockItem item(Command t, {bool primary = false}) => DockItem(
      t,
      primary: primary,
      variants:
          c.mode == EditorMode.sketch &&
              t.id.startsWith('group.') &&
              EditorCommands.shapeGroups.containsKey(t.group)
          ? cmds.variantsOf(t.group)
          : null,
    );
    return Dock(
      key: ValueKey('dock.$stateKey'),
      pointer: pointer,
      header: pinned == null ? null : item(pinned!),
      groups: [
        [for (final h in history) item(h)],
        [for (final t in tools) item(t)],
        [for (final s in settings) item(s)],
        [for (final s in selection) item(s)],
      ],
      footer: item(cmds.transition, primary: true),
    );
  }
}

/// Кнопка «дока».
class DockItem {
  const DockItem(this.cmd, {this.primary = false, this.variants});
  final Command cmd;
  final bool primary;

  /// Варианты фигуры — круговое меню по наведению/удержанию.
  final List<Command>? variants;
}

/// Вертикальный ряд кнопок у правого края с увеличением, как док macOS:
/// чем ближе указатель (мышь, перо), тем шире кнопка; у самой широкой
/// появляется подпись.
class Dock extends StatefulWidget {
  const Dock({
    super.key,
    required this.groups,
    required this.footer,
    this.header,
    this.pointer,
  });
  final List<List<DockItem>> groups;
  final DockItem footer;

  /// Закреплённая кнопка над прокруткой (не уезжает при прокрутке).
  final DockItem? header;
  final ValueListenable<Offset?>? pointer;

  static const base = Dims.roundButton;
  static const grow = 150.0;

  @override
  State<Dock> createState() => _DockState();
}

class _DockState extends State<Dock> {
  final _keys = <String, GlobalKey>{};

  @override
  void initState() {
    super.initState();
    widget.pointer?.addListener(_moved);
  }

  @override
  void didUpdateWidget(Dock old) {
    super.didUpdateWidget(old);
    if (old.pointer != widget.pointer) {
      old.pointer?.removeListener(_moved);
      widget.pointer?.addListener(_moved);
    }
  }

  @override
  void dispose() {
    widget.pointer?.removeListener(_moved);
    super.dispose();
  }

  void _moved() {
    if (mounted) setState(() {});
  }

  /// Горизонтальная близость указателя (0…1) и расстояние по вертикали
  /// до центра кнопки; null — указатель далеко или кнопка не размечена.
  ({double fx, double dy})? _near(GlobalKey k) {
    final at = widget.pointer?.value;
    final box = k.currentContext?.findRenderObject() as RenderBox?;
    if (at == null || box == null || !box.hasSize || !box.attached) return null;
    final c = box.localToGlobal(
      box.size.centerRight(Offset.zero) - const Offset(Dock.base / 2, 0),
    );
    final dy = (at.dy - c.dy).abs();
    final dx = c.dx - at.dx; // указатель левее кнопки — положительно
    if (dx > 220 || dx < -60) return null;
    final fx = dx <= 0 ? 1.0 : (1 - dx / 220).clamp(0.0, 1.0);
    return (fx: fx, dy: dy);
  }

  /// Порог «прилипания»: ближе него ближайшая кнопка сразу раскрывается
  /// целиком и больше не растёт, чтобы указатель мог на неё нажать.
  static const _snapAt = 0.35;
  static const _sigma = 34.0;

  /// Растяжение кнопок (0…1) для текущего положения указателя: ближайшая
  /// за порогом — 1, остальные — по нормальному распределению от неё.
  Map<String, double> _stretch() {
    final near = <String, ({double fx, double dy})>{};
    for (final e in _keys.entries) {
      final n = _near(e.value);
      if (n != null) near[e.key] = n;
    }
    if (near.isEmpty) return const {};
    final nearest = near.entries.reduce(
      (a, b) => a.value.dy <= b.value.dy ? a : b,
    );
    final fx = nearest.value.fx;
    final snapped = fx >= _snapAt && nearest.value.dy <= Dock.base;
    return {
      for (final e in near.entries)
        e.key: snapped && e.key == nearest.key
            ? 1.0
            : math.exp(-(e.value.dy * e.value.dy) / (2 * _sigma * _sigma)) *
                  (snapped ? 0.6 : e.value.fx),
    };
  }

  Map<String, double> _t = const {};
  bool _room = false;

  Widget _button(DockItem it) {
    final k = _keys.putIfAbsent(it.cmd.id, GlobalKey.new);
    // выбранный инструмент, если есть место, — во всю ширину и с названием
    final t = math.max(
      _t[it.cmd.id] ?? 0.0,
      _room && it.cmd.active && !it.primary ? 1.0 : 0.0,
    );
    return TweenAnimationBuilder<double>(
      key: k,
      tween: Tween(end: t),
      duration: const Duration(milliseconds: 110),
      curve: Curves.easeOut,
      builder: (context, v, _) {
        final w = Dock.base + Dock.grow * v;
        final label = w >= 120 ? it.cmd.label : null;
        if (it.variants != null) {
          return RadialVariants(
            cmd: it.cmd,
            variants: it.variants!,
            width: w,
            label: label,
          );
        }
        return GlassButton(
          icon: it.cmd.icon,
          glyph: it.cmd.glyph,
          danger: it.cmd.danger,
          glow: it.cmd.id == 'accept',
          tooltip: it.cmd.tooltip,
          label: label,
          expand: label != null,
          width: w,
          active: it.cmd.active,
          primary: it.primary,
          onPressed: it.cmd.enabled ? it.cmd.run : null,
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final groups = widget.groups.where((g) => g.isNotEmpty).toList();
    // ключи только у кнопок этого набора
    final ids = {
      for (final g in groups)
        for (final it in g) it.cmd.id,
      widget.footer.cmd.id,
      if (widget.header case final h?) h.cmd.id,
    };
    _keys.removeWhere((id, _) => !ids.contains(id));
    _t = _stretch();
    var n = 0;
    return LayoutBuilder(
      builder: (context, box) {
        _room = box.maxWidth >= Dock.base + Dock.grow;
        // пустое место дока (слева от узких кнопок, промежутки) пропускает
        // касания к чертежу: его можно двигать и там
        return HitOnly(test: _onButton, child: _column(groups, n));
      },
    );
  }

  bool _onButton(Offset global) {
    for (final k in _keys.values) {
      final box = k.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.hasSize || !box.attached) continue;
      final r = box.localToGlobal(Offset.zero) & box.size;
      if (r.inflate(2).contains(global)) return true;
    }
    return false;
  }

  Widget _column(List<List<DockItem>> groups, int n) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        if (widget.header case final h?) ...[
          StaggerIn(
            key: ValueKey('dock.${h.cmd.id}'),
            delay: Duration.zero,
            child: _button(h),
          ),
          const SizedBox(height: 10),
        ],
        Flexible(
          child: SingleChildScrollView(
            physics: const ClampingScrollPhysics(),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final (gi, g) in groups.indexed) ...[
                  if (gi > 0) const SizedBox(height: 10),
                  for (final it in g)
                    StaggerIn(
                      key: ValueKey('dock.${it.cmd.id}'),
                      delay: Duration(milliseconds: 25 * (n++).clamp(0, 12)),
                      child: _button(it),
                    ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        _button(widget.footer),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Окно операции
// ---------------------------------------------------------------------------

class OperationPanel extends StatefulWidget {
  const OperationPanel({
    super.key,
    required this.c,
    required this.onEditDistance,
    this.narrow = false,
  });
  final EditorController c;
  final VoidCallback onEditDistance;

  /// Телефон: окно снизу закрывает модель, поэтому на время выбора
  /// сворачивается в полоску.
  final bool narrow;

  @override
  State<OperationPanel> createState() => _OperationPanelState();
}

class _OperationPanelState extends State<OperationPanel> {
  bool _more = false;
  bool _showFns = false; // функции свёрнуты в кнопку, чтобы не тратить место
  Object? _fnForOp;
  ExtrudeOp? _last; // пока окно уезжает после «Готово», показываем последнее

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final op = c.operation ?? _last;
    if (op == null) return const SizedBox.shrink();
    _last = op;
    if (!identical(_fnForOp, op)) {
      // новая операция: функции раскрыты только если там уже что-то есть
      _fnForOp = op;
      _showFns = [
        ...op.fnFns.values,
        ...op.patFns.values,
      ].any((v) => v.trim().isNotEmpty);
    }
    final p = GlassScope.paletteOf(context);
    final canPick = widget.narrow && c.opPick != null;
    if (canPick && c.opCompact) return _CompactPick(c: c, op: op);
    String value() {
      try {
        return c.doc.formatValue(
          c.doc.evalExpr(op.distance, expected: op.valueDim).value,
          op.valueDim,
        );
      } on CoreException {
        return '—';
      }
    }

    final isExtrude = op.type == FeatureType.extrude;
    final isRevolve = op.type == FeatureType.revolve;

    return GlassCard(
      solid: true,
      radius: Dims.sideRadius,
      padding: const EdgeInsets.all(12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  op.title,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: p.text,
                  ),
                ),
              ),
              if (canPick)
                GlassButton(
                  key: const ValueKey('op-collapse'),
                  icon: BsIcons.pick,
                  label: 'На модели',
                  tooltip: 'Свернуть окно и выбирать на модели',
                  small: true,
                  onPressed: () => c.setOpCompact(true),
                ),
            ],
          ),
          Flexible(
            child: SingleChildScrollView(
              physics: const ClampingScrollPhysics(),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // потерянные ссылки (0.22): выбрать заново или убрать
                  if (c.brokenRefs.isNotEmpty) _BrokenRefs(c: c),
                  _PickTargets(c: c, op: op),
                  if (op.spec != null) _SpecFields(c: c, op: op),
                  if (op.featureProblem != null)
                    Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: SemanticColors.error.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: SemanticColors.error.withValues(alpha: 0.5),
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.error_outline,
                            size: 16,
                            color: SemanticColors.error,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              op.featureProblem!,
                              style: const TextStyle(
                                fontSize: 12,
                                color: SemanticColors.error,
                              ),
                            ),
                          ),
                          if (op.usesEdges && op.edges.isNotEmpty)
                            GlassButton(
                              icon: BsIcons.pick,
                              tooltip: 'Выбрать рёбра заново',
                              small: true,
                              onPressed: () {
                                c.opCompact = true;
                                c.updateOperation((o) => o.edges.clear());
                              },
                            ),
                        ],
                      ),
                    ),
                  if (op.usesEdges) ...[
                    PanelLabel('Рёбра · ${op.edges.length}'),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            op.edges.isEmpty
                                ? 'Коснитесь рёбер модели'
                                : 'Касание по ребру добавляет или убирает его',
                            style: TextStyle(
                              fontSize: 12,
                              color: op.edges.isEmpty
                                  ? SemanticColors.warning
                                  : p.textMuted,
                            ),
                          ),
                        ),
                        if (op.edges.isNotEmpty)
                          GlassButton(
                            icon: BsIcons.clearList,
                            tooltip: 'Снять выбор рёбер',
                            small: true,
                            onPressed: () =>
                                c.updateOperation((o) => o.edges.clear()),
                          ),
                      ],
                    ),
                  ],
                  ..._bodiesSection(context, op),
                  if (op.datum != null) ...[
                    const PanelLabel('Опоры'),
                    for (final (i, (kind, label)) in op.datum!.slots.indexed)
                      _DatumSlotRow(
                        label: label,
                        value: c.datumRefLabel(op.datumRefs[i]),
                        active: i == op.datumSlot && op.datumRefs[i] == null,
                        filled: op.datumRefs[i] != null,
                        onClear: () {
                          c.opCompact = true;
                          c.updateOperation((o) => o.datumRefs[i] = null);
                        },
                        hint: kind.hint,
                      ),
                    if (!op.ready &&
                        c
                            .datumChoices(op.datum!.slots[op.datumSlot].$1)
                            .isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Wrap(
                          spacing: 4,
                          runSpacing: 4,
                          children: [
                            for (final (r, l) in c.datumChoices(
                              op.datum!.slots[op.datumSlot].$1,
                            ))
                              ActionChip(
                                label: Text(l),
                                onPressed: () => c.fillDatum(
                                  r,
                                  op.datum!.slots[op.datumSlot].$1,
                                  slot: op.datumSlot,
                                ),
                              ),
                          ],
                        ),
                      ),
                  ],
                  if (op.usesTarget) ...[
                    PanelLabel(
                      op.type == FeatureType.axis ? 'Опора оси' : 'Опора точки',
                    ),
                    _hint(
                      context,
                      op.target == null,
                      op.target == null
                          ? (op.type == FeatureType.axis
                                ? 'Коснитесь прямого или кругового ребра либо цилиндрической грани'
                                : 'Коснитесь круговой кромки: точка встанет в её центр')
                          : 'Выбрано. Коснитесь другого, чтобы сменить',
                    ),
                  ],
                  if (op.usesFace) ...[
                    const PanelLabel('Грань'),
                    Row(
                      children: [
                        BsIconView(
                          BsIcons.pick,
                          size: 16,
                          color: op.face == null
                              ? SemanticColors.warning
                              : p.textMuted,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            op.face == null ? 'Коснитесь плоской грани тела' : 'Грань выбрана. Коснитесь другой, чтобы сменить',
                            style: TextStyle(
                              fontSize: 12,
                              color: op.face == null
                                  ? SemanticColors.warning
                                  : p.textMuted,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (op.usesProfiles) const PanelLabel('Контур'),
                  if (op.usesProfiles) ...[
                    if (op.faceProfiles.isNotEmpty)
                      Wrap(
                        spacing: 4,
                        runSpacing: 4,
                        children: [
                          for (final (i, f) in op.faceProfiles.toList().indexed)
                            InputChip(
                              avatar: const BsIconView(BsIcons.fltFaces, size: 16),
                              label: Text('Грань ${i + 1}'),
                              selected: true,
                              onDeleted: () => c.toggleOperationProfile(f),
                            ),
                        ],
                      ),
                    AreaLists(c: c),
                    if (c.sketchRegions.isEmpty && op.faceProfiles.isEmpty)
                      Text(
                        'Нажмите «Контур» и коснитесь замкнутой области любого чертежа или плоской грани тела',
                        style: TextStyle(color: SemanticColors.warning),
                      ),
                  ],
                  if (op.usesProfiles) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Касание плоской грани тела добавляет её как контур',
                      style: TextStyle(fontSize: 12, color: p.textMuted),
                    ),
                  ],
                  if (op.type == FeatureType.sweep) ...[
                    PanelLabel('Путь · ${op.path.length}'),
                    _hint(
                      context,
                      op.path.isEmpty,
                      op.path.isEmpty
                          ? 'Коснитесь рёбер модели или отрезков (двойное касание — весь путь) либо выберите чертёж'
                          : 'Касание ребра добавляет или убирает его',
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 4,
                      runSpacing: 4,
                      children: [
                        for (final f in c.timeline.features)
                          if (f.type == FeatureType.sketch &&
                              f.id != op.sketchId)
                            ActionChip(
                              avatar: const BsIconView(BsIcons.sweep, size: 16),
                              label: Text(f.name),
                              onPressed: () {
                                final refs = c.sketchPathRefs(f.id);
                                c.updateOperation(
                                  (o) => o
                                    ..path.clear()
                                    ..path.addAll(refs),
                                );
                              },
                            ),
                        if (op.path.isNotEmpty)
                          ActionChip(
                            avatar: const BsIconView(BsIcons.clearList, size: 16),
                            label: const Text('Очистить'),
                            onPressed: () =>
                                c.updateOperation((o) => o.path.clear()),
                          ),
                      ],
                    ),
                  ],
                  if (isRevolve) ...[
                    const PanelLabel('Ось'),
                    Row(
                      children: [
                        BsIconView(
                          BsIcons.pick,
                          size: 16,
                          color: op.axis == null
                              ? SemanticColors.warning
                              : p.textMuted,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            op.axis == null
                                ? 'Коснитесь линии на модели: оси, отрезка чертежа или ребра'
                                : 'Ось: ${c.axisLabel(op)}. Коснитесь другой линии, чтобы сменить',
                            style: TextStyle(
                              fontSize: 12,
                              color: op.axis == null
                                  ? SemanticColors.warning
                                  : p.textMuted,
                            ),
                          ),
                        ),
                      ],
                    ),
                    Row(
                      children: [
                        const Expanded(child: PanelLabel('Угол')),
                        GlassButton(
                          icon: BsIcons.flip,
                          tooltip: op.reverse
                              ? 'Вращение в обратную сторону'
                              : 'Реверс направления вращения',
                          small: true,
                          active: op.reverse,
                          onPressed: () =>
                              c.updateOperation((o) => o.reverse = !o.reverse),
                        ),
                      ],
                    ),
                    _choice(
                      context,
                      op.angleType == 'two' ? 'angle' : op.angleType,
                      const [
                        ('full', 'Полный оборот', BsIcons.revFull),
                        ('angle', 'Задать угол', BsIcons.revAngle),
                        ('range', 'От и до', BsIcons.revRange),
                      ],
                      (v) => c.updateOperation((o) {
                        o.angleType = v;
                        if (v == 'angle' && o.distance == '360 deg')
                          o.distance = '180 deg';
                      }),
                    ),
                    if (op.angleType == 'range') ...[
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(
                            child: AngleField(
                              key: const ValueKey('revolve-start'),
                              label: 'Начальный угол',
                              value: op.startAngle,
                              onChanged: (v) =>
                                  c.updateOperation((o) => o.startAngle = v),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: AngleField(
                              key: const ValueKey('revolve-end'),
                              label: 'Конечный угол',
                              value: op.endAngle,
                              onChanged: (v) =>
                                  c.updateOperation((o) => o.endAngle = v),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                  if (isExtrude) ...[
                    const PanelLabel('Направление выдавливания'),
                    _hint(
                      context,
                      false,
                      op.pickingDir
                          ? 'Коснитесь ребра, линии, оси или плоской грани'
                          : c
                                .directionLabel(op)
                                .replaceFirst(
                                  RegExp('^.'),
                                  c.directionLabel(op)[0].toUpperCase(),
                                ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 4,
                      runSpacing: 4,
                      children: [
                        ChoiceChip(
                          label: const Text('По нормали'),
                          selected: op.directionRef == null && !op.pickingDir,
                          onSelected: (_) => c.updateOperation((o) {
                            o.directionRef = null;
                            o.pickingDir = false;
                          }),
                        ),
                        ChoiceChip(
                          avatar: const BsIconView(BsIcons.pick, size: 16),
                          label: const Text('Вдоль…'),
                          selected: op.pickingDir || op.directionRef != null,
                          onSelected: (_) {
                            c.opCompact = true;
                            c.updateOperation((o) => o.pickingDir = true);
                          },
                        ),
                        ActionChip(
                          avatar: const BsIconView(BsIcons.sweep, size: 16),
                          label: const Text('По пути…'),
                          tooltip: 'Выдавить вдоль кривой: линии, дуги чертежей и рёбра модели',
                          onPressed: c.extrudeAlongPath,
                        ),
                      ],
                    ),
                    if (op.directionRef != null && op.hasTaper && !op.thin)
                      Text(
                        'С направлением уклон не применяется.',
                        style: TextStyle(fontSize: 12, color: p.textMuted),
                      ),
                    const PanelLabel('Граница'),
                    _choice(
                      context,
                      op.extent,
                      const [
                        ('distance', 'Расстояние', BsIcons.extDistance),
                        ('to', 'До объекта', BsIcons.extTo),
                        ('through_all', 'Насквозь', BsIcons.extThrough),
                      ],
                      (v) => c.updateOperation((o) {
                        o.extent = v;
                        if (v == 'to' && o.toRef == null) o.pickTarget = 'to';
                        if (v != 'to' && o.pickTarget == 'to')
                          o.pickTarget = 'profiles';
                      }),
                    ),
                    if (op.extent == 'to') ...[
                      const SizedBox(height: 6),
                      _hint(
                        context,
                        op.toRef == null,
                        op.toRef == null
                            ? 'Коснитесь плоской грани, параллельной чертежу, или кромки (вершина, центр)'
                            : op.pickTarget == 'to'
                            ? 'Коснитесь плоской грани или кромки'
                            : 'До: ${c.planeRefLabel(op.toRef)}',
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 4,
                        runSpacing: 4,
                        children: [
                          for (final (r, l) in [
                            ...c.planeChoices,
                            ...c.pointChoices,
                          ])
                            ChoiceChip(
                              label: Text(l),
                              selected: op.toRef == r,
                              onSelected: (_) => c.updateOperation((o) {
                                o.toRef = r;
                                o.pickTarget = 'profiles';
                              }),
                            ),
                          ChoiceChip(
                            avatar: const BsIconView(BsIcons.pick, size: 16),
                            label: const Text('Грань…'),
                            selected: op.pickTarget == 'to',
                            onSelected: (v) {
                              c.opCompact = v;
                              c.updateOperation(
                                (o) => o.pickTarget = v ? 'to' : 'profiles',
                              );
                            },
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 4),
                  ],
                  if (op.hasValue && !isRevolve) PanelLabel(op.valueLabel),
                  if (op.hasValue)
                    Semantics(
                      button: true,
                      label: '${op.valueLabel} ${op.distance}',
                      // протяжка влево/вправо меняет значение (как в Photoshop)
                      child: ScrubArea(
                        value: () => c.operation?.distance ?? '',
                        onChanged: (v) =>
                            c.updateOperation((o) => o.distance = v),
                        angle: op.valueDim == ValueDim.angle,
                        // прилипание к вершинам и рёбрам модели вдоль стрелки
                        snap: () {
                          final id = op.valueDim == ValueDim.angle
                              ? 'angle'
                              : 'distance';
                          final vs = c.handleSnapValues(id);
                          return op.valueDim == ValueDim.angle
                              ? [for (final x in vs) x * 180 / math.pi]
                              : vs;
                        },
                        child: InkWell(
                          borderRadius: BorderRadius.circular(Dims.fieldRadius),
                          onTap: widget.onEditDistance,
                          child: Container(
                            constraints: const BoxConstraints(minHeight: 48),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: p.glassFill,
                              borderRadius: BorderRadius.circular(
                                Dims.fieldRadius,
                              ),
                              border: Border.all(
                                color: op.error != null
                                    ? SemanticColors.warning
                                    : p.glassBorder,
                              ),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    op.distance,
                                    style: TextStyle(
                                      fontFamily: kMonoFont,
                                      fontFamilyFallback: kMonoFallback,
                                      fontSize: 16,
                                      color: p.text,
                                    ),
                                  ),
                                ),
                                Text(
                                  value(),
                                  style: TextStyle(color: p.textMuted),
                                ),
                                if (op.valueDim == ValueDim.length &&
                                    c.canGeoPick)
                                  MeasureButton(
                                    c: c,
                                    title: op.valueLabel,
                                    // сторона остаётся прежней
                                    onValue: (v) => c.updateOperation(
                                      (o) => o.distance =
                                          o.distance.trim().startsWith('-')
                                          ? '-$v mm'
                                          : '$v mm',
                                    ),
                                  ),
                                const SizedBox(width: 6),
                                BsIconView(
                                  BsIcons.scrub,
                                  size: 18,
                                  color: p.textMuted,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (op.error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        op.error!,
                        style: const TextStyle(
                          color: SemanticColors.warning,
                          fontSize: 12,
                        ),
                      ),
                    )
                  else if (op.previewProblem != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        op.previewProblem!,
                        style: const TextStyle(
                          color: SemanticColors.warning,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  if (op.usesFace)
                    Row(
                      children: [
                        const Expanded(child: PanelLabel('Сторона')),
                        GlassButton(
                          icon: BsIcons.flip,
                          tooltip: 'Сместить в другую сторону',
                          small: true,
                          active: op.negativeOffset,
                          onPressed: () => c.updateOperation(
                            (o) => o.distance = FeatureOp.negate(o.distance),
                          ),
                        ),
                      ],
                    ),
                  if (isExtrude)
                    Row(
                      children: [
                        const Expanded(child: PanelLabel('Направление')),
                        GlassButton(
                          icon: BsIcons.flip,
                          tooltip: 'Перевернуть',
                          small: true,
                          active: op.flip,
                          onPressed: () =>
                              c.updateOperation((o) => o.flip = !o.flip),
                        ),
                      ],
                    ),
                  if (isExtrude)
                    _choice(context, op.direction, const [
                      ('one', 'Одна сторона', BsIcons.extOne),
                      ('symmetric', 'Симметрично', BsIcons.extSymmetric),
                    ], (v) => c.updateOperation((o) => o.direction = v)),
                  if (op.usesProfiles) const PanelLabel('Результат'),
                  if (op.usesProfiles)
                    _choice(context, op.operation, const [
                      ('new', 'Новое тело', BsIcons.opNew),
                      ('join', 'Присоединить', BsIcons.opJoin),
                      ('cut', 'Вырезать', BsIcons.opCut),
                      ('intersect', 'Пересечь', BsIcons.opIntersect),
                    ], (v) => c.updateOperation((o) => o.operation = v)),
                  if (isExtrude || isRevolve)
                    ..._fnSection(
                      context,
                      c,
                      op,
                      op.fnFns,
                      kBodyFunctions,
                      'Оси — локальные оси контура, центр — центр тела. Переменные: distance, length, angle, _% (=1) и параметры документа.',
                    ),
                  if (isExtrude)
                    TextButton.icon(
                      onPressed: () => setState(() => _more = !_more),
                      icon: BsIconView(_more ? StdIcons.expandLess : StdIcons.expandMore),
                      label: const Text('Ещё'),
                    ),
                  AnimatedSize(
                    duration: Motion.quick,
                    child: _more && isExtrude
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              SwitchListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                title: const Text('Тонкая стенка'),
                                value: op.thin,
                                onChanged: (v) =>
                                    c.updateOperation((o) => o.thin = v),
                              ),
                              if (op.thin) ...[
                                AngleField(
                                  key: const ValueKey('thin-thickness'),
                                  label: 'Толщина',
                                  measure: c,
                                  value: op.thickness,
                                  onChanged: (v) =>
                                      c.updateOperation((o) => o.thickness = v),
                                ),
                                const SizedBox(height: 6),
                                _choice(
                                  context,
                                  op.thinSide,
                                  const [
                                    ('inside', 'Внутрь', BsIcons.thinInside),
                                    (
                                      'center',
                                      'По центру',
                                      BsIcons.thinCenter,
                                    ),
                                    ('outside', 'Наружу', BsIcons.thinOutside),
                                  ],
                                  (v) =>
                                      c.updateOperation((o) => o.thinSide = v),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'С тонкой стенкой уклон не применяется.',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: p.textMuted,
                                  ),
                                ),
                              ],
                              if (!op.thin) ...[
                                const PanelLabel('Уклон стенок'),
                                TaperInput(
                                  value: op.taper,
                                  onChanged: (v) => c.updateOperation(
                                    (o) => o.taper = v.trim().isEmpty
                                        ? '0 deg'
                                        : v,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'Больше нуля — тело расширяется по мере вытягивания, меньше — сужается.',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: p.textMuted,
                                  ),
                                ),
                                if (op.hasTaper && c.operationHasHoles) ...[
                                  const SizedBox(height: 10),
                                  const PanelLabel('Уклон отверстия'),
                                  _choice(
                                    context,
                                    op.taperLink,
                                    const [
                                      ('same', 'Одинаково', BsIcons.taperSame),
                                      (
                                        'opposite',
                                        'Зеркально',
                                        BsIcons.taperOpposite,
                                      ),
                                      ('separate', 'Раздельно', BsIcons.taperSeparate),
                                    ],
                                    (v) => c.updateOperation(
                                      (o) => o.taperLink = v,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  if (op.taperLink == 'separate')
                                    TaperInput(
                                      key: const ValueKey('taper-inner'),
                                      value: op.taperInner,
                                      onChanged: (v) => c.updateOperation(
                                        (o) => o.taperInner = v.trim().isEmpty
                                            ? '0 deg'
                                            : v,
                                      ),
                                    )
                                  else
                                    Text(
                                      op.taperLink == 'same'
                                          ? 'Отверстие наклонено так же, как внешний контур: толщина стенки сохраняется.'
                                          : 'Отверстие наклонено зеркально: при расширении тела оно сужается.',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: p.textMuted,
                                      ),
                                    ),
                                ],
                              ],
                            ],
                          )
                        : const SizedBox(width: double.infinity),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: GlassButton(
                  icon: BsIcons.close,
                  label: 'Отмена',
                  tooltip: 'Отмена (Esc)',
                  expand: true,
                  danger: true,
                  onPressed: c.cancelOperation,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: GlassButton(
                  icon: BsIcons.apply,
                  label: 'Готово',
                  tooltip: 'Готово (Enter)',
                  primary: true,
                  expand: true,
                  onPressed: op.error == null && op.ready
                      ? c.commitOperation
                      : null,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _hint(BuildContext context, bool warn, String text) {
    final p = GlassPalette.of(context);
    return Row(
      children: [
        BsIconView(
          BsIcons.pick,
          size: 16,
          color: warn ? SemanticColors.warning : p.textMuted,
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 12,
              color: warn ? SemanticColors.warning : p.textMuted,
            ),
          ),
        ),
      ],
    );
  }

  /// Булева операция и перемещение тел.
  // Функции с пресетами (паттерны — на копию, extrude/revolve — на тело),
  // свёрнуты в кнопку «Функции», чтобы не тратить место в панели.
  List<Widget> _fnSection(
    BuildContext context,
    EditorController c,
    FeatureOp op,
    Map<String, String> store,
    List<(String, String, String)> keys,
    String hint,
  ) => [
    const SizedBox(height: 6),
    TextButton.icon(
      onPressed: () => setState(() => _showFns = !_showFns),
      icon: BsIconView(_showFns ? StdIcons.expandLess : StdIcons.expandMore),
      label: const Text('Функции'),
    ),
    if (_showFns) ...[
      Text(
        hint,
        style: TextStyle(
          fontSize: 12,
          color: GlassScope.paletteOf(context).textMuted,
        ),
      ),
      for (final (k, label, unit) in keys)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AngleField(
                key: ValueKey(
                  '${identical(store, op.fnFns) ? 'bfn' : 'pfn'}-$k',
                ),
                label: unit.isEmpty ? label : '$label, $unit',
                value: store[k] ?? '',
                onChanged: (v) => c.updateOperation((o) => store[k] = v),
              ),
              const SizedBox(height: 4),
              Wrap(
                spacing: 4,
                runSpacing: 4,
                children: [
                  for (final pr in ArrayPreset.all)
                    IconButton(
                      tooltip: pr.label,
                      visualDensity: VisualDensity.compact,
                      icon: BsIconView(pr.icon, size: 18),
                      onPressed: () =>
                          c.updateOperation((o) => store[k] = pr.formula(k)),
                    ),
                ],
              ),
            ],
          ),
        ),
    ],
  ];
  List<Widget> _bodiesSection(BuildContext context, FeatureOp op) {
    if (!op.usesBodies) return const [];
    final c = widget.c;
    final names = {for (final f in c.timeline.features) f.id: f.name};
    String name(ModelPick b) => names[b.bodyId] ?? 'Тело ${b.bodyId}';
    if (op.type == FeatureType.boolean) {
      return [
        const PanelLabel('Цель'),
        _hint(
          context,
          op.bodies.isEmpty,
          op.bodies.isEmpty
              ? 'Коснитесь тела, которое изменится'
              : name(op.bodies.first),
        ),
        PanelLabel(
          'Инструменты · ${op.bodies.length > 1 ? op.bodies.length - 1 : 0}',
        ),
        _hint(
          context,
          op.bodies.length < 2,
          op.bodies.length < 2
              ? 'Коснитесь тел-инструментов'
              : op.bodies.skip(1).map(name).join(', '),
        ),
        const PanelLabel('Операция'),
        _choice(context, op.operation == 'new' ? 'join' : op.operation, const [
          ('join', 'Объединить', BsIcons.opJoin),
          ('cut', 'Вычесть', BsIcons.opCut),
          ('intersect', 'Пересечь', BsIcons.opIntersect),
        ], (v) => c.updateOperation((o) => o.operation = v)),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('Сохранить инструменты'),
          value: op.keepTools,
          onChanged: (v) => c.updateOperation((o) => o.keepTools = v),
        ),
      ];
    }
    Widget planeChips() => Wrap(
      spacing: 4,
      runSpacing: 4,
      children: [
        for (final (r, l) in c.planeChoices)
          ChoiceChip(
            label: Text(l),
            selected: op.planeRef == r,
            onSelected: (_) => c.updateOperation((o) {
              o.planeRef = r;
              o.pickingPlane = false;
            }),
          ),
        ChoiceChip(
          avatar: const BsIconView(BsIcons.pick, size: 16),
          label: const Text('Грань…'),
          selected: op.pickingPlane,
          onSelected: (v) {
            c.opCompact = v;
            c.updateOperation((o) => o.pickingPlane = v);
          },
        ),
      ],
    );
    List<Widget> result() => [
      const PanelLabel('Результат'),
      _choice(context, op.operation == 'join' ? 'join' : 'new', const [
        ('new', 'Отдельные тела', BsIcons.opNew),
        ('join', 'Объединить', BsIcons.opJoin),
      ], (v) => c.updateOperation((o) => o.operation = v)),
    ];
    // функции на копию (0.28): формулы и пресеты
    List<Widget> functions() => _fnSection(
      context,
      c,
      op,
      op.patFns,
      const [...kArrayFunctions, ('z_offset', 'Смещение Z', 'мм')],
      op.type == FeatureType.patternCircular
          ? 'Переменные: i, n, angle, _% (0…1). Повороты angle_x/y/z — вокруг осей X/Y/Z через центр копии.'
          : op.type == FeatureType.patternPath
          ? 'Переменные: i, n, length, curr_angle, length_%, _%. Повороты angle_x/y/z — вокруг осей X/Y/Z через центр копии.'
          : 'Переменные: i, n, _% (0…1). Повороты angle_x/y/z — вокруг осей X/Y/Z через центр копии.',
    );
    switch (op.type) {
      case FeatureType.splitBody:
        return [
          const PanelLabel('Тело'),
          _hint(
            context,
            op.bodies.isEmpty,
            op.bodies.isEmpty
                ? 'Коснитесь тела, которое нужно разделить'
                : name(op.bodies.first),
          ),
          const PanelLabel('Чем разделить'),
          _hint(
            context,
            op.planeRef == null,
            op.pickingPlane
                ? 'Коснитесь плоской грани или другого тела'
                : 'Инструмент: ${c.planeRefLabel(op.planeRef)}',
          ),
          const SizedBox(height: 6),
          planeChips(),
        ];
      case FeatureType.mirrorBody:
        return [
          PanelLabel('Тела · ${op.bodies.length}'),
          _hint(
            context,
            op.bodies.isEmpty,
            op.bodies.isEmpty
                ? 'Коснитесь тел для отражения'
                : op.bodies.map(name).join(', '),
          ),
          const PanelLabel('Плоскость симметрии'),
          _hint(
            context,
            op.planeRef == null,
            op.pickingPlane
                ? 'Коснитесь плоской грани'
                : 'Плоскость: ${c.planeRefLabel(op.planeRef)}',
          ),
          const SizedBox(height: 6),
          planeChips(),
          ...result(),
        ];
      case FeatureType.patternPath:
        return [
          PanelLabel('Тела · ${op.bodies.length}'),
          _hint(
            context,
            op.bodies.isEmpty,
            op.bodies.isEmpty
                ? 'Коснитесь тел для массива'
                : op.bodies.map(name).join(', '),
          ),
          PanelLabel('Путь · ${op.path.length}'),
          _hint(
            context,
            op.path.isEmpty,
            op.path.isEmpty
                ? 'Коснитесь рёбер или отрезков (двойное касание — весь путь) либо выберите чертёж'
                : 'Касание ребра добавляет или убирает его',
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final f in c.timeline.features)
                if (f.type == FeatureType.sketch)
                  ActionChip(
                    avatar: const BsIconView(BsIcons.sweep, size: 16),
                    label: Text(f.name),
                    onPressed: () {
                      final refs = c.sketchPathRefs(f.id);
                      c.updateOperation(
                        (o) => o
                          ..path.clear()
                          ..path.addAll(refs),
                      );
                    },
                  ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: AngleField(
                  key: const ValueKey('ppath-count'),
                  label: 'Количество',
                  value: op.count,
                  onChanged: (v) => c.updateOperation((o) => o.count = v),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: AngleField(
                  key: const ValueKey('ppath-spacing'),
                  label: 'Шаг (0 — по всей длине)',
                  measure: c,
                  value: op.spacing,
                  onChanged: (v) => c.updateOperation((o) => o.spacing = v),
                ),
              ),
            ],
          ),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Поворачивать по пути'),
            value: op.align,
            onChanged: (v) => c.updateOperation((o) => o.align = v),
          ),
          ...functions(),
          ...result(),
        ];
      case FeatureType.patternLinear:
      case FeatureType.patternCircular:
        final lin = op.type == FeatureType.patternLinear;
        return [
          PanelLabel('Тела · ${op.bodies.length}'),
          _hint(
            context,
            op.bodies.isEmpty,
            op.bodies.isEmpty
                ? 'Коснитесь тел для массива'
                : op.bodies.map(name).join(', '),
          ),
          PanelLabel(lin ? 'Направление' : 'Ось'),
          _hint(
            context,
            op.axis == null,
            op.axis == null
                ? 'Коснитесь оси координат или ребра'
                : '${c.axisLabel(op)}. Коснитесь другой, чтобы сменить',
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: AngleField(
                  key: const ValueKey('pattern-count'),
                  label: 'Количество',
                  value: op.count,
                  onChanged: (v) => c.updateOperation((o) => o.count = v),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: lin
                    ? AngleField(
                        key: const ValueKey('pattern-spacing'),
                        label: 'Шаг',
                        measure: c,
                        value: op.spacing,
                        onChanged: (v) =>
                            c.updateOperation((o) => o.spacing = v),
                      )
                    : AngleField(
                        key: const ValueKey('pattern-angle'),
                        label: 'Угол',
                        value: op.patAngle,
                        onChanged: (v) =>
                            c.updateOperation((o) => o.patAngle = v),
                      ),
              ),
            ],
          ),
          if (!lin) ...[
            const SizedBox(height: 6),
            AngleField(
              key: const ValueKey('pattern-start'),
              label: 'Начальный угол (поворот первого)',
              value: op.patStart,
              onChanged: (v) => c.updateOperation((o) => o.patStart = v),
            ),
            const SizedBox(height: 6),
            _choice(context, op.patCw ? 'cw' : 'ccw', const [
              ('ccw', 'Против часовой', BsIcons.ccw),
              ('cw', 'По часовой', BsIcons.cw),
            ], (v) => c.updateOperation((o) => o.patCw = v == 'cw')),
          ],
          ...functions(),
          ...result(),
        ];
      default:
    }
    return [
      PanelLabel('Тела · ${op.bodies.length}'),
      _hint(
        context,
        op.bodies.isEmpty,
        op.bodies.isEmpty
            ? 'Коснитесь тел, которые нужно переместить'
            : op.bodies.map(name).join(', '),
      ),
      if (!op.rotateOnly) const PanelLabel('Сдвиг'),
      if (!op.rotateOnly)
        Row(
          children: [
            for (final (i, l) in const ['X', 'Y', 'Z'].indexed) ...[
              if (i > 0) const SizedBox(width: 6),
              Expanded(
                child: AngleField(
                  key: ValueKey('move-$l'),
                  label: l,
                  measure: c,
                  value: op.translate[i],
                  onChanged: (v) =>
                      c.updateOperation((o) => o.translate[i] = v),
                ),
              ),
            ],
          ],
        ),
      const PanelLabel('Поворот'),
      _hint(
        context,
        false,
        op.axis == null
            ? 'Коснитесь оси координат или ребра, чтобы повернуть'
            : 'Ось: ${c.axisLabel(op)}. Коснитесь другой, чтобы сменить',
      ),
      if (op.axis != null) ...[
        const SizedBox(height: 6),
        AngleField(
          key: const ValueKey('move-angle'),
          label: 'Угол',
          value: op.rotAngle,
          onChanged: (v) => c.updateOperation((o) => o.rotAngle = v),
        ),
      ],
      SwitchListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: const Text('Копия (исходное тело остаётся)'),
        value: op.copy,
        onChanged: op.bodies.length > 1
            ? null
            : (v) => c.updateOperation((o) => o.copy = v),
      ),
    ];
  }

  Widget _choice(
    BuildContext context,
    String value,
    List<(String, String, BsIcon)> items,
    ValueChanged<String> onChanged,
  ) {
    return LayoutBuilder(
      builder: (context, cons) {
        final showLabel = cons.maxWidth >= items.length * 120;
        return GlassSegmented<String>(
          value: value,
          items: [
            for (final (v, l, i) in items)
              (value: v, icon: i, label: l, showLabel: showLabel),
          ],
          onChanged: onChanged,
        );
      },
    );
  }
}

/// Кнопка с вариантами по окружности: наведение мыши или пера (с задержкой)
/// либо удержание пальца раскрывает варианты вокруг кнопки чуть большим
/// радиусом; остальные кнопки на это время закрыты подложкой.
class RadialVariants extends StatefulWidget {
  const RadialVariants({
    super.key,
    required this.cmd,
    required this.variants,
    this.width,
    this.label,
  });
  final double? width;
  final String? label;
  final Command cmd;
  final List<Command> variants;

  @override
  State<RadialVariants> createState() => _RadialVariantsState();
}

class _RadialVariantsState extends State<RadialVariants> {
  OverlayEntry? _entry;
  Timer? _hoverTimer;

  @override
  void dispose() {
    _hoverTimer?.cancel();
    _close();
    super.dispose();
  }

  void _close() {
    _entry?.remove();
    _entry = null;
  }

  void _open() {
    if (_entry != null || !mounted) return;
    final box = context.findRenderObject() as RenderBox?;
    final overlay = Overlay.maybeOf(context);
    if (box == null || overlay == null) return;
    final ob = overlay.context.findRenderObject() as RenderBox;
    final center = box.localToGlobal(
      box.size.center(Offset.zero),
      ancestor: ob,
    );
    final palette = GlassScope.paletteOf(context);
    final light = GlassScope.lightOf(context);
    const vSize = Dims.roundButton + 4;
    final n = widget.variants.length;
    // радиус чуть больше кнопки: кнопка + зазор + половина варианта
    final r = box.size.shortestSide / 2 + 6 + vSize / 2;
    // дуга слева от кнопки (панель у правого края)
    final spread = n <= 1 ? 0.0 : math.min(math.pi * 0.9, (n - 1) * 0.95);
    _entry = OverlayEntry(
      builder: (ctx) => GlassScope(
        palette: palette,
        light: light,
        child: Stack(
          children: [
            Positioned.fill(
              child: MouseRegion(
                onHover: (e) {
                  if ((e.localPosition - center).distance > r + vSize) _close();
                },
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _close,
                  child: const ColoredBox(color: Color(0x33000000)),
                ),
              ),
            ),
            Positioned(
              left: center.dx - box.size.width / 2,
              top: center.dy - box.size.height / 2,
              width: box.size.width,
              height: box.size.height,
              child: CommandButton(widget.cmd),
            ),
            for (var k = 0; k < n; k++)
              Builder(
                builder: (_) {
                  final a =
                      math.pi +
                      (n <= 1 ? 0 : -spread / 2 + spread * k / (n - 1));
                  final o = center + Offset(math.cos(a), math.sin(a)) * r;
                  final v = widget.variants[k];
                  return Positioned(
                    left: o.dx - vSize / 2 - 4,
                    top: o.dy - vSize / 2 - 4,
                    child: StaggerIn(
                      delay: Duration(milliseconds: 30 * k),
                      child: GlassButton(
                        icon: v.icon,
                        tooltip: v.tooltip,
                        active: v.active,
                        onPressed: () {
                          _close();
                          v.run?.call();
                        },
                      ),
                    ),
                  );
                },
              ),
          ],
        ),
      ),
    );
    overlay.insert(_entry!);
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.cmd;
    return GlassButton(
      icon: t.icon,
      tooltip: '${t.tooltip} — удержание: варианты',
      label: widget.label,
      expand: widget.label != null,
      width: widget.width,
      active: t.active,
      onPressed: t.enabled ? t.run : null,
      onLongPress: _open,
      onHover: (v) {
        _hoverTimer?.cancel();
        if (v) _hoverTimer = Timer(const Duration(milliseconds: 450), _open);
      },
    );
  }
}

/// Уклон стенок: быстрые значения −10…10° в одну строку (если не
/// помещаются — не показываются) и под ними поле ввода на всю ширину.
/// Поле угла с подписью: «30°» ↔ «30 deg», выражения передаются как есть.
class AngleField extends StatefulWidget {
  const AngleField({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.measure,
    this.unit = ' mm',
  });

  /// Длина: число можно взять с модели (см. [ValueField.measure]).
  final EditorController? measure;
  final String unit;
  final String label;
  final String value;
  final ValueChanged<String> onChanged;

  @override
  State<AngleField> createState() => _AngleFieldState();
}

class _AngleFieldState extends State<AngleField> {
  late final _t = TextEditingController(
    text: _TaperInputState._show(widget.value),
  );
  final _focus = FocusNode();

  @override
  void didUpdateWidget(AngleField old) {
    super.didUpdateWidget(old);
    final v = _TaperInputState._show(widget.value);
    if (!_focus.hasFocus && v != _t.text) _t.text = v;
  }

  @override
  void dispose() {
    _t.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    return ValueField(
      controller: _t,
      focusNode: _focus,
      style: TextStyle(color: p.text, fontSize: 14),
      label: widget.label,
      angle:
          widget.label.contains('°') ||
          widget.label.toLowerCase().contains('угол'),
      integer: widget.label.startsWith('Количество'),
      measure: widget.measure,
      unit: widget.unit,
      decoration: InputDecoration(
        isDense: true,
        filled: true,
        labelStyle: TextStyle(color: p.textMuted, fontSize: 12),
        fillColor: Color.alphaBlend(
          Colors.white.withValues(alpha: 0.16),
          p.glassFill,
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 10,
          vertical: 10,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide.none,
        ),
      ),
      onChanged: (v) => widget.onChanged(
        v.replaceAll('°', ' deg').replaceAll(RegExp(r'\s+'), ' ').trim(),
      ),
    );
  }
}

class TaperInput extends StatefulWidget {
  const TaperInput({super.key, required this.value, required this.onChanged});
  final String value;
  final ValueChanged<String> onChanged;

  @override
  State<TaperInput> createState() => _TaperInputState();
}

class _TaperInputState extends State<TaperInput> {
  late final _t = TextEditingController(text: _show(widget.value));
  final _focus = FocusNode();

  static const presets = [-10, -5, 0, 5, 10];

  /// «5 deg» → «5°» для показа; ядро понимает и то и другое.
  static String _show(String v) => v.replaceAll(RegExp(r'\s*deg\b'), '°');

  @override
  void didUpdateWidget(TaperInput old) {
    super.didUpdateWidget(old);
    if (!_focus.hasFocus && _show(widget.value) != _t.text)
      _t.text = _show(widget.value);
  }

  @override
  void dispose() {
    _t.dispose();
    _focus.dispose();
    super.dispose();
  }

  String _norm(String v) =>
      v.replaceAll('°', ' deg').replaceAll(RegExp(r'\s+'), ' ').trim();

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final cur = _norm(widget.value).replaceAll(' ', '');
    return LayoutBuilder(
      builder: (context, cons) {
        // пять кнопок по ≥ 40 dp и зазоры
        final fits =
            cons.maxWidth >= presets.length * 40 + (presets.length - 1) * 4;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (fits)
              Row(
                children: [
                  for (final (i, v) in presets.indexed) ...[
                    if (i > 0) const SizedBox(width: 4),
                    Expanded(
                      child: _Preset(
                        label: '$v°',
                        selected: cur == '${v}deg',
                        onTap: () {
                          _t.text = '$v°';
                          widget.onChanged('$v deg');
                        },
                      ),
                    ),
                  ],
                ],
              ),
            if (fits) const SizedBox(height: 6),
            ValueField(
              controller: _t,
              focusNode: _focus,
              angle: true,
              empty: () => '0°',
              style: TextStyle(color: p.text, fontSize: 14),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
                signed: true,
              ),
              decoration: InputDecoration(
                isDense: true,
                filled: true,
                // чуть светлее панели
                fillColor: Color.alphaBlend(
                  Colors.white.withValues(alpha: 0.16),
                  p.glassFill,
                ),
                hintText: 'например 3 deg или angle_param',
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide.none,
                ),
                suffixText: '',
              ),
              onChanged: (v) => widget.onChanged(_norm(v)),
            ),
          ],
        );
      },
    );
  }
}

class _Preset extends StatelessWidget {
  const _Preset({
    required this.label,
    required this.selected,
    required this.onTap,
  });
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    return Material(
      color: selected ? p.highlightFill : p.glassFill,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: selected ? p.highlightBorder : p.glassBorder),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: SizedBox(
          height: 34,
          child: Center(
            child: FittedBox(
              child: Text(
                label,
                maxLines: 1,
                style: TextStyle(
                  color: p.text,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Строка слота опоры: что нужно, что выбрано, сброс.
class _DatumSlotRow extends StatelessWidget {
  const _DatumSlotRow({
    required this.label,
    required this.value,
    required this.active,
    required this.filled,
    required this.onClear,
    required this.hint,
  });
  final String label;
  final String value;
  final bool active;
  final bool filled;
  final VoidCallback onClear;
  final String hint;

  @override
  Widget build(BuildContext context) {
    final p = GlassPalette.of(context);
    final color = active ? SemanticColors.warning : p.textMuted;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          BsIconView(
            filled
                ? StdIcons.done
                : (active ? BsIcons.pick : StdIcons.todo),
            size: 16,
            color: color,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              filled
                  ? '$label: $value'
                  : (active ? '$label — коснитесь: $hint' : label),
              style: TextStyle(fontSize: 12, color: color),
            ),
          ),
          if (filled)
            GlassButton(
              icon: BsIcons.close,
              tooltip: 'Выбрать заново',
              small: true,
              onPressed: onClear,
            ),
        ],
      ),
    );
  }
}

/// Кнопки «что выбирают касания» в окне операции: контур, направление,
/// ось, путь, грани, тела… Активная подсвечена; касания в 3D (по
/// чертежам и модели) идут в неё.
class _PickTargets extends StatelessWidget {
  const _PickTargets({
    required this.c,
    required this.op,
    this.strip = false,
  });
  final EditorController c;
  final FeatureOp op;

  /// Одна строка с прокруткой — в свёрнутом окне.
  final bool strip;

  @override
  Widget build(BuildContext context) {
    final items = <(String, String, BsIcon, String, bool, VoidCallback)>[];
    if (op.spec != null) {
      final act = op.activePick;
      for (final f in op.pickFields) {
        final v = op.values[f.key];
        final n = v is List ? '${v.length}' : (v == null ? '—' : '✓');
        items.add((
          f.key,
          f.label,
          _icon(f.kind),
          n,
          act?.key == f.key,
          () => c.updateOperation((o) => o.pickField = f.key),
        ));
      }
    } else if (op.pickTargets.isNotEmpty) {
      for (final t in op.pickTargets) {
        final (label, icon, n) = switch (t) {
          'profiles' => ('Контур', BsIcons.fltContours, '${op.profiles.length}'),
          'direction' => (
            'Направление',
            BsIcons.datumAxisNormal,
            op.directionRef == null ? 'норм.' : '✓',
          ),
          'to' => (
            'До объекта',
            BsIcons.extTo,
            op.toRef == null ? '—' : '✓',
          ),
          'axis' => ('Ось', BsIcons.axis, op.axis == null ? '—' : '✓'),
          _ => ('Путь', BsIcons.sweep, '${op.path.length}'),
        };
        items.add((
          t,
          label,
          icon,
          n,
          op.pickTarget == t,
          () => c.updateOperation((o) => o.pickTarget = t),
        ));
      }
    }
    if (items.length < 2 && op.spec == null) return const SizedBox.shrink();
    if (items.isEmpty) return const SizedBox.shrink();
    if (strip && items.length < 2) return const SizedBox.shrink();
    final p = GlassPalette.of(context);
    final chips = [
      for (final (key, label, icon, n, active, onTap) in items)
        ChoiceChip(
          key: ValueKey('pick-$key'),
          avatar: BsIconView(icon, size: 16),
          label: Text('$label · $n'),
          selected: active,
          onSelected: (_) {
            // на телефоне окно сворачивается и открывает модель
            c.opCompact = true;
            onTap();
          },
        ),
    ];
    if (strip) {
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(spacing: 4, children: chips),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Выбор касанием',
            style: TextStyle(fontSize: 12, color: p.textMuted),
          ),
          const SizedBox(height: 4),
          Wrap(spacing: 4, runSpacing: 4, children: chips),
        ],
      ),
    );
  }

  static BsIcon _icon(FieldKind k) => switch (k) {
    FieldKind.faces => BsIcons.fltFaces,
    FieldKind.bodies || FieldKind.body => BsIcons.fltBodies,
    FieldKind.plane => BsIcons.plane,
    FieldKind.point => BsIcons.dpoint,
    FieldKind.path => BsIcons.sweep,
    FieldKind.profiles => BsIcons.fltContours,
    _ => BsIcons.pick,
  };
}

/// Поля операции, описанной таблицей (ядро 0.14): числа, переключатели,
/// варианты, выбранные ссылки и чипы для плоскостей, точек и чертежей.
/// Потерянные ссылки операции: каждую можно выбрать заново касанием
/// (грань, ребро, линия или область чертежа) или убрать из списка.
class _BrokenRefs extends StatelessWidget {
  const _BrokenRefs({required this.c});
  final EditorController c;

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    return Container(
      key: const ValueKey('broken-refs'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: SemanticColors.error.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: SemanticColors.error.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Row(
            children: [
              BsIconView(BsIcons.unlinkPattern, size: 16, color: SemanticColors.error),
              SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Ссылки потеряны после правки выше по истории — выберите заново',
                  style: TextStyle(fontSize: 12, color: SemanticColors.error),
                ),
              ),
            ],
          ),
          for (final r in c.brokenRefs)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      EditorController.refLabel(r),
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: p.text,
                      ),
                    ),
                  ),
                  GlassButton(
                    key: ValueKey('replace-${r.ref}'),
                    icon: BsIcons.pick,
                    label: c.replacingRef == r.ref ? 'Коснитесь…' : 'Выбрать',
                    tooltip: 'Выбрать заново касанием',
                    small: true,
                    active: c.replacingRef == r.ref,
                    onPressed: () => c.startReplaceRef(
                      c.replacingRef == r.ref ? null : r.ref,
                    ),
                  ),
                  const SizedBox(width: 4),
                  GlassButton(
                    icon: BsIcons.delete,
                    tooltip: 'Убрать из операции',
                    small: true,
                    danger: true,
                    onPressed: () => c.dropBrokenRef(r.ref),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Цвета света: белые по цветовой температуре и обычные цветные.
const _lightColors = [
  ('Свеча, около 2000 K', '#FFB46B'),
  ('Тёплый белый, 2700 K', '#FFD9A8'),
  ('Нейтральный белый, 4000 K', '#FFEBD6'),
  ('Холодный белый, 6500 K', '#F6F7FF'),
  ('Красный', '#FF3B30'),
  ('Оранжевый', '#FF9500'),
  ('Зелёный', '#34C759'),
  ('Голубой', '#32C8FF'),
  ('Синий', '#2F6BFF'),
  ('Фиолетовый', '#B04CFF'),
];

class _SpecFields extends StatelessWidget {
  const _SpecFields({required this.c, required this.op});
  final EditorController c;
  final FeatureOp op;

  @override
  Widget build(BuildContext context) {
    final p = GlassPalette.of(context);
    final v = op.values;
    final act = op.activePick;
    final out = <Widget>[];
    Widget? left; // поле в половину ширины, ждущее пару
    void half(Widget w) {
      final l = left;
      if (l == null) {
        left = w;
        return;
      }
      left = null;
      out.add(
        Row(
          children: [
            Expanded(child: l),
            const SizedBox(width: 6),
            Expanded(child: w),
          ],
        ),
      );
    }

    for (final f in op.spec!.fields) {
      if (!f.active(v) || f.shown?.call(v) == false) continue;
      if (f.section != null) out.add(PanelLabel(f.section!));
      switch (f.kind) {
        case FieldKind.length || FieldKind.angle || FieldKind.number:
          (f.half ? half : out.add)(
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: AngleField(
                key: ValueKey('spec-${f.key}'),
                label: f.label,
                measure: f.kind == FieldKind.length ? c : null,
                value: '${v[f.key] ?? f.def ?? ''}',
                onChanged: (x) => c.setSpecValue(f.key, x),
              ),
            ),
          );
        case FieldKind.hidden:
          break;
        case FieldKind.share:
          final share = (v[f.key] as num? ?? f.def as num? ?? 1).toDouble();
          out.add(PanelLabel('${f.label}: ${(share * 100).round()} %'));
          out.add(
            Slider(
              key: ValueKey('spec-${f.key}'),
              value: share.clamp(0.05, 1),
              min: 0.05,
              onChanged: (x) =>
                  c.setSpecValue(f.key, (x * 100).round() / 100),
            ),
          );
        case FieldKind.toggle:
          out.add(
            SwitchListTile(
              key: ValueKey('spec-${f.key}'),
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(f.label),
              value: v[f.key] == true,
              onChanged: (x) => c.setSpecValue(f.key, x),
            ),
          );
        case FieldKind.choice:
          out.add(PanelLabel(f.label));
          out.add(
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: [
                for (final (k, l) in f.choices)
                  ChoiceChip(
                    label: Text(l),
                    selected: v[f.key] == k,
                    onSelected: (_) => c.setSpecValue(f.key, k),
                  ),
              ],
            ),
          );
        case FieldKind.color:
          final rgb = PaintRule.parseHex('${v[f.key]}');
          out.add(PanelLabel(f.label));
          out.add(
            Wrap(
              children: [
                for (final (name, hex) in _lightColors)
                  ColorSwatchButton(
                    rgb: PaintRule.parseHex(hex),
                    name: name,
                    active: rgb == PaintRule.parseHex(hex),
                    onTap: () => c.setSpecValue(f.key, hex),
                  ),
              ],
            ),
          );
        case FieldKind.position:
          final pos = (v[f.key] as List? ?? const [0.0, 0.0]).cast<num>();
          out.add(PanelLabel(f.label));
          out.add(
            Row(
              children: [
                for (final i in [0, 1]) ...[
                  if (i == 1) const SizedBox(width: 6),
                  Expanded(
                    child: AngleField(
                      key: ValueKey('spec-${f.key}-$i'),
                      label: i == 0 ? 'u, мм' : 'v, мм',
                      measure: c,
                      unit: '',
                      value: '${pos[i]}',
                      onChanged: (x) {
                        final d = double.tryParse(
                          x
                              .replaceAll(',', '.')
                              .replaceAll(RegExp(r'[^0-9.+-]'), ''),
                        );
                        if (d == null) return;
                        c.setSpecValue(f.key, [
                          for (var k = 0; k < 2; k++)
                            k == i ? d : pos[k].toDouble(),
                        ]);
                      },
                    ),
                  ),
                ],
              ],
            ),
          );
        case FieldKind.sketch:
          final sks = c.timeline.features
              .where((x) => x.type == FeatureType.sketch)
              .toList();
          out.add(PanelLabel(f.label));
          out.add(
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: [
                for (final s in sks)
                  ChoiceChip(
                    label: Text(s.name),
                    selected: v[f.key] == s.id,
                    onSelected: (_) => c.setSpecValue(f.key, s.id),
                  ),
                if (sks.isEmpty)
                  Text(
                    'Нужен чертёж с точками — центрами отверстий',
                    style: TextStyle(
                      fontSize: 12,
                      color: SemanticColors.warning,
                    ),
                  ),
              ],
            ),
          );
        default:
          // ссылки: что выбрано и подсказка; плоскость и точка — ещё чипы
          final isAct = act?.key == f.key;
          final val = v[f.key];
          final list = val is List
              ? val.cast<String>()
              : <String>[if (val is String) val];
          out.add(PanelLabel(f.label));
          if (!f.isList && !f.required && val != null && f.def == null) {
            out.add(
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => c.setSpecValue(f.key, null),
                  icon: const BsIconView(BsIcons.close, size: 16),
                  label: const Text('Не задавать'),
                ),
              ),
            );
          }
          out.add(
            Text(
              list.isEmpty
                  ? (isAct
                        ? 'Коснитесь: ${f.hint ?? f.label.toLowerCase()}'
                        : 'Не выбрано — нажмите «${f.label}» выше')
                  : f.isList
                  ? 'Выбрано: ${c.regionIds(0, list.toSet()).length}${isAct ? '. Касание добавляет или убирает' : ''}'
                  : 'Выбрано: ${c.datumRefLabel(list.first)}',
              style: TextStyle(
                fontSize: 12,
                color: list.isEmpty && f.required
                    ? SemanticColors.warning
                    : p.textMuted,
              ),
            ),
          );
          final all = f.oneSketch ? c.allRegions(f) : const <String>{};
          if (!list.toSet().containsAll(all)) {
            out.add(
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: ValueKey('spec-${f.key}-all'),
                  onPressed: () => c.pickAllRegions(f),
                  icon: const BsIconView(BsIcons.selectAll, size: 16),
                  label: Text('Все области (${c.regionIds(0, all).length})'),
                ),
              ),
            );
          }
          if (f.kind == FieldKind.profiles) {
            out.add(AreaLists(c: c, field: f));
          }
          if (f.isList && list.isNotEmpty) {
            out.add(
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => c.setSpecValue(f.key, <String>[]),
                  icon: const BsIconView(BsIcons.clearList, size: 16),
                  label: const Text('Снять выбор'),
                ),
              ),
            );
          }
          if (f.kind == FieldKind.plane ||
              f.kind == FieldKind.point ||
              f.kind == FieldKind.axis) {
            out.add(
              Wrap(
                spacing: 4,
                runSpacing: 4,
                children: [
                  for (final (r, l) in [
                    if (f.lights) ...c.lightChoices,
                    ...c.datumChoices(switch (f.kind) {
                      FieldKind.plane => DatumSlot.plane,
                      FieldKind.point => DatumSlot.point,
                      _ => DatumSlot.axis,
                    }),
                  ])
                    ChoiceChip(
                      label: Text(l),
                      selected: val == r,
                      onSelected: (_) => c.setSpecValue(f.key, r),
                    ),
                ],
              ),
            );
          }
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: out,
    );
  }
}

/// Ряд шире [maxWidth] — уменьшается целиком (не меньше [minScale]);
/// дальше остаётся шире, и его прокручивает внешний скролл.
class ScaleDownToWidth extends SingleChildRenderObjectWidget {
  const ScaleDownToWidth({
    super.key,
    required this.maxWidth,
    this.minScale = 0.7,
    required Widget super.child,
  });
  final double maxWidth;
  final double minScale;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      RenderScaleDown(maxWidth, minScale);

  @override
  void updateRenderObject(BuildContext context, RenderScaleDown renderObject) =>
      renderObject
        ..maxW = maxWidth
        ..minScale = minScale;
}

class RenderScaleDown extends RenderProxyBox {
  RenderScaleDown(this._maxW, this._minScale);
  double _maxW, _minScale;
  double _scale = 1;

  set maxW(double v) {
    if (v == _maxW) return;
    _maxW = v;
    markNeedsLayout();
  }

  set minScale(double v) {
    if (v == _minScale) return;
    _minScale = v;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final c = child!;
    c.layout(
      BoxConstraints(maxHeight: constraints.maxHeight),
      parentUsesSize: true,
    );
    final w = c.size.width;
    _scale = w <= 0 ? 1 : (_maxW / w).clamp(_minScale, 1.0);
    size = constraints.constrain(Size(w * _scale, c.size.height * _scale));
  }

  Matrix4 get _m => Matrix4.diagonal3Values(_scale, _scale, 1);

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_scale == 1) return super.paint(context, offset);
    layer = context.pushTransform(
      needsCompositing,
      offset,
      _m,
      (ctx, o) => ctx.paintChild(child!, o),
      oldLayer: layer is TransformLayer ? layer as TransformLayer : null,
    );
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      result.addWithPaintTransform(
        transform: _m,
        position: position,
        hitTest: (r, p) => child!.hitTest(r, position: p),
      );

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) =>
      transform.multiply(_m);
}

/// Пропускает касание дальше (к тому, что под виджетом), если [test] по
/// глобальной точке говорит, что там ничего нет.
class HitOnly extends SingleChildRenderObjectWidget {
  const HitOnly({super.key, required this.test, super.child});
  final bool Function(Offset global) test;

  @override
  RenderObject createRenderObject(BuildContext context) => RenderHitOnly(test);

  @override
  void updateRenderObject(BuildContext context, RenderHitOnly renderObject) =>
      renderObject.test = test;
}

class RenderHitOnly extends RenderProxyBox {
  RenderHitOnly(this.test);
  bool Function(Offset global) test;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!test(localToGlobal(position))) return false;
    return super.hitTest(result, position: position);
  }
}

/// Окно операции, свёрнутое на время выбора (телефон): что выбирают
/// касания, сколько выбрано, другие поля и области одной строкой.
class _CompactPick extends StatelessWidget {
  const _CompactPick({required this.c, required this.op});
  final EditorController c;
  final FeatureOp op;

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final pick = c.opPick!;
    final field = op.spec == null ? null : op.activePick;
    final areas =
        c.replacingRef == null &&
        (op.spec == null
            ? op.usesProfiles && op.pickTarget == 'profiles'
            : field?.kind == FieldKind.profiles);
    return GlassCard(
      key: const ValueKey('op-compact'),
      solid: true,
      radius: Dims.sideRadius,
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${pick.label} · ${pick.value}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: p.text,
                      ),
                    ),
                    Text(
                      'Коснитесь: ${pick.hint}',
                      // выбор уже есть — подсказка места не занимает
                      maxLines: pick.empty ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: pick.empty
                            ? SemanticColors.warning
                            : p.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              GlassButton(
                key: const ValueKey('op-expand'),
                icon: StdIcons.expandLess,
                label: 'Параметры',
                tooltip: 'Показать окно операции целиком',
                small: true,
                onPressed: () => c.setOpCompact(false),
              ),
            ],
          ),
          _PickTargets(c: c, op: op, strip: true),
          if (areas)
            _AreaStrip(
              key: ValueKey('areas.${identityHashCode(op)}.${field?.key}'),
              c: c,
              field: field,
            ),
        ],
      ),
    );
  }
}

/// Области чертежей одной строкой с прокруткой: выбранные видны на модели
/// сразу, окно её не закрывает.
class _AreaStrip extends StatefulWidget {
  const _AreaStrip({super.key, required this.c, this.field});
  final EditorController c;
  final OpField? field;

  @override
  State<_AreaStrip> createState() => _AreaStripState();
}

class _AreaStripState extends State<_AreaStrip> {
  // чертежи с выбранным — первыми; порядок не меняется под пальцем
  late final Set<int> _first = {...?widget.c.operation?.areaSketches};

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final p = GlassScope.paletteOf(context);
    final all = c.sketchRegions.where((s) => s.$2.isNotEmpty);
    final cells = <Widget Function()>[];
    for (final (f, regions) in [
      ...all.where((s) => _first.contains(s.$1.id)),
      ...all.where((s) => !_first.contains(s.$1.id)),
    ]) {
      final a = _Areas(c, f.id, regions, widget.field);
      cells.add(
        () => Text(
          f.name,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: p.textMuted,
          ),
        ),
      );
      for (final (i, pic) in a.pictures.indexed) {
        cells.add(() => a.pictureChip(i, pic));
      }
      for (final (i, r) in regions.indexed) {
        cells.add(() => a.chip(i, r, short: true));
      }
    }
    if (cells.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: SizedBox(
        height: 40,
        child: ListView.separated(
          key: const ValueKey('area-strip'),
          scrollDirection: Axis.horizontal,
          itemCount: cells.length,
          separatorBuilder: (_, _) => const SizedBox(width: 6),
          itemBuilder: (_, i) => Center(child: cells[i]()),
        ),
      ),
    );
  }
}

/// Области одного чертежа как кнопки выбора для операции.
class _Areas {
  _Areas(this.c, this.sketchId, this.regions, this.field)
    : refs = field == null && c.operation?.sketchId != sketchId
          ? const {}
          : c.areaRefs(field) {
    selected = c.regionIds(sketchId, refs);
  }
  final EditorController c;
  final int sketchId;
  final List<SkProfile> regions;
  final OpField? field;
  final Set<String> refs;
  late final Set<String> selected;

  Set<int> get pictures => EditorController.picturesIn(regions);

  void toggle(String ref) => c.pickArea(sketchId, ref, field);

  Widget pictureChip(int i, int pic) {
    final ref = EditorController.pictureRef(sketchId, pic);
    return FilterChip(
      key: ValueKey('picture.$sketchId.$pic'),
      avatar: const BsIconView(BsIcons.picture, size: 16),
      showCheckmark: false,
      label: Text(
        pictures.length > 1 ? 'Картинка ${i + 1} целиком' : 'Вся картинка',
      ),
      selected: refs.contains(ref),
      onSelected: (_) => toggle(ref),
    );
  }

  Widget chip(int i, SkProfile r, {bool short = false}) => FilterChip(
    key: ValueKey('area.${r.id}'),
    label: Text(
      '${short ? '' : 'Область '}${i + 1} · '
      '${r.area.toStringAsFixed(r.area < 100 ? 1 : 0)} мм²',
    ),
    selected: selected.contains(r.id),
    onSelected: (_) => toggle(r.id),
  );
}

/// Списки областей чертежей для операции: все видимые чертежи и те, чьи
/// области уже выбраны (даже скрытые). Область другого чертежа переводит
/// операцию на него, если она работает с одним чертежом.
class AreaLists extends StatelessWidget {
  const AreaLists({super.key, required this.c, this.field});
  final EditorController c;

  /// Поле операции по таблице; null — контур выдавливания, вращения…
  final OpField? field;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final (f, regions) in c.sketchRegions)
        ...() {
          final a = _Areas(c, f.id, regions, field);
          return [
            for (final (i, pic) in a.pictures.indexed)
              Align(
                alignment: Alignment.centerLeft,
                child: a.pictureChip(i, pic),
              ),
            _RegionList(
              key: ValueKey('regions.${f.id}'),
              name: f.name,
              areas: a,
              // у картинки областей сотни: список по желанию
              initiallyOpen:
                  regions.length <= 40 &&
                  (field == null
                      ? f.id == c.operation?.sketchId
                      : c.operation?.areaSketches.contains(f.id) == true),
            ),
          ];
        }(),
    ],
  );
}

/// Сворачиваемый список областей одного чертежа в окне операции.
class _RegionList extends StatefulWidget {
  const _RegionList({
    super.key,
    required this.name,
    required this.areas,
    this.initiallyOpen = false,
  });
  final String name;
  final _Areas areas;
  final bool initiallyOpen;

  @override
  State<_RegionList> createState() => _RegionListState();
}

class _RegionListState extends State<_RegionList> {
  late bool _open = widget.initiallyOpen;

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final a = widget.areas;
    final sel = a.regions.where((r) => a.selected.contains(r.id)).length;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Container(
        decoration: BoxDecoration(
          color: p.glassFill,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: sel > 0 ? p.text.withValues(alpha: 0.35) : p.glassBorder,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => setState(() => _open = !_open),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Row(
                  children: [
                    AnimatedRotation(
                      turns: _open ? 0.25 : 0,
                      duration: const Duration(milliseconds: 160),
                      child: Icon(
                        Icons.chevron_right,
                        size: 18,
                        color: p.textMuted,
                      ),
                    ),
                    const SizedBox(width: 4),
                    BsIconView(BsIcons.fltSketches, size: 16, color: p.textMuted),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        widget.name,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: p.text,
                        ),
                      ),
                    ),
                    Text(
                      a.regions.isEmpty
                          ? 'нет областей'
                          : '$sel из ${a.regions.length}',
                      style: TextStyle(fontSize: 12, color: p.textMuted),
                    ),
                  ],
                ),
              ),
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: !_open || a.regions.isEmpty
                  ? const SizedBox(width: double.infinity)
                  : Padding(
                      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                      child: Wrap(
                        spacing: 4,
                        runSpacing: 4,
                        children: [
                          for (final (i, r) in a.regions.indexed) a.chip(i, r),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
