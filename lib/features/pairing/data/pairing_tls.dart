import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';

import '../../profile/data/profile_store.dart';

String fingerprint(List<int> der) => encodeKey(sha256.convert(der).bytes);

SecurityContext tlsContext() =>
    SecurityContext(withTrustedRoots: false)
      ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_3;

Future<({SecurityContext context, String pin})> ephemeralCertificate() async {
  final material = await Isolate.run(() {
    final keys = CryptoUtils.generateEcKeyPair();
    final key = keys.privateKey as ECPrivateKey;
    final csr = X509Utils.generateEccCsrPem(
      {'CN': 'Walone'},
      key,
      keys.publicKey as ECPublicKey,
    );
    final pem = X509Utils.generateSelfSignedCertificate(key, csr, 1);
    final der = base64.decode(
      const LineSplitter()
          .convert(pem)
          .where((line) => !line.startsWith('---'))
          .join()
          .trim(),
    );
    return (
      cert: pem,
      key: CryptoUtils.encodeEcPrivateKeyToPem(key),
      pin: fingerprint(der),
    );
  });
  final context = tlsContext()
    ..useCertificateChainBytes(utf8.encode(material.cert))
    ..usePrivateKeyBytes(utf8.encode(material.key));
  return (context: context, pin: material.pin);
}
