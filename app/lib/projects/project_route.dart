import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../export/model_thumbnail.dart';
import '../theme/palette.dart';

/// Переход «карточка ⇄ проект» (как раскрытие контейнера): весь скруглённый
/// блок карточки плавно растёт до размеров экрана, скругление уходит в ноль.
/// Всё меняется одновременно, по одной кривой: подпись карточки гаснет,
/// превью растёт и растворяется, под ним проявляется 3D, которое всё время
/// совпадает с превью по месту и масштабу; камеру в ту же длительность
/// ведёт редактор. Закрытие — точно обратный ход, в карточку там, где она
/// сейчас. Без карточки (новый проект) — простое проявление.
class ProjectRoute extends PageRoute<void> {
  ProjectRoute({required this.builder, this.cardRect, this.thumbRect, this.image, this.card});

  final WidgetBuilder builder;

  /// Где вся карточка на экране; меняется перед закрытием.
  Rect? cardRect;

  /// Где превью внутри карточки (на экране).
  Rect? thumbRect;

  /// Картинка превью (PNG); перед закрытием — свежая.
  Uint8List? image;

  /// Вид карточки (без жестов) для первых кадров раскрытия.
  Widget? card;

  static const duration = Duration(milliseconds: 820);
  static const curve = Curves.easeInOutCubic;

  bool get _morph => cardRect != null;

  @override
  Duration get transitionDuration => _morph ? duration : const Duration(milliseconds: 280);
  @override
  Duration get reverseTransitionDuration => transitionDuration;
  @override
  bool get opaque => true;
  @override
  bool get barrierDismissible => false;
  @override
  Color? get barrierColor => null;
  @override
  String? get barrierLabel => null;
  @override
  bool get maintainState => true;

  @override
  bool didPop(void result) {
    // карточку нашли только перед закрытием — длительность обратного хода
    // по ней (контроллер берёт её при создании)
    controller?.reverseDuration = reverseTransitionDuration;
    return super.didPop(result);
  }

  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) =>
      builder(context);

  static double _iv(double t, double a, double b) => Curves.easeInOut.transform(((t - a) / (b - a)).clamp(0.0, 1.0));

  /// Прямоугольник картинки kThumbSize, вписанной (contain) или
  /// покрывающей (cover) рамку, по центру.
  static Rect _fit(Rect frame, {required bool cover}) {
    final a = frame.width / kThumbSize.width, b = frame.height / kThumbSize.height;
    final k = cover ? (a > b ? a : b) : (a < b ? a : b);
    return Rect.fromCenter(center: frame.center, width: kThumbSize.width * k, height: kThumbSize.height * k);
  }

  @override
  Widget buildTransitions(
      BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation, Widget child) {
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, child) {
        // Дерево одно и то же на всех кадрах и в обоих режимах: иначе
        // редактор пересоздаётся при смене обёртки (в начале и конце хода).
        final t = animation.value;
        final pal = GlassPalette.of(context);
        final full = Offset.zero & MediaQuery.sizeOf(context);
        final from = cardRect;
        final morph = from != null && !MediaQuery.disableAnimationsOf(context) && t < 1;
        final e = morph ? curve.transform(t) : 1.0;
        final card0 = from ?? full;
        final rect = Rect.lerp(card0, full, e)!;
        final radius = Dims.cardRadius * (1 - e);
        final img = morph ? image : null;

        // рамка превью: из места в карточке — на весь экран
        final thumb0 = thumbRect ?? card0;
        final thumbFrame = Rect.lerp(thumb0, full, e)!;
        final img0 = _fit(thumb0, cover: true), img1 = _fit(full, cover: false);
        final imgRect = Rect.lerp(img0, img1, e)!;

        // редактор ведём так, чтобы его 3D совпадало с превью: полноэкранная
        // картинка (img1) отображается в текущую (imgRect)
        final target = img != null ? imgRect : _fit(rect, cover: true);
        final source = img != null ? img1 : _fit(full, cover: true);
        final k = target.width / source.width;
        final dx = target.left - source.left * k, dy = target.top - source.top * k;

        // все слои меняются вместе, с самого начала хода
        final faceOpacity = morph ? 1 - _iv(t, 0.0, 0.35) : 0.0;
        final editorOpacity = morph ? _iv(t, 0.0, 0.4) : (from == null ? Curves.easeOut.transform(t) : 1.0);
        final picOpacity = morph ? 1 - _iv(t, 0.08, 0.5) : 0.0;

        Offset local(Offset g) => g - rect.topLeft;

        return IgnorePointer(
          ignoring: t < 1,
          child: Stack(children: [
            Positioned.fromRect(
              rect: rect,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(radius),
                child: Stack(clipBehavior: Clip.hardEdge, children: [
                  // фон редактора: там, куда 3D ещё не дотянулось, нет полос
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [pal.backgroundTop, pal.backgroundBottom],
                        ),
                      ),
                    ),
                  ),
                  // редактор во весь экран, масштабом и сдвигом — к превью
                  Positioned(
                    left: dx - rect.left,
                    top: dy - rect.top,
                    width: full.width,
                    height: full.height,
                    child: Transform.scale(
                      scale: k,
                      alignment: Alignment.topLeft,
                      child: Opacity(opacity: editorOpacity, child: child),
                    ),
                  ),
                  // карточка целиком: растёт вместе с блоком, подпись гаснет
                  if (card != null && faceOpacity > 0.001 && from != null)
                    Positioned(
                      left: 0,
                      top: 0,
                      width: card0.width,
                      height: card0.height,
                      child: Transform.scale(
                        scale: rect.width / card0.width,
                        alignment: Alignment.topLeft,
                        // карточка рисуется вне Scaffold: без Material у текста нет
                        // стиля, и Flutter подчёркивает его жёлтым
                        child: Material(
                          type: MaterialType.transparency,
                          child: Opacity(opacity: faceOpacity, child: card),
                        ),
                      ),
                    ),
                  // превью: рамка растёт до экрана, картинка — из «покрыть»
                  // в «вписать», и растворяется над проявляющимся 3D
                  if (img != null && picOpacity > 0.001)
                    Positioned.fromRect(
                      rect: local(thumbFrame.topLeft) & thumbFrame.size,
                      child: Opacity(
                        opacity: picOpacity,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(14 * (1 - e)),
                          child: Stack(clipBehavior: Clip.hardEdge, children: [
                            const Positioned.fill(child: ColoredBox(color: kThumbBackground)),
                            Positioned.fromRect(
                              rect: imgRect.shift(-thumbFrame.topLeft),
                              child: Image.memory(img, fit: BoxFit.fill, gaplessPlayback: true),
                            ),
                          ]),
                        ),
                      ),
                    ),
                ]),
              ),
            ),
          ]),
        );
      },
    );
  }
}
