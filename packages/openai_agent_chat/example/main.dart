// Минимальный пример: чат с одним инструментом. Ключ живёт только в памяти.
import 'package:material_ui/material_ui.dart';
import 'package:openai_agent_chat/openai_agent_chat.dart';

void main() => runApp(const MaterialApp(home: Demo()));

class Demo extends StatefulWidget {
  const Demo({super.key});
  @override
  State<Demo> createState() => _DemoState();
}

class _DemoState extends State<Demo> {
  final chat = AgentChatController(
    systemPrompt: 'Отвечай коротко.',
    tools: [
      AgentTool(
        name: 'current_time',
        description: 'Текущее время на устройстве.',
        readOnly: true,
        title: (_) => 'Смотрит на часы',
        run: (_) async => ToolOutput('${DateTime.now()}'),
      ),
    ],
  );

  @override
  void dispose() {
    chat.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Агент')),
    body: Padding(
      padding: const EdgeInsets.all(12),
      child: ListenableBuilder(
        listenable: chat,
        builder: (_, _) => chat.connection.isReady
            ? AgentChatView(controller: chat)
            : SingleChildScrollView(child: ConnectionForm(onSubmit: (c) => chat.connection = c)),
      ),
    ),
  );
}
