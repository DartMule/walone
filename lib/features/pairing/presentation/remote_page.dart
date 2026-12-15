import 'dart:async';

import 'package:flutter/material.dart';

import '../../atmosphere/domain/atmosphere.dart';
import '../../timer/presentation/timer_cubit.dart';
import '../../music/domain/music.dart';
import '../data/remote_catalog.dart';

import '../data/paired_devices.dart';
import '../data/statistics_service.dart';

part 'remote_browser.dart';

class RemotePage extends StatefulWidget {
  const RemotePage({
    super.key,
    required this.sync,
    required this.link,
    required this.russian,
  });
  final StatisticsService sync;
  final DeviceLink link;
  final bool russian;

  @override
  State<RemotePage> createState() => _RemotePageState();
}

class _RemotePageState extends State<RemotePage> {
  String t(String ru, String en) => widget.russian ? ru : en;
  Map<String, dynamic>? data;
  bool failed = false;
  bool sending = false;
  StreamController<List<Object>>? commands;
  Timer? poll;
  final search = TextEditingController();
  String? section;
  RemoteItem? playlist;
  List<RemoteItem> rows = [];
  final offsets = <int>[0];
  bool more = false;
  String filter = '';

  void browse(
    String kind, {
    RemoteItem? list,
    String query = '',
    bool resetPage = true,
  }) {
    if (sending || failed) return;
    if (resetPage) {
      offsets
        ..clear()
        ..add(0);
    }
    section = kind;
    playlist = list;
    filter = query;
    if (search.text != query) search.text = query;
    rows = [];
    more = false;
    send(['browse', kind, list?.id ?? allMusicID, query, offsets.last]);
  }

  void goBack() {
    if (sending) return;
    if (playlist != null) {
      browse('playlists');
    } else {
      setState(closeBrowser);
    }
  }

  void closeBrowser() {
    section = null;
    rows = [];
    playlist = null;
    search.clear();
  }

  @override
  void initState() {
    super.initState();
    unawaited(_connect());
  }

  Future<void> _connect() async {
    final queue = commands = StreamController<List<Object>>();
    try {
      await widget.sync.openRemote(widget.link, (channel, check) async {
        if (!mounted) return;
        queue.add(['status']);
        await for (final command in queue.stream) {
          if (!mounted) return;
          poll?.cancel();
          await check();
          final result = await channel.request(command);
          if (!mounted) return;
          setState(() {
            data = result;
            if (command.first != 'status') sending = false;
            if (result['catalog'] != true ||
                command.first == 'pick' && result['unavailable'] != true) {
              closeBrowser();
            } else if (result['page'] case {
              'items': List<RemoteItem> items,
              'more': bool next,
            }) {
              rows = items;
              more = next;
            }
          });
          if (result['unavailable'] == true) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  t(
                    'Действие недоступно. Обновите список.',
                    'Action unavailable. Refresh the list.',
                  ),
                ),
              ),
            );
          }
          if (section == 'presets' &&
              (command.first == 'savePreset' || command.first == 'preset')) {
            browse(
              'presets',
              query: command.first == 'savePreset' ? '' : filter,
            );
          }
          poll = Timer(const Duration(seconds: 2), () => queue.add(['status']));
        }
      });
    } catch (_) {
      // Не повторяем команду при потере подтверждения.
    } finally {
      poll?.cancel();
      unawaited(queue.close());
      if (mounted) setState(() => failed = true);
    }
  }

  void send(List<Object> command) {
    if (sending || failed) return;
    setState(() => sending = true);
    commands!.add(command);
  }

  @override
  void dispose() {
    poll?.cancel();
    search.dispose();
    unawaited(commands?.close());
    super.dispose();
  }

  Widget volume(String key, String title) {
    final value = data![key] as int;
    return Column(
      children: [
        Text('$title · $value%'),
        Slider(
          key: ValueKey(key),
          value: (levels[key] ?? value).toDouble(),
          max: 100,
          divisions: 100,
          label: '${levels[key] ?? value}%',
          onChanged: sending
              ? null
              : (v) => setState(() => levels[key] = v.round()),
          onChangeEnd: (v) {
            levels.remove(key);
            send([key, v.round()]);
          },
        ),
      ],
    );
  }

  final levels = <String, int>{};

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: section == null || failed,
    onPopInvokedWithResult: (popped, _) {
      if (!popped && !failed) goBack();
    },
    child: Scaffold(
      appBar: AppBar(
        leading: section == null || failed
            ? null
            : BackButton(onPressed: goBack),
        title: Text(
          section == null || failed
              ? widget.link.peer.name
              : playlist?.title ?? label(section!),
        ),
        actions: [
          if (section != null && !failed)
            IconButton(
              tooltip: t('Обновить', 'Refresh'),
              icon: const Icon(Icons.refresh),
              onPressed: () =>
                  browse(section!, list: playlist, query: search.text.trim()),
            ),
        ],
      ),
      body: SafeArea(
        child: failed
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        t(
                          'Нет связи. Проверьте сеть и разрешение на компьютере. Последняя команда могла выполниться.',
                          'Disconnected. Check the network and computer permissions. The last command may have run.',
                        ),
                      ),
                      FilledButton(
                        onPressed: () {
                          setState(() {
                            failed = sending = false;
                            data = null;
                            levels.clear();
                            closeBrowser();
                          });
                          unawaited(_connect());
                        },
                        child: Text(t('Подключиться', 'Reconnect')),
                      ),
                    ],
                  ),
                ),
              )
            : data == null
            ? const Center(child: CircularProgressIndicator())
            : AbsorbPointer(
                absorbing: sending,
                child: section == null ? controls(data!) : browser(),
              ),
      ),
    ),
  );

  Widget controls(Map<String, dynamic> d) {
    final playing = d['playing'] as bool;
    final running = d['running'] as bool;
    final mode = d['mode'] as String;
    final sleep = d['sleep'] as int?;
    final heading = Theme.of(context).textTheme.titleMedium;
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        if (d['catalog'] == true)
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 6,
            children: [
              for (final kind in ['queue', 'playlists', 'tracks', 'presets'])
                ActionChip(
                  label: Text(label(kind)),
                  onPressed: () => browse(kind),
                ),
            ],
          ),
        Text(
          d['track'] as String? ?? t('Трек не выбран', 'No track selected'),
          style: heading,
          textAlign: TextAlign.center,
        ),
        if (d['artist'] != null)
          Text(d['artist'] as String, textAlign: TextAlign.center),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              tooltip: t('Предыдущий', 'Previous'),
              icon: const Icon(Icons.skip_previous),
              onPressed: () => send(['previous']),
            ),
            IconButton.filled(
              tooltip: playing
                  ? t('Пауза', 'Pause')
                  : t('Воспроизвести', 'Play'),
              icon: Icon(playing ? Icons.pause : Icons.play_arrow),
              onPressed: () => send([playing ? 'pause' : 'play']),
            ),
            IconButton(
              tooltip: t('Следующий', 'Next'),
              icon: const Icon(Icons.skip_next),
              onPressed: () => send(['next']),
            ),
          ],
        ),
        volume('volume', t('Громкость музыки', 'Music volume')),
        const Divider(),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          title: Text(t('Атмосфера', 'Atmosphere'), style: heading),
          value: d['background'] as bool,
          onChanged: (v) => send(['background', v]),
        ),
        Wrap(
          spacing: 6,
          children: [
            for (final layer in ambientTitles.entries)
              FilterChip(
                label: Text(widget.russian ? layer.value : layer.key),
                selected: (d['layers'] as List).contains(layer.key),
                onSelected: (v) => send(['layer', layer.key, v]),
              ),
          ],
        ),
        volume('backgroundVolume', t('Громкость фона', 'Background volume')),
        const Divider(),
        SegmentedButton<String>(
          segments: [
            ButtonSegment(
              value: 'pomodoro',
              label: Text(t('Помодоро', 'Pomodoro')),
            ),
            ButtonSegment(
              value: 'stopwatch',
              label: Text(t('Секундомер', 'Stopwatch')),
            ),
          ],
          selected: {mode},
          onSelectionChanged: (m) => send(['mode', m.single]),
        ),
        const SizedBox(height: 12),
        if (mode == 'pomodoro')
          Text(
            d['finished'] as bool
                ? t('Завершён', 'Finished')
                : d['resting'] as bool
                ? t('Отдых', 'Rest')
                : t('Работа', 'Work'),
            textAlign: TextAlign.center,
          ),
        Text(
          d['time'] as String,
          style: Theme.of(context).textTheme.headlineSmall,
          textAlign: TextAlign.center,
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              tooltip: t('Сбросить', 'Reset'),
              icon: const Icon(Icons.restart_alt),
              onPressed: () => send(['reset', mode]),
            ),
            FilledButton(
              onPressed: () => send(['timer', mode, !running]),
              child: Text(running ? t('Пауза', 'Pause') : t('Старт', 'Start')),
            ),
            if (mode == 'pomodoro')
              IconButton(
                tooltip: t('Следующий этап', 'Skip phase'),
                icon: const Icon(Icons.skip_next),
                onPressed: () => send(['skip', mode]),
              ),
          ],
        ),
        const Divider(),
        Text(t('Таймер сна', 'Sleep timer'), style: heading),
        if (sleep != null)
          ListTile(
            title: Text(timerTime(Duration(seconds: sleep))),
            trailing: TextButton(
              onPressed: () => send(['cancelSleep']),
              child: Text(t('Отменить', 'Cancel')),
            ),
          )
        else ...[
          Text(
            t('Плавно выключить музыку и фон', 'Fade out music and background'),
          ),
          Wrap(
            spacing: 8,
            children: [
              for (final n in [15, 30, 60, 90])
                ActionChip(
                  label: Text("$n ${t('мин', 'min')}"),
                  onPressed: () => send(['sleep', n]),
                ),
            ],
          ),
        ],
      ],
    );
  }
}
