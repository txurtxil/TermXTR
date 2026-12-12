// lib/src/ssh/snippets_screen.dart
//
// Snippets v2.2.0: comandos reutilizables guardados. Cada snippet se
// ejecuta en el host elegido con un toque (resultado en un dialogo).
// v2.44.0: modelo Snippet movido a snippet.dart y ejecucion a
// SnippetRunner (compartido con las acciones de notificacion).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import '../ui/app_theme.dart';

import '../storage/app_paths.dart';
import 'snippet.dart';
import 'snippet_runner.dart';
import 'ssh_host.dart';
import 'ssh_hosts_service.dart';


class SnippetsScreen extends StatefulWidget {
  const SnippetsScreen({super.key});

  @override
  State<SnippetsScreen> createState() => _SnippetsScreenState();
}

class _SnippetsScreenState extends State<SnippetsScreen> {
  List<Snippet> _snippets = [];
  bool _loading = true;
  List<SshHost> _hosts = [];

  File get _file => File('${AppPaths.base}/snippets.json');

  @override
  void initState() {
    super.initState();
    _loadAll();
  }

  Future<void> _loadAll() async {
    try {
      await SshHostsService.instance.loadFrom(AppPaths.base);
      _hosts = List.of(SshHostsService.instance.hosts);
    } catch (_) {
      _hosts = [];
    }
    _snippets = await SnippetStore.load();
    if (!mounted) return;
    setState(() => _loading = false);
  }

  Future<void> _save() async {
    final tmp = File('${_file.path}.tmp');
    await tmp.writeAsString(
        jsonEncode(_snippets.map((s) => s.toJson()).toList()),
        flush: true);
    await tmp.rename(_file.path);
  }

  Future<void> _edit([Snippet? existing]) async {
    final name = TextEditingController(text: existing?.name ?? '');
    final cmd = TextEditingController(text: existing?.command ?? '');
    final r = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.card,
        title: Text(existing == null ? 'Nuevo snippet' : 'Editar snippet',
            style: const TextStyle(color: AppColors.textHi)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: name,
              autofocus: true,
              style: const TextStyle(color: AppColors.textHi),
              decoration: const InputDecoration(
                  labelText: 'Nombre',
                  labelStyle: TextStyle(color: AppColors.textLo)),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: cmd,
              maxLines: 3,
              style: const TextStyle(
                  color: AppColors.textHi, fontFamily: 'monospace'),
              decoration: const InputDecoration(
                  labelText: 'Comando',
                  labelStyle: TextStyle(color: AppColors.textLo)),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancelar')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Guardar')),
        ],
      ),
    );
    if (r != true || name.text.trim().isEmpty) return;
    setState(() {
      if (existing == null) {
        _snippets.add(Snippet(
          id: DateTime.now().millisecondsSinceEpoch.toString(),
          name: name.text.trim(),
          command: cmd.text.trim(),
        ));
      } else {
        final i = _snippets.indexWhere((s) => s.id == existing.id);
        if (i >= 0) {
          _snippets[i] = Snippet(
              id: existing.id,
              name: name.text.trim(),
              command: cmd.text.trim(),
              needsConfirm: existing.needsConfirm,
              hostId: existing.hostId);
        }
      }
    });
    await _save();
  }

  Future<void> _delete(Snippet s) async {
    setState(() => _snippets.removeWhere((e) => e.id == s.id));
    await _save();
  }

  Future<String> _runOn(SshHost host, String command) =>
      SnippetRunner.run(host, command);

  Future<void> _run(Snippet s) async {
    // v2.100.0: comandos que modifican/reinician piden confirmación.
    if (s.needsConfirm) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: AppColors.card,
          title: Text('¿Ejecutar «${s.name}»?',
              style: const TextStyle(color: AppColors.textHi)),
          content: Text(s.command,
              style: const TextStyle(
                  color: AppColors.textLo,
                  fontFamily: 'monospace',
                  fontSize: 12)),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancelar')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Ejecutar')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    if (_hosts.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('No hay hosts configurados')));
      return;
    }
    // v2.100.0: snippet con host fijo (pack Windows) va directo, 1 toque.
    SshHost? fixed;
    if (s.hostId != null) {
      for (final h in _hosts) {
        if (h.id == s.hostId) fixed = h;
      }
    }
    final host = fixed ?? await showDialog<SshHost>(
      context: context,
      builder: (ctx) => SimpleDialog(
        backgroundColor: AppColors.card,
        title: const Text('Ejecutar en...',
            style: TextStyle(color: AppColors.textHi)),
        children: [
          for (final h in _hosts)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, h),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(h.name,
                        style:
                            const TextStyle(color: AppColors.textHi)),
                    Text(
                        '${h.username}@${h.hostname}${h.port != 22 ? ':${h.port}' : ''}',
                        style: const TextStyle(
                            color: AppColors.textLo, fontSize: 11)),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
    if (host == null) return;
    if (!mounted) return;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => const AlertDialog(
        backgroundColor: AppColors.card,
        content: Row(
          children: [
            SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: AppColors.accent)),
            SizedBox(width: 16),
            Text('Ejecutando...',
                style: TextStyle(color: AppColors.textHi)),
          ],
        ),
      ),
    );
    final out = await _runOn(host, s.command);
    if (!mounted) return;
    Navigator.pop(context); // cierra progress
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.card,
        title: Text('${s.name} · ${host.name}',
            style: const TextStyle(
                color: AppColors.textHi, fontSize: 14)),
        content: SingleChildScrollView(
          child: SelectableText(
            out,
            style: TextStyle(
              color: out.startsWith('ERROR')
                  ? AppColors.err
                  : AppColors.textHi,
              fontFamily: 'monospace',
              fontSize: 12,
            ),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cerrar')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        backgroundColor: AppColors.bg,
        elevation: 0,
        iconTheme: const IconThemeData(color: AppColors.textHi),
        title: const Text('Snippets',
            style: TextStyle(color: AppColors.textHi, fontSize: 16)),
      ),
      floatingActionButton: FloatingActionButton(
        backgroundColor: AppColors.accent,
        onPressed: () => _edit(),
        child: const Icon(Icons.add),
      ),
      body: _loading
          ? const Center(
              child: CircularProgressIndicator(color: AppColors.accent))
          : _snippets.isEmpty
              ? const Center(
                  child: Text(
                    'Sin snippets.\nPulsa + para guardar un comando.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: AppColors.textLo),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.all(8),
                  itemCount: _snippets.length,
                  itemBuilder: (_, i) {
                    final s = _snippets[i];
                    return Card(
                      color: AppColors.card,
                      child: ListTile(
                        title: Text(s.name,
                            style:
                                const TextStyle(color: AppColors.textHi)),
                        subtitle: Text(
                          s.command,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: AppColors.textLo,
                              fontFamily: 'monospace',
                              fontSize: 11),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              icon: const Icon(Icons.play_arrow,
                                  color: AppColors.accent),
                              tooltip: 'Ejecutar',
                              onPressed: () => _run(s),
                            ),
                            PopupMenuButton<String>(
                              iconColor: AppColors.textLo,
                              onSelected: (v) {
                                if (v == 'edit') _edit(s);
                                if (v == 'delete') _delete(s);
                              },
                              itemBuilder: (_) => const [
                                PopupMenuItem(
                                    value: 'edit',
                                    child: Text('Editar')),
                                PopupMenuItem(
                                    value: 'delete',
                                    child: Text('Eliminar')),
                              ],
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
    );
  }
}
