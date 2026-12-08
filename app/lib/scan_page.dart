import 'dart:async';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';

import 'ble_constants.dart';
import 'device_detail_page.dart';
import 'home_shell.dart';
import 'sensor_state.dart';
import 'theme.dart';

class ScanPage extends StatefulWidget {
  const ScanPage({super.key});

  @override
  State<ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<ScanPage> {
  StreamSubscription<List<ScanResult>>? _scanSubscription;
  StreamSubscription<bool>? _isScanningSubscription;
  StreamSubscription<BluetoothAdapterState>? _adapterSubscription;

  final List<ScanResult> _devices = [];

  bool _isScanning = false;
  bool _isConnecting = false;
  BluetoothAdapterState _adapterState = BluetoothAdapterState.unknown;

  @override
  void initState() {
    super.initState();

    _adapterSubscription = FlutterBluePlus.adapterState.listen((state) {
      if (!mounted) return;
      setState(() {
        _adapterState = state;
      });
    });

    _isScanningSubscription = FlutterBluePlus.isScanning.listen((scanning) {
      if (!mounted) return;
      setState(() {
        _isScanning = scanning;
      });
    });
  }

  @override
  void dispose() {
    _scanSubscription?.cancel();
    _isScanningSubscription?.cancel();
    _adapterSubscription?.cancel();
    super.dispose();
  }

  Future<bool> _ensurePermissions() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return true;
    }

    final statuses = await [
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      // Ζητάμε το ίδιο μαζί με τα Bluetooth — φυσική στιγμή, ο χρήστης
      // ήδη περιμένει permission dialogs εδώ. ΔΕΝ το απαιτούμε όμως αυστηρά
      // (βλ. παρακάτω) — αν αρνηθεί, απλά δεν θα βλέπει notifications.
      Permission.notification,
    ].request();

    final bleGranted = (statuses[Permission.bluetoothScan]?.isGranted ??
            false) &&
        (statuses[Permission.bluetoothConnect]?.isGranted ?? false);

    if (!bleGranted && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Bluetooth permissions are required to scan.'),
          action:
              SnackBarAction(label: 'SETTINGS', onPressed: openAppSettings),
        ),
      );
    }

    return bleGranted;
  }

  Future<void> _startScan() async {
    final permissionsOk = await _ensurePermissions();
    if (!permissionsOk) return;

    setState(() {
      _devices.clear();
    });

    await _scanSubscription?.cancel();

    _scanSubscription = FlutterBluePlus.scanResults.listen((results) {
      for (final result in results) {
        final index = _devices.indexWhere(
          (d) => d.device.remoteId == result.device.remoteId,
        );

        setState(() {
          if (index == -1) {
            _devices.add(result);
          } else {
            _devices[index] = result;
          }
        });
      }
    });

    try {
      await FlutterBluePlus.startScan(timeout: const Duration(seconds: 8));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('BLE scan error: $e')),
      );
    }
  }

  /// Κάνει ΜΟΝΟ τη σύνδεση Bluetooth — δεν πλοηγεί πουθενά. Η κάρτα της
  /// συσκευής (και η μπάρα στην κορυφή) ενημερώνονται αυτόματα σε
  /// "Συνδεδεμένο" μόλις πετύχει, μέσω του Selector παρακάτω.
  Future<void> _connectToSensor(BluetoothDevice device) async {
    setState(() {
      _isConnecting = true;
    });

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.surface,
        content: Row(
          children: [
            const CircularProgressIndicator(),
            const SizedBox(width: 20),
            Expanded(
              child: Text(
                'Σύνδεση με '
                '${device.platformName.isNotEmpty ? device.platformName : "τη συσκευή"}...',
                style: const TextStyle(color: AppColors.textPrimary),
              ),
            ),
          ],
        ),
      ),
    );

    try {
      await context.read<SensorState>().connectToKnownCharacteristic(
            device: device,
            serviceUuid: kSensorServiceUuid,
            characteristicUuid: kSensorCharacteristicUuid,
          );

      if (!mounted) return;
      Navigator.of(context).pop(); // κλείνει το loading dialog
    } catch (e) {
      if (!mounted) return;
      Navigator.of(context).pop(); // κλείνει το loading dialog
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$e'), duration: const Duration(seconds: 6)),
      );
    } finally {
      if (mounted) {
        setState(() {
          _isConnecting = false;
        });
      }
    }
  }

  Future<void> _disconnect() => context.read<SensorState>().disconnect();

  /// Σύνδεση μέσω Wi-Fi: η πλακέτα πρέπει να έχει ενεργό Wi-Fi (Access Point
  /// ή Station) και το κινητό να είναι στο ίδιο δίκτυο.
  Future<void> _connectWifi() async {
    final hostCtrl = TextEditingController(text: kWifiDefaultHost);
    final portCtrl = TextEditingController(text: '$kWifiDefaultPort');
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: const Text('Σύνδεση μέσω Wi-Fi'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Access Point: σύνδεσε πρώτα το κινητό στο Wi-Fi '
              '«$kWifiApSsid» (κωδικός $kWifiApPassword). Αν η πλακέτα είναι '
              'σε άλλο δίκτυο, γράψε τη διεύθυνση IP που δείχνει.',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
            ),
            TextField(
              controller: hostCtrl,
              decoration: const InputDecoration(labelText: 'Διεύθυνση IP'),
              keyboardType: TextInputType.url,
            ),
            TextField(
              controller: portCtrl,
              decoration: const InputDecoration(labelText: 'Θύρα'),
              keyboardType: TextInputType.number,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('ΑΚΥΡΟ'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('ΣΥΝΔΕΣΗ'),
          ),
        ],
      ),
    );
    // (Οι controllers ΔΕΝ γίνονται dispose εδώ: το dialog μπορεί να είναι
    // ακόμα στο animation κλεισίματος και να τους χρησιμοποιεί.)
    final host = hostCtrl.text.trim();
    final port = int.tryParse(portCtrl.text.trim()) ?? kWifiDefaultPort;
    if (ok != true || host.isEmpty || !mounted) return;

    setState(() {
      _isConnecting = true;
    });
    final messenger = ScaffoldMessenger.of(context);
    try {
      await context.read<SensorState>().connectWifi(host, port);
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('$e'), duration: const Duration(seconds: 6)),
      );
    } finally {
      if (mounted) {
        setState(() {
          _isConnecting = false;
        });
      }
    }
  }

  void _openMonitor() {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (context) => const HomeShell()),
    );
  }

  void _openRawExplorer(BluetoothDevice device) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) => DeviceDetailPage(device: device),
      ),
    );
  }

  Widget _buildDeviceTile(ScanResult result, String? connectedDeviceId) {
    final device = result.device;
    final name = device.platformName.isNotEmpty
        ? device.platformName
        : 'Unknown device';
    final isKnownSensor = name.contains('VibrationSensor');
    final isConnected = connectedDeviceId == device.remoteId.toString();

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Row(
              children: [
                CircleAvatar(
                  backgroundColor: isKnownSensor
                      ? AppColors.brand.withOpacity(0.18)
                      : AppColors.surfaceVariant,
                  child: Icon(
                    Icons.sensors,
                    color: isKnownSensor
                        ? AppColors.brand
                        : AppColors.textSecondary,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(name,
                          style:
                              const TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      Text(
                        '${device.remoteId}\nRSSI: ${result.rssi} dBm',
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                if (isConnected)
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: AppColors.statusNormal.withOpacity(0.15),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                          color: AppColors.statusNormal.withOpacity(0.5)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 6,
                          height: 6,
                          decoration: const BoxDecoration(
                            color: AppColors.statusNormal,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 6),
                        const Text(
                          'Συνδεδεμένο',
                          style: TextStyle(
                            color: AppColors.statusNormal,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: isConnected
                ? Row(
                    children: [
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: _openMonitor,
                          icon: const Icon(Icons.show_chart, size: 18),
                          label: const Text('MONITOR'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _disconnect,
                          icon: const Icon(Icons.logout,
                              size: 18, color: AppColors.statusCritical),
                          label: const Text(
                            'ΑΠΟΣΥΝΔΕΣΗ',
                            style: TextStyle(color: AppColors.statusCritical),
                          ),
                          style: OutlinedButton.styleFrom(
                            side: const BorderSide(
                                color: AppColors.statusCritical),
                          ),
                        ),
                      ),
                    ],
                  )
                : SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: _isConnecting
                          ? null
                          : () => _connectToSensor(device),
                      icon: _isConnecting
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child:
                                  CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.bluetooth_connected, size: 18),
                      label: Text(_isConnecting ? 'ΣΥΝΔΕΣΗ...' : 'ΣΥΝΔΕΣΗ'),
                    ),
                  ),
          ),
          const Divider(height: 1, color: AppColors.outline),
          SizedBox(
            width: double.infinity,
            child: TextButton.icon(
              onPressed: () => _openRawExplorer(device),
              icon: const Icon(Icons.travel_explore, size: 18),
              label: const Text('Raw GATT Explorer'),
              style: TextButton.styleFrom(
                foregroundColor: AppColors.textSecondary,
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: const RoundedRectangleBorder(),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildConnectedBanner(String connectedDeviceId) {
    // Ψάχνει όνομα στη σαρωμένη λίστα αν υπάρχει — η μπάρα όμως πρέπει να
    // φαίνεται ΑΝΕΞΑΡΤΗΤΑ από το αν η συσκευή είναι αυτή τη στιγμή ορατή
    // στα αποτελέσματα σάρωσης (π.χ. δεν έχεις ξανασκανάρει ακόμα).
    final isWifi = connectedDeviceId.startsWith('wifi:');
    String? name = isWifi ? 'Wi-Fi ${connectedDeviceId.substring(5)}' : null;
    for (final result in _devices) {
      if (result.device.remoteId.toString() == connectedDeviceId) {
        if (result.device.platformName.isNotEmpty) {
          name = result.device.platformName;
        }
        break;
      }
    }

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.statusNormal.withOpacity(0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.statusNormal.withOpacity(0.4)),
      ),
      child: Row(
        children: [
          Icon(isWifi ? Icons.wifi : Icons.bluetooth_connected,
              size: 18, color: AppColors.statusNormal),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Συνδεδεμένο στο παρασκήνιο${name != null ? ": $name" : ""}',
              style: const TextStyle(
                color: AppColors.statusNormal,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          TextButton(
            onPressed: _openMonitor,
            child: const Text('MONITOR'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Vibration Monitor')),
      body: Column(
        children: [
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Icon(
                  _adapterState == BluetoothAdapterState.on
                      ? Icons.bluetooth
                      : Icons.bluetooth_disabled,
                  color: _adapterState == BluetoothAdapterState.on
                      ? AppColors.statusNormal
                      : AppColors.statusCritical,
                  size: 18,
                ),
                const SizedBox(width: 8),
                Text(
                  'Bluetooth: ${_adapterState.name}',
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          ElevatedButton.icon(
            onPressed: (_isScanning || _isConnecting) ? null : _startScan,
            icon: const Icon(Icons.search),
            label: Text(_isScanning ? 'SCANNING...' : 'SCAN FOR DEVICES'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: (_isScanning || _isConnecting) ? null : _connectWifi,
            icon: const Icon(Icons.wifi),
            label: const Text('ΣΥΝΔΕΣΗ ΜΕΣΩ Wi-Fi'),
          ),
          const SizedBox(height: 12),
          if (_isScanning || _isConnecting)
            const Padding(
              padding: EdgeInsets.all(8),
              child: CircularProgressIndicator(),
            ),
          // Selector<...,String?> στο connectedDeviceId αντί για
          // context.watch(): αυτό το κομμάτι (μπάρα + λίστα συσκευών)
          // ξαναχτίζεται ΜΟΝΟ σε connect/disconnect events, όχι σε κάθε
          // reading του αισθητήρα (~10 φορές/δευτερόλεπτο).
          Expanded(
            child: Selector<SensorState, String?>(
              selector: (_, state) => state.connectedDeviceId,
              builder: (context, connectedDeviceId, _) {
                return Column(
                  children: [
                    if (connectedDeviceId != null)
                      _buildConnectedBanner(connectedDeviceId),
                    Expanded(
                      child: _devices.isEmpty
                          ? const Center(
                              child: Text(
                                'No BLE devices found yet.',
                                style:
                                    TextStyle(color: AppColors.textSecondary),
                                textAlign: TextAlign.center,
                              ),
                            )
                          : ListView.builder(
                              itemCount: _devices.length,
                              itemBuilder: (context, index) =>
                                  _buildDeviceTile(
                                _devices[index],
                                connectedDeviceId,
                              ),
                            ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
