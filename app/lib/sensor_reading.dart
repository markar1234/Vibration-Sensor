import 'dart:math';
import 'dart:typed_data';

/// Μία μέτρηση επιτάχυνσης X/Y/Z, όπως έρχεται από το notify characteristic.
///
/// Μορφή payload (12 bytes, βλ. mock_vibration_sensor.ino): 3 x float32
/// little-endian: [X][Y][Z]. Όταν μπει το πραγματικό ADXL380, η
/// tryParse() είναι το μόνο σημείο που πιθανόν θα χρειαστεί αλλαγή
/// (π.χ. αν η πραγματική μορφή γίνει raw int16 + scale factor).
class SensorReading {
  final double x;
  final double y;
  final double z;
  final DateTime timestamp;

  const SensorReading({
    required this.x,
    required this.y,
    required this.z,
    required this.timestamp,
  });

  /// Ευκλείδειο μέγεθος επιτάχυνσης (vector magnitude), σε g.
  double get magnitude => sqrt(x * x + y * y + z * z);

  static SensorReading? tryParse(List<int> bytes) {
    if (bytes.length < 12) return null;

    final data = ByteData.sublistView(Uint8List.fromList(bytes));

    return SensorReading(
      x: data.getFloat32(0, Endian.little),
      y: data.getFloat32(4, Endian.little),
      z: data.getFloat32(8, Endian.little),
      timestamp: DateTime.now(),
    );
  }
}
