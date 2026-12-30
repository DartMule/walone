import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../domain/import.dart';
import '../domain/music.dart';
import 'mp4_index.dart';
import 'music_process.dart';
import 'online_audio.dart';

/// Ищет и загружает аудио SoundCloud без yt-dlp и FFmpeg: на телефоне их нет.
class SoundcloudAudio {
  static const _limit = 200 * 1024 * 1024;
  static const _parallel = 8;
  String? _key;

  SoundcloudAudio({this._client = HttpClient.new});
  final HttpClient Function() _client;

  HttpClient _connect() => _client()
    ..connectionTimeout = const Duration(seconds: 10)
    ..userAgent = 'Mozilla/5.0';

  /// Записи SoundCloud, которые можно сыграть: без отрывков и защищённых.
  Future<List<MusicTrack>> search(String query) async {
    final client = _connect();
    try {
      final found = await _api(client, MusicProcess(), '/search/tracks', {
        'q': query,
        'limit': '30',
      });
      return [
        for (final row in soundcloudRows(found))
          if (row['is_preview'] != true &&
              soundcloudFormats(row['media']).isNotEmpty)
            ?foundTrack('soundcloud', row),
      ];
    } finally {
      client.close(force: true);
    }
  }

  /// Сохраняет запись и возвращает её длительность. Выбранная вручную
  /// запись [own] берётся по ID, похожие ищутся только после неё.
  Future<double> load(
    MusicTrack track,
    File target,
    MusicProcess worker, {
    String? own,
  }) async {
    final client = _connect();
    // Отмена обрывает и зависшее соединение.
    worker.onCancel = () => client.close(force: true);
    try {
      final song = {
        'name': track.title,
        'artists': track.artists,
        'duration': track.duration,
      };
      Future<double?> first(Iterable<Map<String, dynamic>> rows) async {
        for (final row in rows) {
          for (final format in soundcloudFormats(row['media'])) {
            worker.check();
            try {
              await _save(client, worker, row, format, target);
              return (row['duration'] as num).toDouble();
            } on _Rejected {
              // Эту запись или формат не отдали: пробуем следующий.
            }
          }
        }
        return null;
      }

      if (own != null && RegExp(r'^\d+$').hasMatch(own)) {
        try {
          final row = await _api(client, worker, '/tracks/$own', const {});
          final exact = soundcloudRows({
            'collection': [row],
          }).where((r) => r['is_preview'] != true);
          if (await first(exact) case final duration?) return duration;
        } on _Rejected {
          // Выбранную запись удалили: остаются похожие.
        }
      }
      final found = await _api(client, worker, '/search/tracks', {
        'q': '${track.artists.join(' ')} ${searchTitle(track.title)}'.trim(),
        'limit': '20',
      });
      final matches = rankedSpotifyMatches(song, soundcloudRows(found));
      // Защищённые записи не должны занимать попытки у открытых копий.
      final open = matches.where(
        (m) => soundcloudFormats(m['media']).isNotEmpty,
      );
      if (await first(open.take(3)) case final duration?) return duration;
      throw OnlineUnavailable(
        matches.isEmpty
            ? 'записи нет'
            : open.isEmpty
            ? 'запись защищена, другой полной копии нет'
            : 'запись не загрузилась',
      );
    } catch (error) {
      worker.check();
      if (error is StateError) rethrow;
      if (error is FileSystemException) throw StorageFailure();
      throw ImportTemporaryFailure(
        error is IOException || error is TimeoutException
            ? 'Нет связи с SoundCloud. Проверьте интернет и повторите.'
            : 'SoundCloud ответил непонятно: возможно, сайт изменился.',
      );
    } finally {
      worker.onCancel = null;
      client.close(force: true);
    }
  }

  Future<void> _save(
    HttpClient client,
    MusicProcess worker,
    Map<String, dynamic> match,
    ({Uri url, bool hls}) format,
    File target,
  ) async {
    final stream = await _api(client, worker, format.url.path, {
      'track_authorization': '${match['authorization'] ?? ''}',
    });
    final url = _https(Uri.tryParse('${(stream as Map)['url']}'));
    final parts = format.hls
        ? hlsParts(url, utf8.decode(await _bytes(client, worker, url)))
        : [url];
    if (parts.isEmpty) throw const _Rejected();
    final output = await target.open(mode: FileMode.write);
    var size = 0;
    try {
      Future<void> add(List<int> data) async {
        worker.check();
        size += data.length;
        if (size > _limit) throw const _Rejected();
        await output.writeFrom(data);
      }

      if (!format.hls) {
        final response = await _open(client, worker, url);
        await response
            .timeout(const Duration(seconds: 20))
            .asyncMap(add)
            .drain<void>();
      }
      // Части идут одновременно, а пишутся по порядку: так трек готов раньше.
      for (var i = 0; format.hls && i < parts.length; i += _parallel) {
        final batch = await Future.wait([
          for (final part in parts.skip(i).take(_parallel))
            _bytes(client, worker, part),
        ]);
        for (final data in batch) {
          await add(data);
        }
      }
    } finally {
      await output.close();
    }
    if (size == 0) throw const _Rejected();
    if (format.hls) await indexFragments(target);
  }

  /// Ключ сайта меняется: при отказе он читается заново один раз.
  Future<dynamic> _api(
    HttpClient client,
    MusicProcess worker,
    String path,
    Map<String, String> query,
  ) async {
    Future<dynamic> ask() async {
      final key = _key ??= await _siteKey(client, worker);
      return jsonDecode(
        utf8.decode(
          await _bytes(
            client,
            worker,
            Uri.https('api-v2.soundcloud.com', path, {
              ...query,
              'client_id': key,
            }),
          ),
        ),
      );
    }

    try {
      return await ask();
    } on _Rejected catch (error) {
      if (error.status != HttpStatus.unauthorized) rethrow;
      _key = null;
      return ask();
    }
  }

  Future<String> _siteKey(HttpClient client, MusicProcess worker) async {
    final page = utf8.decode(
      await _bytes(client, worker, Uri.https('soundcloud.com', '/discover')),
      allowMalformed: true,
    );
    final scripts = RegExp(
      r'src="(https://a-v2\.sndcdn\.com/assets/[^"]+\.js)"',
    ).allMatches(page).map((m) => Uri.parse(m[1]!)).toList();
    for (final script in scripts.reversed) {
      final code = utf8.decode(
        await _bytes(client, worker, script),
        allowMalformed: true,
      );
      final key = RegExp(r'client_id[:=]"?([A-Za-z0-9]{32})').firstMatch(code);
      if (key != null) return key[1]!;
    }
    throw ImportTemporaryFailure(
      'SoundCloud изменил сайт: поиск пока не работает',
    );
  }

  Future<List<int>> _bytes(
    HttpClient client,
    MusicProcess worker,
    Uri url,
  ) async {
    final result = BytesBuilder(copy: false);
    final response = await _open(client, worker, url);
    await for (final chunk in response.timeout(const Duration(seconds: 20))) {
      worker.check();
      result.add(chunk);
      if (result.length > 16 * 1024 * 1024) throw const _Rejected();
    }
    return result.takeBytes();
  }

  Future<HttpClientResponse> _open(
    HttpClient client,
    MusicProcess worker,
    Uri url,
  ) async {
    worker.check();
    final request = await client.getUrl(url);
    final response = await request.close().timeout(const Duration(seconds: 20));
    worker.check();
    if (response.statusCode == HttpStatus.tooManyRequests) {
      throw ImportRateLimited(
        'SoundCloud ограничил число запросов. Повторите позже.',
      );
    }
    if (response.statusCode >= 500) {
      throw ImportTemporaryFailure('SoundCloud временно не отвечает');
    }
    if (response.statusCode != HttpStatus.ok) {
      throw _Rejected(response.statusCode);
    }
    return response;
  }
}

class _Rejected implements Exception {
  const _Rejected([this.status]);
  final int? status;
}

Uri _https(Uri? url) =>
    url != null && url.isScheme('https') ? url : throw const _Rejected();

/// Ответ поиска в виде, который понимает общий отбор записей.
List<Map<String, dynamic>> soundcloudRows(Object? response) => [
  if (response case {'collection': final List<dynamic> rows})
    for (final row in rows)
      if (row case {
        'title': final String title,
        'full_duration': final num duration,
      })
        {
          'id': row['id'],
          'title': title,
          'uploader': switch (row['user']) {
            {'username': final String name} => name,
            _ => '',
          },
          'artist': switch (row['publisher_metadata']) {
            {'artist': final String name} => name,
            _ => '',
          },
          'duration': duration / 1000,
          'view_count': row['playback_count'],
          'is_preview': row['policy'] == 'SNIP',
          'media': row['media'],
          'authorization': row['track_authorization'],
        },
];

/// Найденная запись как онлайн-трек. Ключ ведёт именно к этой записи.
MusicTrack? foundTrack(String service, Map<String, dynamic> row) {
  final id = '${row['id']}';
  final duration = row['duration'];
  final details = trackDetails(row);
  final uploader = '${row['uploader'] ?? ''}'.trim();
  if (!RegExp(r'^-?\d+(_\d+)?$').hasMatch(id) ||
      duration is! num ||
      !duration.isFinite ||
      duration <= 0 ||
      details.title.isEmpty) {
    return null;
  }
  return MusicTrack.online(
    key: '$service:$id',
    title: details.title,
    artists: details.artists.isEmpty && uploader.isNotEmpty
        ? [uploader]
        : details.artists,
    duration: duration.toDouble(),
  );
}

/// Выбранная запись [own] идёт первой и без сверки названия: её уже
/// подтвердил пользователь.
List<Map<String, dynamic>> ownFirst(
  String? own,
  Map<String, dynamic> song,
  List<Map<String, dynamic>> found,
) => [
  ...found.where((row) => row['id'] == own),
  ...rankedSpotifyMatches(song, found.where((row) => row['id'] != own)),
];

/// Открытые форматы: сначала MP3 одним файлом, затем части. Защищённые
/// потоки и отрывки пропускаются.
List<({Uri url, bool hls})> soundcloudFormats(Object? media) {
  final found = <({Uri url, bool hls, int rank})>[];
  if (media case {'transcodings': final List<dynamic> rows}) {
    for (final row in rows) {
      if (row
          case {
            'url': final String link,
            'preset': final String preset,
            'format': {'protocol': final String protocol},
          }
          when row['snipped'] != true) {
        final url = Uri.tryParse(link);
        final hls = protocol == 'hls';
        if (url == null ||
            url.host != 'api-v2.soundcloud.com' ||
            !hls && protocol != 'progressive') {
          continue;
        }
        // Opus в Ogg нельзя склеить из частей, как MP3 и AAC.
        final mp3 = preset.startsWith('mp3');
        if (!mp3 && !preset.startsWith('aac')) continue;
        found.add((url: url, hls: hls, rank: (hls ? 1 : 0) + (mp3 ? 0 : 1)));
      }
    }
  }
  found.sort((a, b) => a.rank.compareTo(b.rank));
  return [for (final f in found) (url: f.url, hls: f.hls)];
}

/// Адреса частей по порядку, вместе с заголовком MP4. Зашифрованный список
/// не подходит и даёт пустой ответ.
List<Uri> hlsParts(Uri base, String playlist) {
  final parts = <Uri>[];
  for (final line in const LineSplitter().convert(playlist)) {
    final text = line.trim();
    if (text.startsWith('#EXT-X-KEY') && !text.contains('METHOD=NONE')) {
      return const [];
    }
    final map = RegExp(r'^#EXT-X-MAP:.*URI="([^"]+)"').firstMatch(text)?[1];
    if (map == null && (text.isEmpty || text.startsWith('#'))) continue;
    parts.add(_https(base.resolve(map ?? text)));
  }
  return parts;
}
