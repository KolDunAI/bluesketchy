import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';

import '../core/core_api.dart';
import '../export/blueprint_export.dart';
import '../export/model_text.dart';
import '../export/model_thumbnail.dart';
import '../export/save_file.dart';
import 'project_library.dart';

/// Действия из меню карточки проекта без открытия редактора.
enum CardAction { copyText, stl, jpg, bsk }

/// Дождаться, пока ядро досчитает открытый документ (статусы не dirty,
/// сцена готова). Не дольше [timeout].
Future<void> waitComputed(CoreDocument doc, {Duration timeout = const Duration(seconds: 60)}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    final tl = doc.timeline();
    final busy = tl.computing ||
        tl.features.any((f) => f.status == FeatureStatus.dirty || f.status == FeatureStatus.computing);
    if (!busy) return;
    await Future<void>.delayed(const Duration(milliseconds: 60));
  }
}

String _safeName(String n) {
  final s = n.trim().replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
  return s.isEmpty ? 'model' : s;
}

/// Последний чертёж модели (для JPG, когда тел нет).
int _lastSketch(CoreDocument doc) {
  final f = doc.timeline().features.where((f) => f.type == FeatureType.sketch && !f.suppressed).toList();
  return f.isEmpty ? 0 : f.last.id;
}

/// Выполнить [a] для проекта [e]; итог — сообщение для пользователя
/// (null — отменено).
Future<String?> runCardAction(ProjectLibrary library, ProjectEntry e, CardAction a) async {
  final core = library.core;
  if (a == CardAction.bsk) {
    // файл библиотеки уже сохранён целиком (история, кэш, превью) — копируем как есть
    try {
      final path = await saveProjectFile(e.path, _safeName(e.info.name));
      return path == null ? null : 'Файл проекта сохранён: $path';
    } on Object catch (x) {
      return 'Не удалось сохранить файл проекта: $x';
    }
  }
  final (doc, _) = await core.open(e.path);
  try {
    await waitComputed(doc);
    final name = _safeName(e.info.name);
    switch (a) {
      case CardAction.copyText:
        await Clipboard.setData(ClipboardData(text: modelText(doc, apiVersion: core.apiVersion)));
        return 'Текст модели скопирован';
      case CardAction.jpg:
        const size = Size(2400, 1600);
        ui.Picture? pic;
        if (core.has3d) pic = (await modelIsoPicture(doc, size, stroke: 3))?.$1;
        if (pic == null) {
          final id = _lastSketch(doc);
          if (id == 0) return 'В проекте нет ни тел, ни чертежей';
          pic = sketchPicture(doc.sketchSnapshot(id), doc.sketchDimensions(id), size);
        }
        final bytes = await pictureToJpeg(pic, size.width.toInt(), size.height.toInt());
        pic.dispose();
        final path = await saveImageBytes(bytes, '$name.jpg');
        return path == null ? null : 'JPG сохранён: $path';
      case CardAction.bsk:
        return null; // выше
      case CardAction.stl:
        var bodies = 0;
        if (core.has3d) {
          final sc = doc.acquireScene();
          bodies = sc.bodies.length;
          sc.release();
        }
        if (bodies == 0) {
          return 'В проекте нет тел для STL';
        }
        final path = await pickStlTarget(name);
        if (path == null) return null;
        final done = Completer<int>();
        late final StreamSubscription<CoreEvent> sub;
        var job = -1;
        final early = <CoreEvent>[];
        sub = core.events.where((x) => x.docId == doc.id && x.kind == CoreEventKind.jobDone).listen((x) {
          if (job < 0) {
            early.add(x);
          } else if (x.a == job && !done.isCompleted) {
            done.complete(x.b);
          }
        });
        try {
          job = doc.exportStl(path, const StlOptions());
          for (final x in early) {
            if (x.a == job && !done.isCompleted) done.complete(x.b);
          }
          final st = CoreStatus.of(await done.future.timeout(const Duration(minutes: 5)));
          if (st != CoreStatus.ok) return 'Не удалось сохранить STL (${st.name})';
          await shareFile(path, 'model/stl');
          return 'STL сохранён: $path';
        } finally {
          await sub.cancel();
        }
    }
  } on CoreException catch (x) {
    return 'Ошибка: ${x.message}';
  } on TimeoutException {
    return 'Ядро не успело — попробуйте открыть проект';
  } finally {
    doc.close();
  }
}
