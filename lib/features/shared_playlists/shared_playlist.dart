import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import '../../core/storage.dart';
import '../music/data/playlist_offer.dart';
import '../music/domain/music.dart';
import '../profile/data/profile_store.dart';

part 'membership.dart';

enum MemberRole { owner, editor, listener }

typedef Member = ({String name, MemberRole role});

class PlaylistKey {
  PlaylistKey._(this.group, this.id, this._key);
  final String group, id;
  final SimpleKeyPair _key;

  static Future<PlaylistKey> load(
    ProfileStore store,
    LocalProfile profile,
    String group,
  ) async {
    final seed = await deriveKey(
      await store.recoveryKey(profile),
      'playlist',
      salt: decodeKey(group),
    );
    final key = await Ed25519().newKeyPairFromSeed(await seed.extractBytes());
    return PlaylistKey._(
      group,
      encodeKey((await key.extractPublicKey()).bytes),
      key,
    );
  }

  static List<int> _bytes(String group, String purpose, List<dynamic> data) =>
      utf8.encode(jsonEncode(['walone/shared/v1', group, purpose, data]));

  Future<String> sign(String purpose, List<dynamic> data) async =>
      base64Url.encode(
        (await Ed25519().sign(
          _bytes(group, purpose, data),
          keyPair: _key,
        )).bytes,
      );

  static Future<void> verify(
    String group,
    String id,
    String purpose,
    List<dynamic> data,
    String proof,
  ) async {
    final bytes = base64Url.decode(proof);
    if (bytes.length != 64 ||
        base64Url.encode(bytes) != proof ||
        !await Ed25519().verify(
          _bytes(group, purpose, data),
          signature: Signature(
            bytes,
            publicKey: SimplePublicKey(
              decodeKey(id),
              type: KeyPairType.ed25519,
            ),
          ),
        )) {
      throw const FormatException('Invalid playlist signature');
    }
  }
}

class PlaylistEvent {
  PlaylistEvent(this.fields, this.signature);
  final List<dynamic> fields;
  final String signature;
  String get author => fields[0] as String;
  String get parent => fields[1] as String;
  int get clock => fields[2] as int;
  DateTime get date => DateTime.fromMillisecondsSinceEpoch(fields[3] as int);
  String get action => fields[4] as String;
  List<dynamic> get args => fields[5] as List<dynamic>;
  List<dynamic> get json => [fields, signature];

  static Future<PlaylistEvent> read(String group, List<dynamic> row) async {
    final event = PlaylistEvent(row[0] as List<dynamic>, row[1] as String);
    if (row.length != 2 ||
        event.fields.length != 6 ||
        event.clock < 1 ||
        event.clock > 9007199254740991 ||
        event.date.year < 1970 ||
        event.date.year > 9999) {
      throw const FormatException('Invalid event');
    }
    await PlaylistKey.verify(
      group,
      event.author,
      'event',
      event.fields,
      event.signature,
    );
    return event;
  }
}

/// Граф прав подписывается владельцем. Правки ссылаются на конкретную
/// версию прав и упорядочиваются независимо от порядка их доставки.
class SharedPlaylist {
  SharedPlaylist._(this.id);
  final String id;
  final _policy = <PlaylistEvent>[];
  final _edits = <PlaylistEvent>[];
  final _members = <String, Member>{};
  final _names = <String, String>{};
  final _tracks = <String, MusicTrack>{};
  final _addedBy = <String, String>{};
  final _blocked = <String>{};
  final _approved = <String>{};
  int _clock = 0;
  final _authority = _Membership();
  final _conflicts = <String, List<PlaylistEvent>>{};
  Map<String, List<PlaylistEvent>> get conflicts =>
      Map.unmodifiable(_conflicts);

  String get owner => _policy.first.author;
  String get name => _policy.first.args[0] as String;
  String get version => _authority.version;
  String get localId => 'shared-$id';
  bool get closed => _authority.closed;
  Map<String, Member> get members => Map.unmodifiable(_members);
  String by(String id) => _names[id]!;
  String titleFor(String id) {
    for (final e in _edits.reversed) {
      if (e.action != 'add') continue;
      for (final row in e.args) {
        if (row['id'] == id) return row['title'] as String;
      }
    }
    return id;
  }

  String addedBy(String track) => by(_addedBy[track]!);
  bool canEdit(String id) => switch (_members[id]?.role) {
    MemberRole.owner || MemberRole.editor => true,
    _ => false,
  };
  List<MusicTrack> get tracks => List.unmodifiable(_tracks.values);
  bool blocked(PlaylistEvent e) =>
      _blocked.contains(e.signature) && !_approved.contains(e.signature);
  List<PlaylistEvent> get history => [..._policy, ..._edits]..sort(_compare);
  static int _compare(PlaylistEvent a, PlaylistEvent b) {
    final order = a.clock.compareTo(b.clock);
    return order == 0 ? a.signature.compareTo(b.signature) : order;
  }

  Map<String, dynamic> toJson({bool policyOnly = false}) => {
    'id': id,
    'policy': [for (final e in _policy) e.json],
    'edits': policyOnly ? <dynamic>[] : [for (final e in _edits) e.json],
  };

  bool resolves(PlaylistEvent event) => _authority.resolves(event);

  bool known(String peer) => _names.containsKey(peer);

  Map<String, dynamic> policyFor(String peer) {
    if (_members.containsKey(peer) || !known(peer)) {
      return toJson(policyOnly: true);
    }
    final proof = _authority.denial(peer);
    return {
      'id': id,
      'policy': [
        for (final e in _policy)
          if (proof.contains(e.signature)) e.json,
      ],
      'edits': <dynamic>[],
    };
  }

  List<dynamic> grant(String peer) => _policy
      .lastWhere(
        (e) => peer == owner
            ? e.action == 'create'
            : e.action == 'role' && e.args[0] == peer && e.args[2] != null,
      )
      .json;

  static Future<void> checkGrant(
    String group,
    String owner,
    String peer,
    List<dynamic> row,
  ) async {
    final e = await PlaylistEvent.read(group, row);
    if (e.author != owner ||
        !(peer == owner
            ? e.action == 'create'
            : e.action == 'role' &&
                  e.args[0] == peer &&
                  ['editor', 'listener'].contains(e.args[2]))) {
      throw const FormatException('Unknown participant');
    }
  }

  static Future<SharedPlaylist> create(
    PlaylistKey key,
    String name,
    String author,
    List<MusicTrack> tracks,
  ) async {
    final group = SharedPlaylist._(key.group);
    final first = await group._sign(key, 'create', [
      checkedName(name),
      checkedName(author),
    ]);
    group._policy.add(first);
    group._rebuild();
    return tracks.isEmpty ? group : group.add(key, tracks);
  }

  Future<PlaylistEvent> _sign(
    PlaylistKey key,
    String action,
    List<dynamic> args,
  ) async {
    if (key.group != id) throw StateError('Wrong key');
    final fields = [
      key.id,
      _policy.isEmpty ? '' : version,
      _clock + 1,
      DateTime.now().millisecondsSinceEpoch,
      action,
      args,
    ];
    return PlaylistEvent(fields, await key.sign('event', fields));
  }

  Future<SharedPlaylist> _append(
    PlaylistKey key,
    String action,
    List<dynamic> args, {
    bool management = false,
  }) async {
    if (management ? key.id != owner || closed : !canEdit(key.id)) {
      throw StateError('Access denied');
    }
    if (_clock >= 9007199254740991) throw StateError('Invalid event clock');
    final event = await _sign(key, action, args);
    final result = SharedPlaylist._(id);
    result._policy.addAll([..._policy, if (management) event]);
    result._edits.addAll([..._edits, if (!management) event]);
    result._rebuild();
    return result;
  }

  Future<SharedPlaylist> setRole(
    PlaylistKey key,
    String peer,
    String label,
    MemberRole? role,
  ) {
    if (role == MemberRole.owner ||
        owner == peer ||
        (role == null &&
            !_members.containsKey(peer) &&
            !_conflicts.containsKey(peer))) {
      throw StateError('Invalid member');
    }
    final keep = <String>[
      if (role != MemberRole.editor)
        for (final e in _edits)
          if (e.author == peer && !blocked(e)) e.signature,
    ];
    return _append(key, 'role', [
      peer,
      checkedName(label),
      role?.name,
      keep,
    ], management: true);
  }

  Future<SharedPlaylist> dissolve(PlaylistKey key) =>
      _append(key, 'close', [], management: true);
  Future<SharedPlaylist> approve(PlaylistKey key, PlaylistEvent e) {
    if (!blocked(e)) throw StateError('Not quarantined');
    return _append(key, 'approve', [e.signature], management: true);
  }

  Future<SharedPlaylist> add(PlaylistKey key, List<MusicTrack> tracks) =>
      _append(key, 'add', [
        for (final t in tracks) PlaylistOffer.publicTrack(t).toJson(),
      ]);
  Future<SharedPlaylist> remove(PlaylistKey key, String track) =>
      _append(key, 'remove', [track]);
  Future<SharedPlaylist> order(PlaylistKey key, List<String> ids) =>
      _append(key, 'order', ids);

  static Future<SharedPlaylist> read(Map<String, dynamic> json) async {
    final id = json['id'] as String;
    decodeKey(id);
    final result = SharedPlaylist._(id);
    final policy = json['policy'] as List<dynamic>;
    final edits = json['edits'] as List<dynamic>;
    if (policy.isEmpty || policy.length > 1024 || edits.length > 10000) {
      throw const FormatException('Invalid history length');
    }
    for (final row in policy) {
      result._policy.add(await PlaylistEvent.read(id, row as List<dynamic>));
    }
    for (final row in edits) {
      result._edits.add(await PlaylistEvent.read(id, row as List<dynamic>));
    }
    result._rebuild();
    return result;
  }

  SharedPlaylist merge(SharedPlaylist other) {
    if (id != other.id || owner != other.owner) {
      throw const FormatException('Wrong playlist');
    }
    final result = SharedPlaylist._(id);
    if (_policy.first.signature != other._policy.first.signature) {
      throw const FormatException('Different founding event');
    }
    final policy = {
      for (final event in [..._policy, ...other._policy])
        event.signature: event,
    };
    result._policy.addAll(policy.values);
    final edits = {
      for (final e in [..._edits, ...other._edits]) e.signature: e,
    };
    result._edits.addAll(edits.values);
    result._rebuild();
    return result;
  }

  void _rebuild() {
    if (_policy.length > 1024 || _edits.length > 10000) {
      throw const FormatException('Oversized history');
    }
    _policy.sort(_compare);
    final cuts = <(String, String, Set<String>)>[];
    for (final e in _policy) {
      if (e.author != owner) throw const FormatException('Invalid authority');
      _authority.record(e);
      _clock = e.clock;
      final args = e.args;
      switch (e.action) {
        case 'create':
          if (args.length != 2) {
            throw const FormatException('Invalid owner');
          }
          checkedName(name);
          _members[owner] = (
            name: checkedName(args[1] as String),
            role: MemberRole.owner,
          );
          _names[owner] = _members[owner]!.name;
        case 'role':
          final peer = args[0] as String;
          decodeKey(peer);
          if (peer == owner || args.length != 4) {
            throw const FormatException('Invalid role');
          }
          final label = checkedName(args[1] as String);
          final role = args[2] == null
              ? null
              : MemberRole.values.byName(args[2] as String);
          if (role == MemberRole.owner) {
            throw const FormatException('Invalid owner');
          }
          if (role != MemberRole.editor) {
            cuts.add((
              e.signature,
              peer,
              (args[3] as List<dynamic>).cast<String>().toSet(),
            ));
          }
          _names[peer] = label;
        case 'approve':
          _approved.add(args.single as String);
        case 'close':
          _members.clear();
        default:
          throw const FormatException('Invalid membership event');
      }
    }
    if (!closed) {
      for (final peer in _names.keys.where((id) => id != owner)) {
        final choices = _authority.decisions(peer);
        final role = _authority.effective(choices);
        if (_authority.conflicting(choices)) {
          _conflicts[peer] = List.unmodifiable(choices);
        }
        if (role != null) _members[peer] = (name: by(peer), role: role);
      }
    }
    _edits.sort(_compare);
    final seen = <String>{};
    for (final e in _edits) {
      if (e.clock > _policy.last.clock + _edits.length ||
          !seen.add(e.signature)) {
        throw const FormatException('Invalid edit');
      }
      final visible = _authority.checkEdit(e, owner);
      if (e.clock > _clock) _clock = e.clock;
      for (final (cut, peer, keep) in cuts) {
        if (!visible.contains(cut) &&
            peer == e.author &&
            !keep.contains(e.signature)) {
          _blocked.add(e.signature);
        }
      }
      final apply = !blocked(e);
      switch (e.action) {
        case 'add':
          for (final row in e.args) {
            final track = PlaylistOffer.publicTrack(
              MusicTrack.fromJson(jsonMap(row)),
            );
            if (apply && !_tracks.containsKey(track.id)) {
              _tracks[track.id] = track;
              _addedBy[track.id] = e.author;
            }
          }
        case 'remove':
          final id = e.args.single as String;
          if (apply) {
            _tracks.remove(id);
            _addedBy.remove(id);
          }
        case 'order':
          final ids = e.args.cast<String>();
          if (ids.length != ids.toSet().length) {
            throw const FormatException('Duplicate ID');
          }
          if (apply) {
            final next = {
              for (final id in ids)
                if (_tracks.containsKey(id)) id: _tracks[id]!,
              ..._tracks,
            };
            _tracks
              ..clear()
              ..addAll(next);
          }
        default:
          throw const FormatException('Invalid playlist action');
      }
    }
    if (_tracks.length > 10000) throw const FormatException('Too many tracks');
  }
}
