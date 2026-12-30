import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../../core/storage.dart';
import '../data/track_search.dart';
import '../domain/import.dart';
import '../domain/music.dart';
import 'music_cubit.dart';

/// Похожие песни на [seed], самые близкие впереди.
typedef WaveRadio = Future<List<MusicTrack>> Function(MusicTrack seed);

/// «Моя волна»: бесконечная очередь новых песен вперемешку со своими.
/// Новые живут только в очереди, в медиатеку их добавляет [like].
class MusicWave {
  MusicWave(this.music, File file) : _store = JsonStore(file);
  final MusicCubit music;
  final JsonStore _store;
  WaveRadio radio = TrackSearch.radio;

  /// Сколько ждать остальные радио, когда ответили два.
  Duration patience = const Duration(seconds: 3);

  final loading = ValueNotifier(false);

  /// Почему волна не началась, по-русски и по-английски.
  final error = ValueNotifier<(String, String)?>(null);

  // Последние прослушанные треки медиатеки, свежие впереди.
  List<String> _played = [];
  // Прозвучавшие песни вернутся, когда их вытеснят новые; пропущенные — нет.
  Set<String> _heard = {};
  Set<String> _hidden = {};
  Map<String, int> _skips = {};
  StreamSubscription<MusicState>? _subscription;
  Future<void>? _saving;
  String? _counted;
  String? _extended;
  // Счётчик действий, на котором кончилась очередь: дальше решал пользователь?
  int? _waiting;

  /// Играла ли музыка, когда очередь кончилась.
  bool _resume = false;
  bool _closed = false;

  /// Подбирается продолжение. Кнопку волны это не занимает.
  bool extending = false;

  /// Номер волны: продолжение, которое подбирали для прежней, ей не нужно.
  int _run = 0;

  static const _seeds = 5;
  static const _batch = 25;

  static bool playing(MusicLibrary library) => library.playingID == waveMusicID;

  Future<void> load() async {
    if (_closed || _subscription != null) return;
    try {
      if (await _store.read() case final saved?) {
        // Копии сразу проверяют типы: иначе ошибка всплыла бы при подборе.
        final played = List<String>.from(saved['played'] as List);
        final heard = Set<String>.from(saved['heard'] as List);
        final hidden = Set<String>.from(saved['hidden'] as List);
        _skips = Map<String, int>.from(saved['skips'] as Map);
        _played = played;
        _heard = heard;
        _hidden = hidden;
      }
    } catch (_) {
      // Без памяти волна только хуже подбирает.
    }
    _subscription = music.stream.listen(_watch);
  }

  /// Возвращает незаконченную запись, если её надо дождаться.
  Future<void>? close() {
    _closed = true;
    unawaited(_subscription?.cancel());
    return _saving;
  }

  void _save() {
    final value = {
      'played': _played = _played.take(200).toList(),
      'heard': (_heard = _last(_heard, 500)).toList(),
      'hidden': (_hidden = _last(_hidden, 5000)).toList(),
      'skips': {..._skips},
    };
    final previous = _saving;
    _saving = () async {
      await previous;
      try {
        await _store.write(value);
      } catch (_) {
        // Память волны не важнее музыки.
      }
    }();
  }

  static Set<String> _last(Set<String> keys, int count) =>
      keys.skip(max(0, keys.length - count)).toSet();

  /// Начинает новую волну. Пока она подбирается, можно включить другое.
  Future<void> start() async {
    if (loading.value || _closed) return;
    final before = music.gestures;
    error.value = null;
    loading.value = true;
    try {
      final tracks = await _pick();
      if (_closed) return;
      if (tracks.isEmpty) {
        error.value = (
          'Ничего нового не нашлось. Попробуйте ещё раз.',
          'Nothing new found. Try again.',
        );
        return;
      }
      // Пока подбирали, пользователь поставил паузу или включил другое.
      if (music.gestures != before) return;
      _run++;
      extending = false;
      _extended = null;
      await music.playWave(tracks);
    } catch (_) {
      if (!_closed) {
        error.value = (
          'YouTube Music не ответил. Волне нужен интернет.',
          'YouTube Music did not respond. The wave needs internet.',
        );
      }
    } finally {
      if (!_closed) loading.value = false;
    }
  }

  /// Добавляет песню в медиатеку: дальше волна ищет и похожее на неё.
  Future<void> like(MusicTrack track) async {
    await music.accept([track], playlistID: allMusicID, onTop: true);
    _skips.remove(_artist(track));
    _remember(track.id);
    _save();
  }

  /// Пользователь переключил песню волны, прослушав [position] секунд.
  void skipped(MusicTrack track, double position) {
    if (music.repository.library.tracks.any((t) => t.id == track.id)) {
      // Своя песня только отдыхает: позже она вернётся.
      _heard.addAll(songKeys(track));
      _save();
      return;
    }
    final keys = songKeys(track);
    // На последней песне «Дальше» нажимают не раз.
    if (_hidden.containsAll(keys)) return;
    _hidden.addAll(keys);
    // Дослушанная почти до конца песня не говорит против исполнителя.
    if (position < _enough(track)) {
      _skips.update(_artist(track), (n) => n + 1, ifAbsent: () => 1);
    }
    _save();
  }

  static double _enough(MusicTrack track) => min(30, track.duration / 2);

  void _remember(String id) => _played = [id, ..._played.where((o) => o != id)];

  void _watch(MusicState state) {
    final library = state.library;
    final id = library.trackID;
    if (id == null) return;
    if (state.playing && id != _counted) {
      final track = library.queued(id);
      if (track != null && state.position >= _enough(track)) {
        _counted = id;
        if (library.tracks.any((t) => t.id == id)) {
          _remember(id);
        } else {
          _heard.addAll(songKeys(track));
        }
        _save();
      }
    }
    if (!playing(library) || loading.value || extending || _extended == id) {
      return;
    }
    final index = library.wave.indexWhere((t) => t.id == id);
    if (library.wave.length - 1 - index > 5) return;
    // Неудачу повторит следующий трек, а не каждое обновление плеера.
    _extended = id;
    unawaited(_extend());
  }

  /// Очередь кончилась раньше, чем пришло продолжение: ждём его и играем
  /// дальше. Без сети новую попытку даёт следующее нажатие «Дальше» или Play.
  void ended({required bool playing}) {
    // Пока ждём, музыка молчит: повторное «Дальше» не означает паузу.
    _resume = playing || _resume && _waiting == music.gestures - 1;
    _waiting = music.gestures;
    if (!loading.value && !extending) unawaited(_extend());
  }

  Future<void> _extend() async {
    if (music.offline.value) return;
    final run = _run;
    extending = true;
    try {
      final tracks = await _pick();
      if (_closed || run != _run) return;
      await music.extendWave(tracks);
      if (_closed || run != _run || _waiting != music.gestures) return;
      _waiting = null;
      final library = music.repository.library;
      final index = library.wave.indexWhere((t) => t.id == library.trackID);
      if (playing(library) && index >= 0 && index + 1 < library.wave.length) {
        await music.resumeWave(library.wave[index + 1].id, playing: _resume);
      }
    } catch (_) {
      // Попробует следующий трек или конец очереди.
    } finally {
      if (run == _run) extending = false;
    }
  }

  Future<List<MusicTrack>> _pick() async {
    final library = music.state.library;
    final byID = {for (final track in library.tracks) track.id: track};
    final recent = _played.map((id) => byID[id]).nonNulls.take(30).toList()
      ..shuffle();
    final others = library.tracks.toList()..shuffle();
    // Одно место всегда за случайным треком: иначе волна замкнётся на недавнем.
    final seeds = {...recent.take(_seeds - 1), ...others}.take(_seeds).toList();
    Object? failure;
    final radios = <List<MusicTrack>>[];
    final ready = Completer<void>();
    void finish() {
      if (!ready.isCompleted) ready.complete();
    }

    // Двух ответов хватает для начала: медленные ждём недолго.
    Timer? late;
    unawaited(
      Future.wait([
        for (final seed in seeds)
          radio(seed).then(
            (tracks) {
              // Пустой ответ ничего не даёт: ждём остальные.
              if (tracks.isEmpty) return;
              radios.add(tracks);
              if (radios.length == 2) late = Timer(patience, finish);
            },
            onError: (Object error) {
              failure = error;
            },
          ),
      ]).whenComplete(finish),
    );
    await ready.future;
    late?.cancel();
    final answered = radios.toList();
    if (answered.isEmpty && failure != null) throw failure!;
    final queued = {
      ..._heard,
      if (playing(library))
        for (final track in library.wave) ...songKeys(track),
    };
    return blend(
      mix(
        answered,
        library: library,
        avoid: {...queued, ..._hidden},
        skips: _skips,
      ),
      familiar(
        answered,
        library: library,
        avoid: queued,
        // Недавнее отдыхает, но не вся маленькая медиатека сразу.
        resting: {
          ?library.trackID,
          ..._played.take(min(100, library.tracks.length ~/ 2)),
        },
      ),
    );
  }

  static String _artist(MusicTrack track) =>
      track.artists.firstOrNull?.toLowerCase() ?? '';

  /// Песня под любым из её исполнителей: сервисы пишут их в разном порядке.
  static Set<String> songKeys(MusicTrack track) {
    final title = recordingTitle(searchTitle(track.title), track.artists);
    return {
      for (final artist in track.artists) '$title\n${artist.toLowerCase()}',
    };
  }

  /// Свои песни, которые [radios] тоже считают похожими: они подходят к новым.
  static List<MusicTrack> familiar(
    List<List<MusicTrack>> radios, {
    required MusicLibrary library,
    Set<String> avoid = const {},
    Set<String> resting = const {},
  }) {
    final own = {
      for (final track in library.tracks)
        if (!resting.contains(track.id))
          for (final key in songKeys(track)) key: track,
    };
    final scores = <MusicTrack, double>{};
    for (final radio in radios) {
      for (final (rank, song) in radio.indexed) {
        final keys = songKeys(song);
        if (keys.any(avoid.contains)) continue;
        final track = keys.map((key) => own[key]).nonNulls.firstOrNull;
        if (track == null) continue;
        scores[track] = (scores[track] ?? 0) + 1 / (rank + 10);
      }
    }
    return scores.keys.toList()
      ..sort((a, b) => scores[b]!.compareTo(scores[a]!));
  }

  /// После двух новых песен идёт своя. Если рядом тот же исполнитель, она
  /// ждёт следующей песни. Без новых волна играет одни свои.
  static List<MusicTrack> blend(List<MusicTrack> fresh, List<MusicTrack> own) {
    if (fresh.isEmpty) return own.take(_batch).toList();
    final rest = own.toList();
    final result = <MusicTrack>[];
    var since = 0;
    for (final (i, track) in fresh.indexed) {
      result.add(track);
      if (++since < 2) continue;
      final near = {
        for (final other in result.skip(result.length - 2)) _artist(other),
        if (i + 1 < fresh.length) _artist(fresh[i + 1]),
      };
      final index = rest.indexWhere((t) => !near.contains(_artist(t)));
      if (index < 0) continue;
      result.add(rest.removeAt(index));
      since = 0;
    }
    return result;
  }

  /// Смешивает [radios]: чем больше списков и чем выше в них песня, тем раньше
  /// она в волне. Знакомых песен нет, исполнитель не повторяется подряд.
  static List<MusicTrack> mix(
    List<List<MusicTrack>> radios, {
    required MusicLibrary library,
    Set<String> avoid = const {},
    Map<String, int> skips = const {},
  }) {
    final known = {
      ...avoid,
      for (final track in library.tracks) ...songKeys(track),
    };
    final scores = <String, ({MusicTrack track, double score})>{};
    for (final radio in radios) {
      final counted = <String>{};
      for (final (rank, track) in radio.indexed) {
        final keys = songKeys(track);
        // Часовые сборники и заставки — не песни.
        if (keys.isEmpty ||
            keys.any(known.contains) ||
            track.duration < 45 ||
            track.duration > 900) {
          continue;
        }
        final key = keys.firstWhere(
          scores.containsKey,
          orElse: () => keys.first,
        );
        if (!counted.add(key)) continue;
        final score = pow(0.5, skips[_artist(track)] ?? 0) / (rank + 10);
        final old = scores[key];
        scores[key] = (
          track: old?.track ?? track,
          score: (old?.score ?? 0) + score,
        );
      }
    }
    final rest = scores.values.toList()
      ..sort((a, b) => b.score.compareTo(a.score));
    final result = <MusicTrack>[];
    while (rest.isNotEmpty && result.length < _batch) {
      final near = {
        for (final track in result.skip(max(0, result.length - 3)))
          _artist(track),
      };
      final index = rest.indexWhere((s) => !near.contains(_artist(s.track)));
      result.add(rest.removeAt(max(0, index)).track);
    }
    return result;
  }
}
