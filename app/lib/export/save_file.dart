import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

/// Картинку — в JPEG: растеризация на GPU, кодирование в фоновом изоляте.
Future<Uint8List> pictureToJpeg(ui.Picture pic, int w, int h, {int quality = 92, double? dpi}) async {
  final image = await pic.toImage(w, h);
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  final rgba = data!.buffer.asUint8List();
  final out = await Isolate.run(() {
    final im = img.Image.fromBytes(width: w, height: h, bytes: rgba.buffer, numChannels: 4);
    return img.encodeJpg(im, quality: quality);
  });
  if (dpi != null) setJpegDpi(out, dpi);
  return out;
}

/// Записать плотность (точек на дюйм) в заголовок JFIF: программы
/// просмотра и печати берут из него физический размер картинки.
void setJpegDpi(Uint8List jpg, double dpi) {
  final d = dpi.round().clamp(1, 65535);
  for (var i = 2; i + 14 < jpg.length && i < 64; i++) {
    if (jpg[i] == 0x4A && jpg[i + 1] == 0x46 && jpg[i + 2] == 0x49 && jpg[i + 3] == 0x46 && jpg[i + 4] == 0) {
      jpg[i + 7] = 1; // точки на дюйм
      jpg[i + 8] = d >> 8;
      jpg[i + 9] = d & 0xFF;
      jpg[i + 10] = d >> 8;
      jpg[i + 11] = d & 0xFF;
      return;
    }
  }
}

/// Картинку — в PNG с прозрачностью (лист с прозрачным фоном).
Future<Uint8List> pictureToPng(ui.Picture pic, int w, int h) async {
  final image = await pic.toImage(w, h);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

/// Сохранить JPEG: на ПК — системный диалог «Сохранить как», на телефоне —
/// папка приложения Export/ (SAF и «Поделиться» — следующий шаг).
/// null — пользователь отменил диалог.
Future<String?> saveJpegBytes(Uint8List bytes, String fileName) => saveImageBytes(bytes, fileName);

/// Сохранить картинку (JPEG или PNG — по расширению [fileName]).
Future<String?> saveImageBytes(Uint8List bytes, String fileName) async {
  if (kIsWeb) return null;
  final png = fileName.toLowerCase().endsWith('.png');
  final ext = png ? 'png' : 'jpg';
  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    final loc = await getSaveLocation(
      suggestedName: fileName,
      acceptedTypeGroups: [
        png
            ? const XTypeGroup(label: 'PNG', extensions: ['png'])
            : const XTypeGroup(label: 'JPEG', extensions: ['jpg', 'jpeg']),
      ],
    );
    if (loc == null) return null;
    var path = loc.path;
    // диалог Windows может вернуть имя без расширения
    final lower = path.toLowerCase();
    if (!(png ? lower.endsWith('.png') : lower.endsWith('.jpg') || lower.endsWith('.jpeg'))) path = '$path.$ext';
    await File(path).writeAsBytes(bytes, flush: true);
    return path;
  }
  final dir = await getApplicationDocumentsDirectory();
  final d = Directory('${dir.path}/Export');
  await d.create(recursive: true);
  final path = '${d.path}/$fileName';
  await File(path).writeAsBytes(bytes, flush: true);
  // Android/iOS: папка приложения пользователю не видна — системное окно
  // «Поделиться»: сохранить в «Загрузки», на диск, отправить
  await shareFile(path, png ? 'image/png' : 'image/jpeg');
  return path;
}

/// Системное окно «Поделиться» для готового файла (телефон, планшет).
Future<void> shareFile(String path, String mime) async {
  if (kIsWeb || !(Platform.isAndroid || Platform.isIOS)) return;
  try {
    await SharePlus.instance.share(ShareParams(files: [XFile(path, mimeType: mime)]));
  } on Object {
    // окно не открылось — файл всё равно сохранён в папке приложения
  }
}

/// Куда писать STL: на ПК — системный диалог «Сохранить как» (или выбор
/// папки, если файл на каждое тело), на телефоне — папка приложения
/// Export/. null — пользователь отменил диалог.
Future<String?> pickStlTarget(String baseName, {bool perBody = false, String ext = 'stl'}) async {
  if (kIsWeb) return null;
  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    if (perBody) return getDirectoryPath(confirmButtonText: 'Сохранить сюда');
    final loc = await getSaveLocation(
      suggestedName: '$baseName.$ext',
      acceptedTypeGroups: [XTypeGroup(label: ext.toUpperCase(), extensions: [ext])],
    );
    if (loc == null) return null;
    final p = loc.path;
    return p.toLowerCase().endsWith('.$ext') ? p : '$p.$ext';
  }
  final dir = await getApplicationDocumentsDirectory();
  final d = Directory('${dir.path}/Export${perBody ? '/$baseName' : ''}');
  await d.create(recursive: true);
  return perBody ? d.path : '${d.path}/$baseName.$ext';
}

/// Сохранить текст (.txt, UTF-8): на ПК — «Сохранить как», на телефоне —
/// папка приложения и окно «Поделиться». null — отменено.
Future<String?> saveTextFile(String text, String fileName) async {
  if (kIsWeb) return null;
  final bytes = Uint8List.fromList(utf8.encode(text));
  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    final loc = await getSaveLocation(
      suggestedName: fileName,
      acceptedTypeGroups: const [XTypeGroup(label: 'Текст', extensions: ['txt'])],
    );
    if (loc == null) return null;
    var path = loc.path;
    if (!path.toLowerCase().endsWith('.txt')) path = '$path.txt';
    await File(path).writeAsBytes(bytes, flush: true);
    return path;
  }
  final dir = await getApplicationDocumentsDirectory();
  final d = Directory('${dir.path}/Export');
  await d.create(recursive: true);
  final path = '${d.path}/$fileName';
  await File(path).writeAsBytes(bytes, flush: true);
  await shareFile(path, 'text/plain');
  return path;
}


/// Файл проекта .bsk наружу (передать модель другому устройству, ИИ через
/// MCP, в архив): на ПК — «Сохранить как», на телефоне — копия в папке
/// приложения Export/ и окно «Поделиться». null — отменено.
Future<String?> saveProjectFile(String srcPath, String fileName) async {
  if (kIsWeb) return null;
  if (!fileName.toLowerCase().endsWith('.bsk')) fileName = '$fileName.bsk';
  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    final loc = await getSaveLocation(
      suggestedName: fileName,
      acceptedTypeGroups: const [XTypeGroup(label: 'Проект BlueSketch', extensions: ['bsk'])],
    );
    if (loc == null) return null;
    var path = loc.path;
    if (!path.toLowerCase().endsWith('.bsk')) path = '$path.bsk';
    await File(srcPath).copy(path);
    return path;
  }
  final dir = await getApplicationDocumentsDirectory();
  final d = Directory('${dir.path}/Export');
  await d.create(recursive: true);
  final path = '${d.path}/$fileName';
  await File(srcPath).copy(path);
  await shareFile(path, 'application/octet-stream');
  return path;
}

/// Выбрать файл проекта .bsk для импорта. На Android и iOS у .bsk нет
/// MIME-типа, поэтому фильтр там не ставим: файл проверяет ядро.
Future<XFile?> pickProjectFile() async {
  if (kIsWeb) return null;
  final desktop = Platform.isWindows || Platform.isLinux || Platform.isMacOS;
  return openFile(
    acceptedTypeGroups: [
      desktop
          ? const XTypeGroup(label: 'Проект BlueSketch', extensions: ['bsk'])
          : const XTypeGroup(label: 'Проект BlueSketch'),
    ],
    confirmButtonText: 'Импортировать',
  );
}
