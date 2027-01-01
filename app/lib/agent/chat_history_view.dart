/// Окно истории: разговоры всех проектов, чтение, продолжение, удаление.
library;

import 'package:material_ui/material_ui.dart';

import '../widgets/glass.dart';
import '../widgets/glass_dialog.dart';
import 'agent_panel.dart' show AgentItemView;
import 'agent_controller.dart';
import 'chat_history.dart';
import '../widgets/bs_icons.dart';

/// Показать историю; выбранный разговор открывается в панели.
Future<void> showAgentHistory(BuildContext context, AgentController a) =>
    showDialog<void>(context: context, builder: (_) => _HistoryDialog(a: a));

class _HistoryDialog extends StatefulWidget {
  const _HistoryDialog({required this.a});
  final AgentController a;

  @override
  State<_HistoryDialog> createState() => _HistoryDialogState();
}

class _HistoryDialogState extends State<_HistoryDialog> {
  AgentController get a => widget.a;
  List<ChatGroup>? _groups;
  String _query = '';
  String? _error;

  /// Что человек сам развернул или свернул.
  final _open = <String, bool>{};
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final g = await a.chatHistory();
      if (mounted) setState(() => _groups = g);
    } on Object catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  static String _when(DateTime t) {
    if (t.year <= 2000) return '';
    String two(int v) => '$v'.padLeft(2, '0');
    return '${two(t.day)}.${two(t.month)}.${t.year} ${two(t.hour)}:${two(t.minute)}';
  }

  Future<void> _go(SavedChat c) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    // подключение к агенту бывает долгим: его ход видно в панели
    final started = a.openChat(c);
    final e = await Future.any([started, Future<String?>.delayed(const Duration(milliseconds: 300))]);
    if (!mounted) return;
    if (e == null) return Navigator.pop(context);
    setState(() {
      _busy = false;
      _error = e;
    });
  }

  Future<void> _read(SavedChat c, bool own) async {
    final items = await a.readChat(c);
    if (!mounted) return;
    if (items == null) return setState(() => _error = 'Запись этого разговора не читается');
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => GlassDialog(
        maxWidth: 640,
        title: Text(c.title),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Закрыть')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(own ? 'Продолжить' : 'Продолжить здесь'),
          ),
        ],
        children: [
          for (final i in items)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: AgentItemView(a: a, item: i, last: false),
            ),
        ],
      ),
    );
    if (go == true && mounted) await _go(c);
  }

  Future<void> _rename(SavedChat c) async {
    final text = TextEditingController(text: c.title);
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => GlassDialog(
        title: const Text('Название разговора'),
        content: TextField(
          key: const ValueKey('chatTitle'),
          controller: text,
          autofocus: true,
          onSubmitted: (s) => Navigator.pop(ctx, s),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, text.text), child: const Text('Сохранить')),
        ],
      ),
    );
    if (v == null || v.trim().isEmpty) return;
    final e = await a.renameChat(c, v.trim());
    if (mounted) setState(() => _error = e);
    await _load();
  }

  Future<void> _delete(SavedChat c) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => GlassDialog(
        title: const Text('Удалить разговор?'),
        content: Text('«${c.title}» удалится насовсем. Модель не изменится.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Удалить')),
        ],
      ),
    );
    if (ok != true) return;
    final e = await a.deleteChat(c);
    if (mounted) setState(() => _error = e);
    await _load();
  }

  Widget _chat(SavedChat c, bool own) => ListTile(
    contentPadding: const EdgeInsets.only(left: 8),
    selected: c.id == a.currentChatId,
    title: Text(c.title.isEmpty ? 'Без названия' : c.title, maxLines: 2, overflow: TextOverflow.ellipsis),
    subtitle: Text([_when(c.updated), c.agentName].where((s) => s.isNotEmpty).join(' · ')),
    onTap: _busy ? null : () => _go(c),
    trailing: Builder(
      builder: (ctx) => GlassButton(
        icon: StdIcons.moreVert,
        tooltip: 'Действия с разговором',
        small: true,
        onPressed: () async {
          final box = ctx.findRenderObject()! as RenderBox;
          final v = await showGlassMenu<String>(ctx, box.localToGlobal(Offset.zero), [
            if (c.stored) const GlassMenuItem(value: 'read', label: 'Прочитать'),
            GlassMenuItem(value: 'go', label: own ? 'Продолжить' : 'Продолжить здесь'),
            if (c.stored || (a.client?.canSetTitle ?? false)) const GlassMenuItem(value: 'name', label: 'Переименовать'),
            const GlassMenuItem(value: 'delete', label: 'Удалить', danger: true),
          ]);
          if (!mounted) return;
          switch (v) {
            case 'read':
              await _read(c, own);
            case 'go':
              await _go(c);
            case 'name':
              await _rename(c);
            case 'delete':
              await _delete(c);
          }
        },
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final muted = TextStyle(fontSize: 13, color: GlassScope.paletteOf(context).textMuted);
    final all = _groups;
    final q = _query.trim().toLowerCase();
    final shown = <(ChatGroup, List<SavedChat>)>[
      for (final g in all ?? const <ChatGroup>[])
        if (q.isEmpty || g.title.toLowerCase().contains(q))
          (g, g.chats)
        else if (g.chats.where((c) => c.title.toLowerCase().contains(q)).toList() case final hit when hit.isNotEmpty)
          (g, hit),
    ];
    return GlassDialog(
      title: const Text('История разговоров'),
      children: [
        if (_error ?? a.history.error case final e?) Text(e),
        if (all == null && _error == null) const Center(child: CircularProgressIndicator()),
        if (all?.isEmpty ?? false) const Text('Пока пусто: разговоры появятся здесь после первого сообщения.'),
        if (all?.isNotEmpty ?? false)
          TextField(
            key: const ValueKey('historySearch'),
            onChanged: (s) => setState(() => _query = s),
            decoration: const InputDecoration(
              isDense: true,
              prefixIcon: BsIconView(BsIcons.search, size: 20),
              hintText: 'Название разговора или проекта',
            ),
          ),
        if (q.isNotEmpty && shown.isEmpty) const Padding(padding: EdgeInsets.only(top: 12), child: Text('Ничего не нашлось')),
        for (final (g, chats) in shown) ...[
          InkWell(
            onTap: () => setState(() => _open[g.project] = !_isOpen(g, q)),
            child: Padding(
              padding: const EdgeInsets.only(top: 12, bottom: 6),
              child: Row(
                children: [
                  BsIconView(_isOpen(g, q) ? StdIcons.expandLess : StdIcons.expandMore, size: 18),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      g.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                    ),
                  ),
                  Text(g.current && g.project.isNotEmpty ? 'открыт · ${chats.length}' : '${chats.length}', style: muted),
                ],
              ),
            ),
          ),
          if (_isOpen(g, q)) ...[
            if (!g.current) Text('Продолжится копия, исходный разговор останется.', style: muted),
            for (final c in chats) _chat(c, g.current),
          ],
        ],
      ],
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Закрыть'))],
    );
  }

  /// Открытый проект развёрнут, остальные — по нажатию; при поиске видно всё.
  bool _isOpen(ChatGroup g, String q) => q.isNotEmpty || (_open[g.project] ?? (g.current || _groups!.length == 1));
}
