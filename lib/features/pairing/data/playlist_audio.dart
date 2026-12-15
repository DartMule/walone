import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../../core/byte_reader.dart';
import '../../music/data/music_repository.dart';
import '../../music/data/partial_audio.dart';
import '../../music/data/playlist_offer.dart';

typedef AudioProgress = ({int total, int resumed, int transferred});

/// Только для аудио, уже подтверждённого обеими сторонами.
class PlaylistAudio {
  PlaylistAudio(this.socket, this.input, this.offer, this.check, this.progress)
    : total = offer.bytes;

  final SecureSocket socket;
  final ByteReader input;
  final PlaylistOffer offer;
  final void Function() check;
  final void Function(AudioProgress)? progress;
  final int total;
  int _resumed = 0, _transferred = 0;
  static const _timeout = Duration(minutes: 3);
  static final _receiving = <String>{};

  void _advance(int bytes) {
    _transferred += bytes;
    progress?.call((
      total: total,
      resumed: _resumed,
      transferred: _transferred,
    ));
    check();
  }

  Future<void> _send(List<int> data) async {
    check();
    socket.add(data);
    await socket.flush().timeout(_timeout);
  }

  Future<Digest> _prefix(File file, int length) => sha256
      .bind(
        file.openRead(0, length).map((chunk) {
          check();
          return chunk;
        }),
      )
      .first;

  Future<void> send(MusicRepository repo) => offer.writeAudio(
    repo,
    socket,
    check,
    start: (file, size) async {
      final bytes = await input.take(4).timeout(_timeout);
      final offset = ByteData.sublistView(bytes).getUint32(0);
      if (offset > size) throw const FormatException('Invalid audio offset');
      if (offset > 0) {
        await _send((await _prefix(file, offset)).bytes);
        final accepted = (await input.take(1).timeout(_timeout)).single;
        if (accepted > 1) throw const FormatException('Invalid audio response');
        if (accepted == 0) return 0;
        _resumed += offset;
      }
      _advance(0);
      return offset;
    },
    advanced: _advance,
  );

  Future<int> _resume(File file, int size) async {
    var offset = await file.exists() ? await file.length() : 0;
    if (offset > size) offset = 0;
    await _send((ByteData(4)..setUint32(0, offset)).buffer.asUint8List());
    if (offset > 0) {
      // Получатель не отправляет хеши или содержимое местных файлов.
      final source = Digest(await input.take(32).timeout(_timeout));
      if (source != await _prefix(file, offset)) offset = 0;
      await _send([offset > 0 ? 1 : 0]);
      _resumed += offset;
    }
    _advance(0);
    return offset;
  }

  Future<void> receive(
    Directory music,
    String scope,
    Future<void> Function(Map<String, File>) publish,
  ) async {
    if (offer.sizes.isEmpty) return publish({});
    final cache = PartialAudio.playlists(music);
    final path = cache.directory.absolute.path;
    if (!_receiving.add(path)) throw StateError('Audio transfer in progress');
    try {
      await cache.prune();
      final audio = <String, File>{};
      for (final track in offer.tracks) {
        check();
        final id = sha256.convert(utf8.encode('$scope:${track.id}'));
        audio[track.id] = await cache.file(id.toString());
      }
      await offer.receiveAudio(
        input,
        audio,
        check,
        start: _resume,
        advanced: _advance,
      );
      check();
      await publish(audio);
      for (final file in audio.values) {
        if (await file.exists()) await file.delete();
      }
    } finally {
      try {
        await cache.prune();
      } finally {
        _receiving.remove(path);
      }
    }
  }
}
