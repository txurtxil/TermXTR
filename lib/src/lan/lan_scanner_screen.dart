// lib/src/lan/lan_scanner_screen.dart
//
// v2.99.0 — Escáner LAN: descubrimiento + alta de host en 1 toque.

import 'dart:async';

import 'package:flutter/material.dart';

import '../ssh/ssh_host.dart';
import '../ssh/ssh_hosts_service.dart';
import 'lan_models.dart';
import 'lan_scanner_service.dart';

class LanScannerScreen extends StatefulWidget {
  const LanScannerScreen({super.key});

  @override
  State<LanScannerScreen> createState() => _LanScannerScreenState();
}

class _LanScannerScreenState extends State<LanScannerScreen> {
  final _service = LanScannerService();
  List<LanDevice> _devices = [];
  bool _scanning = false;
  bool _cancelled = false;
  String _progress = '';
  String? _error;

  Future<void> _scan() async {
    setState(() {
      _scanning = true;
      _cancelled = false;
      _devices = [];
      _error = null;
      _progress = 'Detectando IP local…';
    });
    final ip = await LanScannerService.localIp();
    if (!mounted) return;
    if (ip == null) {
      setState(() {
        _scanning = false;
        _error = 'No se pudo averiguar la IP local. ¿Wi-Fi activo sin portal cautivo?';
      });
      return;
    }
    final subnet = ip.split('.').sublist(0, 3).join('.');
    setState(() => _progress = 'Barrido TCP $subnet.0/24 + mDNS…');
    final tcpFuture = _service.tcpScan(ip, onProgress: (d, t) {
      if (mounted) setState(() => _progress = 'TCP $d/$t');
    });
    final mdnsFuture = _service.mdnsDiscovery();
    final results = await Future.wait([tcpFuture, mdnsFuture]);
    if (!mounted) return;
    final tcp = results[0] as List<LanDevice>;
    final mdns = results[1] as List<LanDevice>;
    final merged = <String, LanDevice>{};
    for (final d in tcp) {
      merged[d.ip] = d;
    }
    for (final d in mdns) {
      final existing = merged[d.ip];
      if (existing == null) {
        merged[d.ip] = d;
      } else {
        existing.mdnsNames.addAll(d.mdnsNames.where((n) => !existing.mdnsNames.contains(n)));
        existing.services.addAll(d.services);
      }
    }
    setState(() {
      _devices = merged.values.toList();
      _scanning = false;
      _progress = '${_devices.length} equipos (${tcp.length} TCP + ${mdns.length} mDNS)';
    });
  }

  Future<void> _addHost(LanDevice d) async {
    final nameCtrl = TextEditingController(text: d.bestName);
    final userCtrl = TextEditingController(text: 'root');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1C1C1E),
        title: const Text('Alta rápida de host', style: TextStyle(color: Colors.white)),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: nameCtrl, style: const TextStyle(color: Colors.white),
              decoration: const InputDecoration(labelText: 'Nombre', labelStyle: TextStyle(color: Colors.white54))),
          TextField(controller: userCtrl, style: const TextStyle(color: Colors.white),
              decoration: const InputDecoration(labelText: 'Usuario', labelStyle: TextStyle(color: Colors.white54))),
          const SizedBox(height: 8),
          Text('${d.ip} · SSH puerto 22 · MAC opcional en la ficha del host',
              style: const TextStyle(color: Colors.white38, fontSize: 12)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Añadir')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await SshHostsService.instance.add(SshHost(
      id: 'lan-${d.ip}-${DateTime.now().millisecondsSinceEpoch}',
      name: nameCtrl.text.trim().isEmpty ? d.bestName : nameCtrl.text.trim(),
      hostname: d.ip,
      port: 22,
      username: userCtrl.text.trim().isEmpty ? 'root' : userCtrl.text.trim(),
      osTag: d.osGuess,
    ));
    if (!mounted) return;
    setState(() => d.added = true);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('${d.bestName} añadido. Completa MAC/clave desde Hosts SSH.')),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: const Text('Escáner LAN', style: TextStyle(color: Colors.white)),
        actions: [
          if (_scanning)
            IconButton(
              tooltip: 'Cancelar',
              icon: const Icon(Icons.stop, color: Colors.redAccent),
              onPressed: () {
                _service.cancel();
                setState(() {
                  _scanning = false;
                  _cancelled = true;
                  _progress = 'Cancelado';
                });
              },
            )
          else
            IconButton(
              tooltip: 'Escanear',
              icon: const Icon(Icons.radar, color: Colors.tealAccent),
              onPressed: _scan,
            ),
        ],
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: Row(children: [
            if (_scanning)
              const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
            else
              Icon(_error != null ? Icons.error_outline : Icons.wifi_tethering,
                  color: _error != null ? Colors.redAccent : Colors.tealAccent, size: 18),
            const SizedBox(width: 10),
            Expanded(child: Text(_progress.isEmpty ? 'Pulsa el radar para escanear la subred.' : _progress,
                style: const TextStyle(color: Colors.white70))),
          ]),
        ),
        if (_error != null)
          Padding(padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Text(_error!, style: const TextStyle(color: Colors.redAccent))),
        const Divider(color: Colors.white12, height: 1),
        Expanded(
          child: ListView.builder(
            itemCount: _devices.length,
            itemBuilder: (ctx, i) {
              final d = _devices[i];
              return ListTile(
                dense: true,
                leading: Icon(
                  d.services.contains('SSH')
                      ? Icons.terminal
                      : d.services.contains('RDP')
                          ? Icons.desktop_windows
                          : d.services.contains('SMB')
                              ? Icons.dns
                              : Icons.devices_other,
                  color: d.services.contains('SSH') ? Colors.greenAccent : Colors.lightBlueAccent,
                ),
                title: Text(d.bestName, style: const TextStyle(color: Colors.white)),
                subtitle: Text(
                  '${d.ip} · ${d.services.take(4).join(' · ')}${d.services.length > 4 ? '…' : ''}',
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                ),
                trailing: d.added
                    ? const Icon(Icons.check_circle, color: Colors.greenAccent, size: 20)
                    : TextButton(
                        onPressed: () => _addHost(d),
                        child: const Text('AÑADIR', style: TextStyle(color: Colors.tealAccent, fontSize: 12))),
              );
            },
          ),
        ),
      ]),
    );
  }
}
