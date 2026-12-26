import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/music/data/online_audio.dart';
import 'package:walone/features/music/data/music_process.dart';
import 'package:walone/features/music/data/soundcloud_audio.dart';
import 'package:walone/features/music/domain/import.dart';
import 'package:walone/features/music/domain/music.dart';

class _Client implements HttpClient {
  _Client({this.failure});
  final Object? failure;
  final _pending = Completer<HttpClientRequest>();
  @override
  Future<HttpClientRequest> getUrl(Uri url) =>
      failure == null ? _pending.future : Future.error(failure!);
  @override
  void close({bool force = false}) {
    _pending.future.ignore();
    if (!_pending.isCompleted) {
      _pending.completeError(const HttpException('closed'));
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Response extends StreamView<List<int>> implements HttpClientResponse {
  _Response(this.statusCode, String body)
    : super(Stream.value(utf8.encode(body)));
  @override
  final int statusCode;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Request implements HttpClientRequest {
  _Request(this.response);
  final HttpClientResponse response;
  @override
  Future<HttpClientResponse> close() async => response;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// Отвечает по адресу; [asked] хранит запросы по порядку.
class _Site extends _Client {
  _Site(this.answer);
  final (int, String) Function(Uri url) answer;
  final asked = <Uri>[];
  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    asked.add(url);
    final (status, body) = answer(url);
    return _Request(_Response(status, body));
  }
}

void main() {
  final track = MusicTrack.online(
    key: 'spotify:1',
    title: 'Песня',
    artists: ['Автор'],
    duration: 200,
  );
  test('Без сети ошибка понятна, а отмена обрывает ожидание', () async {
    await expectLater(
      SoundcloudAudio(
        client: () => _Client(failure: const SocketException('lookup')),
      ).load(track, File('/unused'), MusicProcess()),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'текст',
          contains('Нет связи'),
        ),
      ),
    );
    final worker = MusicProcess();
    final done = expectLater(
      SoundcloudAudio(client: _Client.new).load(track, File('/unused'), worker),
      throwsA(isA<ImportCancelled>()),
    );
    worker.cancel();
    await done.timeout(const Duration(seconds: 2));
  });

  group('Загрузка', () {
    late Directory root;
    setUp(() async => root = await Directory.systemTemp.createTemp('sc-'));
    tearDown(() => root.delete(recursive: true));

    Map<String, Object?> row(int id, String title, {bool open = true}) => {
      'id': id,
      'title': title,
      'full_duration': 200000,
      'user': {'username': 'Автор'},
      'media': {
        'transcodings': [
          {
            'url': 'https://api-v2.soundcloud.com/media/$id',
            'preset': 'mp3_1_0',
            'format': {'protocol': open ? 'hls' : 'cbc-encrypted-hls'},
          },
        ],
      },
    };

    /// Ключ сайта устарел один раз, части отдаёт cdn.example.
    _Site site(List<Map<String, Object?>> found) {
      var keys = 0;
      return _Site((url) {
        final path = url.path;
        if (path == '/discover') {
          return (200, '<script src="https://a-v2.sndcdn.com/assets/1.js">');
        }
        if (path == '/assets/1.js') {
          return (200, 'client_id:"${'${++keys}' * 32}"');
        }
        if (url.host == 'cdn.example') {
          return path.endsWith('.m3u8')
              ? (200, [for (var i = 0; i < 10; i++) '$i.mp3'].join('\n'))
              : (200, path[path.length - 5]);
        }
        if (url.queryParameters['client_id'] != '2' * 32) return (401, '');
        if (path.startsWith('/media/')) {
          final id = path.split('/').last;
          return (200, '{"url":"https://cdn.example/$id/list.m3u8"}');
        }
        if (path == '/tracks/7') return (200, jsonEncode(row(7, 'Другая')));
        if (path.startsWith('/tracks/')) return (404, '');
        return (200, jsonEncode({'collection': found}));
      });
    }

    test('ключ обновляется, части пишутся по порядку', () async {
      final net = site([row(1, 'Песня', open: false), row(2, 'Песня')]);
      final target = File('${root.path}/a');
      final duration = await SoundcloudAudio(client: () => net)
          .load(track, target, MusicProcess());
      expect(duration, 200);
      expect(await target.readAsString(), '0123456789');
      // Ключ сайта не уходит на чужие адреса.
      expect(
        net.asked.where((u) => u.host == 'cdn.example'),
        everyElement(
          predicate<Uri>((u) => !u.queryParameters.containsKey('client_id')),
        ),
      );
    });

    test('выбранная запись берётся по ID, удалённая заменяется', () async {
      final net = site([row(2, 'Песня')]);
      final audio = SoundcloudAudio(client: () => net);
      final target = File('${root.path}/a');
      await audio.load(track, target, MusicProcess(), own: '7');
      expect(net.asked.any((u) => u.path == '/search/tracks'), isFalse);
      expect(net.asked.any((u) => u.path == '/media/7'), isTrue);
      await audio.load(track, target, MusicProcess(), own: '8');
      expect(net.asked.any((u) => u.path == '/media/2'), isTrue);
    });

    test('защищённая запись названа причиной', () async {
      await expectLater(
        SoundcloudAudio(client: () => site([row(1, 'Песня', open: false)]))
            .load(track, File('${root.path}/a'), MusicProcess()),
        throwsA(
          isA<OnlineUnavailable>().having(
            (e) => e.message,
            'причина',
            contains('защищена'),
          ),
        ),
      );
    });
  });

  test('Поиск SoundCloud: отрывки и чужая длительность не подходят', () {
    Map<String, Object?> row(int id, int duration, String policy) => {
      'title': 'Песня',
      'full_duration': duration,
      'policy': policy,
      'user': {'username': 'Автор'},
      'media': {'id': id},
    };
    final rows = soundcloudRows({
      'collection': [
        row(1, 200000, 'SNIP'),
        row(2, 90000, 'ALLOW'),
        row(3, 201000, 'ALLOW'),
        {'kind': 'playlist'},
        null,
      ],
    });
    expect(rows, hasLength(3));
    final matches = rankedSpotifyMatches({
      'name': 'Песня',
      'artists': ['Автор'],
      'duration': 200.0,
    }, rows);
    expect(matches.map((m) => (m['media'] as Map)['id']), [3]);
    expect(soundcloudRows({'errors': <Object>[]}), isEmpty);
  });

  test('Форматы: MP3 раньше AAC, защищённые и чужие адреса пропускаются', () {
    Map<String, Object?> format(
      String name,
      String preset,
      String protocol, {
      String host = 'api-v2.soundcloud.com',
      bool snipped = false,
    }) => {
      'url': 'https://$host/$name',
      'preset': preset,
      'snipped': snipped,
      'format': {'protocol': protocol},
    };
    final formats = soundcloudFormats({
      'transcodings': [
        format('drm', 'aac_160k', 'cbc-encrypted-hls'),
        format('opus', 'opus_0_0', 'hls'),
        format('aac', 'aac_160k', 'hls'),
        format('other', 'mp3_1_0', 'progressive', host: 'example.com'),
        format('short', 'mp3_1_0', 'progressive', snipped: true),
        format('mp3', 'mp3_1_0', 'progressive'),
      ],
    });
    expect(formats.map((f) => (f.url.path, f.hls)), [
      ('/mp3', false),
      ('/aac', true),
    ]);
    expect(soundcloudFormats(null), isEmpty);
  });

  test(
    'Части HLS идут по порядку после заголовка, зашифрованные не берутся',
    () {
      final base = Uri.parse('https://cdn.example/a/list.m3u8?sign=1');
      const list =
          '#EXTM3U\n#EXT-X-MAP:URI="init.mp4"\n#EXTINF:10,\n1.m4s\n'
          '#EXTINF:10,\nhttps://cdn.example/b/2.m4s?x=1\n#EXT-X-ENDLIST\n';
      expect(hlsParts(base, list).map((u) => '$u'), [
        'https://cdn.example/a/init.mp4',
        'https://cdn.example/a/1.m4s',
        'https://cdn.example/b/2.m4s?x=1',
      ]);
      expect(
        hlsParts(base, '#EXT-X-KEY:METHOD=SAMPLE-AES,URI="k"\n1.m4s\n'),
        isEmpty,
      );
      expect(() => hlsParts(base, 'http://cdn.example/1.ts'), throwsException);
    },
  );
}
