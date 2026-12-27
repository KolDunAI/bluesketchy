// Иконка приложения для всех платформ из icon.png в корне проекта.
//
//   cd app
//   dart run tool/make_icons.dart
//
// Запускает flutter_launcher_icons (настройки — в pubspec.yaml) и
// исправляет его известную ошибку в ios/Runner.xcodeproj/project.pbxproj
// (подменяет ASSETCATALOG_COMPILER_GENERATE_SWIFT_ASSET_SYMBOL_EXTENSIONS
// на имя набора иконок).
import 'dart:io';

Future<void> main() async {
  final src = File('../icon.png');
  if (!src.existsSync()) {
    stderr.writeln('Нет ../icon.png: положите иконку (квадрат, от 1024 px) в корень проекта.');
    exit(1);
  }
  final r = await Process.start(Platform.resolvedExecutable, ['run', 'flutter_launcher_icons'],
      mode: ProcessStartMode.inheritStdio, runInShell: true);
  final code = await r.exitCode;
  if (code != 0) exit(code);

  final pbx = File('ios/Runner.xcodeproj/project.pbxproj');
  if (pbx.existsSync()) {
    final s = pbx.readAsStringSync();
    final fixed = s.replaceAll(
        RegExp(r'ASSETCATALOG_COMPILER_GENERATE_SWIFT_ASSET_SYMBOL_EXTENSIONS = (?!YES;|NO;)[^;]*;'),
        'ASSETCATALOG_COMPILER_GENERATE_SWIFT_ASSET_SYMBOL_EXTENSIONS = YES;');
    if (fixed != s) pbx.writeAsStringSync(fixed);
  }
  stdout.writeln('Иконки обновлены: Android, iOS, Web, Windows.');
}
