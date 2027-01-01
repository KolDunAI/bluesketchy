import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:glass_ui/glass_ui.dart' show GlassLight;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'app.dart';
import 'core/core_api.dart';
import 'core/disk_store.dart';
import 'core/ffi_core.dart';
import 'core/mock_core.dart';
import 'projects/project_library.dart';
import 'state/app_settings.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  _hideStatusBar();
  final settings = await AppSettings.load();
  // блики на кнопках идут за наклоном телефона; в лёгком режиме их нет
  void tilt() => settings.lightMode
      ? GlassLight.instance.disableTilt()
      : GlassLight.instance.enableTilt();
  tilt();
  settings.addListener(tilt);

  FileStore store;
  String dir;
  if (kIsWeb) {
    store = MemoryStore();
    dir = '/projects';
  } else {
    store = DiskStore();
    dir = '${(await getApplicationSupportDirectory()).path}/Projects';
  }
  final core = _loadCore(store);
  await core.init(lowMemory: settings.lightMode);
  final library = ProjectLibrary(core: core, store: store, dir: dir);

  runApp(BlueSketchApp(core: core, settings: settings, library: library));
}

/// Настоящее ядро (libbluesketch рядом с приложением), а если его нет —
/// заглушка с тем же контрактом. `--dart-define=BLUESKETCH_MOCK=true`
/// принудительно включает заглушку.
BlueSketchCore _loadCore(FileStore store) {
  const forceMock = bool.fromEnvironment('BLUESKETCH_MOCK');
  if (!kIsWeb && !forceMock) {
    try {
      final core = FfiCore.open();
      debugPrint('BlueSketch: ядро API ${core.apiVersion}, 3D: ${core.has3d}');
      return core;
    } catch (e) {
      debugPrint('BlueSketch: ядро не загружено ($e), работает заглушка');
      MockCore.fallbackReason = '$e';
    }
  }
  return MockCore(io: store);
}

/// Телефон и планшет: без строки состояния (время, уведомления) — больше
/// места под интерфейс. Навигационная полоса остаётся. Если система
/// показала строку (свайп сверху, клавиатура), через пару секунд прячем
/// снова.
void _hideStatusBar() {
  if (kIsWeb) return;
  if (defaultTargetPlatform != TargetPlatform.android && defaultTargetPlatform != TargetPlatform.iOS) return;
  void apply() => SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: const [SystemUiOverlay.bottom]);
  apply();
  SystemChrome.setSystemUIChangeCallback((visible) async {
    if (visible) {
      await Future<void>.delayed(const Duration(seconds: 2));
      apply();
    }
  });
}
