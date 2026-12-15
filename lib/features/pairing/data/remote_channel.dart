import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../../core/byte_reader.dart';
import 'paired_devices.dart';
import 'remote_player.dart';
import 'remote_catalog.dart';

typedef CheckAccess = Future<DeviceLink> Function();
typedef RemoteSession = Future<void> Function(
  RemoteChannel channel,
  CheckAccess check,
);

class RemoteChannel {
  RemoteChannel(this.socket, this.wire);
  final SecureSocket socket;
  final ByteReader wire;
  static const _timeout = Duration(seconds: 15);

  Future<void> _send(Object message) async {
    final bytes = utf8.encode(jsonEncode(message));
    if (bytes.length > 8192) {
      throw const FormatException('Remote frame too large');
    }
    socket.add((ByteData(2)..setUint16(0, bytes.length)).buffer.asUint8List());
    socket.add(bytes);
    await socket.flush().timeout(_timeout);
  }

  Future<dynamic> _read(int max) async {
    final size = ByteData.sublistView(await wire.take(2).timeout(_timeout))
        .getUint16(0);
    if (size == 0 || size > max) {
      throw const FormatException('Invalid remote frame');
    }
    return jsonDecode(utf8.decode(await wire.take(size).timeout(_timeout)));
  }

  Future<void> serve(RemotePlayer player, CheckAccess check) async {
    while (true) {
      final command = await _read(2048) as List<dynamic>;
      final link = await check();
      final response = await player.execute(command, catalog: link.catalog);
      final current = await check();
      if (link.catalog && !current.catalog) {
        await _send(await player.execute(['status']));
        continue;
      }
      await _send(response);
    }
  }

  Future<Map<String, dynamic>> request(List<Object> command) async {
    await _send(command);
    final data = await _read(8192) as Map<String, dynamic>;
    if (data
        case {
          'track': String? _,
          'artist': String? _,
          'playing': bool _,
          'volume': int v,
          'backgroundVolume': int bg,
          'background': bool _,
          'layers': List<dynamic> _,
          'mode': 'stopwatch' || 'pomodoro',
          'running': bool _,
          'time': String _,
          'sleep': int? _,
          'resting': bool _,
          'finished': bool _,
        }
        when v >= 0 && v <= 100 && bg >= 0 && bg <= 100) {
      if (data['page'] != null) {
        if (data['page'] case {'items': List<dynamic> rows, 'more': bool _}
            when rows.length <= 16) {
          data['page']['items'] = rows.map(RemoteItem.read).toList();
        } else {
          throw const FormatException('Invalid catalog response');
        }
      }
      return data;
    }
    throw const FormatException('Invalid remote state');
  }
}
