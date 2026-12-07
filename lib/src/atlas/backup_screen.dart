import 'package:file_selector/file_selector.dart';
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
          ],
        ),
      ),
    );
  }
}
