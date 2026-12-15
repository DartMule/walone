import 'dart:io';

import 'package:path/path.dart' as p;

import 'music_archive.dart';

/// Незавершённое аудио не входит в каталог и резервные копии.
class PartialAudio {
  PartialAudio(Directory music)
    : directory = Directory(p.join(music.path, '.partial'));

  PartialAudio.playlists(Directory music)
    : directory = Directory(p.join(music.path, '.playlist-partial'));

  final Directory directory;
  static final _id = RegExp(r'^[0-9a-f]{64}$');

  Future<File> file(String id) async {
    if (!_id.hasMatch(id)) throw const FormatException('Invalid audio ID');
    await directory.create();
    if (await FileSystemEntity.type(directory.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const FileSystemException('Invalid partial directory');
    }
    final result = File(p.join(directory.path, id));
    final type = await FileSystemEntity.type(result.path, followLinks: false);
    if (type != FileSystemEntityType.file &&
        type != FileSystemEntityType.notFound) {
      throw const FileSystemException('Invalid partial file');
    }
    return result;
  }

  Future<void> prune() async {
    if (await FileSystemEntity.type(directory.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      return;
    }
    final deadline = DateTime.now().subtract(const Duration(days: 7));
    final entries = <(File, FileStat)>[];
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is File && _id.hasMatch(p.basename(entity.path))) {
        entries.add((entity, await entity.stat()));
      }
    }
    entries.sort((a, b) => b.$2.modified.compareTo(a.$2.modified));
    var remaining = MusicArchive.maxAudio;
    for (final (file, stat) in entries) {
      if (stat.size <= 0 ||
          stat.size > remaining ||
          stat.modified.isBefore(deadline)) {
        await file.delete();
      } else {
        remaining -= stat.size;
      }
    }
  }
}
