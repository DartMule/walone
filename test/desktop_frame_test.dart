import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/core/desktop_frame.dart';

void main() {
  Future<void> show(WidgetTester tester, TargetPlatform platform) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: platform),
        builder: (_, child) => DesktopFrame(child: child!),
        home: Scaffold(appBar: AppBar(title: const Text('Настройки'))),
      ),
    );
  }

  testWidgets('macOS оставляет место для кнопок окна над заголовком', (
    tester,
  ) async {
    await show(tester, TargetPlatform.macOS);
    expect(tester.getSize(find.byType(AppBar)).height, 28 + 48);
    expect(tester.getTopLeft(find.text('Настройки')).dy, greaterThan(28));
  });

  testWidgets('Windows передаёт команды окна в desktop bridge', (tester) async {
    const channel = MethodChannel('dev.soyjanks.walone/desktop');
    final commands = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'isMaximized') {
        return commands.contains('toggleMaximize');
      }
      commands.add(call.method);
      return null;
    });
    await show(tester, TargetPlatform.windows);
    for (final label in ['Свернуть', 'Развернуть', 'Скрыть в трей']) {
      expect(
        tester.getSize(find.byTooltip(label)).height,
        greaterThanOrEqualTo(36),
      );
      await tester.tap(find.byTooltip(label));
      await tester.pump();
    }
    addTearDown(tester.view.resetPhysicalSize);
    tester.view.physicalSize = const Size(1600, 1000);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Восстановить'), findsOneWidget);
    await tester.drag(find.text('Walone'), const Offset(80, 20));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Walone'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('Walone'));
    await tester.pumpAndSettle();
    expect(commands, [
      'minimizeWindow',
      'toggleMaximize',
      'hide',
      'dragWindow',
      'toggleMaximize',
    ]);
  });
}
