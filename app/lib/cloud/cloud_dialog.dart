import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../agent/window_shot.dart';
import '../widgets/glass_dialog.dart';
import '../widgets/glass.dart';
import 'cloud_store.dart';
import 'cloud_sync.dart';
import 'google_auth.dart';
import 'webdav.dart';
import '../widgets/bs_icons.dart';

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
            _ when !sync.connected => BsIcons.cloudOff,
            CloudStatus.syncing => BsIcons.cloudSync,
            CloudStatus.error => BsIcons.cloudOff,
            _ => BsIcons.cloudOk,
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

/// Подключение облака: Google Drive или WebDAV.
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
  late bool _google = widget.cs.google || !widget.cs.connected;
  late GoogleClient? _client =
      GoogleClient.builtIn ?? GoogleClient.fromJson(widget.cs.settings.json('googleClient'));
  Completer<void>? _cancel;
  bool _busy = false;
  String? _err;

  /// На ПК входу нужен файл клиента из Google Cloud, на Android — нет.
  bool get _needsClient => !Platform.isAndroid && _client == null;

  @override
  void dispose() {
    _cancel?.complete();
    for (final t in [_url, _user, _pw, _folder]) {
      t.dispose();
    }
    super.dispose();
  }

  Future<void> _connect() async {
    final cancel = _cancel = Completer<void>();
    setState(() {
      _busy = true;
      _err = null;
    });
    final err = _google
        ? await widget.cs.connectGoogle(client: _client, cancel: cancel.future)
        : await widget.cs.connect(CloudConfig(
            url: _url.text.trim(),
            user: _user.text.trim(),
            password: _pw.text,
            folder: _folder.text.trim().isEmpty ? 'BlueSketch' : _folder.text.trim(),
          ));
    _cancel = null;
    if (!mounted) return;
    setState(() {
      _busy = false;
      _err = err;
    });
    if (err == null) Navigator.pop(context);
  }

  Future<void> _pickClient() async {
    final f = await openFile(acceptedTypeGroups: const [
      XTypeGroup(label: 'JSON', extensions: ['json']),
    ]);
    if (f == null) return;
    String? err;
    try {
      final c = _client = GoogleClient.parseFile(await f.readAsString());
      widget.cs.settings.setJson('googleClient', c.toJson());
    } on CloudException catch (e) {
      err = e.message;
    } on Object {
      err = 'Не удалось прочитать файл';
    }
    if (mounted) setState(() => _err = err);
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
              'Проекты синхронизируются на всех устройствах, где подключено то же облако. '
              'Если проект правили на двух устройствах, сохранятся обе версии.',
              style: TextStyle(fontSize: 12.5),
            ),
            const SizedBox(height: 10),
            Wrap(spacing: 6, runSpacing: 6, children: [
              ChoiceChip(
                key: const ValueKey('cloud-google'),
                label: const Text('Google Drive'),
                selected: _google,
                onSelected: _busy ? null : (_) => setState(() => _google = true),
              ),
              for (final (name, url) in CloudConfig.presets)
                ChoiceChip(
                  label: Text(name),
                  selected: !_google && _url.text == url,
                  onSelected: _busy
                      ? null
                      : (_) => setState(() {
                            _google = false;
                            _url.text = url;
                          }),
                ),
            ]),
            const SizedBox(height: 8),
            if (_google) ..._googleFields(cs) else ..._davFields(),
            const SizedBox(height: 8),
            if (_err != null) Text(_err!, style: const TextStyle(color: Color(0xFFE5534B))),
            if (cs.connected && _err == null)
              ListenableBuilder(
                listenable: cs,
                builder: (_, _) => Text(cloudStatusText(cs), style: const TextStyle(fontSize: 12)),
              ),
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
          onPressed: _busy || (_google && _needsClient) ? null : _connect,
          child: Text(switch (_google) {
            true when _busy => 'Вход…',
            true => cs.google ? 'Войти заново' : 'Войти в Google',
            _ when _busy => 'Проверка…',
            _ => cs.config != null ? 'Сохранить и синхронизировать' : 'Подключить',
          }),
        ),
      ],
    );
  }

  List<Widget> _googleFields(CloudSync cs) => [
        if (cs.googleEmail != null)
          HiddenOnShot(child: Text('Аккаунт: ${cs.googleEmail}')),
        Text(
          _busy && !Platform.isAndroid
              ? 'Войдите в открывшемся браузере и вернитесь сюда.'
              : 'Проекты лежат на вашем Диске в папке «BlueSketch». Другие файлы Диска приложение не видит.',
          style: const TextStyle(fontSize: 12.5),
        ),
        if (!Platform.isAndroid && GoogleClient.builtIn == null) ...[
          const SizedBox(height: 8),
          if (_client == null)
            const Text(
              'Для входа на компьютере один раз выберите файл клиента, скачанный из Google Cloud (client_secret_….json).',
              style: TextStyle(fontSize: 12.5),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('cloud-google-client'),
              onPressed: _busy ? null : _pickClient,
              icon: const BsIconView(BsIcons.chatKey, size: 18),
              label: Text(_client == null ? 'Выбрать файл клиента…' : 'Заменить файл клиента…'),
            ),
          ),
        ],
      ];

  List<Widget> _davFields() => [
        const Text(
          'Подходит любое облако с WebDAV. '
          'Для Яндекс Диска нужен пароль приложения: Яндекс ID → Безопасность → Пароли приложений → «Файлы».',
          style: TextStyle(fontSize: 12.5),
        ),
        TextField(
          controller: _url,
          decoration: const InputDecoration(labelText: 'Адрес WebDAV'),
          onChanged: (_) => setState(() {}),
        ),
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
      ];
}
