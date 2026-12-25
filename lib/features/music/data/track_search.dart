import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../domain/music.dart';

/// Находит названия, исполнителей и длительность в открытом каталоге iTunes.
/// Аудио он не даёт: его при запуске ищет `ImportCubit.loadOnline`.
abstract final class TrackSearch {
  static const _limit = 2 * 1024 * 1024;

  static Future<List<MusicTrack>> find(String query) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      return await _find(client, query).timeout(const Duration(seconds: 20));
    } finally {
      client.close(force: true);
    }
  }

  static Future<List<MusicTrack>> _find(HttpClient client, String query) async {
    final request = await client.getUrl(
      Uri.https('itunes.apple.com', '/search', {
        'term': query,
        'media': 'music',
        'entity': 'song',
        'limit': '30',
        // ponytail: один каталог; выбор страны нужен, если чего-то не хватит.
        'country': 'RU',
      }),
    );
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('Каталог ответил ${response.statusCode}');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final part in response) {
      bytes.add(part);
      if (bytes.length > _limit) throw const FormatException('Большой ответ');
    }
    return parse(utf8.decode(bytes.takeBytes()));
  }

  static List<MusicTrack> parse(String json) {
    final data = jsonDecode(json);
    if (data is! Map || data['results'] is! List) {
      throw const FormatException('Неизвестный ответ каталога');
    }
    final found = <String>{};
    return [
      for (final row in data['results'] as List)
        if (row
            case {
              'trackId': final int id,
              'trackName': final String title,
              'artistName': final String artist,
              'trackTimeMillis': final int time,
            }
            when title.trim().isNotEmpty &&
                artist.trim().isNotEmpty &&
                time > 0)
          // Один трек часто повторяется в сингле, альбоме и сборниках.
          if (found.add('$title\n$artist'.toLowerCase()))
            MusicTrack.online(
              key: 'itunes:$id',
              title: title.trim(),
              artists: [artist.trim()],
              duration: time / 1000,
            ),
    ];
  }

  /// Та же запись, уже попавшая в медиатеку из Spotify, файла или поиска.
  static MusicTrack? inLibrary(MusicTrack found, MusicLibrary library) {
    final title = found.title.toLowerCase();
    final artist = found.artist.toLowerCase();
    for (final track in library.tracks) {
      if (track.id == found.id ||
          track.title.toLowerCase() == title &&
              (track.artist.toLowerCase() == artist ||
                  track.artists.any((a) => a.toLowerCase() == artist)) &&
              (track.duration - found.duration).abs() < 3) {
        return track;
      }
    }
    return null;
  }
}
