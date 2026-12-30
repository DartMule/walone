import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// Деформируем координаты цветового поля на небольшой сетке. Между
/// вершинами цвета интерполирует GPU независимо от разрешения экрана.
class LiquidPainter extends CustomPainter {
  const LiquidPainter({
    required this.colors,
    required this.phase,
    required this.bass,
    required this.mid,
    required this.high,
  });

  final List<Color> colors;
  final double phase, bass, mid, high;
  static const _cols = 36, _rows = 28;
  static final _indices = Uint16List.fromList([
    for (var y = 0; y < _rows; y++)
      for (var x = 0; x < _cols; x++)
        for (final delta in [0, 1, _cols + 1, 1, _cols + 2, _cols + 1])
          y * (_cols + 1) + x + delta,
  ]);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    const count = (_cols + 1) * (_rows + 1);
    final points = Float32List(count * 2);
    final shades = Int32List(count);
    final t = phase;
    final left = .23 + .20 * math.sin(t);
    final right = .78 + .19 * math.cos(2 * t);
    final upper = .34 + .29 * math.cos(2 * t);
    final lower = .57 + .30 * math.sin(3 * t);
    final width = .35 + .21 * bass;
    final bend = .11 + .105 * mid;
    var index = 0;
    for (var j = 0; j <= _rows; j++) {
      final y = j / _rows;
      final drift = bend * math.sin(6 * y + 2 * t);
      for (var i = 0; i <= _cols; i++) {
        final x = i / _cols;
        points[2 * index] = x * size.width;
        points[2 * index + 1] = y * size.height;
        final u = x + drift + .05 * math.cos(7 * x + 5 * y - 3 * t);
        final v =
            y + bend * math.cos(6 * u - t) + .05 * math.sin(8 * y + 3 * t);
        double pool(double dx, double dy, double radius) {
          final d = (dx * dx + dy * dy) / (radius * radius);
          return 1 / (1 + d * d);
        }

        final a = pool(u - left, v - upper, width);
        final b = pool(u - right, v - lower, width * .92);
        final light =
            pool(u - right, v - upper, .22) + pool(u - left, v - lower, .25);
        final base = Color.lerp(colors[0], colors[1], a)!;
        final tint = Color.lerp(base, colors[2], b * .92)!;
        shades[index++] = Color.lerp(
          tint,
          Colors.white,
          light * (.08 + .32 * high),
        )!.toARGB32();
      }
    }
    final mesh = ui.Vertices.raw(
      ui.VertexMode.triangles,
      points,
      colors: shades,
      indices: _indices,
    );
    canvas.drawVertices(mesh, BlendMode.dst, Paint());
    mesh.dispose();
  }

  @override
  bool shouldRepaint(LiquidPainter old) =>
      colors != old.colors ||
      phase != old.phase ||
      bass != old.bass ||
      mid != old.mid ||
      high != old.high;
}
