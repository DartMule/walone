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
import 'package:walone/features/keyboard/presentation/keyboard_cubit.dart';
import 'package:walone/features/music/data/music_repository.dart';
import 'package:walone/features/music/presentation/music_cubit.dart';
import 'package:walone/features/timer/presentation/timer_cubit.dart';
import 'package:walone/features/timer/presentation/timer_page.dart';

import 'media_fakes.dart';

void main() {
  testWidgets('Набор из одной клавиатуры можно сохранить', (tester) async {
    late Directory root;
    late MusicCubit music;
    late KeyboardCubit keyboard;
    late AtmosphereCubit atmosphere;
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('walone-atmosphere-');
      music = MusicCubit(
        MusicRepository(
          Directory('${root.path}/Music'),
          audioFactory: FakeAudio.new,
        ),
      );
      await music.initialize();
      keyboard = KeyboardCubit(FakeKeyboard()..enabled = true);
      atmosphere = AtmosphereCubit(
        store: JsonStore(File('${root.path}/atmosphere.json')),
        audio: AtmosphereAudio(factory: FakeAudio.new),
        music: music,
        keyboard: keyboard,
        keyboardEnvironment: (_, _) async {},
        lifecycle: const Stream.empty(),
      );
      await atmosphere.initialize();
      await keyboard.initialize();
      await atmosphere.setMaster(atmosphere.state.master);
    });
    expect(atmosphere.state.mix.keyboard.enabled, isTrue);
    await tester.pumpWidget(
      BlocProvider.value(
        value: atmosphere,
        child: MaterialApp(
          home: Scaffold(body: AtmosphereBar(onSave: () {})),
        ),
      ),
    );
    expect(find.text('Сохранить набор'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      await atmosphere.close();
      await keyboard.close();
      await music.close();
      await root.delete(recursive: true);
    });
  });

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

    expect(find.text('Тишина'), findsOneWidget);
    expect(find.text('Сохранить набор'), findsNothing);
    await tap(find.descendant(of: rain, matching: find.byType(InkWell)));
    expect(atmosphere.state.running, isTrue);
    expect(slider, findsOneWidget);
    expect(find.text('Свой микс'), findsOneWidget);

    await tester.tap(find.text('Сохранить набор'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Проба');
    await tester.pump();
    await tap(find.text('Сохранить'));
    // Сохранение начинается после закрытия окна и пишет настоящий файл.
    for (var i = 0; i < 50 && atmosphere.state.presets.isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(atmosphere.state.presets.single.name, 'Проба');
    await tester.runAsync(
      () => atmosphere.deletePreset(atmosphere.state.presets.single.id),
    );
    await tester.pumpAndSettle();

    // Звук, выбранный сразу после «Включить фон», не выключает его.
    await tester.runAsync(() async {
      await atmosphere.toggleBackground();
      expect(atmosphere.state.running, isFalse);
      await Future.wait([
        atmosphere.toggleBackground(),
        atmosphere.setLayer('wind', enabled: true, start: true),
      ]);
      expect(atmosphere.state.running, isTrue);
      await atmosphere.setLayer('wind', enabled: false);
    });
    // «Включить фон» сразу после выбора звука тоже не выключает его.
    await tester.runAsync(() async {
      await atmosphere.toggleBackground();
      expect(atmosphere.state.running, isFalse);
      await Future.wait([
        atmosphere.setLayer('wind', enabled: true, start: true),
        atmosphere.toggleBackground(),
      ]);
      expect(atmosphere.state.running, isTrue);
      await atmosphere.setLayer('wind', enabled: false);
    });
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

    // В «Фокусе» сцена звучащего звука в цвете и без таймера.
    final timer = TimerCubit();
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider.value(value: atmosphere),
          BlocProvider.value(value: timer),
        ],
        child: const MaterialApp(home: Material(child: TimerPage())),
      ),
    );
    await tester.pumpAndSettle();
    ScenePanorama scene() => tester.widget(find.byType(ScenePanorama));
    // Ряд звуков раскрывает кнопка с названием сцены.
    await tester.tap(find.widgetWithText(TextButton, 'Дождь'));
    await tester.pumpAndSettle();
    expect(timer.state.current.running, isFalse);
    expect((scene().id, scene().lit), ('rain', true));
    await tap(find.byKey(const ValueKey(('scene', 'wind'))));
    expect((scene().id, scene().lit), ('wind', true));
    await tester.runAsync(atmosphere.pause);
    await tester.pumpAndSettle();
    expect(scene().lit, isFalse);
    // Выбранный, но молчащий звук нажатие включает, а не выключает.
    await tap(find.byKey(const ValueKey(('scene', 'wind'))));
    expect((scene().id, scene().lit), ('wind', true));
    await tester.runAsync(atmosphere.stopBackground);
    await tester.pumpAndSettle();
    expect(scene().lit, isFalse);
    await tap(find.byKey(const ValueKey(('scene', 'wind'))));
    expect((scene().id, scene().lit), ('wind', true));
    await tap(find.byKey(const ValueKey(('scene', 'wind'))));
    expect(atmosphere.state.mix.layers['wind']!.enabled, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await timer.close();
    await tester.runAsync(() async {
      await atmosphere.close();
      await music.close();
      await root.delete(recursive: true);
    });
  });

  testWidgets('Обложка набора показывает до четырёх его сцен', (tester) async {
    final ids = ambientTitles.keys.take(5).toList();
    for (final (count, shown) in [(1, 1), (2, 2), (3, 3), (4, 4), (5, 4)]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: MixCover(
              size: 128,
              mix: AtmosphereMix(
                layers: {
                  for (final id in ids.take(count))
                    id: const SoundLayer(enabled: true),
                },
              ),
            ),
          ),
        ),
      );
      final scenes = tester.widgetList<SoundScene>(find.byType(SoundScene));
      expect(scenes.map((s) => s.id), ids.take(shown));
      expect(tester.getSize(find.byType(MixCover)), const Size.square(128));
      expect(tester.takeException(), isNull);
    }
  });
}
