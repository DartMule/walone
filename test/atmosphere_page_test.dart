import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/core/storage.dart';
import 'package:walone/core/widgets.dart';
import 'package:walone/features/atmosphere/data/atmosphere_audio.dart';
import 'package:walone/features/atmosphere/domain/atmosphere.dart';
import 'package:walone/features/atmosphere/presentation/atmosphere_cubit.dart';
import 'package:walone/features/atmosphere/presentation/atmosphere_page.dart';
import 'package:walone/features/atmosphere/presentation/sound_scene.dart';
import 'package:walone/features/music/data/music_repository.dart';
import 'package:walone/features/music/presentation/music_cubit.dart';

import 'media_fakes.dart';

void main() {
  testWidgets('Плитка включает звук, набор хранит его сцену', (tester) async {
    tester.view.physicalSize = const Size(560, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late Directory root;
    late MusicCubit music;
    late AtmosphereCubit atmosphere;
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('walone-atmosphere-');
      music = MusicCubit(
        MusicRepository(
          Directory('${root.path}/Music'),
          audioFactory: FakeAudio.new,
        ),
        waveformFactory: FakeWaveform.new,
      );
      await music.initialize();
      atmosphere = AtmosphereCubit(
        store: JsonStore(File('${root.path}/atmosphere.json')),
        audio: AtmosphereAudio(factory: FakeAudio.new),
        music: music,
        keyboardEnvironment: (_, _) async {},
        lifecycle: const Stream.empty(),
      );
      await atmosphere.initialize();
    });
    await tester.pumpWidget(
      BlocProvider.value(
        value: atmosphere,
        child: MaterialApp(
          theme: WaloneDesign.theme(Brightness.dark),
          home: const AtmospherePage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> tap(Finder target) async {
      await tester.runAsync(() async {
        await tester.tap(target);
        // Встаёт в очередь за действием плитки и ждёт его.
        await atmosphere.setMaster(atmosphere.state.master);
      });
      await tester.pumpAndSettle();
    }

    final rain = find.widgetWithText(AmbientLayerCard, 'Дождь');
    final slider = find.descendant(of: rain, matching: find.byType(GainSlider));
    expect(find.byType(SoundScene), findsNWidgets(ambientTitles.length));
    expect(slider, findsNothing);

    await tap(find.descendant(of: rain, matching: find.byType(InkWell)));
    expect(atmosphere.state.running, isTrue);
    expect(slider, findsOneWidget);
    expect(find.text('Звучит: 1'), findsOneWidget);

    // Второй звук подряд не выключает только что включённый фон.
    await tester.runAsync(() async {
      await atmosphere.toggleBackground();
      await Future.wait([
        atmosphere.setLayer('rain', enabled: true, start: true),
        atmosphere.setLayer('wind', enabled: true, start: true),
      ]);
      expect(atmosphere.state.running, isTrue);
      await atmosphere.setLayer('wind', enabled: false);
    });
    await tester.runAsync(() => atmosphere.savePreset('Ливень'));
    await tester.pumpAndSettle();
    expect(find.byType(MixCover), findsOneWidget);
    // Второе нажатие выключает звук, набор остаётся прежним.
    await tap(find.descendant(of: rain, matching: find.byType(InkWell)));
    expect(slider, findsNothing);
    expect(find.text('Обновить «Ливень»'), findsOneWidget);
    // Нажатие принимает слой поверх обложки.
    await tap(
      find
          .ancestor(of: find.byType(MixCover), matching: find.byType(Stack))
          .first,
    );
    expect(slider, findsOneWidget);
    expect(find.text('Обновить «Ливень»'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      await atmosphere.close();
      await music.close();
      await root.delete(recursive: true);
    });
  });
}
