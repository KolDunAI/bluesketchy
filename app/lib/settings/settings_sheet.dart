import 'package:material_ui/material_ui.dart';

import '../cloud/cloud_dialog.dart';
import '../cloud/cloud_sync.dart';
import '../state/app_settings.dart';
import 'screen_calibration.dart';
import '../widgets/glass.dart';
import '../widgets/bs_icons.dart';

/// Настройки: тема, лёгкий режим, «только стилус», автозапуск выдавливания.
Future<void> showSettingsSheet(BuildContext context, AppSettings s) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (context) => ListenableBuilder(
      listenable: s,
      builder: (context, _) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: GlassCard(
            solid: true,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: ListView(
                shrinkWrap: true,
                physics: const ClampingScrollPhysics(),
                children: [
                  const Text('Настройки', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 8),
                  ListTile(
                    leading: const BsIconView(BsIcons.theme),
                    title: const Text('Тема'),
                    trailing: SegmentedButton<ThemeMode>(
                      segments: const [
                        ButtonSegment(value: ThemeMode.system, label: Text('Как в системе')),
                        ButtonSegment(value: ThemeMode.light, label: Text('Светлая')),
                        ButtonSegment(value: ThemeMode.dark, label: Text('Тёмная')),
                      ],
                      selected: {s.themeMode},
                      onSelectionChanged: (v) => s.themeMode = v.first,
                    ),
                  ),
                  Builder(
                    builder: (ctx) => ListTile(
                      leading: const BsIconView(BsIcons.realSize),
                      title: const Text('Калибровка экрана по линейке'),
                      subtitle: Text(describeScale(ctx, s)),
                      onTap: () => ScreenScale.calibrate(ctx, s),
                    ),
                  ),
                  SwitchListTile(
                    secondary: const BsIconView(BsIcons.speed),
                    title: const Text('Лёгкий режим'),
                    subtitle: Text(s.lightModeManual == null
                        ? 'Автоматически: ${s.lightMode ? 'включён (медленный кадр)' : 'выключен'}'
                        : 'Выбран вручную'),
                    value: s.lightMode,
                    onChanged: (v) => s.lightModeManual = v,
                  ),
                  if (s.lightModeManual != null)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: () => s.lightModeManual = null,
                        child: const Text('Определять автоматически'),
                      ),
                    ),
                  SwitchListTile(
                    secondary: const BsIconView(BsIcons.edit),
                    title: const Text('Только стилус'),
                    subtitle: const Text('Палец только двигает вид, рисует стилус'),
                    value: s.stylusOnly,
                    onChanged: (v) => s.stylusOnly = v,
                  ),
                  if (CloudSync.instance != null)
                    ListenableBuilder(
                      listenable: CloudSync.instance!,
                      builder: (context, _) {
                        final cs = CloudSync.instance!;
                        return ListTile(
                          leading: const BsIconView(BsIcons.cloud),
                          title: const Text('Облако'),
                          subtitle: Text(cloudStatusText(cs)),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => showCloudDialog(context, cs),
                        );
                      },
                    ),
                  SwitchListTile(
                    secondary: const BsIconView(BsIcons.extrude),
                    title: const Text('Выдавливание после первого чертежа'),
                    subtitle: const Text('«Принять чертёж» сразу открывает «Выдавить»'),
                    value: s.autoExtrude,
                    onChanged: (v) => s.autoExtrude = v,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
