import 'dart:convert';
import 'dart:io';

import 'recorder.dart';

/// Μικρός web server στο κινητό για τη μεταφορά των καταγραφών στον
/// υπολογιστή, χωρίς καλώδιο και χωρίς επιπλέον packages: ο υπολογιστής
/// (στο ίδιο Wi-Fi με το κινητό) ανοίγει τη διεύθυνση σε έναν browser και
/// κατεβάζει τα αρχεία CSV.
class FileTransferServer {
  FileTransferServer._();
  static final FileTransferServer instance = FileTransferServer._();

  HttpServer? _server;
  String? url;

  bool get isRunning => _server != null;

  Future<String> start({int port = 8080}) async {
    final running = url;
    if (_server != null && running != null) return running;
    final dir = await recordingsDirectory();
    final server = await HttpServer.bind(InternetAddress.anyIPv4, port);
    _server = server;
    server.listen((request) => _handle(request, dir));
    final ip = await _localIp();
    final address = 'http://${ip ?? '<IP του κινητού>'}:$port/';
    url = address;
    return address;
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    url = null;
    if (server != null) await server.close(force: true);
  }

  Future<void> _handle(HttpRequest request, Directory dir) async {
    final response = request.response;
    try {
      final path = request.uri.path;
      if (path == '/' || path.isEmpty) {
        final files = <File>[];
        await for (final entity in dir.list()) {
          if (entity is File) {
            final name = entity.uri.pathSegments.last;
            if (name.endsWith('.csv') || name.endsWith('.txt')) files.add(entity);
          }
        }
        files.sort((a, b) => b.path.compareTo(a.path));
        final html = StringBuffer()
          ..write('<!doctype html><html><head><meta charset="utf-8">')
          ..write('<meta name="viewport" content="width=device-width,initial-scale=1">')
          ..write('<title>VibrationMonitor</title><style>')
          ..write('body{font-family:sans-serif;margin:24px;max-width:720px}')
          ..write('li{margin:8px 0}a{color:#2563eb}</style></head><body>')
          ..write('<h2>Καταγραφές VibrationMonitor</h2>');
        if (files.isEmpty) {
          html.write('<p>Δεν υπάρχουν ακόμα καταγραφές.</p>');
        } else {
          html.write('<ul>');
          for (final f in files) {
            final name = f.uri.pathSegments.last;
            final kb = ((await f.length()) / 1024).toStringAsFixed(1);
            html.write('<li><a href="/f/${Uri.encodeComponent(name)}">'
                '${htmlEscape.convert(name)}</a> ($kb KB)</li>');
          }
          html.write('</ul>');
        }
        html.write('</body></html>');
        response.headers.contentType = ContentType.html;
        response.write(html.toString());
      } else if (path.startsWith('/f/')) {
        final name = Uri.decodeComponent(path.substring(3));
        final file = File('${dir.path}/$name');
        if (name.contains('/') || name.contains('..')) {
          response.statusCode = HttpStatus.badRequest;
        } else if (!await file.exists()) {
          response.statusCode = HttpStatus.notFound;
        } else {
          response.headers.set(
              'Content-Type',
              name.endsWith('.csv')
                  ? 'text/csv; charset=utf-8'
                  : 'text/plain; charset=utf-8');
          response.headers
              .set('Content-Disposition', 'attachment; filename="$name"');
          await response.addStream(file.openRead());
        }
      } else {
        response.statusCode = HttpStatus.notFound;
      }
    } catch (_) {
      try {
        response.statusCode = HttpStatus.internalServerError;
      } catch (_) {}
    }
    try {
      await response.close();
    } catch (_) {}
  }

  /// Η διεύθυνση IPv4 του κινητού στο Wi-Fi.
  static Future<String?> _localIp() async {
    try {
      final interfaces = await NetworkInterface.list(
          type: InternetAddressType.IPv4, includeLoopback: false);
      for (final i in interfaces) {
        if (i.name.toLowerCase().contains('wlan') && i.addresses.isNotEmpty) {
          return i.addresses.first.address;
        }
      }
      for (final i in interfaces) {
        if (i.addresses.isNotEmpty) return i.addresses.first.address;
      }
    } catch (_) {}
    return null;
  }
}
