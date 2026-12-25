import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../domain/music.dart';

/// Загружает JPEG по адресу или возвращает null, если обложки нет.
typedef CoverLoader = Future<Uint8List?> Function(
  MusicTrack track, {
  required bool large,
});

/// Обложки по ключу источника. Лежат отдельно от медиатеки: в архивы, копии
/// и обмен не входят, при потере загружаются заново.
class TrackCovers {
  TrackCovers(this.directory, this._library, {CoverLoader? loader})
    : _loader = loader ?? download;
  final Directory directory;
  final MusicLibrary Function() _library;
  final CoverLoader _loader;

  static const _limit = 2 * 1024 * 1024;
  static const _parallel = 4;
  final _wanted = <String, int>{};
  final _active = <String, Future<File?>>{};
  final _failed = <String, DateTime>{};
  final _queue = <void Function()>[];
  int _running = 0;
  Future<void>? _pruning;

  static ({bool spotify, String id})? source(MusicTrack track) {
    for (final key in track.sourceIDs) {
      final match = RegExp(
        r'^(?:online:)?(?:spotify:([A-Za-z0-9]{22})|youtube:([\w-]{11})(?::[\d.]+:[\d.]+)?)$',
      ).firstMatch(key);
      if (match == null) continue;
      return (spotify: match[1] != null, id: match[1] ?? match[2]!);
    }
    return null;
  }

  /// Обложка нужна на экране. После каждого вызова нужен [release].
  Future<File?> request(MusicTrack track, {bool large = false}) async {
    _wanted.update(track.id, (n) => n + 1, ifAbsent: () => 1);
    if (source(track) == null) return null;
    try {
      await (_pruning ??= _prune());
      final name = large ? '${track.id}_large' : track.id;
      final file = File(p.join(directory.path, '$name.jpg'));
      if (await file.exists()) return file;
      final failed = _failed[name];
      if (failed != null &&
          DateTime.now().difference(failed) < const Duration(minutes: 5)) {
        return null;
      }
      return await (_active[name] ??= _fetch(track, file, large)
          .catchError((Object _) {
            // Без обложки трек остаётся с обычным значком.
            _failed[name] = DateTime.now();
            return null;
          })
          .whenComplete(() {
            // Без тела стрелка вернула бы этот же Future, и он ждал бы себя.
            _active.remove(name);
          }));
    } on FileSystemException {
      return null;
    }
  }

  void release(MusicTrack track) {
    final left = (_wanted[track.id] ?? 1) - 1;
    left > 0 ? _wanted[track.id] = left : _wanted.remove(track.id);
  }

  Future<File?> _fetch(MusicTrack track, File file, bool large) async {
    if (_running >= _parallel) {
      final turn = Completer<void>();
      _queue.add(turn.complete);
      await turn.future;
    } else {
      _running++;
    }
    try {
      // Строку успели прокрутить: сеть нужнее тем, что на экране.
      if (!_wanted.containsKey(track.id)) return null;
      final bytes = await _loader(track, large: large);
      if (bytes == null || bytes.length < 3 || bytes[0] != 0xFF) {
        throw const FormatException('Нет обложки');
      }
      await directory.create(recursive: true);
      final draft = File('${file.path}.part');
      await draft.writeAsBytes(bytes, flush: true);
      return await draft.rename(file.path);
    } finally {
      // Последние запросы первыми: они ближе к тому, что видно сейчас.
      _queue.isEmpty ? _running-- : _queue.removeLast()();
    }
  }

  /// Обложки удалённых треков и прошлых поисков убираются раз за запуск.
  Future<void> _prune() async {
    try {
      if (!await directory.exists()) return;
      final ids = _library().tracks.map((t) => t.id).toSet();
      await for (final entry in directory.list(followLinks: false)) {
        if (entry is File &&
            !ids.contains(p.basename(entry.path).split(RegExp('[_.]')).first)) {
          await entry.delete();
        }
      }
    } on FileSystemException {
      // Лишние файлы не мешают показывать остальные.
    }
  }

  static Future<Uint8List?> download(
    MusicTrack track, {
    required bool large,
  }) async {
    final key = source(track);
    if (key == null) return null;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      var image = Uri.https(
        'i.ytimg.com',
        '/vi/${key.id}/${large ? 'maxres' : 'mq'}default.jpg',
      );
      if (key.spotify) {
        final json = jsonDecode(
          utf8.decode(
            await _get(
              client,
              Uri.https('open.spotify.com', '/oembed', {
                'url': 'https://open.spotify.com/track/${key.id}',
              }),
            ),
          ),
        );
        image = Uri.parse((json as Map)['thumbnail_url'] as String);
        if (image.scheme != 'https' ||
            !RegExp(r'(^|\.)(spotifycdn\.com|scdn\.co)$')
                .hasMatch(image.host)) {
          throw const FormatException('Неизвестный адрес обложки');
        }
        // Размер зашит в начале имени: 300 или 640 точек.
        if (large) {
          image = image.replace(
            path: image.path.replaceFirst('00001e02', '0000b273'),
          );
        }
      }
      try {
        return await _get(client, image);
      } on HttpException {
        // Самый большой кадр есть не у каждого ролика.
        if (key.spotify || !large) rethrow;
        return await _get(
          client,
          Uri.https('i.ytimg.com', '/vi/${key.id}/hq720.jpg'),
        );
      }
    } finally {
      client.close(force: true);
    }
  }

  static Future<Uint8List> _get(HttpClient client, Uri uri) => () async {
    final request = await client.getUrl(uri)
      ..followRedirects = false;
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('Обложка: ответ ${response.statusCode}');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final part in response) {
      bytes.add(part);
      if (bytes.length > _limit) throw const FormatException('Большой ответ');
    }
    return bytes.takeBytes();
  }().timeout(const Duration(seconds: 15));
}
