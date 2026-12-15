import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import 'features/atmosphere/domain/atmosphere.dart';
import 'features/atmosphere/presentation/atmosphere_cubit.dart';
import 'features/music/domain/music.dart';
import 'features/profile/presentation/profile_page.dart';
import 'features/music/presentation/music_cubit.dart';
import 'features/music/presentation/playlist_exchange.dart';
import 'features/statistics/domain/activity.dart';
import 'features/statistics/presentation/statistics_cubit.dart';
import 'features/timer/presentation/sleep_timer_button.dart';
import 'features/timer/presentation/sleep_timer_cubit.dart';
import 'features/timer/presentation/timer_cubit.dart';

part 'mobile_player.dart';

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
    return Scaffold(
      appBar: AppBar(
        title: Text(index == 0 ? 'Walone' : tabs[index].$2),
        actions: [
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
  }
}

class _Home extends StatelessWidget {
  const _Home({required this.onMusic});
  final VoidCallback onMusic;
  @override
  Widget build(BuildContext context) {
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
          style: Theme.of(context).textTheme.headlineSmall,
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

class _Library extends StatelessWidget {
  const _Library({required this.wide});
  final bool wide;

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
    final selected = library.trackID;
    final saved = library.isSavedPlaylist(library.selectedID);
    final playlist = saved ? library.selectedID! : allMusicID;
    final tracks = saved ? library.tracksIn(playlist) : library.tracks;
    final actions = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: DropdownButton<String>(
                value: playlist,
                isExpanded: true,
                items: [
                  DropdownMenuItem(
                    value: allMusicID,
                    child: Text(context.text('Все треки', 'All tracks')),
                  ),
                  for (final list in library.playlists)
                    DropdownMenuItem(
                      value: list.id,
                      child: Text(list.name, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: busy
                    ? null
                    : (id) {
                        if (id != null) music.select(id);
                      },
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
                if (action == 'delete') {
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
                  var name = id == null ? '' : library.playlist(id)!.name;
                  final result = await showDialog<String>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      scrollable: true,
                      title: Text(
                        context.text('Название плейлиста', 'Playlist name'),
                      ),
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
                  if (result != null && result.isNotEmpty) {
                    await music.savePlaylist(result, id: id);
                  }
                }
              },
            ),
          ],
        ),
        FilledButton.icon(
          onPressed: busy ? null : () => _add(context),
          icon: const Icon(Icons.add),
          label: Text(context.text('Добавить файлы', 'Add files')),
        ),
        if (busy) const LinearProgressIndicator(),
        if (error != null) Text(error),
      ],
    );
    final list = ListView.builder(
      itemCount: tracks.length,
      itemBuilder: (context, i) {
        final track = tracks[i];
        return ListTile(
          selected: selected == track.id,
          leading: Icon(
            selected == track.id ? Icons.graphic_eq : Icons.music_note_outlined,
          ),
          title: Text(
            track.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: track.artist.isEmpty ? null : Text(track.artist),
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
              if (saved && i > 0)
                PopupMenuItem(
                  value: 'up',
                  child: Text(context.text('Выше', 'Move up')),
                ),
              if (saved && i < tracks.length - 1)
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
                  context.text(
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
    return Flex(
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
        Expanded(child: list),
      ],
    );
  }
}

class _Player extends StatelessWidget {
  const _Player();
  @override
  Widget build(BuildContext context) {
    final music = context.read<MusicCubit>();
    final (track, playing) = context.select(
      (MusicCubit c) =>
          (c.state.library.track(c.state.library.trackID), c.state.playing),
    );
    if (track == null) return const SizedBox.shrink();
    return Material(
      color: Theme.of(context).colorScheme.primaryContainer,
      child: ListTile(
        onTap: () => _openPlayer(context),
        leading: const Icon(Icons.expand_less),
        title: Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              onPressed: playing ? music.pause : music.play,
              icon: Icon(playing ? Icons.pause : Icons.play_arrow),
              tooltip: playing
                  ? context.text('Пауза', 'Pause')
                  : context.text('Воспроизвести', 'Play'),
            ),
            IconButton(
              onPressed: music.next,
              icon: const Icon(Icons.skip_next),
              tooltip: context.text('Далее', 'Next'),
            ),
          ],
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
      children: const [_Mixer()],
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
      ],
    );
  }
}
