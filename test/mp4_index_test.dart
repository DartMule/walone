import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/music/data/mp4_index.dart';

Uint8List box(String type, List<int> body) {
  final data = ByteData(8)..setUint32(0, 8 + body.length);
  return Uint8List.fromList([
    ...data.buffer.asUint8List(0, 4),
    ...type.codeUnits,
    ...body,
  ]);
}

Uint8List sidx(int size, int duration) {
  final data = ByteData(36)
    ..setUint32(4, 1)
    ..setUint32(8, 44100)
    ..setUint16(22, 1)
    ..setUint32(24, size)
    ..setUint32(28, duration);
  return box('sidx', data.buffer.asUint8List());
}

void main() {
  late Directory root;
  setUp(() async => root = await Directory.systemTemp.createTemp('walone-mp4'));
  tearDown(() => root.delete(recursive: true));

  test('Части SoundCloud получают одно оглавление на весь трек', () async {
    final head = [
      ...box('ftyp', [1]),
      ...box('moov', [2, 2]),
    ];
    final first = [
      ...box('moof', [3]),
      ...box('mdat', [4, 4, 4]),
    ];
    final second = [
      ...box('moof', [5]),
      ...box('mdat', [6]),
    ];
    final file = File('${root.path}/a');
    await file.writeAsBytes([
      ...head,
      ...box('styp', [0]),
      ...sidx(first.length, 441000),
      ...first,
      ...box('styp', [0]),
      ...sidx(second.length, 88200),
      ...second,
    ]);
    await indexFragments(file);
    final result = await file.readAsBytes();
    final index = ByteData.sublistView(result, head.length);
    expect(result.sublist(0, head.length), head);
    expect(
      String.fromCharCodes(result, head.length + 4, head.length + 8),
      'sidx',
    );
    expect(index.getUint32(16), 44100);
    expect(index.getUint16(30), 2);
    expect([index.getUint32(32), index.getUint32(36)], [first.length, 441000]);
    expect([index.getUint32(44), index.getUint32(48)], [second.length, 88200]);
    expect(result.sublist(head.length + index.getUint32(0)), [
      ...first,
      ...second,
    ]);
    await indexFragments(file);
    expect(await file.readAsBytes(), result);
    expect(root.listSync(), hasLength(1));
  });

  test('Обычные и оборванные файлы не меняются', () async {
    for (final bytes in [
      <int>[],
      [0x49, 0x44, 0x33, 1, 2, 3, 4, 5, 6],
      [
        ...box('ftyp', []),
        ...box('moov', []),
        ...box('mdat', [1]),
      ],
      [...box('ftyp', []), ...box('moov', []), ...box('styp', []), 0, 0, 1],
      [
        ...box('ftyp', []),
        ...box('moov', []),
        ...box('styp', []),
        ...box('sidx', [0]),
      ],
    ]) {
      final file = File('${root.path}/b');
      await file.writeAsBytes(bytes);
      await indexFragments(file);
      expect(await file.readAsBytes(), bytes);
      expect(root.listSync(), hasLength(1));
    }
  });
}
