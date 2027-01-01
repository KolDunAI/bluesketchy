// Источники света и тени (0.32): окно источника, освещённый вид, расчёт тени.
// Части с настоящим ядром: BLUESKETCH_LIB=<build>/libbluesketch.so.
import 'package:bluesketch/widgets/bs_icons.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:bluesketch/agent/mcp_server.dart';
import 'package:bluesketch/agent/model_tools.dart';
import 'package:bluesketch/core/core_api.dart';
import 'package:bluesketch/core/ffi_core.dart';
import 'package:bluesketch/editor/value_field.dart';
import 'package:bluesketch/model/gpu_view.dart';
import 'package:bluesketch/model/model_view.dart';
import 'package:bluesketch/state/app_settings.dart';
import 'package:bluesketch/state/editor_controller.dart';
import 'package:bluesketch/state/op_specs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'widget_test.dart' show host;
import 'icon_finder.dart';

class _Host implements ModelToolHost {
  _Host(this.core, this.doc);
  @override
  final FfiCore core;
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
  final skip = lib == null;
  late FfiCore core;
  setUpAll(() async {
    if (lib == null) return;
    core = FfiCore.open(lib);
    await core.init();
  });

  final spec = OpSpec.of(FeatureType.light)!;

  test('типовой источник задаёт размеры, своё значение их показывает', () {
    final op = FeatureOp(
      type: FeatureType.light,
      spec: spec,
      values: spec.defaults(preset: {'kind': 'led', ...lightKind('led')}),
    );
    Iterable<String> shown() => spec.fields
        .where((f) => f.active(op.values) && f.shown?.call(op.values) != false)
        .map((f) => f.key);
    expect(op.ready, isTrue);
    expect(op.toParams(), containsPair('diameter', '5 mm'));
    expect(shown(), isNot(contains('diameter')));
    op.values.addAll(lightPreset('smd5050'));
    expect(op.toParams(), containsPair('shape', 'rect'));
    expect(op.toParams(), containsPair('beam', '120 deg'));
    op.values.addAll(lightPreset(''));
    expect(shown(), containsAll(['shape', 'width', 'length']));

    op.values
      ..['kind'] = 'candle'
      ..addAll(lightKind('candle'));
    expect(op.toParams(), containsPair('holder_diameter', '38 mm'));
    expect(op.toParams(), containsPair('height', '0 mm'));

    // телу нужна ссылка
    op.values
      ..['kind'] = 'object'
      ..addAll(lightKind('object'));
    expect(op.ready, isFalse);
    op.values['body'] = 'body:1';
    expect(op.ready, isTrue);
    expect(op.toParams().keys, isNot(contains('height')));
  });

  Future<void> computed(CoreDocument d) async {
    for (var i = 0; i < 400 && d.timeline().computing; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    expect(d.timeline().computing, isFalse);
  }

  /// Плитка 20×20×2 на высоте 10 и светодиод над ней на высоте 20.
  Future<(CoreDocument, int)> tile() async {
    final d = core.newDocument(name: 'Свет');
    d.addFeature(FeatureType.primitive, {
      'shape': 'box',
      'centered': true,
      'width': '20 mm',
      'length': '20 mm',
      'height': '2 mm',
    });
    await computed(d);
    d.addFeature(FeatureType.moveBody, {
      'bodies': ['body:${d.timeline().features.first.id}'],
      'translate': ['0 mm', '0 mm', '10 mm'],
    });
    final id = d.addFeature(FeatureType.light, {
      'height': '20 mm',
      'diameter': '1 mm',
      'beam': '120 deg',
      'screen_size': '100 mm',
    });
    await computed(d);
    return (d, id);
  }

  test('тень на плоскости: размер по подобию', () async {
    final (d, id) = await tile();
    final s = d.acquireScene();
    expect(s.lights.single.id, id);
    expect(s.lights.single.position, [0, 0, 20]);
    expect(s.lights.single.direction[2], closeTo(-1, 1e-9));
    expect(s.lights.single.place!.normal[2], closeTo(1, 1e-9));
    s.release();
    final m = await d.computeShadow({
      'rect': [-40, -40, 40, 40],
      'pixels': 160,
      'outline_pixels': 1024,
    });
    // ближний к свету край на высоте 12: тень 20 · 20 / (20 − 12) = 50 мм
    double at(double u, double v) =>
        m.shade(((v + 40) * 2).floor() * m.w + ((u + 40) * 2).floor());
    expect(at(0, 0), 1);
    expect(at(23, 0), 1);
    expect(at(27, 0), 0);
    final region =
        ((m.outlines.single['regions'] as List).single as Map)['outer'] as List;
    final xs = [for (final p in region) ((p as List)[0] as num).toDouble()];
    expect(xs.reduce(math.max), closeTo(25, 0.15));
    d.close();
  }, skip: skip);

  test('освещённый вид: тень темнее света, старый расчёт отменяется', () async {
    final (d, _) = await tile();
    final s = d.acquireScene();
    final t = s.lightTracer()!;
    final m = gpuViewMatrix(
      yaw: 0,
      pitch: math.pi / 2,
      scale: 2,
      target: const [0, 0, 0],
      pan: Offset.zero,
      center: const Offset(100, 100),
    );
    Future<Uint8List?> shot({bool fast = false}) =>
        t.render(m: m, width: 200, height: 200, w: 200, h: 200, fast: fast);
    final first = shot(), px = (await shot())!;
    expect(await first, isNull);
    int lum(double x, double y) {
      final i = ((100 - y * 2).round() * 200 + (100 + x * 2).round()) * 4;
      return px[i] + px[i + 1] + px[i + 2];
    }

    // стол рядом с плиткой: в тени и за её краем
    expect(lum(18, 0), lessThan(lum(30, 0) * 0.6));
    final last = shot(fast: true);
    t.dispose();
    await last; // ответ приходит и после dispose
    expect(await shot(), isNull);
    s.release();
    d.close();
  }, skip: skip);

  test('агент ставит свет и меряет тень', () async {
    final (d, id) = await tile();
    final ep = McpEndpoint(
      tools: ModelTools(_Host(core, d)).tools,
      instructions: '',
      errorText: agentErrorText,
    );
    Future<(String, bool, int)> call(
      String name,
      Map<String, Object?> a,
    ) async {
      final r = await ep.handle({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {'name': name, 'arguments': a},
      });
      final res = r!['result']! as Map;
      final parts = (res['content'] as List).cast<Map>();
      return (
        '${parts.first['text']}',
        res['isError'] == true,
        parts.where((p) => p['type'] == 'image').length,
      );
    }

    var (text, err, images) = await call('shadow', {});
    expect(err, isFalse, reason: text);
    expect(images, 1);
    final v = jsonDecode(text) as Map;
    expect(v['light'], id);
    final box = (v['shadow_mm'] as List).cast<num>();
    for (final (i, x) in const [-25, -25, 25, 25].indexed) {
      expect(box[i], closeTo(x, 0.5));
    }
    expect(v['point_light_outline'], {'regions': 1, 'holes': 0});
    (text, err, _) = await call('shadow', {'light': 999});
    expect(err, isTrue);
    (text, err, images) = await call('render_model', {
      'light': true,
      'width': 300,
      'height': 240,
    });
    expect(err, isFalse, reason: text);
    expect(images, 1);
    (text, err, _) = await call('describe_model', {'detail': 'summary'});
    expect((jsonDecode(text) as Map)['lights'], hasLength(1));
    await call('feature_action', {'id': id, 'action': 'delete'});
    (text, err, _) = await call('render_model', {'light': true});
    expect(err, isTrue);
    d.close();
  }, skip: skip);

  testWidgets('светодиод из окна: предпросмотр, стрелки, касание, тело', (
    t,
  ) async {
    final settings = AppSettings.memory();
    final d = core.newDocument(name: 'Свет');
    final c = EditorController(
      core: core,
      doc: d,
      path: '${Directory.systemTemp.path}/light_ui.bsk',
    );
    if (!core.has3d) return;
    Future<void> settle() async {
      for (var i = 0; i < 80; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await t.pump(const Duration(milliseconds: 50));
        if (i > 3 && !c.timeline.computing) break;
      }
    }

    c.startFirstSketch();
    c.session!.addRect(const Vec2(0, 0), const Vec2(20, 20));
    c.setTool(SketchTool.select);
    await settle();
    final prof = c.profiles.first.id;
    c.acceptSketch(autoExtrude: false);
    await settle();
    c.startExtrude(c.lastSketchId, {prof});
    c.updateOperation((o) => o.distance = '20 mm');
    expect(c.commitOperation(), isTrue);
    await settle();
    await t.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(host(c, settings));
    await settle();
    ModelView view() => t.widget<ModelView>(find.byType(ModelView));
    expect(view().display, ModelDisplay.shaded);

    c.startSpec(spec, preset: {'kind': 'led', ...lightKind('led')});
    await settle();
    expect(view().display, ModelDisplay.light);
    expect(c.operationLight?.id, 0);
    expect(c.opHandles.map((h) => h.id), [
      'light.x',
      'light.y',
      'light.height',
    ]);
    final up = c.opHandles.last;
    expect(up.at(up.value), [0, 0, 50]);
    c.dragHandle(up, 80, true);
    await settle();
    expect(c.operationLight!.position[2], 80);

    // высота с модели: от нижней грани до верхней; яркость протяжкой
    final height = find.byKey(const ValueKey('spec-height'));
    await t.ensureVisible(height);
    await t.pump();
    await t.tap(
      find.descendant(of: height, matching: findBsIcon(BsIcons.toolDimension)),
    );
    await t.pump();
    expect(find.byType(GeoPickBar), findsOneWidget);
    expect(view().onPickLight, isNull);
    final s = c.scene!;
    for (var f = 0; f < s.bodies[0].nFaces; f++) {
      final i = s.faceInfo(0, f);
      if (!i.planar || i.normal![2].abs() < .99) continue;
      c.pickInModel(
        ModelPick(PickKind.face, 0, 0, f, s.faceRef(0, f)),
      );
    }
    await settle();
    expect(c.geoPick, isNull);
    expect(c.operation!.values['height'], '20 mm');
    expect(c.operationLight!.position[2], 20);
    final lumens = find.byKey(const ValueKey('spec-lumens'));
    await t.ensureVisible(lumens);
    await t.pump();
    final before = c.operation!.values['lumens'];
    await t.drag(lumens, const Offset(60, 0));
    await settle();
    expect(c.operation!.values['lumens'], isNot(before));
    c.dragHandle(c.opHandles.last, 80, true);
    await settle();
    // на картинке вида — освещённая сцена
    for (var i = 0; i < 100; i++) {
      await settle();
      if (_lit(t)) break;
    }
    expect(_lit(t), isTrue);
    expect(c.commitOperation(), isTrue);
    await settle();

    // касание по огоньку выбирает источник, двойное открывает его окно
    final light = c.scene!.lights.single;
    t.state<ModelViewState>(find.byType(ModelView)).fitAll();
    await t.pump();
    final box = t.getRect(find.byType(ModelView));
    final p = view().camera.value.project(
      light.position[0],
      light.position[1],
      light.position[2],
      box.size.center(Offset.zero),
    );
    final at = box.topLeft + Offset(p.$1, p.$2);
    await t.tapAt(at);
    await t.pump();
    expect(c.selectedFeature, light.id);
    await t.tapAt(at);
    await settle();
    expect(c.operation?.editingFeature, light.id);
    expect(c.operation!.values['height'], '80.0 mm');

    // тот же источник — светящимся телом
    c.setSpecValue('kind', 'object');
    expect(c.operation!.ready, isFalse);
    expect(c.pickFaces, isTrue);
    c.setSpecValue('body', c.scene!.bodyRef(0));
    expect(c.commitOperation(), isTrue);
    await settle();
    expect(c.timeline.features.last.status, FeatureStatus.ok);
    expect(c.scene!.lights.single.kind, 'object');
    await t.pumpWidget(const SizedBox());
    c.dispose();
  }, skip: skip);
}

/// Готова ли освещённая картинка вида.
bool _lit(WidgetTester t) => t
    .widgetList<CustomPaint>(find.byType(CustomPaint))
    .map((w) => w.painter)
    .whereType<ScenePainter>()
    .any((p) => p.lit);
