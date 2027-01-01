// Выбор областей на телефоне: окно операции сворачивается в полоску, области
// видимых и уже выбранных (даже скрытых) чертежей есть в списке. Запуск:
//   BLUESKETCH_LIB=/path/to/libbluesketch.so flutter test test/area_pick_test.dart
// Снимки экрана: AREAS_OUT=<папка> AREAS_FONT=<ttf>.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:bluesketch/core/core_api.dart';
import 'package:bluesketch/core/ffi_core.dart';
import 'package:bluesketch/editor/editor_screen.dart';
import 'package:bluesketch/editor/panels.dart';
import 'package:bluesketch/state/app_settings.dart';
import 'package:bluesketch/state/editor_controller.dart';
import 'package:bluesketch/state/op_specs.dart';
import 'package:bluesketch/theme/app_theme.dart';
import 'package:bluesketch/theme/palette.dart';
import 'package:bluesketch/widgets/glass.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'ffi_ui_test.dart' show settle;

void main() {
  final lib = Platform.environment['BLUESKETCH_LIB'];
  final out = Platform.environment['AREAS_OUT'];
  final skip = lib == null;
  final shotKey = GlobalKey();
  FfiCore? core;

  setUpAll(() async {
    if (lib == null) return;
    core = FfiCore.open(lib);
    await core!.init();
  });

  int sketch(CoreDocument doc, List<List<double>> rects) {
    final id = doc.addFeature(FeatureType.sketch, {'plane': 'origin/xy'});
    final s = doc.openSketch(id);
    for (final r in rects) {
      s.addRect(Vec2(r[0], r[1]), Vec2(r[2], r[3]));
    }
    s.close(commit: true);
    return id;
  }

  Future<EditorController> open(WidgetTester t, CoreDocument doc) async {
    t.view.physicalSize = const Size(416, 657);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final c = EditorController(
      core: core!,
      doc: doc,
      path: '${Directory.systemTemp.path}/area_pick.bsk',
    );
    c.mode = EditorMode.model;
    final th = buildTheme(BsPalette.dark);
    if (out != null) {
      await t.runAsync(() async {
        Future<void> font(String family, String path) async {
          final bytes = ByteData.sublistView(File(path).readAsBytesSync());
          await (FontLoader(family)..addFont(Future.value(bytes))).load();
        }

        final root =
            File(Platform.resolvedExecutable).parent.parent.parent.parent.path;
        await font(
          'MaterialIcons',
          '$root/artifacts/material_fonts/MaterialIcons-Regular.otf',
        );
        await font('Shot', Platform.environment['AREAS_FONT']!);
      });
    }
    await t.pumpWidget(
      RepaintBoundary(
        key: shotKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: out == null
              ? th
              : th.copyWith(textTheme: th.textTheme.apply(fontFamily: 'Shot')),
          home: GlassScope(
            palette: BsPalette.dark,
            child: EditorScreen(
              controller: c,
              settings: AppSettings.memory(),
              onClose: () {},
              onExport: (_) {},
            ),
          ),
        ),
      ),
    );
    await settle(t, c);
    return c;
  }

  Future<void> shot(WidgetTester t, String name) async {
    if (out == null) return;
    await t.runAsync(() async {
      final im =
          await (shotKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage(pixelRatio: 2);
      final png = await im.toByteData(format: ui.ImageByteFormat.png);
      File('$out/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  // полоска прокручивается вбок, кнопка может быть за краем: зависит от шрифта
  Future<void> tapArea(WidgetTester t, String region) async {
    final chip = find.byKey(ValueKey('area.$region'));
    if (chip.evaluate().isEmpty) {
      await t.drag(
        find.byKey(const ValueKey('area-strip')),
        const Offset(600, 0),
      );
      await t.pumpAndSettle();
    }
    await t.ensureVisible(chip);
    await t.pumpAndSettle();
    await t.tap(chip);
  }

  testWidgets('вырез тенью: полоска, список, скрытый чертёж', (t) async {
    final doc = core!.newDocument(name: 'Тест');
    if (!core!.has3d) return;
    final wall = doc.addFeature(FeatureType.primitive, {
      'shape': 'box',
      'centered': true,
      'position': [30, 0],
      'width': '4 mm',
      'length': '60 mm',
      'height': '30 mm',
    });
    doc.addFeature(FeatureType.light, {'height': '36 mm', 'diameter': '0 mm'});
    final lamp = doc.timeline().features.last.id;
    final sk = sketch(doc, [
      [50, -20, 80, -4],
      [50, 4, 80, 20],
    ]);
    final other = sketch(doc, [
      [50, -5, 60, 5],
    ]);
    final unused = sketch(doc, [
      [0, 50, 10, 60],
    ]);
    final regions = doc.sketchProfiles(sk).map((p) => p.id).toList();
    final cut = doc.addFeature(FeatureType.shadowCut, {
      'bodies': ['body:$wall'],
      'light': 'feature:$lamp',
      'profiles': [regions.first],
    });
    final c = await open(t, doc);
    for (final id in [sk, unused]) {
      doc.setFeatureVisible(id, false);
    }
    await settle(t, c);
    expect(c.sketches3d.map((s) => s.sketchId), [other]);

    c.editFeature(c.timeline.features.firstWhere((f) => f.id == cut));
    await settle(t, c);
    final op = c.operation!;
    // скрытый чертёж с выбранной областью — в списке и на модели,
    // скрытый без выбора — нет
    expect(c.sketchRegions.map((r) => r.$1.id), [sk, other]);
    expect(c.sketches3d.map((s) => s.sketchId), unorderedEquals([sk, other]));
    // всё выбрано: окно целиком, в нём тот же список
    expect(find.byKey(const ValueKey('op-compact')), findsNothing);
    final full = t.getRect(find.byType(OperationPanel)).height;
    expect(find.byKey(ValueKey('regions.$sk')), findsOneWidget);
    expect(find.byKey(ValueKey('regions.$other')), findsOneWidget);
    await shot(t, 'full');

    // касание «Рисунок тени» открывает модель
    await t.tap(find.byKey(const ValueKey('pick-profiles')));
    await settle(t, c);
    expect(find.byKey(const ValueKey('op-compact')), findsOneWidget);
    final strip = t.getRect(find.byType(OperationPanel));
    // окно занимало больше половины экрана, полоска — около четверти
    expect(strip.height, lessThan(657 * 0.3));
    expect(strip.height, lessThan(full / 2));
    expect(find.text('Рисунок тени · 1'), findsWidgets);
    await shot(t, 'strip');

    // область из строки и обратно
    await tapArea(t, regions.last);
    await settle(t, c);
    expect(op.values['profiles'], unorderedEquals(regions));
    expect(c.highlightedSketchPicks, hasLength(2));
    await shot(t, 'strip2');
    for (final r in regions) {
      await tapArea(t, r);
      await settle(t, c);
    }
    expect(op.values['profiles'], isEmpty);
    // выбор снят — чертёж до конца операции остаётся под рукой
    expect(c.sketchRegions.map((r) => r.$1.id), contains(sk));

    await t.tap(find.byKey(const ValueKey('op-expand')));
    await settle(t, c);
    expect(find.byKey(const ValueKey('op-compact')), findsNothing);
    await t.tap(find.byKey(const ValueKey('op-collapse')));
    await settle(t, c);
    expect(find.byKey(const ValueKey('op-compact')), findsOneWidget);
    c.cancelOperation();
    await settle(t, c);
    expect(c.sketches3d.map((s) => s.sketchId), [other]);
    expect(t.takeException(), isNull);
    c.dispose();
  }, skip: skip);

  testWidgets('касание по модели в полоске выбирает область', (t) async {
    final doc = core!.newDocument(name: 'Тест');
    if (!core!.has3d) return;
    final a = sketch(doc, [
      [-30, -10, -2, 10],
      [2, -10, 30, 10],
    ]);
    final b = sketch(doc, [
      [-30, 20, 30, 40],
    ]);
    final c = await open(t, doc);

    // выдавливание без контура сразу начинается полоской
    c.startExtrude(0, {});
    await settle(t, c);
    expect(find.byKey(const ValueKey('op-compact')), findsOneWidget);
    await shot(t, 'extrude');
    final top = t.getRect(find.byType(OperationPanel)).top;
    // ищем касанием: вся модель выше полоски
    for (var y = 130.0; y < top && c.operation!.profiles.isEmpty; y += 12) {
      await t.tapAt(Offset(208, y));
      await t.pump(const Duration(milliseconds: 500));
    }
    expect(c.operation!.profiles, hasLength(1));
    c.pickArea(a, doc.sketchProfiles(a).first.id);
    expect(c.operation!.sketchId, a);

    // лофт: области разных чертежей дополняют друг друга
    c.cancelOperation();
    c.startSpec(OpSpec.of(FeatureType.loft)!);
    await settle(t, c);
    for (final id in [b, a]) {
      final chip = find.byKey(
        ValueKey('area.${doc.sketchProfiles(id).first.id}'),
        skipOffstage: false,
      );
      await t.scrollUntilVisible(
        chip,
        id == a ? -90 : 90,
        scrollable: find.descendant(
          of: find.byKey(const ValueKey('area-strip')),
          matching: find.byType(Scrollable),
        ),
      );
      await t.ensureVisible(chip);
      await settle(t, c);
      await t.tap(chip);
      await settle(t, c);
    }
    expect(c.operation!.values['profiles'], [
      doc.sketchProfiles(b).first.id,
      doc.sketchProfiles(a).first.id,
    ]);
    expect(c.operation!.ready, isTrue);
    expect(t.takeException(), isNull);
    c.dispose();
  }, skip: skip);
}
