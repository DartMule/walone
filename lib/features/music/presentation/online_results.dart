import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../core/audio.dart';
import '../../../core/widgets.dart';
import '../data/music_repository.dart';
import '../data/online_audio.dart';
import '../data/track_search.dart';
import '../data/web_library.dart' show LoginRequired;
import '../domain/music.dart';
import 'music_cubit.dart';
import 'track_cover.dart';

/// Найденные треки по сервисам: их можно послушать и добавить в [playlist].
class OnlineResults extends StatefulWidget {
  const OnlineResults({
    super.key,
    required this.results,
    required this.music,
    required this.library,
    required this.playlist,
    this.replacing,
    this.onReplaced,
    this.russian = true,
  });
  final bool russian;
  final Map<String, Future<List<MusicTrack>>> results;
  final MusicCubit music;
  final MusicLibrary library;
  final MusicPlaylist playlist;

  /// Онлайн-трек, которому ищут другую запись.
  final MusicTrack? replacing;
  final VoidCallback? onReplaced;

  @override
  State<OnlineResults> createState() => _OnlineResultsState();
}

class _OnlineResultsState extends State<OnlineResults> {
  // Прослушивание идёт мимо очереди: медиатека и позиция в ней не меняются.
  AudioHandle? _output;
  double? _volume;
  final _subscriptions = <StreamSubscription<dynamic>>[];
  String? _preview;
  String? _loading;
  String? _failed;
  String? _error;
  int _revision = 0;
  Set<String> _lost = const {};

  /// Сервисы, где показаны все находки, а не первые [_short].
  final _expanded = <String>{};
  static const _short = 5;

  String _t(String ru, String en) => widget.russian ? ru : en;

  OnlineAudio get _online => widget.music.repository.online;

  @override
  void didUpdateWidget(OnlineResults old) {
    super.didUpdateWidget(old);
    if (old.results != widget.results) {
      _stop();
      _expanded.clear();
    }
    if (!listEquals(old.library.tracks, widget.library.tracks)) _checkFiles();
  }

  @override
  void initState() {
    super.initState();
    _checkFiles();
  }

  Future<void> _checkFiles() async {
    final lost = await widget.music.repository.lostFiles();
    if (mounted && !setEquals(lost, _lost)) setState(() => _lost = lost);
  }

  Future<void> _add(MusicTrack found) async {
    // Файл мог исчезнуть уже после проверки для показа.
    final repository = widget.music.repository;
    final lost = await repository.lostFiles();
    final saved = TrackSearch.inLibrary(found, repository.library, lost: lost);
    await widget.music.accept(
      [saved ?? found],
      playlistID: widget.playlist.id,
      onTop: true,
    );
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  void _stop() {
    _revision++;
    if (_loading case final id?) _online.cancel(id);
    _preview = _loading = _failed = _error = null;
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    if (_output case final output?) {
      unawaited(output.dispose().catchError((Object _) {}));
    }
    _output = null;
    _volume = null;
  }

  Future<void> _applyVolume() async {
    final volume = widget.music.outputVolume;
    final output = _output;
    if (output == null || volume == _volume) return;
    await output.setVolume(volume);
    if (output == _output) _volume = volume;
  }

  Future<void> _toggle(MusicTrack track) async {
    final same = _preview == track.id;
    setState(_stop);
    if (same) return;
    final revision = _revision;
    setState(() => _preview = _loading = track.id);
    final music = widget.music;
    bool current() => mounted && revision == _revision;
    void fail(Object error) {
      if (!current()) return;
      setState(() {
        _stop();
        _failed = track.id;
        _error = error is OnlineUnavailable
            ? error.message
            : _t(
                'Не удалось включить трек. Попробуйте ещё раз.',
                'Could not play this track. Try again.',
              );
      });
    }

    try {
      final paused = music.pause();
      // Подписка после своей же паузы, но до ожидания: прерывание во время
      // загрузки тоже должно отменить старт.
      _subscriptions.add(
        music.silenced.listen((_) {
          if (current()) setState(_stop);
        }),
      );
      await paused;
      if (!current()) return;
      // Включили музыку в плеере: два трека сразу звучать не должны.
      _subscriptions.add(
        music.stream.listen((state) {
          if (!current()) return;
          if (!state.active) {
            unawaited(_applyVolume().catchError((Object _) {}));
            return;
          }
          // Плеер мог взять ту же загрузку, её отменять нельзя.
          setState(() {
            _loading = null;
            _stop();
          });
        }),
      );
      await _online.fetch(track);
      if (!current()) return;
      final output = _output = music.repository.audioFactory();
      _subscriptions
        ..add(
          output.completions.listen((_) {
            if (current()) setState(_stop);
          }),
        )
        ..add(output.errors.listen(fail));
      await output.load(_online.file(track).path);
      if (!current()) return;
      // Без нужной громкости звук не начинаем: он пошёл бы на обычной.
      while (current() && _volume != music.outputVolume) {
        await _applyVolume();
      }
      if (!current()) return;
      await output.play();
      if (current()) setState(() => _loading = null);
    } catch (error) {
      fail(error);
    }
  }

  @override
  Widget build(BuildContext context) => SliverMainAxisGroup(
    slivers: [
      for (final MapEntry(key: name, value: results) in widget.results.entries)
        FutureBuilder(
          key: ValueKey(name),
          future: results,
          builder: (context, result) => _section(context, name, result),
        ),
    ],
  );

  Widget _section(
    BuildContext context,
    String name,
    AsyncSnapshot<List<MusicTrack>> result,
  ) {
    final theme = Theme.of(context);
    final waiting = result.connectionState != ConnectionState.done;
    final tracks = waiting ? const <MusicTrack>[] : result.data ?? const [];
    final all = _expanded.contains(name) || widget.results.length == 1;
    final shown = all ? tracks : tracks.take(_short).toList();
    final note = waiting
        ? null
        : switch (result.error) {
            null =>
              tracks.isEmpty ? _t('Ничего не нашлось', 'Nothing found') : null,
            LoginRequired() => _t(
              'Чтобы искать здесь, войдите в $name в настройках.',
              'Sign in to $name in settings to search here.',
            ),
            StateError(:final message) => message,
            _ => _t(
              'Не ответил. Проверьте интернет и нажмите Enter в строке поиска.',
              'No response. Check your connection and search again.',
            ),
          };
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      sliver: SliverList.builder(
        itemCount: shown.length + 1,
        itemBuilder: (_, index) => index > 0
            ? _row(context, shown[index - 1])
            : Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 36),
                  child: Row(
                    children: [
                      Text(name, style: theme.textTheme.titleSmall),
                      const SizedBox(width: 12),
                      if (waiting)
                        const SizedBox.square(
                          dimension: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      Expanded(
                        child: Text(
                          note ?? '',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      if (shown.length < tracks.length)
                        TextButton(
                          onPressed: () => setState(() => _expanded.add(name)),
                          child: Text(
                            _t(
                              'Показать все: ${tracks.length}',
                              'Show all: ${tracks.length}',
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

  Widget _row(BuildContext context, MusicTrack found) {
    final library = widget.library;
    final playlist = widget.playlist;
    final saved = TrackSearch.inLibrary(found, library, lost: _lost);
    final added =
        saved != null &&
        (!library.isSavedPlaylist(playlist.id) ||
            playlist.trackIDs.contains(saved.id));
    final playing = _preview == found.id;
    final failed = _failed == found.id;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: Row(
        children: [
          CoverButton(
            covers: widget.music.repository.covers,
            track: found,
            active: true,
            tooltip: playing
                ? _t('Остановить прослушивание', 'Stop preview')
                : _t('Послушать «${found.title}»', 'Preview “${found.title}”'),
            onPressed: () => _toggle(found),
            icon: _loading == found.id
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(playing ? Icons.stop_rounded : Icons.play_arrow_rounded),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(found.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                Text(
                  failed ? _error! : found.artist,
                  maxLines: failed ? 3 : 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: failed
                        ? Theme.of(context).colorScheme.error
                        : Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          TrackTime(found.duration),
          const SizedBox(width: 8),
          if (widget.replacing case final old?)
            IconButton(
              tooltip: _t(
                'Заменить на «${found.title}»',
                'Replace with “${found.title}”',
              ),
              onPressed: () async {
                setState(_stop);
                final done = await widget.music.replaceOnline(old.id, found);
                if (done && mounted) widget.onReplaced?.call();
              },
              icon: const Icon(Icons.swap_horiz),
            )
          else
            IconButton(
              tooltip: added
                  ? _t('Уже добавлен', 'Already added')
                  : _t(
                      'Добавить «${found.title}» в «${playlist.name}»',
                      'Add “${found.title}” to “${playlist.id == allMusicID ? 'All tracks' : playlist.name}”',
                    ),
              onPressed: added ? null : () => _add(found),
              icon: Icon(added ? Icons.check : Icons.add),
            ),
        ],
      ),
    );
  }
}

/// Цифры одной ширины, чтобы длительности стояли ровным столбцом.
class TrackTime extends StatelessWidget {
  const TrackTime(this.seconds, {super.key});
  final double seconds;

  @override
  Widget build(BuildContext context) => Text(
    timeLabel(seconds),
    style: Theme.of(context).textTheme.bodySmall
        ?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
  );
}

/// Где звук трека: скачан, временно на диске, в сети или не нашёлся.
class TrackBadge extends StatelessWidget {
  const TrackBadge({
    super.key,
    required this.track,
    required this.repository,
    required this.loading,
    this.russian = true,
  });
  final MusicTrack track;
  final MusicRepository repository;
  final bool loading;
  final bool russian;

  String t(String ru, String en) => russian ? ru : en;

  @override
  Widget build(BuildContext context) {
    if (track.online) return _online(context);
    // После обмена устройств файл может ещё не дойти.
    if (!File(repository.pathFor(track)).existsSync()) {
      return const SizedBox.shrink();
    }
    return Tooltip(
      message: t('Скачан: играет без интернета', 'Downloaded: plays offline'),
      child: Icon(
        Icons.download_done,
        size: 16,
        color: Theme.of(context).colorScheme.primary,
      ),
    );
  }

  Widget _online(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      repository.online.cached,
      repository.online.missing,
    ]),
    builder: (context, _) {
      final online = repository.online;
      final saved = online.cached.value.contains(track.id);
      final error = online.missing.value[track.id];
      final source = saved ? online.sourceOf(track) : null;
      // Обычный онлайн-трек без значка: иначе облачко стоит почти у каждого.
      if (!saved && error == null && !loading) return const SizedBox.shrink();
      final (icon, message) = saved
          ? (
              Icons.cloud_done_outlined,
              [
                if (source != null)
                  t('Звук из ${source.label}', 'Audio from ${source.label}'),
                t(
                  'Уже на диске: играет сразу, пока его не вытеснят другие',
                  'On this device: plays at once until newer tracks replace it',
                ),
              ].join('\n'),
            )
          : error != null
          ? (
              Icons.cloud_off_outlined,
              t(
                '${error.message}\nОчередь его пропускает. Нажмите на трек, чтобы поискать ещё раз, или выберите в меню «Найти другую запись…».',
                '${error.message}\nThe queue skips it. Tap the track to retry or choose “Find another version…” in its menu.',
              ),
            )
          : (
              Icons.cloud_queue,
              t(
                'Онлайн-трек: загрузится при запуске',
                'Online track: loads when played',
              ),
            );
      return Tooltip(
        message: message,
        child: loading
            ? const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : source != null
            ? Image.asset(
                'assets/sources/${source.name}.png',
                width: 16,
                height: 16,
                filterQuality: FilterQuality.medium,
                excludeFromSemantics: true,
              )
            : Icon(
                icon,
                size: 16,
                color: saved ? Theme.of(context).colorScheme.primary : null,
              ),
      );
    },
  );
}
