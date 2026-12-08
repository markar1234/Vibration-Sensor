import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'notification_service.dart';
import 'recorder.dart';
import 'sensor_reading.dart';
import 'sensor_transport.dart';
import 'signal_processor.dart';
import 'stream_protocol.dart';
import 'vibration_event.dart';

const int kMaxRecentReadings = 200; // 50 s ιστορικού στις 4 ενημερώσεις/s
const int kMaxEvents = 200;
const int kMaxConnectAttempts = 3;

/// Πετιέται όταν αποτύχει η σύνδεση· το message είναι ήδη φιλικό προς τον
/// χρήστη, έτοιμο για SnackBar.
class SensorConnectionException implements Exception {
  final String message;
  const SensorConnectionException(this.message);

  @override
  String toString() => message;
}

/// Κοινή κατάσταση της εφαρμογής (μέσω Provider): σύνδεση (BLE ή Wi-Fi),
/// ροή δεδομένων, μετρήσεις κραδασμού, όρια, ιστορικό events.
///
/// Η ροή υψηλού ρυθμού (χιλιάδες δείγματα/s) ΔΕΝ ενημερώνει την οθόνη ανά
/// δείγμα: τα δείγματα μπαίνουν στον SignalProcessor και η οθόνη ενημερώνεται
/// 4 φορές το δευτερόλεπτο με τα υπολογισμένα μεγέθη.
class SensorState extends ChangeNotifier {
  SensorTransport? _transport;
  BluetoothDevice? _device;
  StreamSubscription<BluetoothConnectionState>? _connectionSub;
  final List<StreamSubscription<dynamic>> _subs = [];
  Timer? _timer;

  final SignalProcessor _processor = SignalProcessor();

  /// Κατάσταση BLE (για συμβατότητα με τον υπόλοιπο κώδικα).
  BluetoothConnectionState connectionState =
      BluetoothConnectionState.disconnected;

  bool get isConnected => _transport != null;
  TransportKind? get transportKind => _transport?.kind;
  String get connectionLabel => _transport?.label ?? 'Αποσυνδεδεμένο';
  bool get supportsCommands => _transport?.supportsCommands ?? false;

  /// true όταν έρχονται πακέτα ροής (firmware v2)· false με το παλιό firmware.
  bool get isHighRate => _streamMode;
  bool _streamMode = false;

  /// true όταν τα πακέτα είναι δεδομένα benchmark (μετρητής, όχι μετρήσεις).
  bool benchmarkData = false;

  /// Τελευταία κατάσταση του firmware («κλειδί=τιμή»).
  Map<String, String> deviceStatus = <String, String>{};

  /// Τελευταία υπολογισμένα μεγέθη κραδασμού.
  VibrationMetrics? metrics;

  // ---- Στατιστικά σύνδεσης ----
  double receivedRate = 0; // σετ/s που έφτασαν πραγματικά
  double receivedKBps = 0;
  int receivedSamples = 0;
  int lostSamples = 0;
  int discontinuities = 0;
  int _secSamples = 0;
  int _secBytes = 0;
  DateTime _secStart = DateTime.now();
  int? _nextIndex;
  double _currentRate = 0;
  int? _lastRange;
  int? _lastAxes;
  DateTime? _holdoffUntil; // όχι events αμέσως μετά από αλλαγή ρυθμίσεων

  double get lossPercent {
    final total = receivedSamples + lostSamples;
    return total == 0 ? 0 : 100.0 * lostSamples / total;
  }

  // ---- Ειδοποιήσεις ----
  /// Ο χρήστης μπορεί να τις κλείσει (π.χ. όσο μεταφέρει τη συσκευή).
  bool alertsEnabled = true;

  /// Ο κραδασμός πρέπει να μείνει πάνω από ένα όριο τόσο χρόνο για να
  /// θεωρηθεί πραγματικό πρόβλημα: ένα χτύπημα ή μια μετακίνηση δεν αρκούν.
  static const Duration kPersist = Duration(seconds: 3);

  /// Ελάχιστος χρόνος ανάμεσα σε δύο ειδοποιήσεις.
  static const Duration kAlertCooldown = Duration(seconds: 30);

  /// Τρέχουσα κατάσταση: normal / warning / critical (μετά την επιμονή 3 s).
  String alarmState = 'normal';
  DateTime? _warnSince;
  DateTime? _critSince;
  DateTime _lastAlert = DateTime.fromMillisecondsSinceEpoch(0);

  /// Πόσα δευτερόλεπτα ο κραδασμός είναι πάνω από το Warning (0 = όχι).
  double get aboveWarningSeconds {
    final since = _warnSince;
    if (since == null) return 0;
    return DateTime.now().difference(since).inMilliseconds / 1000.0;
  }

  // ---- Καταγραφή σε CSV ----
  VibrationRecorder? _recorder;

  /// Καταγραφή και όλων των δειγμάτων (όχι μόνο των μεγεθών).
  bool recordRaw = true;

  /// Περιγραφή της τελευταίας ολοκληρωμένης καταγραφής (αρχεία, φάκελος).
  String? lastRecordingInfo;

  bool get isRecording => _recorder != null;
  Duration get recordingElapsed => _recorder?.elapsed ?? Duration.zero;
  int get recordingBytes => _recorder?.bytesWritten ?? 0;

  // ---- Γράφημα: RMS ανά άξονα, 4 φορές/s ----
  final List<SensorReading> _recentReadings = [];
  UnmodifiableListView<SensorReading> get recentReadings =>
      UnmodifiableListView(_recentReadings);
  SensorReading? get latestReading =>
      _recentReadings.isEmpty ? null : _recentReadings.last;

  // ---- Events ----
  final List<VibrationEvent> _events = [];
  UnmodifiableListView<VibrationEvent> get events =>
      UnmodifiableListView(_events);

  /// Όρια στον συνολικό κραδασμό (g, μέσος όρος 2 s, χωρίς τη βαρύτητα).
  double warningThreshold = 0.5;
  double criticalThreshold = 1.0;

  String? get deviceName =>
      (_device != null && _device!.platformName.isNotEmpty)
          ? _device!.platformName
          : null;

  bool isConnectedTo(BluetoothDevice device) {
    return _transport?.kind == TransportKind.ble &&
        _device?.remoteId == device.remoteId &&
        connectionState == BluetoothConnectionState.connected;
  }

  /// Αναγνωριστικό της τρέχουσας σύνδεσης (BLE: remoteId, Wi-Fi:
  /// "wifi:<host>") ή null. Αλλάζει μόνο σε connect/disconnect, άρα είναι
  /// κατάλληλο για Selector.
  String? get connectedDeviceId => _transport?.id;

  // =========================================================================
  // Σύνδεση BLE
  // =========================================================================
  Future<void> connectToKnownCharacteristic({
    required BluetoothDevice device,
    required String serviceUuid,
    required String characteristicUuid,
  }) async {
    await _teardown(disconnectDevice: false);
    _device = device;

    await _connectionSub?.cancel();
    _connectionSub = device.connectionState.listen((state) {
      connectionState = state;
      notifyListeners();
    });

    // Το Android BLE stack μπορεί να αποτύχει σποραδικά σε αυτό το βήμα,
    // οπότε κρατάμε retry (χωρίς bonding, βλ. Κεφάλαιο 7).
    Object? lastError;

    for (var attempt = 1; attempt <= kMaxConnectAttempts; attempt++) {
      try {
        await device.disconnect();
        await Future.delayed(const Duration(milliseconds: 300));
        await device.connect(timeout: const Duration(seconds: 10));
        await Future.delayed(const Duration(milliseconds: 800));

        final services = await device.discoverServices();
        final service = services.firstWhere(
          (s) => s.uuid.toString().toLowerCase() == serviceUuid.toLowerCase(),
          orElse: () => throw const SensorConnectionException(
            'Δεν βρέθηκε το vibration sensor service σε αυτή τη συσκευή.',
          ),
        );

        await Future.delayed(const Duration(milliseconds: 800));

        BleTransport transport;
        try {
          transport = await BleTransport.attach(device, service);
        } on StateError {
          throw const SensorConnectionException(
            'Το service βρέθηκε, αλλά όχι χαρακτηριστικό δεδομένων.',
          );
        }
        _attach(transport);
        return;
      } catch (e) {
        lastError = e;
        debugPrint('connect attempt $attempt failed: $e');
        if (attempt < kMaxConnectAttempts) {
          await device.disconnect().catchError((_) {});
          await Future.delayed(const Duration(milliseconds: 500));
        }
      }
    }

    throw SensorConnectionException(_friendlyMessage(lastError));
  }

  String _friendlyMessage(Object? error) {
    if (error is SensorConnectionException) return error.message;
    final text = error.toString();
    if (text.contains('Timed out') || text.contains('fbp-code: 1')) {
      return 'Η σύνδεση καθυστέρησε πολύ. Βεβαιώσου ότι το ESP32 είναι '
          'κοντά, ενεργό, και δεν είναι ήδη συνδεδεμένο σε άλλη εφαρμογή.';
    }
    if (text.contains('secondary service') ||
        text.contains('setNotifyValue')) {
      return 'Το Bluetooth του κινητού μπερδεύτηκε προσωρινά με τη '
          'συσκευή. Κλείσε/άνοιξε το Bluetooth από τις γρήγορες ρυθμίσεις '
          'και δοκίμασε ξανά.';
    }
    return 'Κάτι πήγε στραβά κατά τη σύνδεση μετά από $kMaxConnectAttempts '
        'προσπάθειες. Δοκίμασε ξανά σε λίγο.';
  }

  // =========================================================================
  // Σύνδεση Wi-Fi
  // =========================================================================
  Future<void> connectWifi(String host, int port) async {
    await _teardown(disconnectDevice: true);
    try {
      final transport = await WifiTransport.connect(host, port);
      _attach(transport);
    } catch (e) {
      debugPrint('wifi connect failed: $e');
      throw SensorConnectionException(
        'Δεν βρέθηκε η πλακέτα στο $host:$port. Είναι το κινητό συνδεδεμένο '
        'στο ίδιο Wi-Fi με την πλακέτα, και είναι ενεργό το Wi-Fi της '
        '(εντολή "wifi ap" ή "wifi sta");',
      );
    }
  }

  // =========================================================================
  // Ροή δεδομένων
  // =========================================================================
  void _attach(SensorTransport transport) {
    _transport = transport;
    _processor.reset();
    _processor.sampleRate = 0;
    metrics = null;
    _recentReadings.clear();
    deviceStatus = <String, String>{};
    receivedRate = 0;
    receivedKBps = 0;
    receivedSamples = 0;
    lostSamples = 0;
    discontinuities = 0;
    _secSamples = 0;
    _secBytes = 0;
    _secStart = DateTime.now();
    _nextIndex = null;
    _currentRate = 0;
    _lastRange = null;
    _lastAxes = null;
    _holdoffUntil = null;
    alarmState = 'normal';
    _warnSince = null;
    _critSince = null;
    _streamMode = false;
    benchmarkData = false;

    _subs.add(transport.streamPackets.listen(_onStreamPacket));
    _subs.add(transport.legacyReadings.listen(_onLegacyReading));
    _subs.add(transport.statusText.listen(_onStatus));
    _subs.add(transport.closed.listen((_) => _onTransportClosed(transport)));

    _timer?.cancel();
    _timer = Timer.periodic(const Duration(milliseconds: 250), (_) => _tick());
    notifyListeners();
  }

  void _onStreamPacket(List<int> raw) {
    final packet = StreamPacket.tryParse(raw);
    if (packet == null) return;
    _streamMode = true;
    benchmarkData = packet.benchmark;

    // Συνέχεια δεικτών: κενό = χαμένα δείγματα. Πακέτο «πίσω» από το
    // αναμενόμενο (π.χ. παλιά τιμή κατά την εγγραφή) αγνοείται.
    final expected = _nextIndex;
    if (expected != null) {
      final diff = (packet.firstIndex - expected) & 0xFFFFFFFF;
      if (diff >= 0x80000000) return;
      if (diff > 0) lostSamples += diff;
    }
    _nextIndex = (packet.firstIndex + packet.setCount) & 0xFFFFFFFF;
    if (packet.discontinuity) discontinuities++;

    // Ασυνέχεια (νέες ρυθμίσεις ή υπερχείλιση) ή αλλαγή εύρους/αξόνων: τα
    // παλιά δείγματα δεν ανήκουν στην ίδια μέτρηση, οπότε ξεκινάμε νέο
    // παράθυρο ανάλυσης. Αλλιώς ένα σκαλοπάτι στη μέση τιμή (π.χ. λίγο
    // διαφορετικό offset ανά εύρος) θα φαινόταν σαν ψεύτικος κραδασμός.
    final configChanged = (_lastRange != null && packet.rangeCode != _lastRange) ||
        (_lastAxes != null && packet.axesMask != _lastAxes);
    if (packet.discontinuity || configChanged) {
      _processor.reset();
      _holdoffUntil = DateTime.now().add(const Duration(seconds: 1));
    }
    _lastRange = packet.rangeCode;
    _lastAxes = packet.axesMask;

    receivedSamples += packet.setCount;
    _secSamples += packet.setCount;
    _secBytes += raw.length;

    if (!packet.benchmark) {
      if (_processor.sampleRate <= 0 && receivedRate > 0) {
        _processor.sampleRate = receivedRate; // μέχρι να έρθει η κατάσταση
      }
      _processor.add(packet.x, packet.y, packet.z);
      _recorder?.addSamples(packet.firstIndex, packet.x, packet.y, packet.z);
    }
  }

  void _onLegacyReading(List<int> bytes) {
    // Παλιό firmware: 10 μετρήσεις/s, χωρίς φάσμα.
    final reading = SensorReading.tryParse(bytes);
    if (reading == null) return;
    _processor.sampleRate = 10;
    _processor.addOne(reading.x, reading.y, reading.z);
    receivedSamples++;
    _secSamples++;
    _secBytes += bytes.length;
  }

  void _onStatus(String text) {
    final parsed = parseStatusText(text);
    if (parsed.isEmpty) return;
    // Συγχώνευση: ένα notification μπορεί να κόβει το τέλος του κειμένου.
    deviceStatus = <String, String>{...deviceStatus, ...parsed};

    final rate = double.tryParse(parsed['rate'] ?? '');
    if (rate != null && rate > 0 && rate != _currentRate) {
      // Νέος ρυθμός: τα παλιά δείγματα δεν ταιριάζουν στο ίδιο φάσμα.
      _currentRate = rate;
      _recorder?.updateRate(rate, _nextIndex);
      _processor.reset();
      _processor.sampleRate = rate;
      metrics = null;
      _holdoffUntil = DateTime.now().add(const Duration(seconds: 1));
    }
  }

  void _tick() {
    if (_transport == null) return;

    final now = DateTime.now();
    final dt = now.difference(_secStart).inMilliseconds / 1000.0;
    if (dt >= 1.0) {
      receivedRate = _secSamples / dt;
      receivedKBps = _secBytes / dt / 1000.0;
      _secSamples = 0;
      _secBytes = 0;
      _secStart = now;
    }

    final m = _processor.compute();
    if (m != null) {
      metrics = m;
      _recentReadings.add(SensorReading(
        x: m.vibrationG[0],
        y: m.vibrationG[1],
        z: m.vibrationG[2],
        timestamp: now,
      ));
      if (_recentReadings.length > kMaxRecentReadings) {
        _recentReadings.removeAt(0);
      }
      _evaluate(m.vibrationTotalG, now);
      _recorder?.addMetrics(now, m, alarmState);
    }
    notifyListeners();
  }

  /// Κατάσταση με επιμονή: Warning/Critical μόνο αν ο κραδασμός μείνει πάνω
  /// από το όριο για 3 s. Ειδοποίηση μόνο όταν η κατάσταση ανεβαίνει, και
  /// όχι συχνότερα από μία φορά τα 30 s.
  void _evaluate(double value, DateTime now) {
    final holdoff = _holdoffUntil;
    final inHoldoff = holdoff != null && now.isBefore(holdoff);

    if (value >= warningThreshold && !inHoldoff) {
      _warnSince ??= now;
    } else {
      _warnSince = null;
    }
    if (value >= criticalThreshold && !inHoldoff) {
      _critSince ??= now;
    } else {
      _critSince = null;
    }

    var next = 'normal';
    final crit = _critSince;
    final warn = _warnSince;
    if (crit != null && now.difference(crit) >= kPersist) {
      next = 'critical';
    } else if (warn != null && now.difference(warn) >= kPersist) {
      next = 'warning';
    }

    final rose = _rank(next) > _rank(alarmState);
    alarmState = next;
    if (!rose || !alertsEnabled) return;
    if (now.difference(_lastAlert) < kAlertCooldown) return;
    _lastAlert = now;

    final critical = next == 'critical';
    final severity = critical ? EventSeverity.critical : EventSeverity.warning;
    final message = critical ? 'Κρίσιμος κραδασμός' : 'Αυξημένος κραδασμός';
    _events.add(VibrationEvent(
      timestamp: now,
      severity: severity,
      magnitude: value,
      message: message,
    ));
    if (_events.length > kMaxEvents) _events.removeAt(0);

    NotificationService.instance.showThresholdAlert(
      title: critical ? '🔴 $message' : '🟡 $message',
      body: '${value.toStringAsFixed(2)} g για περισσότερο από '
          '${kPersist.inSeconds} s',
    );
  }

  static int _rank(String state) =>
      state == 'critical' ? 2 : (state == 'warning' ? 1 : 0);

  // =========================================================================
  // Εντολές προς την πλακέτα (ίδιες με του Serial Monitor)
  // =========================================================================
  Future<void> sendCommand(String command) async {
    final transport = _transport;
    if (transport == null || !transport.supportsCommands) return;
    await transport.sendCommand(command.trim());
  }

  // =========================================================================
  // Καταγραφή
  // =========================================================================
  Future<String> startRecording() async {
    if (_recorder != null) return 'Η καταγραφή τρέχει ήδη.';
    final rate =
        _processor.sampleRate > 0 ? _processor.sampleRate : receivedRate;
    final rec = await VibrationRecorder.start(
      includeRaw: recordRaw && _streamMode,
      sampleRate: rate,
      deviceStatus: deviceStatus,
      source: connectionLabel,
    );
    _recorder = rec;
    notifyListeners();
    return 'Καταγραφή στον φάκελο ${rec.directory.path}';
  }

  Future<String?> stopRecording() async {
    final rec = _recorder;
    if (rec == null) return null;
    _recorder = null;
    final duration = rec.elapsed;
    await rec.stop();
    lastRecordingInfo = '${rec.baseName}_metrics.csv'
        '${rec.hasRaw ? ' + _raw.csv' : ''} + _info.txt\n'
        '${duration.inSeconds} s, ${rec.metricRows} γραμμές μεγεθών'
        '${rec.hasRaw ? ', ${rec.rawRows} δείγματα' : ''}\n'
        'Φάκελος: ${rec.directory.path}';
    notifyListeners();
    return lastRecordingInfo;
  }

  void setRecordRaw(bool value) {
    recordRaw = value;
    notifyListeners();
  }

  void setAlertsEnabled(bool value) {
    alertsEnabled = value;
    notifyListeners();
  }

  void updateThresholds({double? warning, double? critical}) {
    if (warning != null) {
      warningThreshold = warning;
      if (criticalThreshold < warning) criticalThreshold = warning;
    }
    if (critical != null) {
      criticalThreshold = critical;
      if (warningThreshold > critical) warningThreshold = critical;
    }
    notifyListeners();
  }

  void clearEvents() {
    _events.clear();
    notifyListeners();
  }

  // =========================================================================
  // Αποσύνδεση
  // =========================================================================
  void _onTransportClosed(SensorTransport transport) {
    if (!identical(transport, _transport)) return;
    _teardown(disconnectDevice: false).then((_) => notifyListeners());
  }

  Future<void> _teardown({required bool disconnectDevice}) async {
    _timer?.cancel();
    _timer = null;
    if (_recorder != null) await stopRecording();
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    final transport = _transport;
    _transport = null;
    if (transport != null) {
      await transport.close();
    }
    if (disconnectDevice) {
      await _connectionSub?.cancel();
      _connectionSub = null;
      try {
        await _device?.disconnect();
      } catch (_) {}
      _device = null;
      connectionState = BluetoothConnectionState.disconnected;
    }
    _streamMode = false;
  }

  Future<void> disconnect() async {
    await _teardown(disconnectDevice: true);
    _recentReadings.clear();
    metrics = null;
    deviceStatus = <String, String>{};
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    _connectionSub?.cancel();
    _transport?.close();
    super.dispose();
  }
}
