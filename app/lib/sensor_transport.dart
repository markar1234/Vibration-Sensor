import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'ble_constants.dart';
import 'stream_protocol.dart';

enum TransportKind { ble, wifi }

/// Κοινή διεπαφή για BLE και Wi-Fi. Η υπόλοιπη εφαρμογή (SensorState,
/// οθόνες) δεν ξέρει από πού έρχονται τα δεδομένα: παίρνει τα ίδια πακέτα
/// ροής, το ίδιο κείμενο κατάστασης και στέλνει τις ίδιες εντολές.
abstract class SensorTransport {
  TransportKind get kind;

  /// Περιγραφή για την οθόνη, π.χ. "BLE VibrationSensor" ή "Wi-Fi 192.168.4.1".
  String get label;

  /// Αναγνωριστικό σύνδεσης (BLE: remoteId, Wi-Fi: "wifi:<host>").
  String get id;

  /// Αν μπορεί να στείλει εντολές (firmware v2).
  bool get supportsCommands;

  /// Πακέτα ροής υψηλού ρυθμού (μορφή: stream_protocol.dart).
  Stream<List<int>> get streamPackets;

  /// Μετρήσεις 12 bytes από το παλιό firmware (μόνο BLE).
  Stream<List<int>> get legacyReadings;

  /// Κείμενο κατάστασης «κλειδί=τιμή».
  Stream<String> get statusText;

  /// Εκπέμπει μία φορά όταν κοπεί η σύνδεση.
  Stream<void> get closed;

  Future<void> sendCommand(String command);
  Future<void> close();
}

// ===========================================================================
// BLE
// ===========================================================================
class BleTransport implements SensorTransport {
  BleTransport._(this.device, this._stream, this._status, this._control,
      this._legacy);

  final BluetoothDevice device;
  final BluetoothCharacteristic? _stream;
  final BluetoothCharacteristic? _status;
  final BluetoothCharacteristic? _control;
  final BluetoothCharacteristic? _legacy;

  final StreamController<List<int>> _packetsCtrl =
      StreamController<List<int>>.broadcast();
  final StreamController<List<int>> _legacyCtrl =
      StreamController<List<int>>.broadcast();
  final StreamController<String> _statusCtrl =
      StreamController<String>.broadcast();
  final StreamController<void> _closedCtrl = StreamController<void>.broadcast();
  final List<StreamSubscription<dynamic>> _subs = [];
  bool _isClosed = false;

  /// Στήνει το transport πάνω σε ήδη συνδεδεμένη συσκευή, της οποίας τα
  /// services έχουν ήδη ανακαλυφθεί. Με firmware v2 εγγράφεται στη ροή και
  /// στην κατάσταση· με το παλιό firmware στο χαρακτηριστικό των 10 Hz.
  static Future<BleTransport> attach(
      BluetoothDevice device, BluetoothService service) async {
    BluetoothCharacteristic? find(String uuid) {
      for (final c in service.characteristics) {
        if (c.uuid.toString().toLowerCase() == uuid.toLowerCase()) return c;
      }
      return null;
    }

    final transport = BleTransport._(
      device,
      find(kStreamCharacteristicUuid),
      find(kStatusCharacteristicUuid),
      find(kControlCharacteristicUuid),
      find(kSensorCharacteristicUuid),
    );
    await transport._start();
    return transport;
  }

  Future<void> _start() async {
    _subs.add(device.connectionState.listen((state) {
      if (state == BluetoothConnectionState.disconnected) _emitClosed();
    }));

    final stream = _stream;
    final legacy = _legacy;
    if (stream != null) {
      // Μεγάλα πακέτα (MTU 247) για υψηλό throughput. Στο Android το ζητάμε
      // ρητά· στο iOS γίνεται αυτόματα.
      if (Platform.isAndroid) {
        try {
          await device.requestMtu(247);
        } catch (_) {}
      }
      _subs.add(stream.lastValueStream.listen((value) {
        if (!_isClosed && value.length >= 6) _packetsCtrl.add(value);
      }));
      await stream.setNotifyValue(true);

      final status = _status;
      if (status != null) {
        _subs.add(status.lastValueStream.listen((value) {
          if (!_isClosed && value.isNotEmpty) {
            _statusCtrl.add(utf8.decode(value, allowMalformed: true));
          }
        }));
        await status.setNotifyValue(true);
        // Μία πλήρης ανάγνωση στην αρχή: τα notifications μπορεί να κόβουν
        // το τέλος του κειμένου, η ανάγνωση όχι.
        try {
          final full = await status.read();
          if (full.isNotEmpty && !_isClosed) {
            _statusCtrl.add(utf8.decode(full, allowMalformed: true));
          }
        } catch (_) {}
      }
    } else if (legacy != null) {
      _subs.add(legacy.lastValueStream.listen((value) {
        if (!_isClosed) _legacyCtrl.add(value);
      }));
      await legacy.setNotifyValue(true);
    } else {
      throw StateError('Δεν βρέθηκε χαρακτηριστικό δεδομένων');
    }
  }

  void _emitClosed() {
    if (!_isClosed && !_closedCtrl.isClosed) _closedCtrl.add(null);
  }

  @override
  TransportKind get kind => TransportKind.ble;

  @override
  String get label => device.platformName.isNotEmpty
      ? 'BLE ${device.platformName}'
      : 'BLE ${device.remoteId}';

  @override
  String get id => device.remoteId.toString();

  @override
  bool get supportsCommands => _control != null;

  @override
  Stream<List<int>> get streamPackets => _packetsCtrl.stream;

  @override
  Stream<List<int>> get legacyReadings => _legacyCtrl.stream;

  @override
  Stream<String> get statusText => _statusCtrl.stream;

  @override
  Stream<void> get closed => _closedCtrl.stream;

  @override
  Future<void> sendCommand(String command) async {
    final control = _control;
    if (control == null || _isClosed) return;
    await control.write(utf8.encode(command));
  }

  @override
  Future<void> close() async {
    if (_isClosed) return;
    _isClosed = true;
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    try {
      await device.disconnect();
    } catch (_) {}
    await _packetsCtrl.close();
    await _legacyCtrl.close();
    await _statusCtrl.close();
    await _closedCtrl.close();
  }
}

// ===========================================================================
// Wi-Fi (TCP)
// ===========================================================================
class WifiTransport implements SensorTransport {
  WifiTransport._(this.host, this.port, this._socket);

  final String host;
  final int port;
  final Socket _socket;
  final TcpFrameParser _parser = TcpFrameParser();

  final StreamController<List<int>> _packetsCtrl =
      StreamController<List<int>>.broadcast();
  final StreamController<List<int>> _legacyCtrl =
      StreamController<List<int>>.broadcast();
  final StreamController<String> _statusCtrl =
      StreamController<String>.broadcast();
  final StreamController<void> _closedCtrl = StreamController<void>.broadcast();
  StreamSubscription<Uint8List>? _sub;
  bool _isClosed = false;

  static Future<WifiTransport> connect(String host, int port) async {
    final socket = await Socket.connect(host, port,
        timeout: const Duration(seconds: 5));
    socket.setOption(SocketOption.tcpNoDelay, true);
    final transport = WifiTransport._(host, port, socket);
    transport._start();
    return transport;
  }

  void _start() {
    _sub = _socket.listen(
      (data) {
        if (_isClosed) return;
        for (final frame in _parser.feed(data)) {
          if (frame.type == kFrameStream) {
            _packetsCtrl.add(frame.payload);
          } else if (frame.type == kFrameStatus) {
            _statusCtrl.add(utf8.decode(frame.payload, allowMalformed: true));
          }
        }
      },
      onError: (Object _) => _emitClosed(),
      onDone: _emitClosed,
      cancelOnError: true,
    );
  }

  void _emitClosed() {
    if (!_isClosed && !_closedCtrl.isClosed) _closedCtrl.add(null);
  }

  @override
  TransportKind get kind => TransportKind.wifi;

  @override
  String get label => 'Wi-Fi $host';

  @override
  String get id => 'wifi:$host';

  @override
  bool get supportsCommands => true;

  @override
  Stream<List<int>> get streamPackets => _packetsCtrl.stream;

  @override
  Stream<List<int>> get legacyReadings => _legacyCtrl.stream;

  @override
  Stream<String> get statusText => _statusCtrl.stream;

  @override
  Stream<void> get closed => _closedCtrl.stream;

  @override
  Future<void> sendCommand(String command) async {
    if (_isClosed) return;
    _socket.add(buildCommandFrame(command));
    await _socket.flush();
  }

  @override
  Future<void> close() async {
    if (_isClosed) return;
    _isClosed = true;
    await _sub?.cancel();
    _socket.destroy();
    await _packetsCtrl.close();
    await _legacyCtrl.close();
    await _statusCtrl.close();
    await _closedCtrl.close();
  }
}
