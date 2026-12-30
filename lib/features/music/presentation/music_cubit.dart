import 'dart:async';
import 'dart:math';
import 'dart:io';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../../core/audio.dart';
import '../../../core/storage.dart';
import '../data/music_process.dart';
import '../data/music_repository.dart';
import '../data/music_bands.dart';
import '../data/music_waveform.dart';
import '../data/online_audio.dart';
import '../data/track_search.dart';
import '../data/playlist_offer.dart';
import '../domain/import.dart';
import '../domain/music.dart';
import '../domain/library_replica.dart';
import 'wave.dart';

class MusicState {
  MusicState({
    required this.library,
    this.playing = false,
    this.position = 0,
    this.loading = false,
    this.importing = false,
    this.error,
  });
  final MusicLibrary library;
  final bool playing;

  /// Играет или готовится: нажатие должно ставить на паузу.
  bool get active => playing || loading;
  final double position;
  final bool loading;
  final bool importing;
  final String? error;
}

class MusicCubit extends Cubit<MusicState> {
  MusicCubit(this.repository, {this.waveformFactory = MusicWaveform.new})
    : super(MusicState(library: repository.library)) {
    _timer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_playing) _run(_savePosition);
    });
  }

  AudioHandle? _output;
  AudioHandle get _audio {
    if (_output case final output?) return output;
    final output = _output = repository.audioFactory();
    _subscriptions.add(
      output.positions.listen((value) {
        _position = value.inMicroseconds / Duration.microsecondsPerSecond;
        _publish();
      }, onError: _audioError),
    );
    _subscriptions.add(
      output.completions.listen(
        (_) => _run(() => _next(automatic: true)),
        onError: _audioError,
      ),
    );
    _subscriptions.add(output.errors.listen(_audioError));
    return output;
  }

  final MusicRepository repository;
  late final wave = MusicWave(
    this,
    File(p.join(repository.directory.parent.path, 'Wave.json')),
  );
  final MusicWaveform Function() waveformFactory;
  final _visualization = ValueNotifier<List<double>?>(null);
  ValueListenable<List<double>?> get visualization => _visualization;
  MusicWaveform? _waveform;
  String? _waveformPath;
  Timer? _visualizationTimer;
  final _visualizationClock = Stopwatch();
  bool _visualizationVisible = true;
  bool _trayVisualizationEnabled = false;

  void setTrayVisualizationEnabled(bool enabled) {
    if (isClosed || _trayVisualizationEnabled == enabled) return;
    _trayVisualizationEnabled = enabled;
    _syncVisualization(state);
  }

  void setVisualizationVisible(bool visible) {
    if (isClosed || _visualizationVisible == visible) return;
    _visualizationVisible = visible;
    _visualizationClock
      ..reset()
      ..start();
    _syncVisualization(state);
  }

  @override
  void onChange(Change<MusicState> change) {
    super.onChange(change);
    final next = change.nextState;
    if (next.position != state.position ||
        next.playing != state.playing ||
        next.library.trackID != state.library.trackID) {
      _visualizationClock
        ..reset()
        ..start();
    }
    _syncVisualization(next);
  }

  void _syncVisualization(MusicState next) {
    final track = next.library.queued(next.library.trackID);
    final path = track == null ? null : repository.audioPath(track);
    if (path != _waveformPath) {
      _waveform?.cancel();
      _waveform = null;
      _waveformPath = path;
    }
    if ((_visualizationVisible || _trayVisualizationEnabled) &&
        next.playing &&
        path != null) {
      _waveform ??= waveformFactory()..load(path);
      _visualizationTimer ??= Timer.periodic(
        const Duration(milliseconds: 50),
        (_) => _updateVisualization(),
      );
    } else {
      _waveform?.cancel();
      _waveform = null;
      _visualizationTimer?.cancel();
      _visualizationTimer = null;
      _visualizationClock.stop();
      _visualization.value = null;
    }
  }

  double get _visualizationPosition =>
      state.position +
      (_visualizationClock.elapsedMicroseconds / 1000000).clamp(0, 0.25);

  bool get _reactToAudio => state.playing && outputVolume > 0;

  MusicBands get coverBands => _reactToAudio
      ? _waveform?.bandsAt(_visualizationPosition) ?? silentBands
      : silentBands;

  double get coverPulse {
    if (!_reactToAudio) return 0;
    return _waveform?.pulse(_visualizationPosition) ?? 0;
  }

  void _updateVisualization() {
    final waveform = _waveform;
    _visualization.value = waveform == null || waveform.levels.isEmpty
        ? null
        : waveform.bars(_visualizationPosition, state.library.volume * _master);
  }

  /// Включён режим «Только скачанное».
  ValueListenable<bool> get offline => repository.online.offline;

  /// Трек не загрузился из-за связи: пора предложить скачанное.
  final networkLost = ValueNotifier(false);

  // ponytail: пропавшие файлы ищутся при включении режима и при запуске;
  // дошедший позже по обмену появится после следующего включения.
  Set<String> _lost = const {};

  bool onDevice(MusicTrack track) => track.online
      ? repository.online.cached.value.contains(track.id)
      : !_lost.contains(track.id);

  /// То, что можно показать и включить в нынешнем режиме.
  List<MusicTrack> visible(List<MusicTrack> tracks) =>
      offline.value ? tracks.where(onDevice).toList() : tracks;

  Future<void> setOffline(bool value) {
    // Ожидающая сети волна уже не нужна.
    if (value) _gestures++;
    return _run(() async {
      if (value) _lost = await repository.lostFiles();
      await repository.online.setOffline(value);
      networkLost.value = false;
      _remaining = [];
      _history = [];
    });
  }

  /// Очередь без недоступного; текущий трек остаётся точкой отсчёта.
  List<String> _queueIDs(MusicLibrary library) => offline.value
      ? [
          for (final track in library.tracksIn(library.playingID))
            if (track.id == library.trackID || onDevice(track)) track.id,
        ]
      : library.playlist(library.playingID)?.trackIDs ?? const [];

  final List<StreamSubscription<dynamic>> _subscriptions = [];
  final Random _random = Random();
  Timer? _timer;
  Future<void> _tail = Future.value();
  String? _loaded;
  String? _fetching;
  int _fetchRevision = 0;
  (String, String?)? _prefetched;
  int _prefetchRevision = 0;
  // Очередь сама дошла до трека: ненайденные записи можно пропустить.
  bool _advanced = false;
  int _skipped = 0;
  bool _playing = false;
  bool _intent = false;
  // Общая пауза сохраняет намерение воспроизвести трек.
  bool get wantsPlayback => _intent;
  bool _allowed = true;
  bool get allowed => _allowed;
  bool _importing = false;
  double _master = 0.7;
  double _sleepGain = 1;
  bool Function()? onTrackEnd;

  Future<void> setSleepGain(double gain) => _run(() async {
    _sleepGain = gain;
    await _output?.setVolume(repository.library.volume * _master * gain);
  });

  /// Итоговая громкость музыки, общая с прослушиванием найденных треков.
  double get outputVolume => state.library.volume * _master * _sleepGain;

  // Пауза, звонок или смена аудиовыхода касаются и звука мимо очереди.
  final _silenced = StreamController<void>.broadcast(sync: true);
  Stream<void> get silenced => _silenced.stream;
  bool _audible = true;
  double _position = 0;
  double? _pendingVolume;
  int _volumeRevision = 0;
  String? _error;
  String? _storageError;
  String? get storageError => _storageError;
  List<String> _remaining = [];
  List<String> _history = [];
  void Function()? onUserPlay;

  void _publish({bool loading = false}) {
    if (!isClosed) {
      emit(
        MusicState(
          library: _pendingVolume == null
              ? repository.library
              : repository.library.copyWith(volume: _pendingVolume),
          playing: _playing,
          position: _position,
          // И между треками: приняв паузу, Android не вернёт звук из фона.
          loading: loading || _intent && _allowed && !_playing,
          importing: _importing,
          error: _error ?? _storageError,
        ),
      );
    }
  }

  Future<void> _transaction(Future<void> Function() action) {
    final future = _tail.then((_) async {
      if (isClosed) throw StateError('Приложение закрыто');
      try {
        await action();
      } finally {
        _publish();
        _refreshPrefetch();
      }
    });
    _tail = future.catchError((Object _) {});
    return future;
  }

  /// Растёт, когда музыкой управляет пользователь, а не сама очередь.
  int get gestures => _gestures;
  int _gestures = 0;
  Future<void> _byUser(Future<void> Function() action) {
    _gestures++;
    return _run(action);
  }

  Future<void> _run(Future<void> Function() action) => _transaction(() async {
    _error = null;
    try {
      await action();
    } catch (error) {
      _error = '$error';
    }
  });

  void _audioError(Object error, [StackTrace? stack]) {
    _run(() async {
      _intent = false;
      _playing = false;
      await _output?.pause();
      throw StateError('Ошибка чтения аудио: $error');
    });
  }

  Future<void> initialize() => _run(() async {
    try {
      await repository.initialize();
    } catch (error) {
      _storageError = '$error';
      rethrow;
    }
    _position = min(
      repository.library.position,
      repository.library.queued(repository.library.trackID)?.duration ?? 0,
    );
    if (offline.value) _lost = await repository.lostFiles();
    await wave.load();
  });

  Future<void> select(String id) => _run(() async {
    if (id != waveMusicID && repository.library.playlist(id) != null) {
      await repository.commit(repository.library.copyWith(selectedID: id));
    }
  });
  Future<void> savePlaylist(String name, {String? id}) => _run(() async {
    if (_importing) return;
    final clean = checkedName(name);
    final library = repository.library;
    final playlist = MusicPlaylist(id: id ?? const Uuid().v4(), name: clean);
    await repository.commit(
      library.copyWith(
        playlists: id == null
            ? [...library.playlists, playlist]
            : library.playlists
                  .map((p) => p.id == id ? p.copyWith(name: clean) : p)
                  .toList(),
        selectedID: id ?? playlist.id,
      ),
    );
  });

  Future<void> deletePlaylist(String id) => _run(() async {
    if (_importing) return;
    final library = repository.library;
    if (library.playingID == id) await _reset();
    final remaining = library.playlists.where((p) => p.id != id).toList();
    await repository.commit(
      library.copyWith(
        playlists: remaining,
        selectedID: library.selectedID == id ? allMusicID : library.selectedID,
        playingID: library.playingID == id ? null : library.playingID,
        trackID: library.playingID == id ? null : library.trackID,
        position: library.playingID == id ? 0 : library.position,
      ),
    );
    _remaining = [];
    _history = [];
  });
  Future<void> removeTrack(String id, String playlistID) =>
      removeTracks({id}, playlistID: playlistID);
  Future<void> editTracks(
    Set<String> ids, {
    String? title,
    String? artist,
    List<String>? artists,
  }) => _run(() async {
    if (_importing) return;
    final library = repository.library;
    final playingArtist = library.artists.any(
      (a) => artistMusicID(a) == library.playingID,
    );
    await repository.commit(
      library.copyWith(
        playingID: playingArtist && ids.contains(library.trackID)
            ? allMusicID
            : library.playingID,
        tracks: [
          for (final track in library.tracks)
            ids.contains(track.id)
                ? track.copyWith(
                    title: title == null ? null : checkedName(title),
                    artist: artist?.trim(),
                    artists: artists,
                  )
                : track,
        ],
      ),
    );
    if (artist != null || artists != null) {
      _remaining = [];
      _history = [];
    }
  });

  Future<void> addToPlaylist(Set<String> ids, String playlistID) =>
      _run(() async {
        if (_importing) return;
        final library = repository.library;
        if (!library.isSavedPlaylist(playlistID)) return;
        final valid = library.tracks
            .where((t) => ids.contains(t.id))
            .map((t) => t.id);
        await repository.commit(
          library.copyWith(
            playlists: [
              for (final p in library.playlists)
                p.id == playlistID
                    ? p.copyWith(trackIDs: {...p.trackIDs, ...valid}.toList())
                    : p,
            ],
          ),
        );
      });

  /// Новый плейлист сразу с треком. Открытый список остаётся на экране.
  /// Возвращает false, если плейлист создать не удалось.
  Future<bool> createPlaylistWith(String trackID, String name) async {
    var created = false;
    await _run(() async {
      if (_importing) return;
      final library = repository.library;
      final playlist = MusicPlaylist(
        id: const Uuid().v4(),
        name: checkedName(name),
        trackIDs: [?library.track(trackID)?.id],
      );
      await repository.commit(
        library.copyWith(playlists: [...library.playlists, playlist]),
      );
      created = true;
    });
    return created;
  }

  /// Сердечко: первое нажатие заводит плейлист [name].
  /// Нажатия идут по очереди: два быстрых завели бы два плейлиста.
  Future<void> toggleLike(String trackID, {required String name}) =>
      _liking = _liking.then((_) async {
        final liked = repository.library.liked;
        if (liked == null) {
          await createPlaylistWith(trackID, name);
        } else if (liked.trackIDs.contains(trackID)) {
          await removeTrack(trackID, liked.id);
        } else {
          await addToPlaylist({trackID}, liked.id);
        }
      });
  Future<void> _liking = Future.value();

  Future<void> artistPlaylist(String artist) => _run(() async {
    if (_importing) return;
    final library = repository.library;
    final playlist = MusicPlaylist(
      id: const Uuid().v4(),
      name: checkedName(artist),
      trackIDs: library.tracks
          .where((t) => t.artists.contains(artist))
          .map((t) => t.id)
          .toList(),
    );
    await repository.commit(
      library.copyWith(
        playlists: [...library.playlists, playlist],
        selectedID: playlist.id,
      ),
    );
  });

  Future<void> removeTracks(
    Set<String> ids, {
    String? playlistID,
  }) => _run(() async {
    if (_importing) return;
    final library = repository.library;
    if (playlistID != null && !library.isSavedPlaylist(playlistID)) return;
    final stops =
        ids.contains(library.trackID) &&
        (playlistID == null || playlistID == library.playingID);
    if (stops) await _reset();
    final removed = library.tracks.where((t) => ids.contains(t.id)).toList();
    await repository.commit(
      library.copyWith(
        tracks: playlistID == null
            ? library.tracks.where((t) => !ids.contains(t.id)).toList()
            : null,
        playlists: [
          for (final p in library.playlists)
            if (playlistID == null || p.id == playlistID)
              p.copyWith(
                trackIDs: p.trackIDs.where((id) => !ids.contains(id)).toList(),
              )
            else
              p,
        ],
        wave: playlistID == null
            ? library.wave.where((t) => !ids.contains(t.id)).toList()
            : null,
        trackID: stops ? null : library.trackID,
        position: stops ? 0 : library.position,
      ),
    );
    if (playlistID == null) await repository.moveToTrash(removed);
    _remaining = [];
    _history = [];
  });

  /// Отдаёт онлайн-треки другому сервису: новый ключ, прежние места и звук.
  Future<void> rekeyOnline(Map<String, MusicTrack> next) => _run(() async {
    if (_importing || next.isEmpty) return;
    final library = repository.library;
    String swap(String id) => next[id]?.id ?? id;
    if (_loaded case final loaded?) _loaded = swap(loaded);
    _remaining = [];
    _history = [];
    _prefetched = null;
    await _commitAccepted(
      library.copyWith(
        tracks: {
          for (final track in library.tracks)
            swap(track.id): next[track.id] ?? track,
        }.values.toList(),
        playlists: [
          for (final list in library.playlists)
            list.copyWith(trackIDs: {...list.trackIDs.map(swap)}.toList()),
        ],
        wave: [for (final track in library.wave) next[track.id] ?? track],
        trackID: library.trackID == null ? null : swap(library.trackID!),
      ),
      replaced: next.keys.toSet(),
      moved: {for (final MapEntry(:key, :value) in next.entries) key: value.id},
    );
    for (final track in library.tracks) {
      if (next[track.id] case final other?) {
        await repository.online.moveChoice(track.id, other.id);
        await repository.online.adopt(other, [track]);
      }
    }
  });

  Future<List<({MusicTrack keep, MusicTrack drop})>> findDuplicates() async {
    final pairs = duplicateTracks(
      repository.library.tracks,
      lost: await repository.lostFiles(),
      copies: repository.copies.of,
    );
    // Подобранную вручную запись молча не выбрасываем.
    return pairs.where((p) => !repository.online.hasChoice(p.drop)).toList();
  }

  /// Кому сообщить об объединённых копиях: синхронизации сервисов.
  final onMerged =
      <Future<void> Function(List<({MusicTrack keep, MusicTrack drop})>)>[];

  /// Убирает вторую копию из пары: оставшийся трек встаёт на её место во всех
  /// плейлистах. Синхронизация и импорт узнают убранную копию по той же
  /// [sameRecording], а скачанный файл — ещё и по ключу.
  Future<void> mergeDuplicates(
    List<({MusicTrack keep, MusicTrack drop})> pairs,
  ) => _run(() async {
    if (_importing) throw StateError('Дождитесь окончания импорта');
    final library = repository.library;
    // Пока открыт диалог, медиатека могла измениться: убираем только то, что
    // и сейчас дубль той же записи, и берём нынешние названия.
    final confirmed = {for (final (:keep, :drop) in pairs) (keep.id, drop.id)};
    final valid = [
      for (final pair in await findDuplicates())
        if (confirmed.contains((pair.keep.id, pair.drop.id))) pair,
    ];
    if (valid.isEmpty) {
      throw StateError('Медиатека изменилась. Откройте список дублей снова.');
    }
    final swaps = {for (final pair in valid) pair.drop.id: pair.keep.id};
    final keys = <String, List<String>>{};
    for (final pair in valid.where((p) => !p.keep.online)) {
      (keys[pair.keep.id] ??= []).add(
        pair.drop.sourceID!.substring('online:'.length),
      );
    }
    final merged = <String, MusicTrack>{};
    for (final (:keep, :drop) in valid) {
      final track = merged[keep.id] ?? library.track(keep.id)!;
      merged[keep.id] = mergedTrack(track, drop);
    }
    String swap(String id) => swaps[id] ?? id;
    final stops = swaps.containsKey(library.trackID);
    if (stops) await _reset();
    await _commitAccepted(
      library.copyWith(
        tracks: [
          for (final track in library.tracks)
            if (!swaps.containsKey(track.id))
              (merged[track.id] ?? track).withSources(
                keys[track.id] ?? const [],
              ),
        ],
        playlists: [
          for (final list in library.playlists)
            list.copyWith(trackIDs: {...list.trackIDs.map(swap)}.toList()),
        ],
        wave: {
          for (final track in library.wave)
            swap(track.id): merged[swap(track.id)] ?? track,
        }.values.toList(),
        trackID: library.trackID == null ? null : swap(library.trackID!),
        position: stops ? 0 : library.position,
      ),
      replaced: swaps.keys.toSet(),
    );
    for (final pair in valid) {
      repository.online.cancel(pair.drop.id);
      await repository.online.remove(pair.drop);
    }
    await repository.copies.merge(valid);
    for (final listener in onMerged) {
      await listener(valid);
    }
    _remaining = [];
    _history = [];
    _prefetched = null;
  });

  /// Ставит найденную запись на место онлайн-трека, дубль сливается с ним.
  /// Ключ Spotify остаётся прежним, чтобы повторный импорт не вернул трек.
  /// Запись каталога уступает место целиком: её ключ означает другой звук.
  Future<bool> replaceOnline(String id, MusicTrack found) async {
    var done = false;
    await _run(() async {
      if (_importing) throw StateError('Дождитесь окончания импорта');
      // Готовый файл прежней записи затёр бы выбранную.
      if (_saves.containsKey(id)) {
        throw StateError('Дождитесь окончания загрузки');
      }
      final library = repository.library;
      final old = library.track(id);
      if (old == null || !old.online) {
        throw StateError('Этого онлайн-трека больше нет в медиатеке');
      }
      if (found.id == id) {
        done = true;
        return;
      }
      final key = old.sourceID!.substring('online:'.length);
      final imported = key.startsWith('spotify:');
      final same = TrackSearch.inLibrary(
        found,
        library.copyWith(
          tracks: library.tracks.where((t) => t.id != id).toList(),
        ),
        lost: await repository.lostFiles(),
      );
      final MusicTrack result;
      final MusicTrack? removed;
      if (!imported) {
        result = same ?? found;
        removed = old;
      } else if (same != null && !same.online) {
        result = same.withSources([key]);
        removed = old;
      } else {
        result = MusicTrack.online(
          key: key,
          title: found.title,
          artists: found.artists,
          duration: found.duration,
        );
        // Онлайн-трек хранит один ключ. Второй трек из Spotify не сливаем:
        // без своего ключа он вернулся бы при следующем импорте.
        removed = same?.sourceID?.startsWith('online:spotify:') ?? true
            ? null
            : same;
      }
      // Дубль звучит дальше: меняется только его место в медиатеке.
      final stops = library.trackID == id;
      if (stops) await _reset();
      if (!imported) {
        repository.online.cancel(id);
      } else if (removed == old) {
        await repository.online.remove(old);
      } else {
        await repository.online.adopt(result, [found, ?removed]);
        await repository.online.choose(result, found.sourceID!);
      }
      String swap(String other) =>
          other == id || other == removed?.id ? result.id : other;
      // Выбранная запись занимает место прежней, а не место своего дубля.
      List<String> placed(List<String> ids) {
        final replaces = ids.contains(id);
        return [
          for (final other in ids)
            if (other == id || swap(other) != result.id)
              swap(other)
            else if (!replaces)
              result.id,
        ];
      }

      if (_loaded case final loaded?) _loaded = swap(loaded);
      await _commitAccepted(
        library.copyWith(
          tracks: [
            for (final track in library.tracks)
              if (track.id == id)
                result
              else if (swap(track.id) != result.id)
                track,
          ],
          playlists: [
            for (final list in library.playlists)
              list.copyWith(trackIDs: placed(list.trackIDs)),
          ],
          wave: [
            for (final track in library.wave)
              swap(track.id) == result.id ? result : track,
          ],
          trackID: library.trackID == null ? null : swap(library.trackID!),
          position: stops ? 0 : library.position,
        ),
        replaced: {id, ?removed?.id},
      );
      // Если сменился только источник звука, песня и её копии прежние.
      if (result.title != old.title ||
          result.duration != old.duration ||
          !listEquals(result.artists, old.artists)) {
        await repository.copies.retain(id, recordingOf(result));
      }
      if (removed != null) {
        // Подобранная вручную запись может быть и другой песней.
        if (sameRecording(
          recordingOf(result),
          recordingOf(removed),
          sameService: false,
        )) {
          await repository.copies.merge([(keep: result, drop: removed)]);
        } else {
          await repository.copies.keepOnly({
            for (final track in repository.library.tracks) track.id,
          });
        }
        for (final listener in onMerged) {
          await listener([(keep: result, drop: removed)]);
        }
      }
      _remaining = [];
      _history = [];
      _prefetched = null;
      done = true;
    });
    return done;
  }

  Future<void> reorder(String playlistID, int from, int to) => _run(() async {
    if (_importing) return;
    final library = repository.library;
    final playlist = library.playlist(playlistID);
    if (playlist == null ||
        from < 0 ||
        from >= playlist.trackIDs.length ||
        to < 0 ||
        to > playlist.trackIDs.length) {
      return;
    }
    final ids = [...playlist.trackIDs];
    if (to > from) to--;
    ids.insert(to, ids.removeAt(from));
    await repository.commit(
      library.copyWith(
        playlists: library.playlists
            .map((p) => p.id == playlistID ? p.copyWith(trackIDs: ids) : p)
            .toList(),
      ),
    );
    _remaining = [];
    _history = [];
  });

  void setImporting(bool value) {
    _importing = value;
    _publish();
  }

  Future<int> applyLibrary(
    LibraryVersions remote,
    Map<String, File> verified,
    Set<String> unavailable,
    void Function() check,
  ) async {
    var missing = 0;
    await _transaction(() async {
      if (_importing || _storageError != null) {
        throw StateError('Library unavailable');
      }
      final old = repository.library;
      final merged = repository.versions.merge(remote);
      var next = merged.materialize(old);
      final ids = next.tracks.map((t) => t.id).toSet();
      final deleted = old.tracks.where((t) => !ids.contains(t.id)).toList();
      for (final track in next.tracks) {
        check();
        final target = repository.pathFor(track);
        final staged = verified[track.id];
        if (staged != null) {
          await staged.rename(target);
        } else if (!track.online &&
            (unavailable.contains(track.id) ||
                await FileSystemEntity.type(target, followLinks: false) !=
                    FileSystemEntityType.file)) {
          missing++;
        }
      }
      check();
      if (identical(merged, repository.versions)) return;
      if (old.trackID != null && next.trackID == null) await _reset();
      // На другом устройстве выбрали иную запись: прежний звук не подходит.
      final replaced = [
        for (final track in next.tracks.where((t) => t.online))
          if (old.track(track.id) != null &&
              merged.replacedSince(repository.versions, track.id))
            track,
      ];
      final restarts = replaced.any((t) => t.id == next.trackID);
      if (restarts) next = next.copyWith(position: 0);
      await repository.commitVersions(next, merged);
      if (restarts) _position = 0;
      _remaining = [];
      _history = [];
      _prefetched = null;
      await repository.moveToTrash(deleted);
      for (final track in replaced) {
        final current = track.id == _loaded || track.id == _fetching;
        final intent = _intent;
        if (current) await _reset();
        await repository.online.reset(track);
        if (!current) continue;
        _intent = intent;
        try {
          await _start();
        } catch (error) {
          // Сбой плеера не отменяет уже принятую медиатеку.
          _error = '$error';
        }
      }
    });
    return missing;
  }

  Future<void> restoreDeleted(String id) => _transaction(() async {
    if (!repository.versions.deleted.contains(id)) return;
    final track = repository.versions.track(id);
    final file = repository.trashed(track);
    if (!await repository.matches(file, id)) throw StateError('Missing audio');
    final old = repository.library;
    final versions = repository.versions.changed(
      old,
      old.copyWith(tracks: [...old.tracks, track]),
    );
    await file.rename(repository.pathFor(track));
    try {
      await repository.commitVersions(versions.materialize(old), versions);
    } catch (_) {
      await File(repository.pathFor(track)).rename(file.path);
      rethrow;
    }
  });

  Future<void> emptyTrash() =>
      _transaction(() => repository.cleanTrash(all: true));

  Future<void> receivePlaylist(
    PlaylistOffer offer,
    Map<String, File> audio,
    PlaylistChoice choice,
    void Function() check, {
    String? sharedId,
  }) => _transaction(() async {
    check();
    if (_importing || _storageError != null) throw StateError('Library busy');
    final old = repository.library;
    final target = sharedId != null
        ? old.playlist(sharedId)
        : choice.action == PlaylistAction.copy
        ? null
        : choice.target;
    if (choice.action != PlaylistAction.copy &&
        (target == null || !old.playlists.contains(target))) {
      throw StateError('Playlist changed during preview');
    }
    final known = {for (final track in old.tracks) track.id: track};
    final added = <File, File>{};
    final replaced = <File, File>{};
    try {
      for (final track in offer.tracks) {
        check();
        final local = known.putIfAbsent(track.id, () => track);
        final draft = audio[track.id];
        if (draft == null) continue;
        final file = File(repository.pathFor(local));
        if (await repository.matches(file, track.id)) continue;
        final type = await FileSystemEntity.type(file.path, followLinks: false);
        if (type == FileSystemEntityType.file) {
          replaced[file] = await file.rename('${draft.path}.previous');
        } else if (type != FileSystemEntityType.notFound) {
          throw const FileSystemException('Invalid track path');
        }
        await draft.rename(file.path);
        added[file] = draft;
      }
      final playlist = MusicPlaylist(
        id: sharedId ?? target?.id ?? const Uuid().v4(),
        name: target?.name ?? offer.name,
        trackIDs: {
          if (choice.action == PlaylistAction.merge) ...target!.trackIDs,
          for (final t in offer.tracks) t.id,
        }.toList(),
      );
      check();
      await repository.commit(
        old.copyWith(
          tracks: known.values.toList(),
          playlists: [
            for (final item in old.playlists) item == target ? playlist : item,
            if (target == null) playlist,
          ],
          selectedID: playlist.id,
          playingID:
              target != null &&
                  old.playingID == target.id &&
                  !playlist.trackIDs.contains(old.trackID)
              ? allMusicID
              : old.playingID,
        ),
      );
      added.clear();
      final backups = replaced.values.toList();
      replaced.clear();
      for (final backup in backups) {
        await backup.delete();
      }
      _remaining = [];
      _history = [];
    } finally {
      for (final entry in added.entries) {
        if (await entry.key.exists()) await entry.key.rename(entry.value.path);
      }
      for (final entry in replaced.entries) {
        await entry.value.rename(entry.key.path);
      }
    }
  });

  Future<void> exportArchive(String path, {void Function()? check}) =>
      _transaction(() => repository.exportArchive(path, check: check));

  Future<void> importArchive(
    String path, {
    void Function()? check,
    Future<String> Function(String)? resolveArtist,
  }) => _transaction(
    () => repository.importArchive(
      path,
      check: check,
      resolveArtist: resolveArtist,
    ),
  );

  Future<int> importSharedAudio(List<File> files, String playlistID) async {
    if (state.importing) throw StateError('Import in progress');
    setImporting(true);
    final prepared = <MusicTrack>[];
    try {
      for (final file in files) {
        prepared.add(await repository.prepareFile(file.path));
      }
      final existing = state.library.tracks.map((t) => t.id).toSet();
      await accept(prepared, playlistID: playlistID);
      return prepared.map((t) => t.id).toSet().difference(existing).length;
    } catch (_) {
      await repository.discard(prepared);
      rethrow;
    } finally {
      if (!isClosed) setImporting(false);
    }
  }

  /// Скачивает онлайн-трек: дальше он играет из файла и не вытесняется.
  /// Своя загрузка вместо `online.fetch`: ту отменяет переключение треков.
  /// Повторный вызов ждёт ту же загрузку.
  Future<void> downloadOnline(MusicTrack track, {MusicProcess? worker}) =>
      _saves[track.id] ??= _download(track, worker ?? MusicProcess())
          .whenComplete(() {
            _saves.remove(track.id);
          });
  final _saves = <String, Future<void>>{};

  Future<void> _download(MusicTrack track, MusicProcess worker) async {
    final versions = repository.versions;
    final folder = await Directory.systemTemp.createTemp('walone-download-');
    try {
      final file = File(p.join(folder.path, track.filename));
      final online = repository.online;
      if (await online.ready(track)) {
        await online.file(track).copy(file.path);
      } else {
        final load = online.loader;
        if (load == null) {
          throw OnlineUnavailable('Загрузка онлайн-треков не подключена');
        }
        await load(track, file, worker);
      }
      await saveOnline(
        track,
        file,
        check: () {
          worker.check();
          // Синхронизация могла выбрать иную запись: загружен звук прежней.
          if (repository.library.track(track.id) != null &&
              repository.versions.replacedSince(versions, track.id)) {
            throw StateError('Запись заменили. Скачайте трек ещё раз');
          }
        },
      );
    } finally {
      await folder.delete(recursive: true);
    }
  }

  /// Ход скачивания плейлиста на телефоне; на компьютере его ведёт импорт.
  final downloads = ValueNotifier<({int done, int total})?>(null);
  MusicProcess? _downloading;
  void cancelDownloads() => _downloading?.cancel();

  /// Скачивает онлайн-треки по одному. Уже скачанное остаётся, поэтому
  /// остановленную загрузку продолжает повторный вызов.
  Future<({int saved, int failed, String? error})?> downloadAll(
    List<MusicTrack> tracks,
  ) async {
    final ids = [
      for (final track in tracks)
        if (track.online) track.id,
    ];
    if (_downloading != null || ids.isEmpty) return null;
    final worker = _downloading = MusicProcess();
    try {
      final result = await downloadEach(
        ids,
        worker,
        onStep: (done, _) => downloads.value = (done: done, total: ids.length),
      );
      return (
        saved: result.saved,
        failed: result.failures.length,
        error: switch (result.error) {
          StateError(:final message) => message,
          _ => null,
        },
      );
    } finally {
      _downloading = null;
      downloads.value = null;
    }
  }

  /// Общий цикл телефона и компьютера. `error` — то, что остановило загрузку
  /// или случилось с последним треком: отмена, лимит, диск или связь.
  Future<({int saved, List<String> failures, Object? error})> downloadEach(
    List<String> ids,
    MusicProcess worker, {
    required void Function(int done, MusicTrack track) onStep,
  }) async {
    var saved = 0, refused = 0;
    final failures = <String>[];
    Object? error;
    for (final (i, id) in ids.indexed) {
      // Один отказ бывает и у отдельной записи, два подряд — это уже связь.
      if (refused == 2) break;
      final track = repository.library.track(id);
      if (track == null || !track.online) continue;
      onStep(i, track);
      try {
        worker.check();
        await downloadOnline(track, worker: worker);
        saved++;
        refused = 0;
        error = null;
      } on ImportCancelled catch (stop) {
        error = stop;
        break;
      } on ImportRateLimited catch (stop) {
        error = stop;
        break;
      } on StorageFailure catch (stop) {
        error = stop;
        break;
      } on FileSystemException {
        error = StorageFailure();
        break;
      } catch (failure) {
        if (worker.cancelled) {
          error = ImportCancelled();
          break;
        }
        failures.add(failure is StateError ? failure.message : '$failure');
        final network = failure is ImportTemporaryFailure;
        refused = network ? refused + 1 : 0;
        error = network ? failure : null;
      }
    }
    return (saved: saved, failures: failures, error: error);
  }

  /// Ставит загруженный [file] на место онлайн-трека.
  Future<void> saveOnline(
    MusicTrack track,
    File file, {
    void Function()? check,
  }) async {
    final prepared = await repository.prepareFile(
      file.path,
      title: track.title,
      sourceID: track.sourceID!.substring('online:'.length),
      artists: track.artists,
    );
    void verify() {
      check?.call();
      // Пока файл грузился, трек могли удалить: возвращать его нельзя.
      if (repository.library.track(track.id) == null) {
        throw StateError('Этого онлайн-трека больше нет в медиатеке');
      }
    }

    try {
      verify();
      await repository.carryExtras(track, prepared);
      await accept(
        [prepared],
        playlistID: allMusicID,
        replacingOnline: track.id,
        // Удаление или замена могли уже стоять в очереди.
        check: verify,
      );
      // Без сети обложку уже не взять, поэтому недостающая загружается сразу.
      if (repository.library.track(prepared.id) case final saved?) {
        for (final large in [false, true]) {
          unawaited(
            repository.covers
                .request(saved, large: large)
                .whenComplete(() => repository.covers.release(saved)),
          );
        }
      }
      // Играющий файл не трогаем: плеер ещё читает его.
      if (repository.library.trackID != prepared.id) {
        await repository.online.remove(track);
      }
    } finally {
      await repository.discard([prepared]);
    }
  }

  // Файл той же записи встаёт на место онлайн-трека во всех плейлистах.
  Future<(MusicLibrary, Map<String, String>)> _replaceOnline(
    List<MusicTrack> tracks,
    String? replacing,
  ) async {
    final library = repository.library;
    // Запись без файла не лучше онлайн-трека, который можно слушать.
    final files = [
      for (final track in tracks)
        if (!track.online && await File(repository.pathFor(track)).exists())
          track,
    ];
    final sources = {
      for (final t in files)
        for (final key in t.sourceIDs) 'online:$key': t,
    };
    final swaps = {
      for (final track in library.tracks)
        if (track.online)
          track.id: ?(track.id == replacing
              ? files.singleOrNull
              : sources[track.sourceID]),
    };
    if (swaps.isEmpty) return (library, const <String, String>{});
    String? swap(String? id) => swaps[id]?.id ?? id;
    _loaded = swap(_loaded);
    _remaining = [];
    _history = [];
    final known = library.tracks.map((t) => t.id).toSet();
    final next = library.copyWith(
      tracks: [
        for (final track in library.tracks)
          if (swaps[track.id] case final file?) ...[
            // Правки названия и исполнителей пользователя сохраняются.
            if (known.add(file.id))
              file.copyWith(title: track.title, artists: track.artists),
          ] else
            track,
      ],
      wave: [for (final track in library.wave) swaps[track.id] ?? track],
      playlists: [
        for (final list in library.playlists)
          list.copyWith(
            trackIDs: {for (final id in list.trackIDs) swap(id)!}.toList(),
          ),
      ],
      trackID: swap(library.trackID),
    );
    return (
      next,
      {for (final MapEntry(:key, :value) in swaps.entries) key: value.id},
    );
  }

  /// Последняя смена ID у текущего трека: песня та же, другой только файл.
  ({String from, String to})? renamed;

  Future<void> _commitAccepted(
    MusicLibrary next, {
    Set<String> replaced = const {},
    Map<String, String> moved = const {},
  }) async {
    final previous = repository.library.trackID;
    // После замены онлайн-трека файлом подборка исполнителя может опустеть
    // или больше не содержать играющий трек.
    final selected = next.selectedID;
    if (selected != null &&
        !next.isSavedPlaylist(selected) &&
        (next.playlist(selected)?.trackIDs.isEmpty ?? true)) {
      next = next.copyWith(selectedID: allMusicID);
    }
    final playing = next.playlist(next.playingID);
    if (next.playingID != null && playing == null ||
        next.trackID != null &&
            !(playing?.trackIDs.contains(next.trackID) ?? false)) {
      next = next.copyWith(playingID: allMusicID);
    }
    if ((previous, next.trackID) case (final from?, final to?)
        when from != to) {
      renamed = (from: from, to: to);
    }
    await repository.commit(next, replaced: replaced, moved: moved);
    if (_fetching == null ||
        _fetching != previous ||
        next.trackID == previous) {
      return;
    }
    // Вместо искомого трека появился файл: ответ сети больше не нужен.
    repository.online.keepOnly(const {});
    _fetching = null;
    _fetchRevision++;
    try {
      await _start();
    } catch (error) {
      // Сбой плеера не отменяет уже сохранённый импорт.
      _error = '$error';
    }
  }

  // Импорт готовых файлов фиксируется одной транзакцией, в том числе при нарезке.
  Future<void> accept(
    List<MusicTrack> tracks, {
    String? playlistID,
    String? newPlaylistName,
    String? importPlaylistID,
    String? replacing,
    String? replacingOnline,
    bool repairMissingArtists = false,
    bool onTop = false,
    // Фоновое обновление не меняет открытый список и очередь.
    bool background = false,
    void Function()? check,
  }) => _transaction(() async {
    check?.call();
    final (library, moved) = await _replaceOnline(tracks, replacingOnline);
    final replaced = {
      if (replacingOnline != null && library.track(replacingOnline) == null)
        replacingOnline,
    };
    final known = {for (final t in library.tracks) t.id: t};
    for (final track in tracks) {
      final previous = known[track.id];
      if (previous == null ||
          repairMissingArtists &&
              previous.sourceID != null &&
              previous.sourceID == track.sourceID &&
              previous.artists.isEmpty &&
              track.artists.isNotEmpty) {
        known[track.id] = track;
      } else {
        known[track.id] = previous.withSources(track.sourceIDs);
      }
    }
    final accepted = tracks.map((t) => t.id).toSet();
    final all = onTop
        ? [
            for (final id in accepted)
              if (library.track(id) == null) known[id]!,
            for (final track in library.tracks) known[track.id]!,
          ]
        : known.values.toList();
    final id = playlistID ?? importPlaylistID ?? const Uuid().v4();
    if (id == allMusicID ||
        library.artists.any((a) => artistMusicID(a) == id)) {
      await _commitAccepted(
        library.copyWith(tracks: all),
        replaced: replaced,
        moved: moved,
      );
      return;
    }
    final existing = library.playlist(id);
    if (playlistID != null && existing == null) {
      throw StateError('Плейлист больше не существует');
    }
    final members = [...?existing?.trackIDs];
    if (replacing != null && !members.contains(replacing)) {
      throw StateError('Исходный трек больше не находится в плейлисте');
    }
    final insert = replacing == null
        ? (onTop ? 0 : members.length)
        : members.indexOf(replacing);
    if (replacing != null) members.remove(replacing);
    final additions = tracks
        .map((t) => t.id)
        .where((id) => !members.contains(id))
        .toSet()
        .toList();
    members.insertAll(insert, additions);
    final playlist = MusicPlaylist(
      id: id,
      name: existing?.name ?? checkedName(newPlaylistName ?? 'Импорт'),
      trackIDs: members,
    );
    final stops =
        replacing != null &&
        library.playingID == id &&
        library.trackID == replacing;
    if (stops) await _reset();
    if (!background) {
      _remaining = [];
      _history = [];
    }
    await _commitAccepted(
      library.copyWith(
        tracks: all,
        playlists: existing == null
            ? [...library.playlists, playlist]
            : library.playlists.map((p) => p.id == id ? playlist : p).toList(),
        selectedID:
            !background && (existing == null || importPlaylistID != null)
            ? id
            : library.selectedID,
        trackID: stops ? null : library.trackID,
        position: stops ? 0 : library.position,
      ),
      replaced: replaced,
      moved: moved,
    );
    _publish();
  });

  Future<void> configure({
    int? importLimit,
    double? volume,
    bool? shuffle,
    MusicRepeat? repeatMode,
  }) {
    if (isClosed || (volume != null && !volume.isFinite)) return Future.value();
    final nextVolume = volume?.clamp(0.0, 1.0);
    final revision = nextVolume == null ? null : ++_volumeRevision;
    if (nextVolume != null) {
      _pendingVolume = nextVolume;
      _publish();
    }
    return _run(() async {
      try {
        await repository.commit(
          repository.library.copyWith(
            importLimit: importLimit,
            volume: nextVolume,
            shuffle: shuffle,
            repeatMode: repeatMode,
          ),
        );
        if (shuffle != null) {
          _remaining = [];
          _history = [];
        }
        await _output?.setVolume(
          repository.library.volume * _master * _sleepGain,
        );
      } finally {
        if (revision != null && revision == _volumeRevision) {
          _pendingVolume = null;
        }
      }
    });
  }

  PlaybackPoint? get playbackPoint {
    final current = state;
    final track = current.library.queued(current.library.trackID);
    if (track == null ||
        !current.position.isFinite ||
        // Песен волны на другом устройстве нет.
        current.library.playingID == waveMusicID) {
      return null;
    }
    final point = (
      trackId: track.id,
      milliseconds: (current.position * 1000).floor(),
    );
    return point.fits(track) ? point : null;
  }

  /// До явного выбора пользователя удалённая позиция не влияет на плеер.
  Future<void> continueFrom(PlaybackPoint point) => _transaction(() async {
    final library = repository.library;
    final track = library.track(point.trackId);
    if (_importing ||
        _storageError != null ||
        track == null ||
        !point.fits(track) ||
        !track.online &&
            !await repository.matches(
              File(repository.pathFor(track)),
              track.id,
            )) {
      throw StateError('Track unavailable');
    }
    final playlist = library.playlist(library.playingID);
    final queue = playlist != null && playlist.trackIDs.contains(track.id)
        ? playlist.id
        : allMusicID;
    _error = null;
    _gestures++;
    onUserPlay?.call();
    await _reset();
    await repository.commit(
      library.copyWith(
        trackID: track.id,
        playingID: queue,
        position: point.seconds,
      ),
    );
    _remaining = [];
    _history = [];
    _position = point.seconds;
    _advanced = false;
    _intent = true;
    await _start();
  });

  Future<void> play({
    String? trackID,
    String? playlistID,
    bool fromQueue = false,
  }) => _byUser(() async {
    onUserPlay?.call();
    final library = repository.library;
    if (trackID != null && playlistID != null) {
      if (!(library.playlist(playlistID)?.trackIDs.contains(trackID) ??
          false)) {
        return;
      }
      if (fromQueue &&
          (library.playingID != playlistID ||
              !playbackQueue.contains(trackID))) {
        return;
      }
      if (library.trackID != trackID || library.playingID != playlistID) {
        await _reset();
        await repository.commit(
          library.copyWith(
            playingID: playlistID,
            trackID: trackID,
            position: 0,
          ),
        );
        if (fromQueue && library.shuffled) {
          final skip = _remaining.indexOf(trackID);
          if (library.repeatMode == MusicRepeat.playlist &&
              _remaining.length == _queueIDs(library).length - 1) {
            _history = [];
          }
          _history.add(library.trackID!);
          _history.addAll(_remaining.take(skip));
          _remaining.removeRange(0, skip + 1);
        } else {
          _remaining = [];
          _history = [];
        }
      }
    } else if (library.trackID == null || _unreachable(library)) {
      final list = library.trackID == null
          ? library.selectedID
          : library.playingID;
      final ids = [for (final t in visible(library.tracksIn(list))) t.id];
      if (ids.isEmpty) {
        if (offline.value) throw 'Здесь пока ничего не скачано';
        return;
      }
      if (library.trackID != null) await _reset();
      _remaining = [];
      _history = [];
      await repository.commit(
        library.copyWith(
          playingID: list,
          trackID: library.shuffled
              ? ids[_random.nextInt(ids.length)]
              : ids.first,
          position: 0,
        ),
      );
      _position = 0;
    }
    _advanced = false;
    _intent = true;
    await _start();
  });

  /// Текущий трек нельзя включить без сети.
  bool _unreachable(MusicLibrary library) {
    final track = library.queued(library.trackID);
    return offline.value && track != null && !onDevice(track);
  }

  Future<void> playWave(List<MusicTrack> tracks) => _run(() async {
    // Без сети новые песни не загрузятся, а нынешняя очередь пропала бы.
    if (tracks.isEmpty || offline.value) return;
    onUserPlay?.call();
    await _reset();
    _remaining = [];
    _history = [];
    await repository.commit(
      repository.library.copyWith(
        wave: tracks,
        playingID: waveMusicID,
        trackID: tracks.first.id,
        position: 0,
      ),
    );
    // Песни выбирал не пользователь: ненайденную запись можно пропустить.
    _advanced = true;
    _skipped = 0;
    _intent = true;
    await _start();
  });

  /// Переход к продолжению волны: ненайденное пропускается, как и в очереди,
  /// а пауза остаётся паузой.
  Future<void> resumeWave(String id, {required bool playing}) => _run(() async {
    if (repository.library.playingID != waveMusicID || offline.value) {
      return;
    }
    _advanced = true;
    _skipped = 0;
    _intent = playing;
    await _switch(id);
  });

  /// Продолжает волну. Далёкое прошлое уходит, чтобы очередь не росла.
  Future<void> extendWave(List<MusicTrack> tracks) => _run(() async {
    final library = repository.library;
    if (library.playingID != waveMusicID) return;
    final index = library.wave.indexWhere((t) => t.id == library.trackID);
    final kept = library.wave.skip(max(0, index - 50)).toList();
    final ids = kept.map((t) => t.id).toSet();
    await repository.commit(
      library.copyWith(wave: [...kept, ...tracks.where((t) => ids.add(t.id))]),
    );
  });

  Future<void> _start() async {
    final library = repository.library;
    final track = library.queued(library.trackID);
    if (!_allowed || !_intent || track == null) return;
    if (track.online &&
        _loaded != track.id &&
        !await repository.online.ready(track)) {
      _fetch(track);
      return;
    }
    try {
      if (_loaded != track.id) {
        final position = _position;
        _publish(loading: true);
        await _audio.load(repository.audioPath(track));
        _loaded = track.id;
        await _output?.seek(
          Duration(
            microseconds:
                (position.clamp(0, max(0, track.duration - 0.01)) * 1000000)
                    .round(),
          ),
        );
      }
      await _output?.setVolume(library.volume * _master * _sleepGain);
      await _audio.play();
      _playing = true;
      networkLost.value = false;
    } catch (_) {
      _playing = false;
      _intent = false;
      _loaded = null;
      rethrow;
    }
    _skipped = 0;
  }

  // Загрузка идёт вне очереди операций: пауза и переключение не ждут сеть.
  void _fetch(MusicTrack track) {
    if (_fetching == track.id) return;
    final known = _advanced ? repository.online.missing.value[track.id] : null;
    // Пропуск известного не должен обрывать загрузку трека за ним.
    if (known == null) repository.online.keepOnly({track.id});
    _fetching = track.id;
    final revision = ++_fetchRevision;
    unawaited(() async {
      Object? failure;
      try {
        // Повторный поиск ненайденного запускает только сам пользователь.
        if (known != null) throw known;
        await repository.online.fetch(track);
      } catch (error) {
        failure = error;
      }
      if (isClosed || revision != _fetchRevision) return;
      await _run(() async {
        if (revision != _fetchRevision) return;
        _fetching = null;
        if (!_intent) return;
        if (failure == null) return _start();
        if (failure is OnlineUnavailable &&
            _advanced &&
            _skipped < 10 &&
            playbackQueue.length > 1 &&
            repository.library.repeatMode != MusicRepeat.track) {
          _skipped++;
          return _next(automatic: true, unavailable: true);
        }
        _intent = false;
        networkLost.value =
            failure is ImportTemporaryFailure ||
            failure is IOException && failure is! FileSystemException ||
            failure is TimeoutException;
        throw failure is StateError ? failure.message : failure;
      });
    }());
  }

  // Случайный порядок, повтор и правки плейлиста меняют следующий трек.
  void _refreshPrefetch() {
    final track = repository.library.queued(repository.library.trackID);
    if (!_playing || track == null || isClosed) {
      // Начатая загрузка продолжится, но новых прежний обход не запустит.
      _prefetchRevision++;
      _prefetched = null;
      return;
    }
    final pair = (track.id, playbackQueue.elementAtOrNull(1));
    if (_prefetched == pair) return;
    _prefetched = pair;
    unawaited(_prefetch(track, ++_prefetchRevision));
  }

  // Готовит следующий трек, а если записи нет, то ближайший доступный за ним.
  Future<void> _prefetch(MusicTrack current, int revision) async {
    final queue = playbackQueue.skip(1).take(10).toList();
    repository.online.keepOnly({current.id, ?queue.firstOrNull});
    for (final id in queue) {
      final next = repository.library.queued(id);
      if (next == null || !next.online) return;
      if (repository.online.missing.value.containsKey(id)) continue;
      repository.online.keepOnly({current.id, id});
      try {
        return await repository.online.fetch(next);
      } on OnlineUnavailable {
        if (isClosed || revision != _prefetchRevision) return;
      } catch (_) {
        // Сбой сети покажет сам трек, когда до него дойдёт очередь.
        return;
      }
    }
  }

  Future<void> _savePosition() async {
    if (repository.library.trackID != null) {
      await repository.commit(repository.library.copyWith(position: _position));
    }
  }

  Future<void> pause() {
    _silence();
    return _byUser(() async {
      _intent = false;
      await _suspend();
    });
  }

  Future<void> _suspend() async {
    await _output?.pause();
    _playing = false;
    await _savePosition();
  }

  Future<void> environment(
    double master,
    bool allowed, {
    bool clearIntent = false,
  }) {
    // Сразу, не дожидаясь очереди: звук мог остаться без наушников.
    if (clearIntent || _audible && !allowed) _silence();
    if (clearIntent) _gestures++;
    _audible = allowed;
    return _run(() async {
      _master = master.clamp(0, 1);
      _allowed = allowed;
      if (clearIntent) _intent = false;
      await _output?.setVolume(
        repository.library.volume * _master * _sleepGain,
      );
      if (!allowed || clearIntent) {
        await _suspend();
      } else if (_intent) {
        await _start();
      }
    });
  }

  void _silence() {
    if (!_silenced.isClosed) _silenced.add(null);
  }

  Future<void> seek(double seconds) => _run(() async {
    final duration =
        repository.library.queued(repository.library.trackID)?.duration ?? 0;
    _position = seconds.clamp(0, duration);
    if (_loaded != null) {
      await _output?.seek(
        Duration(microseconds: (_position * 1000000).round()),
      );
    }
    await _savePosition();
  });
  Future<void> previous() => _byUser(() async {
    if (_position > 3) {
      _position = 0;
      if (_loaded != null) await _output?.seek(Duration.zero);
      await _savePosition();
      return;
    }
    final library = repository.library;
    final ids = _queueIDs(library);
    final index = ids.indexOf(library.trackID ?? '');
    // Ненайденный трек сразу вернул бы очередь обратно.
    bool playable(String id) =>
        !repository.online.missing.value.containsKey(id);
    String? id;
    if (library.shuffled) {
      while (id == null && _history.isNotEmpty) {
        final last = _history.removeLast();
        if (playable(last)) id = last;
      }
    } else {
      id = ids.take(max(0, index)).where(playable).lastOrNull;
    }
    if (id == null) {
      _position = 0;
      if (_loaded != null) await _output?.seek(Duration.zero);
      await _savePosition();
    } else {
      await _switch(id);
    }
  });
  // Предпросмотр и переход используют один и тот же случайный порядок.
  bool _prepareShuffle(
    MusicLibrary library,
    List<String> ids, {
    required bool automatic,
  }) {
    if (_remaining.isNotEmpty) return true;
    if (automatic &&
        _history.length >= ids.length - 1 &&
        library.repeatMode != MusicRepeat.playlist) {
      return false;
    }
    _remaining = ids.where((id) => id != library.trackID).toList()
      ..shuffle(_random);
    return true;
  }

  List<String> get playbackQueue {
    final library = repository.library;
    final ids = _queueIDs(library);
    final current = library.trackID;
    if (current == null || !ids.contains(current)) return [];
    if (library.repeatMode == MusicRepeat.track) return [current];
    if (library.shuffled) {
      _prepareShuffle(library, ids, automatic: true);
      return [current, ..._remaining];
    }
    final index = ids.indexOf(current);
    return [
      ...ids.skip(index),
      if (library.repeatMode == MusicRepeat.playlist &&
          library.playingID != waveMusicID)
        ...ids.take(index),
    ];
  }

  Future<void> next() => _byUser(() => _next());
  Future<void> _next({bool automatic = false, bool unavailable = false}) async {
    // Кнопка «Дальше» тоже ведёт к следующему доступному треку.
    _advanced = true;
    final playing = _intent;
    if (!unavailable) _skipped = 0;
    final library = repository.library;
    // Волну продолжают новые песни, а не её начало.
    final onWave = library.playingID == waveMusicID;
    if (!automatic && onWave) {
      if (library.queued(library.trackID) case final track?) {
        wave.skipped(track, _position);
      }
    }
    final ids = _queueIDs(library);
    final index = ids.indexOf(library.trackID ?? '');
    if (index < 0) return;
    _playing = false;
    if (automatic && !unavailable && (onTrackEnd?.call() ?? false)) {
      _intent = false;
      _position = 0;
      await _output?.pause();
      await _output?.seek(Duration.zero);
      await _savePosition();
      return;
    }
    if (automatic && library.repeatMode == MusicRepeat.track) {
      await _switch(ids[index]);
      return;
    }
    String? next;
    if (library.shuffled) {
      if (!_prepareShuffle(library, ids, automatic: automatic)) {
        _intent = false;
        _position = 0;
        await _output?.pause();
        await _savePosition();
        return;
      }
      if (library.repeatMode == MusicRepeat.playlist &&
          _remaining.length == ids.length - 1) {
        _history = [];
      }
      next = _remaining.isNotEmpty
          ? _remaining.removeAt(0)
          : library.repeatMode == MusicRepeat.playlist
          ? ids[index]
          : null;
    } else {
      next = index + 1 < ids.length
          ? ids[index + 1]
          : library.repeatMode == MusicRepeat.playlist && !onWave
          ? ids.first
          : null;
    }
    if (next == null) {
      _intent = false;
      _position = 0;
      await _output?.pause();
      await _output?.seek(Duration.zero);
      await _savePosition();
      if (onWave) wave.ended(playing: playing);
      return;
    }
    if (library.shuffled) _history.add(ids[index]);
    await _switch(next);
  }

  Future<void> _switch(String id) async {
    await _reset(keepIntent: true);
    await repository.commit(
      repository.library.copyWith(trackID: id, position: 0),
    );
    await _start();
  }

  Future<void> _reset({bool keepIntent = false}) async {
    await _output?.stop();
    _fetching = null;
    _fetchRevision++;
    _loaded = null;
    _playing = false;
    if (!keepIntent) _intent = false;
    _position = 0;
  }

  @override
  Future<void> close() async {
    _timer?.cancel();
    cancelDownloads();
    if (wave.close() case final saving?) await saving;
    _fetching = null;
    _fetchRevision++;
    await _tail;
    _visualizationTimer?.cancel();
    _waveform?.cancel();
    _visualization.dispose();
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    try {
      await _savePosition();
    } catch (_) {
      /* Повреждённая медиатека остаётся нетронутой. */
    }
    await _output?.dispose();
    await _silenced.close();
    await repository.close();
    return super.close();
  }
}
