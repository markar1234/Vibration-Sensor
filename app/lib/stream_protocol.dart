import 'dart:convert';
import 'dart:typed_data';

/// Ένα πακέτο ροής υψηλού ρυθμού. Η μορφή είναι ίδια σε BLE και Wi-Fi
/// (βλ. stream.h του firmware):
///   byte 0-3 : δείκτης του 1ου δείγματος (uint32, little-endian)
///   byte 4   : πλήθος σετ στο πακέτο
///   byte 5   : flags — bits 0-2 ενεργοί άξονες (X=1, Y=2, Z=4),
///              bits 3-4 εύρος (0 = ±4 g, 1 = ±8 g, 2 = ±16 g),
///              bit 5 ασυνέχεια (υπερχείλιση FIFO), bit 6 δεδομένα benchmark
///   byte 6.. : για κάθε σετ οι ενεργοί άξονες με σειρά X, Y, Z (int16 LE)
class StreamPacket {
  final int firstIndex;
  final int setCount;
  final int axesMask;
  final int rangeCode;
  final bool discontinuity;
  final bool benchmark;

  /// Τιμές σε g (0 για ανενεργό άξονα), μήκος setCount.
  final Float64List x;
  final Float64List y;
  final Float64List z;

  StreamPacket({
    required this.firstIndex,
    required this.setCount,
    required this.axesMask,
    required this.rangeCode,
    required this.discontinuity,
    required this.benchmark,
    required this.x,
    required this.y,
    required this.z,
  });

  static double lsbPerG(int rangeCode) {
    if (rangeCode == 1) return 3750.0;
    if (rangeCode == 2) return 1875.0;
    return 7500.0;
  }

  static StreamPacket? tryParse(List<int> raw) {
    if (raw.length < 6) return null;
    final bytes = raw is Uint8List ? raw : Uint8List.fromList(raw);
    final data = ByteData.sublistView(bytes);
    final first = data.getUint32(0, Endian.little);
    final n = bytes[4];
    final flags = bytes[5];
    final mask = flags & 0x07;
    final range = (flags >> 3) & 0x03;

    var nAxes = 0;
    for (var a = 0; a < 3; a++) {
      if (((mask >> a) & 1) == 1) nAxes++;
    }
    if (nAxes == 0 || n == 0 || bytes.length < 6 + n * 2 * nAxes) return null;

    final lsb = lsbPerG(range);
    final x = Float64List(n);
    final y = Float64List(n);
    final z = Float64List(n);
    var off = 6;
    for (var s = 0; s < n; s++) {
      if ((mask & 1) != 0) {
        x[s] = data.getInt16(off, Endian.little) / lsb;
        off += 2;
      }
      if ((mask & 2) != 0) {
        y[s] = data.getInt16(off, Endian.little) / lsb;
        off += 2;
      }
      if ((mask & 4) != 0) {
        z[s] = data.getInt16(off, Endian.little) / lsb;
        off += 2;
      }
    }

    return StreamPacket(
      firstIndex: first,
      setCount: n,
      axesMask: mask,
      rangeCode: range,
      discontinuity: (flags & 0x20) != 0,
      benchmark: (flags & 0x40) != 0,
      x: x,
      y: y,
      z: z,
    );
  }
}

/// Το κείμενο κατάστασης του firmware («κλειδί=τιμή κλειδί=τιμή ...») σε Map.
Map<String, String> parseStatusText(String text) {
  final out = <String, String>{};
  for (final part in text.split(' ')) {
    final i = part.indexOf('=');
    if (i > 0) out[part.substring(0, i)] = part.substring(i + 1);
  }
  return out;
}

// ---------------------------------------------------------------------------
// Wi-Fi: frames TCP [τύπος u8][μήκος u16 LE][δεδομένα]
// ---------------------------------------------------------------------------
const int kFrameStream = 1;
const int kFrameStatus = 2;
const int kFrameCommand = 3;

class TcpFrame {
  final int type;
  final Uint8List payload;
  const TcpFrame(this.type, this.payload);
}

/// Συναρμολογεί frames από τα κομμάτια που φέρνει το TCP (ένα frame μπορεί
/// να έρθει σπασμένο σε πολλά κομμάτια ή πολλά frames μαζί).
class TcpFrameParser {
  final List<int> _buf = <int>[];

  List<TcpFrame> feed(List<int> data) {
    _buf.addAll(data);
    final frames = <TcpFrame>[];
    var start = 0;
    while (_buf.length - start >= 3) {
      final type = _buf[start];
      final len = _buf[start + 1] | (_buf[start + 2] << 8);
      if (_buf.length - start < 3 + len) break;
      frames.add(TcpFrame(
        type,
        Uint8List.fromList(_buf.sublist(start + 3, start + 3 + len)),
      ));
      start += 3 + len;
    }
    if (start > 0) _buf.removeRange(0, start);
    return frames;
  }

  void clear() => _buf.clear();
}

Uint8List buildCommandFrame(String command) {
  final body = utf8.encode(command);
  final out = Uint8List(3 + body.length);
  out[0] = kFrameCommand;
  out[1] = body.length & 0xFF;
  out[2] = (body.length >> 8) & 0xFF;
  out.setRange(3, 3 + body.length, body);
  return out;
}
