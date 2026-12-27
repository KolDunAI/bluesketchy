import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/palette.dart';
import 'shape_icons.dart';

/// Скоуп стекла: палитра «без фона» (гайд 3.3) и лёгкий режим (без размытия,
/// зерна и теней — план UI, «Слабые устройства»).
class GlassScope extends InheritedWidget {
  const GlassScope({
    super.key,
    required this.palette,
    this.light = false,
    this.backdropBlurred = false,
    required super.child,
  });

  final GlassPalette palette;
  final bool light;

  /// Под текущим местом уже есть стеклянная поверхность (размытая
  /// карточка/диалог или solid-карточка): вложенным кнопкам свой
  /// BackdropFilter не нужен — подложка под ними уже готова.
  final bool backdropBlurred;

  static GlassScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<GlassScope>();

  static GlassPalette paletteOf(BuildContext context) =>
      maybeOf(context)?.palette ?? GlassPalette.of(context);

  static bool lightOf(BuildContext context) => maybeOf(context)?.light ?? false;

  static bool backdropOf(BuildContext context) =>
      maybeOf(context)?.backdropBlurred ?? false;

  /// Вложить скоуп с другой палитрой, сохранив лёгкий режим и флаг подложки.
  static Widget overlay(BuildContext context, GlassPalette p, Widget child) =>
      GlassScope(
        palette: p,
        light: lightOf(context),
        backdropBlurred: backdropOf(context),
        child: child,
      );

  @override
  bool updateShouldNotify(GlassScope old) =>
      old.palette != palette ||
      old.light != light ||
      old.backdropBlurred != backdropBlurred;
}

/// Размытие подложки под прозрачным контейнером — эффект мутного стекла:
/// всё, что уже нарисовано *под* [child] (фон, холст, соседние панели),
/// размывается на [sigma] и обрезается по [borderRadius], а сам [child]
/// (полупрозрачная заливка) рисуется поверх размытого.
//
// В лёгком режиме (GlassScope.light) размытия нет вообще.
// На не-Android при наличии [BackdropGroup] над деревом (ставит app.dart)
// используется grouped-фильтр: снимок фона общий на кадр (гайд 3.4).
// На Android группировка даёт артефакт свечения — там обычный фильтр.
//
// ВАЖНО: вешать стоит на *внешний* прозрачный контейнер. Вложенный элемент
// внутри уже размытой карточки повторно не размывается: его подложка —
// сама карточка (её размытый фон уже под ним), а собственный
// BackdropFilter там размыл бы соседний контент карточки.
//
// ЦЕНА: каждый фильтр = снимок подложки за кадр (+ проходы блюра).
// Поэтому: крупные карточки и диалоги — σ10/σ18, а кнопки — лёгкий σ6
// и только если под ними нет своей стеклянной поверхности (флаг
// GlassScope.backdropBlurred): внутри карточки кнопка свой фильтр не
// ставит, иначе блюр бы дублировался, а подложка внутри
// RepaintBoundary карточки к тому же не видна фильтру.
// В C++ отсюда блюр не вынести: подложку композитит движок Flutter
// (BackdropFilter и так выполняется его GPU-шейдерами на C++ —
// Impeller/Skia). Наш натив UI не рисует и пиксели под виджетом не
// видит: чтобы он размыл подложку, кадр пришлось бы прочитать с GPU
// обратно в CPU (readback) — это дороже, а не дешевле.
class GlassBackdrop extends StatelessWidget {
  const GlassBackdrop({
    super.key,
    required this.child,
    this.borderRadius = BorderRadius.zero,
    this.sigma = Dims.blurCard,
    this.enabled = true,
  });

  final Widget child;
  final BorderRadiusGeometry borderRadius;
  final double sigma;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    if (!enabled || sigma <= 0 || GlassScope.lightOf(context)) return child;
    final filter = ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma);
    final grouped =
        defaultTargetPlatform != TargetPlatform.android &&
        BackdropGroup.of(context) != null;
    return GlassScope(
      palette: GlassScope.paletteOf(context),
      light: GlassScope.lightOf(context),
      backdropBlurred: true,
      child: ClipRRect(
        borderRadius: borderRadius,
        child: grouped
            ? BackdropFilter.grouped(filter: filter, child: child)
            : BackdropFilter(filter: filter, child: child),
      ),
    );
  }
}

/// Стеклянная карточка по рецепту гайда 3.1.
class GlassCard extends StatelessWidget {
  const GlassCard({
    super.key,
    required this.child,
    this.radius = Dims.cardRadius,
    this.padding = const EdgeInsets.all(16),
    this.solid = false,
    this.glow = false,
    this.tint,
    this.blur = true,
  });

  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;

  /// «Solid»-стекло 90 % для диалогов и шторок операций.
  final bool solid;
  final bool glow;
  final Color? tint;
  final bool blur;

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final light = GlassScope.lightOf(context);
    final br = BorderRadius.circular(radius);
    final fill = tint != null
        ? Color.alphaBlend(
            tint!.withValues(alpha: 0.10),
            solid ? p.solidFill : p.glassFill,
          )
        : solid
        ? p.solidFill
        : p.glassFill;

    if (light) {
      // Лёгкий режим: сплошная тонированная подложка ≈ 85 %, без размытия,
      // зерна и теней.
      return Container(
        decoration: BoxDecoration(
          color: Color.alphaBlend(
            fill,
            p.backgroundBottom.withValues(alpha: 0.85),
          ),
          borderRadius: br,
          border: Border.all(
            color: tint?.withValues(alpha: 0.55) ?? p.glassBorder,
          ),
        ),
        padding: padding,
        child: child,
      );
    }

    Widget body = Container(
      decoration: BoxDecoration(
        borderRadius: br,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color.alphaBlend(p.glassHighlight, fill), fill, fill],
        ),
        border: Border.all(
          color: tint?.withValues(alpha: 0.55) ?? p.glassBorder,
          width: tint != null ? 1.4 : 1,
        ),
      ),
      foregroundDecoration: BoxDecoration(
        borderRadius: br,
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const [0, 0.06, 0.9, 1],
          colors: [
            Colors.white.withValues(alpha: p.isDark ? 0.07 : 0.45),
            Colors.transparent,
            Colors.transparent,
            Colors.black.withValues(alpha: p.isDark ? 0.14 : 0.05),
          ],
        ),
      ),
      child: Padding(
        padding: padding,
        // Содержимое карточки: подложка под кнопками внутри — сама
        // карточка (размытая или solid), свой фильтр им не нужен.
        child: RepaintBoundary(
          child: GlassScope(
            palette: p,
            light: light,
            backdropBlurred: true,
            child: child,
          ),
        ),
      ),
    );

    // Мутное стекло: подложка под карточкой размывается (σ22 обычная,
    // σ18 solid, σ16 у overlay-панелей поверх холста). Зерно сюда больше
    // не кладём — раньше оно давало «шершавую текстуру» поверх холста.
    body = GlassBackdrop(
      borderRadius: br,
      sigma: Dims.blurCard,
      // Solid ≈90 %: подложка сквозь него почти не видна, фильтр не стоит
      // цены. Диалоги блюрят себя одним фильтром (glass_dialog.dart).
      enabled: blur && !solid,
      child: body,
    );

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: br,
        boxShadow: [
          BoxShadow(
            color: p.shadow,
            blurRadius: 24,
            offset: const Offset(0, 6),
          ),
          if (glow)
            BoxShadow(
              color: p.glow.withValues(alpha: p.isDark ? 0.35 : 0.22),
              blurRadius: 28,
            ),
        ],
      ),
      child: body,
    );
  }
}

/// Стеклянная кнопка: круглая (только иконка) или капсула (иконка + подпись).
/// Фокус, hover, глянец, подсказка, семантика (гайд 3.2, 6.1, 6.2).
class GlassButton extends StatefulWidget {
  const GlassButton({
    super.key,
    required this.icon,
    required this.tooltip,
    this.label,
    this.onPressed,
    this.onLongPress,
    this.active = false,
    this.primary = false,
    this.tint,
    this.small = false,
    this.focusNode,
    this.autofocus = false,
    this.expand = false,
    this.trailing,
    this.shape,
    this.onHover,
    this.width,
    this.glyph,
    this.danger = false,
    this.glow = false,
  });

  /// Текст (число) вместо значка — например, число сторон многоугольника.
  final String? glyph;

  /// Разрушительное действие (удалить): тёмно-красная подложка.
  final bool danger;

  /// Главное действие режима (принять чертёж): светящаяся синяя кнопка,
  /// при наведении свечение сильнее.
  final bool glow;

  /// Фиксированная ширина (капсула): «док» правой панели растягивает
  /// кнопки при приближении указателя.
  final double? width;

  /// Нарисованный значок вместо [icon] (дуга, слот).
  final ShapeIcon? shape;

  /// Наведение мыши или пера (для круговых вариантов инструмента).
  final ValueChanged<bool>? onHover;

  final IconData icon;
  final String tooltip;
  final String? label;
  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;
  final bool active;

  /// Главная кнопка экрана: подсвеченное стекло + glow.
  final bool primary;
  final Color? tint;
  final bool small;
  final FocusNode? focusNode;
  final bool autofocus;

  /// Растянуть капсулу на ширину родителя.
  final bool expand;
  final Widget? trailing;

  @override
  State<GlassButton> createState() => _GlassButtonState();
}

class _GlassButtonState extends State<GlassButton> {
  bool _hover = false;
  bool _focus = false;
  bool _down = false;

  bool get _enabled => widget.onPressed != null;

  void _activate() => widget.onPressed?.call();

  Widget _icon(double size, Color fg) => widget.glyph != null
      ? SizedBox(
          width: size + 6,
          height: size,
          child: FittedBox(
            child: Text(
              widget.glyph!,
              style: TextStyle(
                fontSize: size,
                fontWeight: FontWeight.w700,
                color: fg,
                height: 1,
              ),
            ),
          ),
        )
      : widget.shape == null
      ? Icon(widget.icon, size: size, color: fg)
      : CustomPaint(
          size: Size.square(size),
          painter: ShapeIconPainter(widget.shape!, fg),
        );

  static const dangerFill = Color(0xFFB3261E);
  static const dangerBorder = Color(0xFFE5534B);
  static const glowBlue = Color(0xFF2F7DFF);

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final light = GlassScope.lightOf(context);
    final on = widget.active || widget.primary;
    final tint = widget.tint;
    // Голая кнопка: под ней нет стеклянного контейнера с блюром —
    // она сама ставит лёгкий фильтр и становится прозрачнее, чтобы
    // размытая подложка была видна. Внутри карточки — наоборот:
    // подложка уже готова, второй фильтр только дублирует цену.
    // Сплошные danger/glow не размываются и не прозрачны.
    final bare =
        !GlassScope.backdropOf(context) &&
        !light &&
        !widget.danger &&
        !widget.glow;
    final size = widget.small ? Dims.roundButtonSmall : Dims.roundButton;
    final iconSize = widget.small ? 18.0 : 20.0;

    Color fill;
    Color border;
    if (tint != null) {
      fill = tint.withValues(alpha: on ? 0.20 : 0.07);
      border = tint.withValues(alpha: on ? 0.8 : 0.32);
      if (p.isOverlay) fill = Color.alphaBlend(fill, p.glassFill);
    } else if (on) {
      fill = p.highlightFill;
      border = p.highlightBorder;
    } else {
      fill = p.isDark || p.isOverlay
          ? p.glassFill
          : p.glassFill.withValues(alpha: 0.8);
      border = p.glassBorder;
    }
    if (light) {
      fill = Color.alphaBlend(
        fill,
        p.isOverlay
            ? const Color(0xD9123563)
            : p.backgroundBottom.withValues(alpha: 0.85),
      );
    }
    // Голая неактивная кнопка: заливку сильно разводим водой — виден
    // именно блюр под ней, а не краска. Активную/primary не трогаем:
    // выбранное состояние должно читаться и без подложки.
    if (bare && tint == null && !on) {
      fill = fill.withValues(alpha: fill.a * 0.45);
    }
    final hot = (_hover || _focus) && _enabled;
    if (widget.danger && _enabled) {
      fill = hot ? Color.lerp(dangerFill, Colors.white, 0.08)! : dangerFill;
      border = dangerBorder;
    } else if (widget.glow && _enabled) {
      fill = hot ? Color.lerp(glowBlue, Colors.white, 0.12)! : glowBlue;
      border = Color.lerp(glowBlue, Colors.white, hot ? 0.6 : 0.35)!;
    }

    Color fg;
    if (!_enabled) {
      fg = p.textMuted.withValues(alpha: 0.5);
    } else if (tint != null) {
      fg = Color.lerp(
        tint,
        p.isDark ? Colors.white : Colors.black,
        p.isDark ? 0.5 : 0.3,
      )!;
    } else if (widget.danger || widget.glow) {
      fg = Colors.white;
    } else if (on && !p.isDark && !p.isOverlay) {
      fg = p.text;
    } else {
      fg = p.text;
    }

    // глянец
    var gloss = p.isDark ? 0.10 : 0.45;
    if (on) gloss *= p.isDark ? 2.4 : 1.5;
    if ((_hover || _focus) && _enabled) gloss *= 1.5;
    if (_down) gloss *= 0.6;
    gloss = gloss.clamp(0, 0.9);
    final glossColor = tint != null && on
        ? Color.lerp(Colors.white, tint, 0.25)!
        : Colors.white;

    final hasLabel = widget.label != null;
    final radius = hasLabel ? 40.0 : size / 2;
    final br = BorderRadius.circular(radius);

    Widget content = hasLabel
        ? Row(
            mainAxisSize: widget.expand ? MainAxisSize.max : MainAxisSize.min,
            children: [
              _icon(18, fg),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  widget.label!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: fg,
                  ),
                ),
              ),
              if (widget.trailing != null) ...[
                const SizedBox(width: 6),
                IconTheme(
                  data: IconThemeData(color: fg, size: 16),
                  child: widget.trailing!,
                ),
              ],
            ],
          )
        : _icon(iconSize, fg);

    final Duration d = Motion.of(context, Motion.micro, light: light);
    // Тень — отдельным слоем снаружи: GlassBackdrop обрежет всё внутри
    // себя по радиусу кнопки, а тень обязана выходить за контур.
    final shadows = <BoxShadow>[
      if (widget.glow && _enabled) ...[
        BoxShadow(
          color: glowBlue.withValues(alpha: hot ? 0.85 : 0.55),
          blurRadius: hot ? 26 : 14,
          spreadRadius: hot ? 3 : 0.5,
        ),
        if (hot)
          BoxShadow(
            color: glowBlue.withValues(alpha: 0.4),
            blurRadius: 44,
            spreadRadius: 6,
          ),
      ] else if (widget.danger && _enabled && hot)
        BoxShadow(color: dangerBorder.withValues(alpha: 0.45), blurRadius: 12)
      else if (on && !light)
        BoxShadow(
          color: tint != null ? tint.withValues(alpha: 0.3) : p.glow,
          blurRadius: 12,
          offset: p.isDark ? Offset.zero : const Offset(0, 3),
        ),
    ];
    // размер — без анимации (твин между «по содержимому» и фиксированной
    // шириной даёт бесконечность); анимируются только цвета и свежение
    Widget face = AnimatedContainer(
      duration: d,
      curve: Curves.easeOut,
      padding: hasLabel
          ? const EdgeInsets.symmetric(horizontal: 16)
          : EdgeInsets.zero,
      alignment: hasLabel && !widget.expand ? null : Alignment.center,
      decoration: BoxDecoration(
        color: fill,
        borderRadius: br,
        border: Border.all(color: border, width: tint != null && on ? 1.3 : 1),
      ),
      foregroundDecoration: light
          ? null
          : BoxDecoration(
              borderRadius: br,
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: const [0, 0.42, 0.55, 1],
                colors: [
                  glossColor.withValues(alpha: gloss),
                  glossColor.withValues(alpha: gloss * 0.35),
                  Colors.transparent,
                  Colors.black.withValues(alpha: p.isDark ? 0.28 : 0.10),
                ],
              ),
            ),
      child: hasLabel && !widget.expand
          ? Center(widthFactor: 1, child: content)
          : content,
    );

    // Лёгкий блюр только голым кнопкам (σ6): внутри карточки подложка
    // уже готова, там фильтр дублировал бы цену и ничего не менял.
    face = GlassBackdrop(
      borderRadius: br,
      sigma: Dims.blurButton,
      enabled: bare,
      child: face,
    );
    face = AnimatedContainer(
      duration: d,
      curve: Curves.easeOut,
      decoration: BoxDecoration(
        color: Colors.transparent,
        borderRadius: br,
        boxShadow: shadows,
      ),
      child: face,
    );

    face = SizedBox(
      height: size,
      width: widget.width ?? (hasLabel ? null : size),
      child: face,
    );

    // Кольцо фокуса: только в режиме клавиатуры (гайд 6.2).
    final showRing =
        _focus &&
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    face = AnimatedContainer(
      duration: Motion.micro,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius + 2),
        border: Border.all(
          color: showRing ? p.accent : Colors.transparent,
          width: 2,
          strokeAlign: BorderSide.strokeAlignOutside,
        ),
      ),
      child: face,
    );

    return Semantics(
      button: true,
      enabled: _enabled,
      selected: widget.active,
      label: widget.label ?? widget.tooltip,
      child: Tooltip(
        message: widget.tooltip,
        excludeFromSemantics: true,
        child: FocusableActionDetector(
          focusNode: widget.focusNode,
          autofocus: widget.autofocus,
          enabled: _enabled,
          mouseCursor: _enabled
              ? SystemMouseCursors.click
              : SystemMouseCursors.basic,
          onShowHoverHighlight: (v) {
            setState(() => _hover = v);
            widget.onHover?.call(v);
          },
          onShowFocusHighlight: (v) => setState(() => _focus = v),
          shortcuts: const {
            SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
            SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
          },
          actions: {
            ActivateIntent: CallbackAction<ActivateIntent>(
              onInvoke: (_) {
                _activate();
                return null;
              },
            ),
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: _enabled ? (_) => setState(() => _down = true) : null,
            onTapCancel: () => setState(() => _down = false),
            onTapUp: (_) => setState(() => _down = false),
            onTap: _enabled ? _activate : null,
            onLongPress: widget.onLongPress,
            onSecondaryTap: widget.onLongPress,
            child: ConstrainedBox(
              // зона касания ≥ 48 dp (гайд 2.3)
              constraints: const BoxConstraints(
                minWidth: Dims.minTouch,
                minHeight: Dims.minTouch,
              ),
              child: Center(widthFactor: 1, heightFactor: 1, child: face),
            ),
          ),
        ),
      ),
    );
  }
}

/// Стеклянный фон с пятнами (гайд 2.5, уровень 1). Статичен.
class GlassBackground extends StatelessWidget {
  const GlassBackground({super.key});

  @override
  Widget build(BuildContext context) {
    final p = GlassPalette.of(context);
    final light = GlassScope.lightOf(context);
    return RepaintBoundary(
      child: CustomPaint(
        painter: _BackgroundPainter(p, light),
        size: Size.infinite,
      ),
    );
  }
}

class _BackgroundPainter extends CustomPainter {
  _BackgroundPainter(this.p, this.light);
  final GlassPalette p;
  final bool light;

  @override
  void paint(Canvas canvas, Size size) {
    // лёгкий вертикальный градиент (без пятен: на размытых пятнах были
    // полосы и «шум» после теста на Windows); сверху чуть светлее
    final mid = Color.lerp(p.backgroundTop, p.backgroundBottom, 0.5)!;
    final top = Color.lerp(mid, Colors.white, p.isDark ? 0.05 : 0.10)!;
    final bottom = Color.lerp(mid, Colors.black, p.isDark ? 0.10 : 0.04)!;
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = ui.Gradient.linear(Offset.zero, Offset(0, size.height), [
          top,
          bottom,
        ]),
    );
  }

  @override
  bool shouldRepaint(_BackgroundPainter old) =>
      old.p != p || old.light != light;
}

/// Сегментированный переключатель (гайд 2.3).
class GlassSegmented<T> extends StatelessWidget {
  const GlassSegmented({
    super.key,
    required this.value,
    required this.items,
    required this.onChanged,
  });

  final T value;
  final List<({T value, IconData icon, String label, bool showLabel})> items;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: p.glassFill,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: p.glassBorder),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final it in items)
            Flexible(
              child: Semantics(
                button: true,
                selected: it.value == value,
                label: it.label,
                child: Tooltip(
                  message: it.label,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(18),
                    onTap: () => onChanged(it.value),
                    child: AnimatedContainer(
                      duration: Motion.quick,
                      curve: Curves.easeOut,
                      constraints: const BoxConstraints(
                        minHeight: 40,
                        minWidth: 40,
                      ),
                      padding: EdgeInsets.symmetric(
                        horizontal: it.showLabel ? 14 : 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: it.value == value
                            ? p.highlightFill
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(
                          color: it.value == value
                              ? p.highlightBorder
                              : Colors.transparent,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(it.icon, size: 18, color: p.text),
                          if (it.showLabel) ...[
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                it.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: p.text,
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
        ],
      ),
    );
  }
}

/// Появление «лесенкой» (гайд 4.2): fade + сдвиг снизу на 25 % + масштаб 0.85.
class StaggerIn extends StatefulWidget {
  const StaggerIn({super.key, required this.child, this.delay = Duration.zero});
  final Widget child;
  final Duration delay;

  @override
  State<StaggerIn> createState() => _StaggerInState();
}

class _StaggerInState extends State<StaggerIn>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c;
  late final Animation<double> _a;

  @override
  void initState() {
    super.initState();
    // задержка — частью анимации, без таймеров
    final total = widget.delay + Motion.panel;
    _c = AnimationController(vsync: this, duration: total);
    final start = widget.delay.inMicroseconds / total.inMicroseconds;
    _a = CurvedAnimation(
      parent: _c,
      curve: Interval(start, 1, curve: Motion.panelIn),
    );
    _c.forward();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduced =
        MediaQuery.disableAnimationsOf(context) || GlassScope.lightOf(context);
    if (reduced) {
      return FadeTransition(opacity: _a, child: widget.child);
    }
    return AnimatedBuilder(
      animation: _a,
      builder: (context, child) => Opacity(
        opacity: _a.value,
        child: FractionalTranslation(
          translation: Offset(0, 0.25 * (1 - _a.value)),
          child: Transform.scale(scale: 0.85 + 0.15 * _a.value, child: child),
        ),
      ),
      child: widget.child,
    );
  }
}

/// Заголовок секции панели (13 w600 textMuted).
class PanelLabel extends StatelessWidget {
  const PanelLabel(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 4, 4),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: p.textMuted,
        ),
      ),
    );
  }
}
