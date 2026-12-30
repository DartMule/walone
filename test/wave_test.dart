import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:walone/core/design_system.dart';
import 'package:walone/features/music/data/music_repository.dart';
import 'package:walone/features/music/data/online_audio.dart';
import 'package:walone/features/music/data/track_search.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/features/music/presentation/music_cubit.dart';
import 'package:walone/features/music/presentation/wave.dart';
import 'package:walone/features/music/presentation/wave_controls.dart';

import 'media_fakes.dart';

MusicTrack song(String title, {String? artist, double duration = 100}) =>
    MusicTrack.online(
      key: 'youtube:$title',
      title: title,
      artists: [artist ?? 'Автор $title'],
      duration: duration,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Радио читает песни и пропускает непонятные строки', () {
    Map<String, dynamic> row(String id, List<String> details, String? time) => {
      'playlistPanelVideoRenderer': {
        'videoId': id,
        'title': {
          'runs': [
            {'text': 'Песня $id'},
          ],
        },
        'longBylineText': {
          'runs': [
            for (final text in details) {'text': text},
          ],
        },
        if (time != null)
          'lengthText': {
            'runs': [
              {'text': time},
            ],
          },
      },
    };
    final tracks = TrackSearch.parseRadio(
      jsonEncode({
        'contents': {
          'list': [
            row('a', ['Один', ' и ', 'Два', ' • ', '5 млн просмотров'], '3:45'),
            row('b', ['Один', ' • ', 'Альбом'], null),
            row('c', ['Один', ' • ', 'Альбом'], '1:02:03'),
          ],
        },
      }),
    );
    expect(tracks.map((t) => t.sourceID), [
      'online:youtube:a',
      'online:youtube:c',
    ]);
    expect(tracks.first.artists, ['Один', 'Два']);
    expect(tracks.map((t) => t.duration), [225, 3723]);
    expect(() => TrackSearch.parseRadio('{}'), throwsFormatException);
  });

  group('Подбор', () {
    List<String> mixed(
      List<List<MusicTrack>> radios, {
      List<MusicTrack> library = const [],
      Map<String, int> skips = const {},
    }) => [
      for (final track in MusicWave.mix(
        radios,
        library: MusicLibrary(tracks: library),
        skips: skips,
      ))
        track.title,
    ];

    test('Совпавшее у нескольких треков идёт первым', () {
      expect(
        mixed([
          [song('a'), song('b'), song('общая')],
          [song('c'), song('d'), song('общая')],
        ]).first,
        'общая',
      );
    });

    test('Знакомые песни и сборники не попадают в волну', () {
      final own = MusicTrack.online(
        key: 'spotify:1',
        title: 'Своя',
        artists: ['Гость', 'Автор'],
        duration: 200,
      );
      expect(
        mixed(
          [
            [
              song('Своя', artist: 'автор'),
              song('новая'),
              song('сборник', duration: 3600),
            ],
          ],
          library: [own],
        ),
        ['новая'],
      );
    });

    test('Своя песня из радио идёт после двух новых, недавняя отдыхает', () {
      final own = [
        for (final title in ['своя', 'недавняя', 'чужая радио'])
          MusicTrack.online(
            key: 'spotify:$title',
            title: title,
            artists: ['Я $title'],
            duration: 200,
          ),
      ];
      final radio = [
        song('недавняя', artist: 'Я недавняя'),
        song('1'),
        song('своя', artist: 'Я своя'),
        song('2'),
        song('3'),
      ];
      final library = MusicLibrary(tracks: own);
      final known = MusicWave.familiar(
        [radio],
        library: library,
        resting: {own[1].id},
      );
      expect(known, [own[0]]);
      final fresh = MusicWave.mix([radio], library: library);
      expect(MusicWave.blend(fresh, known).map((t) => t.title), [
        '1',
        '2',
        'своя',
        '3',
      ]);
      expect(MusicWave.blend([], known), known);
      // Тот же исполнитель рядом с собой не встаёт.
      final same = song('ещё', artist: 'Автор 3');
      expect(MusicWave.blend(fresh, [same]), fresh);
      // Занятое место не пропадает: песня встаёт, как только сможет.
      expect(
        MusicWave.blend([...fresh, song('4'), song('5')], [same]).indexOf(same),
        5,
      );
    });

    test('Исполнитель не повторяется подряд, пропуски его отодвигают', () {
      final radio = [
        song('1', artist: 'X'),
        song('2', artist: 'X'),
        song('3', artist: 'Y'),
        song('4', artist: 'Z'),
      ];
      expect(mixed([radio]), ['1', '3', '4', '2']);
      expect(mixed([radio], skips: {'x': 3}).first, '3');
    });
  });

  group('Воспроизведение', () {
    late Directory root;
    late MusicRepository repository;
    late MusicCubit music;
    late MusicTrack own;
    var asked = 0;
    late FakeAudio audio;

    Future<void> open() async {
      repository = MusicRepository(
        Directory(p.join(root.path, 'Music')),
        audioFactory: () => audio = FakeAudio(),
      );
      repository.online.loader = (_, target, _) => target.writeAsString('100');
      music = MusicCubit(repository);
      await music.initialize();
      // Каждый запрос приносит десять новых песен.
      music.wave.radio = (_) async {
        asked++;
        return [for (var i = 0; i < 10; i++) song('$asked-$i')];
      };
    }

    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 300 && !done(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(done(), isTrue);
    }

    MusicLibrary library() => music.state.library;
    MusicTrack current() => library().queued(library().trackID)!;

    setUp(() async {
      asked = 0;
      root = await Directory.systemTemp.createTemp('walone-wave-');
      await open();
      own = MusicTrack.online(
        key: 'spotify:own',
        title: 'Своя',
        artists: ['Я'],
        duration: 100,
      );
      await music.accept([own], playlistID: allMusicID);
    });
    tearDown(() async {
      await music.close();
      await root.delete(recursive: true);
    });

    test('Волна не трогает медиатеку и место, где слушали до неё', () async {
      await music.play(trackID: own.id, playlistID: allMusicID);
      await until(() => music.state.playing);
      await music.seek(42);
      await music.wave.start();
      await until(() => music.state.playing);
      expect(library().playingID, waveMusicID);
      expect(library().tracks, [own]);
      expect(library().tracksIn(waveMusicID), hasLength(10));
      expect(music.playbackPoint, isNull);
      final first = current().id;
      await music.next();
      expect(current().id, isNot(first));
      await music.previous();
      expect(current().id, first);

      await music.close();
      await open();
      expect(library().playingID, allMusicID);
      expect(library().trackID, own.id);
      expect(library().position, 42);
      expect(library().wave, isEmpty);
    });

    test('Перемешивание не меняет порядок волны', () async {
      await music.configure(shuffle: true);
      await music.wave.start();
      expect(music.playbackQueue, library().wave.map((t) => t.id).toList());
    });

    test('Очередь продолжается сама', () async {
      await music.wave.start();
      for (var i = 0; i < 6; i++) {
        await music.next();
      }
      await until(() => library().wave.length > 10);
      expect(library().wave.map((t) => t.id).toSet(), hasLength(20));
    });

    test('Лайк добавляет песню, скачивание не прерывает волну', () async {
      await music.wave.start();
      await until(() => music.state.playing);
      final liked = current();
      await music.wave.like(liked);
      expect(library().tracks.map((t) => t.id), [liked.id, own.id]);
      expect(library().playingID, waveMusicID);
      await music.downloadOnline(liked);
      expect(library().playingID, waveMusicID);
      expect(current().online, isFalse);
      expect(library().wave.first.id, current().id);
      await music.next();
      expect(library().playingID, waveMusicID);
      expect(library().queued(library().trackID)!.online, isTrue);
    });

    test('Своя песня играет в волне, удалённая уходит из очереди', () async {
      final radio = [
        song('1'),
        song('2'),
        song('Своя', artist: 'Я'),
        song('3'),
      ];
      music.wave.radio = (_) async => radio;
      await music.wave.start();
      expect(library().wave.map((t) => t.title), ['1', '2', 'Своя', '3']);
      await music.next();
      await music.next();
      expect(current().id, own.id);
      await music.next();
      expect(library().tracks, [own]);
      await music.removeTracks({own.id});
      expect(library().wave.map((t) => t.title), ['1', '2', '3']);
      expect(library().playingID, waveMusicID);
    });

    test('Пропущенная песня не возвращается и после перезапуска', () async {
      await music.wave.start();
      final skipped = current();
      await music.next();
      await music.close();
      await open();
      music.wave.radio = (_) async => [skipped, song('новая')];
      await music.wave.start();
      expect(library().wave.map((t) => t.title), ['новая']);
    });

    test('Прослушанное запоминается, обмен не обрывает волну', () async {
      await music.wave.start();
      await until(() => music.state.playing);
      final heard = current();
      audio.position.add(const Duration(seconds: 35));
      await until(() => music.state.position == 35);
      final merged = repository.versions.materialize(repository.library);
      expect(merged.playingID, waveMusicID);
      expect(merged.trackID, heard.id);
      music.wave.radio = (_) async => [heard, song('новая')];
      await music.wave.start();
      expect(library().wave.map((t) => t.title), ['новая']);
    });

    test('Дождавшись продолжения, волна пропускает ненайденное', () async {
      music.wave.radio = (_) async => [song('1')];
      final more = Completer<List<MusicTrack>>();
      await music.wave.start();
      await until(() => music.state.playing);
      music.wave.radio = (_) => more.future;
      final load = repository.online.loader!;
      repository.online.loader = (track, target, worker) => track.title == 'нет'
          ? throw OnlineUnavailable('записи нет')
          : load(track, target, worker);
      await until(() => !music.wave.extending);
      await music.next();
      more.complete([song('нет'), song('есть')]);
      await until(() => current().title == 'есть' && music.state.playing);
    });

    test('Запоздалое продолжение прежней волны не попадает в новую', () async {
      music.wave.radio = (_) async => [song('1')];
      await music.wave.start();
      final stale = Completer<List<MusicTrack>>();
      music.wave.radio = (_) => stale.future;
      await until(() => music.state.playing);
      await until(() => music.wave.extending);
      await music.play(trackID: own.id, playlistID: allMusicID);
      final more = Completer<List<MusicTrack>>();
      var asks = 0;
      music.wave.radio = (_) =>
          asks++ == 0 ? Future.value([song('new')]) : more.future;
      await music.wave.start();
      stale.complete([song('stale')]);
      await until(() => music.state.playing && asks > 1);
      expect(library().wave.map((t) => t.title), ['new']);
      // Старый ответ не мешает новой волне продолжаться.
      expect(music.wave.extending, isTrue);
      more.complete([song('next')]);
      await until(() => !music.wave.extending);
      expect(library().wave.map((t) => t.title), ['new', 'next']);
    });

    test('Испорченная память волны не мешает её включить', () async {
      await music.close();
      for (final broken in <Map<String, Object>>[
        {
          'played': [null],
          'heard': <String>[],
          'hidden': <String>[],
          'skips': <String, int>{},
        },
        {
          'played': <String>[],
          'heard': <String>[],
          'hidden': <String>[],
          'skips': {'x': 'y'},
        },
      ]) {
        await File(p.join(root.path, 'Wave.json'))
            .writeAsString(jsonEncode(broken));
        await open();
        await music.wave.start();
        expect(music.wave.error.value, isNull);
        expect(library().wave, isNotEmpty);
        await music.close();
      }
      await open();
    });

    test('«Далее» в конце волны на паузе не включает звук', () async {
      music.wave.radio = (_) async => [song('1')];
      await music.wave.start();
      await until(() => music.state.playing);
      await music.pause();
      final more = Completer<List<MusicTrack>>();
      music.wave.radio = (_) => more.future;
      await music.next();
      more.complete([song('2')]);
      await until(() => current().title == '2');
      await until(() => !music.wave.extending);
      expect(music.state.active, isFalse);
      expect(audio.playing, isFalse);
    });

    test('Второе «Далее» в ожидании продолжения музыку не глушит', () async {
      music.wave.radio = (_) async => [song('1')];
      await music.wave.start();
      await until(() => music.state.playing);
      final more = Completer<List<MusicTrack>>();
      music.wave.radio = (_) => more.future;
      await music.next();
      await music.next();
      more.complete([song('2')]);
      await until(() => current().title == '2' && music.state.playing);
    });

    test('Повтор плейлиста не возвращает волну к началу', () async {
      await music.configure(repeatMode: MusicRepeat.playlist);
      music.wave.radio = (_) async => [song('1'), song('2')];
      await music.wave.start();
      await until(() => music.state.playing);
      expect(music.playbackQueue, hasLength(2));
      await music.next();
      expect(music.playbackQueue, hasLength(1));
      await music.next();
      await until(() => !music.wave.extending);
      expect(current().title, '2');
    });

    test('Без сети видна причина, играющее не обрывается', () async {
      await music.play(trackID: own.id, playlistID: allMusicID);
      await until(() => music.state.playing);
      music.wave.radio = (_) async => throw const SocketException('нет сети');
      await music.wave.start();
      expect(music.wave.error.value?.$1, contains('нужен интернет'));
      expect(music.wave.loading.value, isFalse);
      expect(library().trackID, own.id);
      expect(music.state.playing, isTrue);
    });

    test('Медленное радио не задерживает волну', () async {
      await music.accept([
        for (var i = 0; i < 4; i++)
          MusicTrack.online(
            key: 'spotify:$i',
            title: 'Своя $i',
            artists: ['Я'],
            duration: 100,
          ),
      ], playlistID: allMusicID);
      final slow = Completer<List<MusicTrack>>();
      music.wave
        ..patience = const Duration(milliseconds: 20)
        ..radio = (_) =>
            asked++ < 2 ? Future.value([song('$asked')]) : slow.future;
      await music.wave.start();
      expect(library().wave, hasLength(2));
      slow.complete([song('поздняя')]);
    });

    test('Волна оживает, когда сеть вернулась на последней песне', () async {
      music.wave.radio = (_) async => [song('1'), song('2')];
      await music.wave.start();
      music.wave.radio = (_) async => throw const SocketException('нет сети');
      await music.next();
      await music.next();
      await until(() => !music.wave.loading.value && !music.wave.extending);
      expect(current().title, '2');
      music.wave.radio = (_) async => [song('3')];
      await music.next();
      await until(() => current().title == '3' && music.state.playing);
      expect(library().playingID, waveMusicID);
    });

    test('В режиме «Только скачанное» волна не ходит в сеть', () async {
      var asked = 0;
      music.wave.radio = (_) async {
        asked++;
        return [song('$asked')];
      };
      await music.wave.start();
      await until(() => !music.wave.loading.value && !music.wave.extending);
      await music.setOffline(true);
      final before = asked;
      await music.next();
      await music.next();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(asked, before);
    });

    test('Пауза во время подбора отменяет волну', () async {
      final answer = Completer<List<MusicTrack>>();
      music.wave.radio = (_) => answer.future;
      await music.play(trackID: own.id, playlistID: allMusicID);
      await until(() => music.state.playing);
      final starting = music.wave.start();
      await music.pause();
      answer.complete([song('новая')]);
      await starting;
      expect(library().playingID, allMusicID);
      expect(music.state.playing, isFalse);
    });

    test('Пустые ответы не считаются за готовые', () async {
      await music.accept([
        for (final title in ['Первая', 'Вторая'])
          MusicTrack.online(
            key: 'spotify:$title',
            title: title,
            artists: ['Я'],
            duration: 100,
          ),
      ], playlistID: allMusicID);
      expect(library().tracks, hasLength(3));
      music.wave
        ..patience = const Duration(milliseconds: 10)
        ..radio = (seed) => seed.id != own.id
            ? Future.value(const [])
            : Future.delayed(
                const Duration(milliseconds: 100),
                () => [song('новая')],
              );
      await music.wave.start();
      expect(library().wave.map((t) => t.title), ['новая']);
    });

    test('Выбранный во время подбора трек важнее волны', () async {
      final answer = Completer<List<MusicTrack>>();
      music.wave.radio = (_) => answer.future;
      final starting = music.wave.start();
      await music.play(trackID: own.id, playlistID: allMusicID);
      answer.complete([song('новая')]);
      await starting;
      expect(library().playingID, allMusicID);
    });
  });

  testWidgets('Кнопка включает волну, сердечко добавляет песню', (
    tester,
  ) async {
    late Directory root;
    late MusicCubit music;
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('walone-wave-');
      music = MusicCubit(
        MusicRepository(
          Directory(p.join(root.path, 'Music')),
          audioFactory: FakeAudio.new,
        ),
      );
      music.repository.online.loader = (_, target, _) =>
          target.writeAsString('100');
      music.wave.radio = (_) async => [song('новая')];
      await music.initialize();
      await music.accept([song('своя')], playlistID: allMusicID);
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: WaloneDesign.theme(Brightness.light),
        home: Scaffold(
          body: StreamBuilder<MusicState>(
            stream: music.stream,
            builder: (_, _) => Column(
              children: [
                BlocProvider.value(
                  value: music,
                  child: WaveCard(music: music),
                ),
                WaveLike(music: music, library: music.state.library),
              ],
            ),
          ),
        ),
      ),
    );
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 200 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(done(), isTrue);
    }

    await tester.tap(find.text('Моя волна'));
    await until(() => music.state.playing);
    await tester.pump();
    expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
    await tester.tap(find.byTooltip('Нравится: добавить в медиатеку'));
    await until(() => music.state.library.tracks.length == 2);
    await tester.pump();
    expect(find.byIcon(Icons.favorite), findsOneWidget);
    await tester.tap(find.text('Моя волна'));
    await until(() => !music.state.playing);
    // Записи начаты в тестовом времени: закрытие ждёт их вместе с кадрами.
    var closed = false;
    await tester.runAsync(() async {
      unawaited(music.close().then((_) => closed = true));
    });
    await until(() => closed);
    await tester.runAsync(() => root.delete(recursive: true));
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 30)));
}
