import 'dart:math' as math;

import '../core/core_api.dart';

/// Связность кривых скетча по совпадающим концам (геометрически, с
/// допуском): замкнутые контуры и цельные пути для выделения.
class SketchTopology {
  SketchTopology._(this._adj, this._edgeEnds, this.closed);

  /// Кривая → её концы (узлы); у окружности концов нет.
  final Map<int, (int, int)> _edgeEnds;
  final Map<int, List<int>> _adj; // узел → кривые

  /// Кривые, лежащие на замкнутом контуре (окружности — всегда).
  final Set<int> closed;

  static (Vec2, Vec2)? ends(SkEntity e) {
    switch (e.type) {
      case SkEntityType.line:
        return (e.p0, e.p1);
      case SkEntityType.arc:
        final c = e.p0, r = e.radius;
        return (
          Vec2(c.x + r * math.cos(e.g[3]), c.y + r * math.sin(e.g[3])),
          Vec2(c.x + r * math.cos(e.g[4]), c.y + r * math.sin(e.g[4])),
        );
      default:
        return null;
    }
  }

  /// Кэш по снимку: рендерер создаётся на каждый кадр, а граф контуров
  /// нужен только при смене снимка.
  static final _cache = Expando<SketchTopology>();

  factory SketchTopology.of(SkSnapshot s, {double tol = 1e-6}) {
    if (tol == 1e-6) return _cache[s] ??= SketchTopology._build(s, tol);
    return SketchTopology._build(s, tol);
  }

  factory SketchTopology._build(SkSnapshot s, double tol) {
    final nodes = <(int, int), int>{};
    int node(Vec2 p) {
      final k = ((p.x / tol).round(), (p.y / tol).round());
      return nodes.putIfAbsent(k, () => nodes.length);
    }

    final edgeEnds = <int, (int, int)>{};
    final adj = <int, List<int>>{};
    final closed = <int>{};
    for (final e in s.entities) {
      // сплошные проекции (0.29) замыкают контуры, пунктирные и оси — нет
      if (!e.isCurve || e.construction || (e.external && (e.passive || e.id < 0))) continue;
      if (e.type == SkEntityType.circle || e.type == SkEntityType.ellipse) {
        closed.add(e.id);
        continue;
      }
      final ee = ends(e);
      if (ee == null) continue;
      final a = node(ee.$1), b = node(ee.$2);
      edgeEnds[e.id] = (a, b);
      (adj[a] ??= []).add(e.id);
      if (b != a) (adj[b] ??= []).add(e.id);
      if (a == b) closed.add(e.id); // замкнутая сама на себя
    }

    // Рёбра не-мосты лежат на цикле (Тарьян, итеративно).
    final disc = <int, int>{}, low = <int, int>{};
    var time = 0;
    for (final start in adj.keys) {
      if (disc.containsKey(start)) continue;
      // стек: (узел, ребро-родитель, индекс следующего соседа)
      final stack = <(int, int, int)>[(start, -1, 0)];
      disc[start] = low[start] = time++;
      while (stack.isNotEmpty) {
        final (v, pe, i) = stack.last;
        final list = adj[v]!;
        if (i < list.length) {
          stack[stack.length - 1] = (v, pe, i + 1);
          final eid = list[i];
          if (eid == pe) continue;
          final (a, b) = edgeEnds[eid]!;
          final w = a == v ? b : a;
          if (w == v) continue;
          if (!disc.containsKey(w)) {
            disc[w] = low[w] = time++;
            stack.add((w, eid, 0));
          } else {
            low[v] = math.min(low[v]!, disc[w]!);
            closed.add(eid); // обратное ребро всегда на цикле
          }
        } else {
          stack.removeLast();
          if (stack.isNotEmpty) {
            final u = stack.last.$1;
            low[u] = math.min(low[u]!, low[v]!);
            if (low[v]! <= disc[u]!) closed.add(pe); // не мост
          }
        }
      }
    }
    return SketchTopology._(adj, edgeEnds, closed);
  }

  /// Все кривые, связанные с [id] через общие концы (весь путь).
  Set<int> pathOf(int id) {
    final out = <int>{id};
    final ee = _edgeEnds[id];
    if (ee == null) return out;
    final queue = <int>[ee.$1, ee.$2];
    final seen = <int>{};
    while (queue.isNotEmpty) {
      final v = queue.removeLast();
      if (!seen.add(v)) continue;
      for (final eid in _adj[v] ?? const <int>[]) {
        if (out.add(eid) || eid == id) {
          final (a, b) = _edgeEnds[eid]!;
          queue..add(a)..add(b);
        }
      }
    }
    return out;
  }
}
