// Слайдеры параметров. С настоящим ядром и снимками:
//   BLUESKETCH_LIB=/path/to/libbluesketch.so [SLIDERS_OUT=dir SLIDERS_FONT=file.ttf]
//   flutter test test/param_sliders_test.dart
import 'dart:io';
import 'dart:ui' as ui;

import 'package:bluesketch/core/core_api.dart';
import 'package:bluesketch/core/ffi_core.dart';
import 'package:bluesketch/editor/editor_screen.dart';
import 'package:bluesketch/editor/param_sliders.dart';
import 'package:bluesketch/model/model_view.dart';
import 'package:bluesketch/state/app_settings.dart';
import 'package:bluesketch/state/editor_controller.dart';
import 'package:bluesketch/state/param_slider.dart';
import 'package:bluesketch/theme/app_theme.dart';
import 'package:bluesketch/theme/palette.dart';
import 'package:bluesketch/widgets/glass.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'ffi_ui_test.dart' show settle;
import 'widget_test.dart' show button, host, newEditor;

Parameter _p(double v, ValueDim dim, String expr) =>
    Parameter(id: 1, name: 'a', kind: ParamKind.user, expr: expr, value: v, dim: dim, display: expr);

void main() {
  final lib = Platform.environment['BLUESKETCH_LIB'];
  final out = Platform.environment['SLIDERS_OUT'];
  final skip = lib == null;
  FfiCore? core;

  setUpAll(() async {
    if (lib == null) return;
    core = FfiCore.open(lib);
    await core!.init();
  });

  test('границы, шаг и запись значения', () {
    final w = ParamSlider.around(_p(40, ValueDim.length, '40 mm'));
    expect((w.min, w.max, w.step), (0.5, 100, 0.5));
    expect(w.snap(12.26), closeTo(12.5, 1e-9));
    expect(w.snap(100), 100);
    final n = ParamSlider.around(_p(4, ValueDim.none, '4'));
    expect((n.min, n.max, n.step), (1, 10, 1));
    final a = ParamSlider.around(_p(0.5235987755982988, ValueDim.angle, '30 deg'));
    expect((a.min, a.max, a.step), (1, 90, 1));
    final neg = ParamSlider.around(_p(-3, ValueDim.length, '-3 mm'));
    expect((neg.min, neg.max), (-10, 10));
    for (final v in [0.0, 0.03, 0.7, 12.0, 999.0]) {
      final s = ParamSlider.around(_p(v, ValueDim.length, '$v mm'));
      expect(s.min < s.max && s.min <= v && v <= s.max, isTrue, reason: '$v');
      expect(ParamSlider.fromJson(s.toJson())!.toJson(), s.toJson());
    }
    expect(ParamSlider.fromJson({'param': 1, 'min': 5, 'max': 5, 'step': 1}), isNull);
    expect(sliderExpr(_p(50, ValueDim.length, '5 cm'), 62.5), '6.25 cm');
    expect(sliderExpr(_p(50, ValueDim.length, '50'), 0.1 + 0.2), '0.3 mm');
    expect(sliderExpr(_p(1, ValueDim.angle, '1 rad'), 45), '45 deg');
  });

  for (final size in const [Size(1280, 800), Size(640, 853), Size(400, 800), Size(320, 640)]) {
    testWidgets('включить в таблице, вывести через меню: $size', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final c = newEditor();
      c.addParam('width', '40 mm');
      c.addParam('half', 'width / 2');
      await t.pumpWidget(host(c, AppSettings.memory()));
      await t.pumpAndSettle();
      final id = c.params.firstWhere((p) => p.name == 'width').id;
      final half = c.params.firstWhere((p) => p.name == 'half').id;

      // пустое меню подсказывает, где включить, и ведёт туда
      await t.ensureVisible(button('Слайдеры параметров'));
      await t.pumpAndSettle();
      await t.tap(button('Слайдеры параметров'));
      await t.pumpAndSettle();
      await t.tap(find.text('Открыть параметры'));
      await t.pumpAndSettle();
      expect(find.byKey(ValueKey('slider-toggle-$half')), findsNothing, reason: 'формула');
      await t.tap(find.byKey(ValueKey('slider-toggle-$id')));
      await t.pumpAndSettle();
      expect(find.byType(ParamSliderRow), findsOneWidget);
      expect(find.byType(FloatingSliders), findsNothing);

      await t.tap(button('Закрыть панель'));
      await t.pumpAndSettle();
      await t.ensureVisible(button('Слайдеры параметров'));
      await t.pumpAndSettle();
      await t.tap(button('Слайдеры параметров'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(ValueKey('menu-slider-$id')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('slidersMenu')), findsOneWidget, reason: 'можно отметить ещё');
      await t.tapAt(Offset(size.width / 2, size.height * 0.45));
      await t.pumpAndSettle();

      final f = find.byType(FloatingSliders);
      expect(f, findsOneWidget);
      // ни одной подложки
      expect(find.descendant(of: f, matching: find.byType(GlassCard)), findsNothing);
      expect(find.descendant(of: f, matching: find.byType(ColoredBox)), findsNothing);
      final r = t.getRect(f);
      expect(r.left >= 0 && r.right <= size.width && r.top >= 0 && r.bottom <= size.height, isTrue);

      // протяжка меняет параметр и зависимые, это один шаг отмены
      await t.drag(find.byKey(ValueKey('slider-$id')), const Offset(40, 0));
      await t.pumpAndSettle();
      final v = c.params.firstWhere((p) => p.id == id).value;
      expect(v, greaterThan(40));
      expect(c.params.firstWhere((p) => p.id == half).value, closeTo(v / 2, 1e-9));
      expect(t.takeException(), isNull);
      c.dispose();
    });
  }

  testWidgets('настоящее ядро: один шаг отмены, сохранение, границы', (t) async {
    final doc = core!.newDocument(name: 'Тест');
    final c = EditorController(core: core!, doc: doc, path: '${Directory.systemTemp.path}/sliders.bsk');
    final id = doc.addParam('h', '20 mm');
    doc.addParam('k', 'h * 2');
    doc.addFeature(FeatureType.primitive, {'shape': 'box', 'width': '10 mm', 'length': '10 mm', 'height': 'h'});
    await settle(t, c);
    Parameter h() => c.params.firstWhere((p) => p.id == id);
    double top() => c.scene!.bodies.first.bboxMax[2] - c.scene!.bodies.first.bboxMin[2];

    // пересчёт закончен раньше, чем событие о новой сцене дойдёт до Dart
    Future<void> topIs(double v) async {
      if (!core!.has3d) return;
      for (var i = 0; i < 100 && (top() - v).abs() > 1e-3; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      }
      expect(top(), closeTo(v, 1e-3));
    }

    c.toggleSlider(h());
    c.updateSlider(c.sliderOf(id)!.copyWith(floating: true, max: 60));
    c.startSlide(id);
    for (final v in [21.0, 25.0, 31.5, 33.0]) {
      c.slideTo(v);
      await t.pump(const Duration(milliseconds: 5));
    }
    c.endSlide();
    await settle(t, c);
    expect(h().expr, '33 mm');
    await topIs(33);
    c.undo();
    await settle(t, c);
    expect(h().expr, '20 mm', reason: 'вся протяжка — один шаг');
    await topIs(20);
    c.redo();
    await settle(t, c);
    expect(h().expr, '33 mm');

    // отмена посреди протяжки не оставляет группу открытой
    c.startSlide(id);
    c.slideTo(40);
    c.undo();
    await settle(t, c);
    expect(h().expr, '33 mm');

    // ошибка посреди протяжки: угол вместо длины
    c.startSlide(id);
    c.slideTo(35);
    expect(c.setParamExpr(id, '5 deg'), isNotNull);
    c.slideTo(36);
    c.endSlide();
    await settle(t, c);
    expect(h().expr, '36 mm');
    c.undo();
    expect(h().expr, '33 mm');

    final bytes = (await t.runAsync(doc.saveBuffer))!;
    final (again, _) = (await t.runAsync(() => core!.openBuffer(Uint8List.fromList(bytes))))!;
    final c2 = EditorController(core: core!, doc: again, path: '${Directory.systemTemp.path}/sliders2.bsk');
    expect(c2.floatingSliders.single.$1.name, 'h');
    expect(c2.sliderOf(id)!.max, 60);

    // удалённый параметр уносит слайдер, отмена возвращает
    c2.deleteParam(id, force: true);
    expect(c2.sliders, isEmpty);
    c2.undo();
    expect(c2.sliders, hasLength(1));
    c2.dispose();
    c.dispose();
  }, skip: skip);

  testWidgets('размер открытого чертежа: отмена чертежа возвращает его', (t) async {
    final c = EditorController(
      core: core!,
      doc: core!.newDocument(name: 'Тест'),
      path: '${Directory.systemTemp.path}/sliders3.bsk',
    )..startFirstSketch();
    final s = c.session!;
    s.addLine(const Vec2(0, 0), const Vec2(40, 0));
    c.setTool(SketchTool.select);
    await settle(t, c);
    final line = c.sketch.curves.first.id;
    s.addDimension(SkConstraintType.distance, [line], expr: '40 mm', label: const Vec2(20, 5));
    c.setTool(SketchTool.select);
    await settle(t, c);
    final d = c.params.firstWhere((p) => p.kind == ParamKind.dimension);
    c.toggleSlider(d);
    c.startSlide(d.id);
    c.slideTo(50);
    c.slideTo(62);
    c.endSlide();
    await settle(t, c);
    double value() => c.params.firstWhere((p) => p.id == d.id).value;
    expect(value(), closeTo(62, 1e-9));
    c.undo();
    await settle(t, c);
    expect(value(), closeTo(40, 1e-9));
    c.dispose();
  }, skip: skip);

  for (final (name, size, b, params) in const [
    ('wide', Size(1440, 900), Brightness.light, true),
    ('dark', Size(1100, 800), Brightness.dark, false),
    ('phone', Size(412, 915), Brightness.light, false),
  ]) {
    testWidgets('поверх модели, касание мимо уходит в неё: $name', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      if (out != null) {
        await t.runAsync(() async {
          Future<void> font(String family, String path) async =>
              (FontLoader(family)..addFont(Future.value(ByteData.sublistView(File(path).readAsBytesSync())))).load();
          final root = File(Platform.resolvedExecutable).parent.parent.parent.parent.path;
          await font('MaterialIcons', '$root/artifacts/material_fonts/MaterialIcons-Regular.otf');
          await font('packages/flutter_tabler_icons/tabler-icons', Platform.environment['SLIDERS_TABLER']!);
          await font('Shot', Platform.environment['SLIDERS_FONT']!);
          await font(kMonoFont, Platform.environment['SLIDERS_FONT']!);
        });
      }
      final doc = core!.newDocument(name: 'Коробка');
      final c = EditorController(core: core!, doc: doc, path: '${Directory.systemTemp.path}/s_$name.bsk');
      final ids = [
        doc.addParam('width', '60 mm', comment: 'ширина'),
        doc.addParam('depth', '40 mm'),
        doc.addParam('height', '25 mm', comment: 'высота'),
      ];
      doc.addFeature(FeatureType.primitive, {'shape': 'box', 'width': 'width', 'length': 'depth', 'height': 'height'});
      await settle(t, c);
      for (final id in ids) {
        c.toggleSlider(c.params.firstWhere((p) => p.id == id));
      }
      c.updateSliders([for (final (_, s) in c.sliders) s.copyWith(floating: true)]);
      c.mode = EditorMode.model;
      final pal = b == Brightness.light ? GlassPalette.light : GlassPalette.dark;
      final th = buildTheme(pal);
      final key = GlobalKey();
      await t.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: out == null ? th : th.copyWith(textTheme: th.textTheme.apply(fontFamily: 'Shot')),
            home: GlassScope(
              palette: pal,
              child: EditorScreen(controller: c, settings: AppSettings.memory(), onClose: () {}, onExport: (_) {}),
            ),
          ),
        ),
      );
      await settle(t, c);
      if (params) {
        await t.tap(button('Браузер модели'));
        await settle(t, c);
        await t.tap(find.text('Параметры'));
        await settle(t, c);
        expect(find.byType(ParamSliderRow).hitTestable(), findsNWidgets(3));
      }
      Future<void> shot(String n) async {
        if (out == null) return;
        await t.runAsync(() async {
          final im = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
          final png = await im.toByteData(format: ui.ImageByteFormat.png);
          File('$out/$n.png').writeAsBytesSync(png!.buffer.asUint8List());
        });
      }

      await t.drag(find.byKey(ValueKey('slider-${ids[2]}')).last, const Offset(30, 0));
      await settle(t, c);
      expect(c.params.firstWhere((p) => p.id == ids[2]).value, greaterThan(25));
      await shot(name);

      // подпись касаний не ловит: под ней модель
      final label = t.getTopLeft(find.byKey(ValueKey('floating-${ids[0]}'))) + const Offset(30, 12);
      final res = HitTestResult();
      t.binding.hitTestInView(res, label, t.view.viewId);
      final model = t.renderObject(find.byType(ModelView));
      bool inModel(RenderObject? r) => r != null && (identical(r, model) || inModel(r.parent));
      expect(res.path.any((e) => e.target is RenderObject && inModel(e.target as RenderObject)), isTrue);

      await t.ensureVisible(button('Слайдеры параметров'));
      await t.tap(button('Слайдеры параметров'));
      await t.pumpAndSettle();
      await shot('${name}_menu');
      expect(t.takeException(), isNull);
      c.dispose();
    }, skip: skip);
  }
}
