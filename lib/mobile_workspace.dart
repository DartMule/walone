import 'dart:async';
import 'dart:io';

import 'package:audio_session/audio_session.dart' show AVAudioSession;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show Factory;
import 'package:flutter/gestures.dart' show EagerGestureRecognizer;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show StandardMessageCodec;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:path/path.dart' as p;

import 'core/design_system.dart';
import 'features/atmosphere/domain/atmosphere.dart';
import 'features/atmosphere/presentation/atmosphere_cubit.dart';
import 'features/music/data/mobile_sources.dart';
import 'features/music/data/shared_audio.dart';
import 'features/music/domain/music.dart';
import 'features/profile/presentation/profile_page.dart';
import 'features/music/presentation/music_cubit.dart';
import 'features/music/presentation/online_results.dart';
import 'features/music/presentation/online_sources.dart';
import 'features/music/presentation/playlist_exchange.dart';
import 'features/music/presentation/playlist_shelf.dart';
import 'features/music/presentation/track_cover.dart';
import 'features/statistics/domain/activity.dart';
import 'features/statistics/presentation/statistics_cubit.dart';
import 'features/timer/presentation/android_timer_controls.dart';
import 'features/timer/presentation/sleep_timer_button.dart';
import 'features/timer/presentation/focus_widget_data.dart';
import 'features/timer/presentation/sleep_timer_cubit.dart';
import 'features/timer/presentation/timer_cubit.dart';

import 'playback_session.dart';
import 'widget_favorites.dart';

part 'mobile_player.dart';
part 'mobile_share.dart';

extension on BuildContext {
  bool get russian => Localizations.localeOf(this).languageCode == 'ru';
  String text(String ru, String en) => russian ? ru : en;
}

class MobileWorkspace extends StatefulWidget {
  const MobileWorkspace({super.key});
  @override
  State<MobileWorkspace> createState() => _MobileWorkspaceState();
}

class _MobileWorkspaceState extends State<MobileWorkspace> {
  int index = 0;
  void select(int value) => setState(() => index = value);

  @override
  Widget build(BuildContext context) {
    final tabs = [
      (Icons.home_outlined, context.text('Дом', 'Home')),
      (Icons.library_music_outlined, context.text('Музыка', 'Music')),
      (Icons.graphic_eq, context.text('Звуки', 'Sounds')),
      (Icons.timer_outlined, context.text('Таймер', 'Timer')),
    ];
    final wide = MediaQuery.sizeOf(context).width >= 720;
    final showOutput = Platform.isIOS && index == 2;
    final title = index == 0 ? 'Walone' : tabs[index].$2;
    final scaffold = Scaffold(
      appBar: AppBar(
        title: showOutput ? _OutputTitle(title) : Text(title),
        actions: [
          if (showOutput) const _AirPlayButton(),
          SleepTimerButton(russian: context.russian),
          ProfileButton(russian: context.russian),
        ],
      ),
      body: SafeArea(
        child: Row(
          children: [
            if (wide)
              NavigationRail(
                selectedIndex: index,
                onDestinationSelected: select,
                labelType: NavigationRailLabelType.all,
                destinations: [
                  for (final (icon, label) in tabs)
                    NavigationRailDestination(
                      icon: Icon(icon),
                      label: Text(label),
                    ),
                ],
              ),
            Expanded(
              child: Column(
                children: [
                  Expanded(
                    child: switch (index) {
                      0 => _Home(onMusic: () => select(1)),
                      1 => _Library(wide: wide),
                      2 => const _Sounds(),
                      _ => const _Timer(),
                    },
                  ),
                  const _Player(),
                ],
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              selectedIndex: index,
              onDestinationSelected: select,
              destinations: [
                for (final (icon, label) in tabs)
                  NavigationDestination(icon: Icon(icon), label: label),
              ],
            ),
    );
    return _ShareReceiver(child: scaffold);
  }
}

Future<String?> _askName(BuildContext context, String title, String name) =>
    showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: TextFormField(
          initialValue: name,
          maxLength: 80,
          autofocus: true,
          onChanged: (v) => name = v,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(context.text('Отмена', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, name.trim()),
            child: Text(context.text('Сохранить', 'Save')),
          ),
        ],
      ),
    );

Future<void> _chooseFavorites(BuildContext context) async {
  final favorites = context.read<PlaybackSession>().favorites;
  final items = favorites.available;
  final keys = favorites.selected.map((item) => item.key).toSet();
  final save = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        title: Text(context.text('Избранное для виджета', 'Widget favorites')),
        content: SizedBox(
          width: 360,
          child: items.isEmpty
              ? Text(
                  context.text(
                    'Добавьте треки в плейлист или сохраните набор на вкладке «Звуки».',
                    'Add tracks to a playlist or save a preset in Sounds.',
                  ),
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      context.text(
                        'Выберите до четырёх кнопок в нужном порядке.',
                        'Select up to four buttons in order.',
                      ),
                    ),
                    Flexible(
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: items.length,
                        itemBuilder: (_, index) {
                          final item = items[index];
                          final checked = keys.contains(item.key);
                          return CheckboxListTile(
                            contentPadding: EdgeInsets.zero,
                            secondary: Icon(
                              item.key.startsWith('playlist:')
                                  ? Icons.queue_music
                                  : Icons.graphic_eq,
                            ),
                            title: Text(
                              checked
                                  ? '${keys.toList().indexOf(item.key) + 1}. ${item.name}'
                                  : item.name,
                            ),
                            value: checked,
                            onChanged:
                                !checked && keys.length >= WidgetFavorites.limit
                                ? null
                                : (_) => update(() {
                                    if (!keys.remove(item.key)) {
                                      keys.add(item.key);
                                    }
                                  }),
                          );
                        },
                      ),
                    ),
                  ],
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(context.text('Отмена', 'Cancel')),
          ),
          if (items.isNotEmpty)
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(context.text('Сохранить', 'Save')),
            ),
        ],
      ),
    ),
  );
  if (save != true || favorites.isClosed) return;
  try {
    await favorites.save(keys);
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            context.text(
              'Не удалось сохранить избранное',
              'Could not save favorites',
            ),
          ),
        ),
      );
    }
  }
}

class _Home extends StatelessWidget {
  const _Home({required this.onMusic});
  final VoidCallback onMusic;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final stats = context.watch<StatisticsCubit>().state;
    final today = stats.daysByKey[dayKey(stats.now)];
    final tracks = context.select(
      (MusicCubit c) => c.state.library.tracks.length,
    );
    final atmosphere = context.watch<AtmosphereCubit>();
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          context.text('Сегодня', 'Today'),
          style: theme.textTheme.headlineSmall,
        ),
        if (stats.error case final error?) Text(error),
        Card(
          child: Column(
            children: [
              for (final (name, ms) in [
                (
                  context.text('Прослушивание', 'Listening'),
                  today?.listeningMs,
                ),
                (context.text('Концентрация', 'Focus'), today?.focusMs),
              ])
                ListTile(
                  title: Text(name),
                  trailing: Text(timerTime(Duration(milliseconds: ms ?? 0))),
                ),
            ],
          ),
        ),
        if (context.read<ProfileAccess?>() case final access?)
          Card(
            elevation: 0,
            margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            color: colors.primaryContainer,
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 6,
              ),
              leading: Icon(
                Icons.devices_rounded,
                size: 26,
                color: colors.primary,
              ),
              title: Text(
                context.text('Подключить устройство', 'Connect a device'),
                style: theme.textTheme.titleMedium?.copyWith(
                  color: colors.onPrimaryContainer,
                ),
              ),
              subtitle: Text(
                context.text(
                  'Музыка и статистика по Wi-Fi',
                  'Music and statistics over Wi-Fi',
                ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onPrimaryContainer,
                ),
              ),
              trailing: Icon(Icons.chevron_right, color: colors.primary),
              onTap: () =>
                  openDeviceSetup(context, access.backups, context.russian),
            ),
          ),
        Card(
          child: ListTile(
            leading: const Icon(Icons.library_music_outlined),
            title: Text(context.text('Медиатека', 'Library')),
            subtitle: Text(
              tracks == 0
                  ? context.text('Добавьте локальную музыку', 'Add local music')
                  : context.text('Треков — $tracks', 'Tracks — $tracks'),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: onMusic,
          ),
        ),
        Card(
          child: ListTile(
            leading: const Icon(Icons.widgets_outlined),
            title: Text(
              context.text('Избранное для виджета', 'Widget favorites'),
            ),
            subtitle: Text(
              context.text(
                'Плейлисты и наборы звуков',
                'Playlists and sound presets',
              ),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _chooseFavorites(context),
          ),
        ),
        for (final preset in atmosphere.state.presets)
          ListTile(
            leading: const Icon(Icons.graphic_eq),
            title: Text(preset.name),
            onTap: () => atmosphere.selectPreset(preset.id),
          ),
      ],
    );
  }
}

class _Library extends StatefulWidget {
  const _Library({required this.wide});
  final bool wide;
  @override
  State<_Library> createState() => _LibraryState();
}

class _LibraryState extends State<_Library> {
  final _search = TextEditingController();
  Map<String, Future<List<MusicTrack>>>? _found;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  // Запрос уходит в сеть только по явному действию, а не с каждой буквой.
  void _searchOnline() {
    final sources = context.read<MobileSources?>();
    final query = _search.text.trim();
    if (sources == null || query.isEmpty) return;
    FocusScope.of(context).unfocus();
    final found = sources.search(query);
    for (final results in found.values) {
      results.ignore();
    }
    setState(() => _found = found);
  }

  void _clearSearch() => setState(() {
    _search.clear();
    _found = null;
  });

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

  Future<void> _add(BuildContext context) async {
    final music = context.read<MusicCubit>();
    if (music.state.importing) return;
    music.setImporting(true);
    try {
      final files = await openFiles(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: 'Audio',
            mimeTypes: ['audio/*'],
            uniformTypeIdentifiers: ['public.audio'],
          ),
        ],
      );
      for (final file in files) {
        if (music.isClosed) return;
        final track = await music.repository.prepareFile(file.path);
        try {
          final library = music.state.library;
          await music.accept(
            [track],
            playlistID: library.isSavedPlaylist(library.selectedID)
                ? library.selectedID
                : allMusicID,
          );
        } catch (_) {
          await music.repository.discard([track]);
          rethrow;
        }
      }
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    } finally {
      if (!music.isClosed) music.setImporting(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final music = context.read<MusicCubit>();
    final (library, busy, error) = context.select(
      (MusicCubit c) => (c.state.library, c.state.importing, c.state.error),
    );
    if (music.storageError case final message?) {
      return SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: SelectableText(message),
      );
    }
    final selected = library.trackID;
    final saved = library.isSavedPlaylist(library.selectedID);
    final playlist = saved ? library.selectedID! : allMusicID;
    final query = _search.text.trim().toLowerCase();
    final all = saved ? library.tracksIn(playlist) : library.tracks;
    final tracks = query.isEmpty
        ? all
        : all
              .where(
                (t) => '${t.title} ${t.artist}'.toLowerCase().contains(query),
              )
              .toList();
    final sources = context.read<MobileSources?>();
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final covers = music.repository.covers;
    final byID = {for (final t in library.tracks) t.id: t};
    final actions = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: TextField(
            controller: _search,
            textInputAction: TextInputAction.search,
            onChanged: (_) => setState(() => _found = null),
            onSubmitted: (_) => _searchOnline(),
            decoration: InputDecoration(
              hintText: context.text('Найти трек', 'Find a track'),
              prefixIcon: const Icon(Icons.search),
              suffixIcon: query.isEmpty
                  ? sources == null
                        ? null
                        : IconButton(
                            tooltip: context.text(
                              'Откуда брать звук',
                              'Audio sources',
                            ),
                            onPressed: () => _openSources(context, sources),
                            icon: const Icon(Icons.tune),
                          )
                  : IconButton(
                      tooltip: context.text('Очистить поиск', 'Clear search'),
                      onPressed: _clearSearch,
                      icon: const Icon(Icons.close),
                    ),
            ),
          ),
        ),
        if (query.isEmpty && library.playlists.isNotEmpty)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (id, name, items) in [
                  (
                    allMusicID,
                    context.text('Все треки', 'All tracks'),
                    library.tracks,
                  ),
                  for (final p in library.playlists)
                    (p.id, p.name, [for (final id in p.trackIDs) byID[id]!]),
                ])
                  _PlaylistTile(
                    name: name,
                    selected: id == playlist,
                    cover: PlaylistCover(
                      covers: covers,
                      tracks: items,
                      size: 92,
                    ),
                    onTap: busy ? null : () => music.select(id),
                  ),
              ],
            ),
          ),
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    saved
                        ? library.playlist(playlist)!.name
                        : context.text('Все треки', 'All tracks'),
                    style: text.titleLarge,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    context.text(
                      trackCount(tracks.length),
                      'Tracks — ${tracks.length}',
                    ),
                    style: text.bodySmall,
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: context.text('Обмен плейлистами', 'Share playlists'),
              icon: const Icon(Icons.ios_share),
              onPressed: busy
                  ? null
                  : () => showPlaylistExchange(
                      context,
                      music,
                      russian: context.russian,
                    ),
            ),
            PopupMenuButton<String>(
              enabled: !busy,
              icon: const Icon(Icons.playlist_add),
              tooltip: context.text('Плейлисты', 'Playlists'),
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'files',
                  child: Text(context.text('Добавить файлы', 'Add files')),
                ),
                PopupMenuItem(
                  value: 'create',
                  child: Text(
                    context.text('Создать плейлист', 'Create playlist'),
                  ),
                ),
                if (saved)
                  PopupMenuItem(
                    value: 'rename',
                    child: Text(context.text('Переименовать', 'Rename')),
                  ),
                if (saved)
                  PopupMenuItem(
                    value: 'delete',
                    child: Text(
                      context.text('Удалить плейлист', 'Delete playlist'),
                    ),
                  ),
              ],
              onSelected: (action) async {
                if (action == 'files') {
                  await _add(context);
                } else if (action == 'delete') {
                  if (await _confirm(
                    context,
                    context.text(
                      'Удалить плейлист? Треки останутся в медиатеке. Удаление передастся при обмене.',
                      'Delete playlist? Tracks stay in the library. Deletion will sync.',
                    ),
                  )) {
                    await music.deletePlaylist(playlist);
                  }
                } else {
                  final id = action == 'rename' ? playlist : null;
                  final name = id == null ? '' : library.playlist(id)!.name;
                  final result = await _askName(
                    context,
                    context.text('Название плейлиста', 'Playlist name'),
                    name,
                  );
                  if (result != null && result.isNotEmpty) {
                    await music.savePlaylist(result, id: id);
                  }
                }
              },
            ),
          ],
        ),
        if (library.tracks.isEmpty)
          FilledButton.icon(
            onPressed: busy ? null : () => _add(context),
            icon: const Icon(Icons.add),
            label: Text(context.text('Добавить файлы', 'Add files')),
          ),
        if (busy) const LinearProgressIndicator(),
        if (error != null)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(top: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: colors.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(WaloneDesign.cardRadius),
            ),
            child: Text(error),
          ),
      ],
    );
    final list = ListView.builder(
      itemCount: tracks.length + (query.isEmpty || sources == null ? 0 : 1),
      itemBuilder: (context, i) {
        if (i == tracks.length) {
          return ListTile(
            leading: const Icon(Icons.travel_explore),
            title: Text(context.text('Искать в интернете', 'Search online')),
            onTap: _searchOnline,
          );
        }
        final track = tracks[i];
        final current = selected == track.id;
        return ListTile(
          selected: current,
          selectedTileColor: colors.primaryContainer,
          selectedColor: colors.onPrimaryContainer,
          contentPadding: const EdgeInsets.only(left: 12, right: 4),
          horizontalTitleGap: 12,
          leading: TrackCover(
            covers: covers,
            track: track,
            size: 48,
            radius: 8,
            overlay: (covered) => current
                ? ColoredBox(
                    color: covered ? Colors.black54 : Colors.transparent,
                    child: Icon(
                      Icons.graphic_eq,
                      color: covered ? Colors.white : colors.primary,
                    ),
                  )
                : covered
                ? const SizedBox.shrink()
                : const Icon(Icons.music_note_rounded),
          ),
          title: Text(
            track.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w500,
              letterSpacing: 0,
            ),
          ),
          subtitle: track.artist.isEmpty
              ? null
              : Text(
                  track.artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    letterSpacing: 0,
                    color: colors.onSurfaceVariant,
                  ),
                ),
          onTap: () => music.play(trackID: track.id, playlistID: playlist),
          trailing: PopupMenuButton<String>(
            enabled: !busy,
            itemBuilder: (_) => [
              for (final p in library.playlists)
                if (!p.trackIDs.contains(track.id))
                  PopupMenuItem(
                    value: 'add/${p.id}',
                    child: Text(
                      context.text(
                        'Добавить в «${p.name}»',
                        'Add to “${p.name}”',
                      ),
                    ),
                  ),
              if (saved && query.isEmpty && i > 0)
                PopupMenuItem(
                  value: 'up',
                  child: Text(context.text('Выше', 'Move up')),
                ),
              if (saved && query.isEmpty && i < tracks.length - 1)
                PopupMenuItem(
                  value: 'down',
                  child: Text(context.text('Ниже', 'Move down')),
                ),
              if (saved)
                PopupMenuItem(
                  value: 'remove',
                  child: Text(
                    context.text('Убрать из плейлиста', 'Remove from playlist'),
                  ),
                ),
              PopupMenuItem(
                value: 'delete',
                child: Text(context.text('В корзину', 'Move to trash')),
              ),
            ],
            onSelected: (action) async {
              if (action.startsWith('add/')) {
                await music.addToPlaylist({track.id}, action.substring(4));
              } else if (action == 'remove') {
                await music.removeTrack(track.id, playlist);
              } else if (action == 'delete') {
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
              } else if (identical(
                library.playlist(playlist),
                music.state.library.playlist(playlist),
              )) {
                await music.reorder(
                  playlist,
                  i,
                  action == 'up' ? i - 1 : i + 2,
                );
              }
            },
          ),
        );
      },
    );
    final wide = widget.wide;
    final page = Flex(
      direction: wide ? Axis.horizontal : Axis.vertical,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: wide ? 220 : double.infinity,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(12),
            child: actions,
          ),
        ),
        Expanded(
          child: _found == null
              ? list
              : CustomScrollView(
                  slivers: [
                    OnlineResults(
                      russian: context.russian,
                      results: _found!,
                      music: music,
                      library: library,
                      playlist: library.playlist(playlist)!,
                    ),
                  ],
                ),
        ),
      ],
    );
    // «Назад» сначала закрывает поиск, а не приложение.
    return PopScope(
      canPop: query.isEmpty,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _clearSearch();
      },
      child: page,
    );
  }
}

void _openSources(
  BuildContext context,
  MobileSources sources,
) => Navigator.push<void>(
  context,
  MaterialPageRoute(
    builder: (context) => Scaffold(
      appBar: AppBar(title: Text(context.text('Источники', 'Audio sources'))),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(12),
          children: [
            OnlineSourcesSettings(mobile: sources, russian: context.russian),
          ],
        ),
      ),
    ),
  ),
);

class _Player extends StatelessWidget {
  const _Player();
  @override
  Widget build(BuildContext context) {
    final music = context.read<MusicCubit>();
    final (track, playing, loading) = context.select(
      (MusicCubit c) => (
        c.state.library.track(c.state.library.trackID),
        c.state.active,
        c.state.loading,
      ),
    );
    if (track == null) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
      child: Material(
        color: colors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(WaloneDesign.playerRadius),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _openPlayer(context),
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              children: [
                TrackCover(
                  key: ValueKey(track.id),
                  covers: music.repository.covers,
                  track: track,
                  size: 48,
                  radius: 10,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        track.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      if (track.artist.isNotEmpty)
                        Text(
                          track.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                PlayKey(
                  size: 48,
                  playing: playing,
                  loading: loading,
                  tooltip: playing
                      ? context.text('Пауза', 'Pause')
                      : context.text('Воспроизвести', 'Play'),
                  onPressed: playing ? music.pause : music.play,
                ),
                IconButton(
                  onPressed: music.next,
                  icon: const Icon(Icons.skip_next_rounded, size: 28),
                  constraints: const BoxConstraints(
                    minWidth: 48,
                    minHeight: 48,
                  ),
                  tooltip: context.text('Далее', 'Next'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PlaylistTile extends StatelessWidget {
  const _PlaylistTile({
    required this.name,
    required this.selected,
    required this.cover,
    required this.onTap,
  });
  final String name;
  final bool selected;
  final Widget cover;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(WaloneDesign.cardRadius),
        child: Padding(
          padding: const EdgeInsets.only(right: 8, bottom: 8),
          child: SizedBox(
            width: 100,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.all(2),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      width: 2,
                      color: selected
                          ? theme.colorScheme.primary
                          : Colors.transparent,
                    ),
                  ),
                  child: cover,
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: selected ? theme.colorScheme.onSurface : null,
                      fontWeight: selected ? FontWeight.w600 : null,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Sounds extends StatelessWidget {
  const _Sounds();
  static const names = {
    'rain': 'Rain',
    'ocean': 'Ocean',
    'train': 'Train',
    'cafe': 'Café',
    'wind': 'Wind',
    'birds': 'Birds',
    'seagulls': 'Seagulls',
    'white': 'White noise',
    'pink': 'Pink noise',
    'brown': 'Brown noise',
  };
  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        OutlinedButton.icon(
          icon: const Icon(Icons.bookmark_add_outlined),
          label: Text(
            context.text('Сохранить набор звуков', 'Save sound preset'),
          ),
          onPressed: () async {
            final sounds = context.read<AtmosphereCubit>();
            final name = await _askName(
              context,
              context.text('Название набора', 'Preset name'),
              '',
            );
            if (name != null && name.isNotEmpty && !sounds.isClosed) {
              await sounds.savePreset(name);
            }
          },
        ),
        const SizedBox(height: 12),
        const _Mixer(),
      ],
    );
  }
}

class _Mixer extends StatelessWidget {
  const _Mixer();
  @override
  Widget build(BuildContext context) {
    final cubit = context.watch<AtmosphereCubit>();
    final state = cubit.state;
    final volume = context.select((MusicCubit c) => c.state.library.volume);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(context.text('Музыка', 'Music')),
        Slider(
          value: volume,
          onChanged: (v) => context.read<MusicCubit>().configure(volume: v),
        ),
        FilledButton(
          onPressed: state.paused ? cubit.resume : cubit.toggleBackground,
          child: Text(
            state.paused
                ? context.text('Продолжить', 'Resume')
                : state.running
                ? context.text('Остановить фон', 'Stop ambience')
                : context.text('Включить фон', 'Play ambience'),
          ),
        ),
        if (state.error case final error?) Text(error),
        for (final entry in ambientTitles.entries)
          Builder(
            builder: (context) {
              final layer = state.mix.layers[entry.key] ?? const SoundLayer();
              return Column(
                children: [
                  SwitchListTile(
                    title: Text(
                      context.russian ? entry.value : _Sounds.names[entry.key]!,
                    ),
                    value: layer.enabled,
                    onChanged: (v) => cubit.setLayer(entry.key, enabled: v),
                  ),
                  if (layer.enabled)
                    Slider(
                      value: layer.volume,
                      onChanged: (v) => cubit.setLayer(entry.key, volume: v),
                    ),
                ],
              );
            },
          ),
      ],
    );
  }
}

class _DailyFocus extends StatelessWidget {
  const _DailyFocus();

  Future<void> _edit(BuildContext context, int goal) async {
    final stats = context.read<StatisticsCubit>();
    final form = GlobalKey<FormState>();
    var minutes = goal;
    final value = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(
          context.text('Дневная цель концентрации', 'Daily focus goal'),
        ),
        content: Form(
          key: form,
          child: TextFormField(
            initialValue: '$goal',
            autofocus: true,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: context.text('Минуты', 'Minutes'),
            ),
            validator: (text) {
              minutes = int.tryParse(text?.trim() ?? '') ?? 0;
              return minutes >= 1 && minutes <= 1440
                  ? null
                  : context.text(
                      'От 1 до 1440 минут',
                      'Enter 1 to 1440 minutes',
                    );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(context.text('Отмена', 'Cancel')),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) Navigator.pop(ctx, minutes);
            },
            child: Text(context.text('Сохранить', 'Save')),
          ),
        ],
      ),
    );
    if (value != null && !stats.isClosed) {
      await stats.configure(focusGoalMinutes: value);
      if (context.mounted && stats.state.error != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(stats.state.error!)));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final progress = context.select(
      (StatisticsCubit c) => focusProgress(c.state),
    );
    if (progress == null) return const SizedBox.shrink();
    final left = progress.goal - progress.minutes;
    return Card(
      child: ListTile(
        onTap: () => _edit(context, progress.goal),
        title: Text(
          context.text('Дневная цель концентрации', 'Daily focus goal'),
        ),
        subtitle: Text(
          left <= 0
              ? context.text('Цель достигнута', 'Goal reached')
              : context.text('Осталось $left мин', '$left min left'),
        ),
        trailing: Text('${progress.minutes} / ${progress.goal}'),
      ),
    );
  }
}

class _Timer extends StatelessWidget {
  const _Timer();
  @override
  Widget build(BuildContext context) {
    final timer = context.watch<TimerCubit>();
    final state = timer.state;
    final pomodoro = state.mode == TimerMode.pomodoro;
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        SegmentedButton<TimerMode>(
          segments: [
            const ButtonSegment(
              value: TimerMode.pomodoro,
              label: Text('Pomodoro'),
            ),
            ButtonSegment(
              value: TimerMode.stopwatch,
              label: Text(context.text('Секундомер', 'Stopwatch')),
            ),
          ],
          selected: {state.mode},
          onSelectionChanged: (v) => timer.selectMode(v.single),
        ),
        const SizedBox(height: 32),
        if (pomodoro)
          Center(
            child: Text(
              state.pomodoro.finished
                  ? context.text('Готово', 'Finished')
                  : state.resting
                  ? context.text('Отдых', 'Rest')
                  : context.text('Работа', 'Focus'),
            ),
          ),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            state.time,
            style: Theme.of(context).textTheme.displayMedium,
          ),
        ),
        const SizedBox(height: 24),
        FilledButton(
          onPressed: timer.toggle,
          child: Text(
            state.current.running
                ? context.text('Пауза', 'Pause')
                : context.text('Старт', 'Start'),
          ),
        ),
        TextButton(
          onPressed: timer.reset,
          child: Text(context.text('Сбросить', 'Reset')),
        ),
        const _DailyFocus(),
        if (Platform.isAndroid) AndroidTimerControls(russian: context.russian),
      ],
    );
  }
}
