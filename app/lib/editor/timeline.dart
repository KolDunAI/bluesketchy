import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/core_api.dart';
import '../state/editor_controller.dart';
import '../widgets/editable_name.dart';
import 'browser.dart' show featureIcon;
import 'object_menu.dart';
import '../theme/palette.dart';
import '../widgets/glass.dart';
import '../widgets/bs_icons.dart';

/// Таймлайн внизу: плашки операций, маркер отката, состояния
/// (план UI, «Таймлайн»).
class TimelineBar extends StatefulWidget {
  const TimelineBar({super.key, required this.c, required this.wc});
  final EditorController c;
  final WidthClass wc;

  @override
  State<TimelineBar> createState() => _TimelineBarState();
}

class _TimelineBarState extends State<TimelineBar> {
  bool _expanded = false;
  final _scroll = ScrollController();

  // плашки: ключи для замера, правые края (координаты ряда)
  final _keys = <int, GlobalKey>{};
  final _rowKey = GlobalKey();
  List<double> _edges = const [];
  static const _gap = 14.0;

  // перетаскивание маркера: палец ведёт маркер свободно, плашки тускнеют
  // сразу, а модель пересчитывается, когда палец замер или отпущен
  double? _dragX;
  int? _dragIndex;
  Timer? _commit;

  // плашки, которые уже были на экране (новые появляются с анимацией)
  final _known = <int>{};
  bool _primed = false;

  @override
  void dispose() {
    _commit?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _measure() {
    if (!mounted) return;
    final row = _rowKey.currentContext?.findRenderObject() as RenderBox?;
    if (row == null || !row.hasSize) return;
    final out = <double>[];
    for (final f in widget.c.timeline.features) {
      final b = _keys[f.id]?.currentContext?.findRenderObject() as RenderBox?;
      if (b == null || !b.hasSize || !b.attached) return;
      out.add(row.globalToLocal(b.localToGlobal(Offset(b.size.width, 0))).dx);
    }
    if (!listEquals(out, _edges)) setState(() => _edges = out);
  }

  /// Центр промежутка после плашки [i] (−1 — перед первой).
  double _xOf(int i) => i < 0 || _edges.isEmpty
      ? _gap / 2
      : _edges[i.clamp(0, _edges.length - 1)] + _gap / 2;

  int _indexAt(double x) {
    var best = 0;
    var bd = double.infinity;
    for (var i = 0; i < _edges.length; i++) {
      final d = (x - _xOf(i)).abs();
      if (d < bd) {
        bd = d;
        best = i;
      }
    }
    return best;
  }

  void _dragStart(int index) {
    _commit?.cancel();
    setState(() {
      _dragX = _xOf(index);
      _dragIndex = index;
    });
  }

  void _dragUpdate(double dx) {
    final x = _dragX;
    if (x == null || _edges.isEmpty) return;
    final nx = (x + dx).clamp(_xOf(0), _xOf(_edges.length - 1));
    final i = _indexAt(nx);
    setState(() {
      _dragX = nx;
      if (i != _dragIndex) {
        _dragIndex = i;
        HapticFeedback.selectionClick();
      }
    });
    // палец замер — показать модель на этом шаге
    _commit?.cancel();
    _commit = Timer(const Duration(milliseconds: 220), () {
      final t = _dragIndex;
      if (mounted && t != null && t != widget.c.timeline.effectiveRollback)
        widget.c.setRollback(t);
    });
  }

  void _dragEnd() {
    _commit?.cancel();
    final t = _dragIndex;
    setState(() {
      _dragX = null;
      _dragIndex = null;
    });
    if (t != null && t != widget.c.timeline.effectiveRollback)
      widget.c.setRollback(t);
  }

  double get height => switch (widget.wc) {
    WidthClass.wide => 56,
    WidthClass.medium => 48,
    WidthClass.narrow => _expanded ? 64 : 12,
  };

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final p = GlassScope.paletteOf(context);
    final tl = c.timeline;
    final narrow = widget.wc == WidthClass.narrow;

    if (narrow && !_expanded) {
      // полоска 12 dp с точками-операциями; касание или свайп вверх раскрывает
      return Semantics(
        button: true,
        label: 'Таймлайн, операций: ${tl.features.length}. Раскрыть',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _expanded = true),
          onVerticalDragEnd: (d) {
            if ((d.primaryVelocity ?? 0) < 0) setState(() => _expanded = true);
          },
          child: SizedBox(
            height: 24, // зона касания больше видимой полоски
            child: Center(
              child: Container(
                height: 12,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: p.glassFill,
                  borderRadius: BorderRadius.circular(6),
                ),
                // длинная история сжимается, а не вылезает за полоску
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final f in tl.features)
                        Container(
                          width: 6,
                          height: 6,
                          margin: const EdgeInsets.symmetric(horizontal: 2),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color:
                                _stateColor(f, p) ??
                                p.text.withValues(
                                  alpha: f.index > tl.effectiveRollback
                                      ? 0.3
                                      : 0.9,
                                ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    final showNames = widget.wc == WidthClass.wide;
    final rb = _dragIndex ?? tl.effectiveRollback;
    final ids = {for (final f in tl.features) f.id};
    _keys.removeWhere((k, _) => !ids.contains(k));
    final row = <Widget>[const SizedBox(width: _gap)];
    for (var i = 0; i < tl.features.length; i++) {
      final f = tl.features[i];
      final appear = _primed && !_known.contains(f.id);
      row.add(
        _Appear(
          key: ValueKey(f.id),
          animate: appear,
          child: KeyedSubtree(
            key: _keys.putIfAbsent(f.id, GlobalKey.new),
            child: _FeatureChip(
              f: f,
              showName: showNames || c.renaming == f.id,
              c: c,
              selected: c.selectedFeature == f.id,
              rolledBack: i > rb,
              onTap: () =>
                  c.selectFeature(c.selectedFeature == f.id ? null : f.id),
              onEdit: () => c.editFeature(f),
              onMenu: (pos) => showObjectMenu(context, c, pos, featureId: f.id),
            ),
          ),
        ),
      );
      row.add(const SizedBox(width: _gap));
    }
    _known
      ..clear()
      ..addAll(ids);
    _primed = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());

    final markerX =
        _dragX ?? _xOf(tl.features.isEmpty ? -1 : tl.effectiveRollback);
    final dragging = _dragX != null;

    return SizedBox(
      height: height,
      child: Row(
        children: [
          if (tl.computing)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Tooltip(
                message: 'Пересчёт модели',
                child: SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: p.accent,
                  ),
                ),
              ),
            ),
          if (narrow)
            GlassButton(
              icon: StdIcons.expandMore,
              tooltip: 'Свернуть таймлайн',
              small: true,
              onPressed: () => setState(() => _expanded = false),
            ),
          Expanded(
            child: FocusTraversalGroup(
              // блики шагов — на своём слое
              child: RepaintBoundary(
                child: SingleChildScrollView(
                  controller: _scroll,
                  scrollDirection: Axis.horizontal,
                  physics: const ClampingScrollPhysics(),
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Row(
                        key: _rowKey,
                        mainAxisSize: MainAxisSize.min,
                        children: row,
                      ),
                      AnimatedPositioned(
                        duration: dragging
                            ? Duration.zero
                            : Motion.of(context, Motion.standard),
                        curve: Curves.easeOutCubic,
                        left: markerX - 16,
                        top: 0,
                        bottom: 0,
                        width: 32,
                        child: _marker(
                          context,
                          tl.features.isEmpty ? -1 : tl.effectiveRollback,
                          dragging,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Color? _stateColor(FeatureInfo f, GlassPalette p) => switch (f.status) {
    FeatureStatus.error => SemanticColors.error,
    FeatureStatus.warning => SemanticColors.warning,
    _ => null,
  };

  /// Маркер отката: вертикальная ручка; тянуть (плавно, с привязкой к
  /// промежуткам между операциями) или стрелками ← →.
  Widget _marker(BuildContext context, int index, bool dragging) {
    final p = GlassScope.paletteOf(context);
    final c = widget.c;
    final n = c.timeline.features.length;
    return Focus(
      onKeyEvent: (node, e) {
        if (e is! KeyDownEvent && e is! KeyRepeatEvent)
          return KeyEventResult.ignored;
        if (e.logicalKey == LogicalKeyboardKey.arrowLeft && index > 0) {
          c.setRollback(index - 1);
          return KeyEventResult.handled;
        }
        if (e.logicalKey == LogicalKeyboardKey.arrowRight && index < n - 1) {
          c.setRollback(index + 1);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Builder(
        builder: (context) {
          final focused = Focus.of(context).hasFocus;
          return Tooltip(
            message: 'Маркер отката: тяните или ← →',
            child: Semantics(
              slider: true,
              label: 'Маркер отката',
              value: '${index + 1} из $n',
              child: GestureDetector(
                key: const ValueKey('rollback-marker'),
                behavior: HitTestBehavior.opaque,
                onHorizontalDragStart: n == 0 ? null : (_) => _dragStart(index),
                onHorizontalDragUpdate: n == 0
                    ? null
                    : (d) => _dragUpdate(d.delta.dx),
                onHorizontalDragEnd: n == 0 ? null : (_) => _dragEnd(),
                onHorizontalDragCancel: n == 0 ? null : _dragEnd,
                child: Center(
                  child: AnimatedContainer(
                    duration: Motion.micro,
                    curve: Curves.easeOut,
                    width: dragging ? 8 : 6,
                    height: dragging ? 46 : 40,
                    decoration: BoxDecoration(
                      color: focused || dragging
                          ? p.accent
                          : p.text.withValues(alpha: 0.7),
                      borderRadius: BorderRadius.circular(4),
                      boxShadow: [
                        BoxShadow(
                          color: dragging
                              ? p.accent.withValues(alpha: 0.6)
                              : p.glow,
                          blurRadius: dragging ? 14 : 8,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Появление новой плашки: раскрывается по ширине и проявляется.
class _Appear extends StatefulWidget {
  const _Appear({super.key, required this.animate, required this.child});
  final bool animate;
  final Widget child;

  @override
  State<_Appear> createState() => _AppearState();
}

class _AppearState extends State<_Appear> with SingleTickerProviderStateMixin {
  late final _a = AnimationController(
    vsync: this,
    duration: Motion.standard,
    value: widget.animate ? 0 : 1,
  );

  @override
  void initState() {
    super.initState();
    if (widget.animate) _a.forward();
  }

  @override
  void dispose() {
    _a.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = CurvedAnimation(parent: _a, curve: Curves.easeOutCubic);
    return SizeTransition(
      sizeFactor: t,
      axis: Axis.horizontal,
      child: FadeTransition(
        opacity: t,
        child: ScaleTransition(
          scale: Tween(begin: 0.7, end: 1.0).animate(t),
          child: widget.child,
        ),
      ),
    );
  }
}

class _FeatureChip extends StatelessWidget {
  const _FeatureChip({
    required this.f,
    required this.showName,
    required this.selected,
    required this.rolledBack,
    required this.onTap,
    required this.onEdit,
    required this.onMenu,
    required this.c,
  });
  final EditorController c;
  final FeatureInfo f;
  final bool showName;
  final bool selected;
  final bool rolledBack;
  final VoidCallback onTap;
  final VoidCallback onEdit;
  final ValueChanged<Offset> onMenu;

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final tint = switch (f.status) {
      FeatureStatus.error => SemanticColors.error,
      FeatureStatus.warning => SemanticColors.warning,
      _ => null,
    };
    final dim = f.suppressed || rolledBack;
    final mark = switch (f.status) {
      FeatureStatus.error => '!',
      FeatureStatus.warning => '△',
      _ => null,
    };
    final tooltip = [
      f.name,
      if (f.message != null) f.message!,
      if (f.refsBroken > 0)
        'Потеряно ссылок: ${f.refsBroken}. Двойное касание — выбрать заново',
      if (f.projectionsBroken > 0)
        'Проекций без ребра: ${f.projectionsBroken} — сделайте их обычными или перенесите зависимости',
      'Двойное касание — редактировать',
    ].join('\n');
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Tooltip(
        message: tooltip,
        child: Semantics(
          button: true,
          selected: selected,
          label:
              '${f.name}${f.message != null ? ', ${f.message}' : ''}${f.suppressed ? ', подавлена' : ''}',
          child: FocusableActionDetector(
            shortcuts: const {
              SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
            },
            actions: {
              ActivateIntent: CallbackAction<ActivateIntent>(
                onInvoke: (_) => onEdit(),
              ),
            },
            child: GestureDetector(
              onTap: onTap,
              onDoubleTap: onEdit,
              onLongPressStart: (d) => onMenu(d.globalPosition),
              onSecondaryTapDown: (d) => onMenu(d.globalPosition),
              child: AnimatedOpacity(
                duration: Motion.quick,
                opacity: dim ? 0.45 : 1,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  // кромка с бликом, как у кнопок; цвет ошибки и выбора
                  // на ней не гаснет
                  child: GlassRim(
                    radius: 12,
                    color:
                        tint?.withValues(alpha: 0.8) ??
                        (selected ? p.highlightBorder : p.glassBorder),
                    unlit: tint != null
                        ? tint.withValues(alpha: 0.8)
                        : selected
                        ? p.highlightBorder
                        : p.isDark
                        ? null
                        : p.text.withValues(alpha: 0.16),
                    glint: p.isDark ? 0.75 : 1,
                    shimmer: !GlassScope.lightOf(context),
                    child: AnimatedContainer(
                      duration: Motion.micro,
                      constraints: const BoxConstraints(
                        minWidth: 48,
                        minHeight: 40,
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 11),
                      decoration: BoxDecoration(
                        color: tint != null
                            ? Color.alphaBlend(
                                tint.withValues(alpha: 0.25),
                                p.glassFill,
                              )
                            : selected
                            ? p.highlightFill
                            : p.glassFill,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Stack(
                            children: [
                              // жёлтый значок (0.29): в скетче есть проекции,
                              // чьё ребро пропало, а от них что-то зависит
                              BsIconView(
                                featureIcon(f.type).$1,
                                size: 20,
                                color: f.projectionsBroken > 0
                                    ? BlueprintColors.projectedBroken
                                    : p.text,
                              ),
                              if (f.suppressed)
                                Positioned.fill(
                                  child: CustomPaint(
                                    painter: _StrikePainter(p.text),
                                  ),
                                ),
                            ],
                          ),
                          if (f.hidden) ...[
                            const SizedBox(width: 2),
                            BsIconView(
                              BsIcons.hide,
                              size: 14,
                              color: p.textMuted,
                            ),
                          ],
                          if (mark != null) ...[
                            const SizedBox(width: 2),
                            Text(
                              mark,
                              style: TextStyle(
                                color: tint,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ],
                          // потерянные ссылки (0.22): «выберите заново»
                          if (f.refsBroken > 0) ...[
                            const SizedBox(width: 2),
                            BsIconView(
                              BsIcons.unlinkPattern,
                              size: 14,
                              color: SemanticColors.error,
                            ),
                          ],
                          if (showName) ...[
                            const SizedBox(width: 6),
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: c.renaming == f.id ? 160 : 220,
                              ),
                              child: IntrinsicWidth(
                                child: EditableName(
                                  text: f.name,
                                  editing: c.renaming == f.id,
                                  onStartEdit: () => c.startRename(f.id),
                                  onSubmit: (v) => c.finishRename(f.id, v),
                                  onCancel: c.cancelRename,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: p.text,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StrikePainter extends CustomPainter {
  _StrikePainter(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) => canvas.drawLine(
    Offset(0, size.height),
    Offset(size.width, 0),
    Paint()
      ..color = color
      ..strokeWidth = 1.6,
  );
  @override
  bool shouldRepaint(_StrikePainter o) => o.color != color;
}
