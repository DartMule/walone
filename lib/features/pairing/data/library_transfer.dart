part of 'statistics_connection.dart';

/// Обмениваемся описями по очереди, чтобы обе стороны не ждали
/// освобождения буфера отправки. В сети нет команд чтения по пути.
class _LibraryTransfer {
  _LibraryTransfer(this.session, this.socket, this.wire, this.host, this.peer);
  final StatisticsConnection session;
  final SecureSocket socket;
  final ByteReader wire;
  final bool host;
  final String peer;
  int sent = 0, received = 0, total = 0;
  static const _scanTimeout = Duration(minutes: 30);

  Future<Map<String, dynamic>> _swap(Map<String, dynamic> value) async {
    final bytes = utf8.encode(jsonEncode(value));
    if (bytes.length > _maxBytes) {
      throw const FormatException('Library manifest too large');
    }
    Future<void> write() async {
      socket.add(
        (ByteData(4)..setUint32(0, bytes.length)).buffer.asUint8List(),
      );
      socket.add(bytes);
      await socket.flush().timeout(_scanTimeout);
    }

    Future<Map<String, dynamic>> read() async {
      final length = ByteData.sublistView(
        await wire.take(4).timeout(_scanTimeout),
      ).getUint32(0);
      if (length == 0 || length > _maxBytes) {
        throw const FormatException('Invalid library size');
      }
      return jsonDecode(
        utf8.decode(
          await wire.take(length).timeout(const Duration(minutes: 2)),
        ),
      ) as Map<String, dynamic>;
    }

    if (!host) await write();
    final remote = await read();
    if (host) await write();
    return remote;
  }

  Future<void> run() async {
    final music = session.music!;
    final repo = music.repository;
    await repo.initialize();
    if (music.state.importing) throw StateError('Import in progress');
    final local = repo.versions;
    final library = repo.library;
    final devices = session.devices;
    final sameProfile =
        (await session._trusted(peer)).peer.id == devices.owner.id;
    final groups = SharedStore(devices.store, devices.owner);
    final manifest = await _swap({
      ...local.toJson(),
      if (sameProfile) 'sharedPlaylists': await groups.snapshot(),
    });
    final remote = LibraryVersions.fromJson(manifest);
    final merged = local.merge(remote);
    final tracks = merged.materialize(library).tracks;
    final existing = {for (final t in library.tracks) t.id: t};
    final cache = PartialAudio(repo.directory);
    await cache.prune();
    final sizes = <String, int>{};
    final available = <String, File>{};
    final recover = <String, File>{};
    for (final track in tracks) {
      session._check();
      final file = File(repo.pathFor(track));
      if (await repo.matches(file, track.id)) {
        if (existing.containsKey(track.id)) {
          available[track.id] = file;
        } else {
          sizes[track.id] = 0;
        }
      } else if (await repo.matches(repo.trashed(track), track.id)) {
        recover[track.id] = repo.trashed(track);
      }
      if (available.containsKey(track.id)) {
        sizes[track.id] = await file.length();
      }
      if (recover.containsKey(track.id)) sizes[track.id] = 0;
    }
    await session._trusted(peer);
    final other = (await _swap(sizes)).cast<String, int>();
    final ids = tracks.map((t) => t.id).toList()..sort();
    if (!ids.toSet().containsAll(other.keys) ||
        other.values.any((n) => n < 0 || n > MusicArchive.maxAudio)) {
      throw const FormatException('Invalid inventory');
    }
    final upload = ids
        .where((id) => available.containsKey(id) && !other.containsKey(id))
        .toList();
    final download = ids
        .where((id) => !sizes.containsKey(id) && (other[id] ?? 0) > 0)
        .toList();
    final drafts = <String, File>{};
    final proposals = <String, List<Object>>{};
    for (final id in download) {
      session._check();
      final file = drafts[id] = await cache.file(id);
      if (!await file.exists()) continue;
      final length = await file.length();
      if (length <= 0 || length > other[id]!) continue;
      final digest = await _prefix(file, length);
      if (length != other[id] || digest == id) {
        proposals[id] = [length, digest];
      }
    }
    final requested = await _swap(proposals);
    final accepted = <String, int>{};
    final offered = upload.toSet();
    for (final entry in requested.entries) {
      final id = entry.key;
      final pair = entry.value as List;
      final n = pair.first as int;
      if (!offered.contains(id) ||
          pair.length != 2 ||
          n <= 0 ||
          n > sizes[id]!) {
        throw const FormatException('Invalid resume request');
      }
      if (await _prefix(available[id]!, n) == pair.last) accepted[id] = n;
    }
    final offsets = (await _swap(accepted)).cast<String, int>();
    for (final entry in offsets.entries) {
      if (proposals[entry.key]?.first != entry.value) {
        throw const FormatException('Unexpected resume offset');
      }
    }
    for (final id in upload) {
      total += sizes[id]! - (accepted[id] ?? 0);
    }
    for (final id in download) {
      total += other[id]! - (offsets[id] ?? 0);
    }
    session.resumed = [
      ...accepted.values,
      ...offsets.values,
    ].fold<int>(0, (a, b) => a + b);
    session.onProgress(0, 0, total);
    try {
      Future<void> send() async {
        for (final id in upload) {
          session._check();
          if (repo.library.track(id) == null) {
            throw StateError('Library changed');
          }
          final file = available[id]!;
          if (await FileSystemEntity.type(file.path, followLinks: false) !=
                  FileSystemEntityType.file ||
              await file.length() != sizes[id]) {
            throw StateError('Audio changed');
          }
          final start = accepted[id] ?? 0;
          var left = sizes[id]! - start;
          if (start > 0 && left > 0) {
            // На медленных устройствах проверка большого префикса дольше
            // тайм-аута передачи. Ждём готовности до отправки остатка.
            if ((await wire.take(1).timeout(_scanTimeout)).single != 3) {
              throw const FormatException('Unexpected resume acknowledgement');
            }
          }
          await for (final chunk in file.openRead(start, sizes[id]!)) {
            session._check();
            socket.add(chunk);
            await socket.flush().timeout(_timeout);
            left -= chunk.length;
            sent += chunk.length;
            session.onProgress(sent, received, total);
          }
          if (left != 0) throw const FormatException('Truncated audio');
        }
      }

      Future<void> receive() async {
        for (final id in download) {
          final file = drafts[id]!;
          final start = offsets[id] ?? 0;
          final size = other[id]! - start;
          final saved = size == 0 || await _receive(file, id, size, start);
          if (saved) {
            recover[id] = file;
          } else {
            session.missingBytes += size;
          }
        }
      }

      if (host) {
        await receive();
        await send();
      } else {
        await send();
        await receive();
      }
      await session._trusted(peer);
      await session._barrier(socket, wire, 1);
      session.missing = await music.applyLibrary(
        remote,
        recover,
        ids
            .where((id) => !sizes.containsKey(id) && !recover.containsKey(id))
            .toSet(),
        session._check,
      );
      session.committed = true;
      if (sameProfile && manifest['sharedPlaylists'] != null) {
        await groups.restore(manifest['sharedPlaylists'] as List);
      }
      await session._barrier(socket, wire, 2);
    } finally {
      await cache.prune();
    }
  }

  Future<String> _prefix(File file, int length) async {
    final chunks = file.openRead(0, length).map((chunk) {
      session._check();
      return chunk;
    });
    return (await sha256.bind(chunks).first).toString();
  }

  Future<bool> _receive(File file, String id, int length, int start) async {
    RandomAccessFile? output;
    try {
      try {
        output = await file.open(
          mode: start == 0 ? FileMode.write : FileMode.append,
        );
      } on FileSystemException {
        // Дочитываем поток при нехватке места, чтобы принять метаданные.
      }
      Stream<List<int>> chunks() async* {
        if (start > 0) {
          await for (final chunk in file.openRead(0, start)) {
            session._check();
            yield chunk;
          }
          socket.add([3]);
          await socket.flush().timeout(_timeout);
        }
        while (length > 0) {
          session._check();
          final chunk = await wire
              .take(length.clamp(1, 65536))
              .timeout(_timeout);
          try {
            await output?.writeFrom(chunk);
          } on FileSystemException {
            await output?.close();
            output = null;
            if (await file.exists()) await file.delete();
          }
          received += chunk.length;
          length -= chunk.length;
          session.onProgress(sent, received, total);
          yield chunk;
        }
      }

      if ((await sha256.bind(chunks()).first).toString() != id) {
        await output?.close();
        output = null;
        if (await file.exists()) await file.delete();
        throw const FormatException('Audio digest mismatch');
      }
      try {
        await output?.flush();
      } on FileSystemException {
        return false;
      }
      return output != null;
    } finally {
      await output?.close();
    }
  }
}
