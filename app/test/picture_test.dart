// Картинки (0.35): окно, вставка, выдавливание целиком, фото на плоскости, агент.
//   BLUESKETCH_LIB=<libbluesketch> flutter test test/picture_test.dart
// PICTURE_OUT=<папка> — снимки окна; PICTURE_FILE=<фото> — на своём фото.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:bluesketch/agent/mcp_server.dart';
import 'package:bluesketch/agent/model_guide.dart';
import 'package:bluesketch/agent/model_tools.dart';
import 'package:bluesketch/core/core_api.dart';
import 'package:bluesketch/core/ffi_core.dart';
import 'package:bluesketch/editor/editor_screen.dart';
import 'package:bluesketch/editor/value_field.dart';
import 'package:bluesketch/picture/picture_dialog.dart';
import 'package:bluesketch/picture/picture_file.dart';
import 'package:bluesketch/state/app_settings.dart';
import 'package:bluesketch/state/editor_controller.dart';
import 'package:bluesketch/state/op_specs.dart';
import 'package:bluesketch/theme/app_theme.dart';
import 'package:bluesketch/theme/palette.dart';
import 'package:bluesketch/widgets/glass.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'ffi_ui_test.dart' show settle;

/// Чёрное кольцо и отдельный круг в середине.
Uint8List ringPng() {
  final im = img.Image(width: 400, height: 400);
  img.fill(im, color: img.ColorRgb8(255, 255, 255));
  img.fillCircle(im, x: 200, y: 200, radius: 180, color: img.ColorRgb8(0, 0, 0), antialias: true);
  img.fillCircle(im, x: 200, y: 200, radius: 120, color: img.ColorRgb8(255, 255, 255), antialias: true);
  img.fillCircle(im, x: 200, y: 200, radius: 60, color: img.ColorRgb8(0, 0, 0), antialias: true);
  return img.encodePng(im);
}

class _Host implements ModelToolHost {
  _Host(this.core, this.doc);
  @override
  final BlueSketchCore core;
  @override
  CoreDocument? doc;
  @override
  bool get has3d => core.has3d;
  @override
  Stream<CoreEvent> get events => core.events;
  @override
  void beforeEdit() {}
  @override
  void afterEdit() {}
  @override
  Future<String> outputDir() async => Directory.systemTemp.path;
  @override
  Future<Uint8List> readPicture(String path) => File(path).readAsBytes();
}

void main() {
  final lib = Platform.environment['BLUESKETCH_LIB'];
  final out = Platform.environment['PICTURE_OUT'];
  final skip = lib == null;
  FfiCore? core;
  final frame = GlobalKey();

  setUpAll(() async {
    if (lib == null) return;
    core = FfiCore.open(lib);
    await core!.init();
    final font = Platform.environment['PICTURE_FONT'];
    if (font != null) {
      final icons = File(
        '${File(Platform.resolvedExecutable).parent.parent.parent.parent.path}/artifacts/material_fonts/MaterialIcons-Regular.otf',
      );
      if (icons.existsSync()) {
        await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())))).load();
      }
      await (FontLoader('Shot')..addFont(Future.value(ByteData.sublistView(File(font).readAsBytesSync())))).load();
    }
  });

  Widget app(EditorController c) {
    final t = buildTheme(GlassPalette.dark);
    return RepaintBoundary(
      key: frame,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: t.copyWith(textTheme: t.textTheme.apply(fontFamily: 'Shot')),
        home: GlassScope(
          palette: GlassPalette.dark,
          child: EditorScreen(controller: c, settings: AppSettings.memory(), onClose: () {}, onExport: (_) {}),
        ),
      ),
    );
  }

  Future<void> shot(WidgetTester t, String name) async {
    if (out == null) return;
    await t.runAsync(() async {
      final im = await (frame.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
      final png = await im.toByteData(format: ui.ImageByteFormat.png);
      File('$out/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  /// Настоящее время (фото, обводка в фоне), пока не станет [done].
  Future<void> until(WidgetTester t, bool Function() done) async {
    for (var i = 0; i < 200 && !done(); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await t.pump(const Duration(milliseconds: 200));
    }
    expect(done(), isTrue);
    await t.pump(const Duration(milliseconds: 300));
  }

  bool ready(WidgetTester t) {
    final b = find.byKey(const ValueKey('picture.insert'));
    return b.evaluate().isNotEmpty &&
        t.widget<FilledButton>(b).onPressed != null &&
        find.byType(LinearProgressIndicator).evaluate().isEmpty;
  }

  Future<EditorController> open(WidgetTester t, Size size) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final c = EditorController(
      core: core!,
      doc: core!.newDocument(name: 'Картинка'),
      path: '${Directory.systemTemp.path}/picture_test.bsk',
    );
    c.startFirstSketch();
    await t.pumpWidget(app(c));
    await settle(t, c);
    return c;
  }

  Future<PictureFile> file(WidgetTester t, String name, Uint8List bytes) async =>
      (await t.runAsync(() => PictureFile.read(name, bytes)))!;

  Future<void> tap(WidgetTester t, String key) async {
    final f = find.byKey(ValueKey(key));
    await t.ensureVisible(f);
    await t.pump();
    await t.tap(f);
    await t.pump(const Duration(milliseconds: 200));
  }

  testWidgets('фото → перемычки → чертёж → выдавить целиком → изменить', (t) async {
    final c = await open(t, const Size(1280, 800));
    c.acceptSketch(autoExtrude: false);
    await settle(t, c);
    final f = await file(t, 'ring.png', ringPng());
    bool? done;
    unawaited(importPicture(t.element(find.byType(EditorScreen)), c, 0, file: f).then((v) => done = v));
    await until(t, () => ready(t));
    expect(find.textContaining('Отдельных частей: 2'), findsOneWidget);
    await tap(t, 'picture.bridges');
    await until(t, () => ready(t));
    expect(find.text('Всё держится одной деталью.'), findsOneWidget);
    await shot(t, '1-window');
    await tap(t, 'picture.insert');
    await until(t, () => done != null);
    expect(done, isTrue);
    expect(c.session, isNotNull, reason: 'из модели чертёж создан сам');
    expect(c.sketchPictures.single.name, 'ring');
    expect(c.doc.getEntry(f.source), f.bytes);
    await settle(t, c);
    await shot(t, '2-sketch');

    // настроить заново: часть внутри, та же картинка
    final id = c.sketchPictures.single.id;
    c.selection.add(c.sketchPictures.single.ids.first);
    expect(c.selectedPicture?.id, id);
    expect(c.linkedToSelection, isNotEmpty);
    done = null;
    unawaited(importPicture(t.element(find.byType(EditorScreen)), c, id).then((v) => done = v));
    await until(t, () => ready(t));
    expect(find.text('Всё держится одной деталью.'), findsOneWidget, reason: 'настройки сохранились');
    await tap(t, 'picture.outer');
    await until(t, () => ready(t));
    await tap(t, 'picture.insert');
    await until(t, () => done != null);
    expect(c.sketchPictures.single.id, id);
    final n = c.sketchPictures.single.ids.length;
    c.undo();
    expect(c.sketchPictures.single.ids.length, isNot(n));

    c.acceptSketch(autoExtrude: true);
    await settle(t, c);
    if (!core!.has3d) return;
    final op = c.operation!;
    expect(op.profiles, {'sketch:${op.sketchId}/picture:$id'});
    expect(find.text('Вся картинка'), findsOneWidget);
    expect(c.highlightedSketchPicks, hasLength(1));
    await shot(t, '3-extrude');
    // одна область вместо целой картинки и обратно
    final region = c.regionIds(op.sketchId, op.profiles).single;
    c.pickOperationRegion(op.sketchId, region);
    expect(op.profiles, isEmpty);
    c.pickOperationRegion(op.sketchId, 'sketch:${op.sketchId}/picture:$id');
    expect(c.commitOperation(), isTrue);
    await settle(t, c);
    expect(c.scene!.bodies, hasLength(1));
    c.dispose();
  }, skip: skip);

  testWidgets('режим «Тень»: выбирается, толщина доходит до ядра и сохраняется', (t) async {
    final c = await open(t, const Size(1280, 800));
    final f = await file(t, 'ring.png', ringPng());
    bool? done;
    unawaited(importPicture(t.element(find.byType(EditorScreen)), c, 0, file: f).then((v) => done = v));
    await until(t, () => ready(t));
    expect(find.text('Не тоньше, мм'), findsNothing);
    await t.ensureVisible(find.text('Тень'));
    await t.tap(find.text('Тень'));
    await until(t, () => ready(t));
    final field = find.ancestor(of: find.text('Не тоньше, мм'), matching: find.byType(ValueField));
    expect(field, findsOneWidget);
    await t.enterText(find.descendant(of: field, matching: find.byType(EditableText)), '2');
    await until(t, () => ready(t));
    await shot(t, '1-shadow');
    await tap(t, 'picture.insert');
    await until(t, () => done != null);
    expect(done, isTrue);
    final o = c.sketchPictures.single.options;
    expect(o['method'], 'shadow');
    expect(o['detail'], 2);
    expect(PictureSettings.from(o).toJson()['detail'], 2);
    c.dispose();
  }, skip: skip);

  testWidgets('телефон: окно помещается, перемычка пальцем, касание области', (t) async {
    final c = await open(t, const Size(390, 780));
    final f = await file(t, 'ring.png', ringPng());
    unawaited(importPicture(t.element(find.byType(EditorScreen)), c, 0, file: f));
    await until(t, () => ready(t));
    expect(t.takeException(), isNull);
    await shot(t, '4-phone');
    final box = t.getRect(find.byKey(const ValueKey('picture.preview')));
    await tap(t, 'picture.drawBridge');
    final k = 0.92 * box.shortestSide / 100;
    await t.dragFrom(box.center + Offset(12 * k, 0), Offset(24 * k, 0), touchSlopX: 0);
    await until(t, () => ready(t) && find.text('Всё держится одной деталью.').evaluate().isNotEmpty);
    await tap(t, 'picture.drawBridge');
    // круг в середине выключить: останется кольцо, перемычка ни к чему
    await t.tapAt(box.center);
    await until(t, () => ready(t) && find.text('Вернуть выключенные области').evaluate().isNotEmpty);
    await shot(t, '5-phone-bridge');
    await tap(t, 'picture.insert');
    await until(t, () => c.sketchPictures.isNotEmpty);
    expect((c.sketchPictures.single.options['toggles'] as List), hasLength(1));
    c.dispose();
  }, skip: skip);

  testWidgets('фото на плоскости: видно в модели и под чертежом', (t) async {
    final c = await open(t, const Size(1280, 800));
    if (!core!.has3d) return;
    final own = Platform.environment['PICTURE_FILE'];
    final f = await file(t, 'ref.png', own == null ? ringPng() : File(own).readAsBytesSync());
    c.acceptSketch(autoExtrude: false);
    await settle(t, c);
    c.startImage(f, 1);
    await until(t, () => c.pictures.image(f.source) != null);
    c.setSpecValue('x', '20 mm');
    await t.pump();
    expect(c.placedImages.single.o, [20, 0, 0]);
    await shot(t, '6-place');
    expect(c.doc.getEntry(f.source), isNull, reason: 'ещё не поставили');
    expect(c.commitOperation(), isTrue);
    await settle(t, c);
    expect(c.doc.getEntry(f.source), isNotNull);
    expect(c.placedImages.single.id, isNonZero);
    c.newSketch();
    await settle(t, c);
    expect(c.sheetImages.single.center, const Vec2(20, 0));
    c.session!.addCircle(const Vec2(20, 0), 30);
    c.setTool(SketchTool.select);
    await settle(t, c);
    await shot(t, '7-under-sketch');
    final prof = c.profiles.single.id;
    c.acceptSketch(autoExtrude: false);
    c.startExtrude(c.lastSketchId, {prof});
    expect(c.commitOperation(), isTrue);
    await settle(t, c);
    await shot(t, '8-with-body');
    c.newSketch(plane: 'origin/xz');
    await settle(t, c);
    expect(c.sheetImages, isEmpty, reason: 'другая плоскость');
    c.dispose();
  }, skip: skip);

  testWidgets('вырез тенью по картинке: тень повторяет её, дыра светлая', (t) async {
    final c = await open(t, const Size(1280, 1000));
    if (!core!.has3d) return;
    c.acceptSketch(autoExtrude: false);
    final wall = c.doc.addFeature(FeatureType.primitive, {
      'shape': 'box',
      'centered': true,
      'position': [30, 0],
      'width': '4 mm',
      'length': '60 mm',
      'height': '30 mm',
    });
    final lamp = c.doc.addFeature(FeatureType.light, {'height': '36 mm', 'diameter': '0 mm'});
    c.newSketch();
    final f = await file(
      t,
      'ring.svg',
      utf8.encode(
        '<svg viewBox="0 0 100 100"><path fill-rule="evenodd" d="M10 10h80v80h-80z M30 30v40h40v-40z"/>'
        '<circle cx="50" cy="50" r="8"/></svg>',
      ),
    );
    final pic = (await t.runAsync(() => f.open(core!)))!;
    c.pictures.add(f);
    expect(c.putPicture(pic, {'width': 30.0, 'x': 65.0, 'y': 0.0, 'source': f.source}), isTrue);
    pic.close();
    await settle(t, c);
    final id = c.sketchPictures.single.id;
    expect(c.profiles, hasLength(3), reason: 'рамка, дыра, круг');
    expect(c.profiles.where((p) => p.material), hasLength(2));
    c.acceptSketch(autoExtrude: false);
    await settle(t, c);
    final sk = c.lastSketchId;

    c.startSpec(OpSpec.of(FeatureType.shadowCut)!, preset: {'loose': 'keep', 'overhangs': 'none', 'keep_bottom': '0 mm'});
    c.setSpecValue('bodies', ['body:$wall']);
    c.setSpecValue('light', 'feature:$lamp');
    await settle(t, c);
    final op = c.operation!;
    final all = find.byKey(const ValueKey('spec-profiles-all'));
    await t.ensureVisible(all);
    await t.tap(all);
    await settle(t, c);
    expect(op.values['profiles'], ['sketch:$sk/picture:$id']);
    expect(c.highlightedSketchPicks, hasLength(2));
    expect(all, findsNothing);
    // касание одной области картинки убирает только её, кнопка возвращает всё
    c.pickSketch(c.highlightedSketchPicks.last);
    expect(op.values['profiles'], hasLength(1));
    c.pickAllRegions(op.spec!.fields.firstWhere((x) => x.key == 'profiles'));
    expect(op.values['profiles'], ['sketch:$sk/picture:$id']);
    await shot(t, '10-shadow-cut');
    expect(c.commitOperation(), isTrue);
    await settle(t, c);
    final cut = c.timeline.features.last;
    expect(cut.message ?? '', isNot(contains('нечего')));
    final m = (await t.runAsync(
      () => c.doc.computeShadow({
        'lights': [lamp],
        'screen': {
          'origin': [0, 0, 0],
          'x': [1, 0, 0],
          'y': [0, 1, 0],
        },
        'rect': [40, -25, 90, 25],
        'pixels': 200,
      }),
    ))!;
    double shade(double x, double y) {
      final i = ((x - m.rect[0]) / (m.rect[2] - m.rect[0]) * m.w).floor();
      final j = ((y - m.rect[1]) / (m.rect[3] - m.rect[1]) * m.h).floor();
      return m.shade(j * m.w + i);
    }

    expect(shade(56, 0), greaterThan(0.9), reason: 'рамка');
    expect(shade(65, 9), greaterThan(0.9), reason: 'рамка сбоку');
    expect(shade(65, 0), greaterThan(0.9), reason: 'круг');
    expect(shade(61, 0), lessThan(0.1), reason: 'дыра картинки');
    expect(shade(65, 17), lessThan(0.1), reason: 'вокруг');
    await shot(t, '11-shadow-cut-done');
    c.dispose();
  }, skip: skip);

  testWidgets('своё фото: окно, чертёж, тело', (t) async {
    final c = await open(t, const Size(1280, 800));
    final path = Platform.environment['PICTURE_FILE']!;
    final f = await file(t, path, File(path).readAsBytesSync());
    unawaited(importPicture(t.element(find.byType(EditorScreen)), c, 0, file: f));
    await until(t, () => ready(t));
    await tap(t, 'picture.frame');
    await tap(t, 'picture.bridges');
    await until(t, () => ready(t));
    await shot(t, '9-own-window');
    await tap(t, 'picture.insert');
    await until(t, () => c.sketchPictures.isNotEmpty);
    await settle(t, c);
    await shot(t, '9-own-sketch');
    c.acceptSketch(autoExtrude: true);
    c.updateOperation((o) => o.distance = '3 mm');
    expect(c.commitOperation(), isTrue);
    // сложное фото считается дольше, чем ждёт settle
    await until(t, () => !c.timeline.computing);
    await settle(t, c);
    await shot(t, '9-own-body');
    c.dispose();
  }, skip: skip || Platform.environment['PICTURE_FILE'] == null);

  test('агент вставляет SVG и выдавливает его', () async {
    final doc = core!.newDocument(name: 'Агент');
    final ep = McpEndpoint(tools: ModelTools(_Host(core!, doc)).tools, instructions: kModelGuide, errorText: agentErrorText);
    Future<Map> call(String name, Map<String, Object?> args) async {
      final r = await ep.handle({'jsonrpc': '2.0', 'id': 1, 'method': 'tools/call', 'params': {'name': name, 'arguments': args}});
      final res = r!['result'] as Map;
      expect(res['isError'] ?? false, isFalse, reason: '$res');
      return jsonDecode(((res['content'] as List).first as Map)['text'] as String) as Map;
    }

    final r = await call('insert_picture', {
      'svg': '<svg viewBox="0 0 100 100"><path d="M10 10h80v80h-80z M30 30v40h40v-40z"/><circle cx="50" cy="50" r="8"/></svg>',
      'options': {'width': 50, 'bridges': {'auto': true, 'width': 2}},
      'render': false,
    });
    expect(r['pieces'], 1);
    if (core!.has3d) {
      final e = await call('add_feature', {'type': 'extrude', 'params': {'profiles': [r['profile']], 'distance': '3 mm'}});
      expect('${e['feature'] ?? e}', isNot(contains('error')));
    }
    doc.close();
  }, skip: skip);
}
