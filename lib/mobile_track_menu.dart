part of 'mobile_workspace.dart';

/// Что сделать с треком после закрытия листа. Плейлисты отмечаются прямо в нём.
enum _TrackAction { create, up, down, download, other, edit, remove, delete }

/// Лист трека: короткие действия и все плейлисты сеткой обложек.
Future<_TrackAction?> _showTrackMenu(
  BuildContext context,
  MusicTrack track,
  String playlist, {
  required bool sortable,
  required bool searchable,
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
      searchable: searchable,
    ),
  );
}

class _TrackMenu extends StatelessWidget {
  const _TrackMenu({
    required this.music,
    required this.track,
    required this.playlist,
    required this.sortable,
    required this.searchable,
  });
  final MusicCubit music;
  final MusicTrack track;

  /// Открытый список: отметка в сетке меняет в нём и место трека, и действия.
  final String playlist;
  final bool sortable;

  /// Есть ли где искать другую запись.
  final bool searchable;

  List<_TrackAction> _actions(MusicLibrary library) {
    final ids = library.isSavedPlaylist(playlist)
        ? library.playlist(playlist)!.trackIDs
        : const <String>[];
    final index = ids.indexOf(track.id);
    return [
      if (sortable && index > 0) _TrackAction.up,
      if (sortable && index >= 0 && index < ids.length - 1) _TrackAction.down,
      if (track.online && searchable) ...[
        _TrackAction.download,
        _TrackAction.other,
      ],
      _TrackAction.edit,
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
                        _TrackAction.download => Icons.download_outlined,
                        _TrackAction.other => Icons.swap_horiz,
                        _TrackAction.edit => Icons.edit_outlined,
                        _TrackAction.remove => Icons.playlist_remove,
                        _TrackAction.delete => Icons.delete_outline,
                        _TrackAction.create => Icons.add,
                      }, size: 18),
                      label: Text(switch (action) {
                        _TrackAction.up => context.text('Выше', 'Move up'),
                        _TrackAction.down => context.text('Ниже', 'Move down'),
                        _TrackAction.download => context.text(
                          'Скачать',
                          'Download',
                        ),
                        _TrackAction.other => context.text(
                          'Найти другую запись…',
                          'Find another version…',
                        ),
                        _TrackAction.edit => context.text(
                          'Изменить трек…',
                          'Edit track…',
                        ),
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
            PlaylistPicker(
              music: music,
              track: track,
              russian: context.russian,
              onCreate: () => Navigator.pop(context, _TrackAction.create),
            ),
          ],
        ),
      ),
    );
  }
}
