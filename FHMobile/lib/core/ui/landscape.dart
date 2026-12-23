import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

class Brand extends StatelessWidget {
  const Brand({super.key});

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Container(
        width: 42,
        height: 42,
        decoration: BoxDecoration(
          color: const Color(0xffbcf5cf),
          borderRadius: BorderRadius.circular(14),
        ),
        child: const Icon(
          Icons.stacked_line_chart_rounded,
          color: Color(0xff083933),
          size: 29,
        ),
      ),
      const SizedBox(width: 12),
      const Flexible(
        child: Text(
          'Finance Helper',
          style: TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w800,
            fontSize: 21,
            letterSpacing: -0.7,
          ),
        ),
      ),
    ],
  );
}

class Landscape extends CustomPainter {
  const Landscape();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final bounds = Offset.zero & size;
    canvas.clipRect(bounds);
    canvas.drawRect(
      bounds,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color(0xff072f30),
            Color(0xff105750),
            Color(0xff57aa8e),
            Color(0xfff2dc9e),
          ],
          stops: [0, .4, .68, 1],
        ).createShader(bounds),
    );
    final random = math.Random(17);
    final compact = w > h * 1.45;
    final radius = math.min(w * .122, h * .165);
    final center = Offset(w * .706, h * (compact ? .55 : .618));
    canvas.drawCircle(
      center,
      radius * 2.7,
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0x55ffe89f), Color(0x00fff7c0)],
        ).createShader(Rect.fromCircle(center: center, radius: radius * 2.7)),
    );
    for (var i = 0; i < (compact ? 30 : 100); i++) {
      final at = Offset(w * random.nextDouble(), h * random.nextDouble() * .66);
      canvas.drawCircle(
        at,
        .45 + random.nextDouble(),
        Paint()..color = const Color(0x72e7fcd9),
      );
    }
    for (var i = 1; i < 5; i++) {
      canvas.drawCircle(
        center,
        radius * (1 + i * .42),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = .8
          ..color = const Color(0x35feffd7),
      );
    }
    canvas.drawCircle(center, radius, Paint()..color = const Color(0xffffdc89));
    canvas.scale(w / 500, h / 660);
    void layer(int color, Path edge) {
      final path = edge
        ..lineTo(505, 665)
        ..lineTo(-5, 665)
        ..close();
      canvas.drawPath(path, Paint()..color = Color(color));
    }

    layer(
      0xff7ac4a3,
      Path()
        ..moveTo(-5, 370)
        ..cubicTo(70, 357, 160, 444, 260, 439)
        ..cubicTo(340, 430, 415, 341, 505, 336),
    );
    layer(
      0xff499c82,
      Path()
        ..moveTo(-5, 402)
        ..cubicTo(84, 346, 270, 507, 372, 473)
        ..quadraticBezierTo(465, 410, 505, 391),
    );
    layer(
      0xff26776a,
      Path()
        ..moveTo(-5, 428)
        ..cubicTo(175, 532, 275, 526, 505, 403),
    );
    layer(
      0xff135853,
      Path()
        ..moveTo(-5, 456)
        ..cubicTo(117, 438, 285, 646, 505, 473),
    );
    layer(
      0xff093b39,
      Path()
        ..moveTo(-5, 586)
        ..cubicTo(198, 483, 230, 640, 505, 490),
    );

    canvas.drawPath(
      Path()
        ..moveTo(327, 491)
        ..cubicTo(170, 524, 455, 533, 295, 577)
        ..cubicTo(162, 615, 272, 620, 391, 667)
        ..lineTo(98, 667)
        ..cubicTo(60, 625, 154, 586, 270, 567)
        ..cubicTo(448, 539, 160, 521, 327, 491),
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xffffedaa), Color(0xff88d8b8), Color(0xff2e8c82)],
        ).createShader(const Rect.fromLTWH(60, 490, 300, 175)),
    );
    for (var i = 0; i < 54; i++) {
      final x = random.nextDouble() * 500;
      if (x > 145 && x < 355) continue;
      final base = x < 145 ? 595 - x * .22 : 577 - (x - 355) * .5;
      final length = (12 + random.nextDouble() * 50) * (compact ? .68 : 1);
      final tree = Path()..moveTo(x, base - length);
      for (final side in [1, -1]) {
        tree.moveTo(x, base - length);
        for (var level = 1; level <= 4; level++) {
          tree.lineTo(
            x + side * length * (.065 + level * .03),
            base - length * (1 - level * .26),
          );
          tree.lineTo(
            x + side * length * .04,
            base - length * (1 - level * .24),
          );
        }
        tree.lineTo(x, base + 7);
      }
      canvas.drawPath(tree, Paint()..color = const Color(0xff093b39));
    }
    layer(
      0xff062e2f,
      Path()
        ..moveTo(-5, 506)
        ..cubicTo(68, 556, 174, 574, 102, 665)
        ..lineTo(505, 665)
        ..lineTo(505, 567)
        ..cubicTo(444, 603, 330, 582, 302, 665),
    );
  }

  @override
  bool shouldRepaint(Landscape oldDelegate) => false;
}
