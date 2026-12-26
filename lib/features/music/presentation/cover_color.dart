import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

/// Тёмный фон под светлый текст в главном цвете картинки. У чёрно-белой
/// обложки фон остаётся серым.
Color coverColor(Uint8List rgba) {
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
  var best = 0;
  for (var i = 1; i < 12; i++) {
    if (weight[i] > weight[best]) best = i;
  }
  final mean = rgba.length < 4 ? 0.0 : total / (rgba.length ~/ 4);
  return HSLColor.fromAHSL(
    1,
    weight[best] == 0 ? 0 : hue[best] / weight[best],
    (mean * 1.5).clamp(0, 0.5),
    0.17,
  ).toColor();
}

Future<Color> coverColorOf(File file) async {
  final codec = await ui.instantiateImageCodec(
    await file.readAsBytes(),
    targetWidth: 24,
    targetHeight: 24,
  );
  try {
    final image = (await codec.getNextFrame()).image;
    try {
      final data = await image.toByteData();
      return coverColor(data!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  } finally {
    codec.dispose();
  }
}
