import 'dart:math';

import 'package:flutter/material.dart';

import '../../../core/widgets.dart';
import '../data/track_covers.dart';
import '../domain/music.dart';
import 'music_cubit.dart';
import 'track_cover.dart';

String trackCount(int n) {
  final word = n % 100 >= 11 && n % 100 <= 14
      ? 'треков'
      : switch (n % 10) {
          1 => 'трек',
          2 || 3 || 4 => 'трека',
          _ => 'треков',
        };
  return '$n $word';
}

/// Обложка плейлиста: четыре трека разных исполнителей или один, если
/// четырёх не набралось. У исполнителя всегда одна и круглая.
class PlaylistCover extends StatelessWidget {
  const PlaylistCover({
    super.key,
    required this.covers,
    required this.tracks,
    required this.size,
    this.artist = false,
  });
  final TrackCovers covers;
  final Iterable<MusicTrack> tracks;
  final double size;
  final bool artist;

  @override
  Widget build(BuildContext context) {
    // Треки одного исполнителя часто с одного альбома: вышли бы одинаковые
    // картинки.
    final artists = <String>{};
    final picked = tracks
        .where((t) => TrackCovers.source(t) != null && artists.add(t.artist))
        .take(artist ? 1 : 4)
        .toList();
    Widget cover(MusicTrack? track, double size) => TrackCover(
      key: ValueKey(track?.id),
      covers: covers,
      track: track,
      size: size,
      radius: 0,
      pixels: (size * MediaQuery.devicePixelRatioOf(context)).ceil(),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(artist ? size / 2 : 8),
      child: picked.length < 4
          ? cover(picked.firstOrNull, size)
          : SizedBox.square(
              dimension: size,
              child: Wrap(
                children: [for (final t in picked) cover(t, size / 2)],
              ),
            ),
    );
  }
}

/// Все плейлисты или исполнители плитками с обложками.
class PlaylistShelf extends StatelessWidget {
  const PlaylistShelf({
    super.key,
    required this.music,
    required this.state,
    required this.artists,
    required this.query,
    required this.onOpen,
    this.russian = true,
  });
  final bool russian;
  final MusicCubit music;
  final MusicState state;
  final bool artists;

  /// Часть названия в нижнем регистре.
  final String query;
  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context) {
    final library = state.library;
    final theme = Theme.of(context);
    final items = <({String id, String name, List<MusicTrack> tracks})>[];
    if (artists) {
      final byArtist = {
        for (final name in library.artists) name: <MusicTrack>[],
      };
      for (final track in library.tracks) {
        for (final name in track.artists.toSet()) {
          byArtist[name]!.add(track);
        }
      }
      for (final MapEntry(key: name, value: tracks) in byArtist.entries) {
        items.add((id: artistMusicID(name), name: name, tracks: tracks));
      }
      // Сначала те, кого в медиатеке больше.
      items.sort((a, b) {
        final byCount = b.tracks.length.compareTo(a.tracks.length);
        return byCount != 0
            ? byCount
            : a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
    } else {
      final byID = {for (final t in library.tracks) t.id: t};
      for (final p in library.playlists) {
        items.add((
          id: p.id,
          name: p.name,
          tracks: [for (final id in p.trackIDs) byID[id]!],
        ));
      }
    }
    final empty = items.isEmpty;
    items.removeWhere((item) => !item.name.toLowerCase().contains(query));
    if (items.isEmpty) {
      return SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            !russian
                ? (empty ? 'Nothing here yet.' : 'Nothing found.')
                : !empty
                ? 'Ничего не нашлось. Попробуйте другую часть названия.'
                : artists
                ? 'Исполнители появятся вместе с треками. Нажмите «Добавить».'
                : 'Плейлистов пока нет. Нажмите «Добавить» и выберите «Новый плейлист».',
          ),
        ),
      );
    }
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(
        WaloneDesign.pagePadding - 8,
        0,
        WaloneDesign.pagePadding - 8,
        16,
      ),
      sliver: SliverLayoutBuilder(
        builder: (context, box) {
          final columns = max(2, (box.crossAxisExtent / 152).floor());
          final cover = box.crossAxisExtent / columns - 16;
          return SliverGrid.builder(
            itemCount: items.length,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              mainAxisExtent:
                  cover + 24 + MediaQuery.textScalerOf(context).scale(40),
            ),
            itemBuilder: (context, index) {
              final item = items[index];
              final playing = library.playingID == item.id;
              return Semantics(
                button: true,
                selected: playing,
                child: InkWell(
                  onTap: () => onOpen(item.id),
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        PlaylistCover(
                          covers: music.repository.covers,
                          tracks: item.tracks,
                          size: cover,
                          artist: artists,
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            if (playing) ...[
                              Icon(
                                state.active
                                    ? Icons.volume_up_rounded
                                    : Icons.pause_rounded,
                                size: 14,
                                color: theme.colorScheme.primary,
                              ),
                              const SizedBox(width: 4),
                            ],
                            Expanded(
                              child: Text(
                                item.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                  color: playing
                                      ? theme.colorScheme.primary
                                      : null,
                                ),
                              ),
                            ),
                          ],
                        ),
                        Text(
                          russian
                              ? trackCount(item.tracks.length)
                              : 'Tracks: ${item.tracks.length}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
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
    );
  }
}
