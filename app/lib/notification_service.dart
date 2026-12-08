import 'package:flutter_local_notifications/flutter_local_notifications.dart';

/// Απλό wrapper για local notifications όταν ξεπερνιούνται τα thresholds.
///
/// ΣΗΜΑΝΤΙΚΟ (περιορισμός Android, όχι δικού μας κώδικα): αυτό δουλεύει
/// αξιόπιστα όσο η διεργασία της εφαρμογής είναι ζωντανή — foreground ή
/// πρόσφατα στο background. ΔΕΝ εγγυάται ειδοποιήσεις μετά από πολλή ώρα με
/// κλειδωμένη οθόνη ή αν η εφαρμογή κλείσει εντελώς (swipe από recent
/// apps) — αυτό χρειάζεται Android Foreground Service, ξεχωριστό, μεγαλύτερο
/// κομμάτι δουλειάς με πρόσθετους περιορισμούς αξιοπιστίας ειδικά σε Samsung
/// συσκευές (βλ. Auto Blocker νωρίτερα σε αυτό το project).
class NotificationService {
  NotificationService._();
  static final NotificationService instance = NotificationService._();

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  bool _initialized = false;

  Future<void> init() async {
    if (_initialized) return;

    const androidSettings =
        AndroidInitializationSettings('@mipmap/ic_launcher');
    const initSettings = InitializationSettings(android: androidSettings);

    await _plugin.initialize(initSettings);
    _initialized = true;
  }

  Future<void> showThresholdAlert({
    required String title,
    required String body,
  }) async {
    if (!_initialized) return;

    const androidDetails = AndroidNotificationDetails(
      'vibration_alerts',
      'Ειδοποιήσεις Κραδασμού',
      channelDescription:
          'Ειδοποιήσεις όταν ξεπερνιούνται τα όρια Warning/Critical',
      importance: Importance.high,
      priority: Priority.high,
    );
    const details = NotificationDetails(android: androidDetails);

    // Το id βασισμένο στην ώρα ώστε διαδοχικές ειδοποιήσεις να μη
    // αντικαθιστούν η μία την άλλη στο notification tray.
    final id = DateTime.now().millisecondsSinceEpoch.remainder(100000);

    await _plugin.show(id, title, body, details);
  }
}
