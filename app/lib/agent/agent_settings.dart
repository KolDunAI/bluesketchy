/// Окна агента: настройки, доступ с планшета.
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openai_agent_chat/openai_agent_chat.dart' show ConnectionForm;
import 'package:url_launcher/url_launcher.dart';

import '../theme/palette.dart';
import '../widgets/glass.dart';
import '../widgets/glass_dialog.dart';
import 'agent_bridge.dart';
import 'agent_config.dart';
import 'agent_controller.dart';
import 'agent_markdown.dart' show AgentCode;
import 'agent_mistakes.dart';
import 'app_control.dart';
import 'terminals.dart' show stripAnsi;
import 'window_shot.dart';
import '../widgets/bs_icons.dart';

String stripForView(String s) => stripAnsi(s).trimRight();

/// Мост приложения; null — в тестах.
AgentBridge? agentBridge;

Future<void> showAgentSettings(BuildContext context, AgentController a) =>
    showDialog<void>(context: context, builder: (_) => _SettingsDialog(a: a));

class _SettingsDialog extends StatefulWidget {
  const _SettingsDialog({required this.a});
  final AgentController a;

  @override
  State<_SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<_SettingsDialog> {
  AgentController get a => widget.a;
  String? _msg;
  bool _loading = false;

  Future<void> _registry() async {
    setState(() => _loading = true);
    try {
      final all = await fetchAgentRegistry();
      if (!mounted) return;
      final known = {for (final x in a.agents) x.id};
      final pick = await showDialog<AgentConfig>(
        context: context,
        builder: (ctx) => GlassDialog(
          title: const Text('Реестр агентов ACP'),
          children: [
            for (final x in all)
              if (!known.contains(x.id))
                ListTile(
                  title: Text(x.name),
                  subtitle: Text('${x.description}\n${x.subtitle}'),
                  onTap: () => Navigator.pop(ctx, x),
                ),
          ],
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Закрыть'))],
        ),
      );
      if (pick != null) a.saveAgent(pick);
    } on Object catch (e) {
      _msg = 'Реестр не загрузился: $e';
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([a, a.settings, ?agentBridge, ?AppControl.instance]),
    builder: (context, _) {
      final p = GlassScope.paletteOf(context);
      final muted = TextStyle(fontSize: 13, color: p.textMuted);
      final own = {for (final x in a.custom) x.id};
      final b = agentBridge;
      return GlassDialog(
        title: const Text('Агент'),
        maxWidth: 560,
        children: [
          Text(
            'Подходит любой агент с поддержкой Agent Client Protocol или любая модель по ключу API.',
            style: muted,
          ),
          const PanelLabel('Кто работает'),
          for (final x in a.agents)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(a.selected?.id == x.id ? Icons.radio_button_checked : Icons.radio_button_unchecked),
              title: Text(x.name),
              subtitle: Text(x.subtitle, maxLines: 2, overflow: TextOverflow.ellipsis),
              onTap: () => a.select(x),
              trailing: !own.contains(x.id)
                  ? null
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        GlassButton(
                          icon: BsIcons.edit,
                          tooltip: 'Изменить ${x.name}',
                          small: true,
                          onPressed: () => switch (x.kind) {
                            AgentKind.api => editApiAgent(context, a, x),
                            AgentKind.remote => editRemoteAgent(context, a, x),
                            AgentKind.local => _editLocal(context, a, x),
                          },
                        ),
                        GlassButton(
                          icon: BsIcons.delete,
                          tooltip: 'Убрать ${x.name}',
                          small: true,
                          onPressed: () => a.removeAgent(x.id),
                        ),
                      ],
                    ),
            ),
          Wrap(
            spacing: 8,
            children: [
              TextButton.icon(
                onPressed: () => editApiAgent(context, a),
                icon: const BsIconView(BsIcons.chatKey, size: 18),
                label: const Text('По ключу API'),
              ),
              if (canRunLocalAgents) ...[
                TextButton.icon(
                  onPressed: _loading ? null : _registry,
                  icon: const BsIconView(BsIcons.chatDiscover, size: 18),
                  label: Text(_loading ? 'Загружаю…' : 'Из реестра'),
                ),
                TextButton.icon(
                  onPressed: () => _editLocal(context, a),
                  icon: const BsIconView(BsIcons.chatTerminal, size: 18),
                  label: const Text('Своя команда'),
                ),
              ],
              TextButton.icon(
                onPressed: () => editRemoteAgent(context, a),
                icon: const BsIconView(BsIcons.chatConnect, size: 18),
                label: const Text('По ссылке'),
              ),
            ],
          ),
          if (_msg != null) Text(_msg!, style: muted),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Править модель без вопросов'),
            subtitle: const Text('Правки агента видны в истории и отменяются. Об остальном он спрашивает по своему режиму.'),
            value: a.autoApproveModel,
            onChanged: (v) => a.autoApproveModel = v,
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Частые ошибки агентов'),
            subtitle: const Text('Агенты читают этот список перед работой и сами его пополняют'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => showAgentMistakes(context, a.mistakes),
          ),
          if (a.client?.canLogout ?? false)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () async {
                  final e = await a.signOut();
                  if (mounted) setState(() => _msg = e);
                },
                icon: const BsIconView(BsIcons.chatLogout, size: 18),
                label: const Text('Выйти из аккаунта агента'),
              ),
            ),
          if (AppControl.instance case final ctl?)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Управление из Claude Code на этом ПК'),
              subtitle: Text(ctl.error ?? 'Claude Code видит и правит модель, открытую в этом окне'),
              value: ctl.enabled,
              onChanged: (v) => ctl.enabled = v,
            ),
          if (b != null && canRunLocalAgents) ...[
            const PanelLabel('Доступ с планшета'),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Пускать планшет к агенту на этом ПК'),
              subtitle: Text(
                b.error ??
                    (b.running
                        ? 'Включено${b.clients > 0 ? ', подключено: ${b.clients}' : ''}'
                        : 'Планшет и ПК должны быть в одной домашней сети'),
              ),
              value: b.enabled,
              onChanged: b.setEnabled,
            ),
            if (b.running) ...[
              for (final l in b.links.take(3))
                Row(
                  children: [
                    Expanded(child: HiddenOnShot(child: AgentCode(l, maxHeight: 60))),
                    GlassButton(
                      icon: BsIcons.copy,
                      tooltip: 'Скопировать ссылку',
                      small: true,
                      onPressed: () => Clipboard.setData(ClipboardData(text: l)),
                    ),
                  ],
                ),
              Text(
                'Введите ссылку на планшете: Агент → «Ввести ссылку с ПК». Кто знает ссылку, может запускать агента на этом '
                'компьютере, поэтому не пересылайте её. Связь не шифруется: включайте только в своей сети.',
                style: muted,
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(onPressed: b.renewToken, child: const Text('Сменить ключ')),
              ),
            ],
          ],
        ],
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Готово'))],
      );
    },
  );
}

/// Список частых ошибок: что читают агенты. Записи агентов можно убрать.
Future<void> showAgentMistakes(BuildContext context, AgentMistakes list) =>
    showDialog<void>(context: context, builder: (_) => _MistakesDialog(list));

class _MistakesDialog extends StatefulWidget {
  const _MistakesDialog(this.list);
  final AgentMistakes list;

  @override
  State<_MistakesDialog> createState() => _MistakesDialogState();
}

class _MistakesDialogState extends State<_MistakesDialog> {
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_run(widget.list.load));
  }

  Future<void> _run(Future<void> Function() job) async {
    try {
      await job();
      _error = null;
    } on Object catch (e) {
      _error = 'Список не читается: $e';
    }
    if (mounted) setState(() {});
  }

  Widget _tile(AgentMistake m) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(m.problem),
    subtitle: Text(m.count > 1 ? '${m.fix}\nВстретилась раз: ${m.count}' : m.fix),
    trailing: m.builtin
        ? null
        : GlassButton(
            icon: BsIcons.delete,
            tooltip: 'Убрать запись',
            small: true,
            onPressed: () => _run(() => widget.list.remove(m.id)),
          ),
  );

  @override
  Widget build(BuildContext context) => GlassDialog(
    title: const Text('Частые ошибки агентов'),
    maxWidth: 560,
    children: [
      if (_error != null) Text(_error!),
      const PanelLabel('Записали агенты'),
      if (widget.list.own.isEmpty) const Text('Пока пусто: запись появится, когда агент найдёт выход из новой ошибки.'),
      for (final m in widget.list.own) _tile(m),
      const PanelLabel('Известные заранее'),
      for (final m in kKnownMistakes) _tile(m),
    ],
    actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Закрыть'))],
  );
}

Future<void> _editLocal(BuildContext context, AgentController a, [AgentConfig? old]) => _form(
  context,
  title: old == null ? 'Своя команда' : old.name,
  hint: 'Программа, которая говорит по ACP через stdin и stdout.',
  fields: [
    ('Название', old?.name ?? ''),
    ('Команда', old == null ? '' : joinArgs([old.command, ...old.args])),
    ('Переменные (ИМЯ=значение, по одной в строке)', old?.env.entries.map((e) => '${e.key}=${e.value}').join('\n') ?? ''),
  ],
  onSave: (v) {
    final cmd = splitArgs(v[1]);
    if (cmd.isEmpty) return 'Введите команду';
    final env = <String, String>{};
    for (final l in v[2].split('\n')) {
      if (l.trim().isEmpty) continue;
      final i = l.indexOf('=');
      if (i <= 0) return 'Переменная без знака «=»: $l';
      env[l.substring(0, i).trim()] = l.substring(i + 1).trim();
    }
    a.saveAgent(
      AgentConfig(
        id: old?.id ?? 'own-${DateTime.now().millisecondsSinceEpoch}',
        name: v[0].trim().isEmpty ? cmd.first : v[0].trim(),
        command: cmd.first,
        args: cmd.sublist(1),
        env: env,
      ),
    );
    return null;
  },
);

Future<void> editRemoteAgent(BuildContext context, AgentController a, [AgentConfig? old]) => _form(
  context,
  title: 'Подключение по ссылке',
  hint: 'Ссылка из BlueSketch на ПК: Настройки агента → «Доступ с планшета». Подойдёт и другой сервер ACP по WebSocket, '
      'но без инструментов модели.',
  fields: [
    ('Ссылка ws://…', old == null ? '' : '${old.url}${old.token.isEmpty ? '' : '#${Uri.encodeComponent(old.token)}'}'),
    ('Название', old?.name ?? 'Мой ПК'),
  ],
  onSave: (v) {
    final l = AgentConfig.parseLink(v[0]);
    if (l == null) return 'Ссылка должна начинаться с ws:// или wss://';
    final c = AgentConfig(
      id: old?.id ?? 'link-${DateTime.now().millisecondsSinceEpoch}',
      name: v[1].trim().isEmpty ? 'Мой ПК' : v[1].trim(),
      kind: AgentKind.remote,
      url: l.$1,
      token: l.$2,
      cwd: old?.cwd ?? '',
    );
    a.saveAgent(c);
    if (old == null) {
      a.settings.setJson('agentSelected', c.id);
      unawaited(a.disconnect().then((_) => a.connect()));
    }
    return null;
  },
);

/// Окно библиотеки чата в стиле приложения.
Widget chatDialog(BuildContext context, String title, Widget child) =>
    GlassDialog(title: Text(title), maxWidth: 560, content: Material(type: MaterialType.transparency, child: child));

/// Подключить модель по ключу API; новая сразу становится выбранной.
Future<void> editApiAgent(BuildContext context, AgentController a, [AgentConfig? old]) => showDialog<void>(
  context: context,
  builder: (ctx) => chatDialog(
    ctx,
    'Агент по ключу API',
    HiddenOnShot(child: ConnectionForm(
      initial: old?.api,
      http: a.chatHttp,
      submitLabel: old == null ? 'Подключить' : 'Сохранить',
      keyNote:
          'Ключ хранится в настройках приложения на этом устройстве без шифрования и отправляется только '
          'выбранному сервису. Туда же уходят ваши сообщения, описание и картинки модели.',
      dialogBuilder: chatDialog,
      onLink: (u) => launchUrl(Uri.parse(u), mode: LaunchMode.externalApplication),
      onCancel: () => Navigator.pop(ctx),
      onSubmit: (c) {
        Navigator.pop(ctx);
        final x = AgentConfig.byKey(old?.id ?? 'api-${DateTime.now().millisecondsSinceEpoch}', c);
        a.saveAgent(x);
        if (old == null) unawaited(a.select(x));
      },
    )),
  ),
);

Future<void> _form(
  BuildContext context, {
  required String title,
  required String hint,
  required List<(String, String)> fields,
  required String? Function(List<String>) onSave,
}) => showDialog<void>(
  context: context,
  builder: (_) => _FormDialog(title: title, hint: hint, fields: fields, onSave: onSave),
);

class _FormDialog extends StatefulWidget {
  const _FormDialog({required this.title, required this.hint, required this.fields, required this.onSave});
  final String title, hint;
  final List<(String, String)> fields;
  final String? Function(List<String>) onSave;

  @override
  State<_FormDialog> createState() => _FormDialogState();
}

class _FormDialogState extends State<_FormDialog> {
  late final _c = [for (final f in widget.fields) TextEditingController(text: f.$2)];
  String? _error;

  @override
  void dispose() {
    for (final c in _c) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => GlassDialog(
    title: Text(widget.title),
    children: [
      Text(widget.hint, style: TextStyle(fontSize: 13, color: GlassScope.paletteOf(context).textMuted)),
      for (final (i, f) in widget.fields.indexed)
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: HiddenOnShot(
            child: TextField(
              controller: _c[i],
              autofocus: i == 0,
              minLines: 1,
              maxLines: f.$1.contains('строке') ? 4 : 1,
              decoration: InputDecoration(labelText: f.$1),
            ),
          ),
        ),
      if (_error != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(_error!, style: const TextStyle(color: SemanticColors.warning)),
        ),
    ],
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Отмена')),
      FilledButton(
        onPressed: () {
          final e = widget.onSave([for (final c in _c) c.text]);
          e == null ? Navigator.pop(context) : setState(() => _error = e);
        },
        child: const Text('Сохранить'),
      ),
    ],
  );
}
