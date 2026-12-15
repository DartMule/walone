import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../../core/byte_reader.dart';
import '../../music/data/music_archive.dart';
import '../../music/data/partial_audio.dart';
import '../../music/domain/library_replica.dart';
import '../../music/domain/music.dart';
import '../../music/presentation/music_cubit.dart';
import '../../profile/data/profile_store.dart';
import '../../shared_playlists/shared_store.dart';
import '../../statistics/data/statistics_sync.dart';
import '../../statistics/presentation/statistics_cubit.dart';
import 'library_space.dart';
import 'paired_devices.dart';
import 'pairing_tls.dart';
import 'record_exchange.dart';
import 'remote_channel.dart';

part 'library_transfer.dart';

const _timeout = Duration(seconds: 15);
const _maxBytes = RecordExchange.maxBytes;
const _scope = 'personal/v3';

class SyncDenied implements Exception {
  const SyncDenied();
}

class StatisticsConnection {
  StatisticsConnection(
    this.devices,
    this.statistics,
    this.onProgress, {
    this.music,
    this.measureSpace = availableBytes,
    this.remote,
  });
  final MusicCubit? music;
  final AvailableBytes measureSpace;
  final RemoteSession? remote;
  LibrarySpace? space;
  int peerDeferred = 0;
  bool libraryMode = false;
  bool automatic = false;
  String? authenticatedPeer;
  int missing = 0, missingBytes = 0, resumed = 0;
  final PairedDevices devices;
  final StatisticsCubit statistics;
  final void Function(int sent, int received, int total) onProgress;
  Socket? _socket;
  bool _cancelled = false;
  bool unchanged = false;
  int legacyDays = 0;
  int newRevocations = 0;
  int recordsSent = 0, recordsReceived = 0;
  bool committed = false;

  void cancel() {
    _cancelled = true;
    _socket?.destroy();
  }

  void _check() {
    if (_cancelled) throw const SyncDenied();
  }

  Future<DeviceLink> _trusted(String id) async {
    final origin = remote == null && !libraryMode
        ? await statistics.database.currentOrigin()
        : null;
    final link = (await devices.links())
        .where((l) => l.peer.deviceId == id)
        .firstOrNull;
    _check();
    if (link == null ||
        (remote != null
            ? !link.remote
            : libraryMode
            ? music == null || !link.music
            : origin == null || origin != link.statisticsOrigin)) {
      throw const SyncDenied();
    }
    if (automatic && !await link.auto.allows(libraryMode)) {
      throw const SyncDenied();
    }
    _check();
    return link;
  }

  Future<Uint8List> _sign(List<Object> fields) async => base64Url.decode(
    await devices.store.signPairing(devices.owner, [_scope, ...fields]),
  );

  Future<void> _verify(
    LocalProfile peer,
    List<Object> fields,
    Uint8List signature,
  ) async {
    if (!await ProfileStore.verifyPairing(peer, [
      _scope,
      ...fields,
    ], base64Url.encode(signature))) {
      throw const SyncDenied();
    }
  }

  // До TLS передаются только отпечаток временного сертификата, вызов и подпись.
  Future<void> connect(
    String peerId,
    InternetAddress address,
    int port, {
    bool library = false,
    bool auto = false,
  }) async {
    if (remote != null && (library || auto)) throw const SyncDenied();
    automatic = auto;
    libraryMode = library;
    final peer = (await _trusted(peerId)).peer;
    final raw = _socket = await Socket.connect(
      address,
      port,
      timeout: _timeout,
    );
    try {
      _check();
      final preface = await ByteReader(raw).take(128).timeout(_timeout);
      final pin = encodeKey(preface.sublist(0, 32));
      final challenge = encodeKey(preface.sublist(32, 64));
      await _verify(peer, ['listen', pin, challenge], preface.sublist(64));
      final socket = await SecureSocket.secure(
        raw,
        context: tlsContext(),
        onBadCertificate: (cert) => fingerprint(cert.der) == pin,
      ).timeout(_timeout);
      _socket = socket;
      if (fingerprint(socket.peerCertificate!.der) != pin) {
        throw const SyncDenied();
      }
      final wire = ByteReader(socket);
      final nonce = encodeKey(randomBytes(32));
      final me = devices.owner.deviceId;
      final fields = [
        pin,
        challenge,
        nonce,
        peerId,
        me,
        remote != null
            ? 'remote/v1'
            : library
            ? 'music/v4'
            : false,
        if (automatic) 'auto/v1',
        if (peer.id == devices.owner.id) 'revocations/v1/${peer.id}',
      ];
      socket.add([
        ...decodeKey(me),
        ...decodeKey(nonce),
        remote != null ? 16 : (library ? 4 : 0) | (automatic ? 8 : 0),
        ...await _sign(['join', ...fields]),
      ]);
      await socket.flush().timeout(_timeout);
      await _verify(peer, [
        'accept',
        ...fields,
      ], await wire.take(64).timeout(_timeout));
      await _exchange(socket, wire, peerId, false);
    } finally {
      _socket?.destroy();
    }
  }

  Future<void> accept(Socket raw) async {
    _socket = raw;
    try {
      final tls = await ephemeralCertificate();
      _check();
      final challenge = encodeKey(randomBytes(32));
      raw.add([
        ...decodeKey(tls.pin),
        ...decodeKey(challenge),
        ...await _sign(['listen', tls.pin, challenge]),
      ]);
      await raw.flush().timeout(_timeout);
      final socket = await SecureSocket.secureServer(
        raw,
        tls.context,
      ).timeout(_timeout);
      _socket = socket;
      final wire = ByteReader(socket);
      final hello = await wire.take(129).timeout(_timeout);
      if (remote != null ? hello[64] != 16 : (hello[64] & ~12) != 0) {
        throw const SyncDenied();
      }
      automatic = (hello[64] & 8) != 0;
      libraryMode = (hello[64] & 4) != 0;
      final peerId = encodeKey(hello.sublist(0, 32));
      final peer = (await _trusted(peerId)).peer;
      final nonce = encodeKey(hello.sublist(32, 64));
      final fields = [
        tls.pin,
        challenge,
        nonce,
        devices.owner.deviceId,
        peerId,
        remote != null
            ? 'remote/v1'
            : libraryMode
            ? 'music/v4'
            : false,
        if (automatic) 'auto/v1',
        if (peer.id == devices.owner.id) 'revocations/v1/${peer.id}',
      ];
      await _verify(peer, ['join', ...fields], hello.sublist(65));
      socket.add(await _sign(['accept', ...fields]));
      await socket.flush().timeout(_timeout);
      await _exchange(socket, wire, peerId, true);
    } finally {
      _socket?.destroy();
    }
  }

  // Только внутри подтверждённого TLS-сеанса одного профиля. Передаём
  // ID отозванных установок и подписи без имён, адресов и активных связей.
  Future<void> _syncRevocations(
    SecureSocket socket,
    ByteReader wire,
    String id,
    bool host,
  ) async {
    final local = await devices.revocations();
    if (local.containsKey(id)) throw const SyncDenied();
    Future<void> send() async {
      _check();
      socket.add(
        (ByteData(4)..setUint32(0, local.length)).buffer.asUint8List(),
      );
      for (final entry in local.entries) {
        socket.add(decodeKey(entry.key));
        socket.add(base64Url.decode(entry.value));
      }
      await socket.flush().timeout(_timeout);
    }

    if (!host) await send();
    final count = ByteData.sublistView(await wire.take(4).timeout(_timeout))
        .getUint32(0);
    if (count > PairedDevices.maxRevocations) {
      throw const FormatException('Too many revocations');
    }
    final incoming = <String, String>{};
    if (count > 0) {
      final bytes = await wire.take(count * 96).timeout(_timeout);
      for (var i = 0; i < bytes.length; i += 96) {
        final target = encodeKey(bytes.sublist(i, i + 32));
        if (incoming.containsKey(target)) {
          throw const FormatException('Duplicate revocation');
        }
        incoming[target] = base64Url.encode(bytes.sublist(i + 32, i + 96));
      }
    }
    if (host) await send();
    _check();
    if (incoming.isNotEmpty) {
      newRevocations = await devices.mergeRevocations(id, incoming);
    }
    await _trusted(id);
    await _barrier(socket, wire, 0);
  }

  Future<void> _exchange(
    SecureSocket socket,
    ByteReader wire,
    String id,
    bool host,
  ) async {
    authenticatedPeer = id;
    final address = socket.remoteAddress.address;
    if ((await _trusted(id)).peer.id == devices.owner.id) {
      await _syncRevocations(socket, wire, id, host);
    }
    if (this.remote case final session?) {
      await session(RemoteChannel(socket, wire), () => _trusted(id));
      await socket.close().timeout(_timeout);
      return;
    }
    if (libraryMode) {
      final point = await _LibraryTransfer(this, socket, wire, host, id).run();
      await devices.configureMusic(
        id,
        enabled: true,
        remotePosition: point,
        address: address,
        completed: true,
      );
      await socket.close().timeout(_timeout);
      return;
    }
    final origin = (await _trusted(id)).statisticsOrigin!;
    await statistics.tick();
    if (statistics.state.error != null) {
      throw StateError('Statistics unavailable');
    }
    final db = statistics.database;
    final rows = await StatisticsSnapshot.rows(await db.snapshot(origin));
    await _trusted(id);
    final remote = await _records(socket, wire, host, rows);
    unchanged = identical(rows, remote);
    if (!unchanged) {
      final incoming = await StatisticsSnapshot.fromRows(remote);
      await _trusted(id);
      await _barrier(socket, wire, 1);
      legacyDays = await db.applySnapshot(incoming, origin, check: _check);
    }
    committed = true;
    await _barrier(socket, wire, 2);
    await devices.configure(
      id,
      origin: origin,
      address: address,
      completed: true,
    );
    await socket.close().timeout(_timeout);
  }

  Future<SyncRows> _records(
    SecureSocket socket,
    ByteReader wire,
    bool host,
    SyncRows rows, {
    bool inventory = false,
  }) async {
    final exchange = RecordExchange(
      (bytes, {required payload}) =>
          _frame(socket, wire, host, bytes, report: payload && !libraryMode),
    );
    final remote = await exchange.run(rows);
    _check();
    if (!inventory) {
      recordsSent += exchange.sent;
      recordsReceived += exchange.received;
    }
    return remote;
  }

  // Сначала обмениваемся длинами, затем по очереди передаём тела кадров.
  Future<Uint8List> _frame(
    SecureSocket socket,
    ByteReader wire,
    bool host,
    Uint8List bytes, {
    bool report = false,
  }) async {
    _check();
    if (bytes.length > _maxBytes) {
      throw const FormatException('Frame too large');
    }
    final timeout = libraryMode
        ? _LibraryTransfer._scanTimeout
        : const Duration(minutes: 2);
    socket.add((ByteData(4)..setUint32(0, bytes.length)).buffer.asUint8List());
    await socket.flush().timeout(timeout);
    final length = ByteData.sublistView(await wire.take(4).timeout(timeout))
        .getUint32(0);
    if (length > _maxBytes) throw const FormatException('Frame too large');
    final total = bytes.length + length;
    var sent = 0, received = 0;
    Future<void> send() async {
      while (sent < bytes.length) {
        _check();
        final end = (sent + 65536).clamp(0, bytes.length);
        socket.add(Uint8List.sublistView(bytes, sent, end));
        await socket.flush().timeout(timeout);
        sent = end;
        if (report) onProgress(sent, received, total);
      }
    }

    if (!host) await send();
    final remote = await wire
        .take(
          length,
          progress: (n) {
            _check();
            received = n;
            if (report) onProgress(sent, received, total);
          },
        )
        .timeout(timeout);
    if (host) await send();
    _check();
    return remote;
  }

  Future<void> _barrier(SecureSocket socket, ByteReader wire, int step) async {
    _check();
    socket.add([step]);
    await socket.flush().timeout(_timeout);
    if ((await wire.take(1).timeout(const Duration(seconds: 60))).single !=
        step) {
      throw const FormatException('Unexpected sync stage');
    }
    _check();
  }
}
