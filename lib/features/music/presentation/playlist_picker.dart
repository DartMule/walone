import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/design_system.dart';
import '../domain/music.dart';
import 'music_cubit.dart';
import 'playlist_shelf.dart';

/// Все плейлисты сеткой обложек: нажатие добавляет [track] или убирает его.
class PlaylistPicker extends StatelessWidget {
  const PlaylistPicker({
    super.key,
    required this.music,
    required this.track,
    required this.onCreate,
    this.russian = true,
  });
  final MusicCubit music;
  final MusicTrack track;
  final VoidCallback onCreate;
  final bool russian;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return BlocSelector<MusicCubit, MusicState, MusicLibrary>(
      bloc: music,
      selector: (state) => state.library,
      builder: (context, library) {
        final byID = {for (final t in library.tracks) t.id: t};
        return LayoutBuilder(
          builder: (context, box) {
            const gap = 12.0;
            final columns = (box.maxWidth / 88).floor().clamp(2, 6);
            final size = (box.maxWidth - gap * (columns - 1)) / columns;
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                _PlaylistKey(
                  size: size,
                  name: russian ? 'Новый' : 'New',
                  onTap: onCreate,
                  child: ColoredBox(
                    color: colors.surfaceContainerHigh,
                    child: Icon(Icons.add, size: 28, color: colors.onSurface),
                  ),
                ),
                for (final p in library.playlists)
                  _PlaylistKey(
                    key: ValueKey(p.id),
                    size: size,
                    name: p.name,
                    added: p.trackIDs.contains(track.id),
                    onTap: () => p.trackIDs.contains(track.id)
                        ? music.removeTrack(track.id, p.id)
                        : music.addToPlaylist({track.id}, p.id),
                    child: PlaylistCover(
                      covers: music.repository.covers,
                      tracks: p.trackIDs.map((id) => byID[id]).nonNulls,
                      size: size,
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }
}

/// Плейлист как клавиша с иконки: нажата, когда трек уже в нём.
class _PlaylistKey extends StatelessWidget {
  const _PlaylistKey({
    super.key,
    required this.size,
    required this.name,
    required this.onTap,
    required this.child,
    this.added,
  });
  final double size;
  final String name;

  /// null — это не плейлист, а кнопка «Новый».
  final bool? added;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    const depth = 4.0;
    final theme = Theme.of(context);
    final pressed = added ?? false;
    final radius = BorderRadius.circular(10);
    return Semantics(
      button: true,
      checked: added,
      child: InkWell(
        onTap: onTap,
        borderRadius: radius,
        child: SizedBox(
          width: size,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                height: size + depth,
                child: Stack(
                  children: [
                    // Боковая грань видна, пока клавиша не нажата.
                    Positioned(
                      left: 0,
                      right: 0,
                      top: depth,
                      height: size,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: theme.colorScheme.outlineVariant,
                          borderRadius: radius,
                        ),
                      ),
                    ),
                    AnimatedPositioned(
                      duration: MediaQuery.disableAnimationsOf(context)
                          ? Duration.zero
                          : const Duration(milliseconds: 120),
                      left: 0,
                      right: 0,
                      top: pressed ? depth : 0,
                      height: size,
                      child: ClipRRect(
                        borderRadius: radius,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            child,
                            if (pressed)
                              const ColoredBox(
                                color: Colors.black54,
                                child: Icon(
                                  Icons.check_rounded,
                                  size: 32,
                                  color: WaloneDesign.keyFace,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              Text(
                name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  height: 1.25,
                  color: pressed ? theme.colorScheme.onSurface : null,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
