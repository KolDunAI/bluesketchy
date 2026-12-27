import 'dart:typed_data';

import 'core_api.dart' show Vec2;

/// Картинка, открытая ядром (`bs_image_*`, 0.33): из неё получаются контуры.
/// Параметры обработки — карта JSON (docs/ffi-api.md, «Картинки»).
abstract class CorePicture {
  /// Размер в точках (или единицах SVG), подсказки и что пропущено.
  PictureInfo get info;

  /// Контуры для предпросмотра, в фоне: мм, центр картинки в (0, 0), Y вверх.
  Future<PictureTrace> trace(Map<String, Object?> options);
  void close();
}

class PictureInfo {
  const PictureInfo({
    required this.svg,
    required this.width,
    required this.height,
    this.widthMm = 0,
    this.skippedText = 0,
    this.skippedImages = 0,
    this.hints = const {},
  });
  final bool svg;
  final double width, height;

  /// Ширина из файла SVG в мм, 0 — не указана.
  final double widthMm;
  final int skippedText, skippedImages;
  final Map<String, Object?> hints;

  double get aspect => height > 0 ? width / height : 1;

  factory PictureInfo.fromJson(Map<String, Object?> j) {
    double n(String k) => (j[k] as num?)?.toDouble() ?? 0;
    return PictureInfo(
      svg: j['kind'] == 'svg',
      width: n('width'),
      height: n('height'),
      widthMm: n('width_mm'),
      skippedText: n('skipped_text').toInt(),
      skippedImages: n('skipped_images').toInt(),
      hints: (j['hints'] as Map? ?? const {}).cast(),
    );
  }
}

class PictureContour {
  const PictureContour(this.pts, {this.hole = false, this.open = false});

  /// x, y подряд.
  final Float32List pts;
  final bool hole, open;
}

typedef PictureBridge = ({Vec2 a, Vec2 b, double width});

class PictureTrace {
  const PictureTrace({
    this.contours = const [],
    this.bridges = const [],
    this.pieces = 0,
    this.edges = 0,
    this.threshold = 0,
    this.simplified = false,
  });
  final List<PictureContour> contours;
  final List<PictureBridge> bridges;

  /// Отдельных частей материала; больше одной — без перемычек они распадутся.
  final int pieces;
  final int edges;

  /// Порог, который взяло ядро (0..1).
  final double threshold;

  /// Мелкие подробности убраны, чтобы уложиться в число линий.
  final bool simplified;

  factory PictureTrace.fromJson(Map<String, Object?> j) => PictureTrace(
    contours: [
      for (final c in (j['contours'] as List? ?? const []))
        PictureContour(
          Float32List.fromList([
            for (final v in (c as Map)['pts'] as List) (v as num).toDouble(),
          ]),
          hole: c['hole'] == true,
          open: c['open'] == true,
        ),
    ],
    bridges: [
      for (final b in (j['bridges'] as List? ?? const []).cast<List>())
        (
          a: Vec2((b[0] as num).toDouble(), (b[1] as num).toDouble()),
          b: Vec2((b[2] as num).toDouble(), (b[3] as num).toDouble()),
          width: (b[4] as num).toDouble(),
        ),
    ],
    pieces: (j['pieces'] as num?)?.toInt() ?? 0,
    edges: (j['edges'] as num?)?.toInt() ?? 0,
    threshold: (j['threshold'] as num?)?.toDouble() ?? 0,
    simplified: j['simplified'] == true,
  );
}

/// Картинка в чертеже (`bs_sk_pictures_json`).
class SketchPicture {
  const SketchPicture({
    required this.id,
    required this.options,
    required this.ids,
    required this.pieces,
  });
  final int id;

  /// С чем она обработана; приложение кладёт сюда ещё `source` и `name`.
  final Map<String, Object?> options;

  /// Её линии и дуги.
  final Set<int> ids;
  final int pieces;

  String get source => '${options['source'] ?? ''}';
  String get name => '${options['name'] ?? 'Картинка'}';

  factory SketchPicture.fromJson(Map<String, Object?> j) => SketchPicture(
    id: (j['id'] as num).toInt(),
    options: (j['options'] as Map? ?? const {}).cast(),
    ids: {for (final v in (j['ids'] as List? ?? const [])) (v as num).toInt()},
    pieces: (j['pieces'] as num?)?.toInt() ?? 0,
  );
}

/// Фото на плоскости (операция `image`): центр, оси и размер в модели.
class PlacedImage {
  const PlacedImage({
    required this.id,
    required this.source,
    required this.plane,
    required this.o,
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    required this.opacity,
  });

  /// 0 — ещё ставится.
  final int id;
  final String source, plane;
  final List<double> o, x, y;
  final double width, height, opacity;

  factory PlacedImage.fromJson(Map<String, Object?> j) {
    List<double> v(String k) => [
      for (final n in j[k] as List) (n as num).toDouble(),
    ];
    double n(String k) => (j[k] as num).toDouble();
    return PlacedImage(
      id: (j['id'] as num).toInt(),
      source: '${j['source']}',
      plane: '${j['plane']}',
      o: v('o'),
      x: v('x'),
      y: v('y'),
      width: n('width'),
      height: n('height'),
      opacity: n('opacity').clamp(0, 1),
    );
  }
}
