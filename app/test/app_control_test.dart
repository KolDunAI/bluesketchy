// Управление снаружи: файл с адресом, ключ, прокладка mcp/bluesketch_app.mjs.
import 'dart:convert';
import 'dart:io';

import 'package:bluesketch/agent/app_control.dart';
import 'package:bluesketch/agent/mcp_server.dart';
import 'package:bluesketch/state/app_settings.dart';
import 'package:flutter_test/flutter_test.dart';

class _Host implements AppControlHost {
  final log = <String>[];
  String? open;
  @override
  Map<String, Object?>? currentProject() => open == null ? null : {'name': open};
  @override
  Future<List<Map<String, Object?>>> listProjects() async => [{'name': 'Гитара', 'path': 'g.bsk'}];
  @override
  Future<List<int>?> projectPreview(String p) async => null;
  @override
  Future<void> openProject(String p) async => open = p;
  @override
  Future<void> newProject(String n) async => open = n;
  @override
  Future<void> closeProject() async => open == null ? throw StateError('Проект не открыт') : open = null;
  @override
  Future<void> saveProject() async => log.add('save');
}

void main() {
  test('файл, прокладка, выключение', () async {
    final home = Directory.systemTemp.createTempSync('bs_home');
    addTearDown(() => home.deleteSync(recursive: true));
    final host = _Host();
    final ctl = AppControl(
      settings: AppSettings.memory(),
      endpoint: McpEndpoint(tools: appTools(host), instructions: 'и', errorText: (e) => '$e'),
      dir: Directory('${home.path}/.bluesketch'),
    );
    Future<(int, String)> shim(String tool, [String args = '{}']) async {
      final r = await Process.run(
        'node',
        ['../mcp/bluesketch_app.mjs', 'call', tool, args],
        environment: {'BLUESKETCH_CONTROL_DIR': '${home.path}/.bluesketch'},
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      return (r.exitCode, '${r.stdout}${r.stderr}');
    }

    var (code, out) = await shim('list_projects');
    expect((code, out.contains('не запущен')), (1, true));
    await ctl.start();
    // след упавшего окна не мешает
    File('${home.path}/.bluesketch/control-1.json')
      ..writeAsStringSync('{"url":"http://127.0.0.1:59998/mcp","token":"x"}')
      ..setLastModifiedSync(DateTime.now().add(const Duration(minutes: 1)));
    (code, out) = await shim('open_project', '{"project":"Гитара"}');
    expect(code, 0, reason: out);
    expect(host.open, 'Гитара');
    expect((await shim('open_project')).$1, 1);
    (code, out) = await shim('close_project');
    expect(code, 0, reason: out);
    (code, out) = await shim('close_project');
    expect((code, out.contains('Проект не открыт')), (1, true));

    // как сервер MCP
    final p = await Process.start(
      'node',
      ['../mcp/bluesketch_app.mjs'],
      environment: {'BLUESKETCH_CONTROL_DIR': '${home.path}/.bluesketch'},
    );
    for (final (i, m) in ['initialize', 'tools/list'].indexed) {
      p.stdin.add(utf8.encode('${jsonEncode({'jsonrpc': '2.0', 'id': i, 'method': m, 'params': <String, Object?>{}})}\n'));
    }
    await p.stdin.close();
    final lines = await p.stdout.transform(utf8.decoder).transform(const LineSplitter()).toList();
    expect(lines, hasLength(2));
    expect(lines[1], allOf(contains('app_status'), contains('new_project')));

    await ctl.stop();
    File('${home.path}/.bluesketch/control-1.json').deleteSync();
    expect(Directory('${home.path}/.bluesketch').listSync(), isEmpty);
    expect((await shim('list_projects')).$1, 1);
    ctl.dispose();
  });
}
