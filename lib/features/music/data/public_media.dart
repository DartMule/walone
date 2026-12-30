import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'vk_route.dart';

const _timeout = Duration(seconds: 20);

bool publicHost(String host) =>
    host.length <= 253 &&
    RegExp(r'^(?:[a-z0-9][a-z0-9-]{0,62}\.)+[a-z]{2,63}$').hasMatch(host) &&
    !const {
      'localhost',
      'local',
      'internal',
      'lan',
      'home',
      'arpa',
    }.contains(host.split('.').last);

Uri mediaUri(String text) {
  final uri = Uri.tryParse(text.trim());
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.hasPort ||
      uri.userInfo.isNotEmpty ||
      !publicHost(uri.host) ||
      text.length > 4096 ||
      RegExp(r'[\s\\]').hasMatch(text.trim())) {
    throw const FormatException(
      'Нужна публичная HTTPS-ссылка без логина и порта',
    );
  }
  return uri.removeFragment();
}

bool directAudio(Uri uri) => const {
  '.mp3',
  '.m4a',
  '.flac',
  '.wav',
  '.aac',
  '.ogg',
  '.opus',
  '.aiff',
}.contains(p.extension(uri.path).toLowerCase());

Future<List<InternetAddress>> _systemLookup(String host) =>
    InternetAddress.lookup(host, type: InternetAddressType.IPv4);

bool _vpnAddress(InternetAddress ip) {
  final bytes = ip.rawAddress;
  return ip.type == InternetAddressType.IPv4 &&
      bytes[0] == 198 &&
      (bytes[1] == 18 || bytes[1] == 19);
}

// Обычный сокет ОС сохраняет системный маршрут, включая VPN.
// В отличие от VkRoute здесь нет привязки к физическому интерфейсу.
Future<List<InternetAddress>> _httpsLookup(String host) async {
  final client = HttpClient()
    ..connectionTimeout = _timeout
    ..findProxy = ((_) => 'DIRECT');
  try {
    final request = await client.getUrl(
      Uri.https('1.1.1.1', '/dns-query', {'name': host, 'type': 'A'}),
    );
    request.followRedirects = false;
    request.headers.set(HttpHeaders.acceptHeader, 'application/dns-json');
    final response = await request.close().timeout(_timeout);
    if (response.statusCode != 200) throw const FormatException();
    final data = jsonDecode(
      await utf8.decoder.bind(response).join().timeout(_timeout),
    ) as Map<String, dynamic>;
    if (data['Status'] != 0) throw const FormatException();
    return [
      for (final row in data['Answer'] as List<dynamic>? ?? const [])
        if (row['type'] == 1) InternetAddress(row['data'] as String),
    ];
  } finally {
    client.close(force: true);
  }
}

// Повторяем запрос по HTTPS только при подмене всего ответа адресами 198.18/15.
// Соединяемся с проверенным IP без повторного DNS-запроса, включая редиректы.
Future<InternetAddress> resolveMediaHost(
  String host, {
  Future<List<InternetAddress>> Function(String) lookup = _systemLookup,
  Future<List<InternetAddress>> Function(String) httpsLookup = _httpsLookup,
}) async {
  if (!publicHost(host)) throw const FormatException();
  var ips = await lookup(host).timeout(_timeout);
  if (ips.isNotEmpty && ips.every(_vpnAddress)) {
    ips = await httpsLookup(host).timeout(_timeout);
  }
  if (ips.isEmpty || !ips.every(VkRoute.isPublicIPv4)) {
    throw const FormatException();
  }
  return ips.first;
}

HttpClient publicMediaClient() => HttpClient()
  ..autoUncompress = false
  ..connectionTimeout = _timeout
  ..findProxy = ((_) => 'DIRECT')
  ..connectionFactory = (uri, _, _) async {
    final host = mediaUri(uri.toString()).host;
    final socket = await Socket.connect(
      await resolveMediaHost(host),
      443,
      timeout: _timeout,
    );
    return ConnectionTask.fromSocket<Socket>(
      SecureSocket.secure(socket, host: host).timeout(
        _timeout,
        onTimeout: () {
          socket.destroy();
          throw TimeoutException('TLS');
        },
      ),
      socket.destroy,
    );
  };

class DirectAudio {
  final _client = publicMediaClient();

  void close() => _client.close(force: true);

  Future<File> download(
    Uri source,
    Directory root, {
    void Function(int, int)? progress,
  }) async {
    if (!directAudio(source)) throw const FormatException();
    var uri = mediaUri(source.toString());
    const limit = 2147483648;
    for (var hop = 0; hop <= 5; hop++) {
      final request = await _client.getUrl(uri).timeout(_timeout);
      request.followRedirects = false;
      final response = await request.close().timeout(_timeout);
      if (response.isRedirect) {
        uri = mediaUri(
          uri.resolve(response.headers.value('location')!).toString(),
        );
        await response.listen(null).cancel();
        continue;
      }
      final size = response.contentLength;
      final type = response.headers.contentType?.mimeType;
      if (response.statusCode != 200 ||
          size > limit ||
          size == 0 ||
          type != null &&
              !type.startsWith('audio/') &&
              !const {
                'application/octet-stream',
                'application/ogg',
                'video/mp4',
              }.contains(type)) {
        throw const FormatException();
      }
      final file = File(
        p.join(root.path, 'audio${p.extension(source.path).toLowerCase()}'),
      );
      var count = 0;
      await response
          .timeout(_timeout)
          .map((chunk) {
            count += chunk.length;
            if (count > limit) throw const FormatException();
            progress?.call(count, size);
            return chunk;
          })
          .pipe(file.openWrite());
      if (count == 0 || size >= 0 && count != size) {
        throw const FormatException();
      }
      return file;
    }
    throw const FormatException();
  }
}

/// Временный HTTPS-туннель для yt-dlp. HTTP и произвольные порты запрещены.
class MediaTunnel {
  MediaTunnel._(this._server) {
    _server.listen(_accept);
  }
  final ServerSocket _server;
  final _clients = <Socket>{};
  static Future<MediaTunnel> open() async =>
      MediaTunnel._(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0));
  String get proxy => 'http://127.0.0.1:${_server.port}';

  Future<void> _accept(Socket client) async {
    if (_clients.length >= 16) {
      client.destroy();
      return;
    }
    _clients.add(client);
    final input = StreamIterator(client);
    Socket? remote;
    try {
      final bytes = <int>[];
      while (await input.moveNext().timeout(_timeout)) {
        bytes.addAll(input.current);
        if (bytes.length > 16384) return;
        final header = latin1.decode(bytes);
        if (!header.contains('\r\n\r\n')) continue;
        final host = RegExp(
          r'^CONNECT ([a-z0-9.-]+):443 HTTP/1\.[01]\r\n',
          caseSensitive: false,
        ).firstMatch(header)?[1]?.toLowerCase();
        if (host == null) return;
        final upstream = remote = await Socket.connect(
          await resolveMediaHost(host),
          443,
          timeout: _timeout,
        );
        if (!_clients.contains(client)) return;
        _clients.add(upstream);
        client.write('HTTP/1.1 200 OK\r\n\r\n');
        await client.flush();
        Future<void> send() async {
          while (await input.moveNext()) {
            upstream.add(input.current);
            await upstream.flush();
          }
        }

        await Future.any([send(), client.addStream(upstream)]);
        return;
      }
    } catch (_) {
      // Закрытие соединения сигнализирует загрузчику об отказе.
    } finally {
      _clients.remove(client);
      _clients.remove(remote);
      remote?.destroy();
      client.destroy();
      await input.cancel();
    }
  }

  Future<void> close() async {
    await _server.close();
    for (final socket in _clients) {
      socket.destroy();
    }
    _clients.clear();
  }
}
