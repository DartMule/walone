import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:walone/core/storage.dart';
import 'package:walone/features/music/data/music_repository.dart';
import 'package:walone/features/music/data/web_library.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/features/music/presentation/import_cubit.dart';
import 'package:walone/features/music/presentation/music_cubit.dart';
import 'package:walone/features/music/presentation/library_sync.dart';

import 'media_fakes.dart';

class FakeSpotify extends SpotifySession {
  FakeSpotify(super.directory);
  final content = <String, List<String>>{};
  final names = <String, String>{};
  Object? failure;
  int starts = 0, stops = 0;

  @override
  Future<void> start({bool login = false}) async {
    starts++;
    if (failure case final error?) throw error;
  }

  @override
  void stop() => stops++;
  @override
  Future<void> forget() async {}
  @override
  Future<List<Map<String, dynamic>>> library() async => [
    for (final uri in content.keys)
      if (uri != likedURI) {'uri': uri, 'name': uri.split(':').last},
  ];
  @override
  Future<List<Map<String, dynamic>>> tracks(String uri) async => [
    for (final id in content[uri]!)
      {
        'id': id,
        'name': names[id] ?? 'Песня $id',
        'artists': ['Автор'],
        'duration': 200,
      },
  ];
}

/// Окно плеера, где первый список закрыт, а запись лежит во втором.
class VkPlayerPage extends VkLibrary {
  VkPlayerPage(super.directory) : super(player: true);
  final listed = <String>[];
  Completer<void>? opening;
  int starts = 0;
  @override
  bool get isOpen => starts > 0;
  @override
  Future<void> start({bool login = false}) async {
    stop();
    starts++;
    await opening?.future;
  }

  @override
  Future<List<Map<String, dynamic>>> tracks(String uri) async {
    listed.add(uri);
    if (uri == 'закрыт') throw ListUnavailable('нет');
    return [];
  }

  @override
  Future<Object?> read(String expression, {void Function()? check}) async =>
      expression.contains('Boolean')
      ? listed.contains('открыт')
      : <String, dynamic>{'url': 'https://example.com/a.mp3'};
}

/// Отвечает так, как JSON.stringify на странице: undefined в ответ не попадает.
class VkPage extends VkLibrary {
  VkPage(super.directory, this.answer) : super(player: true);
  final Object? answer;
  @override
  Future<Object?> read(String expression, {void Function()? check}) async =>
      answer;
}

class FakeVkLibrary extends VkLibrary {
  FakeVkLibrary(super.directory) : super(player: true);
  final asked = <String>[];
  Completer<void>? gate;
  Object? failure;
  Uri? address = Uri.parse('https://example.com/a.mp3');
  int shuts = 0;

  /// «Моя музыка» каждого аккаунта; без него отдаются общие песни ниже.
  List<Map<String, dynamic>>? mine;

  /// VK не отдаёт «Мою музыку».
  bool closed = false;

  @override
  Future<void> start({bool login = false}) async {}
  @override
  void stop() {}
  @override
  void shut() => shuts++;
  @override
  Future<List<Map<String, dynamic>>> library() async => [
    {'uri': 'vk:playlist:1_5_key', 'name': 'Закрытый'},
    {'uri': 'vk:playlist:1_6', 'name': 'Открытый'},
  ];
  @override
  Future<List<Map<String, dynamic>>> tracks(String uri) async {
    if (uri.contains('1_5')) throw ListUnavailable('нет доступа');
    await gate?.future;
    if (closed && uri == likedURI) throw ListUnavailable('нет доступа');
    if (mine case final songs? when uri == likedURI) return songs;
    return [
      {
        'id': '1_10',
        'name': 'Песня a',
        'artist': 'Автор & Гость',
        'duration': 201,
      },
      {'id': '1_11', 'name': 'Только VK', 'artist': 'Автор', 'duration': 90},
    ];
  }

  @override
  Future<Uri?> audio(
    String id,
    Iterable<String> lists, {
    void Function()? check,
  }) async {
    asked.add('$id ${lists.join(' ')}');
    if (failure case final error?) throw error;
    return address;
  }
}

final _node = () {
  try {
    return Process.runSync('node', ['--version']).exitCode == 0;
  } on ProcessException {
    return false;
  }
}();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const liked = 'spotify:collection:tracks';
  late Directory root;
  late MusicCubit music;
  late ImportCubit importer;
  late FakeSpotify spotify;
  late SpotifySync sync;

  SpotifySync create() => SpotifySync(
    importer,
    spotify,
    JsonStore(File(p.join(root.path, 'spotify.json'))),
  );
  MusicLibrary library() => music.repository.library;
  List<String> titles(String id) => [
    for (final track in library().tracksIn(id)) track.title.split(' ').last,
  ];

  setUp(() async {
    root = await Directory.systemTemp.createTemp('walone-spotify-');
    music = MusicCubit(MusicRepository(Directory(p.join(root.path, 'Music'))));
    await music.initialize();
    importer = ImportCubit(music, FakeVkSession(root));
    spotify = FakeSpotify(root)..content[liked] = ['b', 'a'];
    sync = create();
    await sync.initialize();
  });
  tearDown(() async {
    await sync.close();
    await importer.close();
    await music.close();
    await root.delete(recursive: true);
  });

  test('Новые лайки встают сверху, удалённое не возвращается', () async {
    expect(spotify.starts, 0, reason: 'До входа Spotify не открывается');
    await sync.connect();
    expect(sync.state.error, isNull);
    final id = library().playlists.single.id;
    expect(titles(id), ['b', 'a']);
    expect(library().selectedID, allMusicID, reason: 'Список не переключается');
    expect(spotify.stops, greaterThan(0));

    // «a» удалён в Walone, «b» — в Spotify, «c» добавлен в Spotify.
    await music.removeTracks({
      library().tracks.firstWhere((t) => t.title == 'Песня a').id,
    });
    spotify.content[liked] = ['c', 'a'];
    await sync.sync();
    expect(titles(id), ['c', 'b']);
  });

  group('Разные темы не сливаются в разных обновлениях', () {
    const other = 'spotify:playlist:other';
    List<String> names() => [for (final t in library().tracks) t.title]..sort();
    setUp(() {
      spotify.names.addAll({
        'a': 'Theme',
        'b': 'Theme (from A)',
        'c': 'Theme (from B)',
        'd': 'Theme (from A)',
      });
    });
    Future<void> restart() async {
      await sync.close();
      await music.repository.copies.load({
        for (final track in library().tracks) track.id,
      });
      sync = create();
      await sync.initialize();
    }

    test('в том же плейлисте', () async {
      spotify.content[liked] = ['a', 'b'];
      await sync.connect();
      expect(names(), ['Theme']);
      spotify.content[liked] = ['a', 'b', 'c'];
      await sync.sync();
      expect(names(), ['Theme', 'Theme (from B)']);
      expect(await music.findDuplicates(), isEmpty);
    });

    test('в разных плейлистах одного CSV', () async {
      final csv = File(p.join(root.path, 'list.csv'));
      String row(String id, String name, String list) =>
          'spotify:track:${id * 22},$name,Автор,200000,$list\n';
      await csv.writeAsString(
        'Track URI,Track Name,Artist Name(s),Track Duration (ms),Playlist\n'
        '${row('a', 'Theme', 'Первый')}${row('b', 'Theme (from A)', 'Первый')}'
        '${row('c', 'Theme (from B)', 'Второй')}',
      );
      await importer.importTrackList(csv.path);
      expect(importer.state.error, isNull);
      expect(names(), ['Theme', 'Theme (from B)']);
      expect(await music.findDuplicates(), isEmpty);
    });

    test('в другом плейлисте после перезапуска', () async {
      spotify.content[liked] = ['a', 'b'];
      await sync.connect();
      await restart();
      // «from A» из сервиса уже пропала, но с «Theme» она слита.
      spotify.content
        ..[liked] = ['a']
        ..[other] = ['c'];
      await sync.sync();
      await sync.setEnabled(other, true);
      await sync.sync();
      expect(names(), ['Theme', 'Theme (from B)']);
      // Настоящая копия по-прежнему узнаётся.
      spotify.content[liked] = ['a', 'd'];
      await sync.sync();
      expect(sync.state.error, isNull);
      expect(names(), ['Theme', 'Theme (from B)']);
    });

    test('медиатека прежней версии без памяти о копиях', () async {
      spotify.content[liked] = ['a', 'b'];
      await sync.connect();
      await music.repository.copies.load({});
      spotify.content[liked] = ['a', 'b', 'c'];
      await sync.sync();
      expect(names(), ['Theme', 'Theme (from B)']);
    });

    test('после ручного объединения', () async {
      // Раньше обе песни были отдельными треками.
      await music.accept([
        for (final (id, title) in [('b', 'Theme (from A)'), ('a', 'Theme')])
          MusicTrack.online(
            key: 'spotify:$id',
            title: title,
            artists: ['Автор'],
            duration: 200,
          ),
      ]);
      spotify.content[liked] = ['a', 'b'];
      await sync.connect();
      expect(names(), ['Theme', 'Theme (from A)']);
      await music.mergeDuplicates(await music.findDuplicates());
      expect(names(), ['Theme']);
      spotify.content[liked] = ['c'];
      await sync.sync();
      expect(names(), ['Theme', 'Theme (from B)']);
    });
  });

  test('Плейлист из CSV дополняется, а удалённый не создаётся снова', () async {
    final csv = File(p.join(root.path, 'list.csv'));
    await csv.writeAsString(
      'Track URI,Track Name,Artist Name(s),Track Duration (ms),Playlist\n'
      'spotify:track:${'a' * 22},Песня a,Автор,200000,Любимые треки\n',
    );
    await importer.importTrackList(csv.path);
    final id = library().playlists.single.id;
    spotify.content[liked] = ['b' * 22, 'a' * 22];
    await sync.connect();
    expect(library().playlists.single.id, id);
    expect(library().tracks, hasLength(2));

    await music.deletePlaylist(id);
    await sync.sync();
    expect(library().playlists, isEmpty);
    expect(sync.state.lists.single.enabled, isFalse);
  });

  test('Плейлист из CSV с ID прежнего вида не дублируется', () async {
    final id = 'online:csv:${Uri.encodeComponent('Любимые треки')}';
    await music.accept(
      [
        MusicTrack.online(
          key: 'spotify:a',
          title: 'Песня a',
          artists: ['Автор'],
          duration: 200,
        ),
      ],
      importPlaylistID: id,
      newPlaylistName: 'Любимые треки',
    );
    await sync.connect();
    expect(library().playlists.single.id, id);
    expect(titles(id), ['b', 'a']);
  });

  test(
    'Обновляются только отмеченные, отметки переживают перезапуск',
    () async {
      spotify.content['spotify:playlist:sad'] = ['x'];
      await sync.connect();
      expect(library().playlists, hasLength(1));
      await sync.setEnabled('spotify:playlist:sad', true);
      await sync.close();
      sync = create();
      await sync.initialize();
      expect(sync.state.connected, isTrue);
      expect(sync.state.busy, isFalse, reason: 'Проверяли только что');
      await sync.sync();
      expect(titles('online:sad'), ['x']);
    },
  );

  test('Потерянный вход выключает обновление и не трогает медиатеку', () async {
    await sync.connect();
    spotify.failure = const LoginRequired('Spotify');
    await sync.sync();
    expect(sync.state.connected, isFalse);
    expect(sync.state.error, contains('Войдите снова'));
    expect(library().tracks, hasLength(2));
  });

  test('Удалённое не возвращается после пропажи из сервиса', () async {
    const sad = 'spotify:playlist:sad';
    spotify.content[sad] = ['x', 'y'];
    await sync.connect();
    await sync.setEnabled(sad, true);
    await sync.sync();
    await music.removeTracks({
      for (final t in library().tracks)
        if (t.title == 'Песня a' || t.title == 'Песня x') t.id,
    });
    // Сервис на один раз не показал трек и целый плейлист.
    spotify.content[liked] = ['b'];
    spotify.content.remove(sad);
    await sync.sync();
    expect(sync.state.lists.last.enabled, isTrue);
    spotify.content[liked] = ['b', 'a'];
    spotify.content[sad] = ['x', 'y'];
    await sync.sync();
    expect(titles('online:tracks'), ['b']);
    expect(titles('online:sad'), ['y']);
  });

  test('Удаление треков сервиса сохраняет вход и чужие песни', () async {
    const road = 'spotify:playlist:road';
    spotify.content[road] = ['a', 'c'];
    await sync.connect();
    await sync.setEnabled(road, true);
    await sync.sync();
    // Своя песня лежит в плейлисте Spotify, песня Spotify — в своём.
    await music.accept([
      MusicTrack.online(
        key: 'vk:1_1',
        title: 'Своя',
        artists: ['Я'],
        duration: 10,
      ),
    ], playlistID: library().playlists.first.id);
    await music.savePlaylist('Мой');
    final mine = library().playlists.last.id;
    await music.addToPlaylist({sync.tracks.first}, mine);

    // Во время импорта ничего не теряется.
    music.setImporting(true);
    await sync.removeAll();
    expect(sync.state.error, contains('импорта'));
    expect(sync.tracks, hasLength(3));
    music.setImporting(false);

    await sync.removeAll();
    expect(sync.state.error, isNull);
    expect(sync.state.connected, isTrue);
    expect(library().tracks.single.title, 'Своя');
    expect(library().playlists.single.id, mine);
    expect(library().playlists.single.trackIDs, isEmpty);

    // Обновление ничего не возвращает и после перезапуска.
    await sync.close();
    sync = create();
    await sync.initialize();
    await sync.sync();
    expect(sync.tracks, isEmpty);
    // Отмеченный снова плейлист приходит целиком.
    await sync.setEnabled(liked, true);
    await sync.sync();
    expect(sync.tracks, hasLength(2));
  });

  test('Удалённый плейлист возвращается, если отметить его снова', () async {
    await sync.connect();
    await music.deletePlaylist('online:tracks');
    await sync.setEnabled(liked, false);
    await sync.setEnabled(liked, true);
    await sync.sync();
    expect(titles('online:tracks'), ['b', 'a']);
  });

  test('Обновления двух сервисов ждут друг друга, песни не двоятся', () async {
    final web = FakeVkLibrary(root);
    final vk = VkSync(
      importer,
      web,
      JsonStore(File(p.join(root.path, 'vk.json'))),
      web,
    );
    await vk.initialize();
    await Future.wait([vk.connect(), sync.connect()]);
    expect([vk.state.error, sync.state.error], [null, null]);
    expect(library().tracks.map((t) => t.title).toList()..sort(), [
      'Песня a',
      'Песня b',
      'Только VK',
    ]);
    await vk.close();
  });

  test('Часть имени исполнителя не считается совпадением', () async {
    await music.accept([
      MusicTrack.online(
        key: 'spotify:s',
        title: 'Только VK',
        artists: ['Авто'],
        duration: 90,
      ),
    ], playlistID: allMusicID);
    final web = FakeVkLibrary(root);
    final vk = VkSync(
      importer,
      web,
      JsonStore(File(p.join(root.path, 'vk.json'))),
      web,
    );
    await vk.initialize();
    await vk.connect();
    expect(library().tracks.where((t) => t.title == 'Только VK'), hasLength(2));
    await vk.close();
  });

  test('Плеер VK обходит закрытый список и закрывает окно', () async {
    final page = VkPlayerPage(root);
    Timer? idle;
    final found = await runZoned(
      () => page.audio('1_2', ['закрыт', 'открыт']),
      zoneSpecification: ZoneSpecification(
        createTimer: (_, parent, zone, duration, action) {
          final timer = parent.createTimer(zone, duration, action);
          if (duration.inMinutes == 5) idle = timer;
          return timer;
        },
      ),
    );
    expect(found, isNotNull);
    expect(idle?.isActive, isTrue, reason: 'Окно закроется само');
    page.shut();
    expect(idle?.isActive, isFalse);
  });

  test('Отменённые и закрытые запросы плеера VK не открывают окно', () async {
    final page = VkPlayerPage(root)..opening = Completer();
    final first = page.audio('1_2', ['открыт']);
    final skipped = page.audio('1_3', [
      'открыт',
    ], check: () => throw StateError('отменено'));
    unawaited(expectLater(skipped, throwsStateError));
    final late = page.audio('1_4', ['открыт']);
    await Future<void>.delayed(Duration.zero);
    page.shut();
    page.opening!.complete();
    expect(await first, isNull);
    expect(await late, isNull);
    expect(page.starts, 1);
  });

  test('Запоздалый ответ страницы не попадает в следующий запрос', () async {
    String later(String value, int ms) =>
        "new Promise(done => setTimeout(() => done('$value'), $ms))";
    final script =
        '''
globalThis.window = globalThis;
const poll = () => eval(${jsonEncode(WebLibrary.poll)});
${WebLibrary.request(later('A', 60))}
setTimeout(() => {
  ${WebLibrary.request(later('B', 120))}
  setTimeout(() => console.log(poll()), 60);
  setTimeout(() => console.log(poll()), 200);
}, 10);
''';
    final result = await Process.run('node', ['-e', script]);
    expect(result.stderr, isEmpty);
    expect((result.stdout as String).trim().split('\n'), [
      'null',
      '{"value":"B"}',
    ]);
  }, skip: _node ? false : 'Нужен Node.js');

  test('VK: успешный ответ страницы без reason читается', () async {
    const uri = 'vk:playlist:_all';
    const track = {'id': '1_2', 'name': 'Песня', 'artist': 'А', 'duration': 9};
    expect(
      await VkPage(root, <String, dynamic>{
        'tracks': [
          track,
          {...track, 'id': 'плохой'},
        ],
      }).tracks(uri),
      [track],
    );
    await expectLater(
      VkPage(root, <String, dynamic>{
        'reason': 'access',
        'tracks': <dynamic>[],
      }).tracks(uri),
      throwsA(isA<ListUnavailable>()),
    );
  });

  test('VK: общая песня не двоится, закрытый список не мешает', () async {
    await sync.connect();
    final web = FakeVkLibrary(root);
    final vk = VkSync(
      importer,
      web,
      JsonStore(File(p.join(root.path, 'vk.json'))),
      web,
    );
    await vk.initialize();
    expect(
      await importer.vkAudio!('1_11', () {}),
      isNull,
      reason: 'Входа ещё нет',
    );
    await vk.connect();
    expect(vk.state.error, isNull);
    expect(titles('vk:playlist:_all'), ['a', 'VK']);
    expect(library().tracks, hasLength(3));

    await vk.setEnabled('vk:playlist:1_5_key', true);
    await vk.setEnabled('vk:playlist:1_6', true);
    await vk.sync();
    expect(vk.state.error, isNull);
    expect(vk.state.status, contains('«Закрытый»'));
    expect(titles('vk:playlist:1_6'), ['a', 'VK']);
    expect(library().tracks, hasLength(3));

    // Запись ищется в тех списках, где она встречалась.
    expect(await importer.vkAudio!('1_11', () {}), web.address);
    expect(web.asked.single, '1_11 vk:playlist:_all vk:playlist:1_6');
    expect(await importer.vkAudio!('9_9', () {}), isNull);
    await vk.close();
  });

  group('Spotify и VK вместе', () {
    late FakeVkLibrary web;
    late VkSync vk;
    setUp(() async {
      web = FakeVkLibrary(root);
      vk = VkSync(
        importer,
        web,
        JsonStore(File(p.join(root.path, 'vk.json'))),
        web,
      );
      await vk.initialize();
    });
    tearDown(() => vk.close());
    String all() =>
        vk.state.lists.firstWhere((l) => l.uri == web.likedURI).playlistID!;

    test('общая песня переживает удаление любого из сервисов', () async {
      await sync.connect();
      await vk.connect();
      expect(titles(all()), ['a', 'VK']);
      await music.savePlaylist('Мой');
      final mine = library().playlists.last.id;
      await music.addToPlaylist({
        library().tracks.firstWhere((t) => t.title == 'Песня a').id,
      }, mine);

      expect(sync.tracks, hasLength(1), reason: 'Общую песню держит VK');
      await sync.removeAll();
      expect(sync.state.error, isNull);
      expect(titles(all()), ['a', 'VK']);
      expect(titles(mine), ['a']);
      await vk.sync();
      expect(titles(all()), ['a', 'VK']);
      expect(library().tracks, hasLength(2));

      // Теперь песня принадлежит VK: Spotify её узнаёт, а потом сохраняет.
      await sync.setEnabled(liked, true);
      await sync.sync();
      expect(library().tracks, hasLength(3));
      await vk.removeAll();
      expect(vk.state.error, isNull);
      expect(titles('online:tracks'), ['b', 'a']);
      expect(titles(mine), ['a']);
      expect(library().tracks, hasLength(2));
      await sync.removeAll();
      expect(library().tracks, isEmpty);
    });

    test('после удаления VK его копия помнит, с чем слита', () async {
      web.mine = [
        {'id': '1_1', 'name': 'Theme', 'artist': 'Автор', 'duration': 200},
      ];
      await vk.connect();
      spotify
        ..names.addAll({'b': 'Theme (from A)', 'c': 'Theme (from B)'})
        ..content[liked] = ['b'];
      await sync.connect();
      expect(
        library().tracks.where((t) => t.title.startsWith('Theme')),
        hasLength(1),
      );
      await vk.removeAll();
      spotify.content[liked] = ['b', 'c'];
      await sync.sync();
      expect(sync.state.error, isNull);
      expect(library().tracks.map((t) => t.title).toSet(), {
        'Theme',
        'Theme (from B)',
      });
      expect(await music.findDuplicates(), isEmpty);
    });

    test('после объединения дублей удаление VK не трогает Spotify', () async {
      await sync.connect();
      final song = library().tracks.firstWhere((t) => t.title == 'Песня a');
      await music.accept([
        MusicTrack.online(
          key: 'vk:9_9',
          title: 'Песня a [NR]',
          artists: song.artists,
          duration: song.duration,
        ),
      ], playlistID: allMusicID);
      final before = titles('online:tracks');
      final pairs = await music.findDuplicates();
      expect(pairs.single.drop.id, song.id);
      await music.mergeDuplicates(pairs);
      expect(music.state.error, isNull);
      expect(vk.tracks, isEmpty, reason: 'Песню держит Spotify');
      await vk.removeAll();
      expect(titles('online:tracks'), before);
    });

    test('у каждого аккаунта VK своя «Моя музыка»', () async {
      Map<String, dynamic> song(String id, String name) => {
        'id': id,
        'name': 'Песня $name',
        'artist': 'Автор',
        'duration': 100,
      };
      Future<void> account(String owner, List<Map<String, dynamic>> songs) {
        web
          ..owner = owner
          ..mine = songs;
        return vk.connect();
      }

      final first = [song('1_1', 'x'), song('1_2', 'y')];
      await account('1', first);
      await music.removeTracks({
        library().tracks.firstWhere((t) => t.title == 'Песня x').id,
      });
      await vk.signOut();
      await account('2', [song('2_1', 'z')]);
      expect(vk.state.error, isNull);
      expect(titles('vk:playlist:1_all'), ['y']);
      expect(titles('vk:playlist:2_all'), ['z']);
      expect(all(), 'vk:playlist:2_all');
      expect(vk.playlists, {'vk:playlist:1_all', 'vk:playlist:2_all'});

      // Первый вернулся: его удалённая песня остаётся удалённой.
      await vk.signOut();
      await account('1', [song('1_3', 'w'), ...first]);
      expect(all(), 'vk:playlist:1_all');
      expect(titles('vk:playlist:1_all'), ['w', 'y']);
      expect(titles('vk:playlist:2_all'), ['z']);

      await vk.removeAll();
      expect(library().tracks, isEmpty);
      expect(library().playlists, isEmpty);
    });

    test(
      'удаление и пустой аккаунт VK не задевают другого владельца',
      () async {
        Map<String, dynamic> song(String id, String name) => {
          'id': id,
          'name': 'Песня $name',
          'artist': 'Автор',
          'duration': 100,
        };
        Future<void> account(String owner, List<Map<String, dynamic>> songs) {
          web
            ..owner = owner
            ..mine = songs;
          return vk.connect();
        }

        final first = [song('1_1', 'x'), song('1_2', 'y')];
        await account('1', first);
        await music.removeTracks({
          library().tracks.firstWhere((t) => t.title == 'Песня x').id,
        }, playlistID: 'vk:playlist:1_all');
        expect(library().tracks, hasLength(2));
        // Во втором аккаунте пусто: история первого всё равно его дождётся.
        await vk.signOut();
        await account('2', []);
        await vk.signOut();
        await account('1', first);
        expect(titles('vk:playlist:1_all'), ['y']);

        // Первый удалил свою «Мою музыку», второго это не касается.
        await music.deletePlaylist('vk:playlist:1_all');
        await vk.signOut();
        await account('2', [song('2_1', 'z')]);
        expect(titles('vk:playlist:2_all'), ['z']);
        expect(
          vk.state.lists.firstWhere((l) => l.uri == web.likedURI).enabled,
          isTrue,
        );
        await vk.signOut();
        await account('1', first);
        expect(library().playlist('vk:playlist:1_all'), isNull);
        expect(titles('vk:playlist:2_all'), ['z']);
      },
    );

    test('отключённый список одного аккаунта VK не отключает другой', () async {
      Map<String, dynamic> song(String id, String name) => {
        'id': id,
        'name': 'Песня $name',
        'artist': 'Автор',
        'duration': 100,
      };
      Future<void> account(String owner, List<Map<String, dynamic>> songs) {
        web
          ..owner = owner
          ..mine = songs;
        return vk.connect();
      }

      bool enabled() =>
          vk.state.lists.firstWhere((l) => l.uri == web.likedURI).enabled;
      final first = [song('1_1', 'x')], second = [song('2_1', 'z')];
      await account('1', first);
      await music.deletePlaylist('vk:playlist:1_all');
      // Обновление по таймеру успевает раньше выхода из аккаунта.
      await vk.sync();
      expect(enabled(), isFalse);
      await vk.signOut();
      await account('2', second);
      expect(titles('vk:playlist:2_all'), ['z']);
      expect(enabled(), isTrue);

      // Второе обновление не забывает, что первый свой список удалил.
      await vk.sync();
      await vk.signOut();
      await account('1', first);
      expect(library().playlist('vk:playlist:1_all'), isNull);
      expect(enabled(), isFalse);
      await vk.signOut();
      await account('2', second);
      expect(enabled(), isTrue);

      // Снятая вручную отметка тоже своя у каждого аккаунта.
      await vk.setEnabled(web.likedURI, false);
      await vk.signOut();
      await account('3', [song('3_1', 'w')]);
      expect(titles('vk:playlist:3_all'), ['w']);
      await vk.signOut();
      await account('2', second);
      expect(enabled(), isFalse);

      await vk.removeAll();
      await vk.signOut();
      await account('4', [song('4_1', 'v')]);
      expect(titles('vk:playlist:4_all'), ['v']);
    });

    test('владелец VK известен, даже если его музыку не отдали', () async {
      web
        ..owner = '1'
        ..closed = true;
      await vk.connect();
      await vk.setEnabled(web.likedURI, false);
      await vk.signOut();
      await vk.close();
      vk = VkSync(
        importer,
        web,
        JsonStore(File(p.join(root.path, 'vk.json'))),
        web,
      );
      await vk.initialize();
      web
        ..owner = '2'
        ..closed = false
        ..mine = [
          {'id': '2_1', 'name': 'Песня z', 'artist': 'Автор', 'duration': 100},
        ];
      await vk.connect();
      expect(titles('vk:playlist:2_all'), ['z']);
      expect(
        vk.state.lists.firstWhere((l) => l.uri == web.likedURI).enabled,
        isTrue,
      );
    });

    test('замена записи не отбирает песню у VK', () async {
      await sync.connect();
      await vk.connect();
      expect(titles(all()), ['a', 'VK']);
      final old = library().tracks.firstWhere((t) => t.title == 'Песня b');
      final found = library().tracks.firstWhere((t) => t.title == 'Только VK');
      expect(await music.replaceOnline(old.id, found), isTrue);
      expect(titles(all()), ['a', 'VK']);
      await sync.removeAll();
      await vk.sync();
      expect(titles(all()), ['a', 'VK']);
    });

    testWidgets('во время удаления нет кнопки «Отменить»', (tester) async {
      await tester.runAsync(sync.connect);
      await tester.pumpWidget(
        MaterialApp(
          home: BlocProvider.value(
            value: sync,
            child: const SingleChildScrollView(
              child: LibrarySyncSettings<SpotifySync>(),
            ),
          ),
        ),
      );
      final steps = <LibrarySyncState>[];
      final watch = sync.stream.listen(steps.add);
      await tester.runAsync(sync.removeAll);
      await tester.runAsync(watch.cancel);
      final step = steps.firstWhere((state) => state.busy);
      expect(sync.state.busy, isFalse);
      sync.emit(step);
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('Удаляем треки'), findsOneWidget);
      expect(find.text('Отменить'), findsNothing);
      sync.emit(const LibrarySyncState(busy: true));
      await tester.pump();
      await tester.pump();
      expect(find.text('Отменить'), findsOneWidget);
      expect(library().tracks, isEmpty);
    });

    test('связь сервисов сохраняется после перезапуска', () async {
      await sync.connect();
      await vk.connect();
      await vk.close();
      vk = VkSync(
        importer,
        web,
        JsonStore(File(p.join(root.path, 'vk.json'))),
        web,
      );
      await vk.initialize();
      await sync.removeAll();
      expect(titles(all()), ['a', 'VK']);
    });

    test('импорт по ссылке и синхронизация дают один плейлист', () async {
      web.owner = '1';
      await music.accept(
        [
          MusicTrack.online(
            key: 'vk:1_2',
            title: 'Прежний',
            artists: ['Автор'],
            duration: 10,
          ),
        ],
        importPlaylistID: 'vk:playlist:1_all',
        newPlaylistName: 'Моя музыка VK',
      );
      await vk.connect();
      expect(vk.state.error, isNull);
      expect(library().playlists.single.id, 'vk:playlist:1_all');
    });

    test('выход в окне импорта останавливает синхронизацию', () async {
      await vk.connect();
      await importer.forget();
      expect(importer.state.status, 'Вход VK удалён');
      expect((importer.vk as FakeVkSession).forgets, 1);
      expect(vk.state.connected, isFalse);
      expect(web.shuts, greaterThan(0));
      final saved = await JsonStore(File(p.join(root.path, 'vk.json'))).read();
      expect(saved!['connected'], isFalse);
    });

    test('выход во время обновления прерывает его', () async {
      web.gate = Completer();
      final task = vk.connect();
      while (!vk.state.status.contains('Проверяем')) {
        await Future<void>.delayed(Duration.zero);
      }
      final forgotten = importer.forget();
      web.gate!.complete();
      await Future.wait([task, forgotten]);
      expect(vk.state.connected, isFalse);
      expect(vk.state.busy, isFalse);
      expect(library().tracks, isEmpty);
    });
  });

  test('Удалённое из медиатеки не приходит через другой список', () async {
    const other = 'spotify:playlist:other';
    spotify.content[other] = ['c'];
    await sync.connect();
    await sync.setEnabled(other, true);
    await sync.sync();
    MusicTrack track(String title) =>
        library().tracks.firstWhere((t) => t.title == 'Песня $title');
    await music.removeTracks({track('a').id});
    // «b» убрана только из одного плейлиста.
    await music.removeTracks({track('b').id}, playlistID: 'online:tracks');
    spotify.content[other] = ['c', 'a', 'b'];
    await sync.sync();
    expect(titles('online:other'), ['c', 'b']);
    expect(titles('online:tracks'), isEmpty);
    await sync.sync();
    expect(titles('online:other'), ['c', 'b']);
  });

  test('Отмена во время импорта ничего не добавляет', () async {
    final watch = importer.stream.listen((state) {
      if (state.status.contains('Обновляем плейлисты')) sync.cancel();
    });
    await sync.connect();
    await watch.cancel();
    expect(sync.state.status, 'Отменено');
    expect(sync.state.error, isNull);
    expect(importer.state.error, isNull);
    expect(library().tracks, isEmpty);
    expect(sync.state.lists.single.seen, isEmpty);
    await sync.sync();
    expect(titles('online:tracks'), ['b', 'a']);
  });

  testWidgets('Карточка настроек показывает плейлисты после входа', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: BlocProvider.value(
          value: sync,
          child: const SingleChildScrollView(
            child: LibrarySyncSettings<SpotifySync>(),
          ),
        ),
      ),
    );
    expect(find.text('Войти в Spotify…'), findsOneWidget);
    await tester.runAsync(sync.connect);
    await tester.pump();
    expect(find.text('Любимые треки'), findsOneWidget);
    expect(find.text('Обновить'), findsOneWidget);
    await tester.tap(find.text('Удалить треки Spotify…'));
    await tester.pumpAndSettle();
    expect(find.textContaining('уйдёт 2 трека'), findsOneWidget);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(sync.tracks, hasLength(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('В английском интерфейсе сообщения не на русском', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BlocProvider.value(
            value: sync,
            child: const SingleChildScrollView(
              child: LibrarySyncSettings<SpotifySync>(russian: false),
            ),
          ),
        ),
      ),
    );
    void noRussian() => expect(
      find.byWidgetPredicate(
        (w) =>
            w is Text && RegExp('[А-Яа-я]').hasMatch(w.data ?? '') ||
            w is SelectableText && RegExp('[А-Яа-я]').hasMatch(w.data ?? ''),
      ),
      findsNothing,
    );
    await tester.runAsync(sync.connect);
    await tester.pump();
    expect(find.text('Tracks added: 2.'), findsOneWidget);
    noRussian();
    spotify.failure = StateError(
      'Spotify решил, что телефон в стране, где он не работает. '
      'Проверьте, что VPN пропускает через себя Walone, или смените сервер.',
    );
    await tester.runAsync(sync.sync);
    await tester.pump();
    expect(find.textContaining('VPN covers Walone'), findsOneWidget);
    noRussian();
    spotify.failure = StateError('Новая ошибка без перевода');
    await tester.runAsync(sync.sync);
    await tester.pump();
    expect(find.textContaining('Something went wrong'), findsOneWidget);
    noRussian();
  });
}
