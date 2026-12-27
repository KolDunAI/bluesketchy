// Картинка для чата с агентом: лёгкая и в понятном сервисам виде.
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:bluesketch/picture/picture_file.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  testWidgets('фото для агента: JPEG не больше 1568 точек, прозрачное на белом', (t) async {
    await t.runAsync(() async {
      final r = math.Random(1);
      final noisy = img.Image(width: 2400, height: 1800);
      for (final p in noisy) {
        p.setRgb(90 + r.nextInt(40), 120 + r.nextInt(40), 60 + r.nextInt(40));
      }
      final b = await PictureFile.forChat(img.encodePng(noisy));
      final im = img.decodeJpg(b)!;
      expect((im.width, im.height), (1568, 1176));
      expect(b.length, lessThan(2 << 20));

      final clear = img.decodeJpg(await PictureFile.forChat(img.encodePng(img.Image(width: 40, height: 30, numChannels: 4))))!;
      expect(clear.getPixel(20, 15).r, greaterThan(250));
      await expectLater(PictureFile.forChat(Uint8List.fromList([1, 2, 3])), throwsFormatException);
    });
  });
}
