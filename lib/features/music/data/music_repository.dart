import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../../core/audio.dart';
import '../domain/library_replica.dart';
import '../domain/music.dart';
import 'merged_copies.dart';
import 'music_archive.dart';
import 'music_database.dart';
import 'online_audio.dart';
import 'partial_audio.dart';
import 'track_covers.dart';
import 'track_lyrics.dart';

class MusicRepository {
  MusicRepository(this.directory, {this.audioFactory = DesktopAudio.new});
  final Directory directory;
  final AudioFactory audioFactory;
  late final online = OnlineAudio(
    Directory(p.join(directory.parent.path, 'OnlineCache')),
  );
  late final covers = TrackCovers(
    Directory(p.join(directory.parent.path, 'CoverCache')),
    () => library,
  );
  late final lyrics = TrackLyrics(
    Directory(p.join(directory.parent.path, 'LyricsCache')),
  );
  late final copies = MergedCopies(
    File(p.join(directory.parent.path, 'MergedCopies.json')),
  );
  MusicDatabase? _database;
  Future<void>? _initialization;
  MusicLibrary library = MusicLibrary();
  late LibraryVersions versions;

  MusicDatabase get database => _database ??= MusicDatabase.open(
    File(p.join(directory.path, 'library.sqlite')),
  );

  Future<void> initialize() => _initialization ??= _initialize().then((
    _,
  ) async {
    versions = await database.transaction(() => database.versions(library));
    await moveToTrash([for (final id in versions.deleted) versions.track(id)]);
    await cleanTrash();
    await PartialAudio(directory).prune();
    await PartialAudio.playlists(directory).prune();
    try {
      await copies.load({for (final track in library.tracks) track.id});
    } catch (_) {
      // Без этой памяти возможна лишняя склейка, но медиатека цела.
    }
    try {
      await online.loadSettings();
    } catch (_) {
      // Повреждённая настройка кэша не мешает открыть медиатеку.
    }
    try {
      await online.prune();
    } on FileSystemException {
      // Недоступный кэш не мешает открыть медиатеку.
    }
  });

  Future<void> _initialize() async {
    try {
      await directory.create(recursive: true);
      final saved = await database.load();
      if (saved != null) {
        library = saved;
        return;
      }
      var initial = MusicLibrary();
      final legacy = File(p.join(directory.path, 'library.json'));
      if (await legacy.exists()) {
        if (await legacy.length() > MusicArchive.maxManifest) {
          throw const FormatException('Слишком большой манифест');
        }
        final bytes = await legacy.readAsBytes();
        initial = MusicLibrary.fromJson(
          jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>,
        );
        final backup = File(
          '${legacy.path}.before-sqlite-${const Uuid().v4()}.bak',
        );
        final temporary = File('${backup.path}.tmp');
        try {
          await temporary.writeAsBytes(bytes, flush: true);
          await temporary.rename(backup.path);
        } finally {
          if (await temporary.exists()) await temporary.delete();
        }
      }
      library = await database.initializeLibrary(initial);
    } catch (error) {
      if (_database?.versionError case final versionError?) throw versionError;
      throw StateError(
        'Не удалось открыть или перенести медиатеку. '
        'Исходные файлы сохранены: ${directory.path}. $error',
      );
    }
  }

  ({String? playingID, String? trackID, double position})? _beforeWave;

  /// Волна не сохраняется: на диске остаётся место, где слушали до неё.
  MusicLibrary _stored(MusicLibrary next) {
    if (library.playingID != waveMusicID) {
      _beforeWave = (
        playingID: library.playingID,
        trackID: library.trackID,
        position: library.position,
      );
    }
    if (next.playingID != waveMusicID) return next;
    final last = _beforeWave;
    final kept =
        last != null &&
        (next.playlist(last.playingID)?.trackIDs.contains(last.trackID) ??
            false);
    return next.copyWith(
      wave: const [],
      playingID: kept ? last.playingID : null,
      trackID: kept ? last.trackID : null,
      position: kept ? last.position : 0,
    );
  }

  Future<void> commit(
    MusicLibrary next, {
    Set<String> replaced = const {},
    Map<String, String> moved = const {},
  }) async {
    await initialize();
    if (replaced.isEmpty &&
        listEquals(library.tracks, next.tracks) &&
        listEquals(library.playlists, next.playlists)) {
      await database.save(_stored(next), library);
      library = next;
      return;
    }
    await commitVersions(
      next,
      versions.changed(library, next, replaced: replaced),
      moved: moved,
      merging: replaced,
    );
  }

  Future<void> commitVersions(
    MusicLibrary next,
    LibraryVersions updated, {
    Map<String, String> moved = const {},
    Set<String> merging = const {},
  }) async {
    await database.save(_stored(next), library, replica: updated);
    versions = updated;
    library = next;
    // Память о копиях следует за медиатекой: переезжает на новый ID и уходит
    // с удалённым треком. Память [merging] вызывающий сольёт сам.
    await copies.move(moved);
    await copies.keepOnly({
      for (final track in next.tracks) track.id,
      ...merging,
    });
  }

  Future<void> close() async {
    await online.close();
    await _database?.close();
    _database = null;
  }

  String pathFor(MusicTrack track) => p.join(directory.path, track.filename);

  /// Сохранённые треки, файлов которых нет, например после частичного
  /// восстановления копии.
  Future<Set<String>> lostFiles() async => {
    for (final track in library.tracks)
      if (!track.online && !await File(pathFor(track)).exists()) track.id,
  };

  /// Обложка и текст песни остаются с ней, когда у неё меняется ID.
  Future<void> carryExtras(MusicTrack from, MusicTrack to) async {
    File cover(MusicTrack track, String name) =>
        File(p.join(covers.directory.path, '${track.id}$name'));
    for (final (file, target) in [
      (cover(from, '.jpg'), cover(to, '.jpg')),
      (cover(from, '_large.jpg'), cover(to, '_large.jpg')),
      // Метки времени подходят только записи той же длины.
      if ((from.duration - to.duration).abs() <= 3)
        (lyrics.file(from), lyrics.file(to)),
    ]) {
      try {
        if (await file.exists()) await file.copy(target.path);
      } on FileSystemException {
        // Без них трек играет, а с сетью они загрузятся заново.
      }
    }
  }

  /// Файл для плеера: онлайн-трек лежит в кэше, а не в медиатеке.
  String audioPath(MusicTrack track) =>
      track.online ? online.file(track).path : pathFor(track);

  Future<void> exportArchive(
    String destination, {
    void Function()? check,
  }) async {
    await initialize();
    final target = p.normalize(p.absolute(destination));
    final root = p.normalize(p.absolute(directory.path));
    if (p.equals(root, target) || p.isWithin(root, target)) {
      throw const FormatException('Сохраните архив вне папки медиатеки');
    }
    final temporary = File('$target.${const Uuid().v4()}.tmp');
    try {
      await MusicArchive.write(temporary.path, directory.path, library);
      check?.call();
      await temporary.rename(target);
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
  }

  Future<void> importArchive(
    String source, {
    void Function()? check,
    Future<String> Function(String)? resolveArtist,
  }) async {
    await initialize();
    final staging = await directory.createTemp('.archive-');
    final copied = <File>[];
    try {
      final imported = await MusicArchive.read(source, staging.path);
      check?.call();
      final artists = <String, String>{};
      for (final name in imported.artists) {
        check?.call();
        artists[name] = resolveArtist == null
            ? name
            : await resolveArtist(name);
      }
      final known = {for (final track in library.tracks) track.id: track};
      for (final track in imported.tracks) {
        check?.call();
        final existing = known[track.id];
        final filename = existing?.filename ?? track.filename;
        final target = File(p.join(directory.path, filename));
        if (!track.online && !await target.exists()) {
          await File(p.join(staging.path, track.filename)).rename(target.path);
          copied.add(target);
        }
        known[track.id] = MusicTrack(
          id: track.id,
          title: track.title,
          filename: filename,
          duration: track.duration,
          sourceIDs: [...track.sourceIDs, ...?existing?.sourceIDs],
          artists: [for (final name in track.artists) artists[name] ?? name],
        );
      }
      final playlists = [
        for (final playlist in imported.playlists)
          MusicPlaylist(
            id: const Uuid().v4(),
            name: playlist.name,
            trackIDs: playlist.trackIDs,
          ),
      ];
      check?.call();
      final next = library.copyWith(
        tracks: known.values.toList(),
        artists: {...library.artists, ...artists.values}.toList(),
        playingID:
            library.artists.any(
              (name) =>
                  artistMusicID(name) == library.playingID &&
                  !(known[library.trackID]?.artists.contains(name) ?? false),
            )
            ? allMusicID
            : library.playingID,
        playlists: [...library.playlists, ...playlists],
        selectedID: playlists.firstOrNull?.id ?? library.selectedID,
      );
      if (utf8.encode(jsonEncode(next.toJson())).length >
          MusicArchive.maxManifest) {
        throw const FormatException('Объединённая медиатека слишком большая');
      }
      await commit(next);
      copied.clear();
    } finally {
      for (final file in copied) {
        if (await file.exists()) await file.delete();
      }
      await staging.delete(recursive: true);
    }
  }

  Future<MusicTrack> prepareFile(
    String path, {
    String? title,
    String? sourceID,
    String artist = '',
    List<String>? artists,
  }) async {
    if (await FileSystemEntity.type(path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw const FormatException('Папки и ссылки не импортируются');
    }
    final extension = p.extension(path).substring(1).toLowerCase();
    if (!RegExp(r'^[a-z0-9]{1,10}$').hasMatch(extension)) {
      throw const FormatException('Некорректное расширение аудио');
    }
    await directory.create(recursive: true);
    final temporary = File(
      p.join(directory.path, '.${const Uuid().v4()}.$extension'),
    );
    final probe = audioFactory();
    try {
      // Хеш вычисляется по копии: источник может измениться во время импорта.
      if (await File(path).length() > 2147483648) {
        throw const FormatException('Файл больше 2 ГиБ');
      }
      await File(path).copy(temporary.path);
      final digest = await sha256.bind(temporary.openRead()).first;
      final duration = await probe
          .load(temporary.path)
          .timeout(const Duration(seconds: 30));
      final id = digest.toString();
      final existing = library.tracks.where((t) => t.id == id).firstOrNull;
      if (existing != null && await File(pathFor(existing)).exists()) {
        return existing.withSources([?sourceID]);
      }
      final filename = existing?.filename ?? '$id.$extension';
      await temporary.rename(p.join(directory.path, filename));
      return MusicTrack(
        id: id,
        title: (title ?? p.basenameWithoutExtension(path)).trim(),
        filename: filename,
        duration: duration.inMicroseconds / Duration.microsecondsPerSecond,
        sourceID: sourceID,
        artist: artist,
        artists: artists,
      );
    } finally {
      await probe.dispose();
      if (await temporary.exists()) await temporary.delete();
    }
  }

  /// Байты на диске: временный кэш и сохранённые файлы треков.
  Future<({int cache, int saved})> usage() async {
    var cache = 0, saved = 0;
    if (await online.directory.exists()) {
      await for (final entry in online.directory.list(followLinks: false)) {
        if (entry is File) cache += max(0, (await entry.stat()).size);
      }
    }
    for (final track in library.tracks) {
      // Для отсутствующего файла stat возвращает размер -1.
      if (!track.online) {
        saved += max(0, (await File(pathFor(track)).stat()).size);
      }
    }
    return (cache: cache, saved: saved);
  }

  Directory get trash => Directory(p.join(directory.path, '.trash'));

  File trashed(MusicTrack track) => File(p.join(trash.path, track.id));

  Future<void> discard(List<MusicTrack> tracks) async {
    final used = library.tracks.map((t) => t.id).toSet();
    for (final t in tracks) {
      if (!used.contains(t.id) && await File(pathFor(t)).exists()) {
        await File(pathFor(t)).delete();
      }
    }
  }

  Future<void> moveToTrash(List<MusicTrack> tracks) async {
    final used = library.tracks.map((t) => t.id).toSet();
    for (final t in tracks) {
      if (used.contains(t.id)) continue;
      final file = File(pathFor(t));
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.file) {
        continue;
      }
      await trash.create();
      if (!await _hasTrash()) {
        throw FileSystemException('Invalid trash directory');
      }
      await file.setLastModified(DateTime.now());
      await file.rename(trashed(t).path);
    }
  }

  Future<bool> _hasTrash() async =>
      await FileSystemEntity.type(trash.path, followLinks: false) ==
      FileSystemEntityType.directory;

  Future<void> cleanTrash({bool all = false}) async {
    if (!await _hasTrash()) return;
    final deadline = DateTime.now().subtract(const Duration(days: 30));
    await for (final file in trash.list(followLinks: false)) {
      if (file is File &&
          RegExp(r'^[0-9a-f]{64}$').hasMatch(p.basename(file.path)) &&
          (all || (await file.lastModified()).isBefore(deadline))) {
        await file.delete();
      }
    }
  }

  Future<bool> matches(File file, String id) async {
    if (file.parent.path == trash.path && !await _hasTrash()) return false;
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
        FileSystemEntityType.file) {
      return false;
    }
    final size = await file.length();
    return size > 0 &&
        size <= MusicArchive.maxAudio &&
        (await sha256.bind(file.openRead()).first).toString() == id;
  }
}
