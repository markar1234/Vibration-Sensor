import 'dart:math' as math;
import 'dart:typed_data';

const double kGravity = 9.80665; // m/s² ανά g

/// Διάρκεια του παραθύρου για τη στατική επιτάχυνση και τον κραδασμό.
/// 2 s: οι τιμές είναι σταθερές στην οθόνη και ένα στιγμιαίο χτύπημα δεν
/// «πετάει» την ένδειξη ψηλά.
const double kWindowSeconds = 2.0;

/// Αποτελέσματα ανάλυσης των τελευταίων ~2 s.
class VibrationMetrics {
  /// Ρυθμός δειγματοληψίας ανά άξονα (δείγματα/s).
  final double sampleRate;

  /// Στατική επιτάχυνση ανά άξονα (g): ο μέσος όρος, δηλαδή η βαρύτητα
  /// μοιρασμένη στους άξονες ανάλογα με την κλίση της συσκευής.
  final List<double> gravityG;

  /// Κραδασμός ανά άξονα (g): RMS της απόκλισης από τον μέσο όρο.
  final List<double> vibrationG;

  /// Μέγιστη απόκλιση από τον μέσο όρο ανά άξονα (g).
  final List<double> peakG;

  /// Συνολικός κραδασμός √(X² + Y² + Z²) σε g. Αυτός συγκρίνεται με τα όρια.
  final double vibrationTotalG;

  /// peak / RMS στον άξονα με τον μεγαλύτερο κραδασμό (κρούσεις -> μεγάλος).
  final double crestFactor;

  /// Κυρίαρχη συχνότητα (Hz), 0 αν δεν υπάρχει αρκετό φάσμα.
  final double dominantHz;

  /// Ταχύτητα δόνησης RMS 10–1000 Hz σε mm/s (ISO 10816), για τις λεπτομέρειες.
  final double velocityRmsMmS;

  /// Φάσμα: RMS πλάτος ανά bin σε g (άθροισμα των τριών αξόνων).
  final Float64List spectrumG;

  /// Πλάτος ενός bin του φάσματος σε Hz.
  final double binHz;

  const VibrationMetrics({
    required this.sampleRate,
    required this.gravityG,
    required this.vibrationG,
    required this.peakG,
    required this.vibrationTotalG,
    required this.crestFactor,
    required this.dominantHz,
    required this.velocityRmsMmS,
    required this.spectrumG,
    required this.binHz,
  });

  bool get hasSpectrum => spectrumG.isNotEmpty;

  /// Μέτρο της στατικής επιτάχυνσης (≈ 1 g όταν η συσκευή είναι ακίνητη).
  double get gravityTotalG => math.sqrt(gravityG[0] * gravityG[0] +
      gravityG[1] * gravityG[1] +
      gravityG[2] * gravityG[2]);

  /// Ζώνη ISO 10816 (Ομάδα 2, άκαμπτη έδραση: 1,4 / 2,8 / 4,5 mm/s).
  /// Ενδεικτική: αφορά βιομηχανικές μηχανές σε μόνιμη λειτουργία.
  String get isoZone {
    if (velocityRmsMmS < 1.4) return 'A';
    if (velocityRmsMmS < 2.8) return 'B';
    if (velocityRmsMmS < 4.5) return 'C';
    return 'D';
  }
}

/// Κρατάει τα πιο πρόσφατα δείγματα (ring buffer) και υπολογίζει τα
/// μεγέθη του κραδασμού.
class SignalProcessor {
  SignalProcessor({this.capacity = 16384})
      : _x = Float64List(capacity),
        _y = Float64List(capacity),
        _z = Float64List(capacity);

  /// Δείγματα ανά άξονα (16384 = 2 s στα 8 kHz).
  final int capacity;
  final Float64List _x;
  final Float64List _y;
  final Float64List _z;
  int _write = 0;
  int _count = 0;
  final Map<int, Float64List> _windows = <int, Float64List>{};

  /// Ρυθμός δειγματοληψίας ανά άξονα· τον ορίζει το SensorState από την
  /// κατάσταση της πλακέτας.
  double sampleRate = 0;

  int get count => _count;

  void reset() {
    _write = 0;
    _count = 0;
  }

  void add(Float64List x, Float64List y, Float64List z) {
    final n = x.length;
    for (var i = 0; i < n; i++) {
      _x[_write] = x[i];
      _y[_write] = y[i];
      _z[_write] = z[i];
      _write++;
      if (_write == capacity) _write = 0;
    }
    _count = math.min(capacity, _count + n);
  }

  void addOne(double x, double y, double z) {
    _x[_write] = x;
    _y[_write] = y;
    _z[_write] = z;
    _write++;
    if (_write == capacity) _write = 0;
    if (_count < capacity) _count++;
  }

  /// Τα τελευταία n δείγματα ενός άξονα, σε χρονολογική σειρά.
  Float64List _last(Float64List src, int n) {
    final out = Float64List(n);
    var idx = _write - n;
    if (idx < 0) idx += capacity;
    for (var i = 0; i < n; i++) {
      out[i] = src[idx];
      idx++;
      if (idx == capacity) idx = 0;
    }
    return out;
  }

  Float64List _hann(int n) {
    final cached = _windows[n];
    if (cached != null) return cached;
    final w = Float64List(n);
    for (var i = 0; i < n; i++) {
      w[i] = 0.5 - 0.5 * math.cos(2 * math.pi * i / n);
    }
    _windows[n] = w;
    return w;
  }

  VibrationMetrics? compute() {
    if (sampleRate <= 0 || _count < 16) return null;

    // ---- Στατική επιτάχυνση και κραδασμός, παράθυρο 2 s ----
    final nWin = math.min(
        math.min(_count, capacity), math.max(16, (sampleRate * kWindowSeconds).round()));
    final axes = <Float64List>[_last(_x, nWin), _last(_y, nWin), _last(_z, nWin)];
    final gravity = List<double>.filled(3, 0);
    final vibration = List<double>.filled(3, 0);
    final peak = List<double>.filled(3, 0);
    for (var a = 0; a < 3; a++) {
      final d = axes[a];
      var sum = 0.0;
      for (final v in d) {
        sum += v;
      }
      final mean = sum / nWin;
      var sum2 = 0.0;
      var pk = 0.0;
      for (final v in d) {
        final dv = v - mean;
        sum2 += dv * dv;
        final ad = dv.abs();
        if (ad > pk) pk = ad;
      }
      gravity[a] = mean;
      vibration[a] = math.sqrt(sum2 / nWin);
      peak[a] = pk;
    }
    final total = math.sqrt(vibration[0] * vibration[0] +
        vibration[1] * vibration[1] +
        vibration[2] * vibration[2]);
    var aMax = 0;
    for (var a = 1; a < 3; a++) {
      if (vibration[a] > vibration[aMax]) aMax = a;
    }
    final crest = vibration[aMax] > 1e-9 ? peak[aMax] / vibration[aMax] : 0.0;

    // ---- Φάσμα: FFT 2^k δειγμάτων (~1 s, έως 8192) ----
    final limit = math.min(_count, math.min((sampleRate * 2).round(), 8192));
    var nFft = 1;
    while (nFft * 2 <= limit) {
      nFft *= 2;
    }

    var dominant = 0.0;
    var vRms = 0.0;
    var binHz = 0.0;
    var spectrum = Float64List(0);
    if (nFft >= 64 && sampleRate >= 20) {
      final half = nFft ~/ 2;
      final window = _hann(nFft);
      var w2 = 0.0;
      for (final w in window) {
        w2 += w * w;
      }
      // Μέση τετραγωνική τιμή ανά bin σε (m/s²)², άθροισμα των αξόνων:
      // P[k] = 2·|X[k]|² / (N·Σw²)  -> Σ P[k] = μέση τετραγωνική τιμή.
      final power = Float64List(half);
      final re = Float64List(nFft);
      final im = Float64List(nFft);
      for (final src in <Float64List>[_x, _y, _z]) {
        final d = _last(src, nFft);
        var m = 0.0;
        for (final v in d) {
          m += v;
        }
        m /= nFft;
        for (var i = 0; i < nFft; i++) {
          re[i] = (d[i] - m) * kGravity * window[i];
          im[i] = 0.0;
        }
        _fft(re, im);
        for (var k = 1; k < half; k++) {
          power[k] += 2.0 * (re[k] * re[k] + im[k] * im[k]) / (nFft * w2);
        }
      }
      binHz = sampleRate / nFft;

      // Κυρίαρχη συχνότητα (πάνω από 2 Hz), με παραβολική παρεμβολή.
      final kStart = math.max(1, (2.0 / binHz).ceil());
      var kBest = kStart;
      for (var k = kStart; k < half; k++) {
        if (power[k] > power[kBest]) kBest = k;
      }
      if (kBest < half && power[kBest] > 0) {
        var delta = 0.0;
        if (kBest > 1 && kBest < half - 1) {
          final a = math.log(power[kBest - 1] + 1e-30);
          final b = math.log(power[kBest] + 1e-30);
          final c = math.log(power[kBest + 1] + 1e-30);
          final den = a - 2 * b + c;
          if (den.abs() > 1e-12) delta = 0.5 * (a - c) / den;
          if (delta.abs() > 1) delta = 0;
        }
        dominant = (kBest + delta) * binHz;
      }

      // Ταχύτητα δόνησης RMS 10–1000 Hz: v = a / (2πf) ανά bin.
      final fMax = math.min(1000.0, sampleRate / 2);
      var v2 = 0.0;
      for (var k = 1; k < half; k++) {
        final f = k * binHz;
        if (f >= 10.0 && f <= fMax) {
          final w = 2 * math.pi * f;
          v2 += power[k] / (w * w);
        }
      }
      vRms = math.sqrt(v2) * 1000.0; // m/s -> mm/s

      spectrum = Float64List(half);
      for (var k = 0; k < half; k++) {
        spectrum[k] = math.sqrt(power[k]) / kGravity; // g RMS ανά bin
      }
    }

    return VibrationMetrics(
      sampleRate: sampleRate,
      gravityG: gravity,
      vibrationG: vibration,
      peakG: peak,
      vibrationTotalG: total,
      crestFactor: crest,
      dominantHz: dominant,
      velocityRmsMmS: vRms,
      spectrumG: spectrum,
      binHz: binHz,
    );
  }

  /// FFT radix-2, επιτόπου (το μήκος πρέπει να είναι δύναμη του 2).
  static void _fft(Float64List re, Float64List im) {
    final n = re.length;
    for (var i = 1, j = 0; i < n; i++) {
      var bit = n >> 1;
      while ((j & bit) != 0) {
        j ^= bit;
        bit >>= 1;
      }
      j ^= bit;
      if (i < j) {
        final tr = re[i];
        re[i] = re[j];
        re[j] = tr;
        final ti = im[i];
        im[i] = im[j];
        im[j] = ti;
      }
    }
    for (var len = 2; len <= n; len <<= 1) {
      final ang = -2 * math.pi / len;
      final wlr = math.cos(ang);
      final wli = math.sin(ang);
      final halfLen = len >> 1;
      for (var i = 0; i < n; i += len) {
        var wr = 1.0;
        var wi = 0.0;
        for (var k = 0; k < halfLen; k++) {
          final p = i + k;
          final q = p + halfLen;
          final vr = re[q] * wr - im[q] * wi;
          final vi = re[q] * wi + im[q] * wr;
          re[q] = re[p] - vr;
          im[q] = im[p] - vi;
          re[p] = re[p] + vr;
          im[p] = im[p] + vi;
          final nwr = wr * wlr - wi * wli;
          wi = wr * wli + wi * wlr;
          wr = nwr;
        }
      }
    }
  }
}
