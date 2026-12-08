import 'package:flutter/material.dart';

import 'file_server.dart';
import 'recorder.dart';
import 'theme.dart';

/// Οι καταγραφές CSV: πού βρίσκονται, ποιες υπάρχουν, διαγραφή και
/// μεταφορά στον υπολογιστή μέσω Wi-Fi.
class RecordingsPage extends StatefulWidget {
  const RecordingsPage({super.key});

  @override
  State<RecordingsPage> createState() => _RecordingsPageState();
}

class _RecordingsPageState extends State<RecordingsPage> {
  List<RecordingInfo> _items = <RecordingInfo>[];
  String _folder = '';
  bool _loading = true;
  bool _serverOn = FileTransferServer.instance.isRunning;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    // Ο server κλείνει όταν φεύγεις από τη σελίδα.
    FileTransferServer.instance.stop();
    super.dispose();
  }

  Future<void> _load() async {
    final dir = await recordingsDirectory();
    final items = await listRecordings();
    if (!mounted) return;
    setState(() {
      _folder = dir.path;
      _items = items;
      _loading = false;
    });
  }

  Future<void> _toggleServer(bool on) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      if (on) {
        await FileTransferServer.instance.start();
      } else {
        await FileTransferServer.instance.stop();
      }
    } catch (e) {
      messenger.showSnackBar(
          SnackBar(content: Text('Δεν ξεκίνησε η μεταφορά: $e')));
    }
    if (!mounted) return;
    setState(() {
      _serverOn = FileTransferServer.instance.isRunning;
    });
  }

  Future<void> _delete(RecordingInfo r) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: const Text('Διαγραφή καταγραφής'),
        content: Text('Να διαγραφεί η ${r.name};'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('ΑΚΥΡΟ'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('ΔΙΑΓΡΑΦΗ',
                style: TextStyle(color: AppColors.statusCritical)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await deleteRecording(r);
    await _load();
  }

  String _size(int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }

  /// "vib_20261026_143005" -> "26/10/2026 14:30:05"
  String _title(String name) {
    final m = RegExp(r'^vib_(\d{4})(\d{2})(\d{2})_(\d{2})(\d{2})(\d{2})')
        .firstMatch(name);
    if (m == null) return name;
    return '${m.group(3)}/${m.group(2)}/${m.group(1)} '
        '${m.group(4)}:${m.group(5)}:${m.group(6)}';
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

  @override
  Widget build(BuildContext context) {
    final url = FileTransferServer.instance.url;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Καταγραφές'),
        actions: [
          IconButton(
            tooltip: 'Ανανέωση',
            icon: const Icon(Icons.refresh),
            onPressed: _load,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                _box(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Φάκελος στο κινητό',
                          style: TextStyle(
                              color: AppColors.textPrimary,
                              fontWeight: FontWeight.w600)),
                      const SizedBox(height: 6),
                      SelectableText(
                        _folder,
                        style: const TextStyle(
                            color: AppColors.textSecondary,
                            fontFamily: 'monospace',
                            fontSize: 12),
                      ),
                      const SizedBox(height: 6),
                      const Text(
                        'Από εδώ τα παίρνεις με καλώδιο USB, ή τα στέλνεις '
                        'από την εφαρμογή «Αρχεία» του κινητού (Κοινοποίηση).',
                        style: TextStyle(
                            color: AppColors.textSecondary, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                _box(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Μεταφορά στον υπολογιστή (Wi-Fi)'),
                        subtitle: const Text(
                          'Ο υπολογιστής πρέπει να είναι στο ίδιο Wi-Fi με το '
                          'κινητό.',
                          style: TextStyle(fontSize: 12),
                        ),
                        value: _serverOn,
                        onChanged: _toggleServer,
                      ),
                      if (_serverOn && url != null) ...[
                        const Text(
                          'Άνοιξε στον browser του υπολογιστή:',
                          style: TextStyle(
                              color: AppColors.textSecondary, fontSize: 12),
                        ),
                        const SizedBox(height: 4),
                        SelectableText(
                          url,
                          style: const TextStyle(
                              color: AppColors.brand,
                              fontFamily: 'monospace',
                              fontSize: 18,
                              fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 4),
                        const Text(
                          'Μείνε σε αυτή τη σελίδα όσο κατεβάζεις τα αρχεία.',
                          style: TextStyle(
                              color: AppColors.textSecondary, fontSize: 12),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  _items.isEmpty
                      ? 'Δεν υπάρχουν ακόμα καταγραφές.'
                      : 'Καταγραφές (${_items.length})',
                  style: const TextStyle(
                      color: AppColors.textPrimary,
                      fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                for (final r in _items)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _box(
                      child: Row(
                        children: [
                          const Icon(Icons.insert_drive_file_outlined,
                              color: AppColors.brand),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(_title(r.name),
                                    style: const TextStyle(
                                        color: AppColors.textPrimary,
                                        fontWeight: FontWeight.w600)),
                                const SizedBox(height: 2),
                                Text(
                                  '${r.files.length} αρχεία · ${_size(r.totalBytes)}'
                                  '${r.hasRaw ? ' · με όλα τα δείγματα' : ''}',
                                  style: const TextStyle(
                                      color: AppColors.textSecondary,
                                      fontSize: 12),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: 'Διαγραφή',
                            icon: const Icon(Icons.delete_outline,
                                color: AppColors.textSecondary),
                            onPressed: () => _delete(r),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}
