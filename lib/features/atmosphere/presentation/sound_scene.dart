import 'dart:math';

import 'package:flutter/material.dart';

import '../domain/atmosphere.dart';

/// Нарисованная сцена звука. Громкость видна в рисунке: громче дождь — больше
/// капель. Выключенный звук остаётся контуром в цветах темы.
class SoundScene extends StatelessWidget {
  const SoundScene({
    super.key,
    required this.id,
    required this.size,
    this.volume = 0.5,
    this.lit = true,
  });
  final String id;
  final double size;
  final double volume;
  final bool lit;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // Непрозрачные тона: наложенные части рисунка не просвечивают.
    Color shade(double alpha) => Color.alphaBlend(
      scheme.onSurface.withValues(alpha: alpha),
      Theme.of(context).scaffoldBackgroundColor,
    );
    return ExcludeSemantics(
      child: RepaintBoundary(
        child: CustomPaint(
          size: Size.square(size),
          painter: _ScenePainter(
            id: id,
            volume: volume,
            back: lit ? null : shade(0.07),
            ink: shade(0.3),
          ),
        ),
      ),
    );
  }
}

/// Та же сцена во всю ширину: фон под текстом слева, рисунок справа внизу.
/// Выключенная сцена остаётся контуром.
class ScenePanorama extends StatelessWidget {
  const ScenePanorama({
    super.key,
    required this.id,
    this.volume = 0.5,
    this.lit = true,
  });
  final String id;
  final double volume;
  final bool lit;

  /// Цвет текста, который читается поверх цветной сцены.
  static Color ink(String id) => switch (id) {
    'birds' || 'seagulls' => const Color(0xFF241F1C),
    _ => const Color(0xFFF4EFE6),
  };

  /// Небо сцены: им же красится фон вокруг неё.
  static Color sky(String id) => Color(switch (id) {
    'rain' => 0xFF23415C,
    'ocean' => 0xFF17324F,
    // Темнее, чем на плитке: светлый текст читается.
    'train' => 0xFF8F4A36,
    'cafe' => 0xFF5E3929,
    'wind' => 0xFF315A4F,
    'birds' => 0xFFEBC76B,
    'seagulls' => 0xFF9CC7D6,
    'pink' => 0xFF7A3150,
    'brown' => 0xFF4A2F20,
    _ => 0xFF34373D,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Color shade(double alpha) => Color.alphaBlend(
      scheme.onSurface.withValues(alpha: alpha),
      Theme.of(context).scaffoldBackgroundColor,
    );
    return ExcludeSemantics(
      child: RepaintBoundary(
        child: CustomPaint(
          size: Size.infinite,
          painter: _ScenePainter(
            id: id,
            volume: volume,
            back: lit ? null : shade(0.05),
            // Порывы и капли идут под текстом: их контур бледнее.
            ink: shade(_ScenePainter.behindText.contains(id) ? 0.1 : 0.18),
            panorama: true,
          ),
        ),
      ),
    );
  }
}

/// Обложка набора: до четырёх его сцен.
class MixCover extends StatelessWidget {
  const MixCover({super.key, required this.mix, required this.size});
  final AtmosphereMix mix;
  final double size;

  @override
  Widget build(BuildContext context) {
    final layers = mix.layers.entries.where((e) => e.value.enabled).toList();
    Widget scene(MapEntry<String, SoundLayer> e, double size) =>
        SoundScene(id: e.key, size: size, volume: e.value.volume);
    final half = size / 2;
    // Сцена во всю высоту, от которой видна середина.
    Widget tall(MapEntry<String, SoundLayer> e) => ClipRect(
      child: SizedBox(
        width: half,
        height: size,
        child: OverflowBox(maxWidth: size, child: scene(e, size)),
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox.square(
        dimension: size,
        child: layers.isEmpty
            ? ColoredBox(
                color: Theme.of(context).colorScheme.onSurface
                    .withValues(alpha: 0.08),
                child: const Icon(Icons.keyboard_outlined),
              )
            : switch (layers) {
                [final one] => scene(one, size),
                [final a, final b] => Row(children: [tall(a), tall(b)]),
                [final a, final b, final c] => Row(
                  children: [
                    tall(a),
                    Column(children: [scene(b, half), scene(c, half)]),
                  ],
                ),
                _ => Wrap(
                  children: [for (final e in layers.take(4)) scene(e, half)],
                ),
              },
      ),
    );
  }
}

class _ScenePainter extends CustomPainter {
  const _ScenePainter({
    required this.id,
    required this.volume,
    required this.back,
    required this.ink,
    this.panorama = false,
  });
  final bool panorama;
  static const behindText = {'rain', 'wind', 'white', 'pink', 'brown'};
  final String id;
  final double volume;

  /// Фон выключенной сцены; null, когда она в цвете.
  final Color? back;
  final Color ink;

  @override
  bool shouldRepaint(_ScenePainter old) =>
      old.id != id ||
      old.panorama != panorama ||
      old.volume != volume ||
      old.back != back ||
      old.ink != ink;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    // Все сцены нарисованы в квадрате 100 на 100. У панорамы он растянут
    // вправо: высота 100, ширина [wide].
    final unit = (panorama ? size.height : size.width) / 100;
    canvas.scale(unit);
    final wide = size.width / unit;
    // Предметы панорамы стоят справа внизу и уменьшаются в узком окне.
    final part = !panorama
        ? 1.0
        : ((wide - 60) / 125).clamp(0.3, 0.8) *
              switch (id) {
                // Провода и горизонт ниже кнопок таймера.
                'birds' => 0.6,
                'train' => 0.74,
                _ => 1.0,
              };
    final ground = 100 - 56 * part;
    void place() {
      canvas
        ..translate(wide - 100 * part, 100 - 100 * part)
        ..scale(part);
    }

    // Постоянное зерно: рисунок не прыгает при перерисовке.
    final random = Random(7);
    double at(double from, double to) =>
        from + random.nextDouble() * (to - from);
    int count(int quiet, int loud) => (quiet + (loud - quiet) * volume).round();
    // Капли, порывы и зерно проходят под текстом панорамы, поэтому бледнее.
    final faint = panorama && behindText.contains(id);
    Color tone(int color) => back != null
        ? ink
        : faint
        // Громче звук — ярче рисунок, но текст поверх всё ещё читается.
        ? Color.lerp(ScenePanorama.sky(id), Color(color), 0.16 + 0.36 * volume)!
        : Color(color);
    void sky(int color) => canvas.drawRect(
      Rect.fromLTWH(0, 0, wide, 100),
      Paint()
        ..color = back ?? (panorama ? ScenePanorama.sky(id) : Color(color)),
    );
    Paint fill(int color) => Paint()..color = tone(color);
    Paint line(int color, double width) => Paint()
      ..color = tone(color)
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    switch (id) {
      case 'rain':
        sky(0xFF23415C);
        for (var i = 0; i < count(8, 75) * wide / 100; i++) {
          final x = at(-5, wide + 10), y = at(-10, 84), length = at(7, 16);
          canvas.drawLine(
            Offset(x, y),
            Offset(x - length * 0.28, y + length),
            line(i.isEven ? 0xFFB9DAEE : 0xFF6F9DBD, at(0.8, 1.6)),
          );
        }
        for (final (x, y, w) in [
          for (var left = 0.0; left < wide; left += 100) ...[
            (left + 26, 91.0, 26.0),
            (left + 70, 94.0, 34.0),
          ],
        ]) {
          canvas.drawOval(
            Rect.fromCenter(
              center: Offset(x, y),
              width: w * (panorama ? 0.6 : 1),
              height: w * (panorama ? 0.12 : 0.2),
            ),
            line(0xFFB9DAEE, 1),
          );
        }
      case 'ocean':
        sky(0xFF17324F);
        canvas.drawCircle(
          !panorama
              ? const Offset(70, 25)
              // В узком окне луна садится, чтобы не спорить с цифрами.
              : wide < 125
              ? Offset(wide * 0.84, 70)
              : Offset(wide * 0.86, 30),
          11,
          fill(0xFFF4E3B5),
        );
        const waves = [0xFF1F5673, 0xFF2B7A94, 0xFF46A0B0, 0xFF8CCFD1];
        for (final (i, color) in waves.indexed) {
          final y = panorama ? 74.0 + i * 7 : 48.0 + i * 14,
              height = 1.5 + volume * 9;
          final path = Path()..moveTo(-30 + i * 7, y);
          for (var x = -30.0 + i * 7; x < wide + 20; x += 28) {
            path
              ..quadraticBezierTo(x + 7, y - height, x + 14, y)
              ..quadraticBezierTo(x + 21, y + height, x + 28, y);
          }
          if (back == null) {
            canvas.drawPath(
              path
                ..lineTo(wide + 30, 110)
                ..lineTo(-30, 110)
                ..close(),
              fill(color),
            );
          } else {
            canvas.drawPath(path, line(color, 1.4));
          }
        }
      case 'train':
        sky(0xFFDB7F57);
        final earth = Paint()
          ..color = back == null ? const Color(0xFF3A2740) : back!;
        if (panorama) {
          canvas.drawRect(Rect.fromLTWH(0, ground, wide, 100 - ground), earth);
          place();
        }
        canvas.drawCircle(const Offset(50, 44), 13, fill(0xFFF8CF8E));
        canvas.drawRect(const Rect.fromLTWH(0, 44, 100, 56), earth);
        final sleepers = count(5, 13);
        for (var i = 1; i <= sleepers; i++) {
          // К зрителю шпалы редеют и растут.
          final depth = pow(i / sleepers, 2.0).toDouble();
          final y = 46 + depth * 52;
          canvas.drawLine(
            Offset(50 - 3 - depth * 46, y),
            Offset(50 + 3 + depth * 46, y),
            line(0xFF8A5A5C, 0.8 + depth * 4),
          );
        }
        for (final side in [-1, 1]) {
          canvas.drawLine(
            const Offset(50, 44),
            Offset(50.0 + side * 36, 102),
            line(0xFFF6D9C3, 2),
          );
        }
      case 'cafe':
        sky(0xFF6B4230);
        if (panorama) place();
        for (var i = 0; i < count(1, 5); i++) {
          final x = 45 + [0, -9, 9, -18, 18][i] * 1.0;
          final sway = 3 + volume * 5;
          canvas.drawPath(
            Path()
              ..moveTo(x, 47)
              ..cubicTo(x - sway, 38, x + sway, 30, x, 21)
              ..cubicTo(x - sway, 15, x + sway / 2, 10, x, 5),
            line(0xFFE7C9A9, 2),
          );
        }
        canvas.drawArc(
          const Rect.fromLTWH(62, 57, 22, 19),
          -pi / 2,
          pi,
          false,
          line(0xFFF6EBDD, 4),
        );
        canvas.drawPath(
          Path()
            ..moveTo(18, 53)
            ..lineTo(72, 53)
            ..quadraticBezierTo(72, 83, 53, 84)
            ..lineTo(37, 84)
            ..quadraticBezierTo(18, 83, 18, 53)
            ..close(),
          fill(0xFFF6EBDD),
        );
        canvas.drawLine(
          const Offset(14, 90),
          const Offset(78, 90),
          line(0xFFD9A77B, 3),
        );
      case 'wind':
        sky(0xFF3E6F62);
        for (var i = 0; i < count(3, 10) * wide / 100; i++) {
          final y = 14.0 + (i * 37) % 78,
              x = at(-20, wide - 75),
              length = at(38, 62);
          final path = Path()
            ..moveTo(x, y)
            ..cubicTo(
              x + length * 0.3,
              y - 6,
              x + length * 0.6,
              y + 6,
              x + length,
              y,
            );
          // Каждый третий порыв закручивается на конце.
          if (i % 3 == 0) {
            path.arcToPoint(
              Offset(x + length - 5, y - 6),
              radius: const Radius.circular(6),
              largeArc: true,
              clockwise: false,
            );
          }
          canvas.drawPath(
            path,
            line(i.isEven ? 0xFFDDF0E4 : 0xFF86B7A2, at(1.4, 2.6)),
          );
        }
      case 'birds':
        sky(0xFFEBC76B);
        if (panorama) place();
        const wires = [30.0, 54.0, 78.0];
        for (final y in wires) {
          // Провода тянутся влево до края, провисая между столбами.
          for (var left = 0.0; left > -wide / part; left -= 100) {
            canvas.drawPath(
              Path()
                ..moveTo(left - 2, y - 5)
                ..quadraticBezierTo(left + 50, y + 5, left + 102, y - 5),
              line(0xFF54472B, 0.9),
            );
          }
        }
        const seats = [
          (62.0, 1), (30.0, 0), (72.0, 1), (18.0, 2), (46.0, 0), (84.0, 0), //
          (38.0, 1), (66.0, 2), (76.0, 2), (12.0, 1),
        ];
        for (final (i, (x, wire)) in seats.take(count(2, 10)).indexed) {
          final t = x / 100;
          final y = wires[wire] - 5 + 20 * t * (1 - t);
          final way = i.isEven ? 1.0 : -1.0;
          canvas
            ..save()
            ..translate(x, y)
            ..scale(way, 1);
          final body = fill(0xFF3B3220);
          canvas
            ..drawOval(const Rect.fromLTWH(-5, -8.5, 10, 7.5), body)
            ..drawCircle(const Offset(3.8, -9.5), 2.9, body)
            ..drawPath(
              Path()
                ..moveTo(6, -10.3)
                ..lineTo(9.6, -9.2)
                ..lineTo(6, -8.4)
                ..close()
                ..moveTo(-3.5, -6)
                ..lineTo(-10.5, -1)
                ..lineTo(-3, -2)
                ..close(),
              body,
            )
            ..restore();
        }
      case 'seagulls':
        sky(0xFF9CC7D6);
        if (panorama) place();
        final left = panorama ? -wide / part : 0.0;
        if (back == null) {
          // На всём экране поверх моря стоит тёмный текст.
          canvas.drawRect(
            Rect.fromLTRB(left, 74, 100, 100),
            fill(panorama ? 0xFF5C9DB8 : 0xFF2F7191),
          );
        } else {
          canvas.drawLine(
            Offset(left, 74),
            const Offset(100, 74),
            line(0, 1.2),
          );
        }
        const flock = [
          (36.0, 34.0, 15.0), (70.0, 22.0, 9.0), (74.0, 52.0, 11.0), //
          (17.0, 58.0, 8.0), (48.0, 62.0, 6.0), (18.0, 15.0, 7.0), //
          (90.0, 38.0, 6.0), (52.0, 11.0, 5.0),
        ];
        for (final (x, y, w) in flock.take(count(2, 8))) {
          canvas.drawPath(
            Path()
              ..moveTo(x - w, y - w * 0.15)
              ..quadraticBezierTo(x - w * 0.5, y - w * 0.75, x, y)
              ..quadraticBezierTo(
                x + w * 0.5,
                y - w * 0.75,
                x + w,
                y - w * 0.15,
              ),
            line(0xFFFFFFFF, w / 5),
          );
        }
      default:
        // Чем «темнее» шум, тем больше в нём низких частот и крупнее зерно.
        final (color, grain, fine, coarse, loud) = switch (id) {
          'pink' => (0xFF8A3A5C, 0xFFF7BED2, 0.6, 1.7, 420),
          'brown' => (0xFF4A2F20, 0xFFCF9F72, 1.2, 3.2, 170),
          _ => (0xFF34373D, 0xFFF1F2F4, 0.35, 0.8, 1100),
        };
        sky(color);
        final paint = fill(grain);
        for (var i = 0; i < count(loud ~/ 6, loud) * wide / 100; i++) {
          canvas.drawCircle(
            Offset(at(0, wide), at(0, 100)),
            at(fine, coarse) * (panorama ? 0.4 : 1),
            paint,
          );
        }
    }
    canvas.restore();
  }
}
