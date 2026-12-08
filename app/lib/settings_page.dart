import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'ble_constants.dart';
import 'recordings_page.dart';
import 'sensor_state.dart';
import 'sensor_transport.dart';
import 'theme.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final TextEditingController _ssid = TextEditingController();
  final TextEditingController _pass = TextEditingController();
  final TextEditingController _command = TextEditingController();

  @override
  void dispose() {
    _ssid.dispose();
    _pass.dispose();
    _command.dispose();
    super.dispose();
  }

  Future<void> _send(String command) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await context.read<SensorState>().sendCommand(command);
      messenger.showSnackBar(SnackBar(
        content: Text('Εντολή: $command'),
        duration: const Duration(seconds: 1),
      ));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Δεν στάλθηκε: $e')));
    }
  }

  Future<void> _switchToWifi(String host) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await context.read<SensorState>().connectWifi(host, kWifiDefaultPort);
      messenger.showSnackBar(
          SnackBar(content: Text('Συνδέθηκε μέσω Wi-Fi ($host)')));
    } catch (e) {
      messenger.showSnackBar(
          SnackBar(content: Text('$e'), duration: const Duration(seconds: 6)));
    }
  }

  Widget _box({required Widget child}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.outline),
      ),
      child: child,
    );
  }

  Widget _title(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 8, top: 4),
        child: Text(text,
            style: const TextStyle(
                color: AppColors.textPrimary,
                fontWeight: FontWeight.w700,
                fontSize: 15)),
      );

  Widget _hint(String text) => Text(
        text,
        style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
      );

  /// Πτυσσόμενη ενότητα για τις προχωρημένες ρυθμίσεις.
  Widget _expandable(String title, IconData icon, List<Widget> children) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.outline),
      ),
      child: ExpansionTile(
        leading: Icon(icon, color: AppColors.textSecondary),
        title: Text(title,
            style: const TextStyle(
                color: AppColors.textPrimary, fontWeight: FontWeight.w600)),
        childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    );
  }

  /// Γραμμή επιλογών: κάθε επιλογή στέλνει "<εντολή> <τιμή>" στην πλακέτα.
  Widget _choiceRow(String label, String command, List<String> values,
      List<String> labels, String? current, bool enabled) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _hint(label),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (var i = 0; i < values.length; i++)
                ChoiceChip(
                  label: Text(labels[i]),
                  selected: current != null &&
                      current.toLowerCase() == values[i].toLowerCase(),
                  onSelected:
                      enabled ? (_) => _send('$command ${values[i]}') : null,
                ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Selector σε λίγα πεδία: η σελίδα δεν ξαναχτίζεται 4 φορές/s.
    return Selector<SensorState, _SettingsView>(
      selector: (_, s) => _SettingsView(
        warning: s.warningThreshold,
        critical: s.criticalThreshold,
        canCommand: s.supportsCommands,
        isWifi: s.transportKind == TransportKind.wifi,
        status: s.deviceStatus,
        recordRaw: s.recordRaw,
        alertsEnabled: s.alertsEnabled,
        lastRecording: s.lastRecordingInfo,
      ),
      builder: (context, v, _) {
        final st = v.status;
        final wifiMode = st['wifi'] ?? 'off';
        final ip = st['ip'] ?? '0.0.0.0';
        final wifiReady = wifiMode != 'off' && ip != '0.0.0.0';

        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            // ---- Όρια ----
            _title('Όρια προειδοποίησης'),
            _box(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _hint('Ειδοποίηση μόνο όταν ο κραδασμός μείνει πάνω από το '
                      'όριο για 3 s· ένα χτύπημα ή μια μετακίνηση δεν αρκούν.'),
                  const SizedBox(height: 16),
                  _ThresholdSlider(
                    label: 'Warning',
                    color: AppColors.statusWarning,
                    value: v.warning,
                    onChanged: (x) =>
                        context.read<SensorState>().updateThresholds(warning: x),
                  ),
                  const SizedBox(height: 12),
                  _ThresholdSlider(
                    label: 'Critical',
                    color: AppColors.statusCritical,
                    value: v.critical,
                    onChanged: (x) => context
                        .read<SensorState>()
                        .updateThresholds(critical: x),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),

            // ---- Καταγραφές ----
            _title('Καταγραφές'),
            _box(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _hint('Η καταγραφή ξεκινά από το κουμπί «ΕΝΑΡΞΗ ΚΑΤΑΓΡΑΦΗΣ» '
                      'στην οθόνη Monitor.'),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Αποθήκευση όλων των δειγμάτων'),
                    subtitle: const Text(
                      'Εκτός από τα μεγέθη (4 φορές/s), και κάθε δείγμα X/Y/Z. '
                      'Στα 4000 Hz: ~11 MB το λεπτό.',
                      style: TextStyle(fontSize: 12),
                    ),
                    value: v.recordRaw,
                    onChanged: (x) => context.read<SensorState>().setRecordRaw(x),
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.folder_open, color: AppColors.brand),
                    title: const Text('Οι καταγραφές μου'),
                    subtitle: const Text(
                      'Λίστα αρχείων, διαγραφή, μεταφορά στον υπολογιστή',
                      style: TextStyle(fontSize: 12),
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => const RecordingsPage()),
                    ),
                  ),
                  if (v.lastRecording != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Τελευταία:\n${v.lastRecording}',
                      style: const TextStyle(
                          color: AppColors.textSecondary,
                          fontFamily: 'monospace',
                          fontSize: 11),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 20),

            // ---- Ειδοποιήσεις ----
            _box(
              child: SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Ειδοποιήσεις'),
                subtitle: const Text(
                  'Κλείσε τις π.χ. όσο μεταφέρεις τη συσκευή. Η μέτρηση '
                  'συνεχίζεται κανονικά.',
                  style: TextStyle(fontSize: 12),
                ),
                value: v.alertsEnabled,
                onChanged: (x) => context.read<SensorState>().setAlertsEnabled(x),
              ),
            ),
            const SizedBox(height: 20),

            // ---- Προχωρημένα (πτυσσόμενα) ----
            _title('Προχωρημένες ρυθμίσεις'),
            _expandable('Αισθητήρας', Icons.tune, [
              if (!v.canCommand)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: _hint('Διαθέσιμες όταν η εφαρμογή είναι συνδεδεμένη.'),
                ),
              _choiceRow(
                  'Ρυθμός δειγματοληψίας ανά άξονα (Hz)',
                  'rate',
                  const ['500', '1000', '2000', '4000', '8000'],
                  const ['500', '1000', '2000', '4000', '8000'],
                  st['rate'],
                  v.canCommand),
              _choiceRow(
                  'Άξονες',
                  'axes',
                  const ['x', 'y', 'z', 'xz', 'xyz'],
                  const ['X', 'Y', 'Z', 'XZ', 'XYZ'],
                  st['axes'],
                  v.canCommand),
              _choiceRow('Εύρος μέτρησης (g)', 'range', const ['4', '8', '16'],
                  const ['±4', '±8', '±16'], st['range'], v.canCommand),
              _choiceRow(
                  'Φίλτρο LPF του αισθητήρα (Hz)',
                  'lpf',
                  const ['0', '2000', '1000', '500'],
                  const ['χωρίς', '2000', '1000', '500'],
                  st['lpf'],
                  v.canCommand),
              _choiceRow('Ρολόι I2C (kHz)', 'i2c', const ['400', '800'],
                  const ['400', '800'], st['i2c'], v.canCommand),
              _hint('Κανόνας: LPF ≈ ρυθμός / 4. Μέσω BLE αξιόπιστα έως 2000 Hz '
                  'σε 3 άξονες· για 4000–8000 Hz χρησιμοποίησε Wi-Fi. Για τις '
                  'περισσότερες χρήσεις αρκούν 1000–2000 Hz.'),
            ]),
            _expandable('Wi-Fi', Icons.wifi, [
              Text(
                'Πλακέτα: ${wifiMode.toUpperCase()}'
                '${wifiReady ? ' · IP $ip' : ''}',
                style: const TextStyle(
                    color: AppColors.textPrimary,
                    fontFamily: 'monospace',
                    fontSize: 13),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ElevatedButton.icon(
                    onPressed: v.canCommand ? () => _send('wifi ap') : null,
                    icon: const Icon(Icons.wifi_tethering, size: 18),
                    label: const Text('Access Point'),
                  ),
                  OutlinedButton(
                    onPressed: v.canCommand ? () => _send('wifi off') : null,
                    child: const Text('Κλείσιμο'),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              _hint('Access Point: δίκτυο «$kWifiApSsid», κωδικός '
                  '$kWifiApPassword. Σύνδεσε το κινητό σε αυτό και πάτα '
                  '«Μετάβαση σε Wi-Fi».'),
              const Divider(height: 24),
              _hint('Ή σύνδεση της πλακέτας σε υπάρχον δίκτυο 2,4 GHz '
                  '(χωρίς κενά σε όνομα και κωδικό):'),
              TextField(
                controller: _ssid,
                decoration:
                    const InputDecoration(labelText: 'Όνομα δικτύου (SSID)'),
              ),
              TextField(
                controller: _pass,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Κωδικός'),
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: v.canCommand
                    ? () {
                        final ssid = _ssid.text.trim();
                        if (ssid.isEmpty) return;
                        _send('wifi sta $ssid ${_pass.text.trim()}');
                      }
                    : null,
                child: const Text('Σύνδεση πλακέτας στο δίκτυο'),
              ),
              const Divider(height: 24),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed:
                      (!v.isWifi && wifiReady) ? () => _switchToWifi(ip) : null,
                  icon: const Icon(Icons.swap_horiz),
                  label: Text(v.isWifi
                      ? 'Η εφαρμογή είναι ήδη σε Wi-Fi'
                      : 'Μετάβαση σε Wi-Fi ($ip)'),
                ),
              ),
            ]),
            _expandable('Κονσόλα εντολών', Icons.code, [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _command,
                      enabled: v.canCommand,
                      decoration: const InputDecoration(
                        hintText: 'π.χ. status, bench 8000, help',
                      ),
                      onSubmitted: (text) {
                        if (text.trim().isEmpty) return;
                        _send(text);
                        _command.clear();
                      },
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.send),
                    onPressed: v.canCommand
                        ? () {
                            final text = _command.text;
                            if (text.trim().isEmpty) return;
                            _send(text);
                            _command.clear();
                          }
                        : null,
                  ),
                ],
              ),
            ]),
            const SizedBox(height: 24),
          ],
        );
      },
    );
  }
}

/// Τα πεδία που χρειάζεται η σελίδα· το Selector ξαναχτίζει μόνο όταν
/// αλλάξει κάποιο από αυτά.
class _SettingsView {
  final double warning;
  final double critical;
  final bool canCommand;
  final bool isWifi;
  final Map<String, String> status;
  final bool recordRaw;
  final bool alertsEnabled;
  final String? lastRecording;

  const _SettingsView({
    required this.warning,
    required this.critical,
    required this.canCommand,
    required this.isWifi,
    required this.status,
    required this.recordRaw,
    required this.alertsEnabled,
    required this.lastRecording,
  });

  static const List<String> _keys = [
    'rate',
    'axes',
    'range',
    'lpf',
    'i2c',
    'wifi',
    'ip',
  ];

  @override
  bool operator ==(Object other) {
    if (other is! _SettingsView) return false;
    if (warning != other.warning ||
        critical != other.critical ||
        canCommand != other.canCommand ||
        isWifi != other.isWifi ||
        recordRaw != other.recordRaw ||
        alertsEnabled != other.alertsEnabled ||
        lastRecording != other.lastRecording) {
      return false;
    }
    for (final k in _keys) {
      if (status[k] != other.status[k]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
      warning,
      critical,
      canCommand,
      isWifi,
      recordRaw,
      alertsEnabled,
      lastRecording,
      status['rate'],
      status['axes'],
      status['wifi'],
      status['ip']);
}

/// Slider ορίου σε λογαριθμική κλίμακα: 0,05 g έως 10 g.
class _ThresholdSlider extends StatelessWidget {
  final String label;
  final Color color;
  final double value; // σε g
  final ValueChanged<double> onChanged;

  const _ThresholdSlider({
    required this.label,
    required this.color,
    required this.value,
    required this.onChanged,
  });

  static const double _minG = 0.05;
  static const double _maxG = 10.0;

  static double _log10(double x) => math.log(x) / math.ln10;

  /// Στρογγυλοποίηση σε 2 σημαντικά ψηφία (π.χ. 0,0123 -> 0,012, 1,37 -> 1,4).
  static double _nice(double v) {
    final p = (_log10(v)).floor();
    final step = math.pow(10, p - 1).toDouble();
    return (v / step).round() * step;
  }

  static String format(double g) => '${g.toStringAsFixed(2)} g';

  @override
  Widget build(BuildContext context) {
    final clamped = value.clamp(_minG, _maxG).toDouble();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label,
                style: const TextStyle(
                    color: AppColors.textPrimary, fontWeight: FontWeight.w600)),
            Text(
              '${format(clamped)} RMS',
              style: TextStyle(
                  color: color,
                  fontFamily: 'monospace',
                  fontWeight: FontWeight.w700),
            ),
          ],
        ),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            activeTrackColor: color,
            thumbColor: color,
          ),
          child: Slider(
            value: _log10(clamped),
            min: _log10(_minG),
            max: _log10(_maxG),
            onChanged: (x) =>
                onChanged(_nice(math.pow(10, x).toDouble()).clamp(_minG, _maxG).toDouble()),
          ),
        ),
        // Ενδείξεις κλίμακας στις σωστές (λογαριθμικές) θέσεις.
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: SizedBox(
            height: 14,
            child: Stack(
              children: [
                for (final tick in const [0.1, 0.5, 1.0, 5.0, 10.0])
                  Align(
                    alignment: Alignment(
                        2 *
                                (_log10(tick) - _log10(_minG)) /
                                (_log10(_maxG) - _log10(_minG)) -
                            1,
                        0),
                    child: Text(
                      tick < 1 ? '$tick g' : '${tick.round()} g',
                      style: const TextStyle(
                          color: AppColors.textSecondary, fontSize: 11),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
