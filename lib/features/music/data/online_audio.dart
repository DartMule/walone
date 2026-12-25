import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../domain/music.dart';
import 'music_process.dart';

/// Записывает аудио трека в указанный файл.
typedef OnlineLoader = Future<void> Function(MusicTrack, File, MusicProcess);

/// Подходящей записи нет: повтор не поможет, очередь может идти дальше.
class OnlineUnavailable extends StateError {
  OnlineUnavailable(super.message);
}

/// Временный кэш онлайн-треков. Не входит в медиатеку, архивы и обмен.
class OnlineAudio {
  OnlineAudio(
    this.directory, {
    this.limit = 1024 * 1024 * 1024,
    this.workerFactory = MusicProcess.new,
  });
  final Directory directory;
  final int limit;
  final MusicProcess Function() workerFactory;

  /// Поиск и загрузка работают только там, где есть импорт (macOS, Windows).
  OnlineLoader? loader;
  final _active = <String, ({MusicProcess worker, Future<void> done})>{};

  File file(MusicTrack track) => File(p.join(directory.path, track.filename));

  Future<bool> ready(MusicTrack track) => file(track).exists();

  Future<void> fetch(MusicTrack track) {
    if (_active[track.id] case final active?) return active.done;
    final worker = workerFactory();
    final done = _load(track, worker);
    _active[track.id] = (worker: worker, done: done);
    return done.whenComplete(() {
      if (identical(_active[track.id]?.worker, worker)) {
        _active.remove(track.id);
      }
    });
  }

  /// Быстрое переключение треков не должно копить фоновые загрузки.
  void keepOnly(Set<String> ids) {
    for (final id in _active.keys.where((id) => !ids.contains(id)).toList()) {
      _active.remove(id)!.worker.cancel();
    }
  }

  Future<void> _load(MusicTrack track, MusicProcess worker) async {
    final target = file(track);
    if (await target.exists()) {
      await target.setLastModified(DateTime.now());
      return;
    }
    final load = loader;
    if (load == null) {
      throw StateError('Онлайн-треки пока играют только на компьютере');
    }
    await directory.create(recursive: true);
    final draft = File('${target.path}.${const Uuid().v4()}.part');
    try {
      await load(track, draft, worker);
      worker.check();
      await draft.rename(target.path);
    } finally {
      if (await draft.exists()) await draft.delete();
    }
    await _prune(target.path);
  }

  Future<void> _prune(String keep) async {
    final files = <({File file, FileStat stat})>[];
    await for (final entry in directory.list(followLinks: false)) {
      if (entry is File) files.add((file: entry, stat: await entry.stat()));
    }
    files.sort((a, b) => a.stat.modified.compareTo(b.stat.modified));
    var size = files.fold(0, (sum, f) => sum + f.stat.size);
    for (final old in files) {
      if (size <= limit) return;
      if (p.equals(old.file.path, keep)) continue;
      try {
        await old.file.delete();
        size -= old.stat.size;
      } on FileSystemException {
        // Windows не удаляет файл, который сейчас играет.
      }
    }
  }

  Future<void> close() async {
    final tasks = _active.values.map((a) => a.done).toList();
    keepOnly(const {});
    for (final task in tasks) {
      try {
        await task;
      } catch (_) {
        /* Отмена и ошибки загрузки не мешают закрытию. */
      }
    }
  }
}
