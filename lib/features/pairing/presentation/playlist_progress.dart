import 'package:flutter/material.dart';

import '../data/playlist_audio.dart';

class PlaylistProgress extends StatelessWidget {
  const PlaylistProgress(this.progress, this.russian, {super.key});

  final AudioProgress progress;
  final bool russian;

  @override
  Widget build(BuildContext context) {
    final fraction = (progress.transferred + progress.resumed) / progress.total;
    final percent = (fraction * 100).floor();
    final saved = (progress.resumed / 1024).ceil();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LinearProgressIndicator(value: fraction),
        const SizedBox(height: 8),
        Text(russian ? 'Аудио · $percent%' : 'Audio · $percent%'),
        if (saved > 0)
          Text(
            russian
                ? 'Получено ранее — $saved КиБ'
                : 'Previously received · $saved KiB',
          ),
      ],
    );
  }
}
