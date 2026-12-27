// Снимок окна: ключи закрыты, свёрнутое окно не снимается.
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:bluesketch/agent/window_shot.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Future<WindowShot> shoot(WidgetTester t) async {
    WindowShot? r;
    Object? err;
    await t.runAsync(() async {
      unawaited(captureWindow(maxSide: 200).then<void>((v) => r = v, onError: (Object e) => err = e));
    });
    for (var i = 0; i < 100 && r == null && err == null; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await t.pump(const Duration(milliseconds: 40));
    }
    if (err != null) throw err!;
    return r!;
  }

  testWidgets('ключ закрыт на снимке и снова виден после него', (t) async {
    t.view.physicalSize = const Size(200, 100);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    const red = Color(0xFFFF0000);
    await t.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: WindowShotRoot(
          child: Row(
            children: [
              SizedBox(width: 100, height: 100, child: HiddenOnShot(child: ColoredBox(color: red, child: SizedBox.expand()))),
              SizedBox(width: 100, height: 100, child: ColoredBox(color: red)),
            ],
          ),
        ),
      ),
    );
    final s = await shoot(t);
    expect(s.window, const Size(200, 100));
    late ByteData px;
    await t.runAsync(() async {
      final c = await ui.instantiateImageCodec(s.png);
      px = (await (await c.getNextFrame()).image.toByteData())!;
    });
    expect(px.getUint32((50 * 200 + 50) * 4), 0x808080FF);
    expect(px.getUint32((50 * 200 + 150) * 4), 0xFF0000FF);
    await t.pump();
    final cover = t.widget<DecoratedBox>(find.descendant(of: find.byType(HiddenOnShot), matching: find.byType(DecoratedBox)));
    expect((cover.decoration as BoxDecoration).color, isNull);
  });

  testWidgets('нет окна — понятная ошибка', (t) async {
    await t.pumpWidget(const SizedBox());
    await expectLater(shoot(t), throwsA(isA<StateError>()));
  });
}
