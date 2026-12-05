// lib/src/atlas/atlas_screen.dart
// v2.45.0 Atlas - mapa de la ruta WAN: traceroute local (VpnService sin
// root), geo sin clave, historial con deteccion de cambio de ruta.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import 'trace_models.dart';
import 'trace_service.dart';

class AtlasScreen extends StatefulWidget {
  const AtlasScreen({super.key});
  @override
  State<AtlasScreen> createState() => _AtlasScreenState();
}

class _AtlasScreenState extends State<AtlasScreen> {
  final _targetCtrl = TextEditingController(text: '1.1.1.1');
  final _mapCtrl = MapController();
  List<TraceHop> _hops = [];
  List<Trace> _history = [];
  bool _tracing = false;
  String? _error;
  bool _routeChanged = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    _history = await TraceService.loadHistory();
    if (mounted) setState(() {});
  }

  Future<void> _trace() async {
    final target = _targetCtrl.text.trim();
    if (target.isEmpty || _tracing) return;
    setState(() {
      _tracing = true;
      _error = null;
      _routeChanged = false;
    });
    try {
      final consent = await TraceService.ensureVpnConsent();
      if (!consent) throw StateError('Sin consentimiento VPN');
      final hops = await TraceService.trace(target);
      await TraceService.geocode(hops);
      final t =
          Trace(ts: DateTime.now(), target: target, hops: hops);
      if (_history.isNotEmpty && _history.first.signature != t.signature) {
        _routeChanged = true;
      }
      await TraceService.saveTrace(t);
      final hist = await TraceService.loadHistory();
      if (!mounted) return;
      setState(() {
        _hops = hops;
        _history = hist;
      });
      _fitMap();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _tracing = false);
    }
  }

  void _fitMap() {
    final pts = _hops.where((h) => h.hasCoords).map((h) => LatLng(h.lat!, h.lon!)).toList();
    if (pts.isEmpty) return;
    if (pts.length == 1) {
      _mapCtrl.move(pts.first, 10);
    } else {
      _mapCtrl.fitCamera(CameraFit.bounds(
          bounds: LatLngBounds.fromPoints(pts), padding: const EdgeInsets.all(40)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final pts = _hops.where((h) => h.hasCoords).map((h) => LatLng(h.lat!, h.lon!)).toList();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Atlas — ruta WAN'),
        actions: [
          IconButton(
            tooltip: 'Log de diagnóstico',
            icon: const Icon(Icons.bug_report),
            onPressed: () => unawaited(_showLog()),
          ),
          if (_history.isNotEmpty)
            IconButton(
              tooltip: 'Historial',
              icon: const Icon(Icons.history),
              onPressed: _showHistory,
            ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _targetCtrl,
                    enabled: !_tracing,
                    decoration: const InputDecoration(
                      labelText: 'Destino',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    onSubmitted: (_) => unawaited(_trace()),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: _tracing ? null : () => unawaited(_trace()),
                  icon: _tracing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.route),
                  label: const Text('Trazar'),
                ),
              ],
            ),
          ),
          if (_tracing)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: LinearProgressIndicator(),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.all(8),
              child: Text(_error!,
                  style: const TextStyle(color: Colors.redAccent)),
            ),
          if (_routeChanged)
            Container(
              width: double.infinity,
              color: Colors.amber.withValues(alpha: 0.2),
              padding: const EdgeInsets.all(8),
              child: const Text(
                  '⚠ La ruta ha cambiado respecto a la traza anterior'),
            ),
          Expanded(
            child: FlutterMap(
              mapController: _mapCtrl,
              options: const MapOptions(
                initialCenter: LatLng(40.0, -3.7),
                initialZoom: 5,
              ),
              children: [
                TileLayer(
                  urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                  userAgentPackageName: 'com.example.linux_container',
                ),
                if (pts.length >= 2)
                  PolylineLayer(polylines: [
                    Polyline(points: pts, strokeWidth: 3, color: Colors.blueAccent),
                  ]),
                MarkerLayer(
                  markers: [
                    for (final h in _hops)
                      if (h.hasCoords)
                        Marker(
                          point: LatLng(h.lat!, h.lon!),
                          width: 30,
                          height: 30,
                          child: GestureDetector(
                            onTap: () => _showHop(h),
                            child: CircleAvatar(
                              radius: 13,
                              backgroundColor: h.isLan
                                  ? Colors.green
                                  : Colors.blueAccent,
                              child: Text('${h.hop}',
                                  style: const TextStyle(
                                      color: Colors.white, fontSize: 11)),
                            ),
                          ),
                        ),
                  ],
                ),
                const SimpleAttributionWidget(source: Text('© OpenStreetMap')),
              ],
            ),
          ),
          if (_hops.isNotEmpty)
            SizedBox(
              height: 180,
              child: ListView.builder(
                itemCount: _hops.length,
                itemBuilder: (_, i) {
                  final h = _hops[i];
                  final name = h.ptr ?? h.ip ?? 'sin respuesta';
                  final place = [
                    if (h.city != null && h.city!.isNotEmpty) h.city,
                    if (h.country != null && h.country!.isNotEmpty) h.country,
                  ].join(', ');
                  final extra = [
                    if (h.isp != null && h.isp!.isNotEmpty) h.isp,
                    if (h.as != null && h.as!.isNotEmpty) h.as,
                  ].join(' · ');
                  return ListTile(
                    dense: true,
                    leading: CircleAvatar(
                      radius: 12,
                      backgroundColor: h.ip == null
                          ? Colors.grey
                          : (h.isLan ? Colors.green : Colors.blueAccent),
                      child: Text('${h.hop}',
                          style: const TextStyle(
                              color: Colors.white, fontSize: 10)),
                    ),
                    title: Text(name, overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                      [place, extra].where((s) => s.isNotEmpty).join('\n'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: Text(h.ms != null ? '${h.ms} ms' : '—'),
                    onTap: () => _showHop(h),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  void _showHop(TraceHop h) {
    showModalBottomSheet(
      context: context,
      builder: (_) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Salto ${h.hop}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 8),
          Text('IP: ${h.ip ?? '—'}'),
          Text('DNS inverso: ${h.ptr ?? '—'}'),
          Text('Latencia: ${h.ms != null ? '${h.ms} ms' : '—'}'),
          Text('Operador: ${h.isp ?? '—'}'),
          Text('ASN: ${h.as ?? '—'}'),
          Text('Ubicación: ${[h.city, h.country].where((s) => s != null && s.isNotEmpty).join(', ')}'),
          if (h.isLan) const Text('IP privada (LAN/CGNAT)'),
        ]),
      ),
    );
  }

  Future<void> _showLog() async {
    final log = await TraceService.getLog();
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Log Atlas (XTRATLAS)'),
        content: SingleChildScrollView(
          child: SelectableText(log, style: const TextStyle(fontSize: 11)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cerrar'),
          ),
        ],
      ),
    );
  }

  void _showHistory() {
    showModalBottomSheet(
      context: context,
      builder: (_) => ListView.builder(
        shrinkWrap: true,
        itemCount: _history.length,
        itemBuilder: (_, i) {
          final t = _history[i];
          final changed = i > 0 && _history[i - 1].signature != t.signature;
          return ListTile(
            dense: true,
            leading: const Icon(Icons.route),
            title: Text('${t.target} — ${t.ts.toLocal()}'.substring(0,
                ('${t.target} — ${t.ts.toLocal()}').length > 40
                    ? 40
                    : '${t.target} — ${t.ts.toLocal()}'.length)),
            subtitle: Text('${t.hops.length} saltos${changed ? ' · ruta cambiada' : ''}'),
            onTap: () {
              Navigator.pop(context);
              setState(() => _hops = t.hops);
              _fitMap();
            },
          );
        },
      ),
    );
  }
}
