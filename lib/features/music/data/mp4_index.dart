import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

typedef _Box = ({String type, int start, int size});

/// SoundCloud отдаёт AAC частями, у каждой своё оглавление `sidx`. Android
/// читает только первое и считает трек десятисекундным: перемотка дальше
/// включает следующий. Собирает одно оглавление на весь файл.
Future<void> indexFragments(File file) async {
  final draft = File('${file.path}.index');
  final input = await file.open();
  var ready = false;
  try {
    final length = await input.length();
    Future<_Box?> box(int start) async {
      if (start + 8 > length) return null;
      await input.setPosition(start);
      final head = await input.read(8);
      final size = ByteData.sublistView(head).getUint32(0);
      if (size < 8 || start + size > length) return null;
      return (type: String.fromCharCodes(head, 4), start: start, size: size);
    }

    final boxes = <_Box>[];
    for (var at = 0; at < length;) {
      final next = await box(at);
      if (next == null) return;
      boxes.add(next);
      // Обычные файлы и уже собранные узнаются по первым трём частям.
      if (boxes.length == 1 && next.type != 'ftyp' ||
          boxes.length == 2 && next.type != 'moov' ||
          boxes.length == 3 && next.type != 'styp') {
        return;
      }
      at += next.size;
    }

    ByteData? first;
    final parts = <({int size, int duration})>[];
    for (final (:type, :start, :size) in boxes.skip(2)) {
      if (type == 'styp') continue;
      if (type == 'sidx') {
        await input.setPosition(start);
        final data = ByteData.sublistView(await input.read(size));
        final refs = data.getUint8(8) == 0 ? 28 : 36;
        final count = data.getUint16(refs + 2);
        if (first != null && data.getUint32(16) != first.getUint32(16)) return;
        first ??= data;
        var duration = 0;
        for (var i = 0; i < count; i++) {
          duration += data.getUint32(refs + 8 + i * 12);
        }
        parts.add((size: 0, duration: duration));
      } else {
        if (parts.isEmpty) return;
        final (size: before, :duration) = parts.removeLast();
        parts.add((size: before + size, duration: duration));
      }
    }
    if (first == null || parts.length > 0xffff) return;

    final index = ByteData(32 + parts.length * 12)
      ..setUint32(0, 32 + parts.length * 12)
      ..setUint32(4, 0x73696478) // sidx
      ..setUint32(12, first.getUint32(12))
      ..setUint32(16, first.getUint32(16))
      ..setUint16(30, parts.length);
    for (final (i, part) in parts.indexed) {
      index
        ..setUint32(32 + i * 12, part.size)
        ..setUint32(36 + i * 12, part.duration)
        ..setUint32(40 + i * 12, 0x90000000); // каждая часть играет сама
    }

    final output = await draft.open(mode: FileMode.write);
    try {
      for (final (i, (:type, :start, :size)) in boxes.indexed) {
        if (i == 2) await output.writeFrom(Uint8List.sublistView(index));
        if (type == 'styp' || type == 'sidx') continue;
        await input.setPosition(start);
        for (var left = size; left > 0;) {
          final data = await input.read(min(left, 1 << 20));
          if (data.isEmpty) return;
          await output.writeFrom(data);
          left -= data.length;
        }
      }
    } finally {
      await output.close();
    }
    ready = true;
  } on RangeError {
    // Незнакомое оглавление: файл остаётся как был.
  } finally {
    await input.close();
    try {
      // Windows не заменяет файл, пока он открыт.
      if (ready) await draft.rename(file.path);
    } finally {
      if (await draft.exists()) await draft.delete();
    }
  }
}
