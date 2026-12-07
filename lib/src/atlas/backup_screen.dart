import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:file_selector/file_selector.dart';
import '../storage/app_paths.dart';
import 'package:flutter/material.dart';

import 'report.dart';

class BackupScreen extends StatefulWidget {
  const BackupScreen({super.key});

  @override
  State<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends State<BackupScreen> {
  bool _busy = false;
  String _msg =
      'Exporta TODO (cobertura, rutas, hosts, grupos, ajustes) como un solo fichero JSON y guardalo donde quieras (Drive, email...). En otro dispositivo: instala la app, ven aqui y pulsa Restaurar.';

  Future<void> _export() async {
    setState(() {
      _busy = true;
      _msg = 'Generando backup...';
    });
    try {
      final f = await exportBackupBundle();
      await shareReport(f);
      setState(() => _msg =
          'Backup generado: ${f.path.split('/').last} (${(f.lengthSync() / 1024).round()} KB). Compartelo a Drive para tenerlo en la nube.');
    } catch (e) {
      setState(() => _msg = 'Error: $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _import() async {
    setState(() {
      _busy = true;
      _msg = 'Selecciona el fichero termxtr_backup_*.json';
    });
    try {
      final x = await openFile(
          acceptedTypeGroups: [XTypeGroup(extensions: ['json'])]);
      if (x == null) {
        setState(() {
          _busy = false;
          _msg = 'Cancelado.';
        });
        return;
      }
      final n = await restoreBackupBundle(await x.readAsBytes());
      setState(() => _msg =
          'Restaurados $n ficheros. REINICIA la app para ver todo (hosts, cobertura, ajustes).');
    } catch (e) {
      setState(() => _msg = 'Error: $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _clean() async {
    setState(() {
      _busy = true;
      _msg = 'Limpiando coverage.jsonl...';
    });
    try {
      final f = File('${AppPaths.base}/coverage.jsonl');
      final lines = await f.readAsLines();
      final pts = lines
          .where((l) => l.trim().isNotEmpty)
          .map((l) => (jsonDecode(l) as Map).cast<String, dynamic>())
          .toList();
      final out = <Map<String, dynamic>>[];
      Map<String, dynamic>? last;
      for (final p in pts) {
        if (last != null) {
          final d = _dist((last['lat'] as num).toDouble(),
              (last['lon'] as num).toDouble(),
              (p['lat'] as num).toDouble(),
              (p['lon'] as num).toDouble());
          final dt = (p['ts'] as num).toInt() - (last['ts'] as num).toInt();
          if (d < 3 && dt < 2000) continue;
          if (dt > 0 && dt < 30000 && d / (dt / 1000) * 3.6 > 250) continue;
        }
        out.add(p);
        last = p;
      }
      final sink = f.openWrite();
      for (final p in out) {
        sink.writeln(jsonEncode(p));
      }
      await sink.flush();
      await sink.close();
      setState(() => _msg =
          'Limpieza OK: ${pts.length - out.length} puntos eliminados (${out.length} conservados). Reinicia la app para refrescar el mapa.');
    } catch (e) {
      setState(() => _msg = 'Error: $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  double _dist(double a1, double o1, double a2, double o2) {
    const r = 6371000.0;
    const pi = 3.1415926535897932;
    final dA = (a2 - a1) * pi / 180;
    final dO = (o2 - o1) * pi / 180;
    final h = sin(dA / 2) * sin(dA / 2) +
        cos(a1 * pi / 180) * cos(a2 * pi / 180) * sin(dO / 2) * sin(dO / 2);
    return 2 * r * asin(sqrt(h));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Backup completo')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(_msg),
            const SizedBox(height: 16),
            FilledButton.icon(
                onPressed: _busy ? null : _export,
                icon: const Icon(Icons.cloud_upload),
                label: const Text('Exportar TODO')),
            const SizedBox(height: 8),
            OutlinedButton.icon(
                onPressed: _busy ? null : _import,
                icon: const Icon(Icons.cloud_download),
                label: const Text('Restaurar desde fichero')),
            const SizedBox(height: 8),
            OutlinedButton.icon(
                onPressed: _busy ? null : _clean,
                icon: const Icon(Icons.cleaning_services),
                label: const Text('Limpiar duplicados del acumulado')),
          ],
        ),
      ),
    );
  }
}
