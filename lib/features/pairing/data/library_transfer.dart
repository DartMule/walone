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
    final bytes = await session._frame(
      socket,
      wire,
      host,
      utf8.encode(jsonEncode(value)),
    );
    return jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
  }

  Future<List<dynamic>> _sharedChanges(SharedStore store) async {
    final rows = <List<dynamic>>[];
    for (final item in await store.snapshot()) {
      final group = item as Map<String, dynamic>;
      for (final kind in ['policy', 'edits']) {
        for (final event in group[kind] as List) {
          rows.add([group['id'], kind, event]);
        }
      }
    }
    final remote = await session._records(socket, wire, host, rows);
    if (identical(remote, rows)) return [];
    final groups = <String, Map<String, dynamic>>{};
    for (final row in remote) {
      if (row.length != 3 || (row[1] != 'policy' && row[1] != 'edits')) {
        throw const FormatException('Invalid shared playlist record');
      }
      final id = row.first as String;
      final group = groups.putIfAbsent(
        id,
        () => {'id': id, 'policy': <dynamic>[], 'edits': <dynamic>[]},
      );
      (group[row[1]] as List).add(row.last);
    }
    return groups.values.toList();
  }

  Future<PlaybackPoint?> run() async {
    final music = session.music!;
    final repo = music.repository;
    await repo.initialize();
    if (music.state.importing) throw StateError('Import in progress');
    final local = repo.versions;
    final library = repo.library;
    final devices = session.devices;
    final link = await session._trusted(peer);
    final sameProfile = link.peer.id == devices.owner.id;
    final point = link.sharePosition ? music.playbackPoint : null;
    final groups = SharedStore(devices.store, devices.owner);
    final cells = (local.toJson()['cells'] as List).cast<List<dynamic>>();
    final changes = await session._records(socket, wire, host, cells);
    final remote = identical(changes, cells)
        ? local
        : LibraryVersions.fromJson({'version': 1, 'cells': changes});
    final shared = sameProfile ? await _sharedChanges(groups) : <dynamic>[];
    final manifest = await _swap({
      if (point != null && point.fits(library.track(point.trackId)))
        'playback': point.json,
    });
    final incoming = PlaybackPointData.read(manifest['playback']);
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
    final inventory = await session._records(socket, wire, host, [
      for (final entry in sizes.entries) [entry.key, entry.value],
    ], inventory: true);
    final other = <String, int>{};
    for (final row in inventory) {
      if (row.length != 2 || other.containsKey(row.first)) {
        throw const FormatException('Invalid inventory record');
      }
      other[row.first as String] = row.last as int;
    }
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
    final proposals = <String, List<Object>>{};
    final hasDrafts = await cache.directory.exists();
    for (final id in download) {
      if (!hasDrafts) break;
      session._check();
      final file = await cache.file(id);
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
    int uploadBytes(String id) => sizes[id]! - (accepted[id] ?? 0);
    int downloadBytes(String id) => other[id]! - (offsets[id] ?? 0);
    // Одинаковый порядок на обоих концах. Короткие остатки проходят первыми.
    void order(List<String> files, int Function(String) remaining) {
      files.sort((a, b) {
        final cmp = remaining(a).compareTo(remaining(b));
        return cmp != 0 ? cmp : a.compareTo(b);
      });
    }

    order(upload, uploadBytes);
    order(download, downloadBytes);
    final space = session.space = LibrarySpace(
      repo.directory,
      session.measureSpace,
    );
    await space.prepare(
      download.fold<int>(0, (n, id) => n + downloadBytes(id)),
    );
    total = upload.fold<int>(
      space.requiredBytes,
      (n, id) => n + uploadBytes(id),
    );
    session._check();
    session.onProgress(0, 0, total);
    try {
      Future<void> send() async {
        for (final id in upload) {
          session._check();
          final decision = (await wire.take(1).timeout(_scanTimeout)).single;
          if (decision == 0) {
            session.peerDeferred++;
            total -= uploadBytes(id);
            session.onProgress(sent, received, total);
            continue;
          }
          if (decision != 3) {
            throw const FormatException('Invalid download decision');
          }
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
          var left = uploadBytes(id);
          session.resumed += start;
          if (left == 0) {
            session.onProgress(sent, received, total);
            continue;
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
          final start = offsets[id] ?? 0;
          final size = downloadBytes(id);
          session._check();
          if (!await space.request(id, size)) {
            await _skip(size);
            continue;
          }
          final File file;
          try {
            file = await cache.file(id);
          } on FileSystemException {
            session.missingBytes += size;
            await _skip(size);
            continue;
          }
          if (size == 0) {
            session.resumed += start;
            socket.add([3]);
            await socket.flush().timeout(_timeout);
            session.onProgress(sent, received, total);
          }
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
      if (shared.isNotEmpty) await groups.restore(shared);
      await session._barrier(socket, wire, 2);
      if (incoming == null ||
          !incoming.fits(repo.library.track(incoming.trackId)) ||
          !(sizes.containsKey(incoming.trackId) ||
              recover.containsKey(incoming.trackId))) {
        return null;
      }
      return incoming;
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

  Future<void> _skip(int length) async {
    socket.add([0]);
    await socket.flush().timeout(_timeout);
    total -= length;
    session.onProgress(sent, received, total);
  }

  Future<bool> _receive(File file, String id, int length, int start) async {
    RandomAccessFile? output;
    try {
      try {
        output = await file.open(
          mode: start == 0 ? FileMode.write : FileMode.append,
        );
      } on FileSystemException {
        await _skip(length);
        return false;
      }
      Stream<List<int>> chunks() async* {
        if (start > 0) {
          await for (final chunk in file.openRead(0, start)) {
            session._check();
            yield chunk;
          }
        }
        // Запрашиваем остаток только после открытия файла и чтения префикса.
        session._check();
        session.resumed += start;
        socket.add([3]);
        await socket.flush().timeout(_timeout);
        while (length > 0) {
          session._check();
          final chunk = await wire
              .take(length.clamp(1, 65536))
              .timeout(_timeout);
          try {
            await output?.writeFrom(chunk);
          } on FileSystemException {
            // Дочитываем начатый файл из сети, сохраняя уже записанную часть.
            // При повторном обмене отправитель проверит её хеш.
            final failed = output;
            output = null;
            try {
              await failed?.close();
            } on FileSystemException {
              // Запись уже отмечена как неудачная.
            }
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
