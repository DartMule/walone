import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../music/presentation/music_cubit.dart';
import '../../profile/data/profile_store.dart';
import '../../statistics/data/statistics_database.dart';
import '../../statistics/data/statistics_sync.dart';
import '../../statistics/presentation/statistics_cubit.dart';
import 'auto_sync.dart';
import 'lan_discovery.dart';
import 'library_space.dart';
import 'pair_invite.dart';
import 'paired_devices.dart';
import 'remote_channel.dart';
import 'remote_player.dart';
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

enum SyncOutcome { complete, partial, cancelled, failed, uncertain }

class StatisticsService extends ChangeNotifier {
  StatisticsService(this.store, this.statistics, {this.music, this.player});
  final RemotePlayer? player;
  final MusicCubit? music;
  bool libraryMode = false;
  int missing = 0, missingBytes = 0;
  LibrarySpace? space;
  int peerDeferred = 0;
  static const port = LanDiscovery.port;
  static const _remotePort = LanDiscovery.remotePort;
  final _remoteListeners = <String, ServerSocket>{};
  final _sessions = <StatisticsConnection>{};

  Future<void> permitRemote(DeviceLink link, bool enabled) async {
    if (_closed) throw StateError('Closed');
    await _devices!.configure(
      link.peer.deviceId,
      origin: link.statisticsOrigin,
      remote: enabled,
    );
    if (!enabled) {
      for (final session in _sessions.toList()) {
        if (session.authenticatedPeer == link.peer.deviceId) session.cancel();
      }
    }
    await refresh();
  }

  Future<void> permitCatalog(DeviceLink link, bool enabled) async {
    if (_closed || player == null) throw StateError('Remote unavailable');
    await _devices!.configure(
      link.peer.deviceId,
      origin: link.statisticsOrigin,
      catalog: enabled,
    );
    await refresh();
  }

  Future<void> openRemote(DeviceLink link, RemoteSession session) async {
    final ip = InternetAddress.tryParse(endpoint(link) ?? '');
    if (_closed || !link.remote || ip == null || !isPrivateLan(ip)) {
      throw const SyncDenied();
    }
    final connection = StatisticsConnection(
      _devices!,
      statistics,
      (_, _, _) {},
      remote: session,
    );
    _sessions.add(connection);
    try {
      await connection.connect(link.peer.deviceId, ip, _remotePort);
    } finally {
      _sessions.remove(connection);
    }
  }

  Future<void> _acceptRemote(Socket raw) async {
    if (_closed ||
        player == null ||
        _devices == null ||
        _sessions.length >= 4 ||
        !isPrivateLan(raw.remoteAddress)) {
      raw.destroy();
      return;
    }
    final connection = StatisticsConnection(
      _devices!,
      statistics,
      (_, _, _) {},
      remote: (channel, check) => channel.serve(player!, check),
    );
    _sessions.add(connection);
    try {
      await connection.accept(raw);
    } catch (_) {
      // Закрытие пульта или отзыв прав завершает сеанс без повторения команд.
    } finally {
      _sessions.remove(connection);
    }
  }

  late final _discovery = LanDiscovery(() {
    if (_closed) return;
    _schedule();
    notifyListeners();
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
    _schedule();
    notifyListeners();
  }

  Timer? _pending;
  final _attempts = <(String, bool), String>{};
  final _recent = <(String, bool), DateTime>{};
  bool _checking = false;

  Future<void> setAuto(DeviceLink link, AutoSync settings) async {
    if (busy || _closed) throw StateError('Sync unavailable');
    final id = link.peer.deviceId;
    await _devices!.configure(
      id,
      origin: link.statisticsOrigin,
      auto: settings.limited(allowed(link), music != null && link.music),
    );
    _attempts.removeWhere((key, _) => key.$1 == id);
    _recent.removeWhere((key, _) => key.$1 == id);
    await refresh();
  }

  Iterable<(DeviceLink, bool)> get _candidates sync* {
    for (final link in links) {
      if (!automatic(link)) continue;
      for (final library in [false, true]) {
        final key = (link.peer.deviceId, library);
        if (_attempts.containsKey(key) || _recent.containsKey(key)) continue;
        final enabled = library
            ? link.music && music != null && link.auto.music
            : allowed(link) && link.auto.statistics;
        if (enabled) yield (link, library);
      }
    }
  }

  // Повторные объявления Bonjour и refresh после обмена не создают новую встречу.
  void _schedule() {
    _attempts.removeWhere((key, ip) => _discovery.found[key.$1] != ip);
    _recent.removeWhere((_, until) => !until.isAfter(DateTime.now()));
    if (_closed || busy || _checking || _pending != null) return;
    final owner = _devices?.owner.deviceId;
    final peer = _candidates.firstOrNull?.$1.peer.deviceId;
    if (owner == null || peer == null) return;
    // При одностороннем обнаружении соединение сможет начать и устройство с большим ID.
    _pending = Timer(
      Duration(seconds: owner.compareTo(peer) < 0 ? 1 : 5),
      () => unawaited(_startAuto()),
    );
  }

  Future<void> _startAuto() async {
    _pending = null;
    if (_closed || busy) return;
    _checking = true;
    try {
      for (final (link, library) in _candidates) {
        final ip = discovered(link)!;
        if (!await link.auto.allows(library)) continue;
        if (_closed ||
            busy ||
            !links.contains(link) ||
            !automatic(link) ||
            discovered(link) != ip) {
          return;
        }
        _attempts[(link.peer.deviceId, library)] = ip;
        await synchronize(link, library: library, auto: true);
        return;
      }
    } finally {
      _checking = false;
    }
  }

  int resumed = 0;
  int newRevocations = 0;
  int recordsSent = 0, recordsReceived = 0;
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
        final personal = links.any(
          (l) => allowed(l) || music != null && l.music,
        );
        final enabled = personal || links.any((l) => l.remote);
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
        final remote = player != null && links.any((l) => l.remote);
        await _listen(_listeners, personal ? local : [], port, _accept);
        await _listen(
          _remoteListeners,
          remote ? local : [],
          _remotePort,
          _acceptRemote,
        );
        unavailable =
            personal && _listeners.isEmpty ||
            remote && _remoteListeners.isEmpty;
        final peers = [
          for (final link in links)
            if (link.remote || allowed(link) || music != null && link.music)
              link.peer,
        ];
        _manual.removeWhere(
          (id, _) => !peers.any((peer) => peer.deviceId == id),
        );
        if (!_closed && enabled && local.isNotEmpty) {
          await _discovery.update(
            devices!,
            peers,
            addresses.isEmpty ? _remoteListeners.keys.toList() : addresses,
            servicePort: addresses.isEmpty ? _remotePort : port,
          );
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

  Future<void> continuePlayback(DeviceLink link) async {
    final point = link.remotePosition;
    if (_closed || busy || music == null || point == null) {
      throw StateError('Playback unavailable');
    }
    final current = (await _devices!.links())
        .where((l) => l.peer.deviceId == link.peer.deviceId)
        .firstOrNull;
    if (_closed ||
        busy ||
        current == null ||
        !current.music ||
        current.remotePosition != point) {
      throw StateError('Playback position changed');
    }
    await music!.continueFrom(point);
  }

  Future<void> permitMusic(
    String id,
    bool enabled, {
    String? address,
    bool? sharePosition,
  }) async {
    if (_closed || busy || music == null) throw StateError('Sync unavailable');
    await _devices!.configureMusic(
      id,
      enabled: enabled,
      address: address,
      sharePosition: sharePosition,
    );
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

  Future<SyncOutcome> synchronize(
    DeviceLink link, {
    bool library = false,
    bool auto = false,
  }) async {
    if (auto && !automatic(link)) return SyncOutcome.failed;
    final ip = InternetAddress.tryParse(endpoint(link) ?? '');
    if (ip == null ||
        !isPrivateLan(ip) ||
        (library ? !link.music : !allowed(link)) ||
        busy ||
        _closed) {
      return SyncOutcome.failed;
    }
    return _run(
      (exchange) => exchange.connect(
        link.peer.deviceId,
        ip,
        port,
        library: library,
        auto: auto,
      ),
    );
  }

  Future<SyncOutcome> _run(
    Future<void> Function(StatisticsConnection) start,
  ) async {
    newRevocations = resumed = sent = received = total = legacyDays = missing =
        missingBytes = 0;
    recordsSent = recordsReceived = 0;
    space = null;
    peerDeferred = 0;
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
      space = _active!.space;
      peerDeferred = _active!.peerDeferred;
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
      recordsSent = connection.recordsSent;
      recordsReceived = connection.recordsReceived;
      legacyDays = connection.legacyDays;
      state = connection.unchanged
          ? ExchangeState.unchanged
          : ExchangeState.done;
      return missing > 0 ||
              peerDeferred > 0 ||
              (space?.deferred.isNotEmpty ?? false)
          ? SyncOutcome.partial
          : SyncOutcome.complete;
    } catch (_) {
      state = connection.committed
          ? ExchangeState.uncertain
          : _cancelled
          ? ExchangeState.cancelled
          : ExchangeState.failed;
      return switch (state) {
        ExchangeState.uncertain => SyncOutcome.uncertain,
        ExchangeState.cancelled => SyncOutcome.cancelled,
        _ => SyncOutcome.failed,
      };
    } finally {
      final peer = connection.authenticatedPeer;
      if (peer != null) {
        final key = (peer, connection.libraryMode);
        final ip = _discovery.found[peer];
        if (ip != null) _attempts[key] = ip;
        _recent[key] = DateTime.now().add(const Duration(minutes: 2));
      }
      newRevocations = connection.newRevocations;
      _elapsed.stop();
      _active = null;
      if (!_closed) await refresh();
    }
  }

  void cancel() {
    _cancelled = true;
    _active?.cancel();
  }

  Future<void> _listen(
    Map<String, ServerSocket> listeners,
    List<InternetAddress> ips,
    int port,
    void Function(Socket) accept,
  ) async {
    for (final key in listeners.keys.toList()) {
      if (!ips.any((a) => a.address == key)) {
        await listeners.remove(key)?.close();
      }
    }
    for (final ip in ips) {
      if (_closed || listeners.containsKey(ip.address)) continue;
      try {
        final server = await ServerSocket.bind(ip, port);
        if (_closed) {
          await server.close();
          return;
        }
        listeners[ip.address] = server;
        server.listen(
          accept,
          onError: (Object error) => unawaited(server.close()),
          onDone: () {
            if (listeners[ip.address] == server) listeners.remove(ip.address);
          },
        );
      } on SocketException {
        // Другой интерфейс всё ещё может принимать подключения.
      }
    }
  }

  Future<void> _stopListening() async {
    await _listen(_remoteListeners, [], _remotePort, _acceptRemote);
    await _discovery.stop();
    for (final ip in addresses) {
      await _listeners.remove(ip)?.close();
    }
  }

  Future<void> close() async {
    _closed = true;
    for (final session in _sessions.toList()) {
      session.cancel();
    }
    _pending?.cancel();
    cancel();
    _timer?.cancel();
    await _refreshing;
    _timer?.cancel();
    await _stopListening();
    dispose();
  }
}
