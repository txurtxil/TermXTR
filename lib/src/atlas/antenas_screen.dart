// lib/src/atlas/antenas_screen.dart
// v2.54.0 Atlas capa Antenas - auditoria celular: servidora + vecinas,
// banda humana, nivel dBm, posicion GPS y mediciones JSONL para
// triangulacion futura de torres. Mentalidad infra: inventario de celdas.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../storage/app_paths.dart';
import 'trace_service.dart';

class AntenasScreen extends StatefulWidget {
  const AntenasScreen({super.key});
  @override
  State<AntenasScreen> createState() => _AntenasScreenState();
}

class _AntenasScreenState extends State<AntenasScreen> {
  List<dynamic> _cells = [];
  String _err = '';
  bool _busy = false;
  Position? _pos;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    setState(() {
      _busy = true;
      _err = '';
    });
    try {
      _cells = await TraceService.cellAudit();
    } catch (e) {
      _err = '$e';
    }
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        throw StateError('GPS apagado');
      }
      var p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied) {
        p = await Geolocator.requestPermission();
      }
      if (p == LocationPermission.denied ||
          p == LocationPermission.deniedForever) {
        throw StateError('Sin permiso de ubicación');
      }
      _pos = await Geolocator.getCurrentPosition(
          desiredAccuracy: LocationAccuracy.high);
      await _saveMeasurement();
    } catch (e) {
      _err = _err.isEmpty ? '$e' : '$_err\n$e';
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _saveMeasurement() async {
    if (_pos == null) return;
    try {
      final f = File('${AppPaths.base}/atlas_cells.jsonl');
      List<String> lines = [];
      if (await f.exists()) {
        lines = (await f.readAsString()).split('\n').where((l) => l.isNotEmpty).toList();
        if (lines.length > 1999) lines = lines.sublist(lines.length - 1999);
      }
      lines.add(jsonEncode({
        'ts': DateTime.now().millisecondsSinceEpoch,
        'lat': _pos!.latitude,
        'lon': _pos!.longitude,
        'cells': _cells,
      }));
      await f.writeAsString(lines.join('\n') + '\n', flush: true);
    } catch (_) {}
  }

  static String _band(dynamic c) {
    final t = c['type']?.toString() ?? '';
    final e = c['earfcn'] ?? c['nrarfcn'] ?? c['arfcn'];
    if (e == null) return '';
    final earfcn = e as int;
    if (t == 'LTE') {
      if (earfcn >= 0 && earfcn <= 599) return 'B1 (2100)';
      if (earfcn >= 1200 && earfcn <= 1949) return 'B3 (1800)';
      if (earfcn >= 2750 && earfcn <= 3449) return 'B7 (2600)';
      if (earfcn >= 3450 && earfcn <= 3799) return 'B8 (900)';
      if (earfcn >= 6150 && earfcn <= 6449) return 'B20 (800)';
      if (earfcn >= 8040 && earfcn <= 8689) return 'B28 (700)';
      if (earfcn >= 13100 && earfcn <= 13199) return 'B38 (2600)';
      if (earfcn >= 36200 && earfcn <= 36349) return 'B41 (2500)';
      if (earfcn >= 28500 && earfcn <= 29000) return 'B65';
      return 'EARFCN $earfcn';
    }
    if (t == 'NR') {
      if (earfcn >= 620000 && earfcn <= 680000) return 'n78 (3500)';
      if (earfcn >= 121100 && earfcn <= 123400) return 'n28 (700)';
      if (earfcn >= 151600 && earfcn <= 152000) return 'n1';
      return 'NR-ARFCN $earfcn';
    }
    return '';
  }

  Color _sigColor(int dbm) {
    if (dbm >= -70) return Colors.green;
    if (dbm >= -90) return Colors.lightGreen;
    if (dbm >= -105) return Colors.amber;
    return Colors.redAccent;
  }

  @override
  Widget build(BuildContext context) {
    dynamic serving;
    for (final c in _cells) {
      if (c['registered'] == true) {
        serving = c;
        break;
      }
    }
    final others = _cells.where((c) => c['registered'] != true).toList();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Antenas'),
        actions: [
          IconButton(
            tooltip: 'Refrescar',
            icon: _busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh),
            onPressed: _busy ? null : () => unawaited(_refresh()),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_err.isNotEmpty)
            Padding(
              padding: const EdgeInsets.all(8),
              child: Text(_err,
                  style: const TextStyle(color: Colors.redAccent)),
            ),
          if (serving != null)
            Card(
              margin: const EdgeInsets.all(12),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'SERVIDORA ${serving['type']} · ${_band(serving)}',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 6),
                    Text(
                        'MCC/MNC: ${serving['mcc']}/${serving['mnc']} · TAC: ${serving['tac']} · CI: ${serving['ci'] ?? serving['nci'] ?? serving['cid']}'),
                    Text(
                        'EARFCN: ${serving['earfcn'] ?? serving['nrarfcn'] ?? serving['arfcn']} · PCI: ${serving['pci']}'),
                    const SizedBox(height: 6),
                    Row(children: [
                      Expanded(
                        child: LinearProgressIndicator(
                          value: (((serving['dbm'] as int?) ?? -120) + 120) / 70,
                          color: _sigColor(serving['dbm'] as int? ?? -120),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text('${serving['dbm']} dBm',
                          style: TextStyle(
                              color: _sigColor(
                                  serving['dbm'] as int? ?? -120),
                              fontWeight: FontWeight.bold)),
                    ]),
                  ],
                ),
              ),
            ),
          if (others.isNotEmpty)
            Expanded(
              child: ListView.builder(
                itemCount: others.length,
                itemBuilder: (_, i) {
                  final c = others[i];
                  return ListTile(
                    dense: true,
                    leading: Icon(Icons.cell_tower,
                        size: 18,
                        color: _sigColor(c['dbm'] as int? ?? -120)),
                    title: Text(
                        '${c['type']} ${_band(c)} · ${c['dbm'] ?? '?'} dBm'),
                    subtitle: Text(
                        'EARFCN ${c['earfcn'] ?? c['nrarfcn'] ?? c['arfcn']} · PCI ${c['pci'] ?? '-'} · TAC ${c['tac'] ?? '-'}'),
                  );
                },
              ),
            )
          else
            const Expanded(
              child: Center(child: Text('Sin vecinas visibles ahora mismo')),
            ),
          if (_pos != null)
            SizedBox(
              height: 220,
              child: FlutterMap(
                options: MapOptions(
                  initialCenter: LatLng(_pos!.latitude, _pos!.longitude),
                  initialZoom: 15,
                ),
                children: [
                  TileLayer(
                    urlTemplate:
                        'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                    userAgentPackageName: 'com.example.linux_container',
                  ),
                  MarkerLayer(markers: [
                    Marker(
                      point: LatLng(_pos!.latitude, _pos!.longitude),
                      width: 30,
                      height: 30,
                      child: const Icon(Icons.my_location,
                          color: Colors.blueAccent, size: 26),
                    ),
                  ]),
                  const SimpleAttributionWidget(
                      source: Text('© OpenStreetMap')),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
