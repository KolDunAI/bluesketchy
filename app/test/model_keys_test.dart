// Горячие клавиши в режиме модели: сразу после открытия проекта, после
// чертежа и после касания модели. Нужно настоящее ядро: BLUESKETCH_LIB.
import 'dart:io';

import 'package:bluesketch/core/core_api.dart';
import 'package:bluesketch/core/ffi_core.dart';
import 'package:bluesketch/editor/editor_screen.dart';
import 'package:bluesketch/model/model_view.dart';
import 'package:bluesketch/state/app_settings.dart';
import 'package:bluesketch/state/editor_controller.dart';
import 'package:bluesketch/theme/app_theme.dart';
import 'package:bluesketch/theme/palette.dart';
import 'package:bluesketch/widgets/glass.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'ffi_ui_test.dart' show settle;

void main() {
  final lib = Platform.environment['BLUESKETCH_LIB'];

  testWidgets('режим модели слушает клавиши', (t) async {
    final core = FfiCore.open(lib!);
    await t.runAsync(core.init);
    if (!core.has3d) return;
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final doc = core.newDocument(name: 'Тест');
    doc.addFeature(FeatureType.primitive, {
      'shape': 'box',
      'centered': true,
      'width': '40 mm',
      'length': '30 mm',
      'height': '20 mm',
    });
    final sk = doc.addFeature(FeatureType.sketch, {'plane': 'origin/xy'});
    final c = EditorController(
      core: core,
      doc: doc,
      path: '${Directory.systemTemp.path}/model_keys.bsk',
    )..mode = EditorMode.model;
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(BsPalette.dark),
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
    );
    await settle(t, c);

    Future<void> shiftX() async {
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyX);
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await settle(t, c);
    }

    await shiftX();
    expect(c.section, isNotNull, reason: 'сразу после открытия');

    // набор числа клавиши не перехватывают, касание модели их возвращает
    await t.tap(
      find.descendant(
        of: find.byKey(const ValueKey('section-offset')),
        matching: find.byType(TextField),
      ),
    );
    await settle(t, c);
    await shiftX();
    expect(c.section, isNotNull, reason: 'набираем число');
    final box = t.getRect(find.byType(ModelView));
    await t.tapAt(Offset(box.center.dx, box.top + box.height * 0.35));
    await settle(t, c);
    await shiftX();
    expect(c.section, isNull, reason: 'после касания модели');

    // из чертежа обратно к модели
    c.openSketchById(sk);
    await settle(t, c);
    expect(c.mode, EditorMode.sketch);
    c.acceptSketch(autoExtrude: false);
    await settle(t, c);
    expect(c.mode, EditorMode.model);
    await shiftX();
    expect(c.section, isNotNull, reason: 'после чертежа');

    await t.pumpWidget(const SizedBox());
    c.dispose();
  }, skip: lib == null);
}
