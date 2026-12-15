import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../../core/byte_reader.dart';
import '../../music/data/playlist_offer.dart';
import '../../music/presentation/music_cubit.dart';
import 'pair_invite.dart';
import 'playlist_audio.dart';
import 'playlist_channel.dart';
export 'playlist_channel.dart' show PlaylistCancelled;

typedef PreviewPlaylist = Future<PlaylistChoice?> Function(PlaylistOffer);

/// Одноразовый канал. Не обращается к списку доверенных устройств.
class PlaylistTransfer {
  PlaylistTransfer(this.music, {this.progress});
  final void Function(AudioProgress)? progress;
  final MusicCubit music;
  static const _prefix = 'walone:playlist:2:';
  static const _timeout = Duration(seconds: 30);
  static const _preview = Duration(minutes: 5);
  final _channel = PlaylistChannel(_prefix);
  bool _closed = false;
  bool _started = false;

  void close() {
    _closed = true;
    _channel.close();
  }

  void _check() {
    if (_closed || music.isClosed) throw const PlaylistCancelled();
  }

  Future<void> _once(Future<void> Function() run) async {
    _check();
    if (_started) throw StateError('Already used');
    _started = true;
    try {
      await run();
    } finally {
      close();
    }
  }

  static PairInvite parse(String text) => PlaylistChannel(_prefix).parse(text);

  Future<void> save(File target, PlaylistOffer offer) => _once(() async {
    final temp = File(p.join(target.parent.path, '.${const Uuid().v4()}.tmp'));
    try {
      final sink = temp.openWrite();
      try {
        sink.add(offer.header());
        await sink.flush();
        await offer.writeAudio(music.repository, sink, _check);
      } finally {
        await sink.close();
      }
      _check();
      if (await target.exists()) throw StateError('File exists');
      await temp.rename(target.path);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  });

  Future<void> open(File file, PreviewPlaylist preview) => _once(() async {
    final reader = ByteReader(file.openRead());
    try {
      await _receive(reader, preview, file: file);
    } finally {
      await reader.input.cancel();
    }
  });

  Future<void> _receive(
    ByteReader reader,
    PreviewPlaylist preview, {
    File? file,
    SecureSocket? socket,
  }) async {
    final offer = await PlaylistOffer.read(reader);
    if (file != null && await file.length() != reader.consumed + offer.bytes) {
      throw const FormatException('Unexpected file size');
    }
    _check();
    final choice = await preview(offer);
    if (choice == null) throw const PlaylistCancelled();
    _check();
    if (socket != null) {
      socket.add([1]);
      await socket.flush().timeout(_timeout);
      final transfer = PlaylistAudio(socket, reader, offer, _check, progress);
      await transfer.receive(
        music.repository.directory,
        'copy:${sha256.convert(offer.header())}',
        (audio) async {
          if ((await reader.take(1).timeout(_timeout)).single != 3) {
            throw const FormatException('Incomplete playlist');
          }
          await music.receivePlaylist(offer, audio, choice, _check);
        },
      );
      socket.add([2]);
      await socket.flush().timeout(_timeout);
      await socket.close().timeout(_timeout);
      return;
    }
    final staging = await music.repository.directory.createTemp('.playlist-');
    try {
      final audio = {
        if (offer.sizes.isNotEmpty)
          for (final track in offer.tracks)
            track.id: File(p.join(staging.path, track.id)),
      };
      await offer.receiveAudio(reader, audio, _check);
      await music.receivePlaylist(offer, audio, choice, _check);
    } finally {
      await staging.delete(recursive: true);
    }
  }

  Future<void> host(
    InternetAddress address,
    PlaylistOffer offer,
    void Function(String) ready,
  ) => _once(() async {
    await _channel.host(address, ready, (socket, input, _) async {
      socket.add(offer.header());
      await socket.flush().timeout(_timeout);
      if ((await input.take(1).timeout(_preview)).single != 1) {
        throw const PlaylistCancelled();
      }
      await PlaylistAudio(
        socket,
        input,
        offer,
        _check,
        progress,
      ).send(music.repository);
      socket.add([3]);
      await socket.flush().timeout(_timeout);
      if ((await input.take(1).timeout(_preview)).single != 2) {
        throw const PlaylistCancelled();
      }
    });
  });

  Future<void> join(String text, PreviewPlaylist preview) => _once(
    () => _channel.join(
      text,
      (socket, input, _) => _receive(input, preview, socket: socket),
    ),
  );
}
