import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../../../core/storage.dart';
import 'music.dart';

typedef _Key = (String, String, String);
typedef _Cell = ({int generation, int time, String nonce, Object value});

/// Поля меняются независимо. Для признаков присутствия каждая смена
/// состояния повышает поколение. Удаление переживает устаревшие правки.
class LibraryVersions {
  LibraryVersions._(this._cells);
  final Map<_Key, _Cell> _cells;

  factory LibraryVersions.initial(MusicLibrary library) =>
      LibraryVersions._({}).changed(MusicLibrary(), library, initial: true);

  /// [replaced] — треки, чью запись сменили на другую. Обычная правка названия
  /// в него не входит: звук у трека остаётся прежним.
  LibraryVersions changed(
    MusicLibrary before,
    MusicLibrary after, {
    bool initial = false,
    Set<String> replaced = const {},
  }) {
    final cells = Map.of(_cells);
    final time = initial
        ? 1
        : max(
            DateTime.now().microsecondsSinceEpoch,
            1 + cells.values.fold<int>(0, (n, c) => max(n, c.time)),
          );
    final nonce = const Uuid().v4();
    void put(String kind, String id, Object value, [String member = '']) {
      final key = (kind, id, member);
      final old = cells[key];
      if (value is bool && old?.value == value) return;
      cells[key] = (
        generation: value is bool ? (old?.generation ?? 0) + 1 : 0,
        time: time,
        nonce: nonce,
        value: value,
      );
    }

    final tracks = {for (final t in before.tracks) t.id: t};
    final active = after.tracks.map((t) => t.id).toSet();
    for (final id in tracks.keys.where((id) => !active.contains(id))) {
      put('track', id, false);
    }
    for (final t in after.tracks) {
      // У сменившейся записи все поля новые, даже если совпали с прежними.
      final old = replaced.contains(t.id) ? null : tracks[t.id];
      if (!tracks.containsKey(t.id)) put('track', t.id, true);
      if (old == null ||
          old.filename != t.filename ||
          old.duration != t.duration ||
          !listEquals(old.sourceIDs, t.sourceIDs)) {
        put('file', t.id, {
          'filename': t.filename,
          'duration': t.duration,
          'sourceID': t.sourceID,
          if (t.sourceIDs.length > 1)
            'additionalSourceIDs': t.sourceIDs.skip(1).toList(),
          // Данные могут совпасть, поэтому замена отмечается явно.
          if (replaced.contains(t.id)) 'replaced': true,
        });
      }
      if (old?.title != t.title) put('title', t.id, t.title);
      if (old == null || !listEquals(old.artists, t.artists)) {
        put('artists', t.id, t.artists);
      }
    }
    final lists = {for (final p in before.playlists) p.id: p};
    for (final p in after.playlists) {
      final old = lists.remove(p.id);
      if (old == null) put('list', p.id, true);
      if (old?.name != p.name) put('name', p.id, p.name);
      if (old != null && listEquals(old.trackIDs, p.trackIDs)) continue;
      final was = old?.trackIDs.toSet() ?? <String>{};
      final now = p.trackIDs.toSet();
      for (final id in now.difference(was)) {
        put('member', p.id, true, id);
      }
      // Удалённый трек при восстановлении вернётся в свои плейлисты,
      // а уступивший место другой записи — нет.
      for (final id
          in was
              .difference(now)
              .where((id) => active.contains(id) || replaced.contains(id))) {
        put('member', p.id, false, id);
      }
      if (old == null ||
          !listEquals(
            old.trackIDs.where(active.contains).toList(),
            p.trackIDs,
          )) {
        put('order', p.id, p.trackIDs);
      }
    }
    for (final id in lists.keys) {
      put('list', id, false);
    }
    return LibraryVersions._(cells);
  }

  LibraryVersions merge(LibraryVersions other) {
    if (identical(this, other)) return this;
    final result = Map.of(_cells);
    var changed = false;
    for (final entry in other._cells.entries) {
      final a = result[entry.key], b = entry.value;
      if (a == null) {
        changed = true;
        result[entry.key] = b;
        continue;
      }
      var cmp = a.generation.compareTo(b.generation);
      if (cmp == 0) cmp = a.time.compareTo(b.time);
      if (cmp == 0) cmp = a.nonce.compareTo(b.nonce);
      if (cmp == 0 && jsonEncode(a.value) != jsonEncode(b.value)) {
        throw const FormatException('Conflicting library change');
      }
      if (cmp < 0) {
        changed = true;
        result[entry.key] = b;
      }
    }
    return changed ? LibraryVersions._(result) : this;
  }

  Map<String, dynamic> toJson() => {
    'version': 1,
    'cells': [
      for (final e in _cells.entries)
        [
          e.key.$1,
          e.key.$2,
          e.key.$3,
          e.value.generation,
          e.value.time,
          e.value.nonce,
          e.value.value,
        ],
    ],
  };

  factory LibraryVersions.fromJson(Map<String, dynamic> raw) {
    if (raw['version'] != 1) {
      throw const FormatException('Unknown library protocol');
    }
    final cells = <_Key, _Cell>{};
    for (final row in (raw['cells'] as List).cast<List<dynamic>>()) {
      final kind = row[0] as String,
          id = row[1] as String,
          member = row[2] as String;
      final generation = row[3] as int,
          time = row[4] as int,
          nonce = row[5] as String,
          value = row[6] as Object;
      final flag = const {'track', 'list', 'member'}.contains(kind);
      if (row.length != 7 ||
          id.isEmpty ||
          id.length > 512 ||
          nonce.length != 36 ||
          time < 1 ||
          time > 253402300799999999 ||
          generation < 0 ||
          generation > 2147483647 ||
          cells.containsKey((kind, id, member)) ||
          (!flag &&
              !const {
                'file',
                'title',
                'artists',
                'name',
                'order',
              }.contains(kind)) ||
          (kind == 'member') != member.isNotEmpty ||
          (flag
              ? value != generation.isOdd || generation == 0
              : generation != 0)) {
        throw const FormatException('Invalid library change');
      }
      cells[(kind, id, member)] = (
        generation: generation,
        time: time,
        nonce: nonce,
        value: value,
      );
    }
    final versions = LibraryVersions._(cells);
    versions.materialize(MusicLibrary());
    return versions;
  }

  /// Выбрали ли для трека другую запись по сравнению с [before].
  bool replacedSince(LibraryVersions before, String id) {
    final cell = _cells[('file', id, '')]!;
    return cell.nonce != before._cells[('file', id, '')]?.nonce &&
        jsonMap(cell.value)['replaced'] == true;
  }

  Object _get(String field, String id) => _cells[(field, id, '')]!.value;
  MusicTrack track(String id) => MusicTrack.fromJson({
    ...jsonMap(_get('file', id)),
    'id': id,
    'title': _get('title', id),
    'artists': _get('artists', id),
  });
  Iterable<String> get deleted => _cells.entries
      .where((e) => e.key.$1 == 'track' && e.value.value == false)
      .map((e) => e.key.$2);

  MusicLibrary materialize(MusicLibrary local) {
    final active = <String, MusicTrack>{};
    final lists = <String, String>{};
    final members = <String, Set<String>>{};
    final files = {for (final t in local.tracks) t.id: t.filename};
    for (final e in _cells.entries) {
      final (kind, id, member) = e.key;
      if (kind == 'track') {
        final t = track(id);
        if (e.value.value == true) {
          active[id] = files[id] == null || files[id] == t.filename
              ? t
              : MusicTrack.fromJson({...t.toJson(), 'filename': files[id]});
        }
      } else if (kind == 'list') {
        if (id.startsWith('@')) {
          throw const FormatException('Reserved playlist ID');
        }
        final name = checkedName(_get('name', id) as String);
        if (e.value.value == true) lists[id] = name;
      } else if (kind == 'member' && e.value.value == true) {
        (members[id] ??= <String>{}).add(member);
      }
    }
    final playlists = <MusicPlaylist>[];
    for (final e in lists.entries) {
      final ids = members[e.key] ?? <String>{};
      ids.removeWhere((id) => !active.containsKey(id));
      final order = (_get('order', e.key) as List).cast<String>();
      final ordered = [
        for (final id in order)
          if (ids.remove(id)) id,
        ...(ids.toList()..sort()),
      ];
      playlists.add(MusicPlaylist(id: e.key, name: e.value, trackIDs: ordered));
    }
    final result = local.copyWith(
      // Порядок «Всех треков» местный: слияние не должно его сбрасывать.
      tracks: [
        for (final track in local.tracks) ?active[track.id],
        for (final track in active.values)
          if (!files.containsKey(track.id)) track,
      ],
      playlists: playlists,
    );
    final playing = result.playlist(local.playingID);
    final current =
        active.containsKey(local.trackID) ||
        local.playingID == waveMusicID && result.queued(local.trackID) != null;
    return result.copyWith(
      selectedID: result.playlist(local.selectedID) == null
          ? allMusicID
          : local.selectedID,
      playingID:
          current && !(playing?.trackIDs.contains(local.trackID) ?? false)
          ? allMusicID
          : playing?.id,
      trackID: current ? local.trackID : null,
      position: current ? local.position : 0,
    );
  }
}
