import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/core_api.dart';
import '../state/editor_controller.dart';
import '../theme/palette.dart';
import '../widgets/glass.dart';
import 'blueprint_painter.dart';
import '../widgets/bs_icons.dart';

/// Холст режима Чертёж. Один распределитель указателей: по PointerDeviceKind
/// решает, рисовать, выбирать или двигать вид; palm rejection; лупа для
/// пальца; клавиатурный курсор (план UI, «Ввод»).
class SketchCanvas extends StatefulWidget {
  const SketchCanvas({
    super.key,
    required this.controller,
    required this.view,
    required this.safeArea,
    this.stylusOnly = false,
    this.lightMode = false,
    this.onContextMenu,
    this.focusNode,
  });

  final EditorController controller;

  /// Вид хранится выше дерева: переживает поворот и смену размера.
  final ValueNotifier<ViewTransform?> view;

  /// Свободная от панелей часть холста — «показать всё» вписывает туда.
  final Rect Function(Size) safeArea;
  final bool stylusOnly;
  final bool lightMode;
  final void Function(Offset global, int? hit)? onContextMenu;
  final FocusNode? focusNode;

  @override
  State<SketchCanvas> createState() => SketchCanvasState();
}

class _Ptr {
  _Ptr(this.kind, this.pos, this.buttons)
    : down = pos,
      smooth = pos,
      time = DateTime.now();
  final PointerDeviceKind kind;
  Offset pos;

  /// Сглаженная позиция пера (EMA): при удержании координата пера
  /// «плавает» на единицы пикселей, и без сглаживания ни одно
  /// удержание не доживает до контекстного меню.
  Offset smooth;
  final Offset down;
  int buttons;
  final DateTime time;
  bool moved = false;
}

enum _Gesture {
  none,
  draw,
  marquee,
  dragGeometry,
  dragLabel,
  pan,
  pinch,
  arrayHandle,
}

class SketchCanvasState extends State<SketchCanvas> {
  EditorController get c => widget.controller;

  // стрелка массива, которую тянут
  ArrayHandle? _arrH;
  Offset _arrDown = Offset.zero;
  Duration _arrT = Duration.zero;
  double _arrSpeed = 0;
  final _ptrs = <int, _Ptr>{};
  BlueprintRenderer? _renderer;
  _Gesture _gesture = _Gesture.none;
  Size _size = Size.zero;

  // палм-реджекшн: пока стилус рядом, палец не рисует
  DateTime _stylusUntil = DateTime.fromMillisecondsSinceEpoch(0);
  bool get _stylusNear => DateTime.now().isBefore(_stylusUntil);

  // пинч
  double _pinchDist = 0;
  Offset _pinchFocal = Offset.zero;
  int _maxFingers = 0;
  DateTime _multiStart = DateTime.now();
  bool _multiMoved = false;

  // рисование протяжкой
  bool _placedOnDown = false;
  Offset? _marqueeA;
  Offset? _marqueeB;
  Offset? _loupeAt;
  Timer? _longPress;
  DateTime _lastTap = DateTime.fromMillisecondsSinceEpoch(0);
  Offset _lastTapPos = Offset.zero;
  // номер касания в серии быстрых касаний (для пунктирных проекций: 2/3/4)
  int _tapCount = 0;

  // клавиатурный курсор
  Vec2? _kbCursor;
  late final FocusNode _focus =
      widget.focusNode ?? FocusNode(debugLabel: 'canvas');

  ViewTransform get _view => widget.view.value ?? const ViewTransform();
  set _view(ViewTransform v) => widget.view.value = v;

  static const _slop = 8.0;

  /// Боковые кнопки пера: primary (верхняя, она же «правая кнопка
  /// мыши» у многих перьев) и secondary (нижняя).
  static const _barrelButtons = kPrimaryStylusButton | kSecondaryStylusButton;

  /// Позиция указателя со сглаживанием для пера; мышь/палец — как есть.
  Offset _posOf(PointerEvent e) {
    final p = _ptrs[e.pointer];
    if (p == null) return e.localPosition;
    if (e.kind != PointerDeviceKind.stylus &&
        e.kind != PointerDeviceKind.invertedStylus) {
      p.smooth = e.localPosition;
      return e.localPosition;
    }
    p.smooth = p.smooth + (e.localPosition - p.smooth) * 0.45;
    return p.smooth;
  }

  double _radiusPx(PointerDeviceKind k) => switch (k) {
    PointerDeviceKind.touch => 24,
    PointerDeviceKind.stylus || PointerDeviceKind.invertedStylus => 6,
    _ => 8,
  };
  double _radiusMm(PointerDeviceKind k) => _radiusPx(k) / _view.scale;

  /// Шаг сетки, который сейчас виден: 1 мм при приближении, иначе 10 мм.
  double get gridStep => 10 * _view.scale > 80 ? 1 : 10;

  @override
  void dispose() {
    _longPress?.cancel();
    if (widget.focusNode == null) _focus.dispose();
    super.dispose();
  }

  void fitAll() {
    if (_size.isEmpty) return;
    final area = widget.safeArea(_size);
    final b = sketchBounds(c.sketch) ?? const Rect.fromLTRB(-50, -50, 50, 50);
    _view = ViewTransform.fit(b, area);
  }

  void zoomBy(double f) {
    _view = _view.zoomAt(_size.center(Offset.zero), f);
  }

  /// Масштаб «пикселей на мм» вокруг центра экрана (натуральная величина).
  void setScale(double pxPerMm) {
    if (_size.isEmpty) return;
    _view = _view.zoomAt(_size.center(Offset.zero), pxPerMm / _view.scale);
  }

  // ------------------------------------------------------------------
  // Указатели
  // ------------------------------------------------------------------

  /// Размер под касанием: найденный ядром или по нарисованной геометрии
  /// размера. Выносная линия уступает кривым и точкам под касанием
  /// ([hits] — что нашло ядро), подпись и размерная — нет.
  /// [hits] = null — для перетаскивания: только подпись и размерная.
  int? _dimAt(Vec2 at, double r, List<int>? hits) {
    bool isDim(int id) => c.sketch.constraint(id)?.type.isDimension ?? false;
    final drawn = BlueprintRenderer.dimensionAt(c.sketch, at, r, 1 / _view.scale);
    if (drawn != null && drawn.$2 < 2) return drawn.$1;
    if (hits == null) return null;
    final core = hits.where(isDim).firstOrNull;
    if (core != null) return core;
    if (drawn != null && !hits.any((id) => c.sketch.entity(id) != null)) return drawn.$1;
    return null;
  }

  bool _isDrawingTool() =>
      c.tool != SketchTool.select && c.tool != SketchTool.dimension;

  void _onDown(PointerDownEvent e) {
    _focus.requestFocus();
    final k = e.kind;
    if (k == PointerDeviceKind.stylus ||
        k == PointerDeviceKind.invertedStylus) {
      _stylusUntil = DateTime.now().add(const Duration(milliseconds: 600));
    }
    _ptrs[e.pointer] = _Ptr(k, e.localPosition, e.buttons);

    final touches = _ptrs.values
        .where((p) => p.kind == PointerDeviceKind.touch)
        .length;
    if (touches >= 2) {
      // второй палец: отменить начатое одним пальцем, перейти к виду
      _cancelSingle();
      _gesture = _Gesture.pinch;
      _startPinch();
      _maxFingers = math.max(_maxFingers, touches);
      if (touches == 2) {
        _multiStart = DateTime.now();
        _multiMoved = false;
      }
      return;
    }
    _maxFingers = touches;

    // мышь: средняя кнопка — сдвиг, правая — контекстное меню
    if (k == PointerDeviceKind.mouse) {
      if (e.buttons & kMiddleMouseButton != 0) {
        _gesture = _Gesture.pan;
        return;
      }
      if (e.buttons & kSecondaryMouseButton != 0) {
        _contextAt(e.localPosition, e.position, k);
        return;
      }
    }
    // боковая кнопка стилуса = правый клик (любая из двух)
    if (k == PointerDeviceKind.stylus && e.buttons & _barrelButtons != 0) {
      _contextAt(e.localPosition, e.position, k);
      return;
    }
    // обратный конец стилуса — ластик
    if (k == PointerDeviceKind.invertedStylus) {
      c.deleteAt(_view.toSketch(e.localPosition), _radiusMm(k));
      return;
    }
    // ладонь при стилусе или режим «только стилус»
    if (k == PointerDeviceKind.touch && (_stylusNear || widget.stylusOnly)) {
      _gesture = _Gesture.none;
      return;
    }

    _gesture = _Gesture.none;
    _placedOnDown = false;
    for (final h in c.arrayHandles) {
      final tip = _view.toScreen(
        Vec2(h.origin.x + h.dir.x * h.value, h.origin.y + h.dir.y * h.value),
      );
      if ((tip - e.localPosition).distance < 26) {
        _gesture = _Gesture.arrayHandle;
        _arrH = h;
        _arrDown = e.localPosition;
        _arrT = e.timeStamp;
        _arrSpeed = 0;
        return;
      }
    }
    final at = _view.toSketch(e.localPosition);
    if (_isDrawingTool()) {
      c.pointerMove(at, _radiusMm(k), gridStep: gridStep);
      if (k == PointerDeviceKind.touch) _loupeAt = e.localPosition;
    }
    _longPress?.cancel();
    if (k == PointerDeviceKind.touch || k == PointerDeviceKind.stylus) {
      _longPress = Timer(const Duration(milliseconds: 500), () {
        final p = _ptrs[e.pointer];
        if (p != null && !p.moved && _gesture == _Gesture.none) {
          _loupeAt = null;
          _longPressAt(p.pos, e.position - e.localPosition + p.pos, k);
          _ptrs.remove(e.pointer);
        }
      });
    }
    setState(() {});
  }

  void _cancelSingle() {
    _longPress?.cancel();
    if (_gesture == _Gesture.dragGeometry) c.dragEnd(commit: false);
    if (_gesture == _Gesture.dragLabel) c.labelDragEnd(commit: false);
    if (_gesture == _Gesture.draw && _placedOnDown && c.placed.isNotEmpty) {
      c.placed.removeLast();
      c.placedSnaps.removeLast();
    }
    _marqueeA = _marqueeB = null;
    _loupeAt = null;
    _gesture = _Gesture.none;
  }

  void _onMove(PointerMoveEvent e) {
    final p = _ptrs[e.pointer];
    if (p == null) return;
    final prev = p.pos;
    p.pos = _posOf(e);
    // боковая кнопка пера, нажатая уже после касания, — то же меню
    if (p.kind == PointerDeviceKind.stylus &&
        e.buttons & _barrelButtons != 0 &&
        p.buttons & _barrelButtons == 0) {
      p.buttons = e.buttons;
      _longPress?.cancel();
      _contextAt(p.pos, e.position - e.localPosition + p.pos, p.kind);
      return;
    }
    p.buttons = e.buttons;
    final distDown = (p.pos - p.down).distance;
    // перо ещё «держит» потенциальное удержание: в пределах 16 px не
    // начинаем рисование и не двигаем вид — иначе дрейф координаты
    // при нажатии успевал запустить жест раньше меню.
    if (p.kind == PointerDeviceKind.stylus &&
        _longPress != null &&
        _gesture == _Gesture.none &&
        distDown <= 16) {
      return;
    }
    if (distDown > _slop) {
      if (!p.moved) _longPress?.cancel();
      p.moved = true;
    }
    if (p.kind == PointerDeviceKind.stylus ||
        p.kind == PointerDeviceKind.invertedStylus) {
      _stylusUntil = DateTime.now().add(const Duration(milliseconds: 600));
    }

    switch (_gesture) {
      case _Gesture.arrayHandle:
        final h = _arrH!;
        final dt = (e.timeStamp - _arrT).inMicroseconds / 1000.0;
        _arrT = e.timeStamp;
        if (dt > 0) _arrSpeed = _arrSpeed * 0.6 + (e.delta.distance / dt) * 0.4;
        final d = p.pos - _arrDown;
        // экранная ось y вниз, чертёж — вверх
        final mm = (d.dx * h.dir.x - d.dy * h.dir.y) / _view.scale;
        final step = _arrSpeed > 1.2 ? 0.5 : 0.1;
        final v = ((h.value + mm) / step).round() * step;
        c.dragArrayHandle(h.id, v, false);
        return;
      case _Gesture.pinch:
        _updatePinch();
        return;
      case _Gesture.pan:
        _view = _view.pan(p.pos - prev);
        return;
      default:
    }
    if (p.kind == PointerDeviceKind.touch && (_stylusNear || widget.stylusOnly))
      return;
    if (p.kind == PointerDeviceKind.invertedStylus) return;
    if (_ptrs.length != 1) return;

    final at = _view.toSketch(p.pos);
    final r = _radiusMm(p.kind);
    if (_isDrawingTool()) {
      if (_gesture == _Gesture.none && p.moved) {
        // протяжка: первая точка — там, где коснулись
        _gesture = _Gesture.draw;
        if (c.placed.isEmpty &&
            !(c.tool == SketchTool.line && c.chainPoint != null)) {
          c.place(_view.toSketch(p.down), r, gridStep: gridStep);
          _placedOnDown = true;
        }
      }
      c.pointerMove(at, r, gridStep: gridStep);
      if (p.kind == PointerDeviceKind.touch) _loupeAt = p.pos;
      setState(() {});
      return;
    }
    // выбор / размер
    if (_gesture == _Gesture.none && p.moved) {
      final start = _view.toSketch(p.down);
      if (c.tool == SketchTool.select &&
          c.editTool == null &&
          c.labelDragBegin(start, r, dim: _dimAt(start, r, null))) {
        // подпись размера тянется отдельно от геометрии
        _gesture = _Gesture.dragLabel;
      } else if (c.tool == SketchTool.select &&
          c.editTool == null &&
          c.dragBegin(start, r)) {
        _gesture = _Gesture.dragGeometry;
      } else {
        _gesture = _Gesture.marquee;
        _marqueeA = p.down;
      }
    }
    if (_gesture == _Gesture.dragLabel) {
      c.labelDragMove(at);
    } else if (_gesture == _Gesture.dragGeometry) {
      c.dragMove(at, radius: r, gridStep: gridStep);
    } else if (_gesture == _Gesture.marquee) {
      setState(() => _marqueeB = p.pos);
    }
  }

  void _onUp(PointerUpEvent e) {
    _longPress?.cancel();
    final p = _ptrs.remove(e.pointer);
    if (p == null) return;

    if (_gesture == _Gesture.arrayHandle) {
      _gesture = _Gesture.none;
      _arrH = null;
      setState(() {});
      return;
    }
    if (_gesture == _Gesture.pinch) {
      if (_ptrs.isEmpty) {
        // касание двумя / тремя пальцами — отмена / повтор
        final quick =
            DateTime.now().difference(_multiStart) <
            const Duration(milliseconds: 300);
        if (quick && !_multiMoved) {
          if (_maxFingers == 2) c.undo();
          if (_maxFingers >= 3) c.redo();
        }
        _gesture = _Gesture.none;
        _maxFingers = 0;
      } else {
        _startPinch();
      }
      return;
    }
    if (_gesture == _Gesture.pan) {
      _gesture = _Gesture.none;
      return;
    }
    if (p.kind == PointerDeviceKind.touch && (_stylusNear || widget.stylusOnly))
      return;
    if (p.kind == PointerDeviceKind.invertedStylus) return;
    if (p.buttons & (kSecondaryMouseButton | kMiddleMouseButton) != 0) return;

    final at = _view.toSketch(p.pos);
    final r = _radiusMm(p.kind);
    final additive =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isShiftPressed;

    switch (_gesture) {
      case _Gesture.draw:
        c.place(at, r, gridStep: gridStep);
      case _Gesture.dragGeometry:
        c.dragEnd();
      case _Gesture.dragLabel:
        c.labelDragEnd();
      case _Gesture.marquee:
        final a = _view.toSketch(_marqueeA!), b = at;
        // слева направо — только целиком внутри, справа налево — пересекающие
        // Shift/Ctrl — добавить, Alt — вычесть (как в графических редакторах)
        final alt = HardwareKeyboard.instance.isAltPressed;
        c.selectRect(
          a,
          b,
          additive: additive,
          window: p.pos.dx >= _marqueeA!.dx,
          mode: alt ? SelectMode.subtract : null,
        );
        if (c.tool == SketchTool.dimension) c.setTool(SketchTool.select);
      case _Gesture.none:
        if (p.moved) break;
        // двойное касание по пустому месту — показать всё
        final now = DateTime.now();
        final dbl =
            now.difference(_lastTap) < const Duration(milliseconds: 300) &&
            (p.pos - _lastTapPos).distance < 24;
        _lastTap = now;
        _lastTapPos = p.pos;
        _tapCount = dbl ? _tapCount + 1 : 1;
        if (c.arrayEdit?.pickingCenter ?? false) {
          c.arrayCenterAt(at, r);
          break;
        }
        if (c.projecting) {
          c.projectAt(at, r);
          break;
        }
        if (c.measuring) {
          c.measureTap(at, r, chain: dbl);
          break;
        }
        if (c.editTool != null) {
          c.editAt(at, r);
          break;
        }
        // пунктирная проекция: 2 касания — сплошная, 3 — путь, 4 — выделенные сплошными
        if (dbl &&
            c.tool == SketchTool.select &&
            c.dashedTap(at, r, _tapCount)) {
          if (_tapCount >= 4) _tapCount = 0;
          break;
        }
        final hits = c.session?.pick(at, r) ?? const [];
        // размер — по любому месту: подпись, размерная, стрелки, выносные
        final dimId = _isDrawingTool() ? null : _dimAt(at, r, hits);
        if (dbl && hits.isEmpty && dimId == null && c.placed.isEmpty && c.chainPoint == null) {
          fitAll();
          break;
        }
        // двойное касание по размеру — правка значения
        if (dbl && !_isDrawingTool()) {
          final dim = dimId;
          if (dim != null) {
            c.editDimension(dim);
            break;
          }
        }
        // двойное касание по кривой — выбрать весь путь
        if (dbl && hits.isNotEmpty && c.tool == SketchTool.select) {
          c.selectPath(at, r, mode: additive ? SelectMode.add : null);
          break;
        }
        // сплайн: двойное касание завершает
        if (dbl && c.tool == SketchTool.spline && c.placed.length >= 2) {
          c.finishSpline();
          break;
        }
        if (_isDrawingTool()) {
          c.place(at, r, gridStep: gridStep);
        } else if (_tapGlyph(at, additive)) {
          // значок ограничения выбран
        } else {
          c.tapSelect(at, r, additive: additive, prefer: dimId);
        }
      default:
    }
    _gesture = _Gesture.none;
    _marqueeA = _marqueeB = null;
    _loupeAt = null;
    setState(() {});
  }

  void _onCancel(PointerCancelEvent e) {
    _ptrs.remove(e.pointer);
    _cancelSingle();
    setState(() {});
  }

  void _onHover(PointerHoverEvent e) {
    if (e.kind == PointerDeviceKind.stylus ||
        e.kind == PointerDeviceKind.invertedStylus) {
      _stylusUntil = DateTime.now().add(const Duration(milliseconds: 600));
    }
    if (_isDrawingTool()) {
      c.pointerMove(
        _view.toSketch(e.localPosition),
        _radiusMm(e.kind),
        gridStep: gridStep,
      );
    } else {
      c.cursor = _view.toSketch(e.localPosition);
    }
  }

  void _onSignal(PointerSignalEvent e) {
    if (e is PointerScrollEvent) {
      // колесо — зум к курсору
      final f = math.pow(1.0015, -e.scrollDelta.dy).toDouble();
      _view = _view.zoomAt(e.localPosition, f);
    } else if (e is PointerScaleEvent) {
      _view = _view.zoomAt(e.localPosition, e.scale);
    }
  }

  // тачпад: два пальца — сдвиг, щипок — зум
  void _onPanZoomUpdate(PointerPanZoomUpdateEvent e) {
    var v = _view.pan(e.panDelta);
    if (e.scale != 1) v = v.zoomAt(e.localPosition, 1 + (e.scale - 1) * 0.1);
    _view = v;
  }

  void _startPinch() {
    final pts = _ptrs.values.toList();
    if (pts.length < 2) return;
    _pinchDist = (pts[0].pos - pts[1].pos).distance;
    _pinchFocal = (pts[0].pos + pts[1].pos) / 2;
  }

  void _updatePinch() {
    final pts = _ptrs.values.toList();
    if (pts.length < 2) return;
    final d = (pts[0].pos - pts[1].pos).distance;
    final f = (pts[0].pos + pts[1].pos) / 2;
    var v = _view.pan(f - _pinchFocal);
    if (_pinchDist > 0) v = v.zoomAt(f, d / _pinchDist);
    if ((f - _pinchFocal).distance > 2 || (d - _pinchDist).abs() > 2)
      _multiMoved = true;
    _view = v;
    _pinchDist = d;
    _pinchFocal = f;
  }

  /// Касание значка ограничения (их положение считает UI, ядро их не
  /// находит): выбрать ограничение, чтобы удалить его Delete, кнопкой или
  /// из меню.
  @visibleForTesting
  BlueprintRenderer? get debugRenderer => _renderer;

  /// Для тестов: экранная точка значка ограничения [id].
  @visibleForTesting
  Offset? debugGlyphSpot(int id) {
    for (final (c, at, _)
        in _renderer?.glyphSpots() ??
            const <(SkConstraint, Offset, String)>[]) {
      if (c.id == id) return at;
    }
    return null;
  }

  bool _tapGlyph(Vec2 at, bool additive) {
    if (c.tool == SketchTool.dimension || !c.sketchConstraintsOn) return false;
    final size = context.size;
    final id = size == null
        ? null
        : _renderer?.glyphAt(_view.toScreen(at), size);
    if (id == null) return false;
    c.selectConstraint(id, additive: additive);
    return true;
  }

  /// Долгое нажатие. Инструмент выделения: по невыделенному объекту —
  /// добавить его к выделению; по выделенному или пустому месту — меню
  /// (операции для выделенного и красная «Снять выделение»).
  void _longPressAt(Offset local, Offset global, PointerDeviceKind k) {
    if (c.tool == SketchTool.select &&
        !c.projecting &&
        !c.measuring &&
        c.editTool == null) {
      final at = _view.toSketch(local);
      final size = context.size;
      final glyph = size == null ? null : _renderer?.glyphAt(local, size);
      final hits = c.session?.pick(at, _radiusMm(k)) ?? const <int>[];
      final onSelected =
          (glyph != null && c.selection.contains(glyph)) ||
          (glyph == null &&
              hits.isNotEmpty &&
              c.selection.contains(hits.first));
      if (onSelected) {
        HapticFeedback.mediumImpact();
        widget.onContextMenu?.call(global, glyph ?? hits.first);
        return;
      }
      final hit =
          _tapGlyph(at, true) ||
          c.tapSelect(at, _radiusMm(k), additive: true) != null;
      if (hit) {
        HapticFeedback.mediumImpact();
        setState(() {});
        return;
      }
    }
    _contextAt(local, global, k);
  }

  void _contextAt(Offset local, Offset global, PointerDeviceKind k) {
    final size = context.size;
    final glyph = size == null ? null : _renderer?.glyphAt(local, size);
    if (glyph != null) {
      if (!c.selection.contains(glyph)) c.selectConstraint(glyph);
      HapticFeedback.mediumImpact();
      widget.onContextMenu?.call(global, glyph);
      return;
    }
    final at = _view.toSketch(local);
    final hits = c.session?.pick(at, _radiusMm(k)) ?? const [];
    final hit = hits.isEmpty ? null : hits.first;
    if (hit != null && !c.selection.contains(hit))
      c.tapSelect(at, _radiusMm(k));
    HapticFeedback.mediumImpact();
    widget.onContextMenu?.call(global, hit);
  }

  // ------------------------------------------------------------------
  // Клавиатурный курсор
  // ------------------------------------------------------------------

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent)
      return KeyEventResult.ignored;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    final ctrl =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    if (ctrl) return KeyEventResult.ignored;
    final step = gridStep * (shift ? 10 : 1);
    Vec2? d;
    switch (e.logicalKey) {
      case LogicalKeyboardKey.arrowLeft:
        d = Vec2(-step, 0);
      case LogicalKeyboardKey.arrowRight:
        d = Vec2(step, 0);
      case LogicalKeyboardKey.arrowUp:
        d = Vec2(0, step);
      case LogicalKeyboardKey.arrowDown:
        d = Vec2(0, -step);
      case LogicalKeyboardKey.enter:
      case LogicalKeyboardKey.numpadEnter:
        if (c.tool == SketchTool.spline &&
            c.placed.length >= 2 &&
            _kbCursor == null) {
          c.finishSpline();
          return KeyEventResult.handled;
        }
        final at = _kbCursor ?? Vec2.zero;
        final r = 12 / _view.scale;
        if (_isDrawingTool()) {
          c.place(at, r, gridStep: gridStep);
        } else {
          c.tapSelect(at, r, additive: shift);
        }
        return KeyEventResult.handled;
      default:
        return KeyEventResult.ignored;
    }
    final base =
        _kbCursor ?? _snapToGrid(_view.toSketch(_size.center(Offset.zero)));
    final next = base + d;
    setState(() => _kbCursor = next);
    c.pointerMove(next, 1e-6, gridStep: null);
    // курсор у края — сдвинуть вид
    final s = _view.toScreen(next);
    const m = 48.0;
    var pan = Offset.zero;
    if (s.dx < m) pan += Offset(m - s.dx, 0);
    if (s.dx > _size.width - m) pan += Offset(_size.width - m - s.dx, 0);
    if (s.dy < m) pan += Offset(0, m - s.dy);
    if (s.dy > _size.height - m) pan += Offset(0, _size.height - m - s.dy);
    if (pan != Offset.zero) _view = _view.pan(pan);
    return KeyEventResult.handled;
  }

  Vec2 _snapToGrid(Vec2 v) => Vec2(
    (v.x / gridStep).roundToDouble() * gridStep,
    (v.y / gridStep).roundToDouble() * gridStep,
  );

  // ------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, cons) {
        final size = cons.biggest;
        final first = _size.isEmpty;
        _size = size;
        if (first || widget.view.value == null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && widget.view.value == null) fitAll();
          });
        }
        return Focus(
          focusNode: _focus,
          onKeyEvent: _onKey,
          onFocusChange: (f) {
            if (!f) setState(() => _kbCursor = null);
          },
          child: Semantics(
            label: _summary(),
            child: MouseRegion(
              cursor: _isDrawingTool()
                  ? SystemMouseCursors.precise
                  : SystemMouseCursors.basic,
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: _onDown,
                onPointerMove: _onMove,
                onPointerUp: _onUp,
                onPointerCancel: _onCancel,
                onPointerHover: _onHover,
                onPointerSignal: _onSignal,
                onPointerPanZoomUpdate: _onPanZoomUpdate,
                child: ValueListenableBuilder<ViewTransform?>(
                  valueListenable: widget.view,
                  builder: (context, view, _) => ListenableBuilder(
                    listenable: c,
                    builder: (context, _) =>
                        _layers(view ?? const ViewTransform()),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  String _summary() {
    final s = c.sketch;
    final lines = s.entities.where((e) => e.type == SkEntityType.line).length;
    final circles = s.entities
        .where((e) => e.type == SkEntityType.circle)
        .length;
    final arcs = s.entities.where((e) => e.type == SkEntityType.arc).length;
    final state = s.dof == 0 ? 'определён' : 'свободно ${s.dof}';
    return 'Чертёж: отрезков $lines, окружностей $circles, дуг $arcs, $state';
  }

  Widget _layers(ViewTransform view) {
    final colors = BlueprintColors.forBrightness(Theme.of(context).brightness);
    final renderer = BlueprintRenderer(
      snapshot: c.sketch,
      dimensions: c.dimensionTexts,
      view: view,
      style: BlueprintStyle.screen(colors: colors, lightMode: widget.lightMode),
      layers: BlueprintLayers(
        construction: true,
        glyphs: switch (c.glyphs) {
          GlyphVisibility.all => GlyphMode.all,
          GlyphVisibility.selected => GlyphMode.selected,
          GlyphVisibility.hidden => GlyphMode.none,
        },
      ),
      selection: c.selection,
      linked: c.linkedToSelection,
      conflicting: c.conflicting,
      highlightProfiles: [
        if (c.measuring && c.measureRegion != null)
          ...c.profiles.where((p) => p.id == c.measureRegion),
      ],
      refs: c.visibleRefs,
      images: c.sheetImages,
    );
    _renderer = renderer;
    final cursor = _kbCursor;
    return Stack(
      clipBehavior: Clip.hardEdge,
      children: [
        // статичный слой: сетка и геометрия
        Positioned.fill(
          child: RepaintBoundary(
            child: CustomPaint(
              painter: _StaticPainter(
                renderer,
                c.sketch.revision,
                c.selection.length,
              ),
            ),
          ),
        ),
        // динамический слой: то, что тянут, привязки, рамка, курсор
        Positioned.fill(
          child: RepaintBoundary(
            child: CustomPaint(
              painter: _DynamicPainter(
                view: view,
                tool: c.tool,
                placed: List.of(c.placed),
                chainStart: c.chainPoint == null
                    ? null
                    : c.sketch.entity(c.chainPoint!)?.p0,
                cursor: c.cursor,
                snap: c.snap,
                construction: c.construction,
                marquee: _marqueeA != null && _marqueeB != null
                    ? Rect.fromPoints(_marqueeA!, _marqueeB!)
                    : null,
                marqueeWindow:
                    _marqueeB != null &&
                    _marqueeA != null &&
                    _marqueeB!.dx >= _marqueeA!.dx,
                kbCursor: cursor == null ? null : view.toScreen(cursor),
                polySides: c.polygonSides,
                polyInscribed: c.polygonInscribed,
                arcCw: c.arcCw,
                measureSegment: c.sketchMeasure?.segment,
              ),
            ),
          ),
        ),
        if (c.arrayHandles.isNotEmpty)
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: _ArrayHandlesPainter(view, c.arrayHandles, _arrH?.id),
              ),
            ),
          ),
        if (c.showDimensionFields) ..._liveReadouts(view),
        if (_loupeAt != null && !widget.lightMode) _loupe(_loupeAt!),
      ],
    );
  }

  /// Поля размеров на лету рядом с курсором.
  List<Widget> _liveReadouts(ViewTransform view) {
    final cur = c.cursor;
    if (cur == null) return const [];
    final start = c.placed.isNotEmpty
        ? c.placed.first
        : (c.tool == SketchTool.line && c.chainPoint != null)
        ? c.sketch.entity(c.chainPoint!)?.p0
        : null;
    if (start == null) return const [];
    final end = c.snap.isNone && c.snap.at == Vec2.zero ? cur : c.snap.at;
    final d = end - start;
    String n(double v) =>
        (v.abs() * 100).round() / 100 ==
            ((v.abs() * 100).round() / 100).roundToDouble()
        ? v.abs().toStringAsFixed(0)
        : ((v.abs() * 100).round() / 100).toString();
    final List<String> chips = switch (c.tool) {
      SketchTool.line => [
        '${n(d.length)} мм',
        '${n(math.atan2(d.y, d.x) * 180 / math.pi)}°',
      ],
      SketchTool.rect2pt => ['${n(d.x)} × ${n(d.y)} мм'],
      SketchTool.rectCenter => ['${n(d.x * 2)} × ${n(d.y * 2)} мм'],
      SketchTool.circleCenter => ['⌀ ${n(d.length * 2)} мм'],
      SketchTool.circle2pt => ['⌀ ${n(d.length)} мм'],
      _ => [],
    };
    if (chips.isEmpty) return const [];
    final at = view.toScreen(end) + const Offset(18, 18);
    return [
      Positioned(
        left: math.min(at.dx, _size.width - 200),
        top: math.min(at.dy, _size.height - 48),
        child: GlassScope.overlay(
          context,
          GlassPalette.of(context).blueprintOverlay(),
          Builder(
            builder: (context) {
              final p = GlassScope.paletteOf(context);
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final t in chips)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: p.solidFill,
                          borderRadius: BorderRadius.circular(Dims.fieldRadius),
                          border: Border.all(color: p.glassBorder),
                        ),
                        child: Text(
                          t,
                          style: TextStyle(
                            fontFamily: kMonoFont,
                            fontFamilyFallback: kMonoFallback,
                            fontSize: 13,
                            color: p.text,
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    ];
  }

  /// Лупа 96 dp над пальцем: увеличение 2×, перекрестие (берёт кусок уже
  /// готового кадра).
  Widget _loupe(Offset at) {
    const d = 96.0;
    final pos = at - const Offset(d / 2, d + 56);
    return Positioned(
      left: pos.dx,
      top: math.max(4, pos.dy),
      child: IgnorePointer(
        child: RawMagnifier(
          size: const Size(d, d),
          magnificationScale: 2,
          focalPointOffset: Offset(0, at.dy - math.max(4, pos.dy) - d / 2),
          decoration: const MagnifierDecoration(
            shape: CircleBorder(
              side: BorderSide(color: Colors.white, width: 2),
            ),
            shadows: [BoxShadow(color: Color(0x66000000), blurRadius: 12)],
          ),
          child: const Center(
            child: BsIconView(StdIcons.add, size: 22, color: BlueprintColors.snap),
          ),
        ),
      ),
    );
  }
}

class _StaticPainter extends CustomPainter {
  _StaticPainter(this.r, this.rev, this.sel);
  final BlueprintRenderer r;
  final int rev;
  final int sel;

  @override
  void paint(Canvas canvas, Size size) => r.paint(canvas, size);

  @override
  bool shouldRepaint(_StaticPainter o) =>
      o.rev != rev ||
      o.r.view != r.view ||
      o.sel != sel ||
      !identical(o.r.snapshot, r.snapshot) ||
      !identical(o.r.refs, r.refs) ||
      !listEquals(o.r.images, r.images) ||
      o.r.selection.length != r.selection.length ||
      o.r.conflicting != r.conflicting ||
      o.r.layers.glyphs != r.layers.glyphs ||
      o.r.style.colors != r.style.colors ||
      o.r.style.lightMode != r.style.lightMode;
}

class _DynamicPainter extends CustomPainter {
  _DynamicPainter({
    required this.view,
    required this.tool,
    required this.placed,
    required this.chainStart,
    required this.cursor,
    required this.snap,
    required this.construction,
    required this.marquee,
    required this.marqueeWindow,
    required this.kbCursor,
    this.polySides = 6,
    this.polyInscribed = true,
    this.arcCw = false,
    this.measureSegment,
  });
  final (Vec2, Vec2)? measureSegment;
  final bool arcCw;
  final int polySides;
  final bool polyInscribed;
  final ViewTransform view;
  final SketchTool tool;
  final List<Vec2> placed;
  final Vec2? chainStart;
  final Vec2? cursor;
  final Snap snap;
  final bool construction;
  final Rect? marquee;
  final bool marqueeWindow;
  final Offset? kbCursor;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = BlueprintColors.preview
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;

    // измеряемый отрезок: пунктир между ближайшими точками
    final ms = measureSegment;
    if (ms != null) {
      final a = view.toScreen(ms.$1), b = view.toScreen(ms.$2);
      final mp = Paint()
        ..color = BlueprintColors.snap
        ..strokeWidth = 1.6
        ..style = PaintingStyle.stroke;
      if ((a - b).distance > 0.5) {
        canvas.drawPath(
          BlueprintRenderer.dashPath(
            Path()
              ..moveTo(a.dx, a.dy)
              ..lineTo(b.dx, b.dy),
            6,
            4,
          ),
          mp,
        );
      }
      for (final o in [a, b]) {
        canvas.drawCircle(o, 3.5, Paint()..color = BlueprintColors.snap);
      }
    }

    // предпросмотр фигуры
    final cur = cursor;
    final end = cur == null
        ? null
        : (snap.isNone && snap.at == Vec2.zero ? cur : snap.at);
    final pts = [
      if (tool == SketchTool.line && placed.isEmpty && chainStart != null)
        chainStart!,
      ...placed,
      ?end,
    ];
    final path = _preview(pts);
    if (path != null) {
      canvas.drawPath(
        construction ? BlueprintRenderer.dashPath(path, 8, 6) : path,
        paint,
      );
    }
    for (final p in placed) {
      canvas.drawCircle(
        view.toScreen(p),
        3.5,
        Paint()..color = BlueprintColors.snap,
      );
    }

    // значок привязки
    if (end != null && !(snap.isNone && snap.at == Vec2.zero)) {
      final o = view.toScreen(snap.at);
      final sp = Paint()
        ..color = BlueprintColors.snap
        ..strokeWidth = 1.6
        ..style = PaintingStyle.stroke;
      switch (snap.kind) {
        case SnapKind.point:
        case SnapKind.origin:
          canvas.drawRect(
            Rect.fromCenter(center: o, width: 12, height: 12),
            sp,
          );
        case SnapKind.center:
          canvas.drawCircle(o, 7, sp);
        case SnapKind.midpoint:
          canvas.drawPath(
            Path()
              ..moveTo(o.dx, o.dy - 7)
              ..lineTo(o.dx + 7, o.dy + 6)
              ..lineTo(o.dx - 7, o.dy + 6)
              ..close(),
            sp,
          );
        case SnapKind.horizontal:
        case SnapKind.vertical:
          final s0 = view.toScreen(
            placed.isNotEmpty ? placed.last : chainStart ?? snap.at,
          );
          canvas.drawLine(s0, o, sp..strokeWidth = 1);
          canvas.drawCircle(o, 3, Paint()..color = BlueprintColors.snap);
        case SnapKind.none:
          // сетка
          canvas.drawCircle(
            o,
            3,
            Paint()..color = BlueprintColors.snap.withValues(alpha: 0.7),
          );
        default:
          canvas.drawCircle(o, 5, sp);
      }
    }

    if (marquee != null) {
      final r = marquee!;
      canvas.drawRect(r, Paint()..color = Colors.white.withValues(alpha: 0.10));
      final border = Path()..addRect(r);
      canvas.drawPath(
        marqueeWindow ? border : BlueprintRenderer.dashPath(border, 6, 4),
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1,
      );
    }

    if (kbCursor != null) {
      final o = kbCursor!;
      final p = Paint()
        ..color = BlueprintColors.snap
        ..strokeWidth = 1.5;
      canvas.drawLine(o - const Offset(14, 0), o + const Offset(14, 0), p);
      canvas.drawLine(o - const Offset(0, 14), o + const Offset(0, 14), p);
      canvas.drawCircle(o, 6, p..style = PaintingStyle.stroke);
    }
  }

  Path? _preview(List<Vec2> p) {
    Offset s(Vec2 v) => view.toScreen(v);
    if (p.length < 2) return null;
    final path = Path();
    switch (tool) {
      case SketchTool.line:
        path
          ..moveTo(s(p[0]).dx, s(p[0]).dy)
          ..lineTo(s(p[1]).dx, s(p[1]).dy);
      case SketchTool.lineMid:
        final a = p[0] * 2 - p[1];
        path
          ..moveTo(s(a).dx, s(a).dy)
          ..lineTo(s(p[1]).dx, s(p[1]).dy);
      case SketchTool.rect2pt:
        path.addRect(Rect.fromPoints(s(p[0]), s(p[1])));
      case SketchTool.rectCenter:
        final a = p[0] * 2 - p[1];
        path.addRect(Rect.fromPoints(s(a), s(p[1])));
      case SketchTool.rect3pt:
        if (p.length == 2) {
          path
            ..moveTo(s(p[0]).dx, s(p[0]).dy)
            ..lineTo(s(p[1]).dx, s(p[1]).dy);
        } else {
          final ab = p[1] - p[0];
          final l = ab.length == 0 ? 1.0 : ab.length;
          final n = Vec2(-ab.y / l, ab.x / l);
          final w = (p[2].x - p[0].x) * n.x + (p[2].y - p[0].y) * n.y;
          final c = p[1] + n * w, d = p[0] + n * w;
          path.addPolygon([s(p[0]), s(p[1]), s(c), s(d)], true);
        }
      case SketchTool.circleCenter:
        path.addOval(
          Rect.fromCircle(
            center: s(p[0]),
            radius: p[0].distanceTo(p[1]) * view.scale,
          ),
        );
      case SketchTool.circle2pt:
        final c = (p[0] + p[1]) * 0.5;
        path.addOval(
          Rect.fromCircle(
            center: s(c),
            radius: p[0].distanceTo(p[1]) / 2 * view.scale,
          ),
        );
      case SketchTool.circle3pt:
      case SketchTool.arc3pt:
        if (p.length == 2) {
          path
            ..moveTo(s(p[0]).dx, s(p[0]).dy)
            ..lineTo(s(p[1]).dx, s(p[1]).dy);
        } else {
          final a = p[0],
              b = tool == SketchTool.arc3pt ? p[2] : p[1],
              cc = tool == SketchTool.arc3pt ? p[1] : p[2];
          final d =
              2 *
              (a.x * (b.y - cc.y) + b.x * (cc.y - a.y) + cc.x * (a.y - b.y));
          if (d.abs() < 1e-9) return null;
          double sq(Vec2 v) => v.x * v.x + v.y * v.y;
          final center = Vec2(
            (sq(a) * (b.y - cc.y) +
                    sq(b) * (cc.y - a.y) +
                    sq(cc) * (a.y - b.y)) /
                d,
            (sq(a) * (cc.x - b.x) +
                    sq(b) * (a.x - cc.x) +
                    sq(cc) * (b.x - a.x)) /
                d,
          );
          final r = center.distanceTo(a) * view.scale;
          if (tool == SketchTool.circle3pt) {
            path.addOval(Rect.fromCircle(center: s(center), radius: r));
          } else {
            double ang(Vec2 v) => math.atan2(v.y - center.y, v.x - center.x);
            double norm(double v) =>
                (v % (2 * math.pi) + 2 * math.pi) % (2 * math.pi);
            var a0 = ang(a), a1 = ang(cc);
            final am = ang(b);
            if (norm(am - a0) > norm(a1 - a0)) {
              final t = a0;
              a0 = a1;
              a1 = t;
            }
            path.addArc(
              Rect.fromCircle(center: s(center), radius: r),
              -a0,
              -norm(a1 - a0),
            );
          }
        }
      case SketchTool.arcCenter:
        final r = p[0].distanceTo(p[1]) * view.scale;
        if (p.length == 2) {
          path
            ..moveTo(s(p[0]).dx, s(p[0]).dy)
            ..lineTo(s(p[1]).dx, s(p[1]).dy);
        } else {
          final a0 = math.atan2(p[1].y - p[0].y, p[1].x - p[0].x);
          final a1 = math.atan2(p[2].y - p[0].y, p[2].x - p[0].x);
          var sw = a1 - a0;
          if (sw <= 0) sw += 2 * math.pi;
          if (arcCw) sw -= 2 * math.pi;
          path.addArc(Rect.fromCircle(center: s(p[0]), radius: r), -a0, -sw);
        }
      case SketchTool.ellipse:
        if (p.length == 2) {
          final r = (p[1] - p[0]).length * view.scale;
          path
            ..moveTo(s(p[0]).dx, s(p[0]).dy)
            ..lineTo(s(p[1]).dx, s(p[1]).dy)
            ..addOval(Rect.fromCircle(center: s(p[0]), radius: r));
        } else {
          final u = p[1] - p[0];
          final a = u.length == 0 ? 1.0 : u.length;
          final b =
              ((p[2].x - p[0].x) * -u.y + (p[2].y - p[0].y) * u.x).abs() / a;
          final rot = math.atan2(u.y, u.x);
          for (var k = 0; k <= 64; k++) {
            final t = 2 * math.pi * k / 64;
            final x = a * math.cos(t), y = b * math.sin(t);
            final q = s(
              Vec2(
                p[0].x + x * math.cos(rot) - y * math.sin(rot),
                p[0].y + x * math.sin(rot) + y * math.cos(rot),
              ),
            );
            k == 0 ? path.moveTo(q.dx, q.dy) : path.lineTo(q.dx, q.dy);
          }
        }
      case SketchTool.conic:
        if (p.length == 2) {
          path
            ..moveTo(s(p[0]).dx, s(p[0]).dy)
            ..lineTo(s(p[1]).dx, s(p[1]).dy);
        } else {
          // парабола (rho 0,5) — квадратичная кривая Безье с вершиной
          path
            ..moveTo(s(p[0]).dx, s(p[0]).dy)
            ..quadraticBezierTo(s(p[2]).dx, s(p[2]).dy, s(p[1]).dx, s(p[1]).dy);
        }
      case SketchTool.spline:
        // ломаная через точки — сплайн построит ядро
        for (final (i, v) in p.indexed) {
          i == 0
              ? path.moveTo(s(v).dx, s(v).dy)
              : path.lineTo(s(v).dx, s(v).dy);
        }
      case SketchTool.polygon:
        final n = polySides;
        final d = p[1] - p[0];
        final a0 = math.atan2(d.y, d.x);
        final r = polyInscribed ? d.length : d.length / math.cos(math.pi / n);
        final st = polyInscribed ? a0 : a0 - math.pi / n;
        path.addPolygon([
          for (var k = 0; k < n; k++)
            s(
              Vec2(
                p[0].x + r * math.cos(st + 2 * math.pi * k / n),
                p[0].y + r * math.sin(st + 2 * math.pi * k / n),
              ),
            ),
        ], true);
      case SketchTool.slot:
        if (p.length == 2) {
          path
            ..moveTo(s(p[0]).dx, s(p[0]).dy)
            ..lineTo(s(p[1]).dx, s(p[1]).dy);
        } else {
          final h = EditorController.slotWidth(p[0], p[1], p[2]);
          final d = p[1] - p[0];
          final l = d.length == 0 ? 1.0 : d.length;
          final ang = math.atan2(d.y, d.x);
          final nrm = Vec2(-d.y / l * h, d.x / l * h);
          final rr = h * view.scale;
          path
            ..moveTo(s(p[0] - nrm).dx, s(p[0] - nrm).dy)
            ..lineTo(s(p[1] - nrm).dx, s(p[1] - nrm).dy)
            ..arcTo(
              Rect.fromCircle(center: s(p[1]), radius: rr),
              -(ang - math.pi / 2),
              -math.pi,
              false,
            )
            ..lineTo(s(p[0] + nrm).dx, s(p[0] + nrm).dy)
            ..arcTo(
              Rect.fromCircle(center: s(p[0]), radius: rr),
              -(ang + math.pi / 2),
              -math.pi,
              false,
            );
        }
      case SketchTool.arcSlot:
        final r = p[0].distanceTo(p[1]);
        if (p.length == 2) {
          path
            ..moveTo(s(p[0]).dx, s(p[0]).dy)
            ..lineTo(s(p[1]).dx, s(p[1]).dy);
        } else {
          final a0 = math.atan2(p[1].y - p[0].y, p[1].x - p[0].x);
          final a1 = math.atan2(p[2].y - p[0].y, p[2].x - p[0].x);
          var sw = a1 - a0;
          if (sw <= 0) sw += 2 * math.pi;
          if (arcCw) sw -= 2 * math.pi;
          final h = p.length > 3 ? (p[0].distanceTo(p[3]) - r).abs() : 0.0;
          for (final rr in h > 0 ? [r - h, r + h] : [r]) {
            path.addArc(
              Rect.fromCircle(center: s(p[0]), radius: rr * view.scale),
              -a0,
              -sw,
            );
          }
        }
      default:
        return null;
    }
    return path;
  }

  @override
  bool shouldRepaint(_DynamicPainter o) => true;
}

/// Голубые стрелки массива (#69a3ff со свечением), как у операций.
class _ArrayHandlesPainter extends CustomPainter {
  _ArrayHandlesPainter(this.view, this.handles, this.active);
  final ViewTransform view;
  final List<ArrayHandle> handles;
  final String? active;

  static const _col = Color(0xFF69A3FF);

  @override
  void paint(Canvas canvas, Size size) {
    for (final h in handles) {
      final on = h.id == active;
      final a = view.toScreen(h.origin);
      final b = view.toScreen(
        Vec2(h.origin.x + h.dir.x * h.value, h.origin.y + h.dir.y * h.value),
      );
      var d = b - a;
      if (d.distance < 1e-6) d = Offset(h.dir.x, -h.dir.y);
      final u = d / d.distance;
      final n = Offset(-u.dy, u.dx);
      final head = Path()
        ..moveTo((b + u * 22).dx, (b + u * 22).dy)
        ..lineTo((b + u * 8 + n * 8).dx, (b + u * 8 + n * 8).dy)
        ..lineTo((b + u * 8 - n * 8).dx, (b + u * 8 - n * 8).dy)
        ..close();
      final glow = Paint()
        ..color = _col.withValues(alpha: on ? 0.75 : 0.55)
        ..strokeWidth = on ? 10 : 8
        ..strokeCap = StrokeCap.round
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6);
      canvas.drawLine(a, b, glow);
      canvas.drawPath(
        head,
        Paint()
          ..color = _col.withValues(alpha: 0.6)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
      );
      canvas.drawLine(
        a,
        b,
        Paint()
          ..color = _col
          ..strokeWidth = on ? 3.5 : 2.5
          ..strokeCap = StrokeCap.round,
      );
      canvas.drawPath(head, Paint()..color = _col);
      canvas.drawCircle(b, on ? 8 : 6.5, Paint()..color = Colors.white);
      canvas.drawCircle(
        b,
        on ? 8 : 6.5,
        Paint()
          ..color = _col
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5,
      );
    }
  }

  @override
  bool shouldRepaint(_ArrayHandlesPainter o) =>
      o.view != view || o.handles != handles || o.active != active;
}
