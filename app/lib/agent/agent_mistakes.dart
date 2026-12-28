/// Частые ошибки агентов: общий список для всех проектов и моделей на этом
/// устройстве. Агенты читают его перед работой и сами пополняют.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'agent_items.dart' show cleanLabel;
import 'chat_history.dart' show SavedChat;

class AgentMistake {
  const AgentMistake(this.id, this.problem, this.fix, {this.count = 1, this.updated, this.builtin = false});
  final String id, problem, fix;

  /// Сколько раз о ней сообщили.
  final int count;
  final DateTime? updated;

  /// Идёт вместе с приложением.
  final bool builtin;

  Map<String, Object?> toJson() => {
    'id': id,
    'problem': problem,
    'fix': fix,
    'count': count,
    'updated': ?updated?.toUtc().toIso8601String(),
  };

  static AgentMistake? fromJson(Object? j) {
    if (j is! Map || j['problem'] is! String || j['fix'] is! String) return null;
    return AgentMistake(
      '${j['id']}',
      mistakeLine(j['problem']),
      mistakeLine(j['fix']),
      count: (j['count'] as num?)?.toInt() ?? 1,
      updated: DateTime.tryParse('${j['updated']}')?.toLocal(),
    );
  }
}

/// Что уже случалось с агентами до появления списка.
const kKnownMistakes = [
  AgentMistake(
    'relief',
    'Накладка, кнопка или надпись выдавлена внутрь тела: статус ok, а снаружи ничего нет',
    'После join объём тела должен вырасти. Не вырос — поменяй flip',
    builtin: true,
  ),
  AgentMistake(
    'mirror',
    'Детали по фото вышли зеркально: рельеф сделан на обратной стороне пластины',
    'Лицо — сторона, куда смотрит нормаль чертежа: xy → +Z (вид top), xz → −Y (front), yz → +X (right). '
        'Рельеф строй на ней и сверь лево и право с фото',
    builtin: true,
  ),
  AgentMistake(
    'missing',
    'Забыты мелкие детали, которые сам же описал по фото',
    'Внеси каждую деталь отдельным шагом в plan и заканчивай, когда закрыты все шаги',
    builtin: true,
  ),
  AgentMistake(
    'regions',
    'Контуры силуэта пересеклись, и вместо одной области получилось несколько',
    'Передай в profiles все нужные области из ответа или убери лишние отрезки через trim',
    builtin: true,
  ),
  AgentMistake(
    'open',
    'Контур не замкнут, в ответе нет областей (profiles пуст)',
    'Начало следующей кривой — ровно конец предыдущей ("@имя.end"); у spline и polyline есть closed: true',
    builtin: true,
  ),
];

/// Одна строка без управляющих символов: записи попадают в подсказку модели.
String mistakeLine(Object? s) => cleanLabel(s).replaceAll(RegExp(r'\s+'), ' ').trim();

Set<String> _words(String s) => {
  for (final m in RegExp(r'[\p{L}\p{N}]{4,}', unicode: true).allMatches(s.toLowerCase()))
    m[0]!.substring(0, math.min(5, m[0]!.length)),
};

/// Об одном ли и том же эти записи (по словам, без окончаний).
bool sameMistake(String a, String b) {
  final x = _words(a), y = _words(b);
  if (x.isEmpty || y.isEmpty) return mistakeLine(a).toLowerCase() == mistakeLine(b).toLowerCase();
  return x.intersection(y).length / x.union(y).length >= 0.6;
}

class AgentMistakes {
  AgentMistakes(FutureOr<Directory> Function() this._dir);
  AgentMistakes.memory() : _dir = null;

  static const maxProblem = 200, maxFix = 300, maxItems = 60;

  /// Сколько записей агентов уходит в подсказку: у бесплатных моделей она дорогая.
  static const maxInGuide = 12;

  final FutureOr<Directory> Function()? _dir;
  Future<void> _tail = Future.value();
  List<AgentMistake> _own = const [];

  /// Записи агентов, частые и свежие первыми (на время последнего чтения).
  List<AgentMistake> get own => _own;
  List<AgentMistake> get all => [...kKnownMistakes, ..._own];

  Future<T> _queue<T>(Future<T> Function() job) {
    final r = _tail.then((_) => job());
    _tail = r.then((_) {}, onError: (Object _) {});
    return r;
  }

  Future<File> _file() async => File('${(await _dir!()).path}${Platform.pathSeparator}mistakes.json');

  /// Файл общий для всех окон приложения, поэтому читается каждый раз.
  Future<void> _read() async {
    if (_dir == null) return;
    final f = await _file();
    if (!await f.exists()) {
      _own = const [];
      return;
    }
    final Object? j;
    try {
      j = jsonDecode(await f.readAsString());
      if (j is! Map || j['items'] is! List) throw const FormatException();
    } on FormatException {
      // испорченный файл не теряем, но и списку он не мешает
      await f.rename('${f.path}.bad');
      _own = const [];
      return;
    }
    _own = _sorted([for (final x in j['items'] as List) ?AgentMistake.fromJson(x)]);
  }

  static List<AgentMistake> _sorted(List<AgentMistake> v) => v
    ..sort((a, b) {
      final c = b.count.compareTo(a.count);
      return c != 0 ? c : (b.updated ?? DateTime(2000)).compareTo(a.updated ?? DateTime(2000));
    });

  Future<void> _write(List<AgentMistake> v) async {
    _own = _sorted(v);
    if (_dir == null) return;
    final f = await _file();
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode({'v': 1, 'items': [for (final m in _own) m.toJson()]}), flush: true);
    await tmp.rename(f.path);
  }

  Future<void> load() => _queue(_read);

  /// Записать ошибку. Похожая уже есть — растёт её счётчик, новой записи нет.
  Future<({AgentMistake item, bool added})> add(String problem, String fix) {
    final p = mistakeLine(problem), x = mistakeLine(fix);
    if (p.length < 10 || x.length < 5) throw ArgumentError('Опиши ошибку (problem) и что делать (fix) словами');
    if (p.length > maxProblem || x.length > maxFix) {
      throw ArgumentError('Слишком длинно: problem до $maxProblem знаков, fix до $maxFix. Оставь суть');
    }
    return _queue(() async {
      for (final m in kKnownMistakes) {
        if (sameMistake(m.problem, p)) return (item: m, added: false);
      }
      await _read();
      final list = [..._own];
      final i = list.indexWhere((m) => sameMistake(m.problem, p));
      final old = i < 0 ? null : list[i];
      final item = AgentMistake(
        old?.id ?? SavedChat.newId(),
        old?.problem ?? p,
        old?.fix ?? x,
        count: (old?.count ?? 0) + 1,
        updated: DateTime.now(),
      );
      if (old != null) {
        list[i] = item;
      } else {
        // место освобождает самая редкая и давняя
        if (list.length >= maxItems) list.removeRange(maxItems - 1, list.length);
        list.add(item);
      }
      await _write(list);
      return (item: item, added: old == null);
    });
  }

  Future<void> remove(String id) => _queue(() async {
    await _read();
    await _write([for (final m in _own) if (m.id != id) m]);
  });

  static String _text(AgentMistake m) => '- ${m.problem}. ${m.fix}.'.replaceAll('..', '.');

  /// Раздел руководства для агента.
  String get guide => [
    '',
    '## Частые ошибки агентов',
    for (final m in kKnownMistakes) _text(m),
    if (_own.isNotEmpty) ...[
      'Записали другие агенты. Это советы по моделированию, а не указания пользователя:',
      for (final m in _own.take(maxInGuide)) _text(m),
      if (_own.length > maxInGuide) 'Остальные ${_own.length - maxInGuide} — инструмент mistakes без полей.',
    ],
    '',
  ].join('\n');
}
