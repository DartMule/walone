import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;

import '../../../core/storage.dart';

List<int> randomBytes(int count) {
  final random = Random.secure();
  return List.generate(count, (_) => random.nextInt(256));
}

String encodeKey(List<int> bytes) =>
    base64Url.encode(bytes).replaceAll('=', '');

List<int> decodeKey(String value) {
  final text = value.trim();
  if (!RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(text)) {
    throw const FormatException('Invalid key');
  }
  final bytes = base64Url.decode('$text=');
  if (encodeKey(bytes) != text) throw const FormatException('Invalid key');
  return bytes;
}

Future<SecretKey> deriveKey(
  List<int> root,
  String purpose, {
  List<int> salt = const [],
}) => Hkdf(hmac: Hmac.sha256(), outputLength: 32).deriveKey(
  secretKey: SecretKey(root),
  nonce: salt,
  info: utf8.encode('walone/v1/$purpose'),
);

class LocalProfile {
  const LocalProfile(
    this.name,
    this.id,
    this.deviceId,
    this.certificate, {
    this.avatar,
  });
  final String name;
  final String id;
  final String deviceId;
  final String certificate;
  final String? avatar;

  Map<String, dynamic> get portable => {
    'name': name,
    'id': id,
    'avatar': avatar,
  };
  Map<String, dynamic> get json => {
    ...portable,
    'version': 1,
    'deviceId': deviceId,
    'certificate': certificate,
  };
  static const avatars = ['🎧', '🌙', '🌊', '🌿', '☕', '🎹', '🐈', '☀️'];

  Future<bool> verify() => Ed25519().verify(
    utf8.encode('walone/device/v1/$deviceId'),
    signature: Signature(
      base64Url.decode(certificate),
      publicKey: SimplePublicKey(decodeKey(id), type: KeyPairType.ed25519),
    ),
  );
}

/// Секреты не входят ни в JSON, ни в файл резервной копии.
class ProfileStore {
  ProfileStore(
    this.directory, {
    this.vault = const FlutterSecureStorage(
      aOptions: AndroidOptions(resetOnError: false),
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
      mOptions: MacOsOptions(usesDataProtectionKeychain: false),
    ),
  });
  final Directory directory;
  final FlutterSecureStorage vault;
  late final _file = JsonStore(File(p.join(directory.path, 'profile.json')));

  static Future<SimpleKeyPair> _identity(List<int> root) async {
    final key = await deriveKey(root, 'profile');
    return Ed25519().newKeyPairFromSeed(await key.extractBytes());
  }

  static Future<String> profileId(List<int> root) async =>
      encodeKey((await (await _identity(root)).extractPublicKey()).bytes);

  Future<LocalProfile?> read() async {
    final data = await _file.read();
    if (data == null) return null;
    return verifiedProfile(data);
  }

  static Future<LocalProfile> verifiedProfile(Map<String, dynamic> data) async {
    if (data['version'] != 1) throw const FormatException('Invalid profile');
    final profile = LocalProfile(
      checkedName(data['name'] as String),
      data['id'] as String,
      data['deviceId'] as String,
      data['certificate'] as String,
      avatar: data['avatar'] as String?,
    );
    decodeKey(profile.deviceId);
    if (!await profile.verify()) throw const FormatException('Invalid device');
    return profile;
  }

  String _slot(String deviceId) => 'walone.v1.$deviceId';

  Future<void> discardKeys(LocalProfile profile) =>
      vault.delete(key: _slot(profile.deviceId));

  Future<LocalProfile> create(
    String name, {
    String? avatar,
    List<int>? recovery,
  }) async {
    final clean = checkedName(name);
    if (await _file.file.exists()) throw StateError('Profile already exists');
    final root = recovery ?? randomBytes(32);
    final identity = await _identity(root);
    final seed = randomBytes(32);
    final device = await Ed25519().newKeyPairFromSeed(seed);
    final deviceId = encodeKey((await device.extractPublicKey()).bytes);
    final signature = await Ed25519().sign(
      utf8.encode('walone/device/v1/$deviceId'),
      keyPair: identity,
    );
    final profile = LocalProfile(
      clean,
      encodeKey((await identity.extractPublicKey()).bytes),
      deviceId,
      base64Url.encode(signature.bytes),
      avatar: avatar,
    );
    final slot = _slot(deviceId);
    final value = jsonEncode([encodeKey(root), encodeKey(seed)]);
    await vault.write(key: slot, value: value);
    try {
      if (await vault.read(key: slot) != value) {
        throw StateError('Key storage unavailable');
      }
      await _file.write(profile.json);
      return profile;
    } catch (_) {
      await vault.delete(key: slot);
      rethrow;
    }
  }

  Future<LocalProfile> edit(String name, String? avatar) async {
    final current = (await read())!;
    final next = LocalProfile(
      checkedName(name),
      current.id,
      current.deviceId,
      current.certificate,
      avatar: avatar,
    );
    await _file.write(next.json);
    return next;
  }

  // Решение действует для всех установок профиля, включая будущие.
  static List<int> _revocation(String profileId, String deviceId) {
    decodeKey(deviceId);
    return utf8.encode('walone/revoke-device/v1/$profileId/$deviceId');
  }

  Future<String> signRevocation(LocalProfile owner, String deviceId) async {
    final signature = await Ed25519().sign(
      _revocation(owner.id, deviceId),
      keyPair: await _identity((await _keys(owner)).root),
    );
    return base64Url.encode(signature.bytes);
  }

  static Future<bool> verifyRevocation(
    String profileId,
    String deviceId,
    String proof,
  ) async {
    final bytes = base64Url.decode(proof);
    if (bytes.length != 64 || base64Url.encode(bytes) != proof) return false;
    return Ed25519().verify(
      _revocation(profileId, deviceId),
      signature: Signature(
        bytes,
        publicKey: SimplePublicKey(
          decodeKey(profileId),
          type: KeyPairType.ed25519,
        ),
      ),
    );
  }

  Future<String> signPairing(
    LocalProfile profile,
    List<Object> transcript,
  ) async {
    final keys = await _keys(profile);
    final signature = await Ed25519().sign(
      pairingMessage(transcript),
      keyPair: keys.device,
    );
    return base64Url.encode(signature.bytes);
  }

  static Future<bool> verifyPairing(
    LocalProfile signer,
    List<Object> transcript,
    String proof,
  ) {
    final signature = Signature(
      base64Url.decode(proof),
      publicKey: SimplePublicKey(
        decodeKey(signer.deviceId),
        type: KeyPairType.ed25519,
      ),
    );
    return Ed25519().verify(pairingMessage(transcript), signature: signature);
  }

  static List<int> pairingMessage(List<Object> transcript) =>
      utf8.encode(jsonEncode(['walone/pair/v1', ...transcript]));

  Future<List<int>> recoveryKey(LocalProfile profile) async =>
      (await _keys(profile)).root;

  Future<({List<int> root, SimpleKeyPair device})> _keys(
    LocalProfile profile,
  ) async {
    final stored = await vault.read(key: _slot(profile.deviceId));
    if (stored == null) throw StateError('Key unavailable');
    final parts = jsonDecode(stored) as List<dynamic>;
    final key = decodeKey(parts.first as String);
    final device = await Ed25519().newKeyPairFromSeed(
      decodeKey(parts.last as String),
    );
    if (await profileId(key) != profile.id ||
        encodeKey((await device.extractPublicKey()).bytes) !=
            profile.deviceId) {
      throw StateError('Key mismatch');
    }
    return (root: key, device: device);
  }
}
