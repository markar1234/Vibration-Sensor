enum EventSeverity { warning, critical }

/// Μία εγγραφή στο ιστορικό — καταγράφεται όταν το magnitude ξεπεράσει ένα
/// από τα thresholds στο SensorState.
class VibrationEvent {
  final DateTime timestamp;
  final EventSeverity severity;
  final double magnitude;
  final String message;

  const VibrationEvent({
    required this.timestamp,
    required this.severity,
    required this.magnitude,
    required this.message,
  });
}
