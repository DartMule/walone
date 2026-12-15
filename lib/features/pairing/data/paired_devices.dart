import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/storage.dart';
import '../../profile/data/profile_store.dart';

class DeviceLink {
  const DeviceLink(
    this.peer, {
    this.address,
    this.statisticsOrigin,
    this.lastSyncMs,
    this.music = false,
    this.lastMusicMs,
  });
  final LocalProfile peer;
  final String? address;
  // Очистка истории меняет локальный источник и аннулирует разрешение.
  final String? statisticsOrigin;
  final int? lastSyncMs, lastMusicMs;
  final bool music;

  Map<String, dynamic> get json => {
    ...peer.json,
    'address': address,
    'music': music,
    'lastMusicMs': lastMusicMs,
    'statisticsOrigin': statisticsOrigin,
    'lastSyncMs': lastSyncMs,
  };
}

class PairedDevices {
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

  Future<List<DeviceLink>> links() async {
    final data = await _file.read();
    if (data == null) return [];
    if (data['version'] != 1 || data['owner'] != owner.deviceId) {
      throw const FormatException('Unexpected device list');
    }
    final peers = data['peers'] as List<dynamic>;
    if (!await ProfileStore.verifyPairing(owner, [
      'devices',
      owner.deviceId,
      peers,
    ], data['signature'] as String)) {
      throw const FormatException('Invalid device list signature');
    }
    return [
      for (final entry in peers.map(jsonMap))
        DeviceLink(
          await ProfileStore.verifiedProfile(entry),
          address: entry['address'] as String?,
          music: entry['music'] == true,
          lastMusicMs: entry['lastMusicMs'] as int?,
          statisticsOrigin: entry['statisticsOrigin'] as String?,
          lastSyncMs: entry['lastSyncMs'] as int?,
        ),
    ];
  }

  Future<void> remember(LocalProfile peer, {String? address}) async {
    if (peer.deviceId == owner.deviceId || !await peer.verify()) {
      throw const FormatException('Invalid peer');
    }
    await _edit((links) {
      links.removeWhere((p) => p.peer.deviceId == peer.deviceId);
      links.insert(0, DeviceLink(peer, address: address));
    });
  }

  Future<void> forget(String deviceId) =>
      _edit((links) => links.removeWhere((p) => p.peer.deviceId == deviceId));

  Future<void> configureMusic(
    String deviceId, {
    required bool enabled,
    String? address,
    bool completed = false,
  }) => _edit((links) {
    final i = links.indexWhere((e) => e.peer.deviceId == deviceId);
    if (i < 0) throw StateError('Unknown device');
    final old = links[i];
    if (completed && !old.music) throw StateError('Access changed');
    links[i] = DeviceLink(
      old.peer,
      address: address ?? old.address,
      statisticsOrigin: old.statisticsOrigin,
      lastSyncMs: old.lastSyncMs,
      music: enabled,
      lastMusicMs: completed
          ? DateTime.now().millisecondsSinceEpoch
          : old.lastMusicMs,
    );
  });

  Future<void> configure(
    String deviceId, {
    required String? origin,
    String? address,
    bool completed = false,
  }) => _edit((links) {
    final i = links.indexWhere((e) => e.peer.deviceId == deviceId);
    if (i < 0) throw StateError('Unknown device');
    final old = links[i];
    if (completed && old.statisticsOrigin != origin) {
      throw StateError('Access changed');
    }
    links[i] = DeviceLink(
      old.peer,
      music: old.music,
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
  Future<void> _edit(void Function(List<DeviceLink>) change) {
    final next = _writes.then((_) async {
      final devices = await links();
      change(devices);
      final entries = devices.map((p) => p.json).toList();
      final signature = await store.signPairing(owner, [
        'devices',
        owner.deviceId,
        entries,
      ]);
      await _file.write({
        'version': 1,
        'owner': owner.deviceId,
        'peers': entries,
        'signature': signature,
      });
    });
    _writes = next.catchError((Object _) {});
    return next;
  }
}
