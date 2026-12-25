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
        'name': 'Песня $id',
        'artists': ['Автор'],
        'duration': 200,
      },
  ];
}

/// Отвечает так, как JSON.stringify на странице: undefined в ответ не попадает.
class VkPage extends VkLibrary {
  VkPage(super.directory, this.answer) : super(player: true);
  final Object? answer;
  @override
  Future<Object?> read(String expression) async => answer;
}

class FakeVkLibrary extends VkLibrary {
  FakeVkLibrary(super.directory) : super(player: true);
  final asked = <String>[];
  Object? failure;
  Uri? address = Uri.parse('https://example.com/a.mp3');

  @override
  Future<void> start({bool login = false}) async {}
  @override
  void stop() {}
  @override
  Future<List<Map<String, dynamic>>> library() async => [
    {'uri': 'vk:playlist:1_5_key', 'name': 'Закрытый'},
    {'uri': 'vk:playlist:1_6', 'name': 'Открытый'},
  ];
  @override
  Future<List<Map<String, dynamic>>> tracks(String uri) async {
    if (uri.contains('1_5')) throw ListUnavailable('нет доступа');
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
  Future<Uri?> audio(String id, Iterable<String> lists) async {
    asked.add('$id ${lists.join(' ')}');
    if (failure case final error?) throw error;
    return address;
  }
}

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
    expect(await importer.vkAudio!('1_11'), isNull, reason: 'Входа ещё нет');
    await vk.connect();
    expect(vk.state.error, isNull);
    expect(titles('online:vk:_all'), ['a', 'VK']);
    expect(library().tracks, hasLength(3));

    await vk.setEnabled('vk:playlist:1_5_key', true);
    await vk.setEnabled('vk:playlist:1_6', true);
    await vk.sync();
    expect(vk.state.error, isNull);
    expect(vk.state.status, contains('«Закрытый»'));
    expect(titles('online:vk:1_6'), ['a', 'VK']);
    expect(library().tracks, hasLength(3));

    // Запись ищется в тех списках, где она встречалась.
    expect(await importer.vkAudio!('1_11'), web.address);
    expect(web.asked.single, '1_11 vk:playlist:_all vk:playlist:1_6');
    expect(await importer.vkAudio!('9_9'), isNull);
    await vk.close();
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
    expect(tester.takeException(), isNull);
  });
}
