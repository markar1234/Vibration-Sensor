import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'recordings_page.dart';
import 'sensor_state.dart';
import 'sensor_transport.dart';
import 'spectrum_chart.dart';
import 'theme.dart';
import 'vibration_chart.dart';

/// Κάτω από αυτόν τον κραδασμό η «κυρίαρχη συχνότητα» είναι απλώς θόρυβος
/// και δεν εμφανίζεται.
const double kMinVibrationForFrequencyG = 0.02;

class MonitorPage extends StatelessWidget {
  const MonitorPage({super.key});

  // -------------------------------------------------------------------------
  // Βοηθητικά
  // -------------------------------------------------------------------------
  Color _stateColor(String state) {
    switch (state) {
      case 'critical':
        return AppColors.statusCritical;
      case 'warning':
        return AppColors.statusWarning;
      default:
        return AppColors.statusNormal;
    }
  }

  String _stateLabel(String state) {
    switch (state) {
      case 'critical':
        return 'ΚΡΙΣΙΜΟΣ ΚΡΑΔΑΣΜΟΣ';
      case 'warning':
        return 'ΑΥΞΗΜΕΝΟΣ ΚΡΑΔΑΣΜΟΣ';
      default:
        return 'ΚΑΝΟΝΙΚΑ';
    }
  }

  Color _zoneColor(String zone) {
    switch (zone) {
      case 'A':
        return AppColors.statusNormal;
      case 'B':
        return AppColors.brand;
      case 'C':
        return AppColors.statusWarning;
      default:
        return AppColors.statusCritical;
    }
  }

  String _g(double v) => '${v >= 0 ? '+' : '−'}${v.abs().toStringAsFixed(2)}';

  String _mmss(Duration d) {
    final m = d.inMinutes.toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  Widget _card({required Widget child, Color? border}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: border ?? AppColors.outline),
      ),
      child: child,
    );
  }

  Widget _caption(String text) => Text(
        text,
        style: const TextStyle(
            color: AppColors.textSecondary, fontSize: 12, letterSpacing: 0.6),
      );

  Widget _small(String text) => Text(
        text,
        style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
      );

  Widget _bigValue(String value, String unit, {Color? color, double size = 26}) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(value,
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: size,
              fontWeight: FontWeight.w700,
              color: color ?? AppColors.textPrimary,
            )),
        const SizedBox(width: 4),
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Text(unit,
              style: const TextStyle(
                  color: AppColors.textSecondary, fontSize: 13)),
        ),
      ],
    );
  }

  Widget _detailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(child: _small(label)),
          Text(value,
              style: const TextStyle(
                  color: AppColors.textPrimary,
                  fontFamily: 'monospace',
                  fontSize: 13)),
        ],
      ),
    );
  }

  Widget _legendDot(String label, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        _small(label),
      ],
    );
  }

  Future<void> _startRecording(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await context.read<SensorState>().startRecording();
    } catch (e) {
      messenger.showSnackBar(
          SnackBar(content: Text('Η καταγραφή δεν ξεκίνησε: $e')));
    }
  }

  Future<void> _stopRecording(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final info = await context.read<SensorState>().stopRecording();
    if (info == null) return;
    messenger.showSnackBar(SnackBar(
      content: Text('Αποθηκεύτηκε:\n$info'),
      duration: const Duration(seconds: 8),
      action: SnackBarAction(
        label: 'ΑΡΧΕΙΑ',
        onPressed: () => navigator.push(
          MaterialPageRoute<void>(builder: (_) => const RecordingsPage()),
        ),
      ),
    ));
  }

  // -------------------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    final state = context.watch<SensorState>();
    final m = state.metrics;
    final connected = state.isConnected;
    final isWifi = state.transportKind == TransportKind.wifi;
    final status = state.deviceStatus;
    final stateColor = _stateColor(state.alarmState);
    final pending = state.aboveWarningSeconds;

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ---- Σύνδεση ----
            Row(
              children: [
                Icon(
                  !connected
                      ? Icons.link_off
                      : (isWifi ? Icons.wifi : Icons.bluetooth_connected),
                  size: 16,
                  color: connected
                      ? AppColors.statusNormal
                      : AppColors.statusCritical,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: _small(connected
                      ? '${state.connectionLabel} · '
                          '${state.receivedRate.toStringAsFixed(0)} δείγματα/s'
                          '${state.lossPercent >= 0.5 ? ' · απώλειες ${state.lossPercent.toStringAsFixed(1)} %' : ''}'
                      : 'Αποσυνδεδεμένο'),
                ),
              ],
            ),

            // ---- Καταγραφή ----
            if (connected)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: state.isRecording
                      ? ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.statusCritical,
                            foregroundColor: Colors.white,
                          ),
                          onPressed: () => _stopRecording(context),
                          icon: const Icon(Icons.stop),
                          label: Text(
                            'ΤΕΛΟΣ ΚΑΤΑΓΡΑΦΗΣ · ${_mmss(state.recordingElapsed)} · '
                            '${(state.recordingBytes / 1e6).toStringAsFixed(1)} MB',
                          ),
                        )
                      : OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppColors.textPrimary,
                            side: const BorderSide(
                                color: AppColors.statusCritical),
                          ),
                          onPressed: () => _startRecording(context),
                          icon: const Icon(Icons.fiber_manual_record,
                              color: AppColors.statusCritical),
                          label: const Text('ΕΝΑΡΞΗ ΚΑΤΑΓΡΑΦΗΣ (CSV)'),
                        ),
                ),
              ),

            if (connected && !state.alertsEnabled)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: _small('🔕 Οι ειδοποιήσεις είναι κλειστές (Ρυθμίσεις).'),
              ),
            if (connected && !state.isHighRate && state.receivedSamples > 0)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: _small('Παλιό firmware: 10 δείγματα/s, χωρίς φάσμα.'),
              ),
            if (state.benchmarkData)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: _small('Benchmark: η πλακέτα στέλνει συνθετικά δεδομένα '
                    '("bench off" για επιστροφή).'),
              ),
            const SizedBox(height: 14),

            // ---- Κατάσταση και κραδασμός ----
            _card(
              border: m == null ? AppColors.outline : stateColor.withOpacity(0.7),
              child: Column(
                children: [
                  Text(
                    m == null ? 'ΑΝΑΜΟΝΗ ΔΕΔΟΜΕΝΩΝ' : _stateLabel(state.alarmState),
                    style: TextStyle(
                      color: m == null ? AppColors.textSecondary : stateColor,
                      fontWeight: FontWeight.w800,
                      fontSize: 16,
                      letterSpacing: 1.0,
                    ),
                  ),
                  const SizedBox(height: 8),
                  _bigValue(
                    m == null ? '—' : m.vibrationTotalG.toStringAsFixed(2),
                    'g',
                    color: m == null ? AppColors.textSecondary : stateColor,
                    size: 40,
                  ),
                  const SizedBox(height: 2),
                  _caption('ΚΡΑΔΑΣΜΟΣ · μέσος όρος 2 s'),
                  if (m != null && pending > 0 && state.alarmState == 'normal')
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        'Πάνω από το όριο εδώ και ${pending.toStringAsFixed(1)} s '
                        '(ειδοποίηση μετά από 3 s)',
                        style: const TextStyle(
                            color: AppColors.statusWarning, fontSize: 12),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // ---- Στατική επιτάχυνση και συχνότητα ----
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: _card(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _caption('ΣΤΑΤΙΚΗ ΕΠΙΤΑΧΥΝΣΗ'),
                        const SizedBox(height: 6),
                        _bigValue(
                            m == null ? '—' : m.gravityTotalG.toStringAsFixed(2),
                            'g'),
                        const SizedBox(height: 4),
                        _small(m == null
                            ? 'βαρύτητα'
                            : 'X ${_g(m.gravityG[0])}  Y ${_g(m.gravityG[1])}  '
                                'Z ${_g(m.gravityG[2])}'),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _card(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _caption('ΣΥΧΝΟΤΗΤΑ'),
                        const SizedBox(height: 6),
                        _bigValue(
                          (m != null &&
                                  m.hasSpectrum &&
                                  m.vibrationTotalG >= kMinVibrationForFrequencyG)
                              ? m.dominantHz.toStringAsFixed(1)
                              : '—',
                          'Hz',
                        ),
                        const SizedBox(height: 4),
                        _small((m != null &&
                                m.hasSpectrum &&
                                m.vibrationTotalG >= kMinVibrationForFrequencyG)
                            ? '≈ ${(m.dominantHz * 60).toStringAsFixed(0)} rpm'
                            : 'χωρίς σημαντικό κραδασμό'),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),

            // ---- Γράφημα ----
            const Text(
              'Κραδασμός ανά άξονα (g), τελευταία ~50 s',
              style: TextStyle(
                  color: AppColors.textPrimary, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.outline),
              ),
              child: VibrationChart(readings: state.recentReadings),
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _legendDot('X', AppColors.chartX),
                const SizedBox(width: 16),
                _legendDot('Y', AppColors.chartY),
                const SizedBox(width: 16),
                _legendDot('Z', AppColors.chartZ),
              ],
            ),
            const SizedBox(height: 16),

            // ---- Λεπτομέρειες (κλειστές) ----
            Container(
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.outline),
              ),
              child: ExpansionTile(
                title: const Text('Λεπτομέρειες',
                    style: TextStyle(
                        color: AppColors.textPrimary,
                        fontWeight: FontWeight.w600)),
                childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
                expandedCrossAxisAlignment: CrossAxisAlignment.start,
                children: m == null
                    ? [_small('Δεν υπάρχουν ακόμα δεδομένα.')]
                    : [
                        _detailRow('Κραδασμός X / Y / Z (g)',
                            '${m.vibrationG[0].toStringAsFixed(3)} / '
                                '${m.vibrationG[1].toStringAsFixed(3)} / '
                                '${m.vibrationG[2].toStringAsFixed(3)}'),
                        _detailRow('Μέγιστη τιμή X / Y / Z (g)',
                            '${m.peakG[0].toStringAsFixed(2)} / '
                                '${m.peakG[1].toStringAsFixed(2)} / '
                                '${m.peakG[2].toStringAsFixed(2)}'),
                        _detailRow('Crest factor (μέγιστη / RMS)',
                            m.crestFactor.toStringAsFixed(1)),
                        if (m.hasSpectrum) ...[
                          _detailRow('Ταχύτητα δόνησης 10–1000 Hz',
                              '${m.velocityRmsMmS.toStringAsFixed(2)} mm/s'),
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 3),
                            child: Row(
                              children: [
                                Expanded(
                                    child: _small(
                                        'Ζώνη ISO 10816 (ενδεικτική, για μηχανές)')),
                                Text('Ζώνη ${m.isoZone}',
                                    style: TextStyle(
                                        color: _zoneColor(m.isoZone),
                                        fontWeight: FontWeight.w700)),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),
                          _small('Φάσμα 0–${(m.sampleRate / 2).toStringAsFixed(0)} Hz '
                              '(ανάλυση ${m.binHz.toStringAsFixed(1)} Hz)'),
                          const SizedBox(height: 6),
                          SpectrumChart(
                            spectrum: m.spectrumG,
                            binHz: m.binHz,
                            markerHz: m.vibrationTotalG >= kMinVibrationForFrequencyG
                                ? m.dominantHz
                                : 0,
                          ),
                        ],
                        const SizedBox(height: 10),
                        _detailRow('Ρύθμιση πλακέτας',
                            '${status['rate'] ?? '?'} Hz · ${status['axes'] ?? '?'} · '
                                '±${status['range'] ?? '?'} g'),
                        _detailRow('Σύνδεση',
                            '${state.receivedKBps.toStringAsFixed(1)} kB/s · '
                                'απώλειες ${state.lossPercent.toStringAsFixed(2)} %'),
                      ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
