import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'notification_service.dart';
import 'scan_page.dart';
import 'sensor_state.dart';
import 'theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await NotificationService.instance.init();

  runApp(
    ChangeNotifierProvider(
      create: (_) => SensorState(),
      child: const VibrationMonitorApp(),
    ),
  );
}

class VibrationMonitorApp extends StatelessWidget {
  const VibrationMonitorApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Vibration Monitor',
      theme: buildAppTheme(),
      home: const ScanPage(),
    );
  }
}
