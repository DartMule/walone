import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

class ByteReader {
  ByteReader(Stream<List<int>> stream) : input = StreamIterator(stream);
  final StreamIterator<List<int>> input;
  int consumed = 0;
  int _cursor = 0;
  List<int> _chunk = const [];

  Future<Uint8List> take(int length, {void Function(int)? progress}) async {
    final bytes = Uint8List(length);
    var offset = 0;
    while (offset < length) {
      if (_cursor == _chunk.length) {
        if (!await input.moveNext()) {
          throw const SocketException('Sync interrupted');
        }
        _chunk = input.current;
        _cursor = 0;
      }
      final count = (length - offset).clamp(0, _chunk.length - _cursor);
      bytes.setRange(offset, offset + count, _chunk, _cursor);
      _cursor += count;
      consumed += count;
      offset += count;
      progress?.call(offset);
    }
    return bytes;
  }
}
