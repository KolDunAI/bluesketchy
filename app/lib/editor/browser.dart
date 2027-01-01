import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../widgets/glass_dialog.dart';
import '../core/core_api.dart';
import '../state/editor_controller.dart';
import '../widgets/editable_name.dart';
import 'object_menu.dart';
import '../theme/palette.dart';
import '../widgets/glass.dart';
import 'param_sliders.dart';
import 'value_field.dart';

enum BrowserTab { model, params }

/// Выдвижная панель слева: дерево модели и таблица параметров.
/// Правка выражения идёт через свою числовую клавиатуру ([onEditExpr]).
class BrowserPanel extends StatefulWidget {
  const BrowserPanel({
    super.key,
    required this.c,
    required this.onClose,
    required this.onEditExpr,
    this.initialTab = BrowserTab.model,
  });

  final EditorController c;
  final VoidCallback onClose;

  /// Открыть клавиатуру для выражения параметра.
  final void Function(Parameter p) onEditExpr;
  final BrowserTab initialTab;

  @override
  State<BrowserPanel> createState() => _BrowserPanelState();
}

class _BrowserPanelState extends State<BrowserPanel> {
  late BrowserTab _tab = widget.initialTab;
  String _query = '';

  EditorController get c => widget.c;

  @override
  void didUpdateWidget(BrowserPanel old) {
    super.didUpdateWidget(old);
    if (old.initialTab != widget.initialTab) _tab = widget.initialTab;
  }

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      solid: true,
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      child: FocusTraversalGroup(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: GlassSegmented<BrowserTab>(
                    value: _tab,
                    items: const [
                      (value: BrowserTab.model, icon: Icons.account_tree_outlined, label: 'Модель', showLabel: true),
                      (value: BrowserTab.params, icon: Icons.functions, label: 'Параметры', showLabel: true),
                    ],
                    onChanged: (t) => setState(() => _tab = t),
                  ),
                ),
                GlassButton(icon: Icons.close, tooltip: 'Закрыть панель', small: true, onPressed: widget.onClose),
              ],
            ),
            const SizedBox(height: 8),
            Expanded(child: _tab == BrowserTab.model ? _model(context) : _params(context)),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------- модель

  Widget _model(BuildContext context) {
    final tl = c.timeline;
    final scene = c.scene;
    final byId = {for (final f in tl.features) f.id: f};
    final bodies = [
      for (final b in scene?.bodies ?? const <BodyMesh>[])
        if (b.flags & (BodyFlags.preview | BodyFlags.previewCut) == 0) b,
    ];
    final sketches = tl.features.where((f) => f.type == FeatureType.sketch).toList();
    // скрытые тела и плоскости в сцене отсутствуют — показываем по таймлайну
    final sceneIds = {for (final b in bodies) b.bodyId};
    final hiddenBodies = [
      for (final f in tl.features)
        if (f.hidden && !sceneIds.contains(f.id) && const [
                  FeatureType.extrude,
                  FeatureType.revolve,
                  FeatureType.moveBody,
                  FeatureType.splitBody,
                  FeatureType.patternLinear,
                  FeatureType.patternCircular,
                  FeatureType.patternPath,
                  FeatureType.mirrorBody,
                ].contains(f.type)) f
    ];
    final hiddenPlanes = [for (final f in tl.features) if (f.hidden && f.type == FeatureType.plane) f];
    final lights = [for (final f in tl.features) if (f.type == FeatureType.light) f];
    // опорные оси и точки — по таймлайну (видимые и скрытые)
    final datums = [
      for (final f in tl.features)
        if (f.type == FeatureType.axis || f.type == FeatureType.point) f
    ];
    final planes = [
      for (final d in scene?.datums ?? const <Datum>[])
        if (d.type == 1 && d.featureId > 0 && d.flags & 2 == 0) d,
    ];
    return ListView(
      children: [
        const PanelLabel('Начало координат'),
        for (final (name, ref) in const [
          ('Плоскость XY', 'origin/xy'),
          ('Плоскость YZ', 'origin/yz'),
          ('Плоскость XZ', 'origin/xz'),
        ])
          _Row(
            icon: Icons.layers_outlined,
            title: name,
            trailing: GlassButton(
              icon: Icons.note_add_outlined,
              tooltip: 'Чертёж на плоскости $name',
              small: true,
              onPressed: c.inOperation ? null : () => c.newSketch(plane: ref),
            ),
          ),
        const SizedBox(height: 8),
        PanelLabel('Тела · ${bodies.length + hiddenBodies.length}'),
        if (bodies.isEmpty && hiddenBodies.isEmpty) const _Empty('Пока нет тел: выдавите профиль чертежа'),
        for (final f in hiddenBodies) _hiddenRow(f, Icons.view_in_ar_outlined),
        for (final b in bodies)
          _Row(
            icon: Icons.view_in_ar_outlined,
            title: byId[b.bodyId]?.name ?? 'Тело ${b.bodyId}',
            subtitle: b.flags & BodyFlags.support != 0 ? 'поддержки печати' : '${b.nFaces} граней',
            error: b.flags & BodyFlags.error != 0,
            dim: c.isHidden(b.bodyId),
            c: byId[b.bodyId] == null ? null : c,
            featureId: b.bodyId,
            selected: c.selectedFeature == b.bodyId,
            onTap: () => c.selectFeature(c.selectedFeature == b.bodyId ? null : b.bodyId),
            onMenu: byId[b.bodyId] == null
                ? null
                : (pos) => showObjectMenu(
                    context,
                    c,
                    pos,
                    featureId: b.bodyId,
                    bodyRef: scene!.bodyRef(scene.bodies.indexOf(b)),
                  ),
            trailing: byId[b.bodyId] == null ? null : _visButton(b.bodyId),
          ),
        if (planes.isNotEmpty || hiddenPlanes.isNotEmpty) ...[
          const SizedBox(height: 8),
          PanelLabel('Плоскости · ${planes.length + hiddenPlanes.length}'),
          for (final f in hiddenPlanes) _hiddenRow(f, Icons.layers_outlined),
          for (final d in planes)
            _Row(
              icon: Icons.layers_outlined,
              title: byId[d.featureId]?.name ?? 'Плоскость',
              c: byId[d.featureId] == null ? null : c,
              featureId: d.featureId,
              dim: c.isHidden(d.featureId),
              onMenu: byId[d.featureId] == null
                  ? null
                  : (pos) => showObjectMenu(context, c, pos, featureId: d.featureId),
              selected: c.selectedFeature == d.featureId,
              onTap: () => c.selectFeature(d.featureId),
              onDoubleTap: byId[d.featureId] == null ? null : () => c.editFeature(byId[d.featureId]!),
              trailing: _visButton(
                d.featureId,
                extra: GlassButton(
                  icon: Icons.note_add_outlined,
                  tooltip: 'Чертёж на плоскости',
                  small: true,
                  onPressed: c.inOperation ? null : () => c.newSketch(plane: d.ref),
                ),
              ),
            ),
        ],
        if (datums.isNotEmpty) ...[
          const SizedBox(height: 8),
          PanelLabel('Оси и точки · ${datums.length}'),
          for (final f in datums)
            _Row(
              icon: f.type == FeatureType.axis ? Icons.straight : Icons.scatter_plot_outlined,
              title: f.name,
              dim: f.hidden,
              c: c,
              featureId: f.id,
              selected: c.selectedFeature == f.id,
              onTap: () => c.selectFeature(c.selectedFeature == f.id ? null : f.id),
              onDoubleTap: () => c.editFeature(f),
              onMenu: (pos) => showObjectMenu(context, c, pos, featureId: f.id),
              trailing: _visButton(f.id),
            ),
        ],
        if (lights.isNotEmpty) ...[
          const SizedBox(height: 8),
          PanelLabel('Свет · ${lights.length}'),
          for (final f in lights)
            _Row(
              icon: featureIcon(f.type).$1,
              title: f.name,
              dim: f.hidden,
              error: f.status == FeatureStatus.error,
              c: c,
              featureId: f.id,
              selected: c.selectedFeature == f.id,
              onTap: () => c.selectFeature(c.selectedFeature == f.id ? null : f.id),
              onDoubleTap: () => c.editFeature(f),
              onMenu: (pos) => showObjectMenu(context, c, pos, featureId: f.id),
              trailing: _visButton(f.id),
            ),
        ],
        const SizedBox(height: 8),
        PanelLabel('Чертежи · ${sketches.length}'),
        for (final f in sketches)
          _Row(
            icon: Icons.draw_outlined,
            title: f.name,
            selected: c.selectedFeature == f.id,
            onTap: () => c.selectFeature(f.id),
            onDoubleTap: () => c.editFeature(f),
            c: c,
            featureId: f.id,
            dim: c.isHidden(f.id),
            onMenu: (pos) => showObjectMenu(context, c, pos, featureId: f.id),
            trailing: _visButton(f.id),
          ),
        const SizedBox(height: 8),
        PanelLabel('Операции · ${tl.features.length}'),
        for (var i = 0; i < tl.features.length; i++) _featureRow(tl.features[i], i > tl.effectiveRollback),
      ],
    );
  }

  /// Глаз: скрыть/показать (когда ядро это умеет) и доп. кнопка.
  Widget? _visButton(int featureId, {Widget? extra}) {
    final eye = c.canHide
        ? GlassButton(
            icon: c.isHidden(featureId) ? Icons.visibility_off_outlined : Icons.visibility_outlined,
            tooltip: c.isHidden(featureId) ? 'Показать' : 'Скрыть',
            small: true,
            onPressed: () => c.setHidden(featureId, !c.isHidden(featureId)),
          )
        : null;
    if (eye == null) return extra;
    if (extra == null) return eye;
    return Row(mainAxisSize: MainAxisSize.min, children: [eye, extra]);
  }

  /// Скрытый объект: тусклый, с «глазом», меню и переименованием.
  Widget _hiddenRow(FeatureInfo f, IconData icon) => _Row(
        icon: icon,
        title: f.name,
        subtitle: 'скрыто',
        dim: true,
        c: c,
        featureId: f.id,
        selected: c.selectedFeature == f.id,
        onTap: () => c.selectFeature(c.selectedFeature == f.id ? null : f.id),
        onMenu: (pos) => showObjectMenu(context, c, pos, featureId: f.id),
        trailing: _visButton(f.id),
      );

  Widget _featureRow(FeatureInfo f, bool rolledBack) {
    final (icon, _) = featureIcon(f.type);
    return _Row(
      icon: icon,
      title: f.name,
      subtitle: f.message ?? (rolledBack ? 'за маркером отката' : null),
      dim: f.suppressed || rolledBack,
      strike: f.suppressed,
      error: f.status == FeatureStatus.error,
      warning: f.status == FeatureStatus.warning,
      selected: c.selectedFeature == f.id,
      onTap: () => c.selectFeature(c.selectedFeature == f.id ? null : f.id),
      onDoubleTap: () => c.editFeature(f),
      c: c,
      featureId: f.id,
      onMenu: (pos) => showObjectMenu(context, c, pos, featureId: f.id),
      trailing: _visButton(
        f.id,
        extra: Builder(
          builder: (bc) => GlassButton(
            icon: Icons.more_vert,
            tooltip: 'Действия (ПКМ по строке)',
            small: true,
            onPressed: () {
              final box = bc.findRenderObject() as RenderBox;
              showObjectMenu(bc, c, box.localToGlobal(box.size.center(Offset.zero)), featureId: f.id);
            },
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------ параметры

  Widget _params(BuildContext context) {
    final q = _query.trim().toLowerCase();
    bool match(Parameter p) =>
        q.isEmpty ||
        p.name.toLowerCase().contains(q) ||
        p.expr.toLowerCase().contains(q) ||
        p.comment.toLowerCase().contains(q);
    final all = c.params.where(match).toList();
    final owners = {for (final f in c.timeline.features) f.id: f.name};
    Widget group(String title, ParamKind kind, {String? empty}) {
      final list = all.where((p) => p.kind == kind).toList();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PanelLabel('$title · ${list.length}'),
          if (list.isEmpty && empty != null) _Empty(empty),
          for (final p in list) _paramRow(context, p, owners[p.owner]),
          const SizedBox(height: 8),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                decoration: const InputDecoration(
                  isDense: true,
                  prefixIcon: Icon(Icons.search, size: 20),
                  hintText: 'Поиск по имени или формуле',
                ),
                onChanged: (v) => setState(() => _query = v),
              ),
            ),
            const SizedBox(width: 8),
            GlassButton(icon: Icons.add, tooltip: 'Новый параметр', small: true, onPressed: () => _add(context)),
          ],
        ),
        const SizedBox(height: 8),
        Expanded(
          child: ListView(
            children: [
              group('Пользовательские', ParamKind.user, empty: 'Например: width = 40 mm, затем d1 = width / 2'),
              group('Размеры чертежей', ParamKind.dimension),
              group('Поля операций', ParamKind.feature),
            ],
          ),
        ),
      ],
    );
  }

  Widget _paramRow(BuildContext context, Parameter p, String? owner) {
    final pal = GlassScope.paletteOf(context);
    final slider = c.sliderOf(p.id);
    final row = Semantics(
      button: true,
      label: '${p.name} равно ${p.expr}, ${p.display}${p.comment.isNotEmpty ? ', ${p.comment}' : ''}',
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => widget.onEditExpr(p),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            p.name,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontFamily: kMonoFont, fontWeight: FontWeight.w600, color: pal.text),
                          ),
                        ),
                        if (p.formula)
                          Padding(
                            padding: const EdgeInsets.only(left: 6),
                            child: Text(
                              'fx',
                              style: TextStyle(fontSize: 11, fontStyle: FontStyle.italic, color: pal.accent),
                            ),
                          ),
                        const Spacer(),
                        Text(
                          p.display,
                          style: TextStyle(fontFamily: kMonoFont, color: pal.text),
                        ),
                      ],
                    ),
                    if (p.formula || p.comment.isNotEmpty || owner != null)
                      Text(
                        [if (p.formula) '= ${p.expr}', if (p.comment.isNotEmpty) p.comment, ?owner].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: pal.textMuted),
                      ),
                  ],
                ),
              ),
              // у формулы двигать нечего, но включённый слайдер можно убрать
              if (!p.formula || slider != null)
                GlassButton(
                  key: ValueKey('slider-toggle-${p.id}'),
                  icon: TablerIcons.adjustments,
                  tooltip: slider == null ? 'Добавить слайдер' : 'Убрать слайдер',
                  small: true,
                  active: slider != null,
                  onPressed: () => c.toggleSlider(p),
                ),
              PopupMenuButton<String>(
                tooltip: 'Действия',
                icon: const Icon(Icons.more_vert, size: 20),
                onSelected: (v) => _paramAction(context, p, v),
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'expr', child: Text('Изменить значение')),
                  const PopupMenuItem(value: 'rename', child: Text('Переименовать')),
                  if (p.kind == ParamKind.user) const PopupMenuItem(value: 'delete', child: Text('Удалить')),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (slider == null) return row;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row,
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 4),
          child: ParamSliderRow(c: c, p: p, s: slider),
        ),
      ],
    );
  }

  Future<void> _paramAction(BuildContext context, Parameter p, String action) async {
    switch (action) {
      case 'expr':
        widget.onEditExpr(p);
      case 'rename':
        final n = await askText(
          context,
          'Имя параметра',
          initial: p.name,
          validate: (v) => v.trim().isEmpty ? 'Пустое имя' : null,
        );
        if (n == null || !context.mounted) return;
        final err = c.renameParam(p.id, n.trim());
        if (err != null) _toast(context, err);
      case 'delete':
        final e = c.deleteParam(p.id);
        if (e == null || !context.mounted) return;
        if (e.status != CoreStatus.inUse) {
          _toast(context, e.message);
          return;
        }
        final uses = [for (final i in e.items) i['name'] ?? i['field'] ?? '?'].join(', ');
        final force = await showDialog<bool>(
          context: context,
          builder: (ctx) => GlassDialog(
            title: Text('${p.name} используется'),
            content: Text('Его используют: $uses.\nУдалить и подставить туда текущее значение ${p.display}?'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Удалить')),
            ],
          ),
        );
        if (force == true) {
          final e2 = c.deleteParam(p.id, force: true);
          if (e2 != null && context.mounted) _toast(context, e2.message);
        }
    }
  }

  Future<void> _add(BuildContext context) async {
    final r = await showDialog<(String, String, String)>(
      context: context,
      builder: (ctx) => _NewParamDialog(c: c),
    );
    if (r == null || !context.mounted) return;
    final err = c.addParam(r.$1, r.$2, comment: r.$3);
    if (err != null) _toast(context, err);
  }

  void _toast(BuildContext context, String text) =>
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(text)));
}

/// Иконка операции таймлайна (общая для браузера).
(IconData, String) featureIcon(FeatureType t) => switch (t) {
  FeatureType.sketch => (Icons.draw_outlined, 'Чертёж'),
  FeatureType.extrude => (Icons.unfold_more_double, 'Выдавливание'),
  FeatureType.revolve => (Icons.threesixty, 'Вращение'),
  FeatureType.fillet => (Icons.rounded_corner, 'Скругление'),
  FeatureType.chamfer => (Icons.signal_cellular_null, 'Фаска'),
  FeatureType.boolean => (Icons.join_full, 'Булева'),
  FeatureType.plane => (Icons.layers_outlined, 'Плоскость'),
  FeatureType.axis => (Icons.straight, 'Ось'),
  FeatureType.point => (Icons.scatter_plot_outlined, 'Точка'),
  FeatureType.moveBody => (Icons.open_with, 'Перемещение'),
  FeatureType.splitBody => (Icons.vertical_split_outlined, 'Разделение'),
  FeatureType.patternLinear => (Icons.view_week_outlined, 'Линейный массив'),
  FeatureType.patternCircular => (Icons.radar, 'Круговой массив'),
  FeatureType.patternPath => (Icons.timeline, 'Массив по пути'),
  FeatureType.mirrorBody => (Icons.flip, 'Зеркало тела'),
  FeatureType.sweep => (Icons.gesture, 'Протягивание'),
  FeatureType.deleteBody => (Icons.delete_outline, 'Удаление тела'),
  FeatureType.ucs => (Icons.control_camera, 'Система координат'),
  FeatureType.primitive => (TablerIcons.cube, 'Примитив'),
  FeatureType.shell => (TablerIcons.box_model, 'Оболочка'),
  FeatureType.draft => (TablerIcons.triangle_inverted, 'Уклон'),
  FeatureType.offsetFace => (TablerIcons.arrow_bar_up, 'Смещение грани'),
  FeatureType.thicken => (TablerIcons.wall, 'Толщина'),
  FeatureType.scaleBody => (TablerIcons.resize, 'Масштаб'),
  FeatureType.loft => (TablerIcons.cone_2, 'Лофт'),
  FeatureType.hole => (TablerIcons.circle_dot, 'Отверстие'),
  FeatureType.coil => (TablerIcons.spiral, 'Пружина'),
  FeatureType.pipe => (TablerIcons.route, 'Труба'),
  FeatureType.image => (Icons.image_outlined, 'Фото на плоскости'),
  FeatureType.light => (Icons.light_mode_outlined, 'Источник света'),
  FeatureType.shadowCut => (TablerIcons.shadow, 'Вырез тенью'),
};

class _Row extends StatelessWidget {
  const _Row({
    required this.icon,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.onDoubleTap,
    this.selected = false,
    this.dim = false,
    this.strike = false,
    this.error = false,
    this.warning = false,
    this.c,
    this.featureId,
    this.onMenu,
  });

  /// Для объектов документа: имя меняется на месте (ПКМ по имени), ПКМ или
  /// удержание по строке — меню.
  final EditorController? c;
  final int? featureId;
  final ValueChanged<Offset>? onMenu;
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final VoidCallback? onDoubleTap;
  final bool selected, dim, strike, error, warning;

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final color = error
        ? SemanticColors.error
        : warning
        ? SemanticColors.warning
        : p.text;
    return Opacity(
      opacity: dim ? 0.5 : 1,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          onDoubleTap: onDoubleTap,
          onSecondaryTapUp: onMenu == null ? null : (d) => onMenu!(d.globalPosition),
          child: GestureDetector(
            onLongPressStart: onMenu == null ? null : (d) => onMenu!(d.globalPosition),
            child: Container(
              constraints: const BoxConstraints(minHeight: 44),
              padding: const EdgeInsets.symmetric(horizontal: 6),
              decoration: selected
                  ? BoxDecoration(color: p.accent.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(10))
                  : null,
              child: Row(
                children: [
                  Icon(icon, size: 20, color: color),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (c != null && featureId != null)
                          EditableName(
                            text: title,
                            editing: c!.renaming == featureId,
                            onStartEdit: () => c!.startRename(featureId!),
                            onSubmit: (v) => c!.finishRename(featureId!, v),
                            onCancel: c!.cancelRename,
                            style: TextStyle(color: color, decoration: strike ? TextDecoration.lineThrough : null),
                          )
                        else
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: color, decoration: strike ? TextDecoration.lineThrough : null),
                          ),
                        if (subtitle != null)
                          Text(
                            subtitle!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12, color: p.textMuted),
                          ),
                      ],
                    ),
                  ),
                  ?trailing,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 6),
    child: Text(text, style: TextStyle(fontSize: 12, color: GlassScope.paletteOf(context).textMuted)),
  );
}

class _NewParamDialog extends StatefulWidget {
  const _NewParamDialog({required this.c});
  final EditorController c;
  @override
  State<_NewParamDialog> createState() => _NewParamDialogState();
}

class _NewParamDialogState extends State<_NewParamDialog> {
  final _name = TextEditingController();
  final _expr = TextEditingController(text: '10 mm');
  final _comment = TextEditingController();
  String? _preview;

  @override
  void initState() {
    super.initState();
    _eval();
  }

  void _eval() {
    try {
      final v = widget.c.doc.evalExpr(_expr.text);
      setState(() => _preview = '= ${widget.c.doc.formatValue(v.value, v.dim)}');
    } on CoreException catch (e) {
      setState(() => _preview = '! ${e.message}');
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _expr.dispose();
    _comment.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ok = _name.text.trim().isNotEmpty && !(_preview?.startsWith('!') ?? true);
    return GlassDialog(
      title: const Text('Новый параметр'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _name,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Имя', hintText: 'width'),
              onChanged: (_) => setState(() {}),
            ),
            ValueField(
              controller: _expr,
              label: 'Значение или формула',
              decoration: InputDecoration(helperText: _preview),
              style: const TextStyle(fontFamily: kMonoFont),
              onChanged: (_) => _eval(),
            ),
            TextField(
              controller: _comment,
              decoration: const InputDecoration(labelText: 'Комментарий'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Отмена')),
        FilledButton(
          onPressed: ok
              ? () => Navigator.pop(context, (_name.text.trim(), _expr.text.trim(), _comment.text.trim()))
              : null,
          child: const Text('Добавить'),
        ),
      ],
    );
  }
}

/// Простой диалог ввода строки.
Future<String?> askText(BuildContext context, String title, {String initial = '', String? Function(String)? validate}) {
  final t = TextEditingController(text: initial)
    ..selection = TextSelection(baseOffset: 0, extentOffset: initial.length);
  return showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) {
        final err = validate?.call(t.text);
        return GlassDialog(
          title: Text(title),
          content: TextField(
            controller: t,
            autofocus: true,
            decoration: InputDecoration(errorText: err),
            onChanged: (_) => set(() {}),
            onSubmitted: (v) {
              if (validate?.call(v) == null) Navigator.pop(ctx, v);
            },
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
            FilledButton(onPressed: err == null ? () => Navigator.pop(ctx, t.text) : null, child: const Text('Готово')),
          ],
        );
      },
    ),
  );
}
