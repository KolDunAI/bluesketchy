/// Что берёт касание, пока поле ввода ждёт выбора на модели.
enum GeoKind { face, edge, point, object }

/// Поле ввода ждёт [need] касаний модели; [onDone] получает ссылки ядра
/// (`face:…`, `edge:…`, `vertex:…`, `body:…`, `feature:…`).
class GeoPick {
  GeoPick({required this.title, required this.onDone, this.need = 1});
  final String title;
  final int need;
  final void Function(List<String> refs) onDone;
  final refs = <String>[];

  String get hint => need < 2
      ? 'коснитесь модели'
      : refs.isEmpty
      ? 'от чего измерить?'
      : 'до чего?';
}
