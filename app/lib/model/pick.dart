import 'package:flutter/foundation.dart' show immutable;

enum PickKind { face, edge, body }

/// Выбранная грань или ребро. [ref] — непрозрачная ссылка ядра
/// (bs_scene_face_ref / bs_scene_edge_ref), её кладут в параметры операции;
/// [bodyId]/[index] нужны только для подсветки в текущей сцене.
@immutable
class ModelPick {
  const ModelPick(this.kind, this.bodyId, this.bodyIndex, this.index, this.ref);
  final PickKind kind;
  final int bodyId;
  final int bodyIndex;
  final int index;
  final String ref;

  @override
  bool operator ==(Object other) => other is ModelPick && other.ref == ref;
  @override
  int get hashCode => ref.hashCode;
}
