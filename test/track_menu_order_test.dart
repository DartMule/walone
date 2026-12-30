import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/music/data/music_repository.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/features/music/presentation/music_cubit.dart';
import 'package:walone/features/music/presentation/music_page.dart';

import 'media_fakes.dart';

void main() {
  testWidgets('Меню двигает свой трек, даже если порядок уже изменился', (
    tester,
  ) async {
    late Directory root;
    late MusicCubit music;
    late String list;
    final tracks = [
      for (final n in ['a', 'b', 'c', 'd'])
        MusicTrack.online(
          key: 'spotify:$n',
          title: n,
          artists: [n],
          duration: 10,
        ),
    ];
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('walone-order-');
      music = MusicCubit(
        MusicRepository(
          Directory('${root.path}/Music'),
          audioFactory: FakeAudio.new,
        ),
      )..setVisualizationVisible(false);
      await music.initialize();
      await music.savePlaylist('Список');
      list = music.repository.library.selectedID!;
      await music.accept(tracks, playlistID: list);
    });
    // Диск работает в настоящем времени, а меню — во времени теста.
    Future<void> settle(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      }
    }

    addTearDown(() async {
      var closed = false;
      unawaited(music.close().then((_) => closed = true));
      await settle(() => closed);
      expect(closed, isTrue);
      await tester.runAsync(() => root.delete(recursive: true));
    });
    await tester.pumpWidget(
      BlocProvider.value(
        value: music,
        child: MaterialApp(
          home: Scaffold(
            body: TrackMenuButton(
              track: tracks[2],
              playlist: music.repository.library.playlist(list)!,
              state: music.state,
              index: 2,
              reorderable: true,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(TrackMenuButton));
    await tester.pumpAndSettle();
    // Пока меню открыто, синхронизация поставила «d» первым: d a b c.
    await tester.runAsync(() => music.reorder(list, 3, 0));
    await tester.tap(find.text('Переместить выше'));
    List<String> order() => [
      for (final t in music.repository.library.tracksIn(list)) t.title,
    ];
    await settle(() => order().join() != 'dabc');
    expect(order(), ['d', 'a', 'c', 'b']);
  });
}
