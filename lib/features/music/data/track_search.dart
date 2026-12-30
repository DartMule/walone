import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../domain/import.dart';
import '../domain/music.dart';

/// Находит названия, исполнителей и длительность в YouTube Music, а если он
/// недоступен, то в каталоге iTunes. Аудио ищет `ImportCubit.loadOnline`.
abstract final class TrackSearch {
  static const _limit = 4 * 1024 * 1024;

  static Future<List<MusicTrack>> find(String query) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      return await firstAvailable([
        () => _youtube(client, query).timeout(const Duration(seconds: 12)),
        () => _itunes(client, query).timeout(const Duration(seconds: 12)),
      ]);
    } finally {
      client.close(force: true);
    }
  }

  /// Первый непустой ответ. Ошибка видна, только если не ответил ни один.
  static Future<List<MusicTrack>> firstAvailable(
    List<Future<List<MusicTrack>> Function()> sources,
  ) async {
    Object? failure;
    var answered = false;
    for (final source in sources) {
      try {
        final found = await source();
        if (found.isNotEmpty) return found;
        answered = true;
      } catch (error) {
        failure = error;
      }
    }
    if (!answered && failure != null) throw failure;
    return const [];
  }

  // Неофициальный запрос веб-версии: формат может измениться без объявления.
  static Future<List<MusicTrack>> _youtube(
    HttpClient client,
    String query,
  ) async {
    final request = await _ask(client, 'search', {
      'query': query,
      // Фильтр «Композиции»: без клипов, альбомов и плейлистов.
      'params': 'EgWKAQIIAWoKEAkQBRAKEAMQBA==',
    });
    return parseYoutube(await _read(request));
  }

  static Future<HttpClientRequest> _ask(
    HttpClient client,
    String method,
    Map<String, Object> body,
  ) async {
    final request = await client.postUrl(
      Uri.https('music.youtube.com', '/youtubei/v1/$method', {
        'prettyPrint': 'false',
      }),
    );
    request.headers
      ..contentType = ContentType.json
      ..set('Origin', 'https://music.youtube.com');
    request.add(
      utf8.encode(
        jsonEncode({
          'context': {
            'client': {
              'clientName': 'WEB_REMIX',
              'clientVersion': '1.20250101.01.00',
              'hl': 'ru',
            },
          },
          ...body,
        }),
      ),
    );
    return request;
  }

  /// Через VPN ответ в сотни килобайт идёт и 20 секунд.
  static const _radioLimit = Duration(seconds: 25);

  /// Радио YouTube Music: песни, похожие на [seed]. Пусто, если её там нет.
  static Future<List<MusicTrack>> radio(MusicTrack seed) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final id = await _videoID(client, seed);
      if (id == null) return const [];
      final request = await _ask(client, 'next', {
        'videoId': id,
        'playlistId': 'RDAMVM$id',
        'isAudioOnly': true,
      });
      return parseRadio(await _read(request).timeout(_radioLimit));
    } finally {
      client.close(force: true);
    }
  }

  static Future<String?> _videoID(HttpClient client, MusicTrack seed) async {
    for (final key in seed.sourceIDs) {
      final id = RegExp(r'^(?:online:)?youtube:([\w-]{11})$').firstMatch(key);
      if (id != null) return id[1];
    }
    if (seed.artists.isEmpty) return null;
    final found = await _youtube(
      client,
      songQuery({
        'name': seed.title,
        'artists': seed.artists,
        'duration': seed.duration,
      }),
    ).timeout(_radioLimit);
    final artists = {for (final name in seed.artists) name.toLowerCase()};
    // Чужая песня увела бы волну в сторону.
    return found
        .where((t) => t.artists.any((a) => artists.contains(a.toLowerCase())))
        .firstOrNull
        ?.sourceID!
        .substring('online:youtube:'.length);
  }

  static List<MusicTrack> parseRadio(String json) {
    final data = jsonDecode(json);
    if (data is! Map || data['contents'] is! Map) {
      throw const FormatException('Неизвестный ответ радио');
    }
    final tracks = <MusicTrack>[];
    void visit(Object? node) {
      if (node is List) {
        node.forEach(visit);
      } else if (node is Map) {
        if (node['playlistPanelVideoRenderer'] case {
          'videoId': final String id,
          'title': {'runs': final List<dynamic> title},
          'longBylineText': {'runs': final List<dynamic> details},
          'lengthText': {'runs': [{'text': final String time}, ...]},
        }) {
          if (_track(id, _texts(title).join(), _texts(details), time)
              case final track?) {
            tracks.add(track);
          }
        } else {
          node.values.forEach(visit);
        }
      }
    }

    visit(data['contents']);
    return tracks;
  }

  static Future<List<MusicTrack>> _itunes(
    HttpClient client,
    String query,
  ) async => parse(
    await _read(
      await client.getUrl(
        Uri.https('itunes.apple.com', '/search', {
          'term': query,
          'media': 'music',
          'entity': 'song',
          'limit': '30',
          'country': 'RU',
        }),
      ),
    ),
  );

  static Future<String> _read(HttpClientRequest request) async {
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('Каталог ответил ${response.statusCode}');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final part in response) {
      bytes.add(part);
      if (bytes.length > _limit) throw const FormatException('Большой ответ');
    }
    return utf8.decode(bytes.takeBytes());
  }

  static List<MusicTrack> parseYoutube(String json) {
    final data = jsonDecode(json);
    if (data is! Map || data['contents'] is! Map) {
      throw const FormatException('Неизвестный ответ каталога');
    }
    final tracks = <MusicTrack>[];
    final found = <String>{};
    void visit(Object? node) {
      if (node is List) {
        node.forEach(visit);
      } else if (node is Map) {
        final row = node['musicResponsiveListItemRenderer'];
        if (row == null) {
          node.values.forEach(visit);
        } else if (_youtubeTrack(row) case final track?
            when found.add(
              '${track.title}\n${track.artist}\n${track.duration}'
                  .toLowerCase(),
            )) {
          tracks.add(track);
        }
      }
    }

    visit(data['contents']);
    return tracks;
  }

  static MusicTrack? _youtubeTrack(Object? row) {
    if (row case {
      'playlistItemData': {'videoId': final String id},
      'flexColumns': [final title, final details, ...],
    }) {
      final parts = _runs(details);
      return _track(id, _runs(title).join(), parts, parts.lastOrNull ?? '');
    }
    return null;
  }

  /// [parts]: «Исполнитель, исполнитель и исполнитель • альбом • 3:38».
  static MusicTrack? _track(
    String id,
    String title,
    List<String> parts,
    String length,
  ) {
    final name = title.trim();
    final end = parts.indexOf(' • ');
    final time = RegExp(r'^(?:(\d+):)?(\d{1,2}):(\d{2})$').firstMatch(length);
    if (name.isEmpty || end < 1 || time == null) return null;
    final artists = [
      for (var i = 0; i < end; i += 2)
        if (parts[i].trim().isNotEmpty) parts[i].trim(),
    ];
    final seconds =
        int.parse(time[1] ?? '0') * 3600 +
        int.parse(time[2]!) * 60 +
        int.parse(time[3]!);
    if (artists.isEmpty || seconds == 0) return null;
    return MusicTrack.online(
      key: 'youtube:$id',
      title: name,
      artists: artists,
      duration: seconds.toDouble(),
    );
  }

  static List<String> _runs(Object? column) => switch (column) {
    {
      'musicResponsiveListItemFlexColumnRenderer': {
        'text': {'runs': final List<dynamic> runs},
      },
    } =>
      _texts(runs),
    _ => const [],
  };

  static List<String> _texts(List<dynamic> runs) => [
    for (final run in runs)
      if (run case {'text': final String text}) text,
  ];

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

  /// Та же запись в медиатеке. Точный ключ важнее названия: его пользователь
  /// мог изменить. Записи [lost] без файла не считаются: слушать там нечего.
  static MusicTrack? inLibrary(
    MusicTrack found,
    MusicLibrary library, {
    Set<String> lost = const {},
  }) {
    final tracks = library.tracks.where((t) => !lost.contains(t.id));
    // У скачанного трека ключ источника остаётся уже без «online:».
    final key = found.sourceID?.replaceFirst('online:', '');
    final exact = tracks
        .where((t) => t.id == found.id || t.sourceIDs.contains(key))
        .firstOrNull;
    if (exact != null) return exact;
    final title = found.title.toLowerCase();
    final artists = {
      for (final artist in [found.artist, ...found.artists])
        artist.toLowerCase(),
    };
    return tracks
        .where(
          (track) =>
              track.title.toLowerCase() == title &&
              [
                track.artist,
                ...track.artists,
              ].any((a) => artists.contains(a.toLowerCase())) &&
              (track.duration - found.duration).abs() < 3,
        )
        .firstOrNull;
  }
}
