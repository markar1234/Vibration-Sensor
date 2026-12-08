import 'package:flutter/material.dart';

import 'sensor_reading.dart';
import 'theme.dart';

/// Απλό, dependency-free line chart (CustomPainter) για τους 3 άξονες
/// επιτάχυνσης. Σκόπιμα δεν χρησιμοποιεί εξωτερικό charting package (π.χ.
/// fl_chart), ώστε να μην προστεθεί νέο SDK-compatibility ρίσκο πάνω στο
/// ήδη παλιό, pinned Dart 2.19.6 setup.
class VibrationChart extends StatelessWidget {
  final List<SensorReading> readings;

  const VibrationChart({super.key, required this.readings});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 220,
      width: double.infinity,
      child: CustomPaint(
        painter: _VibrationChartPainter(readings: readings),
      ),
    );
  }
}

class _VibrationChartPainter extends CustomPainter {
  final List<SensorReading> readings;

  _VibrationChartPainter({required this.readings});

  @override
  void paint(Canvas canvas, Size size) {
    _drawGrid(canvas, size);

    if (readings.length < 2) return;

    double minVal = readings.first.x;
    double maxVal = readings.first.x;

    for (final r in readings) {
      for (final v in [r.x, r.y, r.z]) {
        if (v < minVal) minVal = v;
        if (v > maxVal) maxVal = v;
      }
    }

    final padding = (maxVal - minVal) * 0.15;
    minVal -= padding;
    maxVal += padding;

    // Ελάχιστο εύρος, ώστε να μη "χτυπάει" το scale όταν όλες οι τιμές
    // είναι πολύ κοντά μεταξύ τους.
    if (maxVal - minVal < 0.5) {
      final mid = (maxVal + minVal) / 2;
      minVal = mid - 0.25;
      maxVal = mid + 0.25;
    }

    _drawLine(canvas, size, readings.map((r) => r.x).toList(), minVal, maxVal,
        AppColors.chartX);
    _drawLine(canvas, size, readings.map((r) => r.y).toList(), minVal, maxVal,
        AppColors.chartY);
    _drawLine(canvas, size, readings.map((r) => r.z).toList(), minVal, maxVal,
        AppColors.chartZ);
  }

  void _drawGrid(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = AppColors.outline
      ..strokeWidth = 1;

    const horizontalLines = 4;
    for (int i = 0; i <= horizontalLines; i++) {
      final y = size.height * i / horizontalLines;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }

    const verticalLines = 6;
    for (int i = 0; i <= verticalLines; i++) {
      final x = size.width * i / verticalLines;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
  }

  void _drawLine(
    Canvas canvas,
    Size size,
    List<double> values,
    double minVal,
    double maxVal,
    Color color,
  ) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round;

    final path = Path();
    final n = values.length;
    final range = maxVal - minVal;

    for (int i = 0; i < n; i++) {
      final x = n > 1 ? size.width * i / (n - 1) : 0.0;
      final normalized = range == 0 ? 0.5 : (values[i] - minVal) / range;
      final y = size.height * (1 - normalized);

      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }

    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _VibrationChartPainter oldDelegate) => true;
}
