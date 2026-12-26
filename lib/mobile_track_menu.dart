part of 'mobile_workspace.dart';

/// Что сделать с треком после закрытия листа. Плейлисты отмечаются прямо в нём.
enum _TrackAction { create, up, down, remove, delete }

/// Лист трека: короткие действия и все плейлисты сеткой обложек.
Future<_TrackAction?> _showTrackMenu(
  BuildContext context,
  MusicTrack track,
  String playlist, {
  required bool sortable,
}) {
  final music = context.read<MusicCubit>();
  return showModalBottomSheet<_TrackAction>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _TrackMenu(
      music: music,
      track: track,
      playlist: playlist,
      sortable: sortable,
    ),
  );
}

class _TrackMenu extends StatelessWidget {
  const _TrackMenu({
    required this.music,
    required this.track,
    required this.playlist,
    required this.sortable,
  });
  final MusicCubit music;
  final MusicTrack track;

  /// Открытый список: отметка в сетке меняет в нём и место трека, и действия.
  final String playlist;
  final bool sortable;

  List<_TrackAction> _actions(MusicLibrary library) {
    final ids = library.isSavedPlaylist(playlist)
        ? library.playlist(playlist)!.trackIDs
        : const <String>[];
    final index = ids.indexOf(track.id);
    return [
      if (sortable && index > 0) _TrackAction.up,
      if (sortable && index >= 0 && index < ids.length - 1) _TrackAction.down,
      if (index >= 0) _TrackAction.remove,
      _TrackAction.delete,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final covers = music.repository.covers;
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                TrackCover(covers: covers, track: track, size: 56, radius: 10),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        track.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium,
                      ),
                      if (track.artist.isNotEmpty)
                        Text(
                          track.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            BlocSelector<MusicCubit, MusicState, MusicLibrary>(
              bloc: music,
              selector: (state) => state.library,
              builder: (context, library) => Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final action in _actions(library))
                    FilledButton.tonalIcon(
                      onPressed: () => Navigator.pop(context, action),
                      icon: Icon(switch (action) {
                        _TrackAction.up => Icons.arrow_upward,
                        _TrackAction.down => Icons.arrow_downward,
                        _TrackAction.remove => Icons.playlist_remove,
                        _TrackAction.delete => Icons.delete_outline,
                        _TrackAction.create => Icons.add,
                      }, size: 18),
                      label: Text(switch (action) {
                        _TrackAction.up => context.text('Выше', 'Move up'),
                        _TrackAction.down => context.text('Ниже', 'Move down'),
                        _TrackAction.remove => context.text(
                          'Убрать из плейлиста',
                          'Remove from playlist',
                        ),
                        _TrackAction.delete => context.text(
                          'В корзину',
                          'Move to trash',
                        ),
                        _TrackAction.create => context.text(
                          'Новый плейлист',
                          'New playlist',
                        ),
                      }),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 24),
            Text(
              context.text('Добавить в плейлист', 'Add to playlist'),
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            BlocSelector<MusicCubit, MusicState, MusicLibrary>(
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
                          name: context.text('Новый', 'New'),
                          onTap: () =>
                              Navigator.pop(context, _TrackAction.create),
                          child: ColoredBox(
                            color: colors.surfaceContainerHigh,
                            child: Icon(
                              Icons.add,
                              size: 28,
                              color: colors.onSurface,
                            ),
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
                              covers: covers,
                              tracks: p.trackIDs.map((id) => byID[id]).nonNulls,
                              size: size,
                            ),
                          ),
                      ],
                    );
                  },
                );
              },
            ),
          ],
        ),
      ),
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
