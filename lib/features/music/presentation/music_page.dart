import 'dart:async';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/widgets.dart';
import '../../atmosphere/presentation/atmosphere_cubit.dart';
import '../data/track_search.dart';
import '../domain/import.dart';
import '../domain/music.dart';
import 'import_cubit.dart';
import 'music_cubit.dart';
import 'music_dialogs.dart';
import 'now_playing.dart';
import 'online_results.dart';
import 'track_cover.dart';
import 'playlist_exchange.dart';

const _archiveType = XTypeGroup(
  label: 'Архив медиатеки Walone',
  extensions: ['zip'],
);

String _trackCount(int n) {
  final word = n % 100 >= 11 && n % 100 <= 14
      ? 'треков'
      : switch (n % 10) {
          1 => 'трек',
          2 || 3 || 4 => 'трека',
          _ => 'треков',
        };
  return '$n $word';
}

String _summary(List<MusicTrack> tracks) {
  final minutes = (tracks.fold(0.0, (sum, t) => sum + t.duration) / 60).round();
  final time = minutes < 60
      ? '$minutes мин'
      : '${minutes ~/ 60} ч ${minutes % 60} мин';
  return tracks.isEmpty
      ? _trackCount(0)
      : '${_trackCount(tracks.length)}, $time';
}

class MusicPage extends StatefulWidget {
  const MusicPage({super.key, this.search = TrackSearch.find});
  final Future<List<MusicTrack>> Function(String) search;

  @override
  State<MusicPage> createState() => MusicPageState();
}

class MusicPageState extends State<MusicPage> {
  final _scroll = ScrollController();
  final _currentTrack = GlobalKey();
  // Сохраняет фокус поиска, когда шапка закрепляется или открепляется.
  final _header = GlobalKey();
  int _revealRequest = 0;
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  Future<List<MusicTrack>>? _found;
  final _selected = <String>{};
  String _query = '';
  MusicTrack? _replacing;
  bool _selecting = false;
  String? _selectionView;
  int? _anchor;

  void _toggle(List<MusicTrack> tracks, int index, bool value) => setState(() {
    if (HardwareKeyboard.instance.isShiftPressed &&
        _anchor != null &&
        _anchor! < tracks.length) {
      final start = index < _anchor! ? index : _anchor!;
      final end = index > _anchor! ? index : _anchor!;
      for (var i = start; i <= end; i++) {
        if (value) {
          _selected.add(tracks[i].id);
        } else {
          _selected.remove(tracks[i].id);
        }
      }
    } else if (value) {
      _selected.add(tracks[index].id);
    } else {
      _selected.remove(tracks[index].id);
    }
    _anchor = index;
  });

  Future<void> _batch(String action, MusicLibrary library) async {
    final cubit = context.read<MusicCubit>();
    final ids = Set<String>.of(_selected);
    if (ids.isEmpty) return;
    if (action == 'download') {
      unawaited(context.read<ImportCubit>().downloadOnline(ids));
    } else if (action == 'artist') {
      final result = await showDialog<({String title, List<String> artists})>(
        context: context,
        builder: (_) => TrackEditDialog(artists: library.artists),
      );
      if (result != null) await cubit.editTracks(ids, artists: result.artists);
    } else if (action == 'add') {
      final destination = await showDialog<String>(
        context: context,
        builder: (dialogContext) => WaloneDialog(
          title: const Text('Добавить в плейлист'),
          content: SizedBox(
            width: 400,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final p in library.playlists)
                    ListTile(
                      title: Text(p.name),
                      onTap: () => Navigator.pop(dialogContext, p.id),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Отмена'),
            ),
          ],
        ),
      );
      if (destination != null) await cubit.addToPlaylist(ids, destination);
    } else {
      final delete = action == 'delete';
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (_) => ConfirmDialog(
          title: delete
              ? 'Удалить выбранные треки из медиатеки?'
              : 'Убрать выбранные треки из плейлиста?',
          message: delete
              ? 'Треки переместятся в корзину на 30 дней. Удаление передастся при обмене. Исходные файлы останутся.'
                    '${library.tracks.any((t) => t.online && ids.contains(t.id)) ? ' У онлайн-треков нет файлов, восстановить их из корзины нельзя.' : ''}'
              : 'Треки останутся в разделе «Все треки».',
        ),
      );
      if (confirmed == true) {
        await cubit.removeTracks(
          ids,
          playlistID: delete ? null : library.selectedID,
        );
      }
    }
    if (mounted) setState(() => _selected.clear());
  }

  void _clearSearch() {
    _replacing = null;
    _query = '';
    _found = null;
    _search.clear();
  }

  void _findOther(MusicTrack track) {
    _replacing = track;
    _query = _search.text = [
      ?track.artists.firstOrNull,
      searchTitle(track.title),
    ].join(' ');
    _searchOnline();
  }

  // Запрос уходит в сеть только по явному действию, а не с каждой буквой.
  void _searchOnline() {
    final query = _query.trim();
    if (query.isEmpty) return;
    final found = widget.search(query)..ignore();
    setState(() {
      _found = found;
      _selecting = false;
      _selected.clear();
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> revealCurrentTrack() async {
    final request = ++_revealRequest;
    final cubit = context.read<MusicCubit>();
    final library = cubit.state.library;
    if (library.trackID == null || library.playingID == null) return;
    if (library.selectedID != library.playingID) {
      await cubit.select(library.playingID!);
    }
    if (mounted) {
      setState(() {
        _clearSearch();
      });
    }
    var reset = _currentTrack.currentContext == null;
    void reveal(Duration _) {
      if (!mounted || request != _revealRequest || !_scroll.hasClients) return;
      if (cubit.state.library.trackID != library.trackID ||
          cubit.state.library.selectedID != library.playingID) {
        return;
      }
      if (reset) {
        _scroll.jumpTo(0);
        reset = false;
      } else {
        final target = _currentTrack.currentContext;
        if (target != null) {
          Scrollable.ensureVisible(
            target,
            alignment: 0.1,
            duration: const Duration(milliseconds: 250),
          );
          return;
        }
        // ponytail: проход по экранам поддерживает строки любой высоты.
        // Для огромных плейлистов заменить на список с прокруткой по индексу.
        final position = _scroll.position;
        final next = (position.pixels + position.viewportDimension).clamp(
          0.0,
          position.maxScrollExtent,
        );
        if (next <= position.pixels) return;
        _scroll.jumpTo(next);
      }
      WidgetsBinding.instance.addPostFrameCallback(reveal);
      WidgetsBinding.instance.scheduleFrame();
    }

    if (!mounted || request != _revealRequest) return;
    WidgetsBinding.instance.addPostFrameCallback(reveal);
    WidgetsBinding.instance.scheduleFrame();
  }

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<String?> _chooseArtist(String name, List<String> matches) =>
      showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (_) => ArtistMatchDialog(name: name, matches: matches),
      );

  Future<void> _name(BuildContext context, {MusicPlaylist? playlist}) async {
    final cubit = context.read<MusicCubit>();
    final name = await showDialog<String>(
      context: context,
      builder: (_) => NameDialog(
        title: playlist == null ? 'Новый плейлист' : 'Переименовать плейлист',
        initial: playlist?.name ?? '',
      ),
    );
    if (name != null) await cubit.savePlaylist(name, id: playlist?.id);
  }

  Future<void> _pickArtist(MusicLibrary library) async {
    final counts = <String, int>{};
    for (final track in library.tracks) {
      for (final artist in track.artists.toSet()) {
        counts[artist] = (counts[artist] ?? 0) + 1;
      }
    }
    final artists = library.artists.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    final artist = await showDialog<String>(
      context: context,
      builder: (dialogContext) => WaloneDialog(
        title: const Text('Исполнители'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (artists.isEmpty)
                  const Text(
                    'Исполнители появятся после импорта или редактирования треков.',
                  ),
                for (final a in artists)
                  ListTile(
                    title: Text(a),
                    subtitle: Text(_trackCount(counts[a] ?? 0)),
                    onTap: () => Navigator.pop(dialogContext, a),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Закрыть'),
          ),
        ],
      ),
    );
    if (artist != null && mounted) {
      await context.read<MusicCubit>().select(artistMusicID(artist));
    }
  }

  /// Всё, что пополняет медиатеку. Окно ссылки открывается и во время импорта:
  /// в нём виден ход загрузки.
  Future<void> _addMenu(BuildContext button, bool importing) async {
    final box = button.findRenderObject()! as RenderBox;
    final overlay =
        Navigator.of(button).overlay!.context.findRenderObject()! as RenderBox;
    final origin = box.localToGlobal(Offset.zero, ancestor: overlay);
    final action = await showMenu<String>(
      context: button,
      requestFocus: true,
      position: RelativeRect.fromLTRB(
        origin.dx,
        origin.dy + box.size.height + 5,
        overlay.size.width - origin.dx - box.size.width,
        0,
      ),
      items: [
        DesktopMenuItem(
          value: 'search',
          label: 'Найти трек',
          icon: Icons.search,
        ),
        DesktopMenuItem(
          value: 'files',
          label: 'Добавить файлы',
          icon: Icons.audio_file_outlined,
          enabled: !importing,
        ),
        DesktopMenuItem(
          value: 'link',
          label: 'Импорт по ссылке',
          icon: Icons.link,
        ),
        DesktopMenuItem(
          value: 'csv',
          label: 'Импорт CSV из Spotify',
          tooltip: 'Список треков Spotify из Exportify. Файлы не сохраняются: при запуске трека и заранее для следующего\nназвание и исполнители отправляются в поиск SoundCloud, а если записи там нет — YouTube.',
          icon: Icons.cloud_queue,
          enabled: !importing,
        ),
        DesktopMenuItem(
          value: 'archive',
          label: 'Импорт архива',
          icon: Icons.unarchive_outlined,
          enabled: !importing,
        ),
        const PopupMenuDivider(height: 9),
        DesktopMenuItem(
          value: 'playlist',
          label: 'Новый плейлист',
          icon: Icons.playlist_add,
          enabled: !importing,
        ),
      ],
    );
    if (action == null || !mounted) return;
    final importer = context.read<ImportCubit>();
    switch (action) {
      case 'search':
        _searchFocus.requestFocus();
      case 'files':
        final files = await openFiles(
          acceptedTypeGroups: const [
            XTypeGroup(
              label: 'Аудио',
              extensions: [
                'mp3',
                'wav',
                'flac',
                'm4a',
                'aac',
                'ogg',
                'opus',
                'wma',
                'aiff',
                'aif',
                'mp4',
                'webm',
              ],
            ),
          ],
        );
        if (files.isNotEmpty) {
          await importer.files(
            files.map((f) => f.path).toList(),
            chooseArtist: _chooseArtist,
          );
        }
      case 'link':
        await showMusicImportDialog(context);
      case 'csv':
        final file = await openFile(
          acceptedTypeGroups: const [
            XTypeGroup(label: 'Список треков', extensions: ['csv']),
          ],
        );
        if (file != null) {
          await importer.importTrackList(
            file.path,
            chooseArtist: _chooseArtist,
          );
        }
      case 'archive':
        final file = await openFile(acceptedTypeGroups: const [_archiveType]);
        if (file != null) {
          await importer.importArchive(file.path, chooseArtist: _chooseArtist);
        }
      case 'playlist':
        await _name(context);
    }
  }

  Future<void> _manage(
    String action,
    MusicPlaylist playlist,
    String? artist,
  ) async {
    final cubit = context.read<MusicCubit>();
    final importer = context.read<ImportCubit>();
    switch (action) {
      case 'rename':
        await _name(context, playlist: playlist);
      case 'artist':
        await cubit.artistPlaylist(artist!);
      case 'exchange':
        await showPlaylistExchange(context, cubit, russian: true);
      case 'export':
        final location = await getSaveLocation(
          suggestedName: 'Walone-music.zip',
          acceptedTypeGroups: const [_archiveType],
        );
        if (location != null) await importer.exportArchive(location.path);
      case 'delete':
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (_) => ConfirmDialog(
            title: 'Удалить «${playlist.name}»?',
            message: 'Треки останутся в разделе «Все треки».',
          ),
        );
        if (confirmed == true) await cubit.deletePlaylist(playlist.id);
    }
  }

  static MusicPlaylist _selectedPlaylist(MusicLibrary library) =>
      library.playlist(library.selectedID) ?? library.playlist(allMusicID)!;

  static String? _artistOf(MusicLibrary library, MusicPlaylist playlist) =>
      library.artists.where((a) => artistMusicID(a) == playlist.id).firstOrNull;

  @override
  Widget build(BuildContext context) => BlocBuilder<MusicCubit, MusicState>(
    buildWhen: _musicContentChanged,
    builder: (context, state) {
      final storageError = context.read<MusicCubit>().storageError;
      return Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          title: const Text('Моя музыка'),
          actions: storageError == null ? _actions(state) : null,
          actionsPadding: const EdgeInsets.only(
            right: WaloneDesign.pagePadding,
          ),
        ),
        body: storageError == null
            ? _body(context, state)
            : SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: SelectableText(storageError),
              ),
      );
    },
  );

  List<Widget> _actions(MusicState state) {
    final library = state.library;
    final playlist = _selectedPlaylist(library);
    final savedPlaylist = library.isSavedPlaylist(playlist.id);
    final artistView = _artistOf(library, playlist);
    return [
      Builder(
        builder: (context) => FilledButton.icon(
          onPressed: () => _addMenu(context, state.importing),
          icon: const Icon(Icons.add),
          label: const Text('Добавить'),
        ),
      ),
      const SizedBox(width: 4),
      PopupMenuButton<String>(
        tooltip: 'Действия с плейлистом и медиатекой',
        icon: const Icon(Icons.more_horiz_rounded, size: 20),
        enabled: !state.importing,
        onSelected: (action) => _manage(action, playlist, artistView),
        itemBuilder: (_) => [
          if (savedPlaylist)
            DesktopMenuItem(
              value: 'rename',
              label: 'Переименовать',
              icon: Icons.edit_outlined,
            ),
          if (artistView != null)
            DesktopMenuItem(
              value: 'artist',
              label: 'Плейлист исполнителя',
              icon: Icons.playlist_add,
            ),
          DesktopMenuItem(
            value: 'exchange',
            label: 'Обмен плейлистами',
            icon: Icons.ios_share,
          ),
          DesktopMenuItem(
            value: 'export',
            label: 'Экспорт медиатеки',
            icon: Icons.archive_outlined,
            enabled: library.playlists.isNotEmpty || library.tracks.isNotEmpty,
          ),
          if (savedPlaylist) ...[
            const PopupMenuDivider(height: 9),
            DesktopMenuItem(
              value: 'delete',
              label: 'Удалить плейлист',
              icon: Icons.delete_outline_rounded,
              destructive: true,
            ),
          ],
        ],
      ),
    ];
  }

  Widget _body(BuildContext context, MusicState state) {
    final cubit = context.read<MusicCubit>();
    final importer = context.read<ImportCubit>();
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final library = state.library;
    final playlist = _selectedPlaylist(library);
    final savedPlaylist = library.isSavedPlaylist(playlist.id);
    final artistView = _artistOf(library, playlist);
    if (_selectionView != playlist.id) {
      _replacing = null;
      _query = '';
      _found = null;
      // Поле перестраивается вместе со страницей, очистка идёт после кадра.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _query.isEmpty) _search.clear();
      });
      _selected.clear();
      _anchor = null;
      _selectionView = playlist.id;
    }
    _selected.retainAll(library.tracks.map((t) => t.id));
    final query = _query.trim().toLowerCase();
    final all = library.tracksIn(playlist.id);
    final tracks = query.isEmpty
        ? all
        : all
              .where(
                (t) => '${t.title} ${t.artist}'.toLowerCase().contains(query),
              )
              .toList();
    final online = _found != null;
    final reorderable = savedPlaylist && query.isEmpty && !_selecting;
    final select = DesktopSelect<String>(
      value: playlist.id,
      hint: 'Выберите плейлист',
      items: {
        allMusicID: 'Все треки',
        playlist.id: ?artistView,
        for (final p in library.playlists) p.id: p.name,
      },
      onChanged: cubit.select,
    );
    final artists = IconButton(
      tooltip: 'Исполнители',
      onPressed: () => _pickArtist(library),
      icon: const Icon(Icons.person_outline),
    );
    final search = TextField(
      controller: _search,
      focusNode: _searchFocus,
      textInputAction: TextInputAction.search,
      style: theme.textTheme.bodyMedium,
      decoration: InputDecoration(
        hintText: 'Поиск в плейлисте и в интернете',
        prefixIcon: const Icon(Icons.search),
        // Кнопка очистки не должна менять высоту поля.
        suffixIconConstraints: const BoxConstraints(
          minWidth: 40,
          maxHeight: 32,
        ),
        suffixIcon: _query.isEmpty
            ? null
            : IconButton(
                tooltip: 'Очистить поиск',
                onPressed: () => setState(_clearSearch),
                icon: const Icon(Icons.close, size: 16),
              ),
      ),
      onChanged: (value) => setState(() {
        _query = value;
        // Выдача относится к прежнему запросу, новый уйдёт по Enter.
        _found = null;
        if (value.trim().isEmpty) _replacing = null;
        _anchor = null;
      }),
      onSubmitted: (_) => _searchOnline(),
    );
    final header = KeyedSubtree(
      key: _header,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          WaloneDesign.pagePadding,
          0,
          WaloneDesign.pagePadding,
          8,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            LayoutBuilder(
              builder: (context, box) => box.maxWidth < 600
                  ? Column(
                      children: [
                        Row(
                          children: [
                            Expanded(child: select),
                            const SizedBox(width: 4),
                            artists,
                          ],
                        ),
                        const SizedBox(height: 8),
                        search,
                      ],
                    )
                  : Row(
                      children: [
                        SizedBox(width: 240, child: select),
                        const SizedBox(width: 4),
                        artists,
                        const SizedBox(width: 8),
                        Expanded(child: search),
                      ],
                    ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (query.isEmpty)
                  Text(_summary(tracks), style: muted)
                else
                  SegmentedButton<bool>(
                    showSelectedIcon: false,
                    segments: [
                      ButtonSegment(
                        value: false,
                        label: Text(
                          '${playlist.id == allMusicID ? 'В медиатеке' : 'В плейлисте'}: ${tracks.length}',
                        ),
                      ),
                      const ButtonSegment(
                        value: true,
                        icon: Icon(Icons.travel_explore, size: 16),
                        label: Text('В интернете'),
                      ),
                    ],
                    selected: {online},
                    onSelectionChanged: (value) => value.single
                        ? _searchOnline()
                        : setState(() {
                            _found = null;
                            _replacing = null;
                          }),
                  ),
                if (online || _replacing != null)
                  Text(
                    _replacing == null
                        ? 'Названия из YouTube Music, звук найдётся при запуске на SoundCloud или YouTube.'
                        : 'Выберите запись вместо «${_replacing!.title}». Она займёт его место во всех плейлистах.',
                    style: muted,
                  )
                else if (all.isNotEmpty)
                  TextButton.icon(
                    onPressed: state.importing
                        ? null
                        : () => setState(() {
                            _selecting = !_selecting;
                            _selected.clear();
                            _anchor = null;
                          }),
                    icon: Icon(_selecting ? Icons.close : Icons.checklist),
                    label: Text(
                      _selecting ? 'Закончить выделение' : 'Выделить треки',
                    ),
                  ),
                if (_selecting) ...[
                  TextButton(
                    onPressed: () => setState(() {
                      _selected.addAll(tracks.map((t) => t.id));
                    }),
                    child: const Text('Выделить все'),
                  ),
                  Text('Выбрано: ${_selected.length}'),
                  PopupMenuButton<String>(
                    tooltip: 'Действия с выбранными',
                    enabled: _selected.isNotEmpty && !state.importing,
                    onSelected: (action) => _batch(action, library),
                    itemBuilder: (_) => [
                      if (library.tracks.any(
                        (t) => t.online && _selected.contains(t.id),
                      ))
                        DesktopMenuItem(
                          value: 'download',
                          label: 'Скачать онлайн-треки',
                          icon: Icons.download_outlined,
                        ),
                      if (library.playlists.isNotEmpty)
                        DesktopMenuItem(
                          value: 'add',
                          label: 'Добавить в плейлист',
                          icon: Icons.playlist_add,
                        ),
                      DesktopMenuItem(
                        value: 'artist',
                        label: 'Назначить исполнителей',
                        icon: Icons.person_outline,
                      ),
                      if (savedPlaylist)
                        DesktopMenuItem(
                          value: 'remove',
                          label: 'Убрать из плейлиста',
                          icon: Icons.playlist_remove,
                        ),
                      DesktopMenuItem(
                        value: 'delete',
                        label: 'Удалить из медиатеки',
                        icon: Icons.delete_outline_rounded,
                        destructive: true,
                      ),
                    ],
                    child: const Padding(
                      padding: EdgeInsets.all(8),
                      child: Text('Действия с выбранными'),
                    ),
                  ),
                ],
              ],
            ),
            if (state.error != null)
              SelectableText(
                state.error!,
                style: TextStyle(color: theme.colorScheme.error),
              ),
          ],
        ),
      ),
    );
    // В низком окне развёрнутый плеер закрыл бы весь список под шапкой.
    final pinned =
        MediaQuery.sizeOf(context).height -
            MediaQuery.paddingOf(context).bottom >=
        480;
    return DropTarget(
      enable: !state.importing,
      onDragDone: (details) => importer.files(
        details.files.map((f) => f.path).toList(),
        chooseArtist: _chooseArtist,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (pinned) header,
          Expanded(
            child: CustomScrollView(
              controller: _scroll,
              slivers: [
                if (!pinned) SliverToBoxAdapter(child: header),
                if (online)
                  OnlineResults(
                    results: _found,
                    music: cubit,
                    library: library,
                    playlist: playlist,
                    replacing: _replacing,
                    onReplaced: () => setState(_clearSearch),
                  )
                else if (tracks.isEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        query.isEmpty
                            ? 'Здесь пока нет треков. Найдите их через поиск, нажмите «Добавить» или перетащите файлы в окно.'
                            : 'Здесь такого трека нет. Нажмите Enter, чтобы поискать в интернете.',
                      ),
                    ),
                  )
                else
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    sliver: SliverReorderableList(
                      itemCount: tracks.length,
                      // Без общей высоты резкая прокрутка строит все строки по пути.
                      prototypeItem: const ListTile(
                        dense: true,
                        leading: SizedBox(height: 48),
                        title: Text(''),
                        subtitle: Text(''),
                      ),
                      onReorderItem: (from, to) {
                        if (reorderable) {
                          cubit.reorder(
                            playlist.id,
                            from,
                            to > from ? to + 1 : to,
                          );
                        }
                      },
                      itemBuilder: (context, index) => KeyedSubtree(
                        key: ValueKey(tracks[index].id),
                        child: MusicTrackTile(
                          key:
                              tracks[index].id == library.trackID &&
                                  library.selectedID == library.playingID
                              ? _currentTrack
                              : null,
                          track: tracks[index],
                          playlist: playlist,
                          reorderable: reorderable,
                          selecting: _selecting,
                          selected: _selected.contains(tracks[index].id),
                          onSelect: (value) => _toggle(tracks, index, value),
                          index: index,
                          state: state,
                          onFindOther: () => _findOther(tracks[index]),
                        ),
                      ),
                    ),
                  ),
                SliverToBoxAdapter(
                  child: SizedBox(
                    height: 24 + MediaQuery.paddingOf(context).bottom,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class MusicTrackTile extends StatelessWidget {
  const MusicTrackTile({
    super.key,
    required this.track,
    required this.playlist,
    required this.index,
    required this.state,
    this.reorderable = true,
    this.selecting = false,
    this.selected = false,
    this.onSelect,
    this.onFindOther,
  });
  final VoidCallback? onFindOther;
  final bool reorderable, selecting, selected;
  final ValueChanged<bool>? onSelect;
  final MusicTrack track;
  final MusicPlaylist playlist;
  final int index;
  final MusicState state;
  @override
  Widget build(BuildContext context) {
    final cubit = context.read<MusicCubit>();
    final current =
        state.library.trackID == track.id &&
        state.library.playingID == playlist.id;
    final scheme = Theme.of(context).colorScheme;
    void toggle() => current && state.active
        ? cubit.pause()
        : cubit.play(trackID: track.id, playlistID: playlist.id);
    final highlighted = current || selected;
    return Material(
      color: highlighted ? scheme.primaryContainer : Colors.transparent,
      borderRadius: BorderRadius.circular(WaloneDesign.controlRadius),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        dense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 8),
        horizontalTitleGap: 12,
        textColor: highlighted ? scheme.onPrimaryContainer : null,
        iconColor: highlighted ? scheme.onPrimaryContainer : null,
        onTap: selecting ? () => onSelect?.call(!selected) : toggle,
        leading: selecting
            ? Checkbox(
                value: selected,
                onChanged: state.importing
                    ? null
                    : (v) => onSelect?.call(v ?? false),
              )
            : CoverButton(
                covers: cubit.repository.covers,
                track: track,
                active: current,
                tooltip: current && state.active
                    ? 'Пауза'
                    : 'Воспроизвести ${track.title}',
                icon: Icon(
                  current && state.active
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                ),
                onPressed: toggle,
              ),
        title: Text(
          track.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
            color: highlighted ? scheme.onPrimaryContainer : null,
            fontWeight: current ? FontWeight.w600 : null,
          ),
        ),
        subtitle: track.artists.isEmpty
            ? const Text('Исполнитель не указан')
            : Text.rich(
                TextSpan(
                  children: [
                    for (var i = 0; i < track.artists.length; i++) ...[
                      if (i > 0) const TextSpan(text: ' '),
                      WidgetSpan(
                        alignment: PlaceholderAlignment.baseline,
                        baseline: TextBaseline.alphabetic,
                        child: InkWell(
                          onTap: () =>
                              cubit.select(artistMusicID(track.artists[i])),
                          child: Text(
                            '${track.artists[i]}${i + 1 < track.artists.length ? ',' : ''}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: highlighted
                                      ? scheme.onPrimaryContainer
                                      : scheme.onSurfaceVariant,
                                ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                // Все строки списка одной высоты.
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (track.online)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ListenableBuilder(
                  listenable: Listenable.merge([
                    cubit.repository.online.cached,
                    cubit.repository.online.missing,
                  ]),
                  builder: (context, _) {
                    final online = cubit.repository.online;
                    final (
                      icon,
                      message,
                    ) = online.cached.value.contains(track.id)
                        ? (
                            Icons.cloud_done_outlined,
                            'Уже на диске: играет сразу, пока его не вытеснят другие',
                          )
                        : switch (online.missing.value[track.id]) {
                            final error? => (
                              Icons.cloud_off_outlined,
                              '${error.message}\nОчередь его пропускает. Нажмите на трек, чтобы поискать ещё раз, или выберите в меню «Найти другую запись…».',
                            ),
                            null => (
                              Icons.cloud_queue,
                              'Онлайн-трек: загрузится при запуске',
                            ),
                          };
                    return Tooltip(
                      message: message,
                      child: current && state.loading
                          ? const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Icon(
                              icon,
                              size: 16,
                              color: icon == Icons.cloud_done_outlined
                                  ? Theme.of(context).colorScheme.primary
                                  : null,
                            ),
                    );
                  },
                ),
              ),
            TrackTime(track.duration),
            if (reorderable)
              ReorderableDragStartListener(
                index: index,
                enabled: !state.importing,
                child: const Padding(
                  padding: EdgeInsets.all(8),
                  child: Icon(Icons.drag_handle),
                ),
              ),
            PopupMenuButton<String>(
              tooltip: 'Действия с треком',
              icon: const Icon(Icons.more_horiz_rounded, size: 20),
              enabled: !state.importing,
              itemBuilder: (_) => [
                if (reorderable && index > 0)
                  DesktopMenuItem(
                    value: 'up',
                    label: 'Переместить выше',
                    icon: Icons.arrow_upward_rounded,
                  ),
                if (reorderable && index + 1 < playlist.trackIDs.length)
                  DesktopMenuItem(
                    value: 'down',
                    label: 'Переместить ниже',
                    icon: Icons.arrow_downward_rounded,
                  ),
                if (track.online)
                  DesktopMenuItem(
                    value: 'download',
                    label: 'Скачать',
                    icon: Icons.download_outlined,
                  ),
                if (track.online && onFindOther != null)
                  DesktopMenuItem(
                    value: 'other',
                    label: 'Найти другую запись…',
                    icon: Icons.swap_horiz,
                  ),
                DesktopMenuItem(
                  value: 'edit',
                  label: 'Изменить трек…',
                  icon: Icons.edit_outlined,
                ),
                if (!track.online && state.library.isSavedPlaylist(playlist.id))
                  DesktopMenuItem(
                    value: 'split',
                    label: 'Разделить на треки…',
                    icon: Icons.content_cut_rounded,
                  ),
                const PopupMenuDivider(height: 9),
                if (state.library.isSavedPlaylist(playlist.id))
                  DesktopMenuItem(
                    value: 'remove',
                    label: 'Убрать из плейлиста',
                    icon: Icons.playlist_remove,
                  ),
                DesktopMenuItem(
                  value: 'delete',
                  label: 'Удалить из медиатеки',
                  icon: Icons.delete_outline_rounded,
                  destructive: true,
                ),
              ],
              onSelected: (action) async {
                switch (action) {
                  case 'other':
                    onFindOther!();
                  case 'download':
                    await context.read<ImportCubit>().downloadOnline({
                      track.id,
                    });
                  case 'edit':
                    final result =
                        await showDialog<
                          ({String title, List<String> artists})
                        >(
                          context: context,
                          builder: (_) => TrackEditDialog(
                            artists: state.library.artists,
                            track: track,
                          ),
                        );
                    if (result != null) {
                      await cubit.editTracks(
                        {track.id},
                        title: result.title,
                        artists: result.artists,
                      );
                    }
                  case 'up':
                    await cubit.reorder(playlist.id, index, index - 1);
                  case 'down':
                    await cubit.reorder(playlist.id, index, index + 2);
                  case 'remove':
                    final confirmed = await showDialog<bool>(
                      context: context,
                      builder: (_) => const ConfirmDialog(
                        title: 'Убрать трек?',
                        message: 'Трек останется в разделе «Все треки».',
                      ),
                    );
                    if (confirmed == true) {
                      await cubit.removeTrack(track.id, playlist.id);
                    }
                  case 'delete':
                    final confirmed = await showDialog<bool>(
                      context: context,
                      builder: (_) => ConfirmDialog(
                        title: 'Удалить «${track.title}» из медиатеки?',
                        message: track.online
                            ? 'Трек исчезнет из всех плейлистов. Файла у него нет, поэтому восстановить его из корзины нельзя. Удаление передастся при обмене.'
                            : 'Трек исчезнет из всех плейлистов и переместится в корзину на 30 дней. Удаление передастся при обмене. Исходный файл останется.',
                      ),
                    );
                    if (confirmed == true) {
                      await cubit.removeTracks({track.id});
                    }
                  case 'split':
                    await cubit.pause();
                    if (!context.mounted) return;
                    final importer = context.read<ImportCubit>();
                    final atmosphere = context.read<AtmosphereCubit>();
                    await showDialog<void>(
                      context: context,
                      builder: (_) => MultiBlocProvider(
                        providers: [
                          BlocProvider.value(value: cubit),
                          BlocProvider.value(value: importer),
                          BlocProvider.value(value: atmosphere),
                        ],
                        child: MusicSplitDialog(
                          track: track,
                          playlistID: playlist.id,
                        ),
                      ),
                    );
                }
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// Кнопки управления, общие для панели и плеера на всё окно.
class _MusicControls extends StatelessWidget {
  const _MusicControls({required this.state, this.compact = false});
  final MusicState state;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<MusicCubit>();
    final library = state.library;
    final track = library.track(library.trackID);
    final scheme = Theme.of(context).colorScheme;
    final previous = IconButton(
      tooltip: 'Предыдущий трек',
      onPressed: track == null ? null : cubit.previous,
      icon: const Icon(Icons.skip_previous),
    );
    final play = IconButton(
      tooltip: state.active ? 'Пауза музыки' : 'Воспроизвести музыку',
      onPressed: library.tracks.isEmpty
          ? null
          : state.active
          ? cubit.pause
          : cubit.play,
      style: IconButton.styleFrom(
        backgroundColor: compact
            ? scheme.onSurface.withValues(alpha: 0.10)
            : scheme.onSurface,
        foregroundColor: compact ? scheme.onSurface : scheme.surface,
        fixedSize: compact ? null : const Size.square(40),
      ),
      icon: Icon(
        state.active ? Icons.pause_rounded : Icons.play_arrow_rounded,
        size: compact ? 20 : 24,
      ),
    );
    final next = IconButton(
      tooltip: 'Следующий трек',
      onPressed: track == null ? null : cubit.next,
      icon: const Icon(Icons.skip_next),
    );
    final shuffle = IconButton(
      tooltip: 'Случайный порядок',
      isSelected: library.shuffle,
      onPressed: () => cubit.configure(shuffle: !library.shuffle),
      icon: const Icon(Icons.shuffle_rounded),
    );
    final repeat = IconButton(
      tooltip: switch (library.repeatMode) {
        MusicRepeat.off => 'Повтор выключен',
        MusicRepeat.playlist => 'Повтор плейлиста',
        MusicRepeat.track => 'Повтор трека',
      },
      isSelected: library.repeatMode != MusicRepeat.off,
      onPressed: () => cubit.configure(
        repeatMode: switch (library.repeatMode) {
          MusicRepeat.off => MusicRepeat.playlist,
          MusicRepeat.playlist => MusicRepeat.track,
          MusicRepeat.track => MusicRepeat.off,
        },
      ),
      icon: Icon(
        library.repeatMode == MusicRepeat.track
            ? Icons.repeat_one_rounded
            : Icons.repeat_rounded,
      ),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [shuffle, previous, play, next, repeat],
    );
  }
}

/// Перемотка со временем: слева прошло, справа длительность.
class _MusicSeek extends StatelessWidget {
  const _MusicSeek({required this.track});
  final MusicTrack? track;

  @override
  Widget build(BuildContext context) {
    final track = this.track;
    return Row(
      children: [
        _MusicPosition(
          builder: (context, position) =>
              TrackTime(track == null ? 0 : position),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _MusicPosition(
            builder: (context, position) => GainSlider(
              value: track == null ? 0 : position,
              max: track?.duration ?? 1,
              label: 'Позиция',
              live: false,
              compact: true,
              showValue: false,
              onChanged: track == null || track.duration <= 0
                  ? null
                  : context.read<MusicCubit>().seek,
            ),
          ),
        ),
        const SizedBox(width: 8),
        TrackTime(track?.duration ?? 0),
      ],
    );
  }
}

/// Перемотка, кнопки и громкость для плеера на всё окно.
class MusicTransport extends StatelessWidget {
  const MusicTransport({super.key});

  @override
  Widget build(BuildContext context) => BlocBuilder<MusicCubit, MusicState>(
    buildWhen: _musicContentChanged,
    builder: (context, state) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _MusicSeek(track: state.library.track(state.library.trackID)),
        const SizedBox(height: 8),
        _MusicControls(state: state),
        const SizedBox(height: 8),
        SizedBox(
          width: 220,
          child: Row(
            children: [
              const Icon(Icons.volume_down_rounded, size: 16),
              const SizedBox(width: 4),
              Expanded(
                child: GainSlider(
                  value: state.library.volume,
                  label: 'Громкость музыки',
                  compact: true,
                  showValue: false,
                  onChanged: (value) =>
                      context.read<MusicCubit>().configure(volume: value),
                ),
              ),
              const SizedBox(width: 4),
              const Icon(Icons.volume_up_rounded, size: 16),
            ],
          ),
        ),
      ],
    ),
  );
}

class MusicPlayerBar extends StatelessWidget {
  const MusicPlayerBar({super.key, this.compact = false, this.onOpenLibrary});
  final bool compact;
  final VoidCallback? onOpenLibrary;
  @override
  Widget build(BuildContext context) => BlocBuilder<MusicCubit, MusicState>(
    buildWhen: _musicContentChanged,
    builder: (context, state) {
      final cubit = context.read<MusicCubit>();
      final library = state.library;
      final track = library.track(library.trackID);
      if (library.tracks.isEmpty && !compact) return const SizedBox.shrink();
      final scheme = Theme.of(context).colorScheme;
      final controls = _MusicControls(state: state, compact: compact);
      final title = _trackName(context, track);
      final volume = SizedBox(
        height: 28,
        child: Row(
          children: [
            Icon(
              Icons.volume_down_rounded,
              size: 12,
              color: scheme.onSurfaceVariant,
            ),
            Expanded(
              child: GainSlider(
                value: library.volume,
                label: 'Громкость музыки',
                compact: true,
                showValue: false,
                onChanged: (value) => cubit.configure(volume: value),
              ),
            ),
          ],
        ),
      );
      if (compact) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Tooltip(
                    message: track == null ? '' : 'Открыть плеер на всё окно',
                    child: InkWell(
                      onTap: track == null
                          ? null
                          : () => NowPlaying.open(context),
                      borderRadius: BorderRadius.circular(5),
                      child: TrackCover(
                        covers: cubit.repository.covers,
                        track: track,
                        size: 36,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Tooltip(
                      message: track?.title ?? 'Выберите трек в медиатеке',
                      child: TextButton(
                        style: TextButton.styleFrom(
                          foregroundColor: Theme.of(context)
                              .colorScheme
                              .onSurfaceVariant,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          minimumSize: const Size(0, 30),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          alignment: Alignment.centerLeft,
                        ),
                        onPressed:
                            onOpenLibrary ??
                            (track == null
                                ? null
                                : () => showDialog<void>(
                                    context: context,
                                    builder: (_) => WaloneDialog(
                                      title: const Text('Текущий трек'),
                                      content: SelectableText(track.title),
                                      actions: [
                                        FilledButton(
                                          onPressed: () =>
                                              Navigator.pop(context),
                                          child: const Text('Закрыть'),
                                        ),
                                      ],
                                    ),
                                  )),
                        child: title,
                      ),
                    ),
                  ),
                ],
              ),
              _MusicPosition(
                builder: (context, position) => GainSlider(
                  value: track == null ? 0 : position,
                  max: track?.duration ?? 1,
                  label: 'Позиция',
                  live: false,
                  compact: true,
                  showValue: false,
                  onChanged: track == null || track.duration <= 0
                      ? null
                      : cubit.seek,
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  _MusicPosition(
                    builder: (context, position) => Text(
                      timeLabel(track == null ? 0 : position),
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                  ),
                  Text(
                    timeLabel(track?.duration ?? 0),
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              IconButtonTheme(
                data: IconButtonThemeData(
                  style:
                      IconButton.styleFrom(
                        iconSize: 16,
                        foregroundColor: Theme.of(context)
                            .colorScheme
                            .onSurfaceVariant,
                        minimumSize: const Size(30, 30),
                        maximumSize: const Size(30, 30),
                        padding: EdgeInsets.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ).copyWith(
                        foregroundColor: WidgetStateProperty.resolveWith((
                          states,
                        ) {
                          final scheme = Theme.of(context).colorScheme;
                          if (states.contains(WidgetState.disabled)) {
                            return scheme.onSurface.withValues(alpha: 0.3);
                          }
                          return states.contains(WidgetState.selected)
                              ? scheme.primary
                              : scheme.onSurfaceVariant;
                        }),
                      ),
                ),
                child: FittedBox(fit: BoxFit.scaleDown, child: controls),
              ),
              volume,
            ],
          ),
        );
      }
      final open = track == null ? null : () => NowPlaying.open(context);
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Row(
          children: [
            Tooltip(
              message: open == null ? '' : 'Открыть плеер на всё окно',
              child: InkWell(
                onTap: open,
                borderRadius: BorderRadius.circular(8),
                child: TrackCover(
                  covers: cubit.repository.covers,
                  track: track,
                  size: 72,
                ),
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: InkWell(
                          onTap: onOpenLibrary,
                          borderRadius: BorderRadius.circular(
                            WaloneDesign.controlRadius,
                          ),
                          child: _trackName(context, track),
                        ),
                      ),
                      const SizedBox(width: 8),
                      controls,
                    ],
                  ),
                  const SizedBox(height: 4),
                  _MusicSeek(track: track),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );

  Widget _trackName(BuildContext context, MusicTrack? track) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          track?.title ?? 'Выберите трек в медиатеке',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: compact
              ? const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)
              : theme.textTheme.titleMedium,
        ),
        if (track != null && track.artists.isNotEmpty)
          Text(
            track.artist,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              fontSize: compact ? 11 : null,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }
}

// Тики позиции не меняют медиатеку, кнопки и оформление плеера.
bool _musicContentChanged(MusicState previous, MusicState next) =>
    previous.library != next.library ||
    previous.playing != next.playing ||
    previous.loading != next.loading ||
    previous.importing != next.importing ||
    previous.error != next.error;

class _MusicPosition extends StatelessWidget {
  const _MusicPosition({required this.builder});
  final Widget Function(BuildContext, double) builder;

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: BlocSelector<MusicCubit, MusicState, double>(
      selector: (state) => state.position,
      builder: builder,
    ),
  );
}
