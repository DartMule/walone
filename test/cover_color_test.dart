import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/music/presentation/cover_color.dart';

Uint8List pixels(Map<Color, int> counts) => Uint8List.fromList([
  for (final MapEntry(key: color, value: count) in counts.entries)
    for (var i = 0; i < count; i++)
      for (final part in [color.r, color.g, color.b, color.a])
        (part * 255).round(),
]);

void main() {
  test('Фон плеера берёт главный оттенок обложки и остаётся тёмным', () {
    final green = HSLColor.fromColor(
      coverColor(
        pixels({
          const Color(0xFF2E8B57): 60,
          const Color(0xFFD03030): 20,
          const Color(0xFFFFFFFF): 40,
        }),
      ),
    );
    expect(green.hue, inInclusiveRange(130, 170));
    for (final colors in [
      {const Color(0xFFFFEE00): 10},
      {const Color(0xFFFFFFFF): 10},
      {const Color(0xFF00FFFF): 10},
    ]) {
      final back = coverColor(pixels(colors));
      // Белый текст: не меньше 7 к 1.
      expect(1.05 / (back.computeLuminance() + 0.05), greaterThan(7));
    }
  });

  test('Чёрно-белая обложка не получает случайного цвета', () {
    final gray = coverColor(
      pixels({const Color(0xFF101010): 30, const Color(0xFFE0E0E0): 30}),
    );
    expect(HSLColor.fromColor(gray).saturation, 0);
    expect(coverColor(Uint8List(0)), isNotNull);
  });
}
