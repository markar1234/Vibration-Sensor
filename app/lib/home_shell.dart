import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'history_page.dart';
import 'monitor_page.dart';
import 'sensor_state.dart';
import 'settings_page.dart';
import 'theme.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _selectedIndex = 0;

  static const _titles = ['Monitor', 'History', 'Settings'];

  static const _pages = [
    MonitorPage(),
    HistoryPage(),
    SettingsPage(),
  ];

  @override
  Widget build(BuildContext context) {
    // ΣΗΜΑΝΤΙΚΟ: δεν κάνουμε εδώ context.watch<SensorState>(). Το
    // SensorState ενημερώνεται ~10 φορές/δευτερόλεπτο όσο έρχονται live
    // δεδομένα — αν όλο το shell (μαζί με το NavigationBar) εξαρτιόταν
    // από αυτό, θα ξαναχτιζόταν τόσο συχνά που τα taps στα tabs θα
    // "χάνονταν". Το κουμπί καθαρισμού ιστορικού είναι το μόνο που
    // χρειάζεται το SensorState εδώ, οπότε απομονώνεται παρακάτω με
    // Selector — ξαναχτίζεται ΜΟΝΟ αυτό, ΜΟΝΟ όταν αλλάζει πραγματικά το
    // events.isEmpty, όχι σε κάθε reading.
    //
    // Το πίσω (system back ή leading βελάκι) πλέον ΔΕΝ αποσυνδέει — απλά
    // επιστρέφει στο scan, αφήνοντας τη σύνδεση ενεργή. Μόνο το ρητό
    // κουμπί "Αποσύνδεση" κάνει πραγματική αποσύνδεση.
    return Scaffold(
      appBar: AppBar(
        title: Text(_titles[_selectedIndex]),
        actions: [
          if (_selectedIndex == 1)
            Selector<SensorState, bool>(
              selector: (_, state) => state.events.isEmpty,
              builder: (context, isEmpty, _) => IconButton(
                icon: const Icon(Icons.delete_outline),
                tooltip: 'Καθαρισμός ιστορικού',
                onPressed: isEmpty
                    ? null
                    : () => context.read<SensorState>().clearEvents(),
              ),
            ),
          TextButton.icon(
            onPressed: () async {
              await context.read<SensorState>().disconnect();
              if (!mounted) return;
              Navigator.of(context).maybePop();
            },
            icon: const Icon(Icons.logout, color: AppColors.statusCritical),
            label: const Text(
              'Αποσύνδεση',
              style: TextStyle(color: AppColors.statusCritical),
            ),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: IndexedStack(index: _selectedIndex, children: _pages),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _selectedIndex,
        backgroundColor: AppColors.surface,
        onDestinationSelected: (index) =>
            setState(() => _selectedIndex = index),
        destinations: const [
          NavigationDestination(
              icon: Icon(Icons.show_chart), label: 'Monitor'),
          NavigationDestination(icon: Icon(Icons.history), label: 'History'),
          NavigationDestination(icon: Icon(Icons.tune), label: 'Settings'),
        ],
      ),
    );
  }
}
