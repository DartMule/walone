import 'package:flutter/material.dart';

import '../../../core/widgets.dart';
import '../data/track_search.dart';
import '../domain/music.dart';
import 'music_cubit.dart';

/// Найденные в каталоге треки: кнопка добавляет их онлайн в [playlist].
class OnlineResults extends StatelessWidget {
  const OnlineResults({
    super.key,
    required this.results,
    required this.music,
    required this.library,
    required this.playlist,
  });
  final Future<List<MusicTrack>>? results;
  final MusicCubit music;
  final MusicLibrary library;
  final MusicPlaylist playlist;

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: results,
    builder: (context, result) {
      Widget message(Widget child) => SliverToBoxAdapter(
        child: Padding(padding: const EdgeInsets.all(24), child: child),
      );
      if (result.connectionState != ConnectionState.done) {
        return message(const Center(child: CircularProgressIndicator()));
      }
      if (result.hasError) {
        return message(
          const Text(
            'Каталог не ответил. Проверьте интернет и нажмите Enter в строке поиска.',
          ),
        );
      }
      final tracks = result.data ?? const [];
      if (tracks.isEmpty) {
        return message(
          const Text(
            'Ничего не нашлось. Попробуйте другое написание или «Добавить», затем «Импорт по ссылке».',
          ),
        );
      }
      return SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        sliver: SliverList.builder(
          itemCount: tracks.length,
          itemBuilder: (_, index) => _row(context, tracks[index]),
        ),
      );
    },
  );

  Widget _row(BuildContext context, MusicTrack found) {
    final saved = TrackSearch.inLibrary(found, library);
    final added =
        saved != null &&
        (!library.isSavedPlaylist(playlist.id) ||
            playlist.trackIDs.contains(saved.id));
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: Row(
        children: [
          IconButton(
            tooltip: added
                ? 'Уже добавлен'
                : 'Добавить «${found.title}» в «${playlist.name}»',
            onPressed: added
                ? null
                : () => music.accept([saved ?? found], playlistID: playlist.id),
            icon: Icon(added ? Icons.check : Icons.add),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(found.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                Text(
                  found.artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          TrackTime(found.duration),
          const SizedBox(width: 8),
        ],
      ),
    );
  }
}

/// Цифры одной ширины, чтобы длительности стояли ровным столбцом.
class TrackTime extends StatelessWidget {
  const TrackTime(this.seconds, {super.key});
  final double seconds;

  @override
  Widget build(BuildContext context) => Text(
    timeLabel(seconds),
    style: Theme.of(context).textTheme.bodySmall
        ?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
  );
}
