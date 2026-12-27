// Картинка для чата с агентом: лёгкая и в понятном сервисам виде.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:bluesketch/agent/agent_config.dart';
import 'package:bluesketch/agent/agent_controller.dart';
import 'package:bluesketch/agent/model_tools.dart';
import 'package:bluesketch/core/mock_core.dart';
import 'package:bluesketch/picture/picture_file.dart';
import 'package:bluesketch/state/app_settings.dart';
import 'package:bluesketch/state/editor_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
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

  // PICTURE_FILE=<фото> — на своём фото.
  testWidgets('фото из чата целиком доходит до сервиса и до insert_picture', (t) async {
    await t.runAsync(() async {
      final file = Platform.environment['PICTURE_FILE'];
      final photo = file == null
          ? img.encodeJpg(img.Image(width: 301, height: 648)..clear(img.ColorRgb8(150, 20, 30)))
          : File(file).readAsBytesSync();
      final seen = <Map<Object?, Object?>>[];
      final a = AgentController(
        settings: AppSettings.memory(),
        core: MockCore(),
        workspace: (_, _) async => Directory.systemTemp,
        chatHttp: () => MockClient((r) async {
          seen.add(jsonDecode(r.body) as Map);
          return http.Response.bytes(
            utf8.encode('{"choices":[{"message":{"content":"ок"}}]}'),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      // так прежняя форма сохраняла свой адрес без отмеченной галочки
      final saved = {
        'id': 'k',
        'kind': 'api',
        'api': {'provider': 'custom', 'baseUrl': 'https://a.example/v1', 'model': 'm', 'vision': false},
      };
      final agent = AgentConfig.fromJson(saved)!;
      a.saveAgent(agent);
      await a.select(agent);
      final core = MockCore();
      final c = EditorController(core: core, doc: core.newDocument(name: 'Т'), path: 'mem.bsk');
      a.attach(c);

      await expectLater(a.readPicture(kAttachedPicture), throwsStateError);
      final sent = await PictureFile.forChat(photo);
      await a.chat!.send('сделай гитару по изображению', images: [sent]);
      expect(a.chat!.error, isNull);
      final parts = ((seen.single['messages']! as List).last as Map)['content'] as List;
      expect([for (final p in parts) (p as Map)['type']], ['text', 'image_url']);
      final url = Uri.parse('${((parts[1] as Map)['image_url'] as Map)['url']}').data!;
      expect(url.mimeType, 'image/jpeg');
      final got = img.decodeJpg(url.contentAsBytes())!, was = img.decodeImage(photo)!;
      expect((got.width, got.height), (was.width, was.height));
      expect(await a.readPicture(kAttachedPicture), sent);
      unawaited(a.detach(c));
    });
  });
}
