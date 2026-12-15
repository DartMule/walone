import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;

import '../../../core/storage.dart';
import '../../profile/data/profile_store.dart';
import 'pair_invite.dart';
import 'paired_devices.dart';
import 'pairing_tls.dart';

typedef ConfirmPeer = Future<bool> Function(LocalProfile peer, String code);

/// Ровно одна попытка. Ни адрес, ни объявленное имя не доказывают владение ключом.
class PairingSession {
  PairingSession(this.devices);
  final PairedDevices devices;
  ServerSocket? _server;
  Socket? _socket;
  bool _closed = false;
  bool _started = false;
  final _cancelled = Completer<void>();
  static const _timeout = Duration(seconds: 12);

  void close() {
    if (_closed) return;
    _closed = true;
    _cancelled.complete();
    _socket?.destroy();
    unawaited(_server?.close());
  }

  void _check() {
    if (_closed) throw const PairingDeclined();
  }

  Future<LocalProfile> host(
    InternetAddress address,
    void Function(PairInvite) ready,
    ConfirmPeer confirm,
  ) => _once(() async {
    if (!isPrivateLan(address) && !address.isLoopback) {
      throw const FormatException('Invalid interface');
    }
    final tls = await ephemeralCertificate();
    _check();
    final server = _server = await ServerSocket.bind(address, 0);
    if (_closed) await server.close();
    _check();
    final invite = PairInvite(address, server.port, tls.pin);
    ready(invite);
    final raw = _socket = await server.first.timeout(PairInvite.lifetime);
    _check();
    if (!isPrivateLan(raw.remoteAddress) && !raw.remoteAddress.isLoopback) {
      throw const FormatException('Non-local peer');
    }
    final socket = await SecureSocket.secureServer(
      raw,
      tls.context,
    ).timeout(_timeout);
    _socket = socket;
    return _exchange(socket, invite, true, confirm);
  });

  Future<LocalProfile> join(PairInvite invite, ConfirmPeer confirm) =>
      _once(() async {
        invite.checkTime();
        final raw = _socket = await Socket.connect(
          invite.address,
          invite.port,
          timeout: _timeout,
        );
        _check();
        final socket = await SecureSocket.secure(
          raw,
          context: tlsContext(),
          onBadCertificate: (cert) => fingerprint(cert.der) == invite.pin,
        ).timeout(_timeout);
        _socket = socket;
        if (fingerprint(socket.peerCertificate!.der) != invite.pin) {
          throw const FormatException('Wrong TLS endpoint');
        }
        return _exchange(socket, invite, false, confirm);
      });

  Future<LocalProfile> _once(Future<LocalProfile> Function() run) async {
    if (_started || _closed) throw StateError('Invitation already used');
    _started = true;
    try {
      return await run();
    } catch (_) {
      if (_closed) throw const PairingDeclined();
      rethrow;
    } finally {
      close();
      _socket?.destroy();
    }
  }

  Future<LocalProfile> _exchange(
    SecureSocket socket,
    PairInvite invite,
    bool host,
    ConfirmPeer confirm,
  ) async {
    _check();
    invite.checkTime();
    final wire = _Wire(socket);
    final me = devices.owner;
    final challenge = host
        ? encodeKey(randomBytes(32))
        : (await wire.read())['challenge'] as String;
    decodeKey(challenge);
    if (host) await wire.send({'challenge': challenge});
    // Секрет приглашения входит только в подписываемое сообщение.
    final transcript = <Object>[invite.text, challenge];
    Future<void> identify(String role) async {
      transcript.addAll([role, me.json]);
      await wire.send({
        'profile': me.json,
        'signature': await devices.store.signPairing(me, transcript),
      });
    }

    Future<LocalProfile> verify(String role) async {
      final packet = await wire.read();
      final peer = await ProfileStore.verifiedProfile(
        jsonMap(packet['profile']),
      );
      transcript.addAll([role, peer.json]);
      if (peer.deviceId == me.deviceId ||
          !await ProfileStore.verifyPairing(
            peer,
            transcript,
            packet['signature'] as String,
          )) {
        throw const FormatException('Invalid pairing proof');
      }
      return peer;
    }

    final LocalProfile peer;
    if (host) {
      peer = await verify('guest');
      await identify('host');
    } else {
      await identify('guest');
      peer = await verify('host');
    }
    _check();
    invite.checkTime();
    await devices.checkPairable(peer.deviceId);
    final digest = sha256
        .convert(ProfileStore.pairingMessage(transcript))
        .bytes;
    final code = (digest.take(4).fold<int>(0, (n, b) => 256 * n + b) % 1000000)
        .toString()
        .padLeft(6, '0');
    final remaining = Duration(
      milliseconds: invite.expires - DateTime.now().millisecondsSinceEpoch,
    );
    Future<void> approve() async {
      final approved = await Future.any([
        confirm(peer, code),
        _cancelled.future.then((_) => false),
      ]);
      _check();
      if (!approved) throw const PairingDeclined();
      await wire.send({'accept': true});
    }

    Future<void> waitForPeer() async {
      if ((await wire.read(remaining))['accept'] != true) {
        throw const PairingDeclined();
      }
    }

    await Future.wait([
      approve(),
      waitForPeer(),
    ], eagerError: true).timeout(remaining);
    _check();
    invite.checkTime();
    await devices.remember(peer, address: socket.remoteAddress.address);
    await socket.close().timeout(_timeout);
    return peer;
  }
}

class PairingDeclined implements Exception {
  const PairingDeclined();
}

class _Wire {
  _Wire(this.socket) : _input = StreamIterator(_frames(socket));
  final SecureSocket socket;
  final StreamIterator<Map<String, dynamic>> _input;
  static const _limit = 8192;

  static Stream<Map<String, dynamic>> _frames(SecureSocket socket) async* {
    final bytes = <int>[];
    await for (final chunk in socket) {
      for (final byte in chunk) {
        if (byte == 10) {
          yield jsonMap(jsonDecode(utf8.decode(bytes)));
          bytes.clear();
        } else {
          if (bytes.length >= _limit) {
            throw const FormatException('Oversized message');
          }
          bytes.add(byte);
        }
      }
    }
  }

  Future<Map<String, dynamic>> read([
    Duration timeout = PairingSession._timeout,
  ]) async {
    if (!await _input.moveNext().timeout(timeout)) {
      throw const PairingDeclined();
    }
    return _input.current;
  }

  Future<void> send(Map<String, dynamic> message) async {
    socket.add(utf8.encode('${jsonEncode(message)}\n'));
    await socket.flush().timeout(PairingSession._timeout);
  }
}
