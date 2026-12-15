import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/pairing/data/record_exchange.dart';

void main() {
  Future<(int, int)> exchange(
    SyncRows a,
    SyncRows b, {
    bool corrupt = false,
  }) async {
    final frames = <(int, int), Completer<Uint8List>>{};
    final bytes = [0, 0];
    final sent = [0, 0];
    Future<SyncRows> run(int side, SyncRows rows) async {
      var index = 0;
      final protocol = RecordExchange((data, {required payload}) {
        final round = index++;
        bytes[side] += data.length;
        Completer<Uint8List> frame(int from) =>
            frames.putIfAbsent((from, round), Completer<Uint8List>.new);
        frame(side).complete(corrupt && payload ? utf8.encode('[[0]]') : data);
        return frame(1 - side).future;
      });
      final result = await protocol.run(rows);
      sent[side] = protocol.sent;
      return result;
    }

    final result = await Future.wait([run(0, a), run(1, b)])
        .timeout(const Duration(seconds: 10));
    expect(result[0].map(jsonEncode), unorderedEquals(b.map(jsonEncode)));
    expect(result[1].map(jsonEncode), unorderedEquals(a.map(jsonEncode)));
    if (a.length > 500) {
      expect(
        bytes.reduce((a, b) => a + b),
        lessThan(utf8.encode(jsonEncode(a)).length ~/ 2),
      );
    }
    if (sent.every((n) => n == 0)) expect(bytes, [36, 36]);
    return (sent.first, sent.last);
  }

  test('Порядок не влияет на контрольную сумму, для совпадения достаточно заголовка', () async {
    expect(await exchange([], []), (0, 0));
    expect(
      await exchange(
        [
          [1],
          [2],
        ],
        [
          [2],
          [1],
        ],
      ),
      (0, 0),
    );
  });
  test('Одна новая запись среди 2000 не требует передачи всех хешей', () async {
    final rows = <List<dynamic>>[
      for (var i = 0; i < 2000; i++) ['span', i, 'a' * 80],
    ];
    expect(
      await exchange(rows, [
        ...rows,
        ['span', 2000, 'new'],
      ]),
      (0, 1),
    );
    expect(
      await exchange(rows, [
        ...rows.skip(1),
        ['span', 0, 'edit'],
      ]),
      (1, 1),
    );
  });
  test('Потерянная запись и пустая установка восстанавливаются', () async {
    expect(
      await exchange(
        [
          [1],
          [2],
          [3],
        ],
        [
          [1],
          [3],
        ],
      ),
      (1, 0),
    );
    expect(
      await exchange([], [
        [1],
        [2],
      ]),
      (0, 2),
    );
  });
  test('Подмена тела при прежней контрольной сумме отклоняется', () async {
    await expectLater(
      exchange(
        [
          [1],
        ],
        [
          [2],
        ],
        corrupt: true,
      ),
      throwsFormatException,
    );
  });
}
