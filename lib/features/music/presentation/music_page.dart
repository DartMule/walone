import 'dart:async';
import 'dart:math';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/widgets.dart';
import '../../atmosphere/presentation/atmosphere_cubit.dart';
import '../domain/import.dart';
import '../domain/music.dart';
import 'import_cubit.dart';
import 'offline_bar.dart';
import 'music_cubit.dart';
import 'music_dialogs.dart';
import 'now_playing.dart';
import 'online_results.dart';
import 'player_view.dart' show LikeButton;
import 'track_cover.dart';
import 'wave.dart';
import 'wave_controls.dart';
import '../../timer/presentation/sleep_timer_button.dart';
import 'playlist_exchange.dart';
import 'playlist_picker.dart';
import 'playlist_shelf.dart';

const _archiveType = XTypeGroup(
  label: 'Архив медиатеки Walone',
  extensions: ['zip'],
);

String _summary(List<MusicTrack> tracks) {
  final minutes = (tracks.fold(0.0, (sum, t) => sum + t.duration) / 60).round();
  final time = minutes < 60
      ? '$minutes мин'
      : '${minutes ~/ 60} ч ${minutes % 60} мин';
  return tracks.isEmpty ? trackCount(0) : '${trackCount(tracks.length)}, $time';
}

enum _Tab { tracks, playlists, artists }

class MusicPage extends StatefulWidget {
  const MusicPage({super.key, this.search});

  /// Поиск в интернете по сервисам; без него работает [ImportCubit.search].
  final Map<String, Future<List<MusicTrack>>> Function(String)? search;

  @override
  State<MusicPage> createState() => MusicPageState();
}

class MusicPageState extends State<MusicPage> {
  final _scroll = ScrollController();
  final _currentTrack = GlobalKey();
  final _list = GlobalKey();
  List<MusicTrack> _shown = const [];
  // Сохраняет фокус поиска, когда шапка закрепляется или открепляется.
  final _header = GlobalKey();
  int _revealRequest = 0;
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  Map<String, Future<List<MusicTrack>>>? _found;
  bool _allMatches = false;
  final _selected = <String>{};
  String _query = '';
  MusicTrack? _replacing;
  bool _selecting = false;

  /// Открытая витрина или null, когда на экране треки.
  _Tab? _shelf;
  double _shelfOffset = 0;
  String? _selectionView;
  int? _anchor;

  late final _online = context.read<MusicCubit>().repository.online;
  late final _availability = Listenable.merge([
    _online.offline,
    _online.cached,
  ]);

  @override
  void initState() {
    super.initState();
    _availability.addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _toggle(List<MusicTrack> tracks, int index, bool value) => setState(() {
    _selecting = true;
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

  void findOther(MusicTrack track) {
    _shelf = null;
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
    final found = (widget.search ?? context.read<ImportCubit>().search)(query);
    for (final results in found.values) {
      results.ignore();
    }
    setState(() {
      _found = found;
      _allMatches = false;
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
    // Песен волны в списках нет.
    if (MusicWave.playing(library)) return;
    if (library.selectedID != library.playingID) {
      await cubit.select(library.playingID!);
    }
    if (mounted) {
      setState(() {
        _shelf = null;
        _clearSearch();
      });
    }
    var jumped = false;
    void reveal(Duration _) {
      if (!mounted || request != _revealRequest || !_scroll.hasClients) return;
      if (cubit.state.library.trackID != library.trackID ||
          cubit.state.library.selectedID != library.playingID) {
        return;
      }
      final target = _currentTrack.currentContext;
      if (target != null) {
        Scrollable.ensureVisible(
          target,
          alignment: 0.1,
          duration: Duration(milliseconds: jumped ? 0 : 250),
        );
        return;
      }
      // Строки одной высоты: место трека известно без построения остальных.
      final list = _list.currentContext?.findRenderObject();
      final index = _shown.indexWhere((t) => t.id == library.trackID);
      if (jumped || index < 0 || list is! RenderSliver) return;
      jumped = true;
      final position = _scroll.position;
      final top =
          list.constraints.precedingScrollExtent +
          list.geometry!.scrollExtent / _shown.length * index -
          position.viewportDimension * 0.1;
      _scroll.jumpTo(top.clamp(0.0, position.maxScrollExtent));
      WidgetsBinding.instance.addPostFrameCallback(reveal);
      WidgetsBinding.instance.scheduleFrame();
    }

    if (!mounted || request != _revealRequest) return;
    WidgetsBinding.instance.addPostFrameCallback(reveal);
    WidgetsBinding.instance.scheduleFrame();
  }

  @override
  void dispose() {
    _availability.removeListener(_changed);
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
        if (_shelf != null) _show(null);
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

  /// Переход к витрине или, с null, к трекам выбранного плейлиста.
  void _show(_Tab? shelf, {double offset = 0}) {
    setState(() {
      _shelf = shelf;
      _selecting = false;
      _selected.clear();
      _clearSearch();
    });
    // Закрытый плейлист больше не виден: добавлять в него с витрины нельзя.
    if (shelf != null) context.read<MusicCubit>().select(allMusicID);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) _scroll.jumpTo(offset);
    });
  }

  void _open(String id) {
    _shelfOffset = _scroll.hasClients ? _scroll.offset : 0;
    _show(null);
    context.read<MusicCubit>().select(id);
  }

  void _listen(MusicState state, MusicPlaylist playlist) {
    final cubit = context.read<MusicCubit>();
    if (state.library.playingID == playlist.id) {
      state.active ? cubit.pause() : cubit.play();
      return;
    }
    final tracks = cubit.visible(state.library.tracksIn(playlist.id));
    cubit.play(
      playlistID: playlist.id,
      trackID:
          tracks[state.library.shuffle ? Random().nextInt(tracks.length) : 0]
              .id,
    );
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
      case 'merge':
        final pairs = await cubit.findDuplicates();
        if (!mounted) return;
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (_) => DuplicatesDialog(pairs: pairs),
        );
        if (confirmed == true) await cubit.mergeDuplicates(pairs);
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
        if (confirmed == true) {
          await cubit.deletePlaylist(playlist.id);
          if (mounted) _show(_Tab.playlists);
        }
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
      _syncSelection(state.library);
      return Scaffold(
        backgroundColor: Colors.transparent,
        body: storageError == null
            ? SafeArea(bottom: false, child: _body(context, state))
            : SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: SelectableText(storageError),
              ),
      );
    },
  );

  /// Выбранный список сменился: меню и страница строятся уже для него.
  void _syncSelection(MusicLibrary library) {
    final id = _selectedPlaylist(library).id;
    if (_selectionView == id) return;
    _selectionView = id;
    // «Все треки» выбирает сама витрина, она остаётся открытой.
    if (_shelf != null && id == allMusicID) return;
    _shelf = null;
    _replacing = null;
    _query = '';
    _found = null;
    // Поле перестраивается вместе со страницей, очистка идёт после кадра.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _query.isEmpty) _search.clear();
    });
    _selecting = false;
    _selected.clear();
    _anchor = null;
  }

  List<Widget> _actions(MusicState state) {
    final library = state.library;
    final playlist = _selectedPlaylist(library);
    // На витрине действия с одним плейлистом относились бы к невидимому.
    final savedPlaylist =
        _shelf == null && library.isSavedPlaylist(playlist.id);
    final artistView = _shelf == null ? _artistOf(library, playlist) : null;
    return [
      Builder(
        builder: (context) => FilledButton.icon(
          onPressed: () => _addMenu(context, state.importing),
          icon: const Icon(Icons.add),
          label: const Text('Добавить'),
        ),
      ),
      const SizedBox(width: 4),
      OfflineButton(music: context.read<MusicCubit>()),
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
            value: 'merge',
            label: 'Объединить дубли…',
            icon: Icons.merge_rounded,
            enabled: library.tracks.length > 1,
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

  Widget _section(String text) => SliverPadding(
    padding: const EdgeInsets.fromLTRB(WaloneDesign.pagePadding, 8, 16, 4),
    sliver: SliverToBoxAdapter(
      child: Text(text, style: Theme.of(context).textTheme.titleSmall),
    ),
  );

  Widget _empty(MusicState state, _Tab opened) => Padding(
    padding: const EdgeInsets.all(24),
    child: Column(
      children: [
        Text(
          opened == _Tab.tracks
              ? 'Здесь появится ваша музыка. Найдите песню, перенесите плейлист по ссылке или перетащите файлы в окно.'
              : 'Здесь пока нет треков.',
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              onPressed: _searchFocus.requestFocus,
              icon: const Icon(Icons.search),
              label: const Text('Найти песню'),
            ),
            Builder(
              builder: (context) => OutlinedButton.icon(
                onPressed: () => _addMenu(context, state.importing),
                icon: const Icon(Icons.add),
                label: const Text('Плейлист или файлы'),
              ),
            ),
          ],
        ),
      ],
    ),
  );

  Widget _selectionBar(
    MusicState state,
    List<MusicTrack> tracks, {
    required bool savedPlaylist,
  }) {
    final library = state.library;
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text('Выбрано: ${_selected.length}'),
        TextButton(
          onPressed: () =>
              setState(() => _selected.addAll(tracks.map((t) => t.id))),
          child: const Text('Выделить все'),
        ),
        PopupMenuButton<String>(
          tooltip: 'Действия с выбранными',
          enabled: _selected.isNotEmpty && !state.importing,
          onSelected: (action) => _batch(action, library),
          itemBuilder: (_) => [
            if (library.tracks.any((t) => t.online && _selected.contains(t.id)))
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
        TextButton.icon(
          onPressed: () => setState(() {
            _selecting = false;
            _selected.clear();
            _anchor = null;
          }),
          icon: const Icon(Icons.close),
          label: const Text('Закончить выделение'),
        ),
      ],
    );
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
    final opened = playlist.id == allMusicID
        ? _Tab.tracks
        : savedPlaylist
        ? _Tab.playlists
        : _Tab.artists;
    // Скрытое не остаётся отмеченным: иначе попало бы под удаление.
    _selected.retainAll(cubit.visible(library.tracks).map((t) => t.id));
    final query = _query.trim().toLowerCase();
    final whole = library.tracksIn(playlist.id);
    final offline = cubit.offline.value;
    final all = cubit.visible(whole);
    // При вводе видны только результаты: своё, ниже интернет.
    final searching = _shelf == null && query.isNotEmpty;
    final matches = query.isEmpty
        ? all
        : all
              .where(
                (t) => '${t.title} ${t.artist}'.toLowerCase().contains(query),
              )
              .toList();
    final online = _found != null;
    // Длинный список своих треков увёл бы выдачу из интернета за экран.
    final tracks = _replacing != null
        ? const <MusicTrack>[]
        : online && !_allMatches
        ? matches.take(5).toList()
        : matches;
    _shown = tracks;
    // Номера строк сокращённого списка не совпадают с местами в плейлисте.
    final reorderable =
        savedPlaylist && query.isEmpty && !_selecting && !offline;
    final here = library.playingID == playlist.id && state.active;
    final listen = OutlinedButton.icon(
      onPressed: all.isEmpty ? null : () => _listen(state, playlist),
      icon: Icon(
        here ? Icons.pause_rounded : Icons.play_arrow_rounded,
        size: 18,
      ),
      label: Text(here ? 'Пауза' : 'Слушать'),
    );
    final title = Row(
      children: [
        IconButton(
          tooltip: opened == _Tab.artists ? 'Все исполнители' : 'Все плейлисты',
          onPressed: () => _show(opened, offset: _shelfOffset),
          icon: const Icon(Icons.arrow_back_rounded),
        ),
        const SizedBox(width: 8),
        PlaylistCover(
          covers: cubit.repository.covers,
          tracks: all,
          size: 64,
          artist: opened == _Tab.artists,
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                playlist.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleLarge,
              ),
              const SizedBox(height: 4),
              Text(
                _summary(all),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: muted,
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        if (!offline && whole.any((t) => t.online))
          IconButton(
            tooltip:
                'Скачать всё: ${trackCount(whole.where((t) => t.online).length)}',
            onPressed: state.importing
                ? null
                : () => importer.downloadOnline({for (final t in whole) t.id}),
            icon: const Icon(Icons.download_outlined),
          ),
        listen,
      ],
    );
    final tabs = SegmentedButton<_Tab>(
      showSelectedIcon: false,
      // Повторное нажатие на вкладку возвращает из плейлиста к витрине.
      emptySelectionAllowed: true,
      segments: const [
        ButtonSegment(value: _Tab.tracks, label: Text('Треки')),
        ButtonSegment(value: _Tab.playlists, label: Text('Плейлисты')),
        ButtonSegment(value: _Tab.artists, label: Text('Исполнители')),
      ],
      selected: {_shelf ?? opened},
      onSelectionChanged: (value) {
        final tab = value.firstOrNull ?? _shelf ?? opened;
        if (tab == _Tab.tracks) {
          _show(null);
          cubit.select(allMusicID);
        } else {
          _show(tab);
        }
      },
    );
    final search = TextField(
      controller: _search,
      focusNode: _searchFocus,
      textInputAction: TextInputAction.search,
      style: theme.textTheme.bodyMedium,
      decoration: InputDecoration(
        hintText: switch (_shelf) {
          _Tab.playlists => 'Найти плейлист',
          _Tab.artists => 'Найти исполнителя',
          _Tab.tracks || null =>
            opened == _Tab.tracks
                ? 'Найти в медиатеке и в интернете'
                : 'Найти здесь и в интернете',
        },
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
      onSubmitted: (_) {
        if (_shelf == null) _searchOnline();
      },
    );
    final header = KeyedSubtree(
      key: _header,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          WaloneDesign.pagePadding,
          16,
          WaloneDesign.pagePadding,
          8,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: search),
                const SizedBox(width: 12),
                ..._actions(state),
              ],
            ),
            const SizedBox(height: 12),
            if (_replacing case final old?)
              Text(
                'Выберите запись вместо «${old.title}». Она займёт его место во всех плейлистах.',
                style: muted,
              )
            else if (_selecting)
              _selectionBar(state, tracks, savedPlaylist: savedPlaylist)
            else if (!searching) ...[
              Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  tabs,
                  if (_shelf == null && opened == _Tab.tracks) ...[
                    if (all.isNotEmpty) listen,
                    // В узком окне подпись заняла бы отдельную строку.
                    if (MediaQuery.sizeOf(context).width >= 640)
                      Text(_summary(all), style: muted),
                  ],
                ],
              ),
              if (_shelf == null && opened != _Tab.tracks) ...[
                const SizedBox(height: 12),
                title,
              ],
            ],
            OfflineBar(music: cubit, shown: all.length, total: whole.length),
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
                // Уходит вместе со списком: шапка остаётся низкой.
                if (_shelf == null &&
                    query.isEmpty &&
                    opened == _Tab.tracks &&
                    all.isNotEmpty &&
                    !offline &&
                    !_selecting)
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(
                      WaloneDesign.pagePadding,
                      0,
                      WaloneDesign.pagePadding,
                      12,
                    ),
                    sliver: SliverToBoxAdapter(child: WaveCard(music: cubit)),
                  ),
                if (searching && _replacing == null)
                  _section(
                    '${opened == _Tab.tracks ? 'В медиатеке' : 'Здесь'}: ${matches.length}',
                  ),
                if (_shelf case final shelf?)
                  PlaylistShelf(
                    music: cubit,
                    state: state,
                    artists: shelf == _Tab.artists,
                    query: query,
                    onOpen: _open,
                  )
                else if (all.isEmpty && whole.isNotEmpty && !searching)
                  const SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        'Здесь пока ничего не скачано.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                else if (all.isEmpty && !searching)
                  SliverToBoxAdapter(child: _empty(state, opened))
                else
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    sliver: SliverReorderableList(
                      key: _list,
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
                          onFindOther: () => findOther(tracks[index]),
                        ),
                      ),
                    ),
                  ),
                if (_replacing == null && tracks.length < matches.length)
                  SliverToBoxAdapter(
                    child: Center(
                      child: TextButton(
                        onPressed: () => setState(() => _allMatches = true),
                        child: Text('Показать все: ${matches.length}'),
                      ),
                    ),
                  ),
                if (searching) ...[
                  _section('В интернете'),
                  if (_found case final found?) ...[
                    OnlineResults(
                      results: found,
                      music: cubit,
                      library: library,
                      playlist: playlist,
                      replacing: _replacing,
                      onReplaced: () => setState(_clearSearch),
                    ),
                  ] else
                    SliverPadding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      sliver: SliverToBoxAdapter(
                        child: ListTile(
                          leading: const Icon(Icons.travel_explore),
                          title: Text('Искать «${_query.trim()}» в интернете'),
                          trailing: const Text('Enter'),
                          onTap: _searchOnline,
                        ),
                      ),
                    ),
                ],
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
        // Cmd, Ctrl и Shift начинают выделение, как в Finder и Проводнике.
        onTap: () {
          final keys = HardwareKeyboard.instance;
          if (onSelect case final select?
              when selecting ||
                  !state.importing &&
                      (keys.isMetaPressed ||
                          keys.isControlPressed ||
                          keys.isShiftPressed)) {
            select(!selected);
          } else {
            toggle();
          }
        },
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
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: TrackBadge(
                track: track,
                repository: cubit.repository,
                loading: current && state.loading,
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
            TrackMenuButton(
              track: track,
              playlist: playlist,
              index: index,
              state: state,
              reorderable: reorderable,
              onSelect: selecting ? null : onSelect,
              onFindOther: onFindOther,
            ),
          ],
        ),
      ),
    );
  }
}

/// Кнопки управления, общие для панели и плеера на всё окно.
class _MusicControls extends StatelessWidget {
  const _MusicControls({
    required this.state,
    this.compact = false,
    this.brief = false,
  });
  final MusicState state;

  /// Без порядка и повтора: в узком окне они есть в большом плеере.
  final bool brief;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<MusicCubit>();
    final library = state.library;
    final track = library.queued(library.trackID);
    final previous = IconButton(
      tooltip: 'Предыдущий трек',
      onPressed: track == null ? null : cubit.previous,
      icon: const Icon(Icons.skip_previous),
    );
    final play = PlayKey(
      size: compact ? 36 : 44,
      playing: state.active,
      loading: state.loading,
      tooltip: state.active ? 'Пауза музыки' : 'Воспроизвести музыку',
      onPressed: library.tracks.isEmpty
          ? null
          : state.active
          ? cubit.pause
          : cubit.play,
    );
    final next = IconButton(
      tooltip: 'Следующий трек',
      onPressed: track == null ? null : cubit.next,
      icon: const Icon(Icons.skip_next),
    );
    final shuffle = MusicWave.playing(library)
        ? WaveLike(music: cubit, library: library)
        : IconButton(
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
      onPressed: () => cubit.configure(repeatMode: library.repeatMode.next),
      icon: Icon(
        library.repeatMode == MusicRepeat.track
            ? Icons.repeat_one_rounded
            : Icons.repeat_rounded,
      ),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [if (!brief) shuffle, previous, play, next, if (!brief) repeat],
    );
  }
}

/// «•••» у трека: одно меню для строки списка и большого плеера.
class TrackMenuButton extends StatefulWidget {
  const TrackMenuButton({
    super.key,
    required this.track,
    required this.playlist,
    required this.state,
    this.index = -1,
    this.reorderable = false,
    this.onSelect,
    this.onFindOther,
  });
  final MusicTrack track;
  final MusicPlaylist playlist;
  final MusicState state;

  /// Место в открытом списке; нужно только для перестановки.
  final int index;
  final bool reorderable;
  final ValueChanged<bool>? onSelect;
  final VoidCallback? onFindOther;

  @override
  State<TrackMenuButton> createState() => _TrackMenuButtonState();

  List<PopupMenuEntry<String>> _items() => [
    if (onSelect != null)
      DesktopMenuItem(
        value: 'select',
        label: 'Выбрать несколько',
        icon: Icons.checklist,
      ),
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
      value: 'playlists',
      label: 'Добавить в плейлист…',
      icon: Icons.playlist_add,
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
  ];

  Future<void> _act(BuildContext context, String action) async {
    final cubit = context.read<MusicCubit>();
    switch (action) {
      case 'playlists':
        // Строка исчезает, если снять отметку открытого плейлиста.
        final host = Navigator.of(context).context;
        final create = await showDialog<bool>(
          context: context,
          builder: (context) => WaloneDialog(
            title: const Text('Добавить в плейлист'),
            content: SizedBox(
              width: 440,
              child: SingleChildScrollView(
                child: PlaylistPicker(
                  music: cubit,
                  track: track,
                  onCreate: () => Navigator.pop(context, true),
                ),
              ),
            ),
            actions: [
              FilledButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Готово'),
              ),
            ],
          ),
        );
        if (create != true || !host.mounted) return;
        final name = await showDialog<String>(
          context: host,
          builder: (_) => const NameDialog(title: 'Новый плейлист'),
        );
        if (name != null) {
          await cubit.createPlaylistWith(track.id, name);
        }
      case 'other':
        onFindOther!();
      case 'download':
        await context.read<ImportCubit>().downloadOnline({track.id});
      case 'edit':
        final result = await showDialog<({String title, List<String> artists})>(
          context: context,
          builder: (_) =>
              TrackEditDialog(artists: state.library.artists, track: track),
        );
        if (result != null) {
          await cubit.editTracks(
            {track.id},
            title: result.title,
            artists: result.artists,
          );
        }
      case 'select':
        onSelect?.call(true);
      case 'up' || 'down':
        // Пока меню было открыто, порядок мог измениться.
        final from =
            cubit.repository.library
                .playlist(playlist.id)
                ?.trackIDs
                .indexOf(track.id) ??
            -1;
        await cubit.reorder(
          playlist.id,
          from,
          action == 'up' ? from - 1 : from + 2,
        );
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
            child: MusicSplitDialog(track: track, playlistID: playlist.id),
          ),
        );
    }
  }
}

class _TrackMenuButtonState extends State<TrackMenuButton> {
  /// Меню действует на песню, для которой его открыли: в плеере за это время
  /// могла начаться следующая.
  late TrackMenuButton _opened;

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
    tooltip: 'Действия с треком',
    icon: const Icon(Icons.more_horiz_rounded, size: 20),
    enabled: !widget.state.importing,
    itemBuilder: (_) {
      _opened = widget;
      return _opened._items();
    },
    onSelected: (action) => _opened._act(context, action),
  );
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

class MusicPlayerBar extends StatelessWidget {
  const MusicPlayerBar({
    super.key,
    this.compact = false,
    this.onOpenLibrary,
    this.onFindOther,
    this.trailing,
  });

  /// Кнопка громкостей у нижнего края окна.
  final Widget? trailing;
  final bool compact;
  final VoidCallback? onOpenLibrary;

  /// Искать в «Музыке» другую запись трека, открытого в большом плеере.
  final ValueChanged<MusicTrack>? onFindOther;

  void _openPlayer(BuildContext context, {bool queue = false}) =>
      NowPlaying.open(
        context,
        queue: queue,
        menu: (track) => BlocBuilder<MusicCubit, MusicState>(
          buildWhen: _musicContentChanged,
          builder: (context, state) {
            final library = state.library;
            return TrackMenuButton(
              track: library.track(track.id) ?? track,
              playlist:
                  library.playlist(library.playingID) ??
                  library.playlist(allMusicID)!,
              state: state,
              onFindOther: onFindOther == null
                  ? null
                  : () {
                      Navigator.pop(context);
                      onFindOther!(track);
                    },
            );
          },
        ),
      );
  @override
  Widget build(BuildContext context) => BlocBuilder<MusicCubit, MusicState>(
    buildWhen: _musicContentChanged,
    builder: (context, state) {
      final cubit = context.read<MusicCubit>();
      final library = state.library;
      final track = library.queued(library.trackID);
      // Без треков плеер нужен только ради кнопки громкостей.
      if (library.tracks.isEmpty && !compact && trailing == null) {
        return const SizedBox.shrink();
      }
      final controls = _MusicControls(state: state, compact: compact);
      final title = _trackName(context, track);
      if (compact) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  _openCover(context, track, 36),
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
                  style: Theme.of(context).iconButtonTheme.style?.copyWith(
                    iconSize: const WidgetStatePropertyAll(16),
                    minimumSize: const WidgetStatePropertyAll(Size(30, 30)),
                    maximumSize: const WidgetStatePropertyAll(Size(30, 30)),
                    padding: const WidgetStatePropertyAll(EdgeInsets.zero),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
                child: FittedBox(fit: BoxFit.scaleDown, child: controls),
              ),
            ],
          ),
        );
      }
      final scheme = Theme.of(context).colorScheme;
      final name = Row(
        children: [
          _openCover(context, track, 52),
          const SizedBox(width: 12),
          Expanded(
            child: InkWell(
              onTap: onOpenLibrary,
              borderRadius: BorderRadius.circular(WaloneDesign.controlRadius),
              child: title,
            ),
          ),
        ],
      );
      // У песни волны своё сердечко стоит на месте «Перемешать».
      final like = track == null || MusicWave.playing(library)
          ? null
          : LikeButton(library: library, track: track);
      Widget end({required bool volume, required bool queue}) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (queue)
            IconButton(
              tooltip: 'Очередь',
              onPressed: track == null
                  ? null
                  : () => _openPlayer(context, queue: true),
              icon: const Icon(Icons.queue_music_rounded),
            ),
          ?trailing,
          const SleepTimerButton(russian: true),
          if (volume) ...[
            const SizedBox(width: 8),
            const Icon(Icons.volume_up_rounded, size: 18),
            const SizedBox(width: 4),
            SizedBox(
              width: 104,
              child: GainSlider(
                value: library.volume,
                label: 'Громкость музыки',
                compact: true,
                showValue: false,
                onChanged: (value) => cubit.configure(volume: value),
              ),
            ),
          ],
        ],
      );
      return Material(
        color: scheme.surface,
        shape: Border(
          top: BorderSide(color: scheme.outlineVariant, width: 0.5),
        ),
        child: LayoutBuilder(
          builder: (context, box) {
            if (box.maxWidth >= 960) {
              return Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                child: Row(
                  children: [
                    SizedBox(
                      width: box.maxWidth >= 1200 ? 250 : 200,
                      child: name,
                    ),
                    ?like,
                    const SizedBox(width: 16),
                    controls,
                    const SizedBox(width: 16),
                    Expanded(child: _MusicSeek(track: track)),
                    const SizedBox(width: 16),
                    end(volume: box.maxWidth >= 1100, queue: true),
                  ],
                ),
              );
            }
            // Узкое окно: перемотка тонкой линией над единственной строкой.
            final roomy = box.maxWidth >= 640;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: 16,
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
                          : cubit.seek,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                  child: Row(
                    children: [
                      Expanded(child: name),
                      if (roomy) ...[
                        _MusicPosition(
                          builder: (context, position) =>
                              TrackTime(track == null ? 0 : position),
                        ),
                        const Text(' / '),
                        TrackTime(track?.duration ?? 0),
                        const SizedBox(width: 8),
                        ?like,
                      ],
                      const SizedBox(width: 8),
                      if (roomy)
                        controls
                      else
                        _MusicControls(state: state, brief: true),
                      const SizedBox(width: 8),
                      end(volume: false, queue: roomy),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      );
    },
  );

  Widget _openCover(BuildContext context, MusicTrack? track, double size) {
    final cover = TrackCover(
      covers: context.read<MusicCubit>().repository.covers,
      track: track,
      size: size,
    );
    if (track == null) return cover;
    return Tooltip(
      message: 'Открыть плеер на всё окно',
      child: Semantics(
        button: true,
        child: InkWell(
          onTap: () => _openPlayer(context),
          borderRadius: BorderRadius.circular(8),
          child: cover,
        ),
      ),
    );
  }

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
