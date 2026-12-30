import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/core/desktop_frame.dart';
import 'package:walone/core/storage.dart';
import 'package:walone/core/widgets.dart';
import 'package:walone/features/atmosphere/data/atmosphere_audio.dart';
import 'package:walone/features/atmosphere/presentation/atmosphere_cubit.dart';
import 'package:walone/features/keyboard/presentation/keyboard_cubit.dart';
import 'package:walone/features/music/data/music_repository.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/features/music/presentation/music_cubit.dart';
import 'package:walone/features/timer/presentation/sleep_timer_cubit.dart';
import 'package:walone/workspace.dart';

import 'media_fakes.dart';

void main() {
  testWidgets('Разделитель узкого меню не заходит под кнопки окна macOS', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.macOS),
        home: DesktopFrame(
          child: Scaffold(
            body: Row(
              children: [
                WorkspaceSidebar(rail: true, selected: 0, onSelected: (_) {}),
              ],
            ),
          ),
        ),
      ),
    );
    final border = find.descendant(
      of: find.byType(WorkspaceSidebar),
      matching: find.byWidgetPredicate(
        (widget) => switch (widget) {
          DecoratedBox(
            decoration: BoxDecoration(
              border: Border(right: BorderSide(width: 0.5)),
            ),
          ) =>
            true,
          _ => false,
        },
      ),
    );
    expect(tester.getTopRight(border), const Offset(78, 28));
    final logo = find.byIcon(Icons.graphic_eq_rounded);
    expect(tester.getTopLeft(logo).dy, 40);
    expect(tester.getCenter(logo).dx, closeTo(39, 0.5));
    expect(tester.getCenter(find.byTooltip('Атмосфера')).dx, closeTo(39, 0.5));
  });

  testWidgets('Плеер в меню помещается, в низком окне края карточки целы', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late Directory root;
    late MusicCubit music;
    late KeyboardCubit keyboard;
    late AtmosphereCubit atmosphere;
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('walone-sidebar-');
      music = MusicCubit(
        MusicRepository(
          Directory('${root.path}/Music'),
          audioFactory: FakeAudio.new,
        ),
        waveformFactory: FakeWaveform.new,
      );
      await music.initialize();
      final track = MusicTrack.online(
        key: 'itunes:1',
        title: 'Опенинг (рус. версия)',
        artists: ['Шаман Кинг'],
        duration: 57,
      );
      await music.accept([track], playlistID: allMusicID);
      await music.repository.commit(
        music.repository.library.copyWith(
          trackID: track.id,
          playingID: allMusicID,
        ),
      );
      keyboard = KeyboardCubit(FakeKeyboard());
      await keyboard.initialize();
      atmosphere = AtmosphereCubit(
        store: JsonStore(File('${root.path}/atmosphere.json')),
        audio: AtmosphereAudio(factory: FakeAudio.new),
        music: music,
        keyboard: keyboard,
        keyboardEnvironment: (_, _) async {},
        lifecycle: const Stream.empty(),
      );
      await atmosphere.initialize();
    });
    final sleep = SleepTimerCubit(music, atmosphere);
    final opened = <int>[];
    Future<double> show(double height) async {
      tester.view.physicalSize = Size(224, height);
      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider.value(value: music),
            BlocProvider.value(value: keyboard),
            BlocProvider.value(value: atmosphere),
            BlocProvider.value(value: sleep),
          ],
          child: MaterialApp(
            theme: WaloneDesign.theme(Brightness.dark),
            home: WorkspaceSidebar(
              selected: 0,
              onSelected: (_) {},
              player: CompactPlayer(
                onExpand: () {},
                onSectionSelected: opened.add,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // Нижний край карточки не уходит за пункт «Настройки».
      final card = tester.getRect(
        find.byKey(const ValueKey('sidebar-player-card')),
      );
      expect(card.bottom, lessThan(tester.getRect(find.text('Настройки')).top));
      return tester
          .state<ScrollableState>(
            find
                .ancestor(
                  of: find.byType(CompactPlayer),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position
          .maxScrollExtent;
    }

    expect(await show(760), 0);
    // Низкое окно: карточка прокручивается без полосы поверх неё.
    expect(await show(680), greaterThan(0));
    final player = find.byType(CompactPlayer);
    expect(
      find.ancestor(of: player, matching: find.byType(Scrollbar)),
      findsNothing,
    );
    await tester.ensureVisible(find.byTooltip('Пауза всех звуков'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: player, matching: find.byTooltip('Клавиатура')),
    );
    expect(opened, [2]);

    // Таймер сна доступен и в свёрнутом плеере.
    await tester.ensureVisible(find.byTooltip('Таймер сна'));
    await tester.tap(find.byTooltip('Таймер сна'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Запустить'));
    await tester.pumpAndSettle();
    expect(sleep.state, isNotNull);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      await sleep.close();
      await atmosphere.close();
      await keyboard.close();
      await music.close();
      await root.delete(recursive: true);
    });
  });
}
