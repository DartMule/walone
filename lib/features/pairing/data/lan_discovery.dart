import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:nsd/nsd.dart' as nsd;
import 'package:uuid/uuid.dart';

import '../../profile/data/profile_store.dart';
import 'pair_invite.dart';
import 'paired_devices.dart';

/// DNS-SD помогает найти адрес. Перед обменом TLS заново проверяет ключи.
class LanDiscovery {
  LanDiscovery(this.changed);
  final void Function() changed;
  static const serviceType = '_walone._tcp';
  static const port = 48732;
  static const remotePort = 48733;
  static const _scope = 'walone/lan/v1';
  nsd.Discovery? _browser;
  nsd.Registration? _registration;
  String? _advertising;
  DateTime? _expires;
  List<LocalProfile> _peers = [];
  Map<String, String> found = {};
  int _revision = 0;

  static String _key(String name, String ip) =>
      sha256.convert(utf8.encode('$name/$ip')).toString().substring(0, 8);

  static Future<nsd.Service> announcement(
    PairedDevices devices,
    List<String> addresses, {
    int servicePort = port,
  }) async {
    final name = const Uuid().v4();
    return nsd.Service(
      name: name,
      type: serviceType,
      port: servicePort,
      txt: {
        for (final ip in addresses.take(8))
          _key(name, ip): utf8.encode(
            await devices.store.signPairing(devices.owner, [
              _scope,
              name,
              ip,
              servicePort,
            ]),
          ),
      },
    );
  }

  static Future<Map<String, String>> identify(
    Iterable<nsd.Service> services,
    List<LocalProfile> peers,
  ) async {
    final result = <String, String>{};
    for (final service in services.take(64)) {
      final name = service.name;
      final advertised = service.port;
      if (name == null ||
          name.length != 36 ||
          advertised == null ||
          advertised != port && advertised != remotePort) {
        continue;
      }
      for (final ip
          in (service.addresses ?? <InternetAddress>[])
              .where(isPrivateLan)
              .take(8)) {
        final bytes = service.txt?[_key(name, ip.address)];
        if (bytes == null || bytes.length != 88) continue;
        try {
          final proof = ascii.decode(bytes);
          if (base64Url.decode(proof).length != 64) continue;
          for (final peer in peers) {
            if (await ProfileStore.verifyPairing(peer, [
              _scope,
              name,
              ip.address,
              advertised,
            ], proof)) {
              result[peer.deviceId] = ip.address;
              break;
            }
          }
        } catch (_) {
          // Игнорируем некорректное объявление в локальной сети.
        }
      }
    }
    return result;
  }

  Timer? _debounce;

  void _scan() {
    final revision = ++_revision;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 150), () async {
      final matches = await identify(_browser?.services ?? [], _peers);
      if (revision != _revision) return;
      found = matches;
      changed();
    });
  }

  Future<void> update(
    PairedDevices devices,
    List<LocalProfile> peers,
    List<String> addresses, {
    int servicePort = port,
  }) async {
    _peers = peers;
    found.removeWhere((id, _) => !peers.any((peer) => peer.deviceId == id));
    final key = [devices.owner.deviceId, servicePort, ...addresses].join('/');
    if (_advertising != key || (_expires?.isBefore(DateTime.now()) ?? false)) {
      await _withdraw();
    }
    if (_browser == null) {
      try {
        _browser = await nsd.startDiscovery(
          serviceType,
          ipLookupType: nsd.IpLookupType.v4,
        );
        _browser!.addListener(_scan);
      } catch (_) {
        // Ручное подключение работает и при недоступном DNS-SD.
      }
    }
    _scan();
    if (addresses.isNotEmpty && _registration == null) {
      try {
        _registration = await nsd.register(
          await announcement(devices, addresses, servicePort: servicePort),
        );
        _advertising = key;
        _expires = DateTime.now().add(const Duration(minutes: 15));
      } catch (_) {
        // Повторим при следующем обновлении интерфейсов.
      }
    }
  }

  Future<void> _withdraw() async {
    final registration = _registration;
    _registration = null;
    _advertising = null;
    if (registration != null) {
      try {
        await nsd.unregister(registration);
      } catch (_) {
        // Интерфейс уже мог отключиться.
      }
    }
  }

  Future<void> stop() async {
    _revision++;
    _debounce?.cancel();
    _peers = [];
    found = {};
    final browser = _browser;
    _browser = null;
    browser?.removeListener(_scan);
    await _withdraw();
    if (browser != null) {
      try {
        await nsd.stopDiscovery(browser);
      } catch (_) {
        // Поиск мог завершиться вместе с сетью.
      }
    }
  }
}
