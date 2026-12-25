import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;

import '../../../core/storage.dart';
import '../../music/data/music_archive.dart';
import '../../music/domain/music.dart';
import 'profile_store.dart';

class MissingBackupAudio extends FormatException {
  MissingBackupAudio(this.ids) : super('Missing audio');
  final Set<String> ids;
}

/// Подписанный тегом AEAD манифест задаёт точный порядок и размеры файлов.
/// Каждый блок получает уникальный номер в пределах ключа этой копии.
class BackupFile {
  static const _magic = 'WALONE01';
  static const _partial = 'WALONE02';
  static const _block = 512 * 1024;
  static const _maxMetadata = 64 * 1024 * 1024;
  final _cipher = Chacha20.poly1305Aead();
  final SecretKey _key;
  int _index = 0;
  BackupFile._(this._key);

  Uint8List _nonce() =>
      (ByteData(12)..setUint64(4, _index++)).buffer.asUint8List();

  Future<void> _seal(RandomAccessFile file, List<int> bytes) async {
    final box = await _cipher.encrypt(bytes, secretKey: _key, nonce: _nonce());
    await file.writeFrom(box.cipherText);
    await file.writeFrom(box.mac.bytes);
  }

  static Future<Uint8List> _exact(RandomAccessFile file, int size) async {
    final bytes = await file.read(size);
    if (bytes.length != size) throw const FormatException('Incomplete backup');
    return bytes;
  }

  Future<List<int>> _open(RandomAccessFile file, int length) async {
    final box = SecretBox(
      await _exact(file, length),
      nonce: _nonce(),
      mac: Mac(await _exact(file, 16)),
    );
    return _cipher.decrypt(box, secretKey: _key);
  }

  static Future<void> write(
    File destination,
    Directory music,
    Map<String, dynamic> metadata,
    List<int> root, {
    Set<String> allowMissing = const {},
  }) => Isolate.run(() async {
    final library = MusicLibrary.fromJson(jsonMap(metadata['library']));
    final lengths = <int>[];
    final missing = <String>{};
    var online = false;
    for (final track in library.tracks) {
      final path = p.join(music.path, track.filename);
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        lengths.add(0);
        // Онлайн-трек не теряет аудио: его найдут заново.
        online |= track.online;
        if (!track.online) missing.add(track.id);
        continue;
      }
      if (type != FileSystemEntityType.file) {
        throw const FormatException('Missing audio');
      }
      final length = await File(path).length();
      if (length <= 0 || length > MusicArchive.maxAudio) {
        throw const FormatException('Invalid audio length');
      }
      lengths.add(length);
    }
    if (!allowMissing.containsAll(missing)) throw MissingBackupAudio(missing);
    final manifest = utf8.encode(jsonEncode({...metadata, 'lengths': lengths}));
    if (manifest.length > _maxMetadata) {
      throw const FormatException('Metadata too large');
    }
    final salt = randomBytes(32);
    final codec = BackupFile._(await deriveKey(root, 'backup', salt: salt));
    final temporary = await destination.parent.createTemp('.walone-export-');
    try {
      final staging = File(p.join(temporary.path, 'backup'));
      final output = await staging.open(mode: FileMode.write);
      try {
        await output.writeFrom(
          ascii.encode(missing.isEmpty && !online ? _magic : _partial),
        );
        await output.writeFrom(salt);
        await output.writeFrom(
          (ByteData(4)..setUint32(0, manifest.length)).buffer.asUint8List(),
        );
        await codec._seal(output, manifest);
        for (var i = 0; i < library.tracks.length; i++) {
          if (lengths[i] == 0) continue;
          final track = library.tracks[i];
          final input = await File(p.join(music.path, track.filename)).open();
          try {
            Stream<List<int>> encrypted() async* {
              for (
                var remaining = lengths[i];
                remaining > 0;
                remaining -= _block
              ) {
                final data = await _exact(input, min(remaining, _block));
                await codec._seal(output, data);
                yield data;
              }
            }

            if ((await sha256.bind(encrypted()).first).toString() != track.id) {
              throw const FormatException('Invalid audio digest');
            }
          } finally {
            await input.close();
          }
        }
        await output.flush();
      } finally {
        await output.close();
      }
      await staging.rename(destination.path);
    } finally {
      await temporary.delete(recursive: true);
    }
  });

  static Future<Map<String, dynamic>> read(
    File source,
    Directory music,
    List<int> root,
  ) => Isolate.run(() async {
    final input = await source.open();
    try {
      final magic = ascii.decode(await _exact(input, 8));
      if (magic != _magic && magic != _partial) {
        throw const FormatException('Unknown backup');
      }
      final salt = await _exact(input, 32);
      final codec = BackupFile._(await deriveKey(root, 'backup', salt: salt));
      final size = ByteData.sublistView(await _exact(input, 4)).getUint32(0);
      if (size > _maxMetadata) {
        throw const FormatException('Metadata too large');
      }
      final metadata = jsonMap(
        jsonDecode(utf8.decode(await codec._open(input, size))),
      );
      final library = MusicLibrary.fromJson(jsonMap(metadata['library']));
      final lengths = (metadata['lengths'] as List<dynamic>).cast<int>();
      if (lengths.length != library.tracks.length) {
        throw const FormatException('Invalid track count');
      }
      var total = await input.position();
      for (final size in lengths) {
        if (size == 0 && magic == _partial) continue;
        if (size <= 0 || size > MusicArchive.maxAudio) {
          throw const FormatException('Invalid audio length');
        }
        total += size + ((size + _block - 1) ~/ _block) * 16;
      }
      if (await input.length() != total) {
        throw const FormatException('Invalid backup length');
      }
      await music.create();
      for (var i = 0; i < lengths.length; i++) {
        if (lengths[i] == 0) continue;
        final track = library.tracks[i];
        final file = File(p.join(music.path, track.filename));
        await file.create(exclusive: true);
        final output = await file.open(mode: FileMode.write);
        try {
          Stream<List<int>> decrypted() async* {
            for (
              var remaining = lengths[i];
              remaining > 0;
              remaining -= _block
            ) {
              final bytes = await codec._open(input, min(remaining, _block));
              await output.writeFrom(bytes);
              yield bytes;
            }
          }

          if ((await sha256.bind(decrypted()).first).toString() != track.id) {
            throw const FormatException('Invalid audio digest');
          }
        } finally {
          await output.close();
        }
      }
      // Две установки из одной копии до v4 должны узнать общий исходный итог.
      metadata['archiveOrigin'] = 'archive-${encodeKey(salt)}';
      return metadata;
    } finally {
      await input.close();
    }
  });
}
