import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'sensor_state.dart';
import 'theme.dart';
import 'vibration_event.dart';

class HistoryPage extends StatelessWidget {
  const HistoryPage({super.key});

  String _formatTime(DateTime dt) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';
  }

  Color _severityColor(EventSeverity severity) => severity == EventSeverity.critical
      ? AppColors.statusCritical
      : AppColors.statusWarning;

  IconData _severityIcon(EventSeverity severity) =>
      severity == EventSeverity.critical
          ? Icons.error
          : Icons.warning_amber_rounded;

  @override
  Widget build(BuildContext context) {
    // Selector<...,int> στο events.length αντί για context.watch(): έτσι
    // αυτή η σελίδα ξαναχτίζεται ΜΟΝΟ όταν πραγματικά προστεθεί/καθαριστεί
    // event, όχι σε κάθε νέο reading του αισθητήρα (~10 φορές/δευτερόλεπτο).
    return Selector<SensorState, int>(
      selector: (_, state) => state.events.length,
      builder: (context, _, __) {
        final events =
            context.read<SensorState>().events.toList().reversed.toList();

        if (events.isEmpty) {
          return const Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                'Δεν έχουν καταγραφεί events ακόμα.\nΘα εμφανιστούν εδώ όταν η '
                'επιτάχυνση ξεπεράσει τα όρια Warning/Critical.',
                textAlign: TextAlign.center,
                style: TextStyle(color: AppColors.textSecondary),
              ),
            ),
          );
        }

        return ListView.builder(
          padding: const EdgeInsets.symmetric(vertical: 8),
          itemCount: events.length,
          itemBuilder: (context, index) {
            final event = events[index];
            final color = _severityColor(event.severity);

            return Card(
              margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: ListTile(
                leading: Icon(_severityIcon(event.severity), color: color),
                title: Text(
                  event.message,
                  style: TextStyle(color: color, fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  '${_formatTime(event.timestamp)}  ·  ${event.magnitude.toStringAsFixed(3)} g',
                  style:
                      const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
              ),
            );
          },
        );
      },
    );
  }
}
