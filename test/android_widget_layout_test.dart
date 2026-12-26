import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Разметка виджетов состоит из элементов, разрешённых Android', () {
    // Запрещённый элемент не ломает сборку: вместо виджета видна ошибка.
    const allowed = {
      'Chronometer',
      'FrameLayout',
      'ImageButton',
      'ImageView',
      'LinearLayout',
      'ProgressBar',
      'TextView',
    };
    final layouts = Directory('android/app/src/main/res/layout')
        .listSync()
        .whereType<File>()
        .where((file) => file.path.contains('walone_'))
        .toList();
    expect(layouts, isNotEmpty);
    for (final file in layouts) {
      final tags = RegExp(r'<([A-Za-z][\w.]*)')
          .allMatches(file.readAsStringSync())
          .map((match) => match[1]!)
          .toSet();
      expect(tags.difference(allowed), isEmpty, reason: file.path);
    }
  });

  // Сжатие релиза не видит обращений по имени: без значка Android закрывает
  // приложение при первом же звуке.
  test('Значки, которые берутся по имени, защищены от сжатия', () {
    final keep = File('android/app/src/main/res/raw/keep.xml')
        .readAsStringSync();
    final handler = File('lib/mobile_audio_handler.dart').readAsStringSync();
    final icons = RegExp(r"'drawable/(\w+)'").allMatches(handler);
    expect(icons, isNotEmpty);
    for (final icon in icons) {
      expect(keep, contains('@drawable/${icon[1]}'));
    }
    // Кнопки уведомления плагин audio_service тоже ищет по имени.
    expect(keep, contains('@drawable/audio_service_*'));
  });
}
