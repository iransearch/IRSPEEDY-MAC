import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

// Original, unmodified ISO PNGs from the pinned desktop assets. Decode the
// small flags on demand and retain a stable key for Flutter's image cache.
class CountryFlag extends StatelessWidget {
  const CountryFlag(this.code, {super.key, this.size = 30});
  final String code;
  final double size;

  static final _cache = <String, Uint8List>{};
  static final _flags = rootBundle.loadString('branding/flags.json').then(
      (value) => (jsonDecode(value) as Map<String, dynamic>).cast<String, String>());

  @override
  Widget build(BuildContext context) => Container(
    width: size, height: size, clipBehavior: Clip.antiAlias,
    decoration: const BoxDecoration(shape: BoxShape.circle),
    foregroundDecoration: BoxDecoration(
        shape: BoxShape.circle, border: Border.all(color: const Color(0x14000000))),
    child: FutureBuilder<Map<String, String>>(
      future: _flags,
      builder: (_, snapshot) {
        final iso = code.toUpperCase();
        final data = snapshot.data?[iso];
        if (data == null) return Icon(Icons.public, size: size * .76);
        final bytes = _cache.putIfAbsent(iso, () => base64Decode(data));
        return Image.memory(bytes, fit: BoxFit.cover, excludeFromSemantics: true);
      },
    ),
  );
}

// Geometry and opaque fills of Mosaic.SmartSelection in ServerCountryPicker.
class FlagMosaic extends CustomPainter {
  const FlagMosaic();
  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 140, size.height / 58);
    canvas.clipRRect(RRect.fromRectAndRadius(
        const Rect.fromLTWH(0, 0, 140, 58), const Radius.circular(12)));
    final paint = Paint();
    void stripes(double x, List<int> colors) {
      canvas.save();
      canvas.clipPath(Path()..moveTo(x, 0)..lineTo(160, 0)
        ..lineTo(160, 58)..lineTo(x - 14, 58)..close());
      for (var i = 0; i < colors.length; i++) {
        canvas.drawRect(Rect.fromLTWH(0, 58 * i / colors.length, 140, 58 / colors.length + .5),
            paint..color = Color(colors[i]));
      }
      canvas.restore();
    }
    stripes(0, [0xff239f40, 0xffffffff, 0xffda0000]);
    stripes(40, [0xffe30a17]);
    canvas.save();
    canvas.translate(26.25, 5.25);
    canvas.scale(1.25);
    canvas.drawCircle(const Offset(16.5, 19), 8, paint..color = Colors.white);
    canvas.drawCircle(const Offset(19, 19), 6.6, paint..color = const Color(0xffe30a17));
    canvas.drawPath(Path()..moveTo(24, 13.5)..lineTo(25.3, 17.2)..lineTo(29.2, 17.3)
        ..lineTo(26.1, 19.6)..lineTo(27.2, 23.3)..lineTo(24, 21.1)..lineTo(20.8, 23.3)
        ..lineTo(21.9, 19.6)..lineTo(18.8, 17.3)..lineTo(22.7, 17.2)..close(),
        paint..color = Colors.white);
    canvas.restore();
    stripes(74, [0xff141414, 0xffd0021b, 0xfff5c518]);
    stripes(108, [0xffc8102e, 0xffffffff, 0xff21468b]);
    for (final x in [40.0, 74.0, 108.0]) {
      canvas.drawLine(Offset(x, 0), Offset(x - 14, 58), paint..color = Colors.white..strokeWidth = 3);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(FlagMosaic oldDelegate) => false;
}
