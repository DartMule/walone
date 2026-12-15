import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../core/byte_reader.dart';
import '../../core/storage.dart';
import '../music/data/playlist_offer.dart';
import '../music/presentation/music_cubit.dart';
import '../pairing/data/playlist_audio.dart';
import '../pairing/data/playlist_channel.dart';
import 'shared_playlist.dart';
import 'shared_store.dart';

typedef ConfirmMember = Future<bool> Function(
  String name,
  String key,
  MemberRole role,
);

class SharedSession {
  SharedSession(this.store, this.music, {this.progress});
  final void Function(AudioProgress)? progress;
  final SharedStore store;
  final MusicCubit music;
  final _channel = PlaylistChannel('walone:shared:2:');
  bool _closed = false;
  SharedPlaylist? result;

  void close() {
    _closed = true;
    _channel.close();
  }

  void _check() {
    if (_closed || music.isClosed) throw const PlaylistCancelled();
  }

  Future<void> host(
    InternetAddress address,
    SharedPlaylist group,
    void Function(String) ready, {
    MemberRole? invite,
    ConfirmMember? confirm,
    PlaylistOffer? audio,
  }) async {
    final key = await store.key(group.id);
    if (invite != null &&
        (invite == MemberRole.owner ||
            key.id != group.owner ||
            group.closed ||
            confirm == null)) {
      throw StateError('Only owner can invite');
    }
    if (!group.members.containsKey(key.id) &&
        !(group.closed && group.known(key.id))) {
      throw StateError('Membership expired');
    }
    final selected = group.tracks.map((t) => t.id).toSet();
    if (audio != null &&
        (audio.name != group.name ||
            !audio.tracks.every((track) => selected.contains(track.id)))) {
      throw StateError('Wrong audio selection');
    }
    await _channel.host(address, ready, (socket, input, pin) async {
      final wire = _Wire(socket, input, true);
      final current = await store.find(group.id);
      if (current == null || current.version != group.version) {
        throw StateError('Membership changed');
      }
      final intro = [pin, group.owner, key.id, invite?.name, group.name];
      await wire.send({
        'id': group.id,
        'intro': intro,
        'grant': group.grant(key.id),
        'proof': await key.sign('host', intro),
      });
      final reply = await wire.read();
      final peer = reply['peer'] as String;
      final name = checkedName(reply['name'] as String);
      if (peer == key.id) throw StateError('Same member');
      await PlaylistKey.verify(group.id, peer, 'guest', [
        ...intro,
        peer,
        name,
      ], reply['proof'] as String);
      var local = current;
      if (invite != null) {
        if (current.members.containsKey(peer) ||
            !await confirm!(name, peer, invite)) {
          throw const PlaylistCancelled();
        }
        _check();
        local = await store.save(
          await current.setRole(key, peer, name, invite),
        );
      } else {
        await SharedPlaylist.checkGrant(
          group.id,
          group.owner,
          peer,
          reply['grant'] as List<dynamic>,
        );
      }
      await _exchange(wire, key, peer, local, group.owner, audio: audio);
    });
  }

  Future<void> join(
    String code, {
    required ConfirmMember confirm,
    required Future<bool> Function(PlaylistOffer) acceptAudio,
  }) => _channel.join(code, (socket, input, pin) async {
    final wire = _Wire(socket, input, false);
    final hello = await wire.read();
    final id = hello['id'] as String;
    final intro = hello['intro'] as List<dynamic>;
    final owner = intro[1] as String;
    final peer = intro[2] as String;
    if (intro.length != 5 || intro.first != pin) {
      throw const FormatException('Different session');
    }
    await PlaylistKey.verify(id, peer, 'host', intro, hello['proof'] as String);
    await SharedPlaylist.checkGrant(
      id,
      owner,
      peer,
      hello['grant'] as List<dynamic>,
    );
    final local = await store.find(id);
    final key = await store.key(id);
    if (peer == key.id || local != null && local.owner != owner) {
      throw const FormatException('Wrong playlist');
    }
    final role = intro[3] == null
        ? null
        : MemberRole.values.byName(intro[3] as String);
    if (role != null) {
      if (peer != owner ||
          role == MemberRole.owner ||
          !await confirm(checkedName(intro[4] as String), owner, role)) {
        throw const PlaylistCancelled();
      }
    } else if (local == null || !local.known(key.id)) {
      throw StateError('Invitation required');
    }
    _check();
    final name = store.profile.name;
    await wire.send({
      'peer': key.id,
      'name': name,
      if (role == null) 'grant': local!.grant(key.id),
      'proof': await key.sign('guest', [...intro, key.id, name]),
    });
    await _exchange(wire, key, peer, local, owner, acceptAudio: acceptAudio);
  });

  Future<void> _exchange(
    _Wire wire,
    PlaylistKey key,
    String peer,
    SharedPlaylist? local,
    String owner, {
    PlaylistOffer? audio,
    Future<bool> Function(PlaylistOffer)? acceptAudio,
  }) async {
    final policy = await wire.swap(local?.policyFor(peer) ?? {});
    if (policy.isNotEmpty) {
      final remote = await SharedPlaylist.read(policy);
      if (remote.id != key.group ||
          remote.owner != owner ||
          (policy['edits'] as List<dynamic>).isNotEmpty) {
        throw const FormatException('Invalid membership');
      }
      local = local?.merge(remote) ?? remote;
    }
    _check();
    if (local == null || !local.known(key.id)) {
      throw StateError('Membership required');
    }
    // Сначала доставляем отзыв. Только после взаимной проверки обмениваемся правками.
    final checked = result = await store.save(local);
    final active =
        checked.members.containsKey(peer) &&
        checked.members.containsKey(key.id);
    final other = await wire.swap({
      'active': active,
      'version': checked.version,
    });
    if (!active || other['active'] != true) return;
    if (other['version'] != checked.version) {
      throw StateError('Membership mismatch');
    }
    final incoming = await wire.swap({'edits': checked.toJson()['edits']});
    final merged = checked.merge(
      await SharedPlaylist.read({
        ...checked.toJson(policyOnly: true),
        'edits': incoming['edits'],
      }),
    );
    _check();
    final saved = result = await store.save(merged);
    if (saved.version != checked.version) {
      throw StateError('Membership changed');
    }
    final activeIds = saved.tracks.map((t) => t.id).toSet();
    Future<void> checkMembership() async {
      if ((await store.find(saved.id))?.version != saved.version) {
        throw StateError('Membership changed');
      }
      _check();
    }

    if (wire.host) {
      await store.materialize(music, saved, check: _check);
      final files =
          audio != null &&
              audio.tracks.every((track) => activeIds.contains(track.id))
          ? audio
          : null;
      await wire.send({'audio': files != null});
      if (files != null) {
        wire.socket.add(files.header());
        await wire.socket.flush().timeout(_Wire.timeout);
        if ((await wire.read())['accept'] == true) {
          await checkMembership();
          await PlaylistAudio(
            wire.socket,
            wire.input,
            files,
            _check,
            progress,
          ).send(music.repository);
        }
      }
      if ((await wire.read())['done'] != true) throw const PlaylistCancelled();
    } else {
      PlaylistOffer? accepted;
      if ((await wire.read())['audio'] == true) {
        final offer = await PlaylistOffer.read(wire.input);
        if (offer.name != saved.name ||
            !offer.tracks.every((t) => activeIds.contains(t.id))) {
          throw const FormatException('Audio outside playlist');
        }
        if (await acceptAudio!(offer)) accepted = offer;
        await checkMembership();
        await wire.send({'accept': accepted != null});
      }
      if (accepted == null) {
        await store.materialize(music, saved, check: _check);
      } else {
        await PlaylistAudio(
          wire.socket,
          wire.input,
          accepted,
          _check,
          progress,
        ).receive(
          music.repository.directory,
          'shared:${saved.id}:$peer:${key.id}',
          (audio) async {
            await checkMembership();
            await store.materialize(music, saved, audio: audio, check: _check);
          },
        );
      }
      await wire.send({'done': true});
      await wire.socket.close().timeout(_Wire.timeout);
    }
  }
}

class _Wire {
  _Wire(this.socket, this.input, this.host);
  final SecureSocket socket;
  final ByteReader input;
  final bool host;
  static const timeout = Duration(minutes: 3);
  static const limit = 16 * 1024 * 1024;
  Future<void> send(Map<String, dynamic> message) async {
    final data = utf8.encode(jsonEncode(message));
    if (data.length > limit) throw const FormatException('Large message');
    socket.add((ByteData(4)..setUint32(0, data.length)).buffer.asUint8List());
    socket.add(data);
    await socket.flush().timeout(timeout);
  }

  Future<Map<String, dynamic>> read() async {
    final length = ByteData.sublistView(await input.take(4).timeout(timeout))
        .getUint32(0);
    if (length == 0 || length > limit) {
      throw const FormatException('Large message');
    }
    return jsonMap(
      jsonDecode(utf8.decode(await input.take(length).timeout(timeout))),
    );
  }

  Future<Map<String, dynamic>> swap(Map<String, dynamic> value) async {
    if (host) await send(value);
    final remote = await read();
    if (!host) await send(value);
    return remote;
  }
}
