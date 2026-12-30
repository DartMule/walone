import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

/// Тёмный фон под светлый текст в главном цвете картинки и два пятна
/// посветлее: главный оттенок и второй по силе. У чёрно-белой обложки фон
/// остаётся серым. Светлота ограничена, чтобы белый текст читался и на пятнах.
List<Color> coverColors(Uint8List rgba, {bool liquid = false}) {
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
  final second = !liquid
      ? (weight[order[1]] > weight[best] * 0.15 ? order[1] : best)
      : order.firstWhere((bin) {
          final distance = (bin - best).abs();
          return distance > 1 &&
              distance < 11 &&
              weight[bin] > weight[best] * .12;
        }, orElse: () => best);
  final mean = rgba.length < 4 ? 0.0 : total / (rgba.length ~/ 4);
  Color tone(int bin, double light) => HSLColor.fromAHSL(
    1,
    weight[bin] == 0 ? 0 : hue[bin] / weight[bin],
    liquid ? (mean * 2.4).clamp(0, .78) : (mean * 1.5).clamp(0, 0.5),
    light,
  ).toColor();
  if (liquid) return [tone(best, .12), tone(best, .52), tone(second, .68)];
  return [tone(best, 0.17), tone(best, 0.3), tone(second, 0.26)];
}

Future<List<Color>> coverColorsOf(
  Uint8List bytes, {
  bool liquid = false,
}) async {
  final codec = await ui.instantiateImageCodec(
    bytes,
    targetWidth: 24,
    targetHeight: 24,
  );
  try {
    final image = (await codec.getNextFrame()).image;
    try {
      final data = await image.toByteData();
      return coverColors(data!.buffer.asUint8List(), liquid: liquid);
    } finally {
      image.dispose();
    }
  } finally {
    codec.dispose();
  }
}
