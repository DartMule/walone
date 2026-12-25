import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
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
