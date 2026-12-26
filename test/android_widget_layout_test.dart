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
}
