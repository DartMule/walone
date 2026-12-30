import 'dart:ui' as ui;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/music/presentation/liquid_background.dart';

Future<Uint8List> render({
  double bass = 0,
  double mid = 0,
  double high = 0,
  double phase = 0,
}) async {
  final recorder = ui.PictureRecorder();
  final painter = LiquidPainter(
    colors: const [Color(0xff191333), Color(0xff9949d9), Color(0xffff8048)],
    phase: phase,
    bass: bass,
    mid: mid,
    high: high,
  );
  painter.paint(Canvas(recorder), const Size(440, 340));
  final picture = recorder.endRecording();
  final image = await picture.toImage(440, 340);
  picture.dispose();
  final bytes = await image.toByteData();
  image.dispose();
  return bytes!.buffer.asUint8List();
}

void main() {
  test('Каждая полоса меняет градиент, цикл замыкается без скачка', () async {
    final base = await render();
    double difference(Uint8List frame) {
      var total = 0;
      for (var i = 0; i < base.length; i++) {
        total += (frame[i] - base[i]).abs();
      }
      return total / base.length;
    }

    expect(difference(await render(bass: .8)), greaterThan(5));
    expect(difference(await render(mid: .8)), greaterThan(5));
    expect(difference(await render(high: .8)), greaterThan(3));
    expect(difference(await render(phase: 2 * math.pi)), lessThan(.01));
  });
}
