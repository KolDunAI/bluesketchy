// Покраска (0.30): правила, план печати, окно, инструменты агента, видеокарта.
//   BLUESKETCH_LIB=<bluesketch.dll> flutter test test/paint_test.dart
// PAINT_MODEL=<file.bsk> и PAINT_OUT=<папка> — снимки на настоящей модели.
import 'package:bluesketch/widgets/bs_icons.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:bluesketch/agent/mcp_server.dart';
import 'package:bluesketch/agent/model_tools.dart';
import 'package:bluesketch/core/core_api.dart';
import 'package:bluesketch/core/ffi_core.dart';
import 'package:bluesketch/editor/editor_screen.dart';
import 'package:bluesketch/editor/paint_panel.dart';
import 'package:bluesketch/editor/value_field.dart';
import 'package:bluesketch/state/geo_pick.dart';
import 'package:bluesketch/state/op_specs.dart';
import 'package:bluesketch/theme/app_theme.dart';
import 'package:bluesketch/theme/palette.dart';
import 'package:bluesketch/widgets/glass.dart';
import 'package:bluesketch/model/gpu_view.dart';
import 'package:bluesketch/model/model_view.dart';
import 'package:bluesketch/state/app_settings.dart';
import 'package:bluesketch/state/editor_controller.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'ffi_ui_test.dart' show settle;
import 'widget_test.dart' show host;
import 'icon_finder.dart';

/// Как [host], но с настоящим шрифтом — для снимков.
Widget shot(EditorController c, Brightness b) {
  final p = b == Brightness.light ? GlassPalette.light : GlassPalette.dark;
  final t = buildTheme(p);
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: t.copyWith(textTheme: t.textTheme.apply(fontFamily: 'Shot')),
    home: GlassScope(
      palette: p,
      child: EditorScreen(controller: c, settings: AppSettings.memory(), onClose: () {}, onExport: (_) {}),
    ),
  );
}

class _Host implements ModelToolHost {
  _Host(this.core, this.doc, this.dir);
  @override
  final FfiCore core;
  @override
  CoreDocument? doc;
  final Directory dir;
  @override
  bool get has3d => core.has3d;
  @override
  Stream<CoreEvent> get events => core.events;
  @override
  void beforeEdit() {}
  @override
  void afterEdit() {}
  @override
  Future<String> outputDir() async => dir.path;
  @override
  Future<Uint8List> readPicture(String path) => File(path).readAsBytes();
}

/// Прямоугольник 10 × 20 × [h] с основанием на z = 0, операция «box».
int _box(CoreDocument d, String h) => d.addFeature(FeatureType.primitive, {
  'shape': 'box',
  'plane': 'origin/xy',
  'width': '10 mm',
  'depth': '20 mm',
  'height': h,
});

Future<void> _ready(CoreDocument d) async {
  for (var i = 0; i < 600 && d.timeline().computing; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  final lib = Platform.environment['BLUESKETCH_LIB'];
  final out = Platform.environment['PAINT_OUT'];
  final model = Platform.environment['PAINT_MODEL'];
  final skip = lib == null;
  FfiCore? core;
  setUpAll(() async {
    if (lib == null) return;
    core = FfiCore.open(lib);
    await core!.init();
  });

  test('новое правило закрывает прежние, которые больше не видны', () {
    const face = PaintRule.face('face:3/f3.end', 1);
    const feature = PaintRule.feature(3, 2);
    var r = paintOver(const [face, feature], const [PaintRule.feature(3, 5)]);
    expect([for (final x in r) x.rgb], [1, 5]);
    r = paintOver(const [face, feature], const [PaintRule.body('body:3', 7)]);
    expect([for (final x in r) x.kind], [PaintKind.feature, PaintKind.body]);
    r = paintOver(const [face, PaintRule.face('face:4/f4.end', 1)], const [PaintRule.body('body:3', 7)]);
    expect(r, hasLength(2));
    expect(paintOver(r, const [PaintRule.all(null)]), isEmpty);
    expect(paintOver(r, const [PaintRule.all(3)]), hasLength(1));
    expect(PaintRule.parseHex('c0c5cc'), 0xC0C5CC);
    expect(PaintRule.parseHex('red'), isNull);
    expect(PaintRule.hex(0x16181C), '#16181C');
  });

  test('план печати: смены материала по высоте и внутри слоя', () async {
    final d = core!.newDocument(name: 'Покраска');
    final id = _box(d, '3 mm');
    await _ready(d);
    PrintPlan plan() {
      final s = d.acquireScene();
      final p = PrintPlan.of(s.bodies);
      s.release();
      return p;
    }

    expect(d.timeline().features.single.status.wire, 'ok');
    expect(plan().changes, isEmpty);
    expect(plan().layers, 15);
    d.setPaint(const [
      PaintRule.all(0xFFFFFF),
      PaintRule.height('1.8', '2.4', 0x16181C),
      PaintRule.height('2.4', null, 0xC0C5CC),
    ]);
    await _ready(d);
    var p = plan();
    expect([for (final c in p.changes) (c.z * 10).round()], [18, 24]);
    expect(p.colors, [0xFFFFFFFF, 0x16181CFF, 0xC0C5CCFF]);
    expect(p.mixedLayers, 0);

    // одна стенка другого цвета: смена в каждом слое
    final s = d.acquireScene();
    late String side;
    for (var f = 0; f < s.bodies.single.nFaces; f++) {
      if ((s.faceInfo(0, f).normal?[2] ?? 1).abs() < .1) side = s.faceRef(0, f);
    }
    s.release();
    d.setPaint([const PaintRule.all(0xFFFFFF), PaintRule.face(side, 0xFF0000)]);
    await _ready(d);
    p = plan();
    expect(p.mixedLayers, 15);
    expect(p.changes.length, 15);
    expect(d.paint().last.used, isTrue);
    d.setPaint([PaintRule.feature(id + 100, 1)]);
    expect(d.paint().single.used, isFalse);
    d.close();
  }, skip: skip);

  test('агент красит, видит смены материала и сохраняет 3MF', () async {
    final dir = Directory.systemTemp.createTempSync('bs_paint');
    final d = core!.newDocument(name: 'Агент');
    final ep = McpEndpoint(
      tools: ModelTools(_Host(core!, d, dir)).tools,
      instructions: '',
      errorText: agentErrorText,
    );
    Future<(Object?, bool)> call(String name, Map<String, Object?> a) async {
      final r = await ep.handle({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {'name': name, 'arguments': a},
      });
      final res = r!['result']! as Map;
      final text = ((res['content'] as List).first as Map)['text'] as String;
      Object? v = text;
      try {
        v = jsonDecode(text);
      } on FormatException {
        // текст ошибки
      }
      return (v, res['isError'] == true);
    }

    final id = _box(d, '3 mm');
    await call('set_parameter', {'name': 'base_t', 'expr': '1.8 mm'});
    var (v, err) = await call('paint', {
      'rules': [
        {'color': 'white', 'all': true},
        {'color': '#16181c', 'from': 'base_t', 'to': 'base_t + 0.6 mm'},
        {'color': 'silver', 'from': 2.4},
      ],
      'render': true,
    });
    expect(err, isFalse, reason: '$v');
    final print = (v! as Map)['print'] as Map;
    expect(print['material_changes'], 2);
    expect([for (final c in print['changes_at'] as List) (c as Map)['z']], [1.8, 2.4]);
    expect(((v as Map)['rules'] as List)[1]['to_mm'], 2.4);
    (v, err) = await call('paint', {
      'rules': [
        {'color': 'red', 'feature': [id]},
        {'color': 'none', 'ref': 'body:$id'},
      ],
    });
    expect(err, isFalse, reason: '$v');
    expect((v! as Map)['rules'], hasLength(5));
    for (final bad in [
      {'feature': 1},
      {'color': 'red'},
      {'color': 'glitter', 'all': true},
      {'color': 'red', 'ref': 'edge:1/a'},
      {'color': 'red', 'from': 'nope'},
    ]) {
      expect((await call('paint', {'rules': [bad]})).$2, isTrue, reason: '$bad');
    }
    expect(d.paint(), hasLength(5));
    (v, err) = await call('export_3mf', {'name': '../x.3mf'});
    expect(err, isFalse, reason: '$v');
    final f = File((v! as Map)['3mf'] as String);
    expect(f.parent.path, dir.path);
    expect(f.path.endsWith('.3mf') && !f.path.endsWith('.3mf.3mf'), isTrue);
    expect(f.lengthSync(), greaterThan(500));
    (v, err) = await call('paint', {'clear': true});
    expect((v! as Map)['rules'], isEmpty);
    d.close();
    dir.deleteSync(recursive: true);
  }, skip: skip);

  test('видеокарта и процессор красят одинаково, выбор поверх цвета', () async {
    GpuView.disabled = false;
    GpuView.debugReset();
    if (GpuView.instance == null) {
      markTestSkipped('видеокарты нет: ${GpuView.info}');
      return;
    }
    final d = core!.newDocument(name: 'GPU');
    final id = _box(d, '12 mm');
    d.setPaint(const [
      PaintRule.all(0x2E8B57),
      PaintRule.height('4', '8', 0xC8102E),
    ]);
    await _ready(d);
    final s = d.acquireScene();
    final b = s.bodies.single;
    final cam = Camera(target: [for (var i = 0; i < 3; i++) (b.bboxMin[i] + b.bboxMax[i]) / 2], scale: 14);
    Map<String, int> count(Uint8List px) {
      final n = {'red': 0, 'green': 0, 'other': 0};
      for (var i = 0; i < px.length; i += 4) {
        if (px[i + 3] == 0) continue;
        final k = px[i] > px[i + 1] * 2 && px[i] > px[i + 2] * 2
            ? 'red'
            : px[i + 1] > px[i] * 1.5
            ? 'green'
            : 'other';
        n[k] = n[k]! + 1;
      }
      return n;
    }

    final k = FaceKey(s, cam, const Size(500, 400), 1, const []);
    final cpu = count(rasterFaces(k)), gpu = count(gpuRasterFaces(k)!);
    expect(cpu['red'], greaterThan(3000));
    expect(cpu['green'], greaterThan(3000));
    for (final c in ['red', 'green']) {
      expect(gpu[c]! / cpu[c]!, closeTo(1, .03), reason: '$c: $cpu $gpu');
    }
    final sel = FaceKey(s, cam, const Size(500, 400), 1, [ModelPick(PickKind.body, id, 0, -1, 'body:$id')]);
    expect(count(gpuRasterFaces(sel)!)['red'], lessThan(300));
    expect(count(gpuRasterFaces(k)!)['red'], gpu['red'], reason: 'цвет вернулся после снятия выбора');
    s.release();
    d.close();
  }, skip: skip);

  EditorController editor(CoreDocument d) {
    final c = EditorController(core: core!, doc: d, path: '${Directory.systemTemp.path}/paint_ui.bsk');
    // модель без чертежей приложение открывает с нового чертежа
    final empty = d.timeline().features.every((f) => f.type != FeatureType.sketch);
    empty ? c.mode = EditorMode.model : c.startFirstSketch();
    return c;
  }

  testWidgets('окно: объект, операция, грань, высота, снять', (t) async {
    t.view.physicalSize = const Size(1280, 1100);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final d = core!.newDocument(name: 'Окно');
    final id = _box(d, '10 mm');
    final c = editor(d);
    await t.pumpWidget(host(c, AppSettings.memory()));
    await settle(t, c);
    c.startPainting();
    await t.pumpAndSettle();
    expect(find.byType(PaintPanel), findsOneWidget);
    final apply = find.byKey(const ValueKey('paint-apply'));
    Future<void> tap(Finder f) async {
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await settle(t, c);
    }

    // объект: касание грани годится
    final face = c.scene!.faceRef(0, 0);
    ModelPick pick() => ModelPick(PickKind.face, id, 0, 0, face);
    await tap(apply);
    expect(c.paintRules, isEmpty, reason: 'ничего не выбрано');
    c.modelPicks = [pick()];
    c.setPaintKind(PaintKind.body);
    await t.pumpAndSettle();
    await tap(apply);
    expect(c.paintRules.single.ref, 'body:$id');
    expect(c.paintRules.single.rgb, kPaintColors.first.$1);
    expect(c.modelPicks, isEmpty);

    await tap(find.byKey(const ValueKey('paint-feature')));
    c.modelPicks = [pick()];
    c.setPaintKind(PaintKind.feature);
    await t.pumpAndSettle();
    await tap(find.byTooltip('Чёрный'));
    await tap(apply);
    expect(c.paintRules.last.feature, id);

    c.modelPicks = [pick()];
    await tap(find.byKey(const ValueKey('paint-face')));
    await tap(apply);
    expect(c.paintRules.last.ref, face);

    await tap(find.byKey(const ValueKey('paint-height')));
    await t.enterText(find.widgetWithText(TextField, 'От, мм'), '4');
    await tap(find.byTooltip('Белый'));
    await tap(apply);
    expect(c.paintRules.last.from, '4');
    expect(c.paintRules.last.to, isNull);
    expect(c.paintRules, hasLength(4));
    expect(find.textContaining('Смен материала'), findsOneWidget);
    // протяжка по полю меняет число: мышью и пальцем, в любом месте поля
    final from = find.widgetWithText(TextField, 'От, мм');
    final to = find.widgetWithText(TextField, 'До, мм');
    String text(Finder f) => t.widget<TextField>(f).controller!.text;
    await t.ensureVisible(from);
    await t.pumpAndSettle();
    await t.drag(from, const Offset(40, 0), kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    expect(double.parse(text(from)), inInclusiveRange(4.5, 5.0));
    await t.enterText(from, '4');
    await t.drag(from, const Offset(-60, 0));
    await t.pumpAndSettle();
    expect(double.parse(text(from)), inInclusiveRange(2.5, 3.5));
    // пустое «До» начинается с верха модели (10 мм)
    await t.drag(to, const Offset(-60, 0));
    await t.pumpAndSettle();
    expect(double.parse(text(to)), inInclusiveRange(1, 9.9));
    // касание по-прежнему ставит курсор, формула не трогается
    await t.tap(to);
    await t.pumpAndSettle();
    expect(t.widget<EditableText>(find.descendant(of: to, matching: find.byType(EditableText))).focusNode.hasFocus, isTrue);
    await t.enterText(to, 'h/2');
    await t.drag(to, const Offset(60, 0));
    await t.pumpAndSettle();
    expect(text(to), 'h/2');
    await t.enterText(to, '');
    // ошибка формулы видна, правила прежние
    await t.enterText(find.widgetWithText(TextField, 'От, мм'), 'нет_такого');
    await tap(apply);
    expect(c.message, isNotNull);
    expect(c.paintRules, hasLength(4));

    c.undo();
    await settle(t, c);
    expect(c.paintRules, hasLength(3));
    await tap(find.descendant(of: find.byType(PaintPanel), matching: findBsIcon(BsIcons.delete)).first);
    expect(c.paintRules, hasLength(2));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(c.painting, isFalse);
    expect(find.byType(PaintPanel), findsNothing);
    expect(t.takeException(), isNull);
    c.dispose();
  }, skip: skip);

  testWidgets('высота: от грани до точки, на расстояние, правка правила', (t) async {
    t.view.physicalSize = const Size(1280, 1300);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final d = core!.newDocument(name: 'Диапазон');
    final id = _box(d, '10 mm');
    final c = editor(d);
    await t.pumpWidget(host(c, AppSettings.memory()));
    await settle(t, c);
    c.startPainting(kind: PaintKind.height);
    await t.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await settle(t, c);
    }

    ModelPick face(double z) {
      final s = c.scene!;
      for (var f = 0; f < s.bodies[0].nFaces; f++) {
        final i = s.faceInfo(0, f);
        if (i.planar && i.normal![2].abs() > .99 && (i.origin![2] - z).abs() < 1e-6) {
          return ModelPick(PickKind.face, id, 0, f, s.faceRef(0, f));
        }
      }
      throw StateError('нет грани $z');
    }

    final apply = find.byKey(const ValueKey('paint-apply'));
    await tap(find.byKey(const ValueKey('paint-pick-from')));
    expect(find.byType(GeoPickBar), findsOneWidget);
    c.pickInModel(face(0));
    await t.pumpAndSettle();
    expect(find.byType(GeoPickBar), findsNothing);
    expect(c.highlighted.single.ref, face(0).ref);
    // точка: кандидаты — вершины тела
    await tap(find.byKey(const ValueKey('paint-pick-to')));
    await tap(find.byKey(const ValueKey('geo-point')));
    expect(c.pickFaces, isFalse);
    c.pickAxis(c.axisCandidates.firstWhere((l) => l.ref.startsWith('vertex:') && l.a[2] > 9));
    await t.pumpAndSettle();
    await tap(apply);
    expect(c.message, isNull);
    expect((c.paintRules.single.fromValue, c.paintRules.single.toValue), (0.0, 10.0));
    // правило открывается в полях и меняется на месте
    await tap(find.textContaining('От грани'));
    await tap(find.text('На расстояние'));
    await tap(apply);
    expect(find.text('Введите расстояние'), findsOneWidget);
    await t.enterText(find.widgetWithText(TextField, 'Расстояние, мм'), '3');
    await tap(apply);
    expect((c.paintRules.single.fromValue, c.paintRules.single.toValue), (0.0, 3.0));
    // Esc отменяет только выбор
    await tap(find.byKey(const ValueKey('paint-pick-from')));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(c.geoPick, isNull);
    expect(c.painting, isTrue);
    c.stopPainting();

    // то же поле в операции: расстояние между двумя гранями
    c.startSpec(OpSpec.of(FeatureType.primitive)!);
    await t.pumpAndSettle();
    final width = find.byKey(const ValueKey('spec-width'));
    await tap(find.descendant(of: width, matching: findBsIcon(BsIcons.toolDimension)));
    c.setGeoKind(GeoKind.face);
    c.pickInModel(face(0));
    c.pickInModel(face(10));
    await t.pumpAndSettle();
    expect(c.operation!.values['width'], '10 mm');
    await t.drag(width, const Offset(-60, 0));
    await t.pumpAndSettle();
    expect(c.operation!.values['width'], isNot('10 mm'));
    expect(t.takeException(), isNull);
    c.cancelOperation();
    c.dispose();
  }, skip: skip);

  for (final (name, size, b) in const [
    ('wide', Size(1440, 1000), Brightness.light),
    ('phone', Size(412, 915), Brightness.dark),
    ('square', Size(700, 700), Brightness.light),
  ]) {
    testWidgets('окно помещается и снимок: $name', (t) async {
      t.view.physicalSize = size * 2;
      t.view.devicePixelRatio = 2;
      addTearDown(t.view.reset);
      if (out != null) {
        await t.runAsync(() async {
          Future<void> font(String family, String path) async {
            final f = File(path);
            if (!f.existsSync()) return;
            final data = f.readAsBytesSync();
            await (FontLoader(family)..addFont(Future.value(ByteData.sublistView(data)))).load();
          }

          await font('Shot', r'C:\Windows\Fonts\segoeui.ttf');
          final root = File(Platform.resolvedExecutable).parent.parent.parent.parent.path;
          for (final p in ['$root/artifacts/material_fonts/MaterialIcons-Regular.otf', '$root/cache/artifacts/material_fonts/MaterialIcons-Regular.otf']) {
            await font('MaterialIcons', p);
          }
        });
      }
      late CoreDocument d;
      await t.runAsync(() async {
        if (model != null) {
          (d, _) = await core!.open(model);
        } else {
          d = core!.newDocument(name: 'Снимок');
          _box(d, '3 mm');
        }
        await _ready(d);
      });
      final c = editor(d);
      final key = GlobalKey();
      await t.pumpWidget(RepaintBoundary(key: key, child: out == null ? host(c, AppSettings.memory(), b: b) : shot(c, b)));
      await settle(t, c);
      c.startPainting(kind: PaintKind.height);
      await settle(t, c);
      // «от» — тело, «до» ждёт выбора: полоса выбора тоже должна поместиться
      Future<void> pick(String k) async {
        await t.ensureVisible(find.byKey(ValueKey(k)));
        await t.pumpAndSettle();
        await t.tap(find.byKey(ValueKey(k)));
        await settle(t, c);
      }

      c.setPaint(const [
        PaintRule.all(0xF5F5F2),
        PaintRule.height('1.8', '2.4', 0x16181C),
        PaintRule.height('2.4', null, 0xC0C5CC),
      ]);
      await settle(t, c);
      await pick('paint-pick-from');
      c.setGeoKind(GeoKind.object);
      c.pickInModel(ModelPick(PickKind.face, c.scene!.bodies[0].bodyId, 0, 0, c.scene!.faceRef(0, 0)));
      await settle(t, c);
      await pick('paint-pick-to');
      for (var i = 0; i < 6; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
        await t.pump(const Duration(milliseconds: 60));
      }
      expect(t.takeException(), isNull);
      // на телефоне окно на время выбора спрятано
      expect(find.byType(PaintPanel), name == 'phone' ? findsNothing : findsOneWidget);
      c.cancelGeoPick();
      await settle(t, c);
      expect(find.byType(PaintPanel), findsOneWidget);
      expect(t.takeException(), isNull);
      if (out != null) {
        await t.runAsync(() async {
          final im = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: 2);
          final png = await im.toByteData(format: ui.ImageByteFormat.png);
          File('$out/paint_$name.png').writeAsBytesSync(png!.buffer.asUint8List());
        });
      }
      c.dispose();
    }, skip: skip);
  }
}
