import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/music/data/track_covers.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/features/music/presentation/track_cover.dart';

class CountingCovers extends TrackCovers {
  CountingCovers() : super(Directory('нет'), MusicLibrary.new);
  final requested = <String>[];
  @override
  Future<File?> request(MusicTrack track, {bool large = false}) async {
    requested.add(track.title);
    return null;
  }
}

void main() {
  late Directory root;
  final jpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0]);
  MusicTrack track(String key) => MusicTrack.online(
    key: key,
    title: key,
    artists: ['Автор'],
    duration: 100,
  );
  final song = track('spotify:1WkjBfQwP7Y3o1h4OTqr4G');

  setUp(() async => root = await Directory.systemTemp.createTemp('covers-'));
  tearDown(() => root.delete(recursive: true));

  TrackCovers covers(CoverLoader loader) => TrackCovers(
    Directory('${root.path}/CoverCache'),
    () => MusicLibrary(),
    loader: loader,
  );

  test('Общая загрузка отвечает всем, повтор берётся с диска', () async {
    var loads = 0;
    final gate = Completer<Uint8List>();
    final store = covers((_, {required large}) {
      loads++;
      return gate.future;
    });
    final both = Future.wait([store.request(song), store.request(song)]);
    gate.complete(jpeg);
    final files = await both.timeout(const Duration(seconds: 5));
    expect(files.map((f) => f?.existsSync()), [true, true]);
    expect(await store.request(song), isNotNull);
    expect(loads, 1);
  });

  test('Сбой не повторяется сразу и не ломает строку', () async {
    var loads = 0;
    final store = covers((_, {required large}) async {
      loads++;
      throw const SocketException('нет сети');
    });
    expect(
      await store.request(song).timeout(const Duration(seconds: 5)),
      isNull,
    );
    expect(await store.request(song), isNull);
    expect(loads, 1);
  });

  test('Прокрученные строки не занимают сеть', () async {
    final gate = Completer<void>();
    final loaded = <String>[];
    final store = covers((t, {required large}) async {
      loaded.add(t.title);
      await gate.future;
      return jpeg;
    });
    final tracks = [for (var i = 0; i < 6; i++) track('youtube:LZwkMkiY0b$i')];
    final all = Future.wait(tracks.map(store.request));
    while (loaded.length < 4) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    final hidden = tracks.where((t) => !loaded.contains(t.title)).first;
    store.release(hidden);
    gate.complete();
    final files = await all.timeout(const Duration(seconds: 5));
    expect(files.whereType<File>().length, 5);
    expect(loaded, isNot(contains(hidden.title)));
  });

  test('Источник определяется только по ключам известных сервисов', () {
    for (final (service, id) in [
      ('spotify', '1WkjBfQwP7Y3o1h4OTqr4G'),
      ('youtube', 'LZwkMkiY0bs'),
      ('soundcloud', '123'),
      ('vk', '-1_23'),
    ]) {
      final key = TrackCovers.source(track('$service:$id'));
      expect((key?.service, key?.id), (service, id));
    }
    // Точная обложка Spotify важнее поиска похожей для VK.
    expect(
      TrackCovers.source(
        track('vk:-1_23').withSources(['spotify:1WkjBfQwP7Y3o1h4OTqr4G']),
      )?.service,
      'spotify',
    );
    expect(TrackCovers.source(track('soundcloud:1/../2')), isNull);
    // Импорт по ссылке YouTube хранит в ключе и границы фрагмента.
    for (final range in ['0.0:4.0', '12.5:200', '0:10']) {
      final key = TrackCovers.source(track('youtube:LZwkMkiY0bs:$range'));
      expect(key?.id, 'LZwkMkiY0bs');
    }
    expect(TrackCovers.source(track('youtube:LZwkMkiY0bs:../x:1')), isNull);
    expect(TrackCovers.source(track('youtube:LZwkMkiY0bsX:0.0:4.0')), isNull);
    expect(TrackCovers.source(track('itunes:1')), isNull);
    expect(TrackCovers.source(track('spotify:../../etc/passwd')), isNull);
  });

  testWidgets('Обложки запрашиваются только для видимых строк', (tester) async {
    final store = CountingCovers();
    tester.view.physicalSize = const Size(400, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: ListView.builder(
          controller: scroll,
          itemExtent: 100,
          itemCount: 60,
          itemBuilder: (_, i) => Align(
            child: TrackCover(
              covers: store,
              track: track('youtube:LZwkMkiY0${'$i'.padLeft(2, '0')}'),
              size: 40,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(store.requested, hasLength(4));
    scroll.jumpTo(100);
    await tester.pump();
    await tester.pump();
    expect(store.requested, hasLength(5));
    tester.view.physicalSize = const Size(400, 600);
    await tester.pump();
    await tester.pump();
    expect(store.requested, hasLength(7));
  });
}
