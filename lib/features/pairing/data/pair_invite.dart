import 'dart:io';

import '../../profile/data/profile_store.dart';

bool isPrivateLan(InternetAddress address) {
  if (address.type != InternetAddressType.IPv4) return false;
  final b = address.rawAddress;
  return b[0] == 10 ||
      (b[0] == 192 && b[1] == 168) ||
      (b[0] == 172 && b[1] >= 16 && b[1] <= 31);
}

Future<List<InternetAddress>> lanAddresses() async => [
  for (final network in await NetworkInterface.list(
    type: InternetAddressType.IPv4,
  ))
    for (final address in network.addresses)
      if (isPrivateLan(address)) address,
];

class PairInvite {
  PairInvite(this.address, this.port, this.pin)
    : secret = encodeKey(randomBytes(32)),
      expires = DateTime.now().add(lifetime).millisecondsSinceEpoch;
  PairInvite._(this.address, this.port, this.pin, this.secret, this.expires);
  static const lifetime = Duration(minutes: 2);
  final InternetAddress address;
  final int port, expires;
  final String pin, secret;

  String get text =>
      'walone:pair:1:${address.address}:$port:$expires:$pin:$secret';

  factory PairInvite.parse(String raw) {
    if (raw.length > 256) throw const FormatException('Invalid invitation');
    final fields = raw.trim().split(':');
    if (fields.length != 8) throw const FormatException('Invalid invitation');
    final address = InternetAddress.tryParse(fields[3]);
    final port = int.tryParse(fields[4]) ?? 0;
    if (address == null ||
        !isPrivateLan(address) ||
        port < 1024 ||
        port > 65535) {
      throw const FormatException('Invalid local endpoint');
    }
    decodeKey(fields[6]);
    decodeKey(fields[7]);
    final invite = PairInvite._(
      address,
      port,
      fields[6],
      fields[7],
      int.parse(fields[5]),
    );
    if (invite.text != raw.trim()) {
      throw const FormatException('Invalid invitation');
    }
    invite.checkTime();
    return invite;
  }

  void checkTime() {
    final left = expires - DateTime.now().millisecondsSinceEpoch;
    if (left <= 0 || left > lifetime.inMilliseconds + 30000) {
      throw const FormatException('Expired invitation');
    }
  }
}
