import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../domain/import.dart';
import '../domain/music.dart';
import 'music_process.dart';
import 'online_audio.dart';
import 'track_search.dart';

typedef YoutubeStream = ({Uri url, double duration});

/// Запись есть, но YouTube не принял метку или выдал нерабочий адрес.
class YoutubeRefused implements Exception {}

/// Адреса аудио YouTube без yt-dlp и входа: на телефоне yt-dlp нет.
// ponytail: повторяет запрос yt-dlp от имени приложения для visionOS. Если
// YouTube его закроет, новые значения есть в yt_dlp/extractor/youtube/_base.py.
class YoutubeAudio {
  YoutubeAudio({
    this._client = HttpClient.new,
    this._search = TrackSearch.find,
    this.retryDelay = const Duration(milliseconds: 300),
  });
  final Duration retryDelay;
  final HttpClient Function() _client;
  final Future<List<MusicTrack>> Function(String query) _search;

  static const userAgent =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15';

  /// Без этой метки YouTube требует вход. Он сам присылает её в отказе.
  String? _visitor;

  /// Сохраняет через [save] первую подходящую запись. Выбранная [own] идёт
  /// раньше похожих.
  Future<void> load(
    MusicTrack track,
    MusicProcess worker, {
    String? own,
    required Future<void> Function(YoutubeStream stream) save,
  }) async {
    Object? failure;
    Future<bool> saved(String id) async {
      try {
        // Часть адресов YouTube обрывает ответом 403 после первого мегабайта.
        // С новой меткой он даёт другой адрес той же записи.
        for (var attempt = 1; ; attempt++) {
          try {
            await save(await _stream(id, worker));
            return true;
          } on YoutubeRefused {
            worker.check();
            _visitor = null;
            if (attempt == 6) {
              throw ImportTemporaryFailure('YouTube временно отказывает');
            }
            await Future<void>.delayed(retryDelay * attempt);
          }
        }
      } on ImportCancelled {
        rethrow;
      } on OnlineUnavailable catch (error) {
        worker.check();
        failure = error;
        return false;
      }
    }

    if (own != null && RegExp(r'^[\w-]{11}$').hasMatch(own)) {
      if (await saved(own)) return;
    }
    final song = {
      'name': track.title,
      'artists': track.artists,
      'duration': track.duration,
    };
    final found = await _search(songQuery(song));
    worker.check();
    const prefix = 'online:youtube:';
    final rows = [
      for (final other in found)
        if (other.sourceID!.startsWith(prefix))
          {
            'id': other.sourceID!.substring(prefix.length),
            'title': other.title,
            'artists': other.artists,
            'duration': other.duration,
          },
    ];
    for (final row in rankedSpotifyMatches(
      song,
      rows.where((row) => row['id'] != own),
    ).take(2)) {
      if (await saved(row['id'] as String)) return;
    }
    throw failure ?? OnlineUnavailable('записи нет');
  }

  Future<YoutubeStream> _stream(String id, MusicProcess worker) async {
    var answer = await _ask(id, worker);
    String? status() => switch (answer) {
      {'playabilityStatus': {'status': final String status}} => status,
      _ => null,
    };
    if (status() == 'LOGIN_REQUIRED') {
      if (answer case {
        'responseContext': {'visitorData': final String label},
      }) {
        _visitor = label;
        answer = await _ask(id, worker);
      }
    }
    if (status() == 'LOGIN_REQUIRED') {
      throw YoutubeRefused();
    }
    final formats = <({Uri url, double duration, num bitrate})>[
      if (answer case {
        'streamingData': {'adaptiveFormats': final List<dynamic> rows},
      })
        for (final row in rows)
          if (row
              case {
                'mimeType': final String type,
                'url': final String link,
                'approxDurationMs': final String time,
                'bitrate': final num bitrate,
              }
              when type.startsWith('audio/mp4') && row['isDrc'] != true)
            if ((Uri.tryParse(link), int.tryParse(time))
                case (final Uri url, final int ms)
                when url.isScheme('https') &&
                    url.host.endsWith('.googlevideo.com'))
              (url: url, duration: ms / 1000, bitrate: bitrate),
    ]..sort((a, b) => b.bitrate.compareTo(a.bitrate));
    final best = formats.firstOrNull;
    if (best == null) throw OnlineUnavailable('запись недоступна');
    return (url: best.url, duration: best.duration);
  }

  Future<Object?> _ask(String id, MusicProcess worker) async {
    worker.check();
    final client = _client()
      ..connectionTimeout = const Duration(seconds: 10)
      ..userAgent = userAgent;
    worker.onCancel = () => client.close(force: true);
    try {
      final request = await client.postUrl(
        Uri.https('www.youtube.com', '/youtubei/v1/player', {
          'prettyPrint': 'false',
        }),
      );
      request.headers
        ..contentType = ContentType.json
        ..set('Origin', 'https://www.youtube.com')
        ..set('X-Youtube-Client-Name', '101')
        ..set('X-Youtube-Client-Version', '1.02');
      if (_visitor case final label?) {
        request.headers.set('X-Goog-Visitor-Id', label);
      }
      request.add(
        utf8.encode(
          jsonEncode({
            'context': {
              'client': {
                'clientName': 'VISIONOS',
                'clientVersion': '1.02',
                'deviceMake': 'Apple',
                'deviceModel': 'RealityDevice17,1',
                'osName': 'visionOS',
                'osVersion': '26.5.23O471',
              },
            },
            'videoId': id,
            'contentCheckOk': true,
            'racyCheckOk': true,
          }),
        ),
      );
      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );
      worker.check();
      if (response.statusCode == HttpStatus.tooManyRequests) {
        throw ImportRateLimited(
          'YouTube ограничил число запросов. Повторите позже.',
        );
      }
      if (response.statusCode != HttpStatus.ok) {
        throw ImportTemporaryFailure('YouTube временно не отвечает');
      }
      final body = BytesBuilder(copy: false);
      await for (final part in response.timeout(const Duration(seconds: 20))) {
        worker.check();
        body.add(part);
        if (body.length > 8 * 1024 * 1024) {
          throw const FormatException('Большой ответ');
        }
      }
      return jsonDecode(utf8.decode(body.takeBytes()));
    } on IOException {
      worker.check();
      throw ImportTemporaryFailure('Нет связи с YouTube. Проверьте интернет');
    } on FormatException {
      throw ImportTemporaryFailure('YouTube ответил непонятно');
    } finally {
      worker.onCancel = null;
      client.close(force: true);
    }
  }
}
