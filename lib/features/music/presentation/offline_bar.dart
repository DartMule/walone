import 'package:flutter/material.dart';

import 'music_cubit.dart';

/// Переключает «Музыку» на то, что играет без интернета.
class OfflineButton extends StatelessWidget {
  const OfflineButton({super.key, required this.music, this.russian = true});
  final MusicCubit music;
  final bool russian;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: music.offline,
    builder: (context, offline, _) => IconButton(
      tooltip: russian ? 'Только скачанное' : 'Downloaded only',
      isSelected: offline,
      onPressed: () => music.setOffline(!offline),
      icon: const Icon(Icons.offline_pin_outlined),
      selectedIcon: Icon(
        Icons.offline_pin,
        color: Theme.of(context).colorScheme.primary,
      ),
    ),
  );
}

/// Строка над списком: включённый режим, пропавшая сеть или ход загрузки.
class OfflineBar extends StatelessWidget {
  const OfflineBar({
    super.key,
    required this.music,
    required this.shown,
    required this.total,
    this.russian = true,
  });
  final MusicCubit music;
  final int shown, total;
  final bool russian;

  String t(String ru, String en) => russian ? ru : en;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      music.offline,
      music.networkLost,
      music.downloads,
    ]),
    builder: (context, _) {
      final offline = music.offline.value;
      final downloads = music.downloads.value;
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (downloads != null)
            _row(
              context,
              t(
                'Скачиваем ${downloads.done + 1} из ${downloads.total}',
                'Downloading ${downloads.done + 1} of ${downloads.total}',
              ),
              t('Остановить', 'Stop'),
              music.cancelDownloads,
              progress: downloads.done / downloads.total,
            ),
          if (offline)
            _row(
              context,
              t(
                'Только скачанное: $shown из $total',
                'Downloaded only: $shown of $total',
              ),
              t('Показать всё', 'Show all'),
              () => music.setOffline(false),
            )
          else if (music.networkLost.value)
            _row(
              context,
              t(
                'Песня не загрузилась из интернета',
                'The song could not be loaded online',
              ),
              t('Только скачанное', 'Downloaded only'),
              () => music.setOffline(true),
            ),
        ],
      );
    },
  );

  Widget _row(
    BuildContext context,
    String text,
    String action,
    VoidCallback onPressed, {
    double? progress,
  }) {
    final theme = Theme.of(context);
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                text,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            TextButton(onPressed: onPressed, child: Text(action)),
          ],
        ),
        if (progress != null) LinearProgressIndicator(value: progress),
      ],
    );
  }
}
