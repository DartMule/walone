import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../music/data/music_archive.dart';
import '../../music/data/partial_audio.dart';
import '../../music/domain/library_replica.dart';
import '../../music/presentation/music_cubit.dart';
import '../../profile/data/profile_store.dart';
import '../../statistics/data/statistics_sync.dart';
import '../../statistics/presentation/statistics_cubit.dart';
import 'paired_devices.dart';
import 'pairing_tls.dart';

part 'library_transfer.dart';

const _timeout = Duration(seconds: 15);
const _maxBytes = 16 * 1024 * 1024;
const _scope = 'personal/v2';

class SyncDenied implements Exception {
  const SyncDenied();
}

class StatisticsConnection {
  StatisticsConnection(
    this.devices,
    this.statistics,
    this.onProgress, {
    this.music,
  });
  final MusicCubit? music;
  bool libraryMode = false;
  int missing = 0, missingBytes = 0, resumed = 0;
  final PairedDevices devices;
  final StatisticsCubit statistics;
  final void Function(int sent, int received, int total) onProgress;
  Socket? _socket;
  bool _cancelled = false;
  bool unchanged = false;
  int legacyDays = 0;
  bool committed = false;

  void cancel() {
    _cancelled = true;
    _socket?.destroy();
  }

  void _check() {
    if (_cancelled) throw const SyncDenied();
  }

  Future<DeviceLink> _trusted(String id) async {
    final origin = await statistics.database.currentOrigin();
    final link = (await devices.links())
        .where((l) => l.peer.deviceId == id)
        .firstOrNull;
    _check();
    if (link == null ||
        (libraryMode
            ? music == null || !link.music
            : origin == null || origin != link.statisticsOrigin)) {
      throw const SyncDenied();
    }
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
  }) async {
    libraryMode = library;
    final peer = (await _trusted(peerId)).peer;
    final raw = _socket = await Socket.connect(
      address,
      port,
      timeout: _timeout,
    );
    try {
      _check();
      final preface = await _Reader(raw).take(128).timeout(_timeout);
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
      final wire = _Reader(socket);
      final nonce = encodeKey(randomBytes(32));
      final me = devices.owner.deviceId;
      final fields = [
        pin,
        challenge,
        nonce,
        peerId,
        me,
        library ? 'music/v2' : false,
      ];
      socket.add([
        ...decodeKey(me),
        ...decodeKey(nonce),
        library ? 2 : 0,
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
      final wire = _Reader(socket);
      final hello = await wire.take(129).timeout(_timeout);
      if (hello[64] != 0 && hello[64] != 2) throw const SyncDenied();
      libraryMode = hello[64] == 2;
      final peerId = encodeKey(hello.sublist(0, 32));
      final peer = (await _trusted(peerId)).peer;
      final nonce = encodeKey(hello.sublist(32, 64));
      final fields = [
        tls.pin,
        challenge,
        nonce,
        devices.owner.deviceId,
        peerId,
        libraryMode ? 'music/v2' : false,
      ];
      await _verify(peer, ['join', ...fields], hello.sublist(65));
      socket.add(await _sign(['accept', ...fields]));
      await socket.flush().timeout(_timeout);
      await _exchange(socket, wire, peerId, true);
    } finally {
      _socket?.destroy();
    }
  }

  Future<void> _exchange(
    SecureSocket socket,
    _Reader wire,
    String id,
    bool host,
  ) async {
    final address = socket.remoteAddress.address;
    if (libraryMode) {
      await _trusted(id);
      await _LibraryTransfer(this, socket, wire, host, id).run();
      await devices.configureMusic(
        id,
        enabled: true,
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
    final outgoing = await StatisticsSnapshot.encode(await db.snapshot(origin));
    if (outgoing.length > _maxBytes) {
      throw const FormatException('Statistics snapshot too large');
    }
    final digest = sha256.convert(outgoing);
    await _trusted(id);
    socket.add([
      ...(ByteData(4)..setUint32(0, outgoing.length)).buffer.asUint8List(),
      ...digest.bytes,
    ]);
    await socket.flush().timeout(_timeout);
    final header = await wire.take(36).timeout(_timeout);
    final length = ByteData.sublistView(header).getUint32(0);
    if (length == 0 || length > _maxBytes) {
      throw const FormatException('Invalid snapshot length');
    }
    final expected = Digest(header.sublist(4));
    unchanged = digest == expected && outgoing.length == length;
    if (!unchanged) {
      final total = outgoing.length + length;
      int sent = 0, received = 0;
      Future<void> send() async {
        while (sent < outgoing.length) {
          _check();
          final end = (sent + 65536).clamp(0, outgoing.length);
          socket.add(Uint8List.sublistView(outgoing, sent, end));
          await socket.flush().timeout(_timeout);
          sent = end;
          onProgress(sent, received, total);
        }
      }

      late final StatisticsSnapshot incoming;
      Future<void> receive() async {
        final bytes = await wire
            .take(
              length,
              progress: (n) {
                received = n;
                onProgress(sent, received, total);
              },
            )
            .timeout(const Duration(minutes: 2));
        if (sha256.convert(bytes) != expected) {
          throw const FormatException('Statistics digest mismatch');
        }
        incoming = await StatisticsSnapshot.decode(bytes);
      }

      if (host) {
        await receive();
        await send();
      } else {
        await send();
        await receive();
      }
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

  Future<void> _barrier(SecureSocket socket, _Reader wire, int step) async {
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

class _Reader {
  _Reader(Socket socket) : input = StreamIterator(socket);
  final StreamIterator<Uint8List> input;
  Uint8List remaining = Uint8List(0);

  Future<Uint8List> take(int length, {void Function(int)? progress}) async {
    final bytes = Uint8List(length);
    var offset = 0;
    while (offset < length) {
      if (remaining.isEmpty) {
        if (!await input.moveNext()) {
          throw const SocketException('Sync interrupted');
        }
        remaining = input.current;
      }
      final count = (length - offset).clamp(0, remaining.length);
      bytes.setRange(offset, offset + count, remaining);
      remaining = Uint8List.sublistView(remaining, count);
      offset += count;
      progress?.call(offset);
    }
    return bytes;
  }
}
