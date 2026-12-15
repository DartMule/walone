import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/storage.dart';
import '../music/data/playlist_offer.dart';
import '../music/domain/music.dart';
import '../music/presentation/music_cubit.dart';
import '../profile/data/profile_store.dart';
import 'shared_playlist.dart';

class SharedStore {
  SharedStore(this.profiles, this.profile);
  final ProfileStore profiles;
  final LocalProfile profile;
  static Future<void> _writes = Future.value();
  late final _file = JsonStore(
    File(p.join(profiles.directory.path, 'shared-playlists.json')),
  );
  Future<PlaylistKey> key(String id) => PlaylistKey.load(profiles, profile, id);

  Future<List<SharedPlaylist>> read() async {
    final data = await _file.read();
    if (data == null) return [];
    if (data['profile'] != profile.id) {
      throw const FormatException('Different profile');
    }
    return [
      for (final row in data['groups'] as List<dynamic>)
        await SharedPlaylist.read(jsonMap(row)),
    ];
  }

  Future<SharedPlaylist?> find(String id) async =>
      (await read()).where((e) => e.id == id).firstOrNull;

  Future<SharedPlaylist> save(SharedPlaylist incoming) async {
    late SharedPlaylist result;
    final future = _writes.then((_) async {
      final all = {for (final e in await read()) e.id: e};
      result = all[incoming.id]?.merge(incoming) ?? incoming;
      if (!result.known((await key(result.id)).id)) {
        throw StateError('Not a member');
      }
      all[result.id] = result;
      final data = {
        'profile': profile.id,
        'groups': [for (final group in all.values) group.toJson()],
      };
      if (utf8.encode(jsonEncode(data)).length > 16 * 1024 * 1024) {
        throw StateError('History too large');
      }
      await _file.write(data);
    });
    _writes = future.catchError((Object _) {});
    await future;
    return result;
  }

  Future<SharedPlaylist> create(String name, List<MusicTrack> tracks) async {
    final identity = await key(encodeKey(randomBytes(32)));
    return save(
      await SharedPlaylist.create(identity, name, profile.name, tracks),
    );
  }

  Future<void> materialize(
    MusicCubit music,
    SharedPlaylist group, {
    Directory? staging,
    Set<String> audio = const {},
    void Function()? check,
  }) async {
    if (!group.members.containsKey((await key(group.id)).id)) return;
    await music.receivePlaylist(
      PlaylistOffer.metadata(group.name, group.tracks),
      staging ?? music.repository.directory,
      (action: PlaylistAction.copy, target: null),
      check ?? () {},
      sharedId: group.localId,
      audioIds: audio,
    );
  }

  Future<List<dynamic>> snapshot() async => [
    for (final group in await read()) group.toJson(),
  ];
  Future<void> restore(List<dynamic> rows) async {
    for (final row in rows) {
      await save(await SharedPlaylist.read(jsonMap(row)));
    }
  }
}
