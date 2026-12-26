import 'dart:io';

import '../../../core/storage.dart';
import '../domain/import.dart';
import '../domain/music.dart';

/// Исходное написание копий, слитых с треком медиатеки. «Theme» подходит и к
/// «Theme (from A)», и к «Theme (from B)», а между собой они разные: без этой
/// памяти вторая слилась бы с первой при следующем импорте.
class MergedCopies {
  MergedCopies(File file) : _store = JsonStore(file);

  /// Один на всё время: после неудачного чтения он не даёт перезаписать файл.
  final JsonStore _store;

  /// ID трека, затем ключ копии вида `spotify:id`.
  Map<String, Map<String, Recording>> _rows = {};

  Map<String, Recording> of(String trackID) => _rows[trackID] ?? const {};

  static String? keyOf(MusicTrack track) =>
      track.online ? track.sourceID!.substring('online:'.length) : null;

  Future<void> load(Set<String> tracks) async {
    final saved = await _store.read();
    try {
      _rows = _parse(saved, tracks);
    } catch (_) {
      _store.protect();
      rethrow;
    }
  }

  static Map<String, Map<String, Recording>> _parse(
    Map<String, dynamic>? saved,
    Set<String> tracks,
  ) => {
    for (final MapEntry(key: id, value: copies) in {...?saved}.entries)
      if (tracks.contains(id))
        id: {
          for (final MapEntry(:key, :value) in jsonMap(copies).entries)
            key: (
              title: value['title'] as String,
              // Не cast: он проверил бы имена только при первом сравнении.
              artists: List<String>.from(value['artists'] as List),
              duration: (value['duration'] as num).toDouble(),
            ),
        },
  };

  /// Первое написание точнее нынешнего названия, поэтому не меняется.
  Future<void> add(Map<String, Map<String, Recording>> copies) async {
    var changed = false;
    for (final MapEntry(key: id, value: rows) in copies.entries) {
      if (_put(id, rows)) changed = true;
    }
    if (changed) await _save();
  }

  bool _put(String id, Map<String, Recording> copies) {
    final rows = _rows[id] ??= {};
    final before = rows.length;
    for (final MapEntry(:key, :value) in copies.entries) {
      rows.putIfAbsent(key, () => value);
    }
    return rows.length > before;
  }

  /// Трек [drop] слит с [keep]: вместе с ним переходят и его копии.
  Future<void> merge(
    Iterable<({MusicTrack keep, MusicTrack drop})> pairs,
  ) async {
    for (final (:keep, :drop) in pairs) {
      // Название оставшегося трека могло стать короче.
      if (keyOf(keep) case final key?) _put(keep.id, {key: recordingOf(keep)});
      // Память копии точнее её нынешнего названия, поэтому идёт первой.
      _put(keep.id, of(drop.id));
      if (keyOf(drop) case final key?) _put(keep.id, {key: recordingOf(drop)});
      _rows.remove(drop.id);
    }
    await _save();
  }

  /// Под прежним ID теперь [recording]: копии другой песни больше не её.
  /// Сверка строгая: новую песню из сервиса копии импорт сравнит с ней так же,
  /// и неточная копия не дала бы узнать точный дубль.
  Future<void> retain(String id, Recording recording) async {
    final rows = _rows[id];
    if (rows == null) return;
    final before = rows.length;
    rows.removeWhere(
      (_, copy) => !sameRecording(copy, recording, sameService: true),
    );
    if (rows.length < before) await _save();
  }

  /// Трек удалён из медиатеки: вернувшись, он начнёт с чистого листа.
  Future<void> keepOnly(Set<String> tracks) async {
    final before = _rows.length;
    _rows.removeWhere((id, _) => !tracks.contains(id));
    if (_rows.length < before) await _save();
  }

  /// Трек получил новый ID.
  Future<void> move(Map<String, String> ids) async {
    if (!_rows.keys.any(ids.containsKey)) return;
    final rows = <String, Map<String, Recording>>{};
    for (final MapEntry(:key, :value) in _rows.entries) {
      // Под новым ID трек мог уже быть: память обоих складывается.
      (rows[ids[key] ?? key] ??= {}).addAll(value);
    }
    _rows = rows;
    await _save();
  }

  Future<void> _save() async {
    try {
      await _store.write({
        for (final MapEntry(key: id, value: copies) in _rows.entries)
          id: {
            for (final MapEntry(:key, :value) in copies.entries)
              key: {
                'title': value.title,
                'artists': value.artists,
                'duration': value.duration,
              },
          },
      });
    } on FileSystemException {
      // Медиатека уже сохранена: запись повторится при следующем слиянии.
    } on StateError {
      // Файл не прочитался: оставляем его как есть, память живёт до выхода.
    }
  }
}
