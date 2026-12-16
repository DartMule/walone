import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/timer/presentation/android_timer_controls.dart';

void main() {
  const channel = MethodChannel('dev.soyjanks.walone/timer');
  final calls = <MethodCall>[];
  late String state;
  late String tile;
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    calls.clear();
    state = 'off';
    tile = 'added';
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'state' => state,
        'notify' => call.arguments == true ? 'blocked' : 'off',
        'addTile' => tile,
        'settings' => null,
        _ => throw MissingPluginException(),
      };
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: AndroidTimerControls(russian: true)),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'Уведомления запрашиваются после включения, состояние обновляется после настроек',
    (tester) async {
      await open(tester);
      final toggle = find.byType(SwitchListTile);
      expect(calls.map((c) => c.method), ['state']);
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(calls.last.method, 'notify');
      expect(calls.last.arguments, isTrue);
      await tester.tap(find.text('Настройки уведомлений'));
      await tester.pumpAndSettle();
      expect(calls.last.method, 'settings');
      state = 'on';
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Настройки уведомлений'), findsNothing);
      expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(calls.last.arguments, isFalse);
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    },
  );

  for (final manual in [true, false]) {
    testWidgets(
      'Добавление плитки без запроса доступа к уведомлениям, ручной режим $manual',
      (tester) async {
        if (manual) tile = 'manual';
        await open(tester);
        await tester.tap(find.text('Добавить плитку таймера'));
        await tester.pumpAndSettle();
        expect(calls.map((c) => c.method), ['state', 'addTile']);
        expect(
          find.textContaining(manual ? 'редактирование' : 'добавлена'),
          findsOneWidget,
        );
      },
    );
  }
}
