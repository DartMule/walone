import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../../core/storage.dart';
import '../domain/import.dart';
import '../domain/music.dart';
import 'mp4_index.dart';
import 'music_process.dart';

/// Записывает аудио трека в указанный файл.
typedef OnlineLoader = Future<void> Function(MusicTrack, File, MusicProcess);

/// Подходящей записи нет: повтор не поможет, очередь может идти дальше.
class OnlineUnavailable extends StateError {
  OnlineUnavailable(super.message);
}

/// Где искать звук онлайн-трека.
enum AudioSource {
  soundcloud('SoundCloud'),
  vk('VK'),
  youtube('YouTube');

  const AudioSource(this.label);
  final String label;
}

/// Временный кэш онлайн-треков. Не входит в медиатеку, архивы и обмен.
class OnlineAudio {
  OnlineAudio(this.directory, {this.limit = 1024 * 1024 * 1024});
  final Directory directory;
  int limit;

  /// Порядок поиска; выключенные [off] пропускаются, но место сохраняют.
  List<AudioSource> order = AudioSource.values;
  Set<AudioSource> off = const {};

  /// Показывать и играть только то, что уже есть на устройстве.
  final offline = ValueNotifier(false);

  Future<void> setOffline(bool value) async {
    await _save(offline: value, saved: () => offline.value = value);
  }

  /// Браузер, из которого берётся вход в YouTube.
  String? browser;

  /// Записи, выбранные вручную: ID трека и ключ записи. Ключ самого трека
  /// остаётся от Spotify, чтобы импорт его узнавал.
  // ponytail: выбор не синхронизируется между устройствами: прежние версии
  // отвергнут онлайн-трек со вторым ключом.
  Map<String, String> _chosen = const {};

  Future<void> choose(MusicTrack track, String key) {
    _chosen = {..._chosen, track.id: key};
    return _save();
  }

  /// Пользователь сам подобрал треку другую запись.
  bool hasChoice(MusicTrack track) => _chosen.containsKey(track.id);

  /// Трек получил новый ID: выбор записи переходит к нему.
  Future<void> moveChoice(String from, String to) async {
    final key = _chosen[from];
    if (key == null) return;
    _chosen = {..._chosen, to: key}..remove(from);
    await _save();
  }

  /// Откуда взят звук, который лежит в кэше. Для загруженного прежними
  /// версиями источник неизвестен.
  Map<String, AudioSource> _from = const {};
  AudioSource? sourceOf(MusicTrack track) => _from[track.id];

  /// ID записи сервиса, которую означает трек.
  String? ownID(MusicTrack track, AudioSource source) {
    final key = _chosen[track.id] ?? track.sourceID!;
    final prefix = 'online:${source.name}:';
    return key.startsWith(prefix) ? key.substring(prefix.length) : null;
  }

  /// Размер кэша не больше [value] байт; лишнее удаляется сразу.
  Future<void> setLimit(int value) async {
    await _save(limit: value, saved: () => limit = value);
    await prune();
  }

  Future<void> setSources({
    List<AudioSource>? order,
    Set<AudioSource>? off,
    String? Function()? browser,
  }) async {
    await _save(
      order: order,
      off: off,
      browser: browser,
      saved: () {
        this.order = order ?? this.order;
        this.off = off ?? this.off;
        if (browser != null) this.browser = browser();
      },
    );
    // Ненайденное раньше может найтись в другом источнике.
    missing.value = const {};
  }

  Future<void> _saving = Future.value();

  /// Файл один на все настройки, поэтому записи идут по очереди, и каждая
  /// берёт состояние после предыдущей. [saved] применяет записанное.
  Future<void> _save({
    int? limit,
    List<AudioSource>? order,
    Set<AudioSource>? off,
    String? Function()? browser,
    bool? offline,
    void Function()? saved,
  }) {
    final result = _saving.then((_) async {
      await JsonStore(_settings).write({
        'offline': offline ?? this.offline.value,
        'limit': limit ?? this.limit,
        'sources': [for (final source in order ?? this.order) source.name],
        'off': [for (final source in off ?? this.off) source.name],
        'browser': browser == null ? this.browser : browser(),
        'chosen': _chosen,
        'from': {for (final e in _from.entries) e.key: e.value.name},
      });
      saved?.call();
    });
    _saving = result.then((_) {}, onError: (_) {});
    return result;
  }

  /// Лежит рядом с кэшем: внутри его удалила бы очистка.
  File get _settings => File('${directory.path}.json');

  Future<void> loadSettings() async {
    final saved = await JsonStore(_settings).read();
    if (saved?['limit'] case final int value when value > 0) limit = value;
    offline.value = saved?['offline'] == true;
    Set<AudioSource> sources(Object? names) => {
      for (final name in names is List ? names : const [])
        ?AudioSource.values.asNameMap()[name],
    };
    order = {...sources(saved?['sources']), ...AudioSource.values}.toList();
    off = sources(saved?['off']);
    _chosen = {
      if (saved?['chosen'] case final Map<dynamic, dynamic> rows)
        for (final MapEntry(:key, :value) in rows.entries)
          if (key is String && value is String) key: value,
    };
    _from = {
      if (saved?['from'] case final Map<dynamic, dynamic> rows)
        for (final MapEntry(:key, :value) in rows.entries)
          if (key is String) key: ?AudioSource.values.asNameMap()[value],
    };
    final login = saved?['browser'];
    browser = youtubeBrowsers.containsKey(login) ? login as String : null;
  }

  /// На компьютере это импорт, на телефоне `SoundcloudAudio`.
  OnlineLoader? loader;

  /// Треки, которые сейчас играют без загрузки.
  final cached = ValueNotifier<Set<String>>(const {});

  /// Треки, для которых в этом сеансе не нашлось записи, и причина.
  final missing = ValueNotifier<Map<String, OnlineUnavailable>>(const {});
  final _active = <String, ({MusicProcess worker, Future<void> done})>{};

  File file(MusicTrack track) => File(p.join(directory.path, track.filename));

  /// Обращение обновляет давность, чтобы любимые треки не вытеснялись первыми.
  Future<bool> ready(MusicTrack track) async {
    if (!await file(track).exists()) return false;
    try {
      await indexFragments(file(track));
    } on FileSystemException {
      // Нет места или файл занят: трек сыграет и со старым оглавлением.
    }
    await file(track).setLastModified(DateTime.now());
    return true;
  }

  Future<void> fetch(MusicTrack track) {
    if (_active[track.id] case final active?) return active.done;
    final worker = MusicProcess();
    final done = _load(track, worker);
    _active[track.id] = (worker: worker, done: done);
    return done.whenComplete(() {
      if (identical(_active[track.id]?.worker, worker)) {
        _active.remove(track.id);
      }
    });
  }

  void cancel(String id) => _active.remove(id)?.worker.cancel();

  /// Быстрое переключение треков не должно копить фоновые загрузки.
  void keepOnly(Set<String> ids) {
    for (final id in _active.keys.where((id) => !ids.contains(id)).toList()) {
      cancel(id);
    }
  }

  Future<void> _load(MusicTrack track, MusicProcess worker) async {
    if (await ready(track)) return;
    final target = file(track);
    final load = loader;
    if (load == null) {
      throw OnlineUnavailable('Загрузка онлайн-треков не подключена');
    }
    await directory.create(recursive: true);
    final draft = File('${target.path}.${const Uuid().v4()}.part');
    try {
      try {
        await load(track, draft, worker);
      } on OnlineUnavailable catch (error) {
        // Отменённая загрузка искала прежнюю запись: её итог уже не нужен.
        worker.check();
        missing.value = {...missing.value, track.id: error};
        rethrow;
      }
      worker.check();
      // Синхронно, чтобы отмена не успела встать между проверкой и записью.
      draft.renameSync(target.path);
      _setSource(track.id, worker.source);
    } finally {
      if (await draft.exists()) await draft.delete();
    }
    if (missing.value.containsKey(track.id)) {
      missing.value = {...missing.value}..remove(track.id);
    }
    await prune(keep: target.path);
    await _saveSources();
  }

  void _setSource(String id, AudioSource? source) {
    _from = {..._from, id: ?source};
    if (source == null) _from.remove(id);
  }

  Future<void> _saveSources() async {
    try {
      await _save();
    } catch (_) {
      // Без отметки пропадёт только значок, звук уже на диске.
    }
  }

  /// Скачанному треку временная копия больше не нужна.
  Future<void> remove(MusicTrack track) async {
    try {
      await file(track).delete();
    } on FileSystemException {
      // Файла нет или он занят: его уберёт обычная очистка.
    }
    await prune();
  }

  /// Под тем же ID теперь другая запись: прежние звук, загрузка и отметка
  /// о неудаче к ней не относятся.
  Future<void> reset(MusicTrack track) async {
    cancel(track.id);
    missing.value = {...missing.value}..remove(track.id);
    if (_chosen.containsKey(track.id)) {
      _chosen = {..._chosen}..remove(track.id);
      await _save();
    }
    await remove(track);
  }

  /// Прежняя запись [track] не подошла: берёт готовую у [found], если она есть.
  Future<void> adopt(MusicTrack track, Iterable<MusicTrack> found) async {
    cancel(track.id);
    for (final other in found.where((t) => t.id != track.id)) {
      try {
        if (await file(track).exists()) await file(track).delete();
        if (await file(other).exists()) {
          await file(other).rename(file(track).path);
          _setSource(track.id, _from[other.id]);
          break;
        }
      } on FileSystemException {
        // Windows не отдаёт играющий файл: запись загрузится заново.
      }
    }
    missing.value = {...missing.value}..remove(track.id);
    await prune();
    await _saveSources();
  }

  /// Удаляет давние записи сверх лимита и обновляет [cached].
  Future<void> prune({String keep = ''}) async {
    if (!await directory.exists()) return;
    final ids = <String>{};
    final files = <({File file, FileStat stat})>[];
    await for (final entry in directory.list(followLinks: false)) {
      if (entry is! File) continue;
      files.add((file: entry, stat: await entry.stat()));
      if (p.extension(entry.path) == '.m4a') {
        ids.add(p.basenameWithoutExtension(entry.path));
      }
    }
    files.sort((a, b) => a.stat.modified.compareTo(b.stat.modified));
    var size = files.fold(0, (sum, f) => sum + f.stat.size);
    for (final old in files) {
      if (size <= limit) break;
      if (p.equals(old.file.path, keep)) continue;
      try {
        await old.file.delete();
        size -= old.stat.size;
        ids.remove(p.basenameWithoutExtension(old.file.path));
      } on FileSystemException {
        // Windows не удаляет файл, который сейчас играет.
      }
    }
    _from = {
      for (final e in _from.entries)
        // Трек мог загрузиться, пока шёл обход папки.
        if (ids.contains(e.key) ||
            File(p.join(directory.path, '${e.key}.m4a')).existsSync())
          e.key: e.value,
    };
    cached.value = ids;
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
