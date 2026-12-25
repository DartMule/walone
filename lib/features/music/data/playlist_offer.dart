import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../../core/byte_reader.dart';
import '../../../core/storage.dart';
import '../domain/music.dart';
import 'music_archive.dart';
import 'music_repository.dart';

enum PlaylistAction { copy, merge, replace }

typedef PlaylistChoice = ({PlaylistAction action, MusicPlaylist? target});

/// Снимок одного сохранённого списка. Порядок задаётся порядком записей.
/// Нет идентификаторов плейлиста, источников, профиля и параметров плеера.
class PlaylistOffer {
  PlaylistOffer._(this.name, this.tracks, this.sizes);
  final String name;
  final List<MusicTrack> tracks;
  final List<int> sizes;
  int get bytes => sizes.fold(0, (a, b) => a + b);
  static const _limit = 4 * 1024 * 1024;
  static const _maxBytes = 8 * 1024 * 1024 * 1024;
  static const _timeout = Duration(seconds: 30);

  static MusicTrack publicTrack(MusicTrack t) {
    final extension = p.extension(t.filename).toLowerCase();
    if (!const {
          '.mp3',
          '.wav',
          '.flac',
          '.m4a',
          '.aac',
          '.ogg',
          '.opus',
          '.wma',
          '.aiff',
          '.aif',
          '.mp4',
          '.webm',
          '.alac',
          '.caf',
          '.m4b',
        }.contains(extension) ||
        t.title.length > 2048 ||
        t.artists.length > 128 ||
        t.artists.any((a) => a.length > 1024) ||
        t.duration > 31536000) {
      throw const FormatException('Unsupported track');
    }
    return MusicTrack(
      id: t.id,
      title: t.title,
      filename: t.filename,
      artists: t.artists,
      duration: t.duration,
      // Без этого ключа получатель не сможет найти запись.
      sourceID: t.online ? t.sourceID : null,
    );
  }

  static Future<PlaylistOffer> prepare(
    MusicRepository repo,
    String id, {
    required bool audio,
  }) async {
    await repo.initialize();
    final library = repo.library;
    if (!library.isSavedPlaylist(id)) {
      throw StateError('Select a saved playlist');
    }
    final list = library.playlist(id)!;
    final tracks = library.tracksIn(id).map(publicTrack).toList();
    final sizes = <int>[];
    if (audio) {
      for (final track in tracks) {
        final file = File(repo.pathFor(track));
        if (!await repo.matches(file, track.id)) {
          throw const FormatException('Missing audio');
        }
        sizes.add(await file.length());
      }
    }
    return _validate(list.name, tracks, sizes);
  }

  // В манифест попадают только подписанные поля общего списка.
  // Местные названия и псевдонимы исполнителей остаются у отправителя.
  static Future<PlaylistOffer> sharedAudio(
    MusicRepository repo,
    String name,
    List<MusicTrack> selected,
  ) async {
    final local = {for (final t in repo.library.tracks) t.id: t};
    final sizes = <int>[];
    for (final track in selected) {
      final file = File(repo.pathFor(local[track.id]!));
      if (!await repo.matches(file, track.id)) {
        throw const FormatException('Missing audio');
      }
      sizes.add(await file.length());
    }
    return _validate(name, selected.map(publicTrack).toList(), sizes);
  }

  static PlaylistOffer metadata(String name, List<MusicTrack> tracks) =>
      _validate(name, tracks.map(publicTrack).toList(), []);

  static PlaylistOffer _validate(
    String name,
    List<MusicTrack> tracks,
    List<int> sizes,
  ) {
    final offer = PlaylistOffer._(
      checkedName(name),
      List.unmodifiable(tracks),
      List.unmodifiable(sizes),
    );
    if (tracks.length > 10000 ||
        tracks.map((t) => t.id).toSet().length != tracks.length ||
        sizes.isNotEmpty && sizes.length != tracks.length ||
        sizes.any((n) => n <= 0 || n > MusicArchive.maxAudio) ||
        offer.bytes > _maxBytes) {
      throw const FormatException('Invalid playlist');
    }
    return offer;
  }

  Uint8List header() {
    final data = utf8.encode(
      jsonEncode({
        'format': 'walone-playlist',
        'version': 1,
        'name': name,
        'tracks': [for (final track in tracks) track.toJson()],
        'sizes': sizes,
      }),
    );
    if (data.length > _limit) throw const FormatException('Playlist too large');
    return (BytesBuilder()
          ..add((ByteData(4)..setUint32(0, data.length)).buffer.asUint8List())
          ..add(data))
        .takeBytes();
  }

  static Future<PlaylistOffer> read(ByteReader input) async {
    final length = ByteData.sublistView(await input.take(4).timeout(_timeout))
        .getUint32(0);
    if (length == 0 || length > _limit) {
      throw const FormatException('Invalid playlist size');
    }
    final data = jsonMap(
      jsonDecode(utf8.decode(await input.take(length).timeout(_timeout))),
    );
    if (data['format'] != 'walone-playlist' || data['version'] != 1) {
      throw const FormatException('Unknown playlist');
    }
    return _validate(data['name'] as String, [
      for (final row in data['tracks'] as List)
        publicTrack(MusicTrack.fromJson(jsonMap(row))),
    ], (data['sizes'] as List).cast<int>());
  }

  // Путь и порядок файлов задаёт только отправитель.
  Future<void> writeAudio(
    MusicRepository repo,
    IOSink sink,
    void Function() check, {
    Future<int> Function(File, int)? start,
    void Function(int)? advanced,
  }) async {
    final local = {for (final t in repo.library.tracks) t.id: t};
    for (var i = 0; i < sizes.length; i++) {
      check();
      final track = tracks[i];
      final file = File(repo.pathFor(local[track.id]!));
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
              FileSystemEntityType.file ||
          await file.length() != sizes[i]) {
        throw const FormatException('Audio changed');
      }
      final offset = await start?.call(file, sizes[i]) ?? 0;
      var left = sizes[i] - offset;
      if (left == 0) continue;
      await for (final chunk in file.openRead(offset, sizes[i])) {
        check();
        sink.add(chunk);
        await sink.flush().timeout(_timeout);
        left -= chunk.length;
        advanced?.call(chunk.length);
      }
      if (left != 0) throw const FormatException('Incomplete audio');
    }
  }

  Future<void> receiveAudio(
    ByteReader input,
    Map<String, File> audio,
    void Function() check, {
    Future<int> Function(File, int)? start,
    void Function(int)? advanced,
  }) async {
    for (var i = 0; i < sizes.length; i++) {
      final track = tracks[i];
      final file = audio[track.id]!;
      final offset = await start?.call(file, sizes[i]) ?? 0;
      check();
      final output = await file.open(
        mode: offset == 0 ? FileMode.write : FileMode.append,
      );
      try {
        Stream<List<int>> chunks() async* {
          if (offset > 0) {
            await for (final chunk in file.openRead(0, offset)) {
              check();
              yield chunk;
            }
          }
          var left = sizes[i] - offset;
          while (left > 0) {
            check();
            final chunk = await input
                .take(left.clamp(1, 65536))
                .timeout(_timeout);
            await output.writeFrom(chunk);
            left -= chunk.length;
            advanced?.call(chunk.length);
            yield chunk;
          }
        }

        if ((await sha256.bind(chunks()).first).toString() != track.id) {
          await output.truncate(0);
          throw const FormatException('Invalid audio digest');
        }
      } finally {
        await output.close();
      }
    }
  }
}
