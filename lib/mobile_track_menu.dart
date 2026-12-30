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
            // Скачанный или заменённый трек получает другой ID: действия
            // открытого листа уже ни к чему бы не относились.
            BlocListener<MusicCubit, MusicState>(
              bloc: music,
              listenWhen: (before, now) =>
                  before.library.track(track.id) != null &&
                  now.library.track(track.id) == null,
              listener: (context, _) {
                if (ModalRoute.of(context)!.isCurrent) Navigator.pop(context);
              },
              child: const SizedBox.shrink(),
            ),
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

/// Лист трека и выбранное в нём действие, из списка и из большого плеера.
Future<void> _trackMenu(
  BuildContext context,
  MusicTrack track,
  String playlist, {
  required ValueChanged<MusicTrack> onFindOther,
  bool sortable = false,
}) async {
  final music = context.read<MusicCubit>();
  final action = await _showTrackMenu(
    context,
    track,
    playlist,
    sortable: sortable,
    searchable: context.read<MobileSources?>() != null,
  );
  if (action == null || !context.mounted) return;
  switch (action) {
    case _TrackAction.create:
      final name = await _askName(
        context,
        context.text('Название плейлиста', 'Playlist name'),
        '',
      );
      if (name == null || name.isEmpty) return;
      // Трек добавлен попутно: открытый список остаётся на экране.
      if (!await music.createPlaylistWith(track.id, name)) return;
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            context.text('Добавлено в «$name»', 'Added to “$name”'),
          ),
        ),
      );
    case _TrackAction.download:
      await _download(context, track);
    case _TrackAction.other:
      onFindOther(track);
    case _TrackAction.edit:
      final result = await showDialog<({String title, List<String> artists})>(
        context: context,
        builder: (_) => TrackEditDialog(
          artists: music.state.library.artists,
          track: track,
          russian: context.russian,
        ),
      );
      if (result != null) {
        await music.editTracks(
          {track.id},
          title: result.title,
          artists: result.artists,
        );
      }
    case _TrackAction.remove:
      await music.removeTrack(track.id, playlist);
    case _TrackAction.delete:
      if (await _confirm(
        context,
        track.online
            ? context.text(
                'Удалить онлайн-трек «${track.title}»? У него нет файла, восстановить из корзины его нельзя. Удаление передастся при обмене.',
                'Delete online track “${track.title}”? It has no file and cannot be restored from trash. Deletion will sync.',
              )
            : context.text(
                'Переместить «${track.title}» в корзину на 30 дней? Удаление передастся при обмене.',
                'Move “${track.title}” to trash for 30 days? Deletion will sync.',
              ),
      )) {
        await music.removeTracks({track.id});
      }
    case _TrackAction.up || _TrackAction.down:
      // Пока лист был открыт, порядок мог измениться.
      final index =
          music.state.library.playlist(playlist)?.trackIDs.indexOf(track.id) ??
          -1;
      await music.reorder(
        playlist,
        index,
        action == _TrackAction.up ? index - 1 : index + 2,
      );
  }
}

Future<void> _download(BuildContext context, MusicTrack track) async {
  final music = context.read<MusicCubit>();
  final messenger = ScaffoldMessenger.of(context);
  final failed = context.text('Не удалось скачать', 'Could not download');
  final done = context.text('Скачано', 'Downloaded');
  void say(String text) => messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
  say(
    context.text(
      'Скачиваем «${track.title}»…',
      'Downloading “${track.title}”…',
    ),
  );
  String result;
  try {
    await music.downloadOnline(track);
    result = '$done: ${track.title}';
  } catch (error) {
    final reason = switch (error) {
      OnlineUnavailable(:final message) ||
      StateError(:final message) => '. $message',
      _ => '',
    };
    result = '$failed: ${track.title}$reason';
  }
  if (messenger.mounted) say(result);
}

Future<bool> _confirm(BuildContext context, String message) async =>
    await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(context.text('Отмена', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(context.text('Удалить', 'Delete')),
          ),
        ],
      ),
    ) ??
    false;
