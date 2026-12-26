import 'dart:io';

import '../../../core/storage.dart';
import '../domain/import.dart';
import '../domain/music.dart';

/// Исходное написание копий, слитых с треком медиатеки. «Theme» подходит и к
/// «Theme (from A)», и к «Theme (from B)», а между собой они разные: без этой
/// памяти вторая слилась бы с первой при следующем импорте.
class MergedCopies {
  MergedCopies(this.file);
  final File file;

  /// ID трека, затем ключ копии вида `spotify:id`.
  Map<String, Map<String, Recording>> _rows = {};

  Map<String, Recording> of(String trackID) => _rows[trackID] ?? const {};

  static String? keyOf(MusicTrack track) =>
      track.online ? track.sourceID!.substring('online:'.length) : null;

  Future<void> load(Set<String> tracks) async {
    final saved = await JsonStore(file).read();
    _rows = {
      for (final MapEntry(key: id, value: copies) in {...?saved}.entries)
        if (tracks.contains(id))
          id: {
            for (final MapEntry(:key, :value) in jsonMap(copies).entries)
              key: (
                title: value['title'] as String,
                artists: (value['artists'] as List<dynamic>).cast<String>(),
                duration: (value['duration'] as num).toDouble(),
              ),
          },
    };
  }

  /// Первое написание точнее нынешнего названия, поэтому не меняется.
  Future<void> add(Map<String, Map<String, Recording>> copies) async {
    var changed = false;
    for (final MapEntry(key: id, value: rows) in copies.entries) {
      for (final MapEntry(:key, :value) in rows.entries) {
        (_rows[id] ??= {}).putIfAbsent(key, () {
          changed = true;
          return value;
        });
      }
    }
    if (changed) await _save();
  }

  /// Трек [drop] слит с [keep]: вместе с ним переходят и его копии.
  Future<void> merge(
    Iterable<({MusicTrack keep, MusicTrack drop})> pairs,
  ) async {
    for (final (:keep, :drop) in pairs) {
      await add({
        keep.id: {
          // Название оставшегося трека могло стать короче.
          ?keyOf(keep): recordingOf(keep),
          ...of(drop.id),
          ?keyOf(drop): recordingOf(drop),
        },
      });
      _rows.remove(drop.id);
    }
    await _save();
  }

  /// Трек получил новый ID.
  Future<void> move(Map<String, String> ids) async {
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
      await JsonStore(file).write({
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
    }
  }
}
