import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../agent/agent_controller.dart';
import '../agent/agent_panel.dart';
import '../model/model_view.dart' show Camera;
import '../widgets/glass_dialog.dart';
import '../cloud/cloud_dialog.dart';
import '../cloud/cloud_sync.dart';
import '../settings/settings_sheet.dart';
import '../state/app_settings.dart';
import '../theme/palette.dart';
import '../widgets/glass.dart';
import '../core/core_api.dart';
import '../export/save_file.dart';
import 'card_actions.dart';
import 'project_library.dart';
import '../widgets/bs_icons.dart';

/// Экран проектов: сетка превью-синек, поиск, «Новый чертёж» — главное
/// действие с фокусом при открытии (Ctrl+N).
class ProjectsScreen extends StatefulWidget {
  const ProjectsScreen({
    super.key,
    required this.library,
    required this.settings,
    required this.onNew,
    required this.onOpen,
    this.cards,
    this.agent,
  });

  final ProjectLibrary library;
  final AppSettings settings;
  final VoidCallback onNew;

  /// [from] — где на экране превью карточки (для анимации открытия).
  final void Function(ProjectEntry e, Rect? from) onOpen;

  /// Где лежат превью карточек: открытие растёт из карточки, закрытие
  /// возвращается в неё (даже если она переехала в списке).
  final CardRects? cards;

  /// Разговор вне проекта; null — без кнопки агента.
  final AgentController? agent;

  @override
  State<ProjectsScreen> createState() => _ProjectsScreenState();
}

class _ProjectsScreenState extends State<ProjectsScreen> {
  String _q = '';

  /// «Импорт .bsk»: файл проекта с диска / из «Загрузок» — в библиотеку,
  /// затем сразу открыть.
  Future<void> _import() async {
    final messenger = ScaffoldMessenger.of(context);
    final f = await pickProjectFile();
    if (f == null) return;
    try {
      final path = await widget.library.importBytes(await f.readAsBytes());
      if (!mounted) return;
      ProjectEntry? e;
      for (final x in widget.library.entries) {
        if (x.path == path) e = x;
      }
      messenger.showSnackBar(SnackBar(content: Text('Импортирован проект «${e?.info.name ?? f.name}»')));
      if (e != null) widget.onOpen(e, widget.cards?.rectOf(path));
    } on CoreException catch (x) {
      messenger.showSnackBar(SnackBar(content: Text('Файл не открылся: ${x.message}')));
    } on Object catch (x) {
      messenger.showSnackBar(SnackBar(content: Text('Не удалось импортировать: $x')));
    }
  }

  /// На телефоне импорт и настройки — под одной кнопкой: иначе поиску нет места.
  Future<void> _more(BuildContext button) async {
    final box = button.findRenderObject()! as RenderBox;
    final v = await showGlassMenu<String>(
      button,
      box.localToGlobal(Offset.zero),
      const [
        GlassMenuItem(
          value: 'import',
          label: 'Импорт файла проекта (.bsk)',
          icon: BsIcons.openProject,
        ),
        GlassMenuItem(value: 'settings', label: 'Настройки', icon: BsIcons.settings),
      ],
    );
    if (!mounted) return;
    if (v == 'import') return _import();
    if (v == 'settings') await showSettingsSheet(context, widget.settings);
  }

  // ---- разговор с агентом вне проекта ---------------------------------------

  bool _agentOpen = false;

  /// Панель создаётся при первом открытии и дальше живёт скрытой: набранный
  /// текст не теряется.
  bool _agentUsed = false;

  void _toggleAgent() => setState(() {
    _agentOpen = !_agentOpen;
    _agentUsed = true;
  });

  /// Проекты и, если открыт, разговор: рядом, а на узком экране — вместо них.
  Widget _content(List<ProjectEntry> list, double width) {
    final agent = widget.agent;
    final narrow = width < 600;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (agent != null && _agentUsed)
          Offstage(
            key: const ValueKey('homeAgent'),
            offstage: !_agentOpen,
            child: Padding(
              padding: EdgeInsets.only(right: narrow ? 0 : 12),
              child: SizedBox(
                width: narrow ? width - 24 : (width >= 1000 ? 380 : 320),
                // пока открыт проект, разговор ведёт панель редактора
                child: ListenableBuilder(
                  listenable: agent,
                  builder: (context, _) => AgentPanel(
                    a: agent,
                    active: _agentOpen && agent.editor == null,
                    camera: () => Camera.iso,
                    onClose: _toggleAgent,
                  ),
                ),
              ),
            ),
          ),
        if (!narrow || !_agentOpen) Expanded(child: _grid(list)),
      ],
    );
  }

  Widget _grid(List<ProjectEntry> list) =>
      widget.library.entries.isEmpty &&
                                          !widget.library.loading
                                      ? Center(
                                          child: GlassButton(
                                            icon: StdIcons.add,
                                            label: 'Новый чертёж',
                                            tooltip: 'Новый чертёж (Ctrl+N)',
                                            primary: true,
                                            onPressed: widget.onNew,
                                          ),
                                        )
                                      : GridView.builder(
                                          physics:
                                              const ClampingScrollPhysics(),
                                          gridDelegate:
                                              const SliverGridDelegateWithMaxCrossAxisExtent(
                                                maxCrossAxisExtent: 320,
                                                mainAxisSpacing: 12,
                                                crossAxisSpacing: 12,
                                                childAspectRatio: 1.2,
                                              ),
                                          itemCount: list.length,
                                          itemBuilder: (context, i) =>
                                              StaggerIn(
                                                key: ValueKey(list[i].path),
                                                delay: Duration(
                                                  milliseconds: 40 * (i % 12),
                                                ),
                                                child: _ProjectCard(
                                                  e: list[i],
                                                  onOpen: () => widget.onOpen(
                                                    list[i],
                                                    widget.cards?.rectOf(
                                                      list[i].path,
                                                    ),
                                                  ),
                                                  library: widget.library,
                                                  thumbKey: widget.cards
                                                      ?.keyFor(list[i].path),
                                                  cardKey: widget.cards
                                                      ?.cardKeyFor(
                                                        list[i].path,
                                                      ),
                                                ),
                                              ),
                                        );

  @override
  Widget build(BuildContext context) {
    final p = GlassPalette.of(context);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyN, control: true):
            widget.onNew,
        const SingleActivator(LogicalKeyboardKey.comma, control: true): () =>
            showSettingsSheet(context, widget.settings),
        if (widget.agent != null)
          const SingleActivator(
            LogicalKeyboardKey.keyA,
            control: true,
            shift: true,
          ): _toggleAgent,
      },
      child: Scaffold(
        body: Stack(
          children: [
            const Positioned.fill(child: GlassBackground()),
            SafeArea(
              child: ListenableBuilder(
                listenable: widget.library,
                builder: (context, _) {
                  final list = widget.library.entries
                      .where(
                        (e) =>
                            _q.isEmpty ||
                            e.info.name.toLowerCase().contains(
                              _q.toLowerCase(),
                            ),
                      )
                      .toList();
                  return LayoutBuilder(
                    builder: (context, cons) {
                      final wide = cons.maxWidth >= 600;
                      return Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 1400),
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                // blur:false: под карточкой только плоский
                                // градиент — размывать нечего, а фильтр на
                                // каждой карточке сетки тормозил скролл.
                                GlassCard(
                                  blur: false,
                                  radius: Dims.headerRadius,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 4,
                                  ),
                                  child: Row(
                                    children: [
                                      if (wide) ...[
                                        BsIconView(BsIcons.grpConstruct, color: p.text),
                                        const SizedBox(width: 8),
                                        Text(
                                          'BlueSketch',
                                          style: TextStyle(
                                            fontSize: 16,
                                            fontWeight: FontWeight.w800,
                                            color: p.text,
                                          ),
                                        ),
                                        const SizedBox(width: 16),
                                      ],
                                      Expanded(
                                        child: TextField(
                                          decoration: const InputDecoration(
                                            prefixIcon: BsIconView(BsIcons.search),
                                            hintText: 'Поиск проектов',
                                            border: InputBorder.none,
                                          ),
                                          onChanged: (v) =>
                                              setState(() => _q = v),
                                        ),
                                      ),
                                      if (CloudSync.instance != null)
                                        CloudButton(sync: CloudSync.instance!),
                                      if (widget.agent != null)
                                        GlassButton(
                                          icon: BsIcons.agent,
                                          tooltip: 'Агент (Ctrl+Shift+A)',
                                          active: _agentOpen,
                                          onPressed: _toggleAgent,
                                        ),
                                      if (wide) ...[
                                        GlassButton(
                                          icon: BsIcons.openProject,
                                          tooltip: 'Импорт файла проекта (.bsk)',
                                          onPressed: _import,
                                        ),
                                        GlassButton(
                                          icon: BsIcons.settings,
                                          tooltip: 'Настройки (Ctrl+,)',
                                          onPressed: () => showSettingsSheet(
                                            context,
                                            widget.settings,
                                          ),
                                        ),
                                      ] else
                                        Builder(
                                          builder: (context) => GlassButton(
                                            icon: StdIcons.moreVert,
                                            tooltip: 'Импорт и настройки',
                                            onPressed: () => _more(context),
                                          ),
                                        ),
                                      const SizedBox(width: 4),
                                      GlassButton(
                                        icon: StdIcons.add,
                                        label: wide ? 'Новый чертёж' : null,
                                        tooltip: 'Новый чертёж (Ctrl+N)',
                                        primary: true,
                                        autofocus: true,
                                        onPressed: widget.onNew,
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 12),
                                Expanded(
                                  child: _content(list, cons.maxWidth),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProjectCard extends StatelessWidget {
  const _ProjectCard({
    required this.e,
    required this.onOpen,
    required this.library,
    this.thumbKey,
    this.cardKey,
  });
  final GlobalKey? thumbKey;
  final GlobalKey? cardKey;
  final ProjectEntry e;
  final VoidCallback onOpen;
  final ProjectLibrary library;

  Future<void> _menu(BuildContext context, Offset pos) async {
    final v = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(pos.dx, pos.dy, pos.dx + 1, pos.dy + 1),
      items: const [
        PopupMenuItem(value: 'rename', child: Text('Переименовать')),
        PopupMenuItem(value: 'dup', child: Text('Дублировать')),
        PopupMenuItem(value: 'delete', child: Text('Удалить')),
        PopupMenuDivider(),
        PopupMenuItem(value: 'text', child: Text('Копировать текст модели')),
        PopupMenuItem(value: 'stl', child: Text('Сохранить STL…')),
        PopupMenuItem(value: 'jpg', child: Text('Сохранить JPG…')),
        PopupMenuItem(value: 'bsk', child: Text('Сохранить файл проекта (.bsk)…')),
      ],
    );
    if (!context.mounted) return;
    final action = switch (v) {
      'text' => CardAction.copyText,
      'stl' => CardAction.stl,
      'jpg' => CardAction.jpg,
      'bsk' => CardAction.bsk,
      _ => null,
    };
    if (action != null) {
      final messenger = ScaffoldMessenger.of(context);
      if (action != CardAction.copyText && action != CardAction.bsk) {
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Готовлю модель…'),
            duration: Duration(seconds: 2),
          ),
        );
      }
      final msg = await runCardAction(library, e, action);
      messenger.hideCurrentSnackBar();
      if (msg != null) messenger.showSnackBar(SnackBar(content: Text(msg)));
      return;
    }
    switch (v) {
      case 'dup':
        library.duplicate(e);
      case 'delete':
        final ok = await showDialog<bool>(
          context: context,
          builder: (context) => GlassDialog(
            title: Text('Удалить «${e.info.name}»?'),
            content: const Text(
              'Проект будет удалён без возможности восстановления.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Отмена'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Удалить'),
              ),
            ],
          ),
        );
        if (ok == true) library.delete(e);
      case 'rename':
        final t = TextEditingController(text: e.info.name);
        final name = await showDialog<String>(
          context: context,
          builder: (context) => GlassDialog(
            title: const Text('Переименовать'),
            content: TextField(
              controller: t,
              autofocus: true,
              onSubmitted: (v) => Navigator.pop(context, v),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Отмена'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, t.text),
                child: const Text('Готово'),
              ),
            ],
          ),
        );
        if (name != null && name.trim().isNotEmpty)
          library.rename(e, name.trim());
    }
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Проект ${e.info.name}',
      child: GestureDetector(
        onLongPressStart: (x) => _menu(context, x.globalPosition),
        onSecondaryTapDown: (x) => _menu(context, x.globalPosition),
        child: InkWell(
          borderRadius: BorderRadius.circular(Dims.cardRadius),
          onTap: onOpen,
          child: ProjectCardFace(key: cardKey, e: e, thumbKey: thumbKey),
        ),
      ),
    );
  }
}

/// Вид карточки проекта без жестов: в списке и в переходе карточка ⇄ экран.
class ProjectCardFace extends StatelessWidget {
  const ProjectCardFace({
    super.key,
    required this.e,
    this.thumbKey,
    this.showThumb = true,
  });
  final ProjectEntry e;
  final GlobalKey? thumbKey;

  /// false — место превью пустое (в переходе превью рисуется отдельно).
  final bool showThumb;

  @override
  Widget build(BuildContext context) {
    final p = GlassPalette.of(context);
    final d = e.info.modified;
    return GlassCard(
      blur: false, // см. шапку: подложка — плоский градиент
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: ClipRRect(
              key: thumbKey,
              borderRadius: BorderRadius.circular(14),
              child: !showThumb
                  ? const SizedBox.expand()
                  : e.thumbnail != null
                  ? Image.memory(
                      e.thumbnail!,
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                    )
                  : Container(
                      color: BlueprintColors.day.background,
                      child: const BsIconView(
                        BsIcons.displayDrawing,
                        color: Colors.white54,
                        size: 40,
                      ),
                    ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            e.info.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: p.text,
            ),
          ),
          Text(
            '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}.${d.year} · ${e.info.has3d ? '3D' : 'чертёж'}',
            style: TextStyle(fontSize: 12, color: p.textMuted),
          ),
        ],
      ),
    );
  }
}

/// Положение превью карточек по пути проекта.
class CardRects {
  final _keys = <String, GlobalKey>{};

  final _cardKeys = <String, GlobalKey>{};

  GlobalKey keyFor(String path) => _keys.putIfAbsent(path, GlobalKey.new);
  GlobalKey cardKeyFor(String path) =>
      _cardKeys.putIfAbsent(path, GlobalKey.new);

  /// Прямоугольник всей карточки на экране; null — карточки сейчас нет.
  Rect? rectOf(String path) => _rect(_cardKeys[path]);

  /// Прямоугольник превью внутри карточки.
  Rect? thumbRectOf(String path) => _rect(_keys[path]);

  static Rect? _rect(GlobalKey? k) {
    final ro = k?.currentContext?.findRenderObject();
    if (ro is! RenderBox || !ro.hasSize || !ro.attached) return null;
    return ro.localToGlobal(Offset.zero) & ro.size;
  }
}
