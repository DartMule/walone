import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/core/widgets.dart';
import 'package:walone/features/timer/presentation/timer_readout.dart';
import 'package:walone/features/atmosphere/domain/atmosphere.dart';
import 'package:walone/features/atmosphere/presentation/sound_scene.dart';
import 'package:walone/features/timer/presentation/timer_cubit.dart';
import 'package:walone/features/timer/presentation/timer_page.dart';

Finder readout(String value) => find.byWidgetPredicate(
  (widget) => widget is TimerReadout && widget.value == value,
);

void main() {
  testWidgets('Фокус в узком окне: настройки, пауза и смена режима', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(560, 680);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var now = DateTime(2026);
    final timer = TimerCubit(now: () => now);
    await tester.pumpWidget(
      BlocProvider.value(
        value: timer,
        child: MaterialApp(
          builder: (_, child) => WaloneGlassHost(child: child!),
          home: const TimerPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('50 / 10'));
    await tester.pumpAndSettle();
    expect((timer.state.workMinutes, timer.state.restMinutes), (50, 10));
    await tester.tap(find.text('25 / 5'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Увеличить: Работа, мин'), findsNothing);
    await tester.tap(find.text('Своё'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Увеличить: Работа, мин'));
    await tester.pump();
    expect(timer.state.workMinutes, 26);
    await tester.tap(find.byTooltip('Запустить'));
    now = now.add(const Duration(seconds: 3));
    await tester.pump(const Duration(seconds: 3));
    expect(readout('25:57'), findsOneWidget);
    await tester.tap(find.byTooltip('Пауза'));
    await tester.pump();
    expect(find.text('На паузе: работа, 1 из 2'), findsOneWidget);
    await tester.tap(find.text('Секундомер').first);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Запустить'));
    now = now.add(const Duration(seconds: 65));
    await tester.pump(const Duration(seconds: 1));
    expect(readout('01:05'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await timer.close();
  });

  testWidgets('Счётчики не исчезают, когда числа совпали с готовыми', (
    tester,
  ) async {
    final timer = TimerCubit()..configure(workMinutes: 26);
    await tester.pumpWidget(
      BlocProvider.value(
        value: timer,
        child: const MaterialApp(home: TimerPage()),
      ),
    );
    await tester.pumpAndSettle();
    final less = find.byTooltip('Уменьшить: Работа, мин');
    await tester.ensureVisible(less);
    await tester.tap(less);
    await tester.pumpAndSettle();
    expect(timer.state.workMinutes, 25);
    expect(less, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await timer.close();
  });

  testWidgets('Без звука сцена в цвете, пока таймер идёт, лишних кадров нет', (
    tester,
  ) async {
    final timer = TimerCubit(now: () => DateTime(2026));
    await tester.pumpWidget(
      BlocProvider.value(
        value: timer,
        child: const MaterialApp(home: TimerPage()),
      ),
    );
    await tester.pumpAndSettle();
    bool lit() => tester.widget<ScenePanorama>(find.byType(ScenePanorama)).lit;
    expect(lit(), isFalse);
    expect(find.text('Своё'), findsOneWidget);
    timer.toggle();
    await tester.pumpAndSettle();
    expect(lit(), isTrue);
    // Длительность этапов на ходу не меняется, поэтому настроек нет.
    expect(find.text('Своё'), findsNothing);
    expect(find.text('К отдыху'), findsOneWidget);
    expect(find.text('Работа, 1 из 2'), findsOneWidget);
    expect(tester.binding.hasScheduledFrame, isFalse);
    timer.skip();
    await tester.pumpAndSettle();
    expect(find.text('Отдых, 1 из 2'), findsOneWidget);
    timer.toggle();
    await tester.pumpAndSettle();
    expect(lit(), isFalse);
    expect(find.text('На паузе: отдых, 1 из 2'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await timer.close();
  });

  testWidgets('Значки строки состояния светлеют вместе со сценой', (
    tester,
  ) async {
    final timer = TimerCubit(now: () => DateTime(2026));
    await tester.pumpWidget(
      BlocProvider.value(
        value: timer,
        child: const MaterialApp(home: TimerPage(header: SizedBox())),
      ),
    );
    await tester.pumpAndSettle();
    Brightness? icons() => SystemChrome.latestStyle?.statusBarIconBrightness;
    expect(icons(), Brightness.dark);
    timer.toggle();
    await tester.pumpAndSettle();
    expect(icons(), Brightness.light);
    await tester.pumpWidget(const SizedBox.shrink());
    await timer.close();
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Полоса этапов: пройденные полны, будущие пусты', (tester) async {
    var now = DateTime(2026);
    final timer = TimerCubit(now: () => now);
    await tester.pumpWidget(
      BlocProvider.value(
        value: timer,
        child: const MaterialApp(home: TimerPage()),
      ),
    );
    timer.toggle();
    now = now.add(const Duration(minutes: 27, seconds: 30));
    timer.tick();
    await tester.pumpAndSettle();
    expect(
      tester
          .widgetList<LinearProgressIndicator>(
            find.byType(LinearProgressIndicator),
          )
          .map((bar) => bar.value),
      [1, 0.5, 0, 0],
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await timer.close();
  });

  test('Текст читается на небе каждой сцены', () {
    for (final id in ambientTitles.keys) {
      final light = [
        ScenePanorama.ink(id).computeLuminance(),
        ScenePanorama.sky(id).computeLuminance(),
      ]..sort();
      expect(
        (light[1] + 0.05) / (light[0] + 0.05),
        greaterThan(4.5),
        reason: id,
      );
    }
  });
}
