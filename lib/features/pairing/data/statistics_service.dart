import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../music/presentation/music_cubit.dart';
import '../../profile/data/profile_store.dart';
import '../../statistics/data/statistics_database.dart';
import '../../statistics/data/statistics_sync.dart';
import '../../statistics/presentation/statistics_cubit.dart';
import 'lan_discovery.dart';
import 'pair_invite.dart';
import 'paired_devices.dart';
import 'statistics_connection.dart';

enum ExchangeState {
  idle,
  connecting,
  transferring,
  done,
  unchanged,
  cancelled,
  failed,
  uncertain,
}

class StatisticsService extends ChangeNotifier {
  StatisticsService(this.store, this.statistics, {this.music});
  final MusicCubit? music;
  bool libraryMode = false;
  int missing = 0, missingBytes = 0;
  static const port = LanDiscovery.port;
  late final _discovery = LanDiscovery(() {
    if (!_closed) notifyListeners();
  });
  final _manual = <String, String>{};
  String? discovered(DeviceLink link) => _discovery.found[link.peer.deviceId];
  String? endpoint(DeviceLink link) =>
      _manual[link.peer.deviceId] ?? discovered(link) ?? link.address;
  bool automatic(DeviceLink link) =>
      !_manual.containsKey(link.peer.deviceId) && discovered(link) != null;
  void overrideAddress(String id, String address) {
    if (address.isEmpty) {
      _manual.remove(id);
    } else {
      _manual[id] = address;
    }
    notifyListeners();
  }

  int resumed = 0;
  final ProfileStore store;
  final StatisticsCubit statistics;
  final _listeners = <String, ServerSocket>{};
  Timer? _timer;
  StatisticsConnection? _active;
  Future<void> _refreshing = Future.value();
  bool _closed = false;
  bool _cancelled = false;
  String? _origin;
  PairedDevices? _devices;
  List<DeviceLink> links = [];
  List<String> get addresses => _listeners.keys.toList();
  List<String> interfaces = [];
  bool unavailable = false;
  final _elapsed = Stopwatch();
  double get rate =>
      (sent + received) *
      1000 /
      _elapsed.elapsedMilliseconds.clamp(1, 1 << 32) /
      1024;
  bool get busy => _active != null;
  bool allowed(DeviceLink link) =>
      _origin != null && link.statisticsOrigin == _origin;
  ExchangeState state = ExchangeState.idle;
  int sent = 0, received = 0, total = 0, legacyDays = 0;

  Future<void> refresh() {
    _refreshing = _refreshing.then((_) async {
      if (_closed) return;
      try {
        final profile = await store.read();
        final devices = _devices = profile == null
            ? null
            : PairedDevices(store, profile);
        links = await devices?.links() ?? [];
        _origin = links.isEmpty
            ? null
            : await statistics.database.currentOrigin();
        unavailable = false;
        final enabled = links.any(
          (l) => allowed(l) || music != null && l.music,
        );
        if (enabled) {
          _timer ??= Timer.periodic(
            const Duration(seconds: 45),
            (_) => unawaited(refresh()),
          );
        } else {
          _timer?.cancel();
          _timer = null;
        }
        final local = links.isEmpty
            ? <InternetAddress>[]
            : await lanAddresses();
        interfaces = local.map((ip) => ip.address).toList();
        final ips = enabled ? local : <InternetAddress>[];
        for (final key in addresses) {
          if (!ips.any((a) => a.address == key)) {
            await _listeners.remove(key)?.close();
          }
        }
        for (final ip in ips) {
          if (_closed || _listeners.containsKey(ip.address)) continue;
          try {
            final server = await ServerSocket.bind(ip, port);
            if (_closed) {
              await server.close();
              return;
            }
            _listeners[ip.address] = server;
            server.listen(
              _accept,
              onError: (Object error) {
                unawaited(server.close());
              },
              onDone: () {
                if (_listeners[ip.address] == server) {
                  _listeners.remove(ip.address);
                }
              },
            );
          } on SocketException {
            // Другой интерфейс всё ещё может принимать подключения.
          }
        }
        unavailable = enabled && _listeners.isEmpty;
        final peers = [
          for (final link in links)
            if (allowed(link) || music != null && link.music) link.peer,
        ];
        _manual.removeWhere(
          (id, _) => !peers.any((peer) => peer.deviceId == id),
        );
        if (!_closed && enabled && local.isNotEmpty) {
          await _discovery.update(devices!, peers, addresses);
        } else {
          await _discovery.stop();
        }
      } catch (_) {
        unavailable = true;
        links = [];
        await _stopListening();
      } finally {
        if (!_closed) notifyListeners();
      }
    });
    return _refreshing;
  }

  Future<void> permitMusic(String id, bool enabled, {String? address}) async {
    if (_closed || busy || music == null) throw StateError('Sync unavailable');
    await _devices!.configureMusic(id, enabled: enabled, address: address);
    state = ExchangeState.idle;
    await refresh();
  }

  Future<void> permit(String id, bool enabled, {String? address}) async {
    if (_closed || busy) throw StateError('Sync busy');
    final origin = enabled
        ? (await statistics.database.history()).origins
              .singleWhere((o) => o.local)
              .origin
        : null;
    await _devices!.configure(id, origin: origin, address: address);
    state = ExchangeState.idle;
    await refresh();
  }

  void _accept(Socket raw) {
    if (_closed ||
        busy ||
        _devices == null ||
        !isPrivateLan(raw.remoteAddress)) {
      raw.destroy();
      return;
    }
    unawaited(_run((exchange) => exchange.accept(raw)));
  }

  Future<void> synchronize(DeviceLink link, {bool library = false}) async {
    final ip = InternetAddress.tryParse(endpoint(link) ?? '');
    if (ip == null ||
        !isPrivateLan(ip) ||
        (library ? !link.music : !allowed(link)) ||
        busy ||
        _closed) {
      return;
    }
    await _run(
      (exchange) =>
          exchange.connect(link.peer.deviceId, ip, port, library: library),
    );
  }

  Future<void> _run(Future<void> Function(StatisticsConnection) start) async {
    resumed = sent = received = total = legacyDays = missing = missingBytes = 0;
    libraryMode = false;
    state = ExchangeState.connecting;
    _cancelled = false;
    _elapsed.reset();
    final connection = _active = StatisticsConnection(_devices!, statistics, (
      s,
      r,
      t,
    ) {
      if (_closed) return;
      _elapsed.start();
      resumed = _active!.resumed;
      libraryMode = _active!.libraryMode;
      state = ExchangeState.transferring;
      sent = s;
      received = r;
      total = t;
      notifyListeners();
    }, music: music);
    notifyListeners();
    try {
      await start(connection);
      libraryMode = connection.libraryMode;
      missing = connection.missing;
      missingBytes = connection.missingBytes;
      legacyDays = connection.legacyDays;
      state = connection.unchanged
          ? ExchangeState.unchanged
          : ExchangeState.done;
    } catch (_) {
      state = connection.committed
          ? ExchangeState.uncertain
          : _cancelled
          ? ExchangeState.cancelled
          : ExchangeState.failed;
    } finally {
      _elapsed.stop();
      _active = null;
      if (!_closed) await refresh();
    }
  }

  void cancel() {
    _cancelled = true;
    _active?.cancel();
  }

  Future<void> _stopListening() async {
    await _discovery.stop();
    for (final ip in addresses) {
      await _listeners.remove(ip)?.close();
    }
  }

  Future<void> close() async {
    _closed = true;
    cancel();
    _timer?.cancel();
    await _refreshing;
    _timer?.cancel();
    await _stopListening();
    dispose();
  }
}
