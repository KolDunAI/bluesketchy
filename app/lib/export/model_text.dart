import 'dart:convert';

import '../core/core_api.dart';

/// Текстовое описание модели: параметры, история операций с их
/// параметрами, геометрия и ограничения чертежей. Его можно прочитать
/// глазами (или отдать разработчику), чтобы понять, какие действия
/// были сделаны и в каком они состоянии.
String modelText(CoreDocument doc, {int? apiVersion, String? openSketchNote}) {
  final b = StringBuffer();
  String n(double v) {
    final s = v.toStringAsFixed(4);
    return s.contains('.') ? s.replaceFirst(RegExp(r'\.?0+$'), '') : s;
  }

  b.writeln('BlueSketch — текстовое описание модели');
  b.writeln('Проект: ${doc.name}');
  b.writeln('Единицы: ${doc.units}');
  if (apiVersion != null) {
    b.writeln('Ядро API: ${apiVersion ~/ 10000}.${(apiVersion ~/ 100) % 100}.${apiVersion % 100}');
  }
  b.writeln('Создано: ${DateTime.now().toIso8601String()}');
  if (openSketchNote != null) b.writeln(openSketchNote);

  // параметры
  final params = doc.params();
  b.writeln();
  b.writeln('== Параметры (${params.length}) ==');
  for (final p in params) {
    final extra = [
      if (p.kind != ParamKind.user) p.kind.name,
      if (p.owner != 0) 'операция #${p.owner}',
      if (!p.used) 'не используется',
      if (p.comment.isNotEmpty) '«${p.comment}»',
    ];
    b.writeln('  ${p.name} = ${p.expr}  → ${p.display}${extra.isEmpty ? '' : '  (${extra.join(', ')})'}');
  }

  // история
  final tl = doc.timeline();
  b.writeln();
  b.writeln('== История (${tl.features.length} операций, маркер отката после №${tl.effectiveRollback + 1}) ==');
  for (final f in tl.features) {
    final flags = [
      f.type.wire,
      'статус ${f.status.name}',
      if (f.suppressed) 'подавлена',
      if (f.hidden) 'скрыта',
      if (f.index > tl.effectiveRollback) 'за маркером отката',
      if (f.refsBroken > 0) 'потеряно ссылок: ${f.refsBroken}',
      if (f.bodies.isNotEmpty) 'тела: ${f.bodies.join(', ')}',
    ];
    b.writeln();
    b.writeln('${f.index + 1}. ${f.name}  [#${f.id}; ${flags.join('; ')}]');
    if (f.message != null) b.writeln('   Сообщение: ${f.message}');
    Map<String, Object?> j;
    try {
      j = doc.getFeature(f.id);
    } on CoreException catch (e) {
      b.writeln('   (параметры не прочитаны: ${e.message})');
      continue;
    }
    final params = j['params'] ?? j;
    final refs = j['refs'];
    final pretty = const JsonEncoder.withIndent('  ').convert(params);
    b.writeln('   Параметры:');
    for (final line in pretty.split('\n')) {
      b.writeln('     $line');
    }
    if (refs is List && refs.isNotEmpty) {
      b.writeln('   Ссылки:');
      for (final r in refs) {
        if (r is! Map) continue;
        final now = r['now'];
        b.writeln('     ${r['path']}: ${r['ref']} — ${r['state']}${now != null && now != r['ref'] ? ' → $now' : ''}');
      }
    }
    if (f.type == FeatureType.sketch) _sketch(b, doc, f.id, n);
  }

  final u = doc.undoState();
  b.writeln();
  b.writeln('== Отмена ==');
  b.writeln('  Последнее действие: ${u.undoLabel ?? '—'}; можно отменить: ${u.canUndo ? 'да' : 'нет'}; '
      'повторить: ${u.canRedo ? 'да' : 'нет'}');
  return b.toString();
}

void _sketch(StringBuffer b, CoreDocument doc, int id, String Function(double) n) {
  SkSnapshot s;
  List<SkDimensionText> dims;
  try {
    s = doc.sketchSnapshot(id);
    dims = doc.sketchDimensions(id);
  } on CoreException catch (e) {
    b.writeln('   (чертёж не прочитан: ${e.message})');
    return;
  }
  String p(Vec2 v) => '(${n(v.x)}, ${n(v.y)})';
  final ents = s.entities.where((e) => !e.external || e.isCurve).toList();
  b.writeln('   Чертёж: решение ${s.solveStatus.name}, свободных степеней ${s.dof}, '
      'объектов ${ents.length}, ограничений ${s.constraints.length}');
  for (final e in ents) {
    final tags = [if (e.construction) 'вспомогательная', if (e.external) 'внешняя'];
    final pts = [
      for (final id in e.pts)
        if (s.entity(id) case final q?) p(q.p0)
    ];
    final geo = switch (e.type) {
      SkEntityType.point => p(e.p0),
      SkEntityType.line => pts.join(' → '),
      SkEntityType.circle => 'центр (${n(e.g[0])}, ${n(e.g[1])}), R ${n(e.g[2])}',
      SkEntityType.arc => 'центр (${n(e.g[0])}, ${n(e.g[1])}), R ${n(e.g[2])}, точки ${pts.join(', ')}',
      _ => 'g = [${e.g.map(n).join(', ')}]',
    };
    b.writeln('     e${e.id} ${e.type.name}: $geo${tags.isEmpty ? '' : '  (${tags.join(', ')})'}');
  }
  final byId = {for (final d in dims) d.id: d};
  for (final c in s.constraints) {
    final d = byId[c.id];
    final tags = [
      if (c.conflict) 'КОНФЛИКТ',
      if (!c.driving && c.type.isDimension) 'справочный',
      if (c.pattern) 'массив',
    ];
    final val = d != null ? '  ${d.name} = ${d.expr} (${d.display})' : (c.type.isDimension ? '  = ${n(c.value)}' : '');
    b.writeln('     c${c.id} ${c.type.name}(${c.refs.map((r) => 'e$r').join(', ')})$val'
        '${tags.isEmpty ? '' : '  [${tags.join(', ')}]'}');
  }
}
