import 'package:flutter/material.dart';

import '../data/auto_sync.dart';

Future<AutoSync?> showAutoSyncDialog(
  BuildContext context,
  AutoSync initial, {
  required bool statistics,
  required bool music,
  required bool russian,
}) {
  String t(String ru, String en) => russian ? ru : en;
  var stats = statistics && initial.statistics;
  var audio = music && initial.music;
  final networks = initial.networks.toSet();
  var restricted = networks.isNotEmpty;
  var checking = false;
  var unavailable = false;
  return showDialog<AutoSync>(
    context: context,
    builder: (_) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        title: Text(t('Автосинхронизация', 'Automatic sync')),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              t(
                'Включите на обоих устройствах. При обнаружении в сети Walone выполнит двусторонний обмен, включая удаления. На телефоне оставьте приложение открытым.',
                'Enable on both devices. Walone syncs both ways on discovery, including deletions. Keep the mobile app open.',
              ),
            ),
            if (statistics)
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: Text(t('Статистика', 'Statistics')),
                value: stats,
                onChanged: (v) => update(() => stats = v),
              ),
            if (music)
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: Text(t('Медиатека с аудио', 'Library and audio')),
                value: audio,
                onChanged: (v) => update(() => audio = v),
              ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                t(
                  'Только выбранные сети Wi-Fi',
                  'Selected Wi-Fi networks only',
                ),
              ),
              value: restricted,
              onChanged: (v) => update(() => restricted = v!),
            ),
            if (restricted) ...[
              Text(
                t(
                  'Система может запросить геолокацию для чтения имени сети. Имена хранятся на этом устройстве.',
                  'Reading Wi-Fi names may require location permission. Names stay on this device.',
                ),
              ),
              for (final name in networks)
                InputChip(
                  label: Text(name),
                  onDeleted: () => update(() => networks.remove(name)),
                ),
              TextButton.icon(
                icon: const Icon(Icons.wifi),
                label: Text(t('Добавить текущую сеть', 'Add current network')),
                onPressed: checking
                    ? null
                    : () async {
                        update(() => checking = true);
                        final name = await AutoSync.wifi(request: true);
                        if (!context.mounted) return;
                        update(() {
                          checking = false;
                          unavailable = name == null;
                          if (name != null) networks.add(name);
                        });
                      },
              ),
              if (unavailable)
                Text(
                  t(
                    'Имя недоступно. Проверьте Wi-Fi и доступ к точной геопозиции, затем повторите.',
                    'Name unavailable. Check Wi-Fi and precise location access, then try again.',
                  ),
                ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(t('Отмена', 'Cancel')),
          ),
          FilledButton(
            onPressed: checking || restricted && networks.isEmpty
                ? null
                : () => Navigator.pop(
                    context,
                    AutoSync(
                      statistics: stats,
                      music: audio,
                      networks: restricted ? networks.toList() : const [],
                    ),
                  ),
            child: Text(t('Сохранить', 'Save')),
          ),
        ],
      ),
    ),
  );
}
