import 'dart:convert';

import '../../atmosphere/presentation/atmosphere_cubit.dart';
import '../../music/domain/music.dart';
import '../../music/presentation/music_cubit.dart';

class RemoteItem {
  const RemoteItem(this.id, this.title, this.detail, this.selected);
  final String id, title, detail;
  final bool selected;

  List<Object> get json => [id, title, detail, selected];

  factory RemoteItem.read(dynamic row) {
    if (row case [String id, String title, String detail, bool selected]) {
      return RemoteItem(id, title, detail, selected);
    }
    throw const FormatException('Invalid remote item');
  }
}

class RemoteCatalog {
  RemoteCatalog(this.music, this.atmosphere);
  final MusicCubit music;
  final AtmosphereCubit atmosphere;

  Iterable<RemoteItem> _items(String kind, String scope, String filter) sync* {
    final library = music.state.library;
    final query = filter.trim().toLowerCase();
    bool matches(String value) => value.toLowerCase().contains(query);
    switch (kind) {
      case 'presets':
        for (final p in atmosphere.state.presets) {
          if (matches(p.name)) {
            yield RemoteItem(
              p.id,
              p.name,
              '',
              p.id == atmosphere.state.selectedID,
            );
          }
        }
      case 'playlists':
        for (final p in library.playlists) {
          if (matches(p.name)) {
            yield RemoteItem(
              p.id,
              p.name,
              p.trackIDs.length.toString(),
              p.id == library.playingID,
            );
          }
        }
      case 'tracks':
      case 'queue':
        final byId = {for (final t in library.tracks) t.id: t};
        final ids = kind == 'queue'
            ? music.playbackQueue
            : library.playlist(scope)?.trackIDs ?? const <String>[];
        for (final id in ids) {
          final t = byId[id];
          if (t != null && (matches(t.title) || matches(t.artist))) {
            yield RemoteItem(
              id,
              String.fromCharCodes(t.title.runes.take(120)),
              String.fromCharCodes(t.artist.runes.take(100)),
              id == library.trackID,
            );
          }
        }
      default:
        throw const FormatException('Invalid catalog section');
    }
  }

  Map<String, dynamic> page(
    String kind,
    String scope,
    String filter,
    int offset,
  ) {
    if (offset < 0 || filter.runes.length > 100) {
      throw const FormatException('Invalid catalog page');
    }
    final rows = <List<Object>>[];
    var more = false;
    // Оставляем место в кадре для состояния пульта и экранирования JSON.
    var budget = 4200;
    for (final item in _items(kind, scope, filter).skip(offset)) {
      final row = item.json;
      budget -= utf8.encode(jsonEncode(row)).length + 1;
      if (budget < 0 && rows.isEmpty) {
        throw const FormatException('Invalid item size');
      }
      if (rows.length == 16 || budget < 0) {
        more = true;
        break;
      }
      rows.add(row);
    }
    return {'items': rows, 'more': more};
  }

  Future<bool> pick(String scope, String id) async {
    final library = music.state.library;
    final queue = scope == 'queue';
    final playlist = queue ? library.playingID : scope;
    if (playlist == null ||
        (!queue &&
            playlist != allMusicID &&
            !library.isSavedPlaylist(playlist)) ||
        (queue && !music.playbackQueue.contains(id)) ||
        !(library.playlist(playlist)?.trackIDs.contains(id) ?? false)) {
      return false;
    }
    await music.play(playlistID: playlist, trackID: id, fromQueue: queue);
    // Онлайн-трек сначала загружается и начнёт играть сам.
    return (music.state.playing || music.state.loading) &&
        music.state.library.trackID == id;
  }
}
