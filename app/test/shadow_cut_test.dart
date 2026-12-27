// «Вырез тенью» в редакторе поверх настоящего ядра. Запуск:
//   BLUESKETCH_LIB=/path/to/libbluesketch.so flutter test test/shadow_cut_test.dart
import 'dart:io';
import 'dart:typed_data';

import 'package:bluesketch/core/core_api.dart';
import 'package:bluesketch/core/ffi_core.dart';
import 'package:bluesketch/editor/commands.dart';
import 'package:bluesketch/state/app_settings.dart';
import 'package:bluesketch/state/editor_controller.dart';
import 'package:bluesketch/state/op_specs.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'ffi_ui_test.dart' show settle;
import 'widget_test.dart' show host;

void main() {
  final lib = Platform.environment['BLUESKETCH_LIB'];

  test('без света и рисунка тени операция не готова', () {
    final spec = OpSpec.of(FeatureType.shadowCut)!;
    final op = FeatureOp(
      type: spec.type,
      spec: spec,
      values: spec.defaults()..['bodies'] = ['body:1'],
    );
    expect(op.ready, isFalse);
    expect(op.activePick!.key, 'light');
    op.values['light'] = 'feature:2';
    expect(op.ready, isFalse);
    expect(op.activePick!.key, 'profiles');
    op.values['profiles'] = ['sketch:3/region:a'];
    expect(op.ready, isTrue);
    expect(op.toParams()['support_gap'], '0.2 mm');
    op.values['overhangs'] = 'none';
    expect(op.toParams().containsKey('support_gap'), isFalse);
    // лофту по-прежнему нужны два профиля
    final loft = OpSpec.of(FeatureType.loft)!;
    final lo = FeatureOp(type: loft.type, spec: loft, values: loft.defaults());
    lo.values['profiles'] = ['a'];
    expect(lo.ready, isFalse);
    lo.values['profiles'] = ['a', 'b'];
    expect(lo.ready, isTrue);
  });

  testWidgets('вырез по рисунку тени: выбор, поля, готово, правка', (t) async {
    t.view.physicalSize = const Size(1280, 1600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final core = FfiCore.open(lib!);
    await core.init();
    final doc = core.newDocument(name: 'Тест');
    if (!core.has3d) return;
    // стенка 4 мм между светом и рисунком на плоскости XY
    final wall = doc.addFeature(FeatureType.primitive, {
      'shape': 'box',
      'centered': true,
      'position': [30, 0],
      'width': '4 mm',
      'length': '60 mm',
      'height': '30 mm',
    });
    doc.addFeature(FeatureType.light, {'height': '36 mm', 'diameter': '0 mm'});
    int sketch(List<List<double>> rects) {
      final id = doc.addFeature(FeatureType.sketch, {'plane': 'origin/xy'});
      final s = doc.openSketch(id);
      for (final r in rects) {
        s.addRect(Vec2(r[0], r[1]), Vec2(r[2], r[3]));
      }
      s.close(commit: true);
      return id;
    }

    final other = sketch([
      [50, -5, 60, 5],
    ]);
    final sk = sketch([
      [50, -20, 80, -4],
      [50, 4, 80, 20],
    ]);
    final c = EditorController(
      core: core,
      doc: doc,
      path: '${Directory.systemTemp.path}/shadow_cut_ui.bsk',
    );
    c.mode = EditorMode.model;
    await t.pumpWidget(host(c, AppSettings.memory()));
    await settle(t, c);
    EditorCommands(
      c,
      onAccept: () {},
      onExport: () {},
      onShortcuts: () {},
      onSettings: () {},
      onFit: () {},
      onBack: () {},
    ).shadowCut.run!();
    await settle(t, c);
    // единственное тело и свет уже подставлены, касания ждут рисунок
    final op = c.operation!;
    expect(op.values['bodies'], ['body:$wall']);
    expect(op.values['light'], startsWith('feature:'));
    expect(op.activePick!.key, 'profiles');
    expect('feature:${c.selectedLight}', op.values['light']);
    // источник можно выбрать и касанием в 3D
    final lamp = c.scene!.lights.single.id;
    c.setSpecValue('light', null);
    expect(op.activePick!.key, 'light');
    c.pickLight(lamp);
    expect(op.values['light'], 'feature:$lamp');
    expect(op.activePick!.key, 'profiles');
    expect(c.pickFaces, isFalse);
    // начало координат предлагается один раз
    expect(c.pointChoices.map((x) => x.$1), ['origin']);
    List<String> regions(int id) => [
      for (final p
          in c.pickableSketches.firstWhere((s) => s.sketchId == id).profiles)
        p.id,
    ];
    c.pickSketch(SketchPick.profile(other, regions(other).single));
    expect(op.values['profiles'], hasLength(1));
    // область другого чертежа заменяет выбор, следующая добавляется
    c.pickSketch(SketchPick.profile(sk, regions(sk).first));
    expect(op.values['profiles'], [regions(sk).first]);
    await t.pumpAndSettle();
    final all = find.byKey(const ValueKey('spec-profiles-all'));
    await t.ensureVisible(all);
    await t.tap(all);
    await t.pumpAndSettle();
    expect(op.values['profiles'], unorderedEquals(regions(sk)));
    expect(all, findsNothing);
    // поля отступов стоят парами
    double top(String k) => t.getTopLeft(find.byKey(ValueKey('spec-$k'))).dy;
    expect(top('keep_bottom'), top('keep_top'));
    expect(top('keep_left'), greaterThan(top('keep_top')));

    c.setSpecValue('area', 'light');
    c.setSpecValue('keep_bottom', '2 mm');
    expect(c.commitOperation(), isTrue);
    await settle(t, c);
    final f = c.timeline.features.last;
    expect(f.type, FeatureType.shadowCut);
    expect(f.status, FeatureStatus.ok, reason: '${c.message} ${f.message}');
    // два окна в стенке: граней больше, чем у бруска
    final si = c.scene!.bodies.indexWhere((b) => b.bodyId == wall);
    expect(c.scene!.bodies[si].nFaces, greaterThan(6));

    c.editFeature(f);
    await settle(t, c);
    expect(c.operation!.values['area'], 'light');
    expect(c.operation!.values['keep_bottom'], contains('2'));
    expect(c.operation!.values['profiles'], hasLength(2));
    expect(c.operation!.ready, isTrue);
    c.cancelOperation();
    c.dispose();
  }, skip: lib == null);

  testWidgets('картинка целиком — рисунок тени; область можно убрать', (t) async {
    t.view.physicalSize = const Size(1280, 1600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final core = FfiCore.open(lib!);
    await core.init();
    if (!core.has3d) return;
    final doc = core.newDocument(name: 'Тест');
    // пластина между светом и плоскостью XY
    final pl = doc.addFeature(FeatureType.plane, {
      'mode': 'offset',
      'refs': ['origin/xy'],
      'offset': '40 mm',
    });
    final plate = doc.addFeature(FeatureType.primitive, {
      'shape': 'box',
      'plane': 'feature:$pl',
      'centered': true,
      'width': '80 mm',
      'length': '80 mm',
      'height': '3 mm',
    });
    doc.addFeature(FeatureType.light, {'height': '80 mm', 'diameter': '0 mm'});
    // кольцо и отдельный круг: у кольца дыра — не деталь
    const n = 120;
    final px = Uint8List(n * n * 4);
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        final a = Vec2(x - 40.0, y - 60.0), b = Vec2(x - 98.0, y - 60.0);
        final ra = a.x * a.x + a.y * a.y, rb = b.x * b.x + b.y * b.y;
        final dark = ra < 900 && ra > 225 || rb < 196;
        final v = dark ? 0 : 255, i = (y * n + x) * 4;
        px[i] = px[i + 1] = px[i + 2] = v;
        px[i + 3] = 255;
      }
    }
    final sk = doc.addFeature(FeatureType.sketch, {'plane': 'origin/xy'});
    final s = doc.openSketch(sk);
    final id = s.setPicture(core.openPixels(px, n, n), {'width': 100});
    s.close(commit: true);
    final c = EditorController(
      core: core,
      doc: doc,
      path: '${Directory.systemTemp.path}/shadow_cut_picture.bsk',
    )..mode = EditorMode.model;
    await t.pumpWidget(host(c, AppSettings.memory()));
    await settle(t, c);
    c.startSpec(OpSpec.of(FeatureType.shadowCut)!);
    await settle(t, c);
    final all = find.byKey(const ValueKey('spec-profiles-all'));
    await t.ensureVisible(all);
    await t.tap(all);
    await t.pumpAndSettle();
    final whole = 'sketch:$sk/picture:$id';
    expect(c.operation!.values['profiles'], [whole]);
    expect(all, findsNothing);
    // подсвечены детали, дыра кольца — нет
    expect(c.highlightedSketchPicks, hasLength(2));
    final parts = c.regionIds(sk, {whole});
    c.pickSketch(SketchPick.profile(sk, parts.first));
    expect(c.operation!.values['profiles'], [parts.last]);
    c.pickAllRegions(c.operation!.activePick!);
    // пластина 3 мм целиком внутри отступа снизу: понятное сообщение
    expect(c.commitOperation(), isTrue);
    await settle(t, c);
    expect(c.timeline.features.last.message, contains('отступы'));
    c.editFeature(c.timeline.features.last);
    await settle(t, c);
    expect(c.operation!.values['profiles'], [whole]);
    c.setSpecValue('keep_bottom', '0 mm');
    expect(c.commitOperation(), isTrue);
    await settle(t, c);
    final f = c.timeline.features.last;
    expect(f.status, FeatureStatus.ok, reason: '${c.message} ${f.message}');
    expect(f.message, contains('перемычек для кусков: 1'));
    // свет вырезал и вокруг деталей, и дыру кольца
    final body = c.scene!.bodies.firstWhere((b) => b.bodyId == plate);
    expect(body.nFaces, greaterThan(8));
    c.dispose();
  }, skip: lib == null);
}
