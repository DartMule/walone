import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/music/data/track_lyrics.dart';
import 'package:walone/features/music/domain/music.dart';

void main() {
  late Directory root;
  late HttpServer server;
  late List<Uri> asked;
  late void Function(HttpRequest request) answer;
  late Future<void> Function(HttpRequest request) delay;

  MusicTrack song({String title = 'Song', double duration = 100}) =>
      MusicTrack.online(
        key: 'itunes:1',
        title: title,
        artists: ['Author'],
        duration: duration,
      );
  void json(HttpRequest request, Object? body, [int status = 200]) =>
      request.response
        ..statusCode = status
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(body));
  TrackLyrics source() => TrackLyrics(
    Directory('${root.path}/LyricsCache'),
    server: Uri.parse('http://127.0.0.1:${server.port}'),
  );

  setUp(() async {
    root = await Directory.systemTemp.createTemp('walone-lyrics-');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    asked = [];
    delay = (_) async {};
    server.listen((request) async {
      asked.add(request.uri);
      await delay(request);
      answer(request);
      await request.response.close();
    });
  });
  tearDown(() async {
    await server.close(force: true);
    await root.delete(recursive: true);
  });

  test('Разбирает разметку, повторы и обычный текст', () {
    final lines = TrackLyrics.parse(
      '[ar:Author]\n[00:10.50][01:00.00] Two\n[00:05.00] One\n[00:20.00]\n',
    );
    expect(lines.map((l) => l.at), [5, 10.5, 20, 60]);
    expect(lines.map((l) => l.text), ['One', 'Two', '', 'Two']);
    expect(TrackLyrics.current(lines, 0), -1);
    expect(TrackLyrics.current(lines, 11), 1);
    expect(TrackLyrics.current(lines, 90), 3);
    final moved = TrackLyrics.parse(
      '[offset:+500]\n[00:00.20] A\n[00:02.00] B',
    );
    expect(moved.map((l) => l.at), [0, 1.5]);
    final plain = TrackLyrics.parse('One\n\nTwo\n\n');
    expect(plain.map((l) => l.text), ['One', '', 'Two']);
    expect(TrackLyrics.current(plain, 50), -1);
  });

  test('Найденный текст читается с диска без сети', () async {
    answer = (r) => json(r, {'syncedLyrics': '[00:01.00] One'});
    final track = song();
    expect((await source().request(track)).single.text, 'One');
    expect(asked.single.queryParameters['duration'], '100');
    answer = (r) => json(r, null, 500);
    expect((await source().request(track)).single.at, 1);
    expect(asked, hasLength(1));
  });

  test('После исправления названия текст ищется заново', () async {
    answer = (r) =>
        json(r, {'plainLyrics': r.uri.queryParameters['track_name']});
    final lyrics = source();
    final track = song(title: 'Wrong');
    expect((await lyrics.request(track)).single.text, 'wrong');
    final fixed = track.copyWith(title: 'Right');
    expect(fixed.id, track.id);
    expect((await lyrics.request(fixed)).single.text, 'right');
  });

  test('У версии другой длины свой текст', () async {
    answer = (r) => r.uri.queryParameters['duration'] == '100'
        ? json(r, {'syncedLyrics': '[00:01.00] Short'})
        : json(r, {'syncedLyrics': '[00:09.00] Long'});
    final lyrics = source();
    final short = song();
    expect((await lyrics.request(short)).single.text, 'Short');
    final long = song(duration: 230);
    expect(long.id, short.id);
    expect((await lyrics.request(long)).single.at, 9);
  });

  test('Повтор ждёт столько, сколько просит сервис', () async {
    final date = DateTime.now().toUtc().add(const Duration(hours: 3));
    for (final (header, wait) in [
      ('7200', const Duration(hours: 2)),
      ('2678400', const Duration(days: 31)),
      ('9223372036854775807', const Duration(days: 36500)),
      (HttpDate.format(date), const Duration(hours: 3)),
      ('soon', const Duration(seconds: 30)),
      ('-5', Duration.zero),
    ]) {
      answer = (r) {
        r.response.headers.set(HttpHeaders.retryAfterHeader, header);
        json(r, {}, 429);
      };
      final lyrics = source();
      final before = DateTime.now();
      await expectLater(lyrics.request(song()), throwsA(isA<LyricsBusy>()));
      final waited = lyrics.busyUntil!.difference(before);
      expect(waited, greaterThanOrEqualTo(wait - const Duration(seconds: 1)));
      if (wait < const Duration(days: 36500)) {
        expect(waited, lessThan(wait + const Duration(seconds: 10)));
      }
    }
  });

  test('Из параллельных отказов действует самый долгий', () async {
    final first = Completer<void>();
    answer = (r) {
      final slow = r.uri.queryParameters['track_name'] == 'slow';
      r.response.headers.set(HttpHeaders.retryAfterHeader, slow ? '10' : '600');
      json(r, {}, 429);
    };
    delay = (r) async {
      if (r.uri.queryParameters['track_name'] == 'slow') await first.future;
    };
    final lyrics = source();
    final slow = expectLater(
      lyrics.request(song(title: 'Slow')),
      throwsA(isA<LyricsBusy>()),
    );
    while (asked.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await expectLater(lyrics.request(song()), throwsA(isA<LyricsBusy>()));
    first.complete();
    await slow;
    expect(
      lyrics.busyUntil!.difference(DateTime.now()),
      greaterThan(const Duration(seconds: 500)),
    );
  });

  test('У другой версии песни берутся слова без разметки', () async {
    answer = (r) => r.uri.path == '/api/get'
        ? json(r, {}, 404)
        : json(r, [
            {
              'duration': 110,
              'syncedLyrics': '[00:01.00] One',
              'plainLyrics': 'One',
            },
            {'duration': 300, 'plainLyrics': 'Far'},
          ]);
    final lines = await source().request(song());
    expect(lines.single, (at: null, text: 'One'));
  });

  test('Нет текста — не спрашивает снова, занят — ждёт', () async {
    answer = (r) =>
        r.uri.path == '/api/get' ? json(r, {}, 404) : json(r, <Object>[]);
    final lyrics = source();
    expect(await lyrics.request(song()), isEmpty);
    expect(await lyrics.request(song()), isEmpty);
    expect(asked, hasLength(2));

    asked.clear();
    answer = (r) {
      r.response.headers.set(HttpHeaders.retryAfterHeader, '60');
      json(r, {}, 429);
    };
    final busy = source();
    await expectLater(busy.request(song()), throwsA(isA<LyricsBusy>()));
    await expectLater(busy.request(song()), throwsA(isA<LyricsBusy>()));
    expect(asked, hasLength(1));
  });
}
