import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../core/audio.dart';
import '../../../core/widgets.dart';
import '../data/online_audio.dart';
import '../data/track_search.dart';
import '../domain/music.dart';
import 'music_cubit.dart';
import 'track_cover.dart';

/// Найденные в каталоге треки: их можно послушать и добавить в [playlist].
class OnlineResults extends StatefulWidget {
  const OnlineResults({
    super.key,
    required this.results,
    required this.music,
    required this.library,
    required this.playlist,
    this.replacing,
    this.onReplaced,
  });
  final Future<List<MusicTrack>>? results;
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

  OnlineAudio get _online => widget.music.repository.online;

  @override
  void didUpdateWidget(OnlineResults old) {
    super.didUpdateWidget(old);
    if (old.results != widget.results) _stop();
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
            : 'Не удалось включить трек. Попробуйте ещё раз.';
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
  Widget build(BuildContext context) => FutureBuilder(
    future: widget.results,
    builder: (context, result) {
      Widget message(Widget child) => SliverToBoxAdapter(
        child: Padding(padding: const EdgeInsets.all(24), child: child),
      );
      if (result.connectionState != ConnectionState.done) {
        return message(const Center(child: CircularProgressIndicator()));
      }
      if (result.hasError) {
        return message(
          const Text(
            'Каталог не ответил. Проверьте интернет и нажмите Enter в строке поиска.',
          ),
        );
      }
      final tracks = result.data ?? const [];
      if (tracks.isEmpty) {
        return message(
          const Text(
            'Ничего не нашлось. Попробуйте другое написание или «Добавить», затем «Импорт по ссылке».',
          ),
        );
      }
      return SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        sliver: SliverList.builder(
          itemCount: tracks.length,
          itemBuilder: (_, index) => _row(context, tracks[index]),
        ),
      );
    },
  );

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
                ? 'Остановить прослушивание'
                : 'Послушать «${found.title}»',
            onPressed: () => _toggle(found),
            icon: _loading == found.id
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(playing ? Icons.stop_rounded : Icons.play_arrow_rounded),
          ),
          const SizedBox(width: 4),
          const SizedBox(width: 8),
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
              tooltip: 'Заменить на «${found.title}»',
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
                  ? 'Уже добавлен'
                  : 'Добавить «${found.title}» в «${playlist.name}»',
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
