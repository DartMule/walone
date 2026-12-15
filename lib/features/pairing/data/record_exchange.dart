import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

typedef SyncRows = List<List<dynamic>>;
typedef SwapFrame = Future<Uint8List> Function(
  Uint8List bytes, {
  required bool payload,
});

/// Сверка множеств без общего журнала сессий. Порядок строк не значим.
class RecordExchange {
  RecordExchange(this.swap);
  final SwapFrame swap;
  static const maxBytes = 16 * 1024 * 1024;
  static const _maxRows = 262144;
  int sent = 0, received = 0;

  Future<SyncRows> run(SyncRows rows) async {
    sent = received = 0;
    final local = await _Index.build(rows);
    final header = await swap(local.header, payload: false);
    if (header.length != 36) {
      throw const FormatException('Invalid record header');
    }
    final count = ByteData.sublistView(header).getUint32(0);
    if (count > _maxRows) throw const FormatException('Too many records');
    final expected = Digest(header.sublist(4));
    if (count == rows.length && expected == local.root) return rows;

    final common = <String>{};
    if (rows.isNotEmpty && count > 0) {
      // Для небольших наборов дешевле сразу сравнить хеши строк.
      final different = <String>[];
      if (rows.length > 256 && count > 256) {
        final groups = local.groups();
        final remote = await swap(groups, payload: false);
        if (remote.length != groups.length) {
          throw const FormatException('Invalid group index');
        }
        final changed = <int>{
          for (var i = 0; i < groups.length; i++)
            if (groups[i] != remote[i]) i ~/ 32,
        };
        for (final key in local.keys) {
          if (changed.contains(local.bucket(key))) {
            different.add(key);
          } else {
            common.add(key);
          }
        }
      } else {
        different.addAll(local.keys);
      }
      final hashes = await swap(_pack(different), payload: false);
      if (hashes.length != (count - common.length) * 32) {
        throw const FormatException('Invalid record index');
      }
      for (var i = 0; i < hashes.length; i += 32) {
        final key = base64Url.encode(Uint8List.sublistView(hashes, i, i + 32));
        if (local.byHash.containsKey(key)) common.add(key);
      }
    }

    final outgoing = [
      for (final e in local.byHash.entries)
        if (!common.contains(e.key)) e.value,
    ];
    sent = outgoing.length;
    final bytes = await swap(utf8.encode(jsonEncode(outgoing)), payload: true);
    final incoming = (jsonDecode(utf8.decode(bytes)) as List)
        .cast<List<dynamic>>();
    received = incoming.length;
    if (received + common.length != count) {
      throw const FormatException('Incomplete record set');
    }
    final result = [for (final key in common) local.byHash[key]!, ...incoming];
    // Проверяем собранный снимок до передачи доменным валидаторам.
    if ((await _Index.build(result)).root != expected) {
      throw const FormatException('Record digest mismatch');
    }
    return result;
  }
}

Uint8List _pack(Iterable<String> hashes) {
  final bytes = BytesBuilder();
  for (final hash in hashes) {
    bytes.add(base64Url.decode(hash));
  }
  return bytes.takeBytes();
}

class _Index {
  _Index(SyncRows rows) {
    if (rows.length > RecordExchange._maxRows) {
      throw const FormatException('Too many records');
    }
    var length = 2;
    for (final row in rows) {
      final bytes = utf8.encode(jsonEncode(row));
      length += bytes.length + 1;
      if (length > RecordExchange.maxBytes) {
        throw const FormatException('Snapshot too large');
      }
      final key = base64Url.encode(sha256.convert(bytes).bytes);
      if (byHash.containsKey(key)) {
        throw const FormatException('Duplicate record');
      }
      byHash[key] = row;
    }
    keys = byHash.keys.toList()..sort();
    root = sha256.convert(_pack(keys));
  }

  static Future<_Index> build(SyncRows rows) async =>
      rows.length < 512 ? _Index(rows) : Isolate.run(() => _Index(rows));

  final byHash = <String, List<dynamic>>{};
  late final List<String> keys;
  late final Digest root;

  Uint8List get header =>
      (BytesBuilder()
            ..add((ByteData(4)..setUint32(0, keys.length)).buffer.asUint8List())
            ..add(root.bytes))
          .takeBytes();

  int bucket(String key) => base64Url.decode(key).first;

  Uint8List groups() {
    final grouped = List.generate(256, (_) => <String>[]);
    for (final key in keys) {
      grouped[bucket(key)].add(key);
    }
    final result = BytesBuilder();
    for (final group in grouped) {
      result.add(sha256.convert(_pack(group)).bytes);
    }
    return result.takeBytes();
  }
}
