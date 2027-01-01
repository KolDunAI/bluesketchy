// Свои значки: каждый читается, помещается в сетку и не повторяет другой.
import 'dart:ui' as ui;

import 'package:bluesketch/widgets/bs_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Future<List<int>> alpha(BsIcon icon, int size) async {
    final rec = ui.PictureRecorder();
    BsIconPainter(
      icon,
      const Color(0xFF000000),
    ).paint(Canvas(rec), Size.square(size.toDouble()));
    final pic = rec.endRecording();
    final img = await pic.toImage(size, size);
    final d = (await img.toByteData())!;
    img.dispose();
    pic.dispose();
    return [for (var i = 3; i < d.lengthInBytes; i += 4) d.getUint8(i)];
  }

  testWidgets('значки рисуются и различаются в размере кнопки', (t) async {
    await t.runAsync(() async {
      final ids = <String>{};
      final looks = <String, String>{};
      for (final icon in BsIcons.all) {
        expect(ids.add(icon.id), isTrue, reason: 'повтор ${icon.id}');
        final a = await alpha(icon, 20);
        expect(
          a.where((v) => v > 120).length,
          greaterThan(8),
          reason: '${icon.id} почти пустой',
        );
        final same = looks[a.join(',')];
        expect(same, isNull, reason: '${icon.id} не отличить от $same');
        looks[a.join(',')] = icon.id;
      }
    });
  });

  testWidgets('размер и цвет берутся из темы', (t) async {
    await t.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: IconTheme(
            data: IconThemeData(size: 32, color: Color(0xFF112233)),
            child: BsIconView(BsIcons.extrude),
          ),
        ),
      ),
    );
    expect(t.getSize(find.byType(BsIconView)), const Size(32, 32));
    final paint = t.widget<CustomPaint>(
      find.descendant(
        of: find.byType(BsIconView),
        matching: find.byType(CustomPaint),
      ),
    );
    expect((paint.painter! as BsIconPainter).color, const Color(0xFF112233));
  });
}
