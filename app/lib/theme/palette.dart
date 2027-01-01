import 'package:glass_ui/glass_ui.dart' show GlassPalette;
import 'package:material_ui/material_ui.dart';

export 'package:glass_ui/glass_ui.dart'
    show
        GlassPalette,
        SemanticColors,
        Motion,
        Dims,
        WidthClass,
        kMonoFont,
        kMonoFallback;

/// Цвета BlueSketch для библиотеки стекла (план UI, «Визуальный язык»):
/// сами виджеты держат только роли [GlassPalette].
abstract final class BsPalette {
  /// Основа цветов Material (переключатели, поля).
  static const brandBlue = Color(0xFF1E4E8C);

  /// Заливка выбранного инструмента и главной кнопки.
  static const activeBlue = Color(0xFF2F7DFF);

  // Пятен на фоне нет: на Windows они давали полосы и «шум».
  static const light = GlassPalette(
    brightness: Brightness.light,
    backgroundTop: Color(0xFFEEF3FA),
    backgroundBottom: Color(0xFFDCE6F4),
    blobs: [],
    glassFill: Color(0x8CF4F8FD),
    glassBorder: Color(0xA6FBFDFF),
    glassHighlight: Color(0x59FBFDFF),
    shadow: Color(0x1A0F1E33),
    text: Color(0xFF0E1B2E),
    textMuted: Color(0xFF4A5A72),
    accent: Color(0xCC123563),
    activeFill: activeBlue,
    highlightFill: Color(0xE6FBFDFF),
    highlightBorder: Color(0xFFFFFFFF),
    glow: Color(0x33123563),
    solidFill: Color(0xE6EEF3FA),
    tooltipFill: Color(0xF0101A2A),
  );

  static const dark = GlassPalette(
    brightness: Brightness.dark,
    backgroundTop: Color(0xFF0B1626),
    backgroundBottom: Color(0xFF0F1E33),
    blobs: [],
    glassFill: Color(0x1AFFFFFF),
    glassBorder: Color(0x2EFFFFFF),
    glassHighlight: Color(0x0FFFFFFF),
    shadow: Color(0x4D000000),
    text: Color(0xFFF2F6FC),
    textMuted: Color(0xFF9AA8BD),
    accent: Color(0xD9FFFFFF),
    activeFill: activeBlue,
    highlightFill: Color(0x30FFFFFF),
    highlightBorder: Color(0xA6FFFFFF),
    glow: Color(0x33FFFFFF),
    solidFill: Color(0xE6132238),
    tooltipFill: Color(0xF0101A2A),
  );
}

extension BlueprintGlass on GlassPalette {
  /// Палитра «без фона» над синим холстом: тёмно-синие подложки, белые иконки
  /// (план UI: «у каждой кнопки своя тёмно-синяя подложка ≈ 28–35 %»).
  /// Не зависит от темы интерфейса — синька остаётся синькой.
  GlassPalette blueprintOverlay() => const GlassPalette(
    brightness: Brightness.dark,
    backgroundTop: Color(0xFF0B1626),
    backgroundBottom: Color(0xFF0F1E33),
    blobs: [],
    glassFill: Color(0x4A0A1C36),
    glassBorder: Color(0x33FFFFFF),
    glassHighlight: Color(0x0FFFFFFF),
    shadow: Color(0x26000000),
    text: Color(0xFFFFFFFF),
    textMuted: Color(0xFFD5E2F2),
    accent: Color(0xD9FFFFFF),
    activeFill: BsPalette.activeBlue,
    highlightFill: Color(0x5C0A1C36),
    highlightBorder: Color(0xA6FFFFFF),
    glow: Color(0x40FFFFFF),
    solidFill: Color(0xE6102A4C),
    tooltipFill: Color(0xF0101A2A),
    isOverlay: true,
  );
}

/// Палитра синьки. Не зависит от темы интерфейса (план UI).
class BlueprintColors {
  const BlueprintColors._({
    required this.background,
    required this.gridMajor,
    required this.gridMinor,
  });

  final Color background;
  final Color gridMajor;
  final Color gridMinor;

  static const day = BlueprintColors._(
    background: Color(0xFF1E4E8C),
    gridMajor: Color(0x59FFFFFF), // ≈ 35 %
    gridMinor: Color(0x2EFFFFFF), // ≈ 18 %
  );

  /// «Тот же синий, чуть темнее, чтобы не слепил ночью».
  static const night = BlueprintColors._(
    background: Color(0xFF173E70),
    gridMajor: Color(0x59FFFFFF),
    gridMinor: Color(0x2EFFFFFF),
  );

  static BlueprintColors forBrightness(Brightness b) =>
      b == Brightness.dark ? night : day;

  // Смысловые цвета холста (план ядра + план UI).
  static const line = Color(0xFFFFFFFF);

  /// Рёбра модели, спроецированные в чертёж, и фоновые линии модели.
  static const projected = Color(0xFF3D89DF);

  /// Проекция, чьё ребро модели пропало, а на неё что-то опирается (0.27):
  /// жёлтая (0.29) — её можно сделать обычной или перенести зависимости.
  static const projectedBroken = Color(0xFFF2C230);
  static const selected = Color(0xFFFFD23F);
  static const underDefined = Color(0xFF9FD3FF);
  static const conflict = Color(0xFFFF7A6B);
  static const preview = Color(0xCCFFFFFF);
  static const snap = Color(0xFFFFD23F);
}
