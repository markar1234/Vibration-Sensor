import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

/// Φιλικά ονόματα για γνωστά standard BLE UUIDs (Bluetooth SIG) και για τα
/// δικά μας custom UUIDs (mock_vibration_sensor.ino). Καλύπτει και τη
/// σύντομη (π.χ. "1801") και την πλήρη 128-bit μορφή, αφού διαφορετικές
/// εκδόσεις του flutter_blue_plus εμφανίζουν τα standard UUIDs διαφορετικά.
const Map<String, String> _knownUuidNames = {
  '1800': 'Generic Access',
  '1801': 'Generic Attribute',
  '2a00': 'Device Name',
  '2a01': 'Appearance',
  '2a05': 'Service Changed',
  '2aa6': 'Central Address Resolution',
  '00001800-0000-1000-8000-00805f9b34fb': 'Generic Access',
  '00001801-0000-1000-8000-00805f9b34fb': 'Generic Attribute',
  '00002a00-0000-1000-8000-00805f9b34fb': 'Device Name',
  '00002a01-0000-1000-8000-00805f9b34fb': 'Appearance',
  '00002a05-0000-1000-8000-00805f9b34fb': 'Service Changed',
  '00002aa6-0000-1000-8000-00805f9b34fb': 'Central Address Resolution',
  '7a8928c7-9093-47c5-83af-203b7dee05a0': 'Vibration Sensor Service',
  '62be0032-cd32-4d04-a70d-a98fed216d70': 'Acceleration Data (X/Y/Z, 10 Hz)',
  'ebe3cd46-c713-4ceb-98d9-52dcfd2a3f9c': 'Vibration Stream (high rate)',
  '12440fa0-76c1-48ad-b1b9-ce562d5c0b7a': 'Status (text)',
  'ff2f7a8f-cac7-4ab9-9a97-5f96beb3832b': 'Control (commands)',
};

String _friendlyName(String uuid) =>
    _knownUuidNames[uuid.toLowerCase()] ?? 'Άγνωστο (custom)';

String _friendlyState(BluetoothConnectionState state) {
  switch (state) {
    case BluetoothConnectionState.connected:
      return 'Κατάσταση: Συνδεδεμένο';
    case BluetoothConnectionState.disconnected:
      return 'Κατάσταση: Αποσυνδεδεμένο';
    default:
      return 'Κατάσταση: Σε εξέλιξη...';
  }
}

/// Discovery/debug οθόνη: συνδέεται στη συσκευή, κάνει discoverServices(),
/// και δείχνει κάθε service/characteristic που εκθέτει το firmware.
///
/// Για characteristics με notify/indicate, υπάρχει κουμπί Subscribe που
/// δείχνει live τα raw bytes καθώς έρχονται — χρήσιμο για να βρεις ποιο
/// UUID αντιστοιχεί στο X/Y/Z acceleration stream πριν κλειδώσεις το
/// GATT protocol στον κώδικα.
class DeviceDetailPage extends StatefulWidget {
  final BluetoothDevice device;

  const DeviceDetailPage({super.key, required this.device});

  @override
  State<DeviceDetailPage> createState() => _DeviceDetailPageState();
}

class _DeviceDetailPageState extends State<DeviceDetailPage> {
  StreamSubscription<BluetoothConnectionState>? _connectionSubscription;

  BluetoothConnectionState _connectionState =
      BluetoothConnectionState.disconnected;
  List<BluetoothService> _services = [];
  bool _isDiscovering = false;
  String? _lastError;

  // uuid -> τελευταία raw τιμή που ελήφθη (για notify/indicate).
  final Map<String, List<int>> _lastValues = {};
  final Map<String, StreamSubscription<List<int>>> _valueSubscriptions = {};

  @override
  void initState() {
    super.initState();

    _connectionSubscription = widget.device.connectionState.listen((state) {
      if (!mounted) return;
      setState(() {
        _connectionState = state;
      });

      if (state == BluetoothConnectionState.connected) {
        _discoverServices();
      }
    });

    _connect();
  }

  @override
  void dispose() {
    _connectionSubscription?.cancel();
    for (final sub in _valueSubscriptions.values) {
      sub.cancel();
    }
    // Καθαρό disconnect όταν φεύγουμε από την οθόνη.
    widget.device.disconnect();
    super.dispose();
  }

  Future<void> _connect() async {
    setState(() {
      _lastError = null;
    });

    try {
      await widget.device.connect(timeout: const Duration(seconds: 10));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _lastError = 'Σφάλμα σύνδεσης: $e';
      });
    }
  }

  Future<void> _discoverServices() async {
    setState(() {
      _isDiscovering = true;
      _lastError = null;
    });

    try {
      final services = await widget.device.discoverServices();
      if (!mounted) return;
      setState(() {
        _services = services;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _lastError = 'Σφάλμα discovery: $e';
      });
    } finally {
      if (mounted) {
        setState(() {
          _isDiscovering = false;
        });
      }
    }
  }

  Future<void> _toggleNotify(BluetoothCharacteristic characteristic) async {
    final key = characteristic.uuid.toString();

    if (_valueSubscriptions.containsKey(key)) {
      await _valueSubscriptions[key]!.cancel();
      await characteristic.setNotifyValue(false);
      if (!mounted) return;
      setState(() {
        _valueSubscriptions.remove(key);
      });
      return;
    }

    try {
      await characteristic.setNotifyValue(true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Δεν έγινε subscribe: $e')),
      );
      return;
    }

    final sub = characteristic.lastValueStream.listen((value) {
      if (!mounted) return;
      setState(() {
        _lastValues[key] = value;
      });
    });

    if (!mounted) return;
    setState(() {
      _valueSubscriptions[key] = sub;
    });
  }

  Widget _buildCharacteristicTile(BluetoothCharacteristic c) {
    final key = c.uuid.toString();
    final props = c.properties;
    final canNotify = props.notify || props.indicate;
    final isSubscribed = _valueSubscriptions.containsKey(key);
    final lastValue = _lastValues[key];

    final propLabels = <String>[
      if (props.read) 'read',
      if (props.write) 'write',
      if (props.writeWithoutResponse) 'writeNoResp',
      if (canNotify) 'notify',
    ];

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _friendlyName(key),
              style: const TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 14,
              ),
            ),
            Text(
              key,
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 11,
                color: Colors.grey,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              propLabels.isEmpty ? '(no properties)' : propLabels.join(' · '),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (lastValue != null) ...[
              const SizedBox(height: 8),
              Text(
                'bytes: $lastValue',
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              ),
              Text(
                'hex: ${lastValue.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ')}',
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              ),
            ],
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => _toggleNotify(c),
                child: Text(isSubscribed ? 'Unsubscribe' : 'Subscribe'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.device.platformName.isNotEmpty
        ? widget.device.platformName
        : widget.device.remoteId.toString();

    return Scaffold(
      appBar: AppBar(title: Text(name)),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Text(_friendlyState(_connectionState)),
                const Spacer(),
                if (_isDiscovering)
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
          ),
          if (_lastError != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Text(
                _lastError!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          if (_connectionState == BluetoothConnectionState.connected &&
              !_isDiscovering)
            TextButton.icon(
              onPressed: _discoverServices,
              icon: const Icon(Icons.refresh),
              label: const Text('Re-discover services'),
            ),
          Expanded(
            child: _services.isEmpty
                ? Center(
                    child: Text(
                      _connectionState == BluetoothConnectionState.connected
                          ? 'Δεν βρέθηκαν services ακόμα.'
                          : 'Συνδέεται...',
                    ),
                  )
                : ListView(
                    children: _services.expand((service) {
                      return [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _friendlyName(service.uuid.toString()),
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              Text(
                                service.uuid.toString(),
                                style: const TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 11,
                                  color: Colors.grey,
                                ),
                              ),
                            ],
                          ),
                        ),
                        ...service.characteristics.map(
                          _buildCharacteristicTile,
                        ),
                      ];
                    }).toList(),
                  ),
          ),
        ],
      ),
    );
  }
}