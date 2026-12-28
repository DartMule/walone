import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

/// Тёмный фон под светлый текст в главном цвете картинки. У чёрно-белой
/// обложки фон остаётся серым.
Color coverColor(Uint8List rgba) => coverColors(rgba).first;

/// Тот же фон и два пятна посветлее: главный оттенок и второй по силе.
/// Светлота ограничена, чтобы белый текст читался и на пятнах.
List<Color> coverColors(Uint8List rgba) {
  // Оттенки по 30 градусов: сильнее тот, где много насыщенных точек.
  final weight = List.filled(12, 0.0);
  final hue = List.filled(12, 0.0);
  var total = 0.0;
  for (var i = 0; i + 3 < rgba.length; i += 4) {
    final color = HSVColor.fromColor(
      Color.fromARGB(255, rgba[i], rgba[i + 1], rgba[i + 2]),
    );
    final strength = color.saturation * color.value;
    final bin = color.hue ~/ 30 % 12;
    weight[bin] += strength;
    hue[bin] += strength * color.hue;
    total += strength;
  }
  final order = List.generate(12, (i) => i)
    ..sort((a, b) {
      final by = weight[b].compareTo(weight[a]);
      return by == 0 ? a - b : by;
    });
  final best = order.first;
  // Слабый второй оттенок — шум, а не цвет обложки.
  final second = weight[order[1]] > weight[best] * 0.15 ? order[1] : best;
  final mean = rgba.length < 4 ? 0.0 : total / (rgba.length ~/ 4);
  Color tone(int bin, double light) => HSLColor.fromAHSL(
    1,
    weight[bin] == 0 ? 0 : hue[bin] / weight[bin],
    (mean * 1.5).clamp(0, 0.5),
    light,
  ).toColor();
  return [tone(best, 0.17), tone(best, 0.3), tone(second, 0.26)];
}

Future<List<Color>> coverColorsOf(File file) async {
  final codec = await ui.instantiateImageCodec(
    await file.readAsBytes(),
    targetWidth: 24,
    targetHeight: 24,
  );
  try {
    final image = (await codec.getNextFrame()).image;
    try {
      final data = await image.toByteData();
      return coverColors(data!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  } finally {
    codec.dispose();
  }
}
