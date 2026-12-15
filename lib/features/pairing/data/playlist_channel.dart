import 'dart:async';
import 'dart:io';

import '../../../core/byte_reader.dart';
import '../../profile/data/profile_store.dart' show decodeKey, encodeKey;
import 'pair_invite.dart';
import 'pairing_tls.dart';

typedef Connected = Future<void> Function(
  SecureSocket socket,
  ByteReader input,
  String pin,
);

class PlaylistChannel {
  PlaylistChannel(this.prefix);
  final String prefix;
  static const _timeout = Duration(seconds: 30);
  ServerSocket? _server;
  Socket? _socket;
  bool _closed = false;
  bool _started = false;

  void close() {
    _closed = true;
    _socket?.destroy();
    unawaited(_server?.close());
  }

  void _check() {
    if (_closed) throw const PlaylistCancelled();
  }

  PairInvite parse(String text) {
    final raw = text.trim();
    if (!raw.startsWith(prefix)) {
      throw const FormatException('Unexpected invitation');
    }
    return PairInvite.parse(raw.replaceFirst(prefix, 'walone:pair:1:'));
  }

  Future<void> _run(Future<void> Function() task) async {
    _check();
    if (_started) throw StateError('Already used');
    _started = true;
    try {
      await task();
    } finally {
      close();
    }
  }

  Future<void> host(
    InternetAddress address,
    void Function(String) ready,
    Connected connected,
  ) => _run(() async {
    if (!isPrivateLan(address) && !address.isLoopback) {
      throw const FormatException('Invalid LAN');
    }
    final tls = await ephemeralCertificate();
    _check();
    final server = _server = await ServerSocket.bind(address, 0);
    _check();
    final invite = PairInvite(address, server.port, tls.pin);
    ready(invite.text.replaceFirst('walone:pair:1:', prefix));
    final raw = _socket = await server.first.timeout(PairInvite.lifetime);
    _check();
    if (!isPrivateLan(raw.remoteAddress) && !raw.remoteAddress.isLoopback) {
      throw const FormatException('Invalid peer');
    }
    final socket = _socket = await SecureSocket.secureServer(
      raw,
      tls.context,
    ).timeout(_timeout);
    final input = ByteReader(socket);
    final secret = encodeKey(await input.take(32).timeout(_timeout));
    invite.checkTime();
    if (secret != invite.secret) {
      throw const FormatException('Invalid invitation');
    }
    _check();
    await connected(socket, input, invite.pin);
  });

  Future<void> join(String text, Connected connected) => _run(() async {
    final invite = parse(text);
    final raw = _socket = await Socket.connect(
      invite.address,
      invite.port,
      timeout: _timeout,
    );
    _check();
    final socket = _socket = await SecureSocket.secure(
      raw,
      context: tlsContext(),
      onBadCertificate: (cert) => fingerprint(cert.der) == invite.pin,
    ).timeout(_timeout);
    if (fingerprint(socket.peerCertificate!.der) != invite.pin) {
      throw const FormatException('Wrong endpoint');
    }
    _check();
    invite.checkTime();
    socket.add(decodeKey(invite.secret));
    await socket.flush().timeout(_timeout);
    await connected(socket, ByteReader(socket), invite.pin);
  });
}

class PlaylistCancelled implements Exception {
  const PlaylistCancelled();
}
