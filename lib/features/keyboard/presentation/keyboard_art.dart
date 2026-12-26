import 'package:flutter/material.dart';

/// Цвета набора: буквы, служебные клавиши, их нижняя кромка, надпись, корпус.
typedef KeyboardLook = ({
  Color key,
  Color mod,
  Color edge,
  Color ink,
  Color shell,
});

KeyboardLook _look(int key, int mod, int edge, int ink, int shell) => (
  key: Color(0xFF000000 | key),
  mod: Color(0xFF000000 | mod),
  edge: Color(0xFF000000 | edge),
  ink: Color(0xFF000000 | ink),
  shell: Color(0xFF000000 | shell),
);

final _looks = {
  'brown': _look(0x4B4643, 0x4B4643, 0x2B2724, 0xF1EBDD, 0x6B4A33),
  'red': _look(0x4B4643, 0x4B4643, 0x2B2724, 0xF1EBDD, 0xA6392F),
  'apex-pro-tkl-v2': _look(0x2A2C30, 0x2A2C30, 0x121316, 0xF2A65A, 0x3C3F45),
  'logitech-g915-tkl-brown': _look(
    0x34373C,
    0x34373C,
    0x1B1D20,
    0x7CC7F2,
    0x5A6068,
  ),
  'ibm-model-m': _look(0xEFEBDD, 0xCFC9B8, 0xA59E8B, 0x2C2A26, 0xD9D3C2),
  'hhkb-hybrid': _look(0xF4F1EA, 0xDAD6CC, 0xB9B4A8, 0x333333, 0xE7E3D9),
  'whitefox': _look(0xFFFFFF, 0xCFE1EA, 0xAFC1CB, 0x2B4552, 0xEDF2F4),
  'keychron-k10': _look(0x6A6E74, 0x4C5056, 0x33363A, 0xFFFFFF, 0x25272A),
  'dell-d510': _look(0x2F3237, 0x2F3237, 0x191B1E, 0xDDE3EA, 0x8C939C),
  'razer-ultimate': _look(0x26282B, 0x26282B, 0x0F1011, 0x7BE06A, 0x17191B),
  'razer-2013': _look(0x303236, 0x303236, 0x141517, 0x7BE06A, 0x0E0F10),
  'razer-tournament': _look(0x26282B, 0x26282B, 0x0F1011, 0xE9EDEA, 0x2F5B33),
  'corsair-k70': _look(0x232427, 0x232427, 0x0D0E0F, 0xFF7A6E, 0x5E6166),
  'corsair-k95-red': _look(0x232427, 0x232427, 0x0D0E0F, 0xF3F3F3, 0x7A2A26),
  'corsair-k95-brown': _look(0x232427, 0x3A3C40, 0x0D0E0F, 0xF6D365, 0x9A9DA2),
  'ducky-miya': _look(0xFBE9EA, 0xF0B9C2, 0xCF909B, 0x5B2C36, 0xFFF6F5),
  'apple-iie': _look(0x8A7A66, 0x8A7A66, 0x5E5243, 0xF7F0E2, 0xD8CDB4),
  'apple-pro': _look(0xFFFFFF, 0xFFFFFF, 0xC4CCD4, 0x4A5560, 0xB9C7D3),
  'apple-aluminum': _look(0xFDFDFD, 0xFDFDFD, 0xB9BDC1, 0x3A3D40, 0xD3D6D9),
  'microsoft': _look(0xE9E6DC, 0xCBD0D6, 0xA3A79F, 0x2E3338, 0x6F7F92),
};

KeyboardLook keyboardLook(String? id) => _looks[id] ?? _looks['ibm-model-m']!;

const _rows = [
  [
    ('Esc', 1.25),
    ('1', 1.0),
    ('2', 1.0),
    ('3', 1.0),
    ('4', 1.0),
    ('5', 1.0),
    ('6', 1.0),
    ('7', 1.0),
    ('8', 1.0),
    ('9', 1.0),
    ('0', 1.0),
    ('Backspace', 2.25),
  ],
  [
    ('Tab', 1.75),
    ('Й', 1.0),
    ('Ц', 1.0),
    ('У', 1.0),
    ('К', 1.0),
    ('Е', 1.0),
    ('Н', 1.0),
    ('Г', 1.0),
    ('Ш', 1.0),
    ('Щ', 1.0),
    ('З', 1.0),
    ('Х', 1.75),
  ],
  [
    ('Caps', 2.0),
    ('Ф', 1.0),
    ('Ы', 1.0),
    ('В', 1.0),
    ('А', 1.0),
    ('П', 1.0),
    ('Р', 1.0),
    ('О', 1.0),
    ('Л', 1.0),
    ('Д', 1.0),
    ('Enter', 2.5),
  ],
  [
    ('Shift', 2.5),
    ('Я', 1.0),
    ('Ч', 1.0),
    ('С', 1.0),
    ('М', 1.0),
    ('И', 1.0),
    ('Т', 1.0),
    ('Ь', 1.0),
    ('Б', 1.0),
    ('Shift', 3.0),
  ],
  [('Ctrl', 1.5), ('Alt', 1.5), ('', 7.5), ('Alt', 1.5), ('Ctrl', 1.5)],
];

/// Клавиши всей клавиатуры в пределах [size].
List<(Rect, String)> _board(Size size) {
  final unit = size.width / 700;
  final gap = 5 * unit;
  final area = (Offset.zero & size).deflate(14 * unit);
  final height = (area.height - 4 * unit - gap * 4 * 1.6) / 5;
  final keys = <(Rect, String)>[];
  for (final (row, items) in _rows.indexed) {
    final units = items.fold(0.0, (sum, key) => sum + key.$2);
    final share = (area.width - gap * (items.length - 1)) / units;
    var x = area.left;
    for (final (label, width) in items) {
      keys.add((
        Rect.fromLTWH(
          x,
          area.top + row * (height + gap * 1.6),
          share * width,
          height,
        ),
        label,
      ));
      x += share * width + gap;
    }
  }
  return keys;
}

List<(Rect, String)> _sample(Size size) {
  var x = (size.width - 146) / 2;
  final y = (size.height - 40) / 2;
  return [
    for (final (label, width) in const [
      ('В', 38.0),
      ('О', 38.0),
      ('Enter', 58.0),
    ])
      (Rect.fromLTWH((x += width + 6) - width - 6, y, width, 36), label),
  ];
}

/// Клавиатура выбранного набора. Клавишу можно нажать: [onKey] получает группу
/// звука — буква, пробел, Enter или Backspace.
class KeyboardBoard extends StatefulWidget {
  const KeyboardBoard({super.key, required this.look, this.onKey});
  final KeyboardLook look;
  final ValueChanged<int>? onKey;

  @override
  State<KeyboardBoard> createState() => _KeyboardBoardState();
}

class _KeyboardBoardState extends State<KeyboardBoard> {
  int? _down;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: AspectRatio(
      aspectRatio: 700 / 288,
      child: LayoutBuilder(
        builder: (context, box) {
          final keys = _board(box.biggest);
          return GestureDetector(
            onTapDown: widget.onKey == null
                ? null
                : (tap) {
                    final index = keys.indexWhere(
                      (key) => key.$1.contains(tap.localPosition),
                    );
                    if (index >= 0) setState(() => _down = index);
                  },
            onTapUp: (_) {
              final index = _down;
              if (index == null) return;
              setState(() => _down = null);
              widget.onKey?.call(switch (keys[index].$2) {
                '' => 1,
                'Enter' => 2,
                'Backspace' => 3,
                _ => 0,
              });
            },
            onTapCancel: () => setState(() => _down = null),
            child: CustomPaint(
              size: box.biggest,
              painter: _KeysPainter(
                look: widget.look,
                layout: _board,
                down: _down,
                radius: 16,
                family: DefaultTextStyle.of(context).style.fontFamily,
              ),
            ),
          );
        },
      ),
    ),
  );
}

/// Три клавиши набора на его корпусе: плитка каталога.
class KeyboardSample extends StatelessWidget {
  const KeyboardSample({super.key, required this.look});
  final KeyboardLook look;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: CustomPaint(
      size: const Size(double.infinity, 84),
      painter: _KeysPainter(
        look: look,
        layout: _sample,
        radius: 12,
        family: DefaultTextStyle.of(context).style.fontFamily,
      ),
    ),
  );
}

class _KeysPainter extends CustomPainter {
  const _KeysPainter({
    required this.look,
    required this.layout,
    required this.radius,
    required this.family,
    this.down,
  });
  final KeyboardLook look;
  final List<(Rect, String)> Function(Size) layout;
  final double radius;
  final String? family;
  final int? down;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius)),
      Paint()..color = look.shell,
    );
    for (final (index, (place, label)) in layout(size).indexed) {
      final lift = place.height * 0.1;
      final corner = Radius.circular(place.height * 0.17);
      final rect = index == down ? place.translate(0, lift * 0.75) : place;
      final wide = label.length != 1;
      canvas.drawRRect(
        RRect.fromRectAndRadius(place.translate(0, lift), corner),
        Paint()..color = look.edge,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, corner),
        Paint()..color = wide ? look.mod : look.key,
      );
      final text = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(
            fontFamily: family,
            fontSize: place.height * (wide ? 0.27 : 0.34),
            fontWeight: FontWeight.w500,
            color: look.ink,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout(maxWidth: rect.width);
      text.paint(canvas, rect.center - text.size.center(Offset.zero));
      text.dispose();
    }
  }

  @override
  bool shouldRepaint(_KeysPainter old) =>
      old.look != look || old.down != down || old.family != family;
}
