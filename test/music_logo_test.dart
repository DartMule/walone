import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/music/data/music_repository.dart';
import 'package:walone/features/music/data/music_waveform.dart';
import 'package:walone/features/music/data/music_bands.dart';
import 'package:walone/features/music/presentation/music_cubit.dart';
import 'package:walone/features/music/presentation/music_logo.dart';
import 'package:walone/features/music/domain/music.dart';

import 'media_fakes.dart';

class _Music extends MusicCubit {
  _Music(FakeWaveform waveform)
    : super(
        MusicRepository(Directory.systemTemp, audioFactory: FakeAudio.new),
        waveformFactory: () => waveform,
      );

  void playing(bool value) => emit(
    MusicState(
      library: MusicLibrary(
        tracks: [
          MusicTrack(
            id: 'test',
            title: 'Test',
            filename: 'test.wav',
            duration: 10,
          ),
        ],
        trackID: 'test',
      ),
      playing: value,
    ),
  );
}

class _PaintCounter extends CustomPainter {
  int paints = 0;
  @override
  void paint(Canvas canvas, Size size) => paints++;
  @override
  bool shouldRepaint(_PaintCounter oldDelegate) => false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Windows получает амплитуды без внешнего FFmpeg', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    const channel = MethodChannel('dev.soyjanks.walone/desktop');
    final calls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'readWaveform') {
        return {
          'levels': Float64List.fromList(List.filled(50, 0.25)),
          'bands': Float64List.fromList([
            for (var i = 0; i < 50; i++) ...[.2, 0, 0],
          ]),
          'done': true,
        };
      }
      return null;
    });
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
    });
    final waveform = MusicWaveform();
    await waveform.load(r'C:\Музыка\track.mp3');
    expect(waveform.bars(0.8, 1), everyElement(closeTo(0.9, 0.001)));
    expect(waveform.bandsAt(.8).bass, greaterThan(.5));
    expect(waveform.bandsAt(.8).high, 0);
    expect(calls.first.method, 'startWaveform');
    expect((calls.first.arguments as Map)['path'], r'C:\Музыка\track.mp3');
    waveform.cancel();
    expect(waveform.levels, isEmpty);
  });
  for (final cancel in [true, false]) {
    test(
      'Windows освобождает расчёт при отмене/ошибке (cancel=$cancel)',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        const channel = MethodChannel('dev.soyjanks.walone/desktop');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final reading = Completer<void>();
        final response = Completer<Map<String, dynamic>>();
        final stopped = <String>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'readWaveform') {
            reading.complete();
            return response.future;
          }
          if (call.method == 'stopWaveform') {
            stopped.add(call.arguments as String);
          }
          return null;
        });
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          messenger.setMockMethodCallHandler(channel, null);
        });
        final waveform = MusicWaveform();
        final loading = waveform.load('track.wav');
        await reading.future;
        if (cancel) waveform.cancel();
        response.complete({
          'levels': Float64List.fromList([0.5]),
          'done': true,
          'failed': !cancel,
        });
        await loading;
        expect(waveform.levels, isEmpty);
        expect(stopped, isNotEmpty);
        expect(stopped.toSet(), hasLength(1));
      },
    );
  }
  test('Амплитуды хранятся компактно и сохраняются при росте буфера', () {
    final waveform = MusicWaveform();
    final values = List.generate(3000, (i) => i / 3000);
    waveform.addLevels(values.take(1000));
    waveform.addLevels(values.skip(1000));
    expect(waveform.levels, isA<Float32List>());
    expect(waveform.levels.length, values.length);
    expect(waveform.levels.buffer.lengthInBytes, lessThan(3000 * 2 * 4));
    for (var i = 0; i < values.length; i++) {
      expect(waveform.levels[i], closeTo(values[i], 0.000001));
    }
  });
  test('PCM: тишина, противофаза стерео и неполные блоки', () async {
    final levels = await analyzeStereo(
      Stream.fromIterable([
        List.filled(137, 128),
        [
          ...List.filled(503, 128),
          ...List.generate(640, (i) => i.isEven ? 64 : 192),
          128,
        ],
      ]),
    ).toList();
    expect(levels.map((frame) => frame.level), [0, 0.5, 0]);
  });
  for (final (hz, band) in [(70, 0), (800, 1), (5500, 2)]) {
    test('Полосы: $hz Гц в противофазе попадают в полосу $band', () async {
      final bytes = <int>[];
      for (var i = 0; i < 3200; i++) {
        final sample = (80 * math.sin(2 * math.pi * hz * i / analysisRate))
            .round();
        bytes.addAll([128 + sample, 128 - sample]);
      }
      final waveform = MusicWaveform();
      await for (final f in analyzeStereo(
        Stream.fromIterable([bytes.sublist(0, 137), bytes.sublist(137)]),
      )) {
        waveform.addLevel(f.level, f.bands);
      }
      final b = waveform.bandsAt(.16);
      final values = [b.bass, b.mid, b.high];
      expect(values.removeAt(band), greaterThan(.7));
      expect(values, everyElement(lessThan(.55)));
      expect(waveform.bandsAt(1), silentBands);
      waveform.cancel();
      expect(waveform.bandsAt(.16), silentBands);
    });
  }
  test('Полоски следуют амплитуде, позиции и громкости трека', () {
    final waveform = MusicWaveform();
    waveform.addLevels(List.generate(50, (i) => i < 25 ? 0.0 : 0.25));
    expect(waveform.bars(0.2, 1), everyElement(0));
    expect(waveform.bars(0.8, 1), everyElement(closeTo(0.9, 0.001)));
    expect(waveform.bars(0.8, 0), everyElement(0));
    expect(waveform.bars(0.8, 0.25).first, lessThan(0.9));
    expect(waveform.bars(2, 1), everyElement(0));
    expect(waveform.bars(0.2, 1), everyElement(0));
  });

  test('Синхронизация ритма: максимум совпадает с началом удара', () {
    final waveform = MusicWaveform()
      ..addLevels(List.generate(50, (i) => i == 25 ? .4 : .1));
    expect(waveform.pulse(.5), 1);
    expect(waveform.pulse(.54), lessThan(waveform.pulse(.5)));
  });

  test('Синхронизация ритма: тихий удар через 120 мс виден отдельно', () {
    final waveform = MusicWaveform()
      ..addLevels(
        List.generate(
          50,
          (i) => switch (i) {
            25 => .4,
            31 => .19,
            _ => .1,
          },
        ),
      );
    expect(waveform.pulse(.62) - waveform.pulse(.60), greaterThan(.25));
  });

  test('Подсветка реагирует на акценты и затухает между ударами', () {
    final waveform = MusicWaveform()
      ..addLevels(List.generate(100, (i) => i == 25 || i == 50 ? .4 : .1));
    expect(waveform.pulse(.48), 0);
    expect(waveform.pulse(.49), closeTo(.5, .001));
    expect(waveform.pulse(.5), 1);
    expect(waveform.pulse(.59), closeTo(.25, .001));
    expect(waveform.pulse(.84), 0);
    expect(waveform.pulse(1), 1);
    expect(waveform.pulse(.2), 0);
    expect(waveform.pulse(3), 0);
  });

  test('Средний удар даёт заметный импульс с запасом для сильного', () {
    final waveform = MusicWaveform()
      ..addLevels(List.generate(50, (i) => i == 25 ? .205 : .1));
    expect(waveform.pulse(.5), closeTo(.75, .001));
    expect(waveform.pulse(.84), 0);
  });

  test('Тишина, тихий шум и ровный звук не вызывают вспышек', () {
    final waveform = MusicWaveform()
      ..addLevels(List.filled(25, 0))
      ..addLevels(List.generate(25, (i) => i.isEven ? .01 : 0))
      ..addLevels(List.filled(50, .6));
    expect(waveform.pulse(.2), 0);
    expect(waveform.pulse(.8), 0);
    expect(waveform.pulse(1.8), 0);
  });

  test('Отмена расчёта освобождает накопленные амплитуды', () async {
    final waveform = MusicWaveform()..addLevels(List.filled(3000, 0.5));
    waveform.cancel();
    expect(waveform.levels, isEmpty);
    expect(waveform.levels.buffer.lengthInBytes, 0);
    await waveform.load('cancelled.wav');
    expect(waveform.levels, isEmpty);
  });

  testWidgets('Полоски логотипа не перерисовывают неподвижную панель', (
    tester,
  ) async {
    final music = _Music(FakeWaveform());
    final background = _PaintCounter();
    (music.visualization as ValueNotifier<List<double>?>).value = [
      0.2,
      0.4,
      0.6,
      0.4,
      0.2,
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: CustomPaint(
          painter: background,
          child: Center(child: MusicLogo(music: music)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final paints = background.paints;
    (music.visualization as ValueNotifier<List<double>?>).value = [
      0.4,
      0.6,
      0.8,
      0.6,
      0.4,
    ];
    await tester.pump();
    expect(background.paints, paints);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(music.close);
  });

  testWidgets(
    'Общий источник продолжает работу без виджета, пауза останавливает его',
    (tester) async {
      final waveform = FakeWaveform();
      final music = _Music(waveform);
      await tester.pumpWidget(MaterialApp(home: MusicLogo(music: music)));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.graphic_eq_rounded), findsOneWidget);
      expect(tester.binding.hasScheduledFrame, isFalse);
      music.playing(true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(music.visualization.value, hasLength(5));
      expect(find.byIcon(Icons.graphic_eq_rounded), findsNothing);
      expect(waveform.loads, 1);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: MusicLogo(music: music),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(find.byIcon(Icons.graphic_eq_rounded), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      var frames = 0;
      void count() {
        frames++;
      }

      music.visualization.addListener(count);
      await tester.pump(const Duration(milliseconds: 150));
      expect(frames, greaterThan(0));
      expect(waveform.loads, 1);
      music.playing(false);
      expect(music.visualization.value, isNull);
      final stopped = frames;
      await tester.pump(const Duration(milliseconds: 150));
      expect(frames, stopped);
      music.visualization.removeListener(count);
      await tester.runAsync(music.close);
      expect(waveform.cancelled, isTrue);
    },
  );
}
