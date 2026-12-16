import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/music/data/shared_audio.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/playback_session.dart';

import 'media_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Directory inbox;
  late PlaybackSession session;
  const id = '0eef2707-447a-4c12-9094-bc3446626c3e';
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('walone-share-');
    inbox = Directory('${root.path}/Incoming');
    messenger.setMockMethodCallHandler(SharedAudio.channel, (call) async {
      expect(call.method, 'directory');
      return inbox.path;
    });
    session = PlaybackSession(root, audio: FakeAudio.new);
    await session.initialize();
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(SharedAudio.channel, null);
    await session.close();
    await root.delete(recursive: true);
  });

  Future<File> stage(String folder, String value) async {
    final file = File('${inbox.path}/$folder/song.wav');
    await file.parent.create(recursive: true);
    return file.writeAsString(value);
  }

  test('Одинаковые имена, порядок, повтор и выбор плейлиста', () async {
    expect(await SharedAudio.pending(), isEmpty);
    final partial = await stage('.$id.partial/0', '40');
    await stage('$id/1', '20');
    await stage('$id/0', '10');
    await stage('$id/2', '10');
    final batch = (await SharedAudio.pending()).single;
    final music = session.music;
    expect(await music.importSharedAudio(batch.files, allMusicID), 2);
    await music.savePlaylist('Дорога');
    final list = music.state.library.playlists.single.id;
    expect(await music.importSharedAudio(batch.files, list), 0);
    expect(music.state.library.tracksIn(list).map((t) => t.duration), [10, 20]);
    expect(music.state.library.tracks.map((t) => t.title), ['song', 'song']);
    await batch.remove();
    expect(await SharedAudio.pending(), isEmpty);
    expect(await partial.exists(), isTrue);
  });

  test(
    'Ошибка оставляет подборку для повтора без частичного импорта',
    () async {
      await stage('$id/0', '10');
      final last = await stage('$id/1', '20');
      final batch = (await SharedAudio.pending()).single;
      await last.delete();
      final music = session.music;
      await expectLater(
        music.importSharedAudio(batch.files, allMusicID),
        throwsFormatException,
      );
      expect(music.state.library.tracks, isEmpty);
      expect(music.state.importing, isFalse);
      await stage('$id/1', '20');
      final retry = (await SharedAudio.pending()).single;
      expect(await music.importSharedAudio(retry.files, allMusicID), 2);
    },
  );
}
