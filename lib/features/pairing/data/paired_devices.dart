import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/storage.dart';
import '../../music/domain/music.dart';
import '../../profile/data/profile_store.dart';
import 'auto_sync.dart';

class DeviceLink {
  const DeviceLink(
    this.peer, {
    this.address,
    this.auto = const AutoSync(),
    this.statisticsOrigin,
    this.lastSyncMs,
    this.music = false,
    this.remote = false,
    this.catalog = false,
    this.lastMusicMs,
    this.sharePosition = false,
    this.remotePosition,
  });
  final LocalProfile peer;
  final String? address;
  final AutoSync auto;
  // Очистка истории меняет локальный источник и аннулирует разрешение.
  final String? statisticsOrigin;
  final int? lastSyncMs, lastMusicMs;
  final bool music;
  final bool remote;
  final bool catalog;
  final bool sharePosition;
  final PlaybackPoint? remotePosition;

  Map<String, dynamic> get json => {
    ...peer.json,
    ...auto.json,
    'address': address,
    'music': music,
    'remote': remote,
    'catalog': catalog,
    'sharePosition': sharePosition,
    if (remotePosition != null) 'remotePosition': remotePosition!.json,
    'lastMusicMs': lastMusicMs,
    'statisticsOrigin': statisticsOrigin,
    'lastSyncMs': lastSyncMs,
  };
}

class DeviceRevoked implements Exception {
  const DeviceRevoked();
}

typedef _Trust = ({List<DeviceLink> links, Map<String, String> revoked});

class PairedDevices {
  static const maxRevocations = 4096;
  PairedDevices(this.store, this.owner)
    : _file = JsonStore(
        File(p.join(store.directory.path, 'paired-devices.json')),
      );
  final ProfileStore store;
  final LocalProfile owner;
  final JsonStore _file;

  Future<List<LocalProfile>> list() async => [
    for (final link in await links()) link.peer,
  ];

  Future<List<DeviceLink>> links() async => (await _read()).links;

  Future<Map<String, String>> revocations() async => (await _read()).revoked;

  Future<_Trust> _read() async {
    final data = await _file.read();
    if (data == null) {
      return (links: <DeviceLink>[], revoked: <String, String>{});
    }
    final version = data['version'];
    if ((version != 1 && version != 2) || data['owner'] != owner.deviceId) {
      throw const FormatException('Unexpected device list');
    }
    final peers = data['peers'] as List<dynamic>;
    final revoked = version == 1
        ? <String, String>{}
        : Map<String, String>.from(jsonMap(data['revoked']));
    if (!await ProfileStore.verifyPairing(owner, [
      version == 1 ? 'devices' : 'devices/v2',
      owner.deviceId,
      peers,
      if (version == 2) revoked,
    ], data['signature'] as String)) {
      throw const FormatException('Invalid device list signature');
    }
    final links = <DeviceLink>[];
    for (final entry in peers.map(jsonMap)) {
      final peer = await ProfileStore.verifiedProfile(entry);
      if (revoked.containsKey(peer.deviceId)) {
        throw const FormatException('Revoked device in paired list');
      }
      links.add(
        DeviceLink(
          peer,
          auto: AutoSync.read(entry),
          address: entry['address'] as String?,
          remote: entry['remote'] == true,
          catalog: entry['remote'] == true && entry['catalog'] == true,
          music: entry['music'] == true,
          sharePosition: entry['sharePosition'] as bool? ?? peer.id == owner.id,
          remotePosition: PlaybackPointData.read(entry['remotePosition']),
          lastMusicMs: entry['lastMusicMs'] as int?,
          statisticsOrigin: entry['statisticsOrigin'] as String?,
          lastSyncMs: entry['lastSyncMs'] as int?,
        ),
      );
    }
    return (links: links, revoked: revoked);
  }

  Future<void> checkPairable(String id) async {
    if ((await revocations()).containsKey(id)) throw const DeviceRevoked();
  }

  Future<void> remember(LocalProfile peer, {String? address}) async {
    if (peer.deviceId == owner.deviceId || !await peer.verify()) {
      throw const FormatException('Invalid peer');
    }
    await _edit((links, revoked) {
      if (revoked.containsKey(peer.deviceId)) throw const DeviceRevoked();
      links.removeWhere((p) => p.peer.deviceId == peer.deviceId);
      links.insert(
        0,
        DeviceLink(peer, address: address, sharePosition: peer.id == owner.id),
      );
    });
  }

  Future<void> forget(String deviceId) => _edit(
    (links, _) => links.removeWhere((p) => p.peer.deviceId == deviceId),
  );

  Future<void> revoke(String id) async {
    final proof = await store.signRevocation(owner, id);
    await _edit((links, revoked) {
      if (revoked.containsKey(id)) return;
      if (id == owner.deviceId ||
          !links.any((link) => link.peer.deviceId == id)) {
        throw StateError('Unknown device');
      }
      revoked[id] = proof;
      links.removeWhere((link) => link.peer.deviceId == id);
    });
  }

  // Проверяем весь пакет до записи. Сохраняем отзыв даже для неизвестного
  // устройства, чтобы передать его дальше и запретить повторное сопряжение.
  Future<int> mergeRevocations(
    String peerId,
    Map<String, String> incoming,
  ) async {
    if (incoming.length > maxRevocations ||
        incoming.containsKey(owner.deviceId) ||
        incoming.containsKey(peerId)) {
      throw const FormatException('Invalid revocations');
    }
    final known = await revocations();
    final fresh = Map.of(incoming)
      ..removeWhere((id, proof) => known[id] == proof);
    for (final entry in fresh.entries) {
      if (!await ProfileStore.verifyRevocation(
        owner.id,
        entry.key,
        entry.value,
      )) {
        throw const FormatException('Invalid revocation signature');
      }
    }
    if (fresh.isEmpty) return 0;
    var added = 0;
    await _edit((links, revoked) {
      if (!links.any(
        (link) => link.peer.deviceId == peerId && link.peer.id == owner.id,
      )) {
        throw StateError('Untrusted source');
      }
      final before = revoked.length;
      revoked.addAll(fresh);
      added = revoked.length - before;
      links.removeWhere((link) => revoked.containsKey(link.peer.deviceId));
    });
    return added;
  }

  Future<void> configureMusic(
    String deviceId, {
    required bool enabled,
    bool? sharePosition,
    PlaybackPoint? remotePosition,
    String? address,
    bool completed = false,
  }) => _edit((links, _) {
    final i = links.indexWhere((e) => e.peer.deviceId == deviceId);
    if (i < 0) throw StateError('Unknown device');
    final old = links[i];
    if ((completed || sharePosition != null) && !old.music) {
      throw StateError('Access changed');
    }
    links[i] = DeviceLink(
      old.peer,
      address: address ?? old.address,
      statisticsOrigin: old.statisticsOrigin,
      lastSyncMs: old.lastSyncMs,
      music: enabled,
      remote: old.remote,
      catalog: old.catalog,
      auto: old.auto.limited(true, enabled),
      sharePosition: sharePosition ?? old.sharePosition,
      remotePosition: !enabled
          ? null
          : completed
          ? remotePosition
          : old.remotePosition,
      lastMusicMs: completed
          ? DateTime.now().millisecondsSinceEpoch
          : old.lastMusicMs,
    );
  });

  Future<void> configure(
    String deviceId, {
    required String? origin,
    AutoSync? auto,
    bool? remote,
    bool? catalog,
    String? address,
    bool completed = false,
  }) => _edit((links, _) {
    final i = links.indexWhere((e) => e.peer.deviceId == deviceId);
    if (i < 0) throw StateError('Unknown device');
    final old = links[i];
    if (catalog != null && !old.remote) throw StateError('Remote disabled');
    if ((completed || auto != null || remote != null || catalog != null) &&
        old.statisticsOrigin != origin) {
      throw StateError('Access changed');
    }
    links[i] = DeviceLink(
      old.peer,
      music: old.music,
      remote: remote ?? old.remote,
      catalog: (remote ?? old.remote) && (catalog ?? old.catalog),
      auto: (auto ?? old.auto).limited(
        origin != null && origin == old.statisticsOrigin,
        old.music,
      ),
      sharePosition: old.sharePosition,
      remotePosition: old.remotePosition,
      lastMusicMs: old.lastMusicMs,
      address: address ?? old.address,
      statisticsOrigin: origin,
      lastSyncMs: completed
          ? DateTime.now().millisecondsSinceEpoch
          : old.lastSyncMs,
    );
  });

  // Страница профиля и фоновый приём используют один подписанный файл.
  static Future<void> _writes = Future.value();
  Future<void> _edit(
    void Function(List<DeviceLink>, Map<String, String>) change,
  ) {
    final next = _writes.then((_) async {
      final (:links, :revoked) = await _read();
      change(links, revoked);
      if (revoked.length > maxRevocations) {
        throw StateError('Too many revocations');
      }
      final entries = links.map((p) => p.json).toList();
      final signature = await store.signPairing(owner, [
        'devices/v2',
        owner.deviceId,
        entries,
        revoked,
      ]);
      await _file.write({
        'version': 2,
        'owner': owner.deviceId,
        'peers': entries,
        'revoked': revoked,
        'signature': signature,
      });
    });
    _writes = next.catchError((Object _) {});
    return next;
  }
}
