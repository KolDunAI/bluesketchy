/// Панель агента: разговор, инструменты, разрешения, выбор модели и режима.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:openai_agent_chat/openai_agent_chat.dart' show AgentChatView, ChatAttachment;
import 'package:url_launcher/url_launcher.dart';

import '../model/model_view.dart' show Camera;
import '../theme/palette.dart';
import '../widgets/glass.dart';
import '../widgets/glass_dialog.dart';
import 'acp_client.dart';
import 'agent_controller.dart';
import 'agent_items.dart';
import 'agent_markdown.dart';
import 'agent_settings.dart';
import 'api_chat.dart' show kModelToolTitles;

/// Открыть ссылку только после показа полного адреса.
Future<bool> confirmOpenUrl(BuildContext context, Uri url, {String? message}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => GlassDialog(
      title: Text('Открыть ${url.host}?'),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [if (message != null) Text(message), const SizedBox(height: 8), SelectableText('$url')],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Открыть в браузере')),
      ],
    ),
  );
  return ok == true && await launchUrl(url, mode: LaunchMode.externalApplication);
}

class AgentPanel extends StatefulWidget {
  const AgentPanel({super.key, required this.a, required this.camera, required this.onClose, this.active = true});
  final AgentController a;
  final Camera Function() camera;
  final VoidCallback onClose;

  /// Панель открыта (закрытая живёт в дереве, но не подключается сама).
  final bool active;

  @override
  State<AgentPanel> createState() => _AgentPanelState();
}

class _AgentPanelState extends State<AgentPanel> {
  AgentController get a => widget.a;
  final _text = TextEditingController();
  final _focus = FocusNode(debugLabel: 'agent');
  final _images = <Uint8List>[];
  String? _shown;

  @override
  void initState() {
    super.initState();
    _text.addListener(() => setState(() {}));
    _auto();
  }

  @override
  void didUpdateWidget(AgentPanel old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) {
      _auto();
      _focus.requestFocus();
    }
  }

  /// Агента уже выбирали — подключаемся сразу; первый раз выбирает человек.
  void _auto() {
    if (!widget.active || a.state != AgentState.off || a.settings.json('agentSelected') == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(a.connect()));
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _say(String? s) {
    if (s != null && mounted) setState(() => _shown = s);
  }

  Future<void> _send() async {
    final t = _text.text, im = [..._images];
    if (a.running || a.busy || (t.trim().isEmpty && im.isEmpty)) return;
    await a.connect();
    if (!mounted || a.state != AgentState.ready) return;
    setState(() {
      _text.clear();
      _images.clear();
      _shown = null;
    });
    unawaited(a.send(t, images: im));
  }

  Future<void> _attach(BuildContext ctx) async {
    final v = await _menu(ctx, const [
      GlassMenuItem(value: 'view', label: 'Текущий вид', icon: Icons.view_in_ar_outlined),
      GlassMenuItem(value: 'file', label: 'Картинка из файла', icon: Icons.image_outlined),
    ]);
    try {
      final png = switch (v) {
        'view' => await a.captureView(widget.camera()),
        'file' => await _fromFile(),
        _ => null,
      };
      if (png != null && mounted) setState(() => _images.add(png));
    } on Object catch (e) {
      _say('Не получилось приложить: $e');
    }
  }

  static Future<Uint8List?> _fromFile() async {
    final f = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(label: 'Картинки', extensions: ['png', 'jpg', 'jpeg', 'webp', 'bmp', 'gif'], mimeTypes: ['image/*']),
      ],
    );
    if (f == null) return null;
    // к размеру, который принимают агенты, и в один формат
    var im = img.decodeImage(await f.readAsBytes());
    if (im == null) throw const FormatException('файл не читается как картинка');
    im = img.bakeOrientation(im);
    if (math.max(im.width, im.height) > 1568) {
      im = im.width > im.height ? img.copyResize(im, width: 1568) : img.copyResize(im, height: 1568);
    }
    return img.encodePng(im);
  }

  static const _suggestions = [
    'Опиши эту модель и найди в ней ошибки',
    'Скругли выбранные рёбра на 1 мм',
    'Проверь, что все стенки не тоньше 0,4 мм для печати',
  ];

  Future<void> _clearChat() async {
    final chat = a.chat;
    if (chat == null || chat.messages.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => GlassDialog(
        title: const Text('Начать новый разговор?'),
        content: const Text('Этот разговор удалится. Модель не изменится.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Начать')),
        ],
      ),
    );
    if (ok == true) chat.clear();
  }

  Widget _chatView(BuildContext context) => AgentChatView(
    key: ObjectKey(a.chat),
    controller: a.chat!,
    focusNode: _focus,
    emptyText: 'Опишите, что построить или изменить. Агент видит, что выбрано на модели.',
    suggestions: _suggestions,
    dialogBuilder: chatDialog,
    onLink: (s) {
      final u = Uri.tryParse(s);
      if (u != null) unawaited(confirmOpenUrl(context, u));
    },
    attachments: [
      ChatAttachment('Текущий вид', Icons.view_in_ar_outlined, () => a.captureView(widget.camera())),
      ChatAttachment('Картинка из файла', Icons.image_outlined, _fromFile),
    ],
  );

  static Future<T?> _menu<T>(BuildContext ctx, List<GlassMenuItem<T>> items, {double width = 248}) {
    final b = ctx.findRenderObject()! as RenderBox;
    return showGlassMenu<T>(ctx, b.localToGlobal(Offset.zero), items, width: width);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([a, a.settings, ?a.editor]),
    builder: (context, _) => GlassCard(
      solid: true,
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 10),
      // свои клавиши правки текста ближе к полю, чем клавиши редактора
      child: DefaultTextEditingShortcuts(
        child: FocusTraversalGroup(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _header(context),
              const SizedBox(height: 6),
              Expanded(child: a.chat == null ? _body(context) : _chatView(context)),
              if (_shown != null) _note(context, _shown!, onClose: () => setState(() => _shown = null)),
              for (final q in a.asks.take(1))
                Flexible(
                  flex: 0,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 340),
                    child: SingleChildScrollView(child: _AskCard(key: ObjectKey(q), ask: q)),
                  ),
                ),
              if (a.state == AgentState.ready) _composer(context),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _header(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final c = a.client;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                a.sessionTitle.isNotEmpty ? a.sessionTitle : 'Агент',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: p.text),
              ),
              Text(
                [
                  a.state == AgentState.off && a.chat == null ? 'не подключён' : a.selected?.name ?? 'не выбран',
                  if (a.usedTokens != null && (a.contextSize ?? 0) > 0)
                    'контекст ${(100 * a.usedTokens! / a.contextSize!).round()} %',
                  ?a.cost,
                ].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: p.textMuted),
              ),
            ],
          ),
        ),
        if (a.chat != null)
          GlassButton(
            icon: Icons.add_comment_outlined,
            tooltip: 'Новый разговор',
            small: true,
            onPressed: _clearChat,
          ),
        if (a.state == AgentState.ready) ...[
          GlassButton(
            icon: Icons.add_comment_outlined,
            tooltip: 'Новый разговор',
            small: true,
            onPressed: a.busy ? null : () => a.openSession(null),
          ),
          if (c?.canList ?? false)
            GlassButton(
              icon: Icons.history,
              tooltip: 'Прошлые разговоры',
              small: true,
              onPressed: a.busy ? null : () => showAgentHistory(context, a),
            ),
        ],
        GlassButton(
          icon: Icons.tune,
          tooltip: 'Настройки агента',
          small: true,
          onPressed: () => showAgentSettings(context, a),
        ),
        GlassButton(icon: Icons.close, tooltip: 'Закрыть панель', small: true, onPressed: widget.onClose),
      ],
    );
  }

  Widget _center(List<Widget> children) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(12),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
    ),
  );

  Widget _body(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final muted = TextStyle(color: p.textMuted, fontSize: 13, height: 1.4);
    switch (a.state) {
      case AgentState.off:
        final all = a.agents;
        return _center([
          Text(
            all.isEmpty
                ? 'На планшете агент работает по ключу API или через ваш компьютер. Для второго откройте BlueSketch на ПК, включите там в настройках '
                      'агента «Доступ с планшета» и введите показанную ссылку здесь.'
                : 'Агент видит открытую модель и может её строить: чертежи, операции, параметры. Каждую правку можно '
                      'отменить. Чем подключиться?',
            textAlign: TextAlign.center,
            style: muted,
          ),
          const SizedBox(height: 12),
          for (final x in all)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: GlassButton(
                icon: Icons.smart_toy_outlined,
                label: x.name,
                tooltip: 'Подключить ${x.name}: ${x.subtitle}',
                expand: true,
                onPressed: () async {
                  await a.select(x);
                  a.settings.setJson('agentSelected', x.id);
                  await a.connect();
                },
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: GlassButton(
              icon: Icons.key,
              label: 'По ключу API',
              tooltip: 'Подключить модель по ключу и названию',
              expand: true,
              onPressed: () => editApiAgent(context, a),
            ),
          ),
          GlassButton(
            icon: Icons.add_link,
            label: all.isEmpty ? 'Ввести ссылку с ПК' : 'Другой агент',
            tooltip: all.isEmpty ? 'Ввести ссылку с ПК' : 'Добавить другого агента',
            expand: true,
            primary: all.isEmpty,
            onPressed: () => all.isEmpty ? editRemoteAgent(context, a) : showAgentSettings(context, a),
          ),
        ]);
      case AgentState.connecting:
        return _center([
          const Center(child: CircularProgressIndicator()),
          const SizedBox(height: 14),
          Text(
            'Подключаю ${a.selected?.name ?? 'агента'}…\nВ первый раз он скачивается: при медленном интернете это надолго.',
            textAlign: TextAlign.center,
            style: muted,
          ),
          const SizedBox(height: 10),
          TextButton(onPressed: a.disconnect, child: const Text('Отмена')),
        ]);
      case AgentState.failed:
        return _center([
          Icon(Icons.link_off, color: p.textMuted, size: 30),
          const SizedBox(height: 8),
          Text('Связи с агентом нет', textAlign: TextAlign.center, style: muted.copyWith(color: p.text)),
          const SizedBox(height: 8),
          if ((a.error ?? '').isNotEmpty) AgentCode(a.error!),
          const SizedBox(height: 12),
          GlassButton(
            icon: Icons.refresh,
            label: 'Подключиться снова',
            tooltip: 'Подключиться снова',
            primary: true,
            expand: true,
            onPressed: a.connect,
          ),
        ]);
      case AgentState.needAuth:
        final ways = a.client?.authMethods ?? const <AcpAuthMethod>[];
        final can = [
          for (final m in ways)
            if (a.canUse(m)) m,
        ];
        return _center([
          Icon(Icons.lock_outline, color: p.textMuted, size: 30),
          const SizedBox(height: 8),
          Text(
            can.isEmpty
                ? 'Агенту нужен вход в аккаунт. Войдите на компьютере, где он работает, и подключитесь снова.'
                : 'Агенту нужен вход в аккаунт. Пароль вводится на странице самого сервиса, BlueSketch его не видит.',
            textAlign: TextAlign.center,
            style: muted,
          ),
          const SizedBox(height: 12),
          for (final m in can)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: GlassButton(
                icon: m.terminal ? Icons.terminal : Icons.login,
                label: m.name,
                tooltip: [m.name, m.description, if (m.terminal) 'откроется окно консоли'].where((s) => s.isNotEmpty).join(' · '),
                expand: true,
                onPressed: a.signingIn ? null : () async => _say(await a.signIn(m)),
              ),
            ),
          if (a.signingIn)
            Text('Закончите вход в открывшемся окне…', textAlign: TextAlign.center, style: muted)
          else
            TextButton(
              onPressed: () async {
                await a.disconnect();
                await a.connect();
              },
              child: const Text('Проверить снова'),
            ),
        ]);
      case AgentState.ready:
        if (a.items.isEmpty) {
          return a.busy
              ? const Center(child: CircularProgressIndicator())
              : _center([
                  Text(
                    'Опишите, что построить или изменить. Агент видит, что выбрано на модели.',
                    textAlign: TextAlign.center,
                    style: muted,
                  ),
                  const SizedBox(height: 12),
                  for (final s in _suggestions)
                    TextButton(
                      onPressed: () {
                        _text.text = s;
                        _focus.requestFocus();
                      },
                      child: Text(s, textAlign: TextAlign.center),
                    ),
                ]);
        }
        final n = a.items.length;
        return SelectionArea(
          child: ListView.builder(
            reverse: true,
            padding: const EdgeInsets.fromLTRB(0, 4, 4, 8),
            itemCount: n + 1,
            itemBuilder: (context, i) {
              if (i == 0) {
                return a.running
                    ? Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Row(
                          children: [
                            const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                            const SizedBox(width: 8),
                            Text(a.stopping ? 'Останавливаю…' : 'Работает…', style: muted),
                          ],
                        ),
                      )
                    : const SizedBox.shrink();
              }
              final it = a.items[n - i];
              return Padding(
                key: ObjectKey(it),
                padding: const EdgeInsets.only(top: 10),
                child: _AgentItemView(a: a, item: it, last: i == 1),
              );
            },
          ),
        );
    }
  }

  Widget _note(BuildContext context, String s, {required VoidCallback onClose}) {
    final p = GlassScope.paletteOf(context);
    return Row(
      children: [
        Expanded(child: Text(s, style: TextStyle(fontSize: 13, color: p.text))),
        GlassButton(icon: Icons.close, tooltip: 'Скрыть', small: true, onPressed: onClose),
      ],
    );
  }

  // ---- поле ввода ----------------------------------------------------------

  Iterable<Json> get _slash {
    final t = _text.text;
    if (!t.startsWith('/') || t.contains(RegExp(r'\s'))) return const [];
    return a.commands.where((c) => '${c['name']}'.toLowerCase().startsWith(t.substring(1).toLowerCase())).take(6);
  }

  Widget _composer(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final sel = a.selectedCount;
    final slash = _slash.toList();
    return Padding(
      padding: const EdgeInsets.only(right: 4, top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final c in slash)
            InkWell(
              onTap: () {
                _text.value = TextEditingValue(
                  text: '/${c['name']} ',
                  selection: TextSelection.collapsed(offset: '${c['name']}'.length + 2),
                );
                _focus.requestFocus();
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 6),
                child: Text.rich(
                  TextSpan(
                    text: '/${cleanLabel(c['name'])}  ',
                    style: TextStyle(fontWeight: FontWeight.w700, color: p.text, fontSize: 13),
                    children: [
                      TextSpan(
                        text: cleanLabel(c['description']),
                        style: TextStyle(fontWeight: FontWeight.w400, color: p.textMuted),
                      ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          if (_images.isNotEmpty || sel > 0)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (sel > 0)
                    Tooltip(
                      message: 'Агент узнает, что выбрано в редакторе',
                      child: Text('Выбрано: $sel', style: TextStyle(fontSize: 12, color: p.textMuted)),
                    ),
                  for (final i in _images)
                    Tooltip(
                      message: 'Убрать картинку',
                      child: InkWell(
                        onTap: () => setState(() => _images.remove(i)),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Image.memory(i, width: 64, height: 48, fit: BoxFit.cover),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (a.client?.promptImages ?? false)
                Builder(
                  builder: (ctx) => GlassButton(
                    icon: Icons.add_photo_alternate_outlined,
                    tooltip: 'Приложить картинку или вид',
                    onPressed: () => _attach(ctx),
                  ),
                ),
              Expanded(
                child: Focus(
                  onKeyEvent: (_, e) {
                    final enter = e.logicalKey == LogicalKeyboardKey.enter || e.logicalKey == LogicalKeyboardKey.numpadEnter;
                    if (e is! KeyDownEvent || !enter || HardwareKeyboard.instance.isShiftPressed) {
                      return KeyEventResult.ignored;
                    }
                    if (_text.value.composing.isValid && !_text.value.composing.isCollapsed) return KeyEventResult.ignored;
                    _send();
                    return KeyEventResult.handled;
                  },
                  child: TextField(
                    key: const ValueKey('agentInput'),
                    controller: _text,
                    focusNode: _focus,
                    minLines: 1,
                    maxLines: 6,
                    style: TextStyle(fontSize: 14, color: p.text),
                    decoration: InputDecoration(
                      hintText: 'Что сделать?',
                      hintStyle: TextStyle(color: p.textMuted),
                      isDense: true,
                      filled: true,
                      fillColor: p.glassFill,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(Dims.fieldRadius),
                        borderSide: BorderSide(color: p.glassBorder),
                      ),
                    ),
                  ),
                ),
              ),
              if (a.running)
                GlassButton(
                  icon: Icons.stop,
                  tooltip: 'Остановить',
                  primary: true,
                  onPressed: a.stopping ? null : a.stop,
                )
              else
                GlassButton(
                  icon: Icons.arrow_upward,
                  tooltip: 'Отправить (Enter)',
                  primary: true,
                  onPressed: a.busy || (_text.text.trim().isEmpty && _images.isEmpty) ? null : _send,
                ),
            ],
          ),
          _options(context),
        ],
      ),
    );
  }

  Widget _options(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    Widget pick(String label, String tip, List<GlassMenuItem<String>> items, Future<String?> Function(String) set) =>
        Builder(
          builder: (ctx) => Tooltip(
            message: tip,
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () async {
                final v = await _menu(ctx, items, width: 280);
                if (v != null) _say(await set(v));
              },
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 32, maxWidth: 170),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: p.textMuted),
                        ),
                      ),
                      Icon(Icons.expand_more, size: 14, color: p.textMuted),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
    final byOption = a.options.any((o) => o['category'] == 'mode');
    return Wrap(
      children: [
        for (final o in a.options)
          if (o['type'] == 'boolean')
            pick(
              '${cleanLabel(o['name'])}: ${o['currentValue'] == true ? 'да' : 'нет'}',
              cleanLabel(o['description'] ?? o['name']),
              [
                GlassMenuItem(value: 'true', label: 'Включить', checked: o['currentValue'] == true),
                GlassMenuItem(value: 'false', label: 'Выключить', checked: o['currentValue'] != true),
              ],
              (v) => a.setOption(o, v == 'true'),
            )
          else
            pick(
              [
                    for (final x in asJsonList(o['options']))
                      for (final y in x['options'] is List ? asJsonList(x['options']) : [x])
                        if (y['value'] == o['currentValue']) cleanLabel(y['name']),
                  ].firstOrNull ??
                  '${o['currentValue']}',
              '${cleanLabel(o['name'])}${o['description'] == null ? '' : ': ${cleanLabel(o['description'])}'}',
              [
                GlassMenuItem.header(cleanLabel(o['name'])),
                for (final x in asJsonList(o['options']))
                  if (x['options'] is List) ...[
                    GlassMenuItem.header(cleanLabel(x['name'])),
                    for (final y in asJsonList(x['options']))
                      GlassMenuItem(
                        value: '${y['value']}',
                        label: cleanLabel(y['name']),
                        checked: y['value'] == o['currentValue'],
                      ),
                  ] else
                    GlassMenuItem(
                      value: '${x['value']}',
                      label: cleanLabel(x['name']),
                      checked: x['value'] == o['currentValue'],
                    ),
              ],
              (v) => a.setOption(o, v),
            ),
        if (!byOption && a.modes.isNotEmpty)
          pick(
            cleanLabel(a.modes.where((m) => m['id'] == a.modeId).firstOrNull?['name'] ?? 'Режим'),
            'Режим работы агента',
            [
              for (final m in a.modes)
                GlassMenuItem(value: '${m['id']}', label: cleanLabel(m['name']), checked: m['id'] == a.modeId),
            ],
            a.setMode,
          ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------

class _AgentItemView extends StatefulWidget {
  const _AgentItemView({required this.a, required this.item, required this.last});
  final AgentController a;
  final AgentItem item;
  final bool last;

  @override
  State<_AgentItemView> createState() => _AgentItemViewState();
}

class _AgentItemViewState extends State<_AgentItemView> {
  bool? _open;

  void _link(String s) {
    final u = Uri.tryParse(s);
    if (u != null) unawaited(confirmOpenUrl(context, u));
  }

  Widget _content(AgentContent c, GlassPalette p, {bool muted = false}) => switch (c) {
    TextContent() => AgentMarkdown(c.text.toString(), muted: muted, onLink: _link),
    ImageContent() => Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Tooltip(
        message: 'Показать крупно',
        child: InkWell(
          onTap: () => showDialog<void>(
            context: context,
            builder: (ctx) => GlassDialog(
              maxWidth: 1000,
              content: InteractiveViewer(child: Image.memory(c.bytes)),
              actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Закрыть'))],
            ),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Image.memory(
              c.bytes,
              fit: BoxFit.contain,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => const Text('Картинка не читается'),
            ),
          ),
        ),
      ),
    ),
    FileContent() => Text(c.name, style: TextStyle(fontSize: 13, color: p.textMuted)),
    DiffContent() => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(c.path, style: TextStyle(fontSize: 12, color: p.textMuted)),
        const SizedBox(height: 4),
        if ((c.oldText ?? '').isNotEmpty) AgentCode(c.oldText!.split('\n').map((l) => '- $l').join('\n'), maxHeight: 140),
        AgentCode(c.newText.split('\n').map((l) => '+ $l').join('\n'), maxHeight: 140),
      ],
    ),
    TerminalContent() => () {
      final t = widget.a.terminals.view(c.id);
      if (t == null) return const Text('Терминал закрыт');
      return ListenableBuilder(
        listenable: t,
        builder: (_, _) => AgentCode(
          '\$ ${cleanLabel(t.command)}\n${stripForView(t.output)}${t.running ? '' : '\n[код ${t.exitCode}]'}',
        ),
      );
    }(),
  };

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final it = widget.item;
    final small = TextStyle(fontSize: 13, color: p.textMuted);
    switch (it) {
      case MessageItem(role: AgentRole.user):
        return Align(
          alignment: Alignment.centerRight,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 320),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: p.highlightFill,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: p.highlightBorder),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final c in it.parts)
                  c is TextContent
                      ? Text(c.text.toString(), style: TextStyle(fontSize: 14, height: 1.35, color: p.text))
                      : _content(c, p),
              ],
            ),
          ),
        );
      case MessageItem(role: AgentRole.agent):
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [for (final c in it.parts) _content(c, p)],
        );
      case MessageItem():
        final open = _open ?? false;
        return _fold(
          icon: Icons.psychology_outlined,
          title: widget.last && widget.a.running ? 'Думает…' : 'Размышления',
          open: open,
          children: [for (final c in it.parts) _content(c, p, muted: true)],
        );
      case ToolItem():
        final body = <Widget>[
          if (it.locations.isNotEmpty) Text(it.locations.join('\n'), style: small.copyWith(fontSize: 12)),
          if (it.rawInput is Map && (it.rawInput! as Map).isNotEmpty)
            AgentCode(cleanLabel(_short(const JsonEncoder.withIndent('  ').convert(it.rawInput))), maxHeight: 160),
          for (final c in it.content)
            c is TextContent ? AgentCode(cleanLabel(_short(c.text.toString())), maxHeight: 200) : _content(c, p),
          if (it.content.isEmpty && it.rawOutput != null)
            AgentCode(
              cleanLabel(
                _short(it.rawOutput is String ? it.rawOutput! as String : const JsonEncoder.withIndent('  ').convert(it.rawOutput)),
              ),
              maxHeight: 200,
            ),
        ];
        final pictures = [for (final c in it.content) if (c is ImageContent) c];
        final open = _open ?? false;
        return _fold(
          icon: switch (it.kind) {
            'read' => Icons.description_outlined,
            'edit' => Icons.edit_outlined,
            'delete' => Icons.delete_outline,
            'move' => Icons.drive_file_move_outlined,
            'search' => Icons.search,
            'execute' => Icons.terminal,
            'think' => Icons.psychology_outlined,
            'fetch' => Icons.public,
            _ => Icons.handyman_outlined,
          },
          title: toolTitle(it),
          status: it.running && !widget.a.running ? 'failed' : it.status,
          open: open,
          always: [if (!open) for (final c in pictures) _content(c, p)],
          children: body,
        );
      case PlanItem():
        return Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: p.glassFill,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: p.glassBorder),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('План', style: small.copyWith(fontWeight: FontWeight.w700)),
              if (it.markdown != null) AgentMarkdown(it.markdown!, onLink: _link),
              for (final e in it.entries)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        switch (e.status) {
                          'completed' => Icons.check_circle_outline,
                          'in_progress' => Icons.timelapse,
                          _ => Icons.radio_button_unchecked,
                        },
                        size: 16,
                        color: e.status == 'completed' ? SemanticColors.ok : p.textMuted,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          e.text,
                          style: TextStyle(fontSize: 13, color: e.status == 'completed' ? p.textMuted : p.text),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        );
      case NoticeItem():
        final color = switch (it.severity) {
          'error' => SemanticColors.error,
          'warning' => SemanticColors.warning,
          _ => p.textMuted,
        };
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(it.severity == 'info' ? Icons.info_outline : Icons.warning_amber, size: 16, color: color),
            const SizedBox(width: 6),
            Expanded(
              child: Text(it.detail.isEmpty ? it.text : '${it.text}\n${it.detail}', style: small),
            ),
          ],
        );
    }
  }

  static String _short(String s) => s.length > 6000 ? '${s.substring(0, 6000)}\n…' : s;

  Widget _fold({
    required IconData icon,
    required String title,
    required bool open,
    required List<Widget> children,
    List<Widget> always = const [],
    String? status,
  }) {
    final p = GlassScope.paletteOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: open,
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: children.isEmpty ? null : () => setState(() => _open = !open),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 32),
              child: Row(
                children: [
                  Icon(icon, size: 16, color: p.textMuted),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: open ? 4 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 13, color: p.textMuted),
                    ),
                  ),
                  if (status == 'completed') const Icon(Icons.check, size: 15, color: SemanticColors.ok),
                  if (status == 'failed') const Icon(Icons.close, size: 15, color: SemanticColors.error),
                  if (status == 'pending' || status == 'in_progress')
                    const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.6)),
                  if (children.isNotEmpty)
                    Icon(open ? Icons.expand_less : Icons.expand_more, size: 16, color: p.textMuted),
                ],
              ),
            ),
          ),
        ),
        ...always,
        if (open)
          Padding(
            padding: const EdgeInsets.only(left: 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [for (final c in children) Padding(padding: const EdgeInsets.only(top: 4), child: c)],
            ),
          ),
      ],
    );
  }
}

/// Понятное имя для инструментов самой модели.
String toolTitle(ToolItem t) {
  final m = RegExp(r'^(?:mcp__)?bluesketch(?:__|[./: ])(\w+)$').firstMatch(t.name);
  final base = m == null ? null : kModelToolTitles[m[1]];
  if (base == null) return t.title.isEmpty ? (t.name.isEmpty ? 'Инструмент' : t.name) : t.title;
  final r = asJson(t.rawInput);
  final extra = r['name'] ?? r['type'];
  return extra is String && extra.isNotEmpty ? '$base: ${cleanLabel(extra)}' : base;
}

// ---------------------------------------------------------------------------

class _AskCard extends StatefulWidget {
  const _AskCard({super.key, required this.ask});
  final AgentAsk ask;

  @override
  State<_AskCard> createState() => _AskCardState();
}

class _AskCardState extends State<_AskCard> {
  bool _checked = false;

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final ask = widget.ask;
    final bold = TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: p.text);
    return Container(
      margin: const EdgeInsets.only(right: 4, top: 6),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: p.highlightFill,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.highlightBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: switch (ask) {
          PermissionAsk() => [
            Text(ask.title.isEmpty ? 'Агент просит разрешение' : ask.title, style: bold),
            if (ask.detail.isNotEmpty) ...[const SizedBox(height: 6), AgentCode(ask.detail, maxHeight: 150)],
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final o in ask.options)
                  o.kind == 'allow_once'
                      ? FilledButton(onPressed: () => ask.reply(o.id), child: Text(o.name))
                      : OutlinedButton(onPressed: () => ask.reply(o.id), child: Text(o.name)),
              ],
            ),
          ],
          UrlAsk() => [
            Text(ask.message.isEmpty ? 'Агент просит открыть страницу' : ask.message, style: bold),
            const SizedBox(height: 6),
            AgentCode('${ask.url}', maxHeight: 90),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                FilledButton(
                  onPressed: () async {
                    if (await confirmOpenUrl(context, ask.url)) ask.reply('accept');
                  },
                  child: const Text('Открыть'),
                ),
                OutlinedButton(onPressed: () => ask.reply('decline'), child: const Text('Отказаться')),
              ],
            ),
          ],
          FormAsk() => [
            Text(ask.message, style: bold),
            for (final f in ask.fields) _field(f, p),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                FilledButton(
                  onPressed: () {
                    setState(() => _checked = true);
                    if (ask.fields.every((f) => f.check() == null)) ask.accept();
                  },
                  child: const Text('Ответить'),
                ),
                OutlinedButton(onPressed: ask.decline, child: const Text('Пропустить')),
              ],
            ),
          ],
        },
      ),
    );
  }

  Widget _field(AskField f, GlassPalette p) {
    final err = _checked ? f.check() : null;
    final muted = TextStyle(fontSize: 12, color: p.textMuted);
    void put(Object? v) => setState(() => f.value = v);
    Widget input;
    if (f.type == 'boolean') {
      return CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        value: f.value == true,
        onChanged: (v) => put(v ?? false),
        title: Text(f.title),
        subtitle: f.description.isEmpty ? null : Text(f.description, style: muted),
      );
    }
    if (f.options.isNotEmpty) {
      final many = f.type == 'array';
      final on = many ? {...?(f.value as List?)?.map((x) => '$x')} : {if (f.value != null) '${f.value}'};
      input = Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          for (final (v, name) in f.options)
            many
                ? FilterChip(
                    label: Text(name),
                    selected: on.contains(v),
                    onSelected: (s) => put([
                      for (final (x, _) in f.options)
                        if (x == v ? s : on.contains(x)) x,
                    ]),
                  )
                : ChoiceChip(label: Text(name), selected: on.contains(v), onSelected: (_) => put(v)),
        ],
      );
    } else {
      input = TextFormField(
        initialValue: f.value == null ? '' : '${f.value}',
        keyboardType: f.type == 'string' ? null : const TextInputType.numberWithOptions(decimal: true, signed: true),
        decoration: const InputDecoration(isDense: true),
        onChanged: (v) => f.value = v,
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('${f.title}${f.required ? ' *' : ''}', style: TextStyle(fontSize: 13, color: p.text)),
          if (f.description.isNotEmpty) Text(f.description, style: muted),
          const SizedBox(height: 4),
          input,
          if (err != null) Text(err, style: const TextStyle(fontSize: 12, color: SemanticColors.warning)),
        ],
      ),
    );
  }
}
