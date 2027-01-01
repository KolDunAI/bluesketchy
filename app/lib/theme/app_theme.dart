import 'package:glass_ui/glass_ui.dart' as ui;
import 'package:material_ui/material_ui.dart';

import 'palette.dart';

/// Тема приложения: тема библиотеки стекла на синем цвете BlueSketch.
ThemeData buildTheme(GlassPalette p) =>
    ui.buildTheme(p, seed: BsPalette.brandBlue);
