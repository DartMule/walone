import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import 'features/atmosphere/domain/atmosphere.dart';
import 'features/atmosphere/presentation/atmosphere_cubit.dart';
import 'features/music/domain/music.dart';
import 'features/profile/presentation/profile_page.dart';
import 'features/music/presentation/music_cubit.dart';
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
          await music.accept([track], playlistID: allMusicID);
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
    final (tracks, selected, busy, error) = context.select(
      (MusicCubit c) => (
        c.state.library.tracks,
        c.state.library.trackID,
        c.state.importing,
        c.state.error,
      ),
    );
    final actions = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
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
          onTap: () => music.play(trackID: track.id, playlistID: allMusicID),
        );
      },
    );
    return Flex(
      direction: wide ? Axis.horizontal : Axis.vertical,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: wide ? 220 : double.infinity,
          child: Padding(padding: const EdgeInsets.all(12), child: actions),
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
