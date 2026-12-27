import 'package:material_ui/material_ui.dart';

import '../agent/window_shot.dart';
import '../widgets/glass_dialog.dart';
import '../widgets/glass.dart';
import 'cloud_sync.dart';
import 'webdav.dart';

String cloudStatusText(CloudSync cs) {
  String hm(DateTime d) => '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  return switch (cs.status) {
    CloudStatus.off => cs.connected ? 'Подключено' : 'Не подключено: проекты только на этом устройстве',
    CloudStatus.syncing => 'Синхронизация…',
    CloudStatus.ok => 'Синхронизировано${cs.lastSync != null ? ' в ${hm(cs.lastSync!)}' : ''}',
    CloudStatus.error => 'Ошибка: ${cs.error}',
  };
}

/// Кнопка облака на экране проектов: состояние и ручная сверка.
class CloudButton extends StatelessWidget {
  const CloudButton({super.key, required this.sync});
  final CloudSync sync;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: sync,
        builder: (context, _) {
          final icon = switch (sync.status) {
            _ when !sync.connected => Icons.cloud_off_outlined,
            CloudStatus.syncing => Icons.cloud_sync_outlined,
            CloudStatus.error => Icons.cloud_off_outlined,
            _ => Icons.cloud_done_outlined,
          };
          return Padding(
            padding: const EdgeInsets.only(right: 4),
            child: GlassButton(
              key: const ValueKey('cloud'),
              icon: icon,
              danger: sync.status == CloudStatus.error,
              tooltip: '${cloudStatusText(sync)}. ${sync.connected ? 'Касание — синхронизировать' : 'Касание — подключить'}',
              onPressed: sync.connected ? sync.syncNow : () => showCloudDialog(context, sync),
            ),
          );
        },
      );
}

/// Подключение облака по WebDAV.
Future<void> showCloudDialog(BuildContext context, CloudSync cs) => showDialog<void>(
      context: context,
      builder: (context) => _CloudDialog(cs: cs),
    );

class _CloudDialog extends StatefulWidget {
  const _CloudDialog({required this.cs});
  final CloudSync cs;

  @override
  State<_CloudDialog> createState() => _CloudDialogState();
}

class _CloudDialogState extends State<_CloudDialog> {
  late final _url = TextEditingController(text: widget.cs.config?.url ?? CloudConfig.presets.first.$2);
  late final _user = TextEditingController(text: widget.cs.config?.user ?? '');
  late final _pw = TextEditingController(text: widget.cs.config?.password ?? '');
  late final _folder = TextEditingController(text: widget.cs.config?.folder ?? 'BlueSketch');
  bool _busy = false;
  String? _err;

  @override
  void dispose() {
    for (final t in [_url, _user, _pw, _folder]) {
      t.dispose();
    }
    super.dispose();
  }

  Future<void> _connect() async {
    setState(() {
      _busy = true;
      _err = null;
    });
    final err = await widget.cs.connect(CloudConfig(
      url: _url.text.trim(),
      user: _user.text.trim(),
      password: _pw.text,
      folder: _folder.text.trim().isEmpty ? 'BlueSketch' : _folder.text.trim(),
    ));
    if (!mounted) return;
    setState(() {
      _busy = false;
      _err = err;
    });
    if (err == null) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final cs = widget.cs;
    return GlassDialog(
      title: const Text('Облако'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text(
              'Проекты хранятся в папке облака и одинаково синхронизируются на всех устройствах: '
              'при запуске приложения и после каждого сохранения. Подходит любое облако с WebDAV. '
              'Для Яндекс Диска нужен пароль приложения: Яндекс ID → Безопасность → Пароли приложений → «Файлы».',
              style: TextStyle(fontSize: 12.5),
            ),
            const SizedBox(height: 10),
            Wrap(spacing: 6, children: [
              for (final (name, url) in CloudConfig.presets)
                ChoiceChip(
                  label: Text(name),
                  selected: _url.text == url,
                  onSelected: (_) => setState(() => _url.text = url),
                ),
            ]),
            TextField(controller: _url, decoration: const InputDecoration(labelText: 'Адрес WebDAV'), onChanged: (_) => setState(() {})),
            HiddenOnShot(
              child: TextField(controller: _user, decoration: const InputDecoration(labelText: 'Логин'), autocorrect: false),
            ),
            HiddenOnShot(
              child: TextField(
                controller: _pw,
                decoration: const InputDecoration(labelText: 'Пароль приложения'),
                obscureText: true,
                autocorrect: false,
              ),
            ),
            TextField(controller: _folder, decoration: const InputDecoration(labelText: 'Папка в облаке')),
            const SizedBox(height: 8),
            if (_err != null) Text(_err!, style: const TextStyle(color: Color(0xFFE5534B))),
            if (cs.connected && _err == null)
              Text(cloudStatusText(cs), style: const TextStyle(fontSize: 12)),
          ]),
        ),
      ),
      actions: [
        if (cs.connected)
          TextButton(
            onPressed: _busy
                ? null
                : () {
                    cs.disconnect();
                    Navigator.pop(context);
                  },
            child: const Text('Отключить'),
          ),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Отмена')),
        FilledButton(
          onPressed: _busy ? null : _connect,
          child: Text(_busy ? 'Проверка…' : (cs.connected ? 'Сохранить и синхронизировать' : 'Подключить')),
        ),
      ],
    );
  }
}
