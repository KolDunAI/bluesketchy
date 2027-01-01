import 'dart:io';
import 'dart:ui' as ui;

import 'package:bluesketch/core/core_api.dart';
import 'package:bluesketch/core/mock_core.dart';
import 'package:bluesketch/editor/editor_screen.dart';
import 'package:bluesketch/state/app_settings.dart';
import 'package:bluesketch/state/editor_controller.dart';
import 'package:bluesketch/theme/app_theme.dart';
import 'package:bluesketch/theme/palette.dart';
import 'package:bluesketch/widgets/glass.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// PLATE_OUT — папка для снимка, PLATE_FONT — шрифт с кириллицей для него.
void main() {
  testWidgets('счётчик и подсказка над чертежом — плашки с бликом', (t) async {
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final out = Platform.environment['PLATE_OUT'];
    if (out != null) {
      await t.runAsync(() async {
        final bytes = File(Platform.environment['PLATE_FONT']!).readAsBytesSync();
        final font = FontLoader('Shot')..addFont(Future.value(ByteData.sublistView(bytes)));
        await font.load();
      });
    }
    final core = MockCore();
    final c = EditorController(core: core, doc: core.newDocument(name: 'Тест'), path: '/t.bsk')..startFirstSketch();
    c.session!.addRect(const Vec2(0, 0), const Vec2(40, 20));
    final key = GlobalKey();
    final th = buildTheme(BsPalette.dark);
    await t.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          theme: out == null ? th : th.copyWith(textTheme: th.textTheme.apply(fontFamily: 'Shot')),
          home: GlassScope(
            palette: BsPalette.dark,
            child: EditorScreen(controller: c, settings: AppSettings.memory(), onClose: () {}, onExport: (_) {}),
          ),
        ),
      ),
    );
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await t.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.byType(GlassPlate), findsNWidgets(2));
    if (out != null) {
      await t.runAsync(() async {
        final im = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: 2);
        final png = await im.toByteData(format: ui.ImageByteFormat.png);
        File('$out/plates.png').writeAsBytesSync(png!.buffer.asUint8List());
      });
    }
    c.dispose();
  });
}
