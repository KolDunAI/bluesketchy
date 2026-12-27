import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';

/// Палитра «спокойного стекла» (гайд 2.2) с оттенками BlueSketch (план UI,
/// «Визуальный язык»). Виджеты не держат своих цветов — только роли отсюда.
@immutable
class GlassPalette extends ThemeExtension<GlassPalette> {
  const GlassPalette({
    required this.brightness,
    required this.backgroundTop,
    required this.backgroundBottom,
    required this.blobs,
    required this.glassFill,
    required this.glassBorder,
    required this.glassHighlight,
    required this.shadow,
    required this.text,
    required this.textMuted,
    required this.accent,
    required this.highlightFill,
    required this.highlightBorder,
    required this.glow,
    required this.solidFill,
    required this.tooltipFill,
    this.isOverlay = false,
  });

  final Brightness brightness;
  final Color backgroundTop;
  final Color backgroundBottom;
  final List<Color> blobs;
  final Color glassFill;
  final Color glassBorder;
  final Color glassHighlight;
  final Color shadow;
  final Color text;
  final Color textMuted;
  final Color accent;
  final Color highlightFill;
  final Color highlightBorder;
  final Color glow;

  /// «Solid»-стекло для диалогов и шторок операций (≈ 90 %).
  final Color solidFill;
  final Color tooltipFill;

  /// true — палитра «без фона» для панелей поверх холста (гайд 3.3).
  final bool isOverlay;

  bool get isDark => brightness == Brightness.dark;

  static const _blue = Color(0xFF1E4E8C);
  static const _sky = Color(0xFF4F8FD8);
  static const _teal = Color(0xFF3BA7B5);
  static const _navy = Color(0xFF123563);

  static const light = GlassPalette(
    brightness: Brightness.light,
    backgroundTop: Color(0xFFEEF3FA),
    backgroundBottom: Color(0xFFDCE6F4),
    blobs: [Color(0x3D1E4E8C), Color(0x384F8FD8), Color(0x333BA7B5)],
    glassFill: Color(0x8CF4F8FD),
    glassBorder: Color(0xA6FBFDFF),
    glassHighlight: Color(0x59FBFDFF),
    shadow: Color(0x1A0F1E33),
    text: Color(0xFF0E1B2E),
    textMuted: Color(0xFF4A5A72),
    accent: Color(0xCC123563),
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
    blobs: [Color(0x331E4E8C), Color(0x2B4F8FD8), Color(0x213BA7B5)],
    glassFill: Color(0x1AFFFFFF),
    glassBorder: Color(0x2EFFFFFF),
    glassHighlight: Color(0x0FFFFFFF),
    shadow: Color(0x4D000000),
    text: Color(0xFFF2F6FC),
    textMuted: Color(0xFF9AA8BD),
    accent: Color(0xD9FFFFFF),
    highlightFill: Color(0x30FFFFFF),
    highlightBorder: Color(0xA6FFFFFF),
    glow: Color(0x33FFFFFF),
    solidFill: Color(0xE6132238),
    tooltipFill: Color(0xF0101A2A),
  );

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
    highlightFill: Color(0x5C0A1C36),
    highlightBorder: Color(0xA6FFFFFF),
    glow: Color(0x40FFFFFF),
    solidFill: Color(0xE6102A4C),
    tooltipFill: Color(0xF0101A2A),
    isOverlay: true,
  );

  /// Палитра «без фона» над 3D/градиентом (гайд 3.3).
  GlassPalette overlay() => isDark
      ? GlassPalette(
          brightness: brightness,
          backgroundTop: backgroundTop,
          backgroundBottom: backgroundBottom,
          blobs: blobs,
          glassFill: const Color(0x47000000),
          glassBorder: const Color(0x2EFFFFFF),
          glassHighlight: glassHighlight,
          shadow: shadow,
          text: Colors.white,
          textMuted: const Color(0xFFD6DCE5),
          accent: accent,
          highlightFill: const Color(0x59000000),
          highlightBorder: highlightBorder,
          glow: glow,
          solidFill: solidFill,
          tooltipFill: tooltipFill,
          isOverlay: true,
        )
      : GlassPalette(
          brightness: brightness,
          backgroundTop: backgroundTop,
          backgroundBottom: backgroundBottom,
          blobs: blobs,
          glassFill: const Color(0x73FFFFFF),
          glassBorder: const Color(0xA6FFFFFF),
          glassHighlight: glassHighlight,
          shadow: shadow,
          text: const Color(0xFF050B14),
          textMuted: const Color(0xFF22324A),
          accent: accent,
          highlightFill: const Color(0xA6FFFFFF),
          highlightBorder: highlightBorder,
          glow: glow,
          solidFill: solidFill,
          tooltipFill: tooltipFill,
          isOverlay: true,
        );

  static const brandBlue = _blue;
  static const brandSky = _sky;
  static const brandTeal = _teal;
  static const brandNavy = _navy;

  static GlassPalette of(BuildContext context) =>
      Theme.of(context).extension<GlassPalette>()!;

  @override
  GlassPalette copyWith() => this;

  @override
  GlassPalette lerp(GlassPalette? other, double t) {
    if (other == null) return this;
    Color c(Color a, Color b) => Color.lerp(a, b, t)!;
    return GlassPalette(
      brightness: t < 0.5 ? brightness : other.brightness,
      backgroundTop: c(backgroundTop, other.backgroundTop),
      backgroundBottom: c(backgroundBottom, other.backgroundBottom),
      blobs: [
        for (var i = 0; i < blobs.length && i < other.blobs.length; i++)
          c(blobs[i], other.blobs[i]),
      ],
      glassFill: c(glassFill, other.glassFill),
      glassBorder: c(glassBorder, other.glassBorder),
      glassHighlight: c(glassHighlight, other.glassHighlight),
      shadow: c(shadow, other.shadow),
      text: c(text, other.text),
      textMuted: c(textMuted, other.textMuted),
      accent: c(accent, other.accent),
      highlightFill: c(highlightFill, other.highlightFill),
      highlightBorder: c(highlightBorder, other.highlightBorder),
      glow: c(glow, other.glow),
      solidFill: c(solidFill, other.solidFill),
      tooltipFill: c(tooltipFill, other.tooltipFill),
      isOverlay: t < 0.5 ? isOverlay : other.isOverlay,
    );
  }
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

/// Смысловые цвета интерфейса (таймлайн, статусы).
class SemanticColors {
  static const error = Color(0xFF8E2B2B); // тёмный приглушённый красный
  static const warning = Color(0xFFE0A030); // янтарный
  static const ok = Color(0xFF3BA7B5);
}

/// Токены движения (гайд 4.1).
class Motion {
  static const micro = Duration(milliseconds: 150);
  static const quick = Duration(milliseconds: 180);
  static const standard = Duration(milliseconds: 250);
  static const panel = Duration(milliseconds: 280);
  static const swap = Duration(milliseconds: 320);
  static const camera = Duration(milliseconds: 400);
  static const smoothScroll = Duration(milliseconds: 350);

  static const panelIn = Curves.easeOutCubic;
  static const panelOut = Curves.easeInCubic;

  /// Гайд 4.7 и лёгкий режим: вместо сдвигов — fade ≤ 150 мс.
  static Duration of(BuildContext context, Duration d, {bool light = false}) {
    if (light || MediaQuery.disableAnimationsOf(context)) {
      return d > micro ? micro : d;
    }
    return d;
  }
}

/// Размеры (гайд 2.3).
class Dims {
  static const cardRadius = 22.0;
  static const headerRadius = 28.0;
  static const sideRadius = 26.0;
  static const roundButton = 40.0;
  static const roundButtonSmall = 34.0;
  static const minTouch = 48.0;
  static const fieldRadius = 14.0;
  static const tooltipRadius = 12.0;

  // Сигмы размытия подложки (frosted glass): карточки, диалоги и лёгкий
  // блюр голых кнопок (без стеклянной поверхности под ними). Кнопкам
  // внутри карточек блюр не ставят — там подложка уже размыта карточкой.
  static const blurCard = 10.0;
  static const blurDialog = 18.0;
  static const blurButton = 6.0;

  static double lerp(double a, double b, double t) => lerpDouble(a, b, t)!;
}

/// Ширинные классы раскладки — по реально доступному месту (план UI,
/// «Как зоны ведут себя по месту»). Не по типу устройства.
enum WidthClass {
  narrow, // < 600
  medium, // 600–1000
  wide; // ≥ 1000

  static WidthClass of(double width) => width >= 1000
      ? WidthClass.wide
      : width >= 600
      ? WidthClass.medium
      : WidthClass.narrow;
}

const kMonoFont = 'monospace';
const kMonoFallback = [
  'JetBrains Mono',
  'Roboto Mono',
  'Consolas',
  'Courier New',
];
