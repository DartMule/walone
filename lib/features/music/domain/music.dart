import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../../core/storage.dart';

const _keep = Object();
const allMusicID = '@all';
const likedPlaylistName = 'Любимые треки';
const likedPlaylistNameEn = 'Liked songs';
const waveMusicID = '@wave';
String artistMusicID(String name) => '@artist:${Uri.encodeComponent(name)}';

List<String> cleanArtistNames(Iterable<String> names) => {
  for (final name in names)
    if (name.trim().isNotEmpty) name.trim(),
}.toList();

enum MusicRepeat {
  off,
  track,
  playlist;

  /// Порядок переключения кнопкой.
  MusicRepeat get next => switch (this) {
    off => playlist,
    playlist => track,
    track => off,
  };
}

/// Снимок для явного продолжения на другом устройстве.
typedef PlaybackPoint = ({String trackId, int milliseconds});

extension PlaybackPointData on PlaybackPoint {
  static const _maxMs = 365 * Duration.millisecondsPerDay;
  double get seconds => milliseconds / 1000;

  bool fits(MusicTrack? track) =>
      track != null &&
      track.id == trackId &&
      milliseconds > 0 &&
      milliseconds <= _maxMs &&
      seconds < track.duration;

  Map<String, dynamic> get json => {'track': trackId, 'ms': milliseconds};

  static PlaybackPoint? read(Object? raw) {
    if (raw == null) return null;
    if (raw case {'track': String id, 'ms': int ms}) {
      if (RegExp(r'^[a-f0-9]{64}$').hasMatch(id) && ms > 0 && ms <= _maxMs) {
        return (trackId: id, milliseconds: ms);
      }
    }
    throw const FormatException('Invalid playback position');
  }
}

class MusicTrack {
  MusicTrack({
    required this.id,
    required this.title,
    required this.filename,
    required this.duration,
    String? sourceID,
    Iterable<String> sourceIDs = const [],
    String artist = '',
    List<String>? artists,
  }) : sourceIDs = List.unmodifiable({?sourceID, ...sourceIDs}),
       artists = List.unmodifiable(cleanArtistNames(artists ?? [artist]));

  /// Запись без файла в медиатеке: аудио находит и временно хранит OnlineAudio.
  /// Формат базы и обмена не меняется: прежние версии видят трек без аудио.
  factory MusicTrack.online({
    required String key,
    required String title,
    required List<String> artists,
    required double duration,
  }) {
    final sourceID = 'online:$key';
    final id = _onlineID(sourceID);
    return MusicTrack(
      id: id,
      title: title,
      filename: '$id.m4a',
      duration: duration,
      sourceID: sourceID,
      artists: artists,
    );
  }
  static String _onlineID(String sourceID) =>
      sha256.convert(utf8.encode(sourceID)).toString();
  bool get online => sourceID?.startsWith('online:') ?? false;
  final String id;
  final String title;
  final String filename;
  final double duration;
  // Первый ключ остаётся основным для старых версий медиатеки.
  final List<String> sourceIDs;
  String? get sourceID => sourceIDs.firstOrNull;
  final List<String> artists;
  String get artist => artists.join(', ');

  MusicTrack withSources(Iterable<String> sources) {
    if (sources.every(sourceIDs.contains)) return this;
    return copyWith(additionalSourceIDs: sources);
  }

  MusicTrack copyWith({
    String? title,
    String? artist,
    List<String>? artists,
    String? sourceID,
    Iterable<String> additionalSourceIDs = const [],
  }) => MusicTrack(
    id: id,
    title: title ?? this.title,
    artists: artists ?? (artist == null ? this.artists : [artist]),
    filename: filename,
    duration: duration,
    sourceID: sourceID ?? this.sourceID,
    sourceIDs: [...sourceIDs.skip(1), ...additionalSourceIDs],
  );

  factory MusicTrack.fromJson(Map<String, dynamic> row) {
    final track = MusicTrack(
      id: row['id'] as String,
      title: row['title'] as String,
      filename: row['filename'] as String,
      duration: finiteNumber(row['duration'], min: 0.001),
      sourceID: row['sourceID'] as String?,
      sourceIDs:
          (row['additionalSourceIDs'] as List?)?.cast<String>() ?? const [],
      artists: row.containsKey('artists')
          ? (row['artists'] as List<dynamic>).cast<String>()
          : [row['artist'] as String? ?? ''],
    );
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(track.id) ||
        !RegExp('^${track.id}\\.[a-zA-Z0-9]{1,10}\$')
            .hasMatch(track.filename)) {
      throw const FormatException('Небезопасное имя файла медиатеки');
    }
    // Чужой архив не должен превращать сохранённый файл в онлайн-трек.
    if (track.online
        ? track.sourceIDs.length != 1 || track.id != _onlineID(track.sourceID!)
        : track.sourceIDs.any((key) => key.startsWith('online:'))) {
      throw const FormatException('Повреждён онлайн-трек медиатеки');
    }
    return track;
  }
  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    if (artists.isNotEmpty) 'artists': artists,
    'filename': filename,
    'duration': duration,
    if (sourceID != null) 'sourceID': sourceID,
    if (sourceIDs.length > 1) 'additionalSourceIDs': sourceIDs.skip(1).toList(),
  };
}

class MusicPlaylist {
  MusicPlaylist({
    required this.id,
    required this.name,
    List<String> trackIDs = const [],
  }) : trackIDs = List.unmodifiable(trackIDs);
  final String id;
  final String name;
  final List<String> trackIDs;
  MusicPlaylist copyWith({String? name, List<String>? trackIDs}) =>
      MusicPlaylist(
        id: id,
        name: name ?? this.name,
        trackIDs: trackIDs ?? this.trackIDs,
      );
  factory MusicPlaylist.fromJson(Map<String, dynamic> row) => MusicPlaylist(
    id: row['id'] as String,
    name: checkedName(row['name'] as String),
    trackIDs: (row['trackIDs'] as List<dynamic>).cast<String>(),
  );
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'trackIDs': trackIDs,
  };
}

class MusicLibrary {
  MusicLibrary({
    List<MusicTrack> tracks = const [],
    List<MusicPlaylist> playlists = const [],
    this.selectedID = allMusicID,
    List<String> artists = const [],
    this.playingID,
    this.trackID,
    this.position = 0,
    this.importLimit = 500,
    this.volume = 0.7,
    this.shuffle = false,
    this.repeatMode = MusicRepeat.off,
    List<MusicTrack> wave = const [],
  }) : tracks = List.unmodifiable(tracks),
       wave = List.unmodifiable(wave),
       playlists = List.unmodifiable(playlists),
       artists = List.unmodifiable({
         ...artists,
         for (final t in tracks) ...t.artists,
       });
  final List<MusicTrack> tracks;
  final List<String> artists;
  final List<MusicPlaylist> playlists;
  final String? selectedID;
  final String? playingID;
  final String? trackID;
  final double position;
  final int importLimit;
  final double volume;
  final bool shuffle;
  final MusicRepeat repeatMode;

  /// Очередь «Моей волны». Живёт до закрытия: ни на диск, ни в обмен не идёт.
  final List<MusicTrack> wave;

  /// У волны свой порядок, перемешивание к ней не относится.
  bool get shuffled => shuffle && playingID != waveMusicID;

  MusicPlaylist? playlist(String? id) {
    if (id == waveMusicID) {
      return MusicPlaylist(
        id: waveMusicID,
        name: 'Моя волна',
        trackIDs: wave.map((t) => t.id).toList(),
      );
    }
    if (id == allMusicID) {
      return MusicPlaylist(
        id: allMusicID,
        name: 'Все треки',
        trackIDs: tracks.map((t) => t.id).toList(),
      );
    }
    for (final artist in artists) {
      if (id == artistMusicID(artist)) {
        return MusicPlaylist(
          id: id!,
          name: artist,
          trackIDs: tracks
              .where((t) => t.artists.contains(artist))
              .map((t) => t.id)
              .toList(),
        );
      }
    }
    return playlists.where((p) => p.id == id).firstOrNull;
  }

  /// Плейлист сердечка. Он обычный и передаётся при обмене, поэтому на
  /// устройстве с другим языком его имя может быть вторым.
  MusicPlaylist? get liked => playlists
      .where(
        (p) => p.name == likedPlaylistName || p.name == likedPlaylistNameEn,
      )
      .firstOrNull;

  bool isSavedPlaylist(String? id) => playlists.any((p) => p.id == id);

  /// Трек медиатеки. Песен волны здесь нет.
  MusicTrack? track(String? id) => tracks.where((t) => t.id == id).firstOrNull;

  /// То же для очереди: играть может и песня волны, которой в медиатеке нет.
  MusicTrack? queued(String? id) =>
      track(id) ?? wave.where((t) => t.id == id).firstOrNull;
  List<MusicTrack> tracksIn(String? id) {
    final byID = {
      if (id == waveMusicID)
        for (final track in wave) track.id: track,
      for (final track in tracks) track.id: track,
    };
    return [
      for (final id in playlist(id)?.trackIDs ?? <String>[])
        if (byID[id] != null) byID[id]!,
    ];
  }

  MusicLibrary copyWith({
    List<MusicTrack>? tracks,
    List<String>? artists,
    List<MusicPlaylist>? playlists,
    Object? selectedID = _keep,
    Object? playingID = _keep,
    Object? trackID = _keep,
    double? position,
    int? importLimit,
    double? volume,
    bool? shuffle,
    MusicRepeat? repeatMode,
    List<MusicTrack>? wave,
  }) => MusicLibrary(
    tracks: tracks ?? this.tracks,
    artists: artists ?? this.artists,
    playlists: playlists ?? this.playlists,
    selectedID: identical(selectedID, _keep)
        ? this.selectedID
        : selectedID as String?,
    playingID: identical(playingID, _keep)
        ? this.playingID
        : playingID as String?,
    trackID: identical(trackID, _keep) ? this.trackID : trackID as String?,
    position: position ?? this.position,
    importLimit: importLimit ?? this.importLimit,
    volume: volume ?? this.volume,
    shuffle: shuffle ?? this.shuffle,
    repeatMode: repeatMode ?? this.repeatMode,
    wave: wave ?? this.wave,
  );

  factory MusicLibrary.fromJson(Map<String, dynamic> row) {
    if (row['version'] != 1) {
      throw const FormatException('Неизвестная версия медиатеки');
    }
    final library = MusicLibrary(
      tracks: (row['tracks'] as List<dynamic>)
          .map((r) => MusicTrack.fromJson(jsonMap(r)))
          .toList(),
      playlists: (row['playlists'] as List<dynamic>)
          .map((r) => MusicPlaylist.fromJson(jsonMap(r)))
          .toList(),
      artists: (row['artists'] as List<dynamic>? ?? []).cast<String>(),
      selectedID: row['selectedID'] as String? ?? allMusicID,
      playingID: row['playingID'] as String?,
      trackID: row['trackID'] as String?,
      position: finiteNumber(row['position']),
      importLimit: row['importLimit'] as int? ?? 500,
      volume: finiteNumber(row['volume'], max: 1),
      shuffle: row['shuffle'] as bool,
      repeatMode: MusicRepeat.values.byName(row['repeatMode'] as String),
    );
    final tracks = library.tracks.map((t) => t.id).toSet();
    final playlists = library.playlists.map((p) => p.id).toSet();
    playlists.add(allMusicID);
    playlists.addAll(library.artists.map(artistMusicID));
    if (library.importLimit < 0 ||
        library.importLimit > 100000 ||
        tracks.length != library.tracks.length ||
        library.playlists.map((p) => p.id).toSet().length !=
            library.playlists.length ||
        library.playlists.any(
          (p) =>
              p.trackIDs.toSet().length != p.trackIDs.length ||
              !tracks.containsAll(p.trackIDs),
        ) ||
        library.selectedID != null && !playlists.contains(library.selectedID) ||
        library.playingID != null && !playlists.contains(library.playingID) ||
        library.trackID != null &&
            !(library
                    .playlist(library.playingID)
                    ?.trackIDs
                    .contains(library.trackID) ??
                false)) {
      throw const FormatException('Нарушены связи медиатеки');
    }
    return library;
  }
  Map<String, dynamic> toJson() => {
    'version': 1,
    'artists': artists,
    'tracks': tracks.map((t) => t.toJson()).toList(),
    'playlists': playlists.map((p) => p.toJson()).toList(),
    'selectedID': selectedID,
    // Песен волны в медиатеке нет, поэтому и места в ней не сохранить.
    'playingID': playingID == waveMusicID ? null : playingID,
    'trackID': playingID == waveMusicID ? null : trackID,
    'position': playingID == waveMusicID ? 0.0 : position,
    'importLimit': importLimit,
    'volume': volume,
    'shuffle': shuffle,
    'repeatMode': repeatMode.name,
  };
}
