import 'package:bluesketch/canvas/sketch_canvas.dart';
import 'package:bluesketch/core/core_api.dart';
import 'package:bluesketch/core/mock_core.dart';
import 'package:bluesketch/drawing/drawing_screen.dart';
import 'package:bluesketch/editor/editor_screen.dart';
import 'package:bluesketch/model/model_view.dart';
import 'package:bluesketch/state/app_settings.dart';
import 'package:bluesketch/state/editor_controller.dart';
import 'package:bluesketch/theme/app_theme.dart';
import 'package:bluesketch/theme/palette.dart';
import 'package:bluesketch/widgets/glass.dart';
import 'package:bluesketch/canvas/sketch_topology.dart';
import 'package:bluesketch/editor/panels.dart';
import 'package:bluesketch/editor/timeline.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind, HitTestResult;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:bluesketch/drawing/drawing_sheet.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;

import 'dart:ui' show DisplayFeature, DisplayFeatureType, DisplayFeatureState;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Finder button(String prefix) => find.byWidgetPredicate(
  (w) => w is GlassButton && w.tooltip.startsWith(prefix),
);

Widget host(
  EditorController c,
  AppSettings s, {
  Brightness b = Brightness.light,
}) {
  final p = b == Brightness.light ? GlassPalette.light : GlassPalette.dark;
  return MaterialApp(
    theme: buildTheme(p),
    home: GlassScope(
      palette: p,
      child: EditorScreen(
        controller: c,
        settings: s,
        onClose: () {},
        onExport: (_) {},
      ),
    ),
  );
}

EditorController newEditor() {
  final core = MockCore();
  final doc = core.newDocument(name: 'Тест');
  return EditorController(core: core, doc: doc, path: '/t.bsk')
    ..startFirstSketch();
}

/// Матрица гайда 5.5 (обычное и маленькое разрешение).
const sizes = <String, Size>{
  '16:10': Size(1280, 800),
  '16:10 small': Size(1024, 640),
  '2:1': Size(1600, 800),
  '2:1 small': Size(1280, 640),
  '1:2': Size(400, 800),
  '1:2 small': Size(360, 720),
  '3:4': Size(768, 1024),
  '3:4 small': Size(640, 853),
  '1:1': Size(800, 800),
  '4:3': Size(1024, 768),
  'narrow 320': Size(320, 640),
};

void main() {
  // листы в тестах — по ГОСТ, как до выбора стандарта
  DrawingOptions.localeOverride = const Locale('ru');
  for (final e in sizes.entries) {
    for (final mode in EditorMode.values) {
      testWidgets('раскладка ${e.key} ${mode.name}: без overflow', (t) async {
        t.view.physicalSize = e.value;
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final c = newEditor();
        final s = AppSettings.memory();
        if (mode == EditorMode.model) {
          c.session!.addRect(const Vec2(0, 0), const Vec2(40, 20));
          c.acceptSketch(autoExtrude: true);
        }
        await t.pumpWidget(host(c, s));
        await t.pumpAndSettle(const Duration(milliseconds: 100));
        // холст на всё окно
        final canvas = find.byType(
          mode == EditorMode.sketch ? SketchCanvas : ModelView,
        );
        expect(canvas, findsOneWidget);
        expect(t.getSize(canvas), e.value);
        c.dispose();
      });
    }
  }

  testWidgets(
    'телефон: раскрытый таймлайн не наезжает на нижнюю полосу, маркер тянется плавно',
    (t) async {
      t.view.physicalSize = const Size(400, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final c = newEditor();
      final s = AppSettings.memory();
      c.session!.addRect(const Vec2(0, 0), const Vec2(40, 20));
      c.acceptSketch(autoExtrude: true);
      c.commitOperation();
      await t.pumpWidget(host(c, s));
      await t.pumpAndSettle();
      // раскрыть полоску таймлайна
      await t.tap(find.byType(TimelineBar));
      await t.pumpAndSettle();
      final tl = t.getRect(find.byType(TimelineBar));
      final strip = t.getRect(find.byType(AdaptivePanel));
      expect(
        tl.top,
        greaterThanOrEqualTo(strip.bottom),
        reason: 'таймлайн $tl, полоса $strip',
      );
      // маркер: тянем влево — откат на первую операцию, модель — по отпусканию
      final n = c.timeline.features.length;
      expect(c.timeline.effectiveRollback, n - 1);
      await t.drag(
        find.byKey(const ValueKey('rollback-marker')),
        const Offset(-300, 0),
      );
      await t.pumpAndSettle();
      expect(c.timeline.effectiveRollback, 0);
      c.dispose();
    },
  );

  testWidgets(
    'телефон: шапка у края без фона, вырез камеры обходится, фильтры выделения влезают',
    (t) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      t.view.physicalSize = const Size(360, 780);
      t.view.devicePixelRatio = 1;
      t.view.padding = const FakeViewPadding(top: 30);
      t.view.displayFeatures = const [
        DisplayFeature(
          bounds: Rect.fromLTWH(20, 4, 24, 24),
          type: DisplayFeatureType.cutout,
          state: DisplayFeatureState.unknown,
        ),
      ];
      addTearDown(() {
        t.view.reset();
        debugDefaultTargetPlatformOverride = null;
      });
      final c = newEditor();
      final s = AppSettings.memory();
      c.session!.addRect(const Vec2(0, 0), const Vec2(40, 20));
      c.acceptSketch(autoExtrude: true);
      c.commitOperation();
      await t.pumpWidget(host(c, s));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull, reason: 'без переполнений');
      final header = t.getRect(find.byType(EditorHeader));
      expect(header.top, lessThan(10), reason: 'шапка поднята к краю');
      expect(
        header.left,
        greaterThanOrEqualTo(48),
        reason: 'кнопки правее выреза камеры',
      );
      final bar = find.byType(SelectionFilterBar);
      if (bar.evaluate().isNotEmpty) {
        expect(t.getRect(bar).right, lessThanOrEqualTo(360));
      }
      // окно операции снизу: кнопки видов не заходят на него
      c.editFeature(c.timeline.features.last);
      await t.pumpAndSettle();
      final panel = t.getRect(find.byType(OperationPanel));
      final views = t.getRect(find.byType(ViewCubeButtons));
      expect(
        views.bottom,
        lessThanOrEqualTo(panel.top),
        reason: 'виды $views, окно $panel',
      );
      expect(t.takeException(), isNull);
      c.dispose();
    },
  );

  testWidgets('рисование прямоугольника касаниями и переход в модель', (
    t,
  ) async {
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final c = newEditor();
    final s = AppSettings.memory();
    await t.pumpWidget(host(c, s));
    await t.pumpAndSettle();
    c.setTool(SketchTool.rect2pt);
    final canvas = find.byType(SketchCanvas);
    final center = t.getCenter(canvas);
    await t.tapAt(center - const Offset(100, 60));
    await t.pump(const Duration(milliseconds: 400));
    await t.tapAt(center + const Offset(120, 80));
    await t.pumpAndSettle();
    expect(c.sketch.curves.length, 4);
    expect(c.profiles, hasLength(1));
    await t.tap(button('Принять чертёж').first);
    await t.pumpAndSettle();
    expect(c.mode, EditorMode.model);
    expect(
      c.operation,
      isNotNull,
      reason: 'автозапуск выдавливания на первом чертеже',
    );
    await t.tap(button('Готово').first);
    await t.pumpAndSettle();
    expect(c.timeline.features.last.type, FeatureType.extrude);
    expect(c.bodyCount, 1);
    c.dispose();
  });

  testWidgets('пустое место дока пропускает касание к чертежу', (t) async {
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final c = newEditor();
    c.setTool(SketchTool.select);
    await t.pumpWidget(host(c, AppSettings.memory()));
    await t.pumpAndSettle();
    final dock = t.getRect(find.byType(Dock));
    final canvas = t.renderObject(find.byType(SketchCanvas));
    bool reachesCanvas(Offset at) {
      final r = HitTestResult();
      t.binding.hitTestInView(r, at, t.view.viewId);
      return r.path.any((e) => e.target == canvas);
    }

    // выбранный инструмент раскрыт — док широкий, слева от узких кнопок пусто
    expect(dock.width, greaterThan(120));
    final narrow = find
        .descendant(of: find.byType(Dock), matching: find.byType(GlassButton))
        .evaluate()
        .map((e) => t.getRect(find.byWidget(e.widget)))
        .where((r) => r.width < 80)
        .first;
    expect(
      reachesCanvas(Offset(dock.left + 8, narrow.center.dy)),
      isTrue,
      reason: 'пусто — чертёж',
    );
    expect(reachesCanvas(narrow.center), isFalse, reason: 'кнопка — кнопка');
    await t.pumpWidget(const SizedBox());
    c.dispose();
  });

  test('после фигуры — выделение; фильтры размеров и ограничений', () {
    final c = newEditor();
    c.setTool(SketchTool.rect2pt);
    c.place(const Vec2(0, 0), 0.5);
    c.place(const Vec2(20, 10), 0.5);
    expect(
      c.tool,
      SketchTool.select,
      reason: 'прямоугольник построен — назад к выделению',
    );
    expect(c.lastTool, SketchTool.rect2pt, reason: 'пробел повторит');
    // один отрезок — тоже назад к выделению, без продолжения цепочки
    c.setTool(SketchTool.line);
    c.place(const Vec2(40, 0), 0.5);
    c.place(const Vec2(50, 0), 0.5);
    expect(c.tool, SketchTool.select, reason: 'отрезок построен');
    expect(c.chainPoint, isNull);
    expect(c.lastTool, SketchTool.line);
    final bottom = c.sketch.curves.first;
    final d = c.session!.addDimension(SkConstraintType.distance, [
      bottom.id,
    ], label: const Vec2(10, -5));
    c.escape();
    c.setTool(SketchTool.select);
    // только размеры: рамка берёт подпись, касание по линии — ничего
    c.toggleSketchLines();
    c.toggleSketchPoints();
    c.toggleSketchConstraints();
    expect(c.selectFilter, SelectFilter.dimensions);
    c.selectRect(const Vec2(-5, -8), const Vec2(25, 15));
    expect(c.selection, {d});
    c.selection.clear();
    expect(c.tapSelect(const Vec2(10, 10), 0.5), isNull);
  });

  test('«Размер» при двух выбранных объектах сразу открывает ввод', () {
    final c = newEditor();
    final s = c.session!;
    final a = s.addLine(const Vec2(0, 0), const Vec2(20, 0));
    final b = s.addLine(const Vec2(0, 10), const Vec2(20, 10));
    final k = s.addLine(const Vec2(30, 0), const Vec2(40, 10));
    c.setTool(SketchTool.select);
    // две параллельные линии и значок ограничения — расстояние
    final con = s.addConstraint(SkConstraintType.parallel, [a, b]);
    c.selection.addAll([a, b, con]);
    c.setTool(SketchTool.dimension);
    final d1 = c.editingDimension;
    expect(d1, isNotNull);
    expect(c.sketch.constraint(d1!)!.type, SkConstraintType.distance);
    expect(c.selection, isEmpty);
    expect(c.tool, SketchTool.select);
    // две непараллельные — угол
    c.editingDimension = null;
    c.selection.addAll([a, k]);
    c.setTool(SketchTool.dimension);
    expect(
      c.sketch.constraint(c.editingDimension!)!.type,
      SkConstraintType.angle,
    );
  });

  test('выделение: весь путь, режимы рамки, замкнутые контуры', () {
    final c = newEditor();
    final s = c.session!;
    s.addRect(const Vec2(0, 0), const Vec2(10, 10));
    s.addLine(const Vec2(20, 0), const Vec2(30, 0));
    c.setTool(SketchTool.select);
    final rect = c.sketch.curves
        .where((e) => e.p0.x <= 10 && e.p1.x <= 10)
        .map((e) => e.id)
        .toSet();
    expect(rect, hasLength(4));
    final topo = SketchTopology.of(c.sketch);
    expect(topo.closed, rect, reason: 'отрезок в стороне — не контур');
    c.selectPath(const Vec2(5, 0), 1);
    expect(c.selection, rect);
    // рамка по всему: XOR снимает прямоугольник и добавляет отрезок (и точки)
    c.setSelectMode(SelectMode.xor);
    c.toggleSelectFilter(SelectFilter.vertices); // без точек
    c.selectRect(const Vec2(-5, -5), const Vec2(35, 15));
    expect(c.selection.intersection(rect), isEmpty);
    expect(c.selection, hasLength(1));
    // пересечение с рамкой только по прямоугольнику — пусто
    c.setSelectMode(SelectMode.intersect);
    c.selectRect(const Vec2(-5, -5), const Vec2(15, 15));
    expect(c.selection, isEmpty);
    // только «грани»: замкнутые контуры
    c.setSelectMode(SelectMode.replace);
    c.toggleSelectFilter(SelectFilter.edges);
    c.selectRect(const Vec2(-5, -5), const Vec2(35, 15));
    expect(c.selection, rect);
    c.clearSelection();
    expect(c.selection, isEmpty);
    c.dispose();
  });

  test('стандарт листа по языку', () {
    expect(
      DrawingStandard.forLocale(const Locale('ru', 'RU')),
      DrawingStandard.gost,
    );
    expect(
      DrawingStandard.forLocale(const Locale('en', 'US')),
      DrawingStandard.asme,
    );
    expect(
      DrawingStandard.forLocale(const Locale('en', 'GB')),
      DrawingStandard.iso,
    );
    expect(
      DrawingStandard.forLocale(const Locale('de', 'DE')),
      DrawingStandard.iso,
    );
    expect(
      DrawingOptions(standard: DrawingStandard.asme).format,
      SheetFormat.ansiB,
    );
    final o = DrawingOptions(standard: DrawingStandard.gost)..scale = 2.5;
    o.setStandard(DrawingStandard.iso);
    expect(o.scale, isNull, reason: '2,5:1 нет в ряду ISO 5455');
    expect(o.format, SheetFormat.a3);
  });

  test('переход в чертёж: камера смотрит по нормали плоскости', () {
    for (final (n, x, y) in const [
      ([0.0, 0.0, 1.0], [1.0, 0.0, 0.0], [0.0, 1.0, 0.0]),
      ([0.0, -1.0, 0.0], [1.0, 0.0, 0.0], [0.0, 0.0, 1.0]),
      ([1.0, 0.0, 0.0], [0.0, 1.0, 0.0], [0.0, 0.0, 1.0]),
    ]) {
      final cam = Camera.facing(n, x, const [5, 5, 5], 2);
      final c0 = cam.project(5, 5, 5, Offset.zero);
      expect(c0.$1, closeTo(0, 1e-9));
      expect(c0.$2, closeTo(0, 1e-9));
      // u = 3, v = 4 в координатах чертежа → (6, -8) на экране
      final w = [for (var i = 0; i < 3; i++) 5 + x[i] * 3 + y[i] * 4];
      final pr = cam.project(w[0], w[1], w[2], Offset.zero);
      expect(pr.$1, closeTo(6, 1e-9), reason: '$n');
      expect(pr.$2, closeTo(-8, 1e-9), reason: '$n');
    }
    final mid = Camera.lerp(
      const Camera(yaw: 3, scale: 1),
      const Camera(yaw: -3, scale: 4),
      0.5,
    );
    expect(mid.scale, closeTo(2, 1e-9));
    expect(mid.yaw.abs(), greaterThan(3)); // через ±π, не через 0
  });

  testWidgets('ось вращения: касание линии в 3D', (t) async {
    PickLine? got;
    final cam = ValueNotifier(Camera.iso);
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(GlassPalette.dark),
        home: GlassScope(
          palette: GlassPalette.dark,
          child: SizedBox(
            width: 400,
            height: 300,
            child: ModelView(
              scene: null,
              camera: cam,
              safeArea: (s) => Offset.zero & s,
              pickLines: const [
                PickLine(
                  'origin/x',
                  'Ось X',
                  [0, 0, 0],
                  [1, 0, 0],
                  infinite: true,
                ),
                PickLine('sketch:1/5', 'Отрезок', [0, 0, 20], [10, 0, 20]),
              ],
              onPickLine: (l) => got = l,
            ),
          ),
        ),
      ),
    );
    final c0 = t.getCenter(find.byType(ModelView));
    // далеко по оси X (бесконечная линия)
    final (x, y, _) = cam.value.project(-60, 0, 0, c0);
    await t.tapAt(Offset(x, y) + const Offset(2, 1));
    await t.pump(const Duration(milliseconds: 400));
    expect(got?.ref, 'origin/x');
    final (sx, sy, _) = cam.value.project(5, 0, 20, c0);
    await t.tapAt(Offset(sx, sy));
    await t.pump(const Duration(milliseconds: 400));
    expect(got?.ref, 'sketch:1/5');
  });

  testWidgets('уклон: кнопки в одну строку или только поле', (t) async {
    String? got;
    Widget box(double w) => MaterialApp(
      home: Scaffold(
        body: GlassScope(
          palette: GlassPalette.dark,
          child: Center(
            child: SizedBox(
              width: w,
              child: TaperInput(value: '0 deg', onChanged: (v) => got = v),
            ),
          ),
        ),
      ),
    );
    await t.pumpWidget(box(300));
    final ys = {
      for (final v in const ['-10°', '-5°', '0°', '5°', '10°'])
        t.getCenter(find.text(v).first).dy,
    };
    expect(ys, hasLength(1), reason: 'все пять в одной строке');
    expect(
      t.getTopLeft(find.byType(TextField)).dy,
      greaterThan(ys.first),
      reason: 'поле под кнопками',
    );
    expect(t.getSize(find.byType(TextField)).width, 300);
    await t.tap(find.text('5°').first);
    expect(got, '5 deg');
    await t.enterText(find.byType(TextField), '7°');
    expect(got, '7 deg');
    await t.pumpWidget(box(150));
    expect(find.text('-10°'), findsNothing, reason: 'мало места — только поле');
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('выбор отрезка: без повторяющихся кнопок (одна «Размер»)', (
    t,
  ) async {
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final c = newEditor();
    final s = AppSettings.memory();
    c.session!.addLine(const Vec2(0, 0), const Vec2(10, 3));
    c.session!.addLine(const Vec2(0, 5), const Vec2(10, 9));
    c.tapSelect(const Vec2(5, 1.5), 1);
    c.tapSelect(const Vec2(5, 7), 1, additive: true);
    expect(c.selection, hasLength(2));
    await t.pumpWidget(host(c, s, b: Brightness.dark));
    await t.pumpAndSettle();
    expect(
      c.applicable.where((x) => x.isDimension),
      isNotEmpty,
      reason: 'ядро предлагает размеры',
    );
    final dock = [
      for (final w in t.widgetList<GlassButton>(find.byType(GlassButton)))
        if (w.width != null) w,
    ];
    final looks = [for (final w in dock) w.glyph ?? w.shape ?? w.icon];
    expect(
      looks.toSet().length,
      looks.length,
      reason: '${dock.map((w) => w.tooltip)}',
    );
    expect(dock.where((w) => w.tooltip.startsWith('Размер')), hasLength(1));
    c.dispose();
  });

  testWidgets('Esc: отмена фигуры и выделение, проект не закрывается', (
    t,
  ) async {
    final c = newEditor();
    final s = AppSettings.memory();
    var closed = false;
    final p = GlassPalette.dark;
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(p),
        home: GlassScope(
          palette: p,
          child: EditorScreen(
            controller: c,
            settings: s,
            onClose: () => closed = true,
            onExport: (_) {},
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.byType(SketchCanvas)); // фокус на холсте
    await t.pumpAndSettle();
    c.setTool(SketchTool.line);
    c.place(const Vec2(0, 0), 1);
    expect(c.placed, isNotEmpty);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(c.placed, isEmpty);
    expect(c.tool, SketchTool.select, reason: 'сразу к выделению');
    for (var i = 0; i < 3; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
    }
    expect(closed, isFalse);
    c.dispose();
  });

  testWidgets('состояние проекта сохраняется при выходе и восстанавливается', (
    t,
  ) async {
    final s = AppSettings.memory();
    final c = newEditor();
    expect(c.tool, SketchTool.select, reason: 'новый проект — выделение');
    await t.pumpWidget(host(c, s));
    await t.pumpAndSettle();
    await t.pumpWidget(const SizedBox());
    final v = s.viewState('/t.bsk')!;
    expect(v['mode'], 'sketch');
    expect(v['sketch'], c.lastSketchId);
    expect(Camera.fromJson(v['camera']), isNotNull);
    expect(v['sketchView'], isA<Map<String, Object?>>());
    // камера переживает JSON
    const cam = Camera(
      yaw: 1,
      pitch: 0.3,
      scale: 7,
      target: [1, 2, 3],
      pan: Offset(4, 5),
    );
    final back = Camera.fromJson(cam.toJson())!;
    expect(back.yaw, 1);
    expect(back.target, [1, 2, 3]);
    expect(back.pan, const Offset(4, 5));
    c.dispose();
  });

  testWidgets('боковая панель видна и при открытой верхней', (t) async {
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final c = newEditor();
    final s = AppSettings.memory(); // ширина ≥ 1000: открыта и закреплена
    await t.pumpWidget(host(c, s, b: Brightness.dark));
    await t.pumpAndSettle();
    expect(
      find.text('СОЗДАТЬ'),
      findsOneWidget,
      reason: 'лента: группа «Создать»',
    );
    // фильтры выделения не наезжают на ленту
    c.cancelTool();
    await t.pumpAndSettle();
    final ribbon = t.getRect(find.byType(Ribbon));
    final filters = t.getRect(find.byType(SelectionFilterBar));
    expect(
      filters.top,
      greaterThanOrEqualTo(ribbon.bottom),
      reason: 'лента $ribbon, фильтры $filters',
    );
    expect(
      find.text('ЧЕРТЁЖ'),
      findsNothing,
      reason: 'вкладка одна — её строка убрана',
    );
    expect(
      find.byKey(const ValueKey('toolbarPin')),
      findsOneWidget,
      reason: 'булавка — в ряду групп',
    );
    // меню группы: разделы и подменю
    await t.tap(find.byKey(const ValueKey('ribbon-menu-Изменить')));
    await t.pumpAndSettle();
    expect(find.text('Сопрягающая кривая'), findsOneWidget);
    expect(find.text('Обрезать'), findsWidgets);
    await t.tapAt(const Offset(640, 700));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('ribbon-menu-Создать')));
    await t.pumpAndSettle();
    await t.tap(find.text('Прямоугольник').last);
    await t.pumpAndSettle();
    expect(find.byWidgetPredicate((w) => w is MenuItemButton), findsWidgets);
    // мимо меню: оно длинное, почти до низа окна
    await t.tapAt(const Offset(900, 700));
    await t.pumpAndSettle();
    // верхняя панель и боковая одновременно (замечание после теста)
    c.cancelTool();
    await t.pumpAndSettle();
    expect(button('Снять выделение'), findsNothing, reason: 'выделения нет');
    expect(button('Пунктир (вспомогательная)'), findsWidgets);
    // без инструмента активно выделение: его режимы видны сразу
    expect(button('Исключающее (XOR)'), findsOneWidget);
    // док: мышь у кнопки «Линия» растягивает её, дальние остаются узкими
    final line = find
        .byWidgetPredicate(
          (w) => w is GlassButton && w.tooltip.startsWith('Линия'),
        )
        .last;
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(t.getCenter(line) - const Offset(30, 0));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(
      t.getSize(line).width,
      greaterThan(120),
      reason: 'растянута у указателя',
    );
    final dim = find
        .byWidgetPredicate(
          (w) => w is GlassButton && w.tooltip.startsWith('Размер'),
        )
        .last;
    expect(
      t.getSize(dim).width,
      lessThan(70),
      reason: 'дальняя кнопка не растянута',
    );
    await mouse.moveTo(const Offset(5, 5));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(t.getSize(line).width, lessThan(70));
    await mouse.removePointer();
    // одинаковых кнопок нет
    final tips = [
      for (final w in t.widgetList<GlassButton>(find.byType(GlassButton)))
        if (w.width != null) w.tooltip,
    ];
    expect(tips.toSet().length, tips.length, reason: '$tips');
    // фигура: остаются её варианты и «отмена»
    c.setTool(SketchTool.rect2pt, group: 'Прямоугольник');
    await t.pumpAndSettle();
    expect(button('Прямоугольник от центра'), findsWidgets);
    expect(button('Отменить инструмент'), findsOneWidget);
    expect(
      button('Многоугольник'),
      findsNothing,
      reason: 'другие фигуры скрыты',
    );
    await t.tap(button('Отменить инструмент'));
    await t.pumpAndSettle();
    expect(c.tool, SketchTool.select);
    // удержание на «Окружности»: варианты по кругу
    await t.longPress(find.byType(RadialVariants).at(1));
    await t.pumpAndSettle();
    await t.tap(button('Окружность по 3 точкам').last);
    await t.pumpAndSettle();
    expect(c.tool, SketchTool.circle3pt);
    c.cancelTool();
    await t.pumpAndSettle();
    // свернуть верхнюю: боковая остаётся
    await t.tap(button('Свернуть инструменты').first);
    await t.pumpAndSettle();
    expect(find.text('Создать'), findsNothing);
    expect(button('Выделение'), findsOneWidget);
    expect(s.toolbar(WidthClass.wide).open, isFalse);
    await t.pump(const Duration(seconds: 1)); // дебаунс записи настроек
    c.dispose();
  });

  testWidgets('браузер: параметры, правка формулы на своей клавиатуре', (
    t,
  ) async {
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final c = newEditor();
    final s = AppSettings.memory();
    expect(c.addParam('width', '40 mm'), isNull);
    await t.pumpWidget(host(c, s));
    await t.pumpAndSettle();
    await t.tap(button('Браузер модели').first);
    await t.pumpAndSettle();
    expect(find.text('Плоскость XY'), findsOneWidget);
    await t.tap(find.text('Параметры').last);
    await t.pumpAndSettle();
    expect(find.text('width'), findsOneWidget);
    await t.tap(find.text('width'));
    await t.pumpAndSettle();
    expect(find.text('Параметр width'), findsOneWidget);
    expect(
      c.setParamExpr(c.params.firstWhere((p) => p.name == 'width').id, '50 mm'),
      isNull,
    );
    expect(
      c.params.firstWhere((p) => p.name == 'width').value,
      closeTo(50, 1e-9),
    );
    expect(
      c.setParamExpr(
        c.params.firstWhere((p) => p.name == 'width').id,
        '50 mm +',
      ),
      isNotNull,
    );
    await t.pump(const Duration(seconds: 1));
    c.dispose();
  });

  testWidgets('лист с видами на заглушке: виды, масштаб, без overflow', (
    t,
  ) async {
    for (final size in const [Size(1280, 800), Size(400, 800)]) {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      final c = newEditor();
      c.session!.addRect(const Vec2(0, 0), const Vec2(40, 20));
      c.acceptSketch(autoExtrude: true);
      expect(c.commitOperation(), isTrue);
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(GlassPalette.light),
          home: GlassScope(
            palette: GlassPalette.light,
            child: DrawingScreen(doc: c.doc, title: 'Тест'),
          ),
        ),
      );
      await t.pumpAndSettle();
      final st = t.state<DrawingScreenState>(find.byType(DrawingScreen));
      expect(st.error, isNull);
      expect(st.views?.front, isNotNull);
      expect(find.text('Лист с видами'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      c.dispose();
    }
    t.view.reset();
  });
}
