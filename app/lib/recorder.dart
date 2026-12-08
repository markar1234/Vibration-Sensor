import 'dart:io';
import 'dart:typed_data';

import 'signal_processor.dart';

/// Φάκελος για τις καταγραφές, χωρίς επιπλέον packages. Δοκιμάζει με τη σειρά:
///  1. Download/VibrationMonitor  (εύκολο να βρεθεί· Android 11 και νεότερα)
///  2. Android/data/<πακέτο>/files/recordings  (πάντα επιτρεπτό, ορατό μέσω USB)
///  3. εσωτερικός φάκελος της εφαρμογής (τελευταία λύση)
Future<Directory> recordingsDirectory() async {
  final candidates = <String>[];
  if (Platform.isAndroid) {
    candidates.add('/storage/emulated/0/Download/VibrationMonitor');
    final pkg = _androidPackageName();
    if (pkg != null) {
      candidates.add('/storage/emulated/0/Android/data/$pkg/files/recordings');
    }
  }
  candidates.add('${Directory.systemTemp.parent.path}/files/recordings');
  candidates.add('${Directory.systemTemp.path}/recordings');

  for (final path in candidates) {
    try {
      final dir = Directory(path);
      await dir.create(recursive: true);
      // Δοκιμαστική εγγραφή: μερικοί φάκελοι «δημιουργούνται» αλλά δεν γράφονται.
      final probe = File('$path/.probe');
      await probe.writeAsString('ok', flush: true);
      await probe.delete();
      return dir;
    } catch (_) {
      // επόμενη επιλογή
    }
  }
  return Directory.systemTemp;
}

/// Όνομα πακέτου από τον προσωρινό φάκελο (/data/user/0/<πακέτο>/cache).
String? _androidPackageName() {
  final parts = Directory.systemTemp.path.split('/');
  for (var i = 1; i < parts.length - 1; i++) {
    final userPath = parts[i] == '0' && i >= 2 && parts[i - 1] == 'user';
    final dataPath = parts[i] == 'data' && parts[i - 1] == 'data';
    if (userPath || dataPath) {
      final pkg = parts[i + 1];
      if (pkg.contains('.')) return pkg;
    }
  }
  return null;
}

/// Μία καταγραφή = τα αρχεία με το ίδιο όνομα (vib_<ημερομηνία>_<ώρα>).
class RecordingInfo {
  final String name;
  final List<File> files;
  final int totalBytes;

  const RecordingInfo(this.name, this.files, this.totalBytes);

  bool get hasRaw => files.any((f) => f.path.endsWith('_raw.csv'));
}

/// Οι καταγραφές του φακέλου, οι πιο πρόσφατες πρώτες.
Future<List<RecordingInfo>> listRecordings() async {
  final dir = await recordingsDirectory();
  final groups = <String, List<File>>{};
  try {
    await for (final entity in dir.list()) {
      if (entity is! File) continue;
      final fileName = entity.uri.pathSegments.last;
      if (!fileName.startsWith('vib_')) continue;
      final m = RegExp(r'^(vib_\d{8}_\d{6})').firstMatch(fileName);
      final key = m != null ? m.group(1)! : fileName;
      groups.putIfAbsent(key, () => <File>[]).add(entity);
    }
  } catch (_) {}
  final result = <RecordingInfo>[];
  for (final entry in groups.entries) {
    var bytes = 0;
    for (final f in entry.value) {
      try {
        bytes += await f.length();
      } catch (_) {}
    }
    entry.value.sort((a, b) => a.path.compareTo(b.path));
    result.add(RecordingInfo(entry.key, entry.value, bytes));
  }
  result.sort((a, b) => b.name.compareTo(a.name));
  return result;
}

Future<void> deleteRecording(RecordingInfo recording) async {
  for (final f in recording.files) {
    try {
      await f.delete();
    } catch (_) {}
  }
}

String _two(int n) => n.toString().padLeft(2, '0');

String _stamp(DateTime t) =>
    '${t.year}${_two(t.month)}${_two(t.day)}_${_two(t.hour)}${_two(t.minute)}${_two(t.second)}';

/// Καταγραφή σε αρχεία CSV (κόμμα ως διαχωριστικό, τελεία για δεκαδικά):
///  - <όνομα>_metrics.csv : τα μεγέθη της οθόνης, 4 φορές το δευτερόλεπτο
///  - <όνομα>_raw.csv     : όλα τα δείγματα X/Y/Z σε g (αν ζητηθεί)
///  - <όνομα>_info.txt    : ρυθμίσεις της πλακέτας τη στιγμή της έναρξης
class VibrationRecorder {
  VibrationRecorder._(this.directory, this.baseName, this._metrics, this._raw,
      this._rate, this.startTime);

  final Directory directory;
  final String baseName;
  final IOSink _metrics;
  final IOSink? _raw;
  final DateTime startTime;

  double _rate;
  int? _indexBase;
  double _timeBase = 0;
  int _bytes = 0;
  int _rawRows = 0;
  int _metricRows = 0;
  bool _closed = false;

  int get bytesWritten => _bytes;
  int get rawRows => _rawRows;
  int get metricRows => _metricRows;
  bool get hasRaw => _raw != null;
  Duration get elapsed => DateTime.now().difference(startTime);
  String get metricsPath => '${directory.path}/${baseName}_metrics.csv';
  String get rawPath => '${directory.path}/${baseName}_raw.csv';

  static Future<VibrationRecorder> start({
    required bool includeRaw,
    required double sampleRate,
    required Map<String, String> deviceStatus,
    required String source,
  }) async {
    final dir = await recordingsDirectory();
    final now = DateTime.now();
    final base = 'vib_${_stamp(now)}';

    final metrics = File('${dir.path}/${base}_metrics.csv').openWrite();
    metrics.writeln('time_s,vibration_g,vib_x_g,vib_y_g,vib_z_g,'
        'static_x_g,static_y_g,static_z_g,static_total_g,dominant_hz,state');

    IOSink? raw;
    if (includeRaw) {
      raw = File('${dir.path}/${base}_raw.csv').openWrite();
      raw.writeln('sample,time_s,x_g,y_g,z_g');
    }

    final info = StringBuffer()
      ..writeln('Καταγραφή VibrationMonitor')
      ..writeln('έναρξη: ${now.toIso8601String()}')
      ..writeln('σύνδεση: $source')
      ..writeln('ρυθμός (δείγματα/s ανά άξονα): ${sampleRate.toStringAsFixed(0)}');
    deviceStatus.forEach((k, v) => info.writeln('$k=$v'));
    info
      ..writeln()
      ..writeln('vibration_g: συνολικός κραδασμός (RMS, μέσος όρος 2 s), σε g')
      ..writeln('vib_*_g: κραδασμός ανά άξονα (vibration = sqrt(x²+y²+z²))')
      ..writeln('static_*_g: στατική επιτάχυνση (βαρύτητα) ανά άξονα, μέσος όρος 2 s')
      ..writeln('static_total_g: μέτρο της στατικής επιτάχυνσης (~1 g σε ακινησία)')
      ..writeln('dominant_hz: κυρίαρχη συχνότητα του κραδασμού')
      ..writeln('state: normal / warning / critical (μετά από 3 s πάνω από το όριο)');
    await File('${dir.path}/${base}_info.txt').writeAsString(info.toString());

    return VibrationRecorder._(dir, base, metrics, raw, sampleRate, now);
  }

  /// Νέος ρυθμός κατά τη διάρκεια της καταγραφής: ο χρόνος συνεχίζει σωστά.
  void updateRate(double rate, int? nextIndex) {
    if (rate <= 0 || rate == _rate) return;
    if (_indexBase != null && nextIndex != null) {
      _timeBase += ((nextIndex - _indexBase!) & 0xFFFFFFFF) / _rate;
      _indexBase = nextIndex;
    }
    _rate = rate;
  }

  void addSamples(int firstIndex, Float64List x, Float64List y, Float64List z) {
    final raw = _raw;
    if (raw == null || _closed || _rate <= 0) return;
    _indexBase ??= firstIndex;
    final base = _indexBase!;
    final sb = StringBuffer();
    for (var i = 0; i < x.length; i++) {
      final idx = (firstIndex + i) & 0xFFFFFFFF;
      final t = _timeBase + ((idx - base) & 0xFFFFFFFF) / _rate;
      sb
        ..write(idx)
        ..write(',')
        ..write(t.toStringAsFixed(6))
        ..write(',')
        ..write(x[i].toStringAsFixed(5))
        ..write(',')
        ..write(y[i].toStringAsFixed(5))
        ..write(',')
        ..writeln(z[i].toStringAsFixed(5));
    }
    final text = sb.toString();
    _bytes += text.length;
    _rawRows += x.length;
    raw.write(text);
  }

  void addMetrics(DateTime now, VibrationMetrics m, String state) {
    if (_closed) return;
    final t = now.difference(startTime).inMilliseconds / 1000.0;
    final line = '${t.toStringAsFixed(2)},'
        '${m.vibrationTotalG.toStringAsFixed(4)},'
        '${m.vibrationG[0].toStringAsFixed(4)},'
        '${m.vibrationG[1].toStringAsFixed(4)},'
        '${m.vibrationG[2].toStringAsFixed(4)},'
        '${m.gravityG[0].toStringAsFixed(4)},'
        '${m.gravityG[1].toStringAsFixed(4)},'
        '${m.gravityG[2].toStringAsFixed(4)},'
        '${m.gravityTotalG.toStringAsFixed(4)},'
        '${m.dominantHz.toStringAsFixed(2)},'
        '$state\n';
    _bytes += line.length;
    _metricRows++;
    _metrics.write(line);
  }

  Future<void> stop() async {
    if (_closed) return;
    _closed = true;
    await _metrics.flush();
    await _metrics.close();
    final raw = _raw;
    if (raw != null) {
      await raw.flush();
      await raw.close();
    }
  }
}
