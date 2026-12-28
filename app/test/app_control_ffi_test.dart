// Приложение целиком на настоящем ядре, управление снаружи через прокладку.
//   BLUESKETCH_LIB=… BLUESKETCH_CONTROL_DIR=<пустая папка> flutter test test/app_control_ffi_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bluesketch/app.dart';
import 'package:bluesketch/core/disk_store.dart';
import 'package:bluesketch/core/ffi_core.dart';
import 'package:bluesketch/editor/editor_screen.dart';
import 'package:bluesketch/projects/project_library.dart';
import 'package:bluesketch/state/app_settings.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  final lib = Platform.environment['BLUESKETCH_LIB'];
  final ctl = Platform.environment['BLUESKETCH_CONTROL_DIR'];
  testWidgets('проект открывается, меняется и сохраняется снаружи', (t) async {
    HttpOverrides.global = null;
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final dir = Directory.systemTemp.createTempSync('bs_ctl');
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => dir.path,
    );
    late final FfiCore core;
    await t.runAsync(() async {
      core = FfiCore.open(lib!);
      await core.init();
    });
    final library = ProjectLibrary(core: core, store: DiskStore(), dir: '${dir.path}/Projects');
    await t.pumpWidget(BlueSketchApp(core: core, settings: AppSettings.memory(), library: library));
    Future<void> beat() async {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await t.pump(const Duration(milliseconds: 60));
    }

    for (var i = 0; i < 20; i++) {
      await beat();
    }
    final log = StringBuffer();
    Future<Object?> call(String tool, [Map<String, Object?> args = const {}, bool fails = false]) async {
      ProcessResult? r;
      final sw = Stopwatch()..start();
      final f = File('${dir.path}/args.json')..writeAsStringSync(jsonEncode(args));
      await t.runAsync(() async {
        unawaited(
          Process.run(
            'node',
            ['../mcp/bluesketch_app.mjs', 'call', tool, '@${f.path}', Platform.environment['AGENT_TEST_OUT'] ?? dir.path],
            stdoutEncoding: utf8,
            stderrEncoding: utf8,
          ).then((x) => r = x),
        );
      });
      while (r == null && sw.elapsed.inSeconds < 25) {
        await beat();
      }
      expect(r, isNotNull, reason: '$tool не ответил');
      log.writeln('$tool ${sw.elapsedMilliseconds} мс');
      expect(r!.exitCode, fails ? 1 : 0, reason: '$tool: ${r!.stdout}${r!.stderr}');
      final s = '${r!.stdout}'.split('\n').where((l) => !l.trim().endsWith('.png')).join('\n');
      try {
        return jsonDecode(s);
      } on FormatException {
        return '$s${r!.stderr}';
      }
    }

    expect(await call('describe_model', {}, true), isA<String>());
    await call('open_project', {'project': File('../models/guitar-zipper-pull.bsk').absolute.path});
    expect(find.byType(EditorScreen), findsOneWidget);
    final m = await call('describe_model');
    log.writeln('$m'.substring(0, 600));
    await call('render_model', {'views': ['iso']});
    // вид и снимок окна
    var v = (await call('set_view', {'view': 'front', 'display': 'hidden_edges'}))! as Map;
    expect((v['view'], v['display'], v['mode']), ('front', 'hidden_edges', 'model'));
    final fitted = v['points_per_mm'] as num;
    final head = [0, 15, 3];
    v = (await call('set_view', {'direction': [0, 0, 5], 'center': head, 'fit': false, 'zoom': 2}))! as Map;
    expect(v['view'], 'top');
    expect(v['center'], head);
    expect(v['points_per_mm'], closeTo(fitted * 2, 0.01));
    expect(await call('set_view', {'view': 'сбоку', 'display': 'drawing'}, true), contains('front'));
    v = (await call('set_view'))! as Map;
    expect(v['display'], 'hidden_edges', reason: 'ошибка в одном поле не меняет остальное');
    v = (await call('set_view', {'view': 'iso', 'display': 'shaded'}))! as Map;
    expect(v['view'], 'iso');
    Future<(int, int)> shot(Map<String, Object?> a) async {
      final s = (await call('screenshot', a))! as Map;
      expect(s['window'], {'width': 1280, 'height': 800});
      final d = File('${Platform.environment['AGENT_TEST_OUT'] ?? dir.path}/screenshot_0.png').readAsBytesSync();
      final b = ByteData.sublistView(d);
      return (b.getUint32(16), b.getUint32(20));
    }

    expect(await shot({'region': {'x': 1000, 'y': 600, 'width': 400, 'height': 100}, 'max_size': 560}), (560, 200));
    expect(await shot({}), (1600, 1000));
    expect(await call('screenshot', {'region': {'x': 2000, 'y': 0, 'width': 10, 'height': 10}}, true), contains('вне окна'));
    await call('new_project', {'name': 'Снаружи'});
    await call('add_feature', {
      'type': 'primitive',
      'params': {'shape': 'box', 'plane': 'origin/xy', 'width': '20 mm', 'length': '10 mm', 'height': '5 mm'},
    });
    // открыт чертёж: вид возвращается к модели
    final sk = (await call('create_sketch', {
      'plane': 'origin/xy',
      'ops': [
        {'op': 'circle', 'center': [0, 0], 'd': 8},
      ],
    }))! as Map;
    final ed = t.widget<EditorScreen>(find.byType(EditorScreen)).controller;
    ed.openSketchById(((sk['sketch'] as Map?)?['id'] ?? sk['id'] ?? sk['sketch_id']) as int);
    for (var i = 0; i < 20; i++) {
      await beat();
    }
    expect(((await call('set_view'))! as Map)['mode'], 'sketch');
    v = (await call('set_view', {'view': 'right'}))! as Map;
    expect((v['mode'], v['view']), ('model', 'right'));
    await call('save_project');
    await call('close_project');
    for (var i = 0; i < 20; i++) {
      await beat(); // окно уезжает
    }
    expect(find.byType(EditorScreen), findsNothing);
    final l = (await call('list_projects'))! as Map;
    expect(l['open'], isNull);
    expect(l['projects'], hasLength(2));
    await call('open_project', {'project': 'Снаружи'});
    expect('${await call('describe_model')}', contains('ok'));
    await call('close_project');
    // тот же файл, записанный иначе, — это проект из списка, а не чужой файл
    final path = '${((l['projects'] as List).first as Map)['path']}';
    final cut = path.lastIndexOf(RegExp(r'[\\/]'));
    final other = '${path.substring(0, cut)}/./${path.substring(cut + 1)}';
    expect(((await call('open_project', {'project': other}))! as Map)['open'], containsPair('path', path));
    // он уже открыт: ничего не происходит
    final same = t.widget<EditorScreen>(find.byType(EditorScreen)).controller;
    await call('open_project', {'project': other});
    expect(t.widget<EditorScreen>(find.byType(EditorScreen)).controller, same);
    await call('close_project');
    expect(((await call('list_projects'))! as Map)['projects'], hasLength(2));
    debugPrint('$log');
    await t.pumpWidget(const SizedBox());
    await beat();
    await beat();
  }, skip: lib == null || ctl == null, timeout: const Timeout(Duration(seconds: 100)));
}
