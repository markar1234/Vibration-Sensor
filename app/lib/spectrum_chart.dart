import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'theme.dart';

/// Απλό γράφημα φάσματος (CustomPainter, χωρίς εξωτερικό package): πλάτος
/// ανά συχνότητα από 0 έως fs/2. Κάθε στήλη pixel δείχνει το μέγιστο των
/// bins που της αντιστοιχούν, ώστε να μη «χάνονται» στενές κορυφές.
class SpectrumChart extends StatelessWidget {
  final Float64List spectrum; // g RMS ανά bin
  final double binHz;
  final double markerHz;      // κυρίαρχη συχνότητα (0 = χωρίς σημάδι)

  const SpectrumChart({
    super.key,
    required this.spectrum,
    required this.binHz,
    this.markerHz = 0,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 170,
      width: double.infinity,
      child: CustomPaint(
        painter: _SpectrumPainter(spectrum, binHz, markerHz),
      ),
    );
  }
}

class _SpectrumPainter extends CustomPainter {
  final Float64List spectrum;
  final double binHz;
  final double markerHz;

  _SpectrumPainter(this.spectrum, this.binHz, this.markerHz);

  static const double _labelHeight = 16;

  @override
  void paint(Canvas canvas, Size size) {
    final plotH = size.height - _labelHeight;
    final grid = Paint()
      ..color = AppColors.outline
      ..strokeWidth = 1;
    for (var i = 0; i <= 4; i++) {
      final y = plotH * i / 4;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }

    if (spectrum.length < 4 || binHz <= 0) return;
    final n = spectrum.length;
    final fMax = n * binHz;

    // Μέγιστο ανά στήλη pixel.
    final cols = math.max(1, size.width.floor());
    final colMax = Float64List(cols);
    var vMax = 1e-9;
    for (var k = 1; k < n; k++) {
      final c = math.min(cols - 1, (k * cols / n).floor());
      if (spectrum[k] > colMax[c]) colMax[c] = spectrum[k];
      if (spectrum[k] > vMax) vMax = spectrum[k];
    }

    final fill = Paint()
      ..color = AppColors.brand.withOpacity(0.25)
      ..style = PaintingStyle.fill;
    final line = Paint()
      ..color = AppColors.brand
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;
    final path = Path()..moveTo(0, plotH);
    final outline = Path();
    for (var c = 0; c < cols; c++) {
      final y = plotH * (1 - colMax[c] / vMax);
      path.lineTo(c.toDouble(), y);
      if (c == 0) {
        outline.moveTo(0, y);
      } else {
        outline.lineTo(c.toDouble(), y);
      }
    }
    path.lineTo(cols.toDouble(), plotH);
    path.close();
    canvas.drawPath(path, fill);
    canvas.drawPath(outline, line);

    if (markerHz > 0 && markerHz < fMax) {
      final x = size.width * markerHz / fMax;
      final marker = Paint()
        ..color = AppColors.statusWarning
        ..strokeWidth = 1;
      canvas.drawLine(Offset(x, 0), Offset(x, plotH), marker);
    }

    // Ετικέτες άξονα συχνοτήτων: 0, fs/4, fs/2.
    for (var i = 0; i <= 2; i++) {
      final f = fMax * i / 2;
      final tp = TextPainter(
        text: TextSpan(
          text: '${f.round()} Hz',
          style: const TextStyle(color: AppColors.textSecondary, fontSize: 10),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final maxX = math.max(0.0, size.width - tp.width);
      final x = (size.width * i / 2 - tp.width / 2).clamp(0.0, maxX).toDouble();
      tp.paint(canvas, Offset(x, plotH + 2));
    }
  }

  @override
  bool shouldRepaint(covariant _SpectrumPainter old) => true;
}
