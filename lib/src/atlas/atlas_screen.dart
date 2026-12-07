// lib/src/atlas/atlas_screen.dart
// v2.48.0 Atlas - mapa de ruta WAN con nombres de saltos (router,
// operadores por AS), segmentos coloreados por latencia, marcadores de
// inicio/destino y resumen estilo AS path.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import 'antenas_screen.dart';
import 'linux_screen.dart';
import 'report.dart';
import 'atlas_names.dart';
import 'trace_models.dart';
import 'trace_service.dart';

class AtlasScreen extends StatefulWidget {
  final int initialView;
  final String? autoOpen;
  const AtlasScreen({super.key, this.initialView = 0, this.autoOpen});
  @override
  State<AtlasScreen> createState() => _AtlasScreenState();
}

class _AtlasScreenState extends State<AtlasScreen> {
  final _targetCtrl = TextEditingController(text: '1.1.1.1');
  static const _quickTargets = ['1.1.1.1', '8.8.8.8', 'google.com', 'youtube.com'];
  final _mapCtrl = MapController();
  List<TraceHop> _hops = [];
  List<Trace> _history = [];
  Map<String, String> _names = {};
  final Map<String, List<Map<String, dynamic>>> _inspected = {};
  String _asPath = '';
  bool _tracing = false;
  String? _error;
  bool _routeChanged = false;
  bool _lanWarn = false;
  String _myIp = '';
  int _view = 0; // 0 hub, 1 WAN

  @override
  void initState() {
    super.initState();
    _view = widget.initialView;
    final auto = widget.autoOpen;
    if (auto != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (auto == 'inspector') {
          unawaited(_inspectDialog());
        } else if (auto == 'scan') {
          unawaited(_scanLan());
        }
      });
    }
    unawaited(_load());
  }

  Future<void> _load() async {
    _history = await TraceService.loadHistory();
    _myIp = await TraceService.myIp();
    if (mounted) setState(() {});
  }

  Future<void> _trace() async {
    final target = _targetCtrl.text.trim();
    if (target.isEmpty || _tracing) return;
    setState(() {
      _tracing = true;
      _error = null;
      _routeChanged = false;
      _lanWarn = false;
    });
    try {
      final hops = (await TraceService.trace(target)).toList();
      for (var i = hops.length - 1; i > 0; i--) {
        if (hops[i].ip == hops[i - 1].ip) hops.removeAt(i);
      }
      await TraceService.geocode(hops);
      final names = await AtlasNames.resolveAll(hops);
      final asPath = await AtlasNames.asPath(hops, names);
      if (_myIp.isNotEmpty &&
          _myIp.split('.').length == 4 &&
          target.split('.').length == 4) {
        final sameNet = _myIp.split('.').take(3).join('.') ==
            target.split('.').take(3).join('.');
        final direct = hops.isNotEmpty && hops.first.ip == target;
        _lanWarn = sameNet && !direct;
      } else {
        _lanWarn = false;
      }
      final t = Trace(ts: DateTime.now(), target: target, hops: hops);
      if (_history.isNotEmpty && _history.first.signature != t.signature) {
        _routeChanged = true;
      }
      await TraceService.saveTrace(t);
      final hist = await TraceService.loadHistory();
      if (!mounted) return;
      setState(() {
        _hops = hops;
        _history = hist;
        _names = names;
        _asPath = asPath;
      });
      _fitMap();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _tracing = false);
    }
  }

  void _fitMap() {
    final pts =
        _hops.where((h) => h.hasCoords).map((h) => LatLng(h.lat!, h.lon!)).toList();
    if (pts.isEmpty) return;
    if (pts.length == 1) {
      _mapCtrl.move(pts.first, 10);
    } else {
      _mapCtrl.fitCamera(CameraFit.bounds(
          bounds: LatLngBounds.fromPoints(pts), padding: const EdgeInsets.all(40)));
    }
  }

  List<TraceHop> get _geoHops =>
      _hops.where((h) => h.hasCoords).toList(growable: false);

  Color _latColor(TraceHop h) {
    final ms = h.ms;
    if (ms == null) return Colors.grey;
    if (ms < 30) return Colors.green;
    if (ms < 80) return Colors.lightGreen;
    if (ms < 150) return Colors.amber;
    return Colors.redAccent;
  }

  String _ipClass(String ip) {
    final p = ip.split('.').map(int.tryParse).toList();
    if (p.length != 4 || p.any((x) => x == null)) return 'desconocida';
    final a = p[0]!;
    final b = p[1]!;
    final c = p[2]!;
    if (a == 10) return 'LAN privada (RFC1918)';
    if (a == 192 && b == 168) return 'LAN privada (RFC1918)';
    if (a == 172 && b >= 16 && b <= 31) return 'LAN privada (RFC1918)';
    if (a == 100 && b >= 64 && b <= 127) return 'CGNAT (compartida con otros clientes)';
    if (a == 127) return 'loopback';
    if (a == 169 && b == 254) return 'link-local (APIPA)';
    if (a == 0) return 'no especificada';
    if (a >= 224) return 'multicast';
    if (a == 192 && b == 0 && c == 0) return 'reservada IETF';
    if (a == 192 && b == 0 && c == 2) return 'TEST-NET (documentacion)';
    if (a == 198 && (b == 18 || b == 19)) return 'TEST-NET (documentacion)';
    if (a == 203 && b == 0 && c == 113) return 'TEST-NET (documentacion)';
    return 'publica';
  }

  @override
  Widget build(BuildContext context) {
    final geo = _geoHops;
    final pts = geo.map((h) => LatLng(h.lat!, h.lon!)).toList();
    return Scaffold(
      appBar: AppBar(
        leading: _view == 1
            ? IconButton(
                icon: const Icon(Icons.arrow_back),
                onPressed: () => setState(() => _view = 0),
              )
            : null,
        title: Text(_view == 0 ? 'Atlas' : 'Atlas — ruta WAN'),
        actions: [
          IconButton(
            tooltip: 'Log de diagnóstico',
            icon: const Icon(Icons.bug_report),
            onPressed: () => unawaited(_showLog()),
          ),
          IconButton(
            tooltip: 'Antenas',
            icon: const Icon(Icons.cell_tower),
            onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                    builder: (_) => const AntenasScreen())),
          ),
          IconButton(
            tooltip: 'Escanear LAN',
            icon: const Icon(Icons.wifi_tethering),
            onPressed: _tracing ? null : () => unawaited(_scanLan()),
          ),
          if (_hops.isNotEmpty)
            IconButton(
              tooltip: 'Exportar traza en PDF',
              icon: const Icon(Icons.picture_as_pdf),
              onPressed: () => unawaited(_exportTracePdf()),
            ),
          if (_hops.isNotEmpty)
            IconButton(
              tooltip: 'Copiar traza',
              icon: const Icon(Icons.ios_share),
              onPressed: () => unawaited(_share()),
            ),
          if (_history.isNotEmpty)
            IconButton(
              tooltip: 'Historial',
              icon: const Icon(Icons.history),
              onPressed: _showHistory,
            ),
        ],
      ),
      body: _view == 0
          ? _hubView()
          : Column(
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
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: Wrap(
              spacing: 8,
              children: [
                for (final t in _quickTargets)
                  ActionChip(
                    label: Text(t),
                    onPressed: _tracing
                        ? null
                        : () {
                            _targetCtrl.text = t;
                            unawaited(_trace());
                          },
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
          if (_hops.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  () {
                    final resp = _hops.where((h) => h.ip != null).length;
                    final dMs = _hops
                        .lastWhere((h) => h.ms != null,
                            orElse: () => _hops.last)
                        .ms;
                    final loss =
                        ((_hops.length - resp) * 100 / _hops.length).round();
                    return '$resp/${_hops.length} saltos · pérdida $loss%'
                        '${dMs != null ? " · destino $dMs ms" : ""}';
                  }(),
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ),
          if (_myIp.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('Este móvil: $_myIp',
                    style: const TextStyle(fontSize: 11)),
              ),
            ),
          if (_lanWarn)
            Container(
              width: double.infinity,
              color: Colors.orange.withValues(alpha: 0.2),
              padding: const EdgeInsets.all(8),
              child: Text(
                  '⚠ No llegas directo a ${_targetCtrl.text.trim()} aunque es de tu subred: aislamiento de clientes (AP isolation) o el equipo no responde.',
                  style: const TextStyle(fontSize: 12)),
            ),
          if (_asPath.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('Ruta: $_asPath',
                    maxLines: 2, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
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
                  PolylineLayer(
                    polylines: [
                      for (var i = 1; i < pts.length; i++)
                        Polyline(
                          points: [pts[i - 1], pts[i]],
                          strokeWidth: 4,
                          color: _latColor(geo[i]),
                        ),
                    ],
                  ),
                MarkerLayer(
                  markers: [
                    for (var i = 0; i < geo.length; i++)
                      Marker(
                        point: pts[i],
                        width: 32,
                        height: 32,
                        child: GestureDetector(
                          onTap: () => _showHop(geo[i]),
                          child: i == 0
                              ? const Icon(Icons.home,
                                  color: Colors.green, size: 28)
                              : (i == geo.length - 1
                                  ? const Icon(Icons.flag,
                                      color: Colors.redAccent, size: 28)
                                  : CircleAvatar(
                                      radius: 13,
                                      backgroundColor: _latColor(geo[i]),
                                      child: Text('${geo[i].hop}',
                                          style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 11)),
                                    )),
                        ),
                      ),
                  ],
                ),
                const SimpleAttributionWidget(
                    source: Text('© OpenStreetMap')),
              ],
            ),
          ),
          if (_hops.isNotEmpty)
            SizedBox(
              height: 190,
              child: ListView.builder(
                itemCount: _hops.length,
                itemBuilder: (_, i) {
                  final h = _hops[i];
                  final name = h.ip != null
                      ? (_names[h.ip] ?? h.ip!)
                      : 'sin respuesta';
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
                          : _latColor(h),
                      child: Text('${h.hop}',
                          style: const TextStyle(
                              color: Colors.white, fontSize: 10)),
                    ),
                    title: Text(name, overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                      [h.ptr ?? h.ip ?? '', place, extra]
                          .where((s) => s.isNotEmpty)
                          .join('\n'),
                      maxLines: 3,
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
    final name = h.ip != null ? (_names[h.ip] ?? h.ip!) : 'sin respuesta';
    showModalBottomSheet(
      context: context,
      builder: (_) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Salto ${h.hop} — $name',
                  style: const TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 16)),
              const SizedBox(height: 8),
              Text('IP: ${h.ip ?? '—'}'),
              if (h.ip != null) Text('Tipo: ${_ipClass(h.ip!)}'),
              Text('DNS inverso: ${h.ptr ?? '—'}'),
              Text('Latencia: ${h.ms != null ? '${h.ms} ms' : '—'}'),
              Text('Operador: ${h.isp ?? '—'}'),
              Text('ASN: ${h.as ?? '—'}'),
              Text(
                  'Ubicación: ${[h.city, h.country].where((s) => s != null && s.isNotEmpty).join(', ')}'),
              if (h.isLan)
                const Text(
                    'salto interno: sin ASN ni geolocalizacion publica (100.64.x = CGNAT: el operador comparte tu IP publica con mas clientes)',
                    style: TextStyle(fontSize: 12, color: Colors.white54)),
              if (h.ip != null && _inspected.containsKey(h.ip))
                Text('Puertos: ' +
                    _inspected[h.ip]!
                        .map((r) => '${r['port']}')
                        .join(', ')),
              if (h.ip != null)
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton.icon(
                      icon: const Icon(Icons.settings_ethernet, size: 18),
                      label: const Text('Analizar'),
                      onPressed: () async {
                        Navigator.pop(context);
                        await _inspectAndShow(h);
                      },
                    ),
                    TextButton.icon(
                      icon: const Icon(Icons.edit, size: 18),
                      label: const Text('Renombrar'),
                      onPressed: () async {
                        Navigator.pop(context);
                        await _renameHop(h);
                      },
                    ),
                  ],
                ),
            ]),
      ),
    );
  }

  Future<void> _renameHop(TraceHop h) async {
    final ctrl = TextEditingController(text: _names[h.ip] ?? '');
    final r = await showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text('Renombrar ${h.ip}'),
        content: TextField(
          controller: ctrl,
          decoration: const InputDecoration(labelText: 'Nombre'),
          autofocus: true,
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancelar')),
          FilledButton(
              onPressed: () => Navigator.pop(context, ctrl.text.trim()),
              child: const Text('Guardar')),
        ],
      ),
    );
    if (r == null || h.ip == null) return;
    await AtlasNames.setAlias(h.ip!, r.isEmpty ? null : r);
    _names = await AtlasNames.resolveAll(_hops);
    _asPath = await AtlasNames.asPath(_hops, _names);
    if (mounted) setState(() {});
  }

  Future<void> _exportTracePdf() async {
    showDialog(
      context: context,
      builder: (_) => const AlertDialog(
        content: Row(children: [
          SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2)),
          SizedBox(width: 12),
          Text('Generando PDF...'),
        ]),
      ),
    );
    try {
      final pdf = await tracePdf(
        Trace(
            ts: DateTime.now(),
            target: _targetCtrl.text.trim(),
            hops: _hops),
        _names,
        myIp: _myIp,
      );
      if (!mounted) return;
      Navigator.pop(context);
      await shareReport(pdf);
    } catch (e) {
      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('PDF fallo: $e')));
      }
    }
  }

  Future<void> _share() async {
    final resp = _hops.where((h) => h.ip != null).length;
    final dMs = _hops.lastWhere((h) => h.ms != null, orElse: () => _hops.last).ms;
    final loss = _hops.isEmpty
        ? 0
        : ((_hops.length - resp) * 100 / _hops.length).round();
    final sb = StringBuffer()
      ..writeln('Atlas TermXTR — destino ${_targetCtrl.text.trim()}')
      ..writeln(
          '$resp/${_hops.length} saltos · pérdida $loss%${dMs != null ? " · destino $dMs ms" : ""}')
      ..writeln('Ruta: $_asPath');
    for (final h in _hops) {
      final name = h.ip != null ? (_names[h.ip] ?? h.ip!) : 'sin respuesta';
      sb.writeln(
          '${h.hop}. $name (${h.ip ?? "*"})${h.ms != null ? " ${h.ms} ms" : ""}');
    }
    await Clipboard.setData(ClipboardData(text: sb.toString()));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Traza copiada al portapapeles')));
    }
  }

  static const _svcNames = {
    21: 'FTP', 22: 'SSH', 23: 'Telnet', 25: 'SMTP', 53: 'DNS',
    80: 'HTTP', 110: 'POP3', 161: 'SNMP', 443: 'HTTPS', 445: 'SMB',
    554: 'RTSP', 3389: 'RDP', 7547: 'TR-069 (gestión ISP)',
    8080: 'HTTP-alt', 8291: 'RouterOS-API', 9100: 'Impresión'
  };

  Future<void> _inspectAndShow(TraceHop h) async {
    showDialog(
      context: context,
      builder: (_) => const AlertDialog(
        content: Row(
          children: [
            SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2)),
            SizedBox(width: 12),
            Text('Analizando…'),
          ],
        ),
      ),
    );
    List<Map<String, dynamic>> res = [];
    try {
      res = await TraceService.inspect(h.ip!);
    } catch (_) {}
    if (!mounted) return;
    _inspected[h.ip!] = res;
    await TraceService.upsertInspection(h.ip!, res);
    Navigator.pop(context);
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text('Puertos ${h.ip}'),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final r in res)
                ListTile(
                  dense: true,
                  leading: Icon(
                    r['detail'].toString().isNotEmpty
                        ? Icons.info_outline
                        : Icons.circle,
                    size: 16,
                  ),
                  title: Text(
                      '${r['port']} · ${_svcNames[r['port']] ?? 'abierto'}'),
                  subtitle: Text(r['detail'].toString().isEmpty
                      ? 'abierto (sin banner)'
                      : r['detail'].toString()),
                ),
              if (res.isEmpty)
                const Text('Sin puertos abiertos detectados en 6 s.'),
            ],
          ),
        ),
        actions: [
          TextButton.icon(
            icon: const Icon(Icons.copy, size: 16),
            label: const Text('Copiar'),
            onPressed: () async {
              final txt = res
                  .map((r) =>
                      '${r['port']}: ${_svcNames[r['port']] ?? 'abierto'} - ${r['detail']}')
                  .join('\n');
              await Clipboard.setData(
                  ClipboardData(text: 'Puertos ${h.ip}:\n$txt'));
            },
          ),
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cerrar')),
        ],
      ),
    );
  }

  Widget _hubView() {
    final tools = <(IconData, String, String, void Function())>[
      (
        Icons.route,
        'Ruta WAN',
        'Traceroute geolocalizado: por donde sale tu conexión',
        () => setState(() => _view = 1)
      ),
      (
        Icons.settings_ethernet,
        'Inspector',
        'Puertos, banners SSH/HTTP/TLS de cualquier IP',
        () => unawaited(_inspectDialog())
      ),
      (
        Icons.wifi_tethering,
        'Escanear LAN',
        'Equipos vivos del /24 · vendor OUI · nuevos',
        () => unawaited(_scanLan())
      ),
      (
        Icons.cell_tower,
        'Antenas',
        'Cobertura móvil: celdas, dBm, torres estimadas',
        () => Navigator.push(
            context,
            MaterialPageRoute(
                builder: (_) => const AntenasScreen()))
      ),
      (
        Icons.terminal,
        'Sistema',
        'Shell toybox: diagnostico del propio dispositivo (kernel, RAM, bateria, red)',
        () => Navigator.push(
            context, MaterialPageRoute(builder: (_) => const LinuxScreen()))
      ),
      (Icons.history, 'Historial', 'Trazas guardadas y cambios de ruta',
          () => _showHistory()),
      (Icons.bug_report, 'Diagnóstico', 'Log XTRATLAS en anillo',
          () => unawaited(_showLog())),
      (
        Icons.picture_as_pdf,
        'Informes',
        'PDF del estado de red (WAN/LAN/antenas/inspector) y compartir',
        () => unawaited(_reportAndShare())
      ),
    ];
    return GridView.count(
      crossAxisCount: 2,
      padding: const EdgeInsets.all(12),
      mainAxisSpacing: 10,
      crossAxisSpacing: 10,
      childAspectRatio: 1.12,
      children: [
        for (final t in tools)
          Card(
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: t.$4,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(t.$1, size: 28),
                    const Spacer(),
                    Text(t.$2,
                        style: const TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 15)),
                    Text(t.$3,
                        style: const TextStyle(fontSize: 11),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _inspectDialog() async {
    final ctrl = TextEditingController();
    final ip = await showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Inspector de equipo'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
              labelText: 'IP o host', hintText: '192.168.10.1'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancelar')),
          FilledButton(
              onPressed: () => Navigator.pop(context, ctrl.text.trim()),
              child: const Text('Analizar')),
        ],
      ),
    );
    if (ip == null || ip.isEmpty) return;
    await _inspectAndShow(TraceHop(hop: 0, ip: ip));
  }

  static const _oui = {
    '00:50:56': 'VMware', '00:0c:29': 'VMware', '00:05:69': 'VMware',
    '52:54:00': 'QEMU/KVM', '08:00:27': 'VirtualBox', '00:15:5d': 'Hyper-V',
    'b8:27:eb': 'Raspberry Pi', 'dc:a6:32': 'Raspberry Pi',
    'e4:5f:01': 'Raspberry Pi', 'd8:3a:dd': 'Raspberry Pi',
    '84:f3:eb': 'Espressif', '3c:71:bf': 'Espressif', '8c:aa:b5': 'Espressif',
    '24:6f:28': 'Espressif', 'a4:cf:12': 'Espressif',
    '64:09:80': 'Xiaomi', '78:02:f8': 'Xiaomi', '9c:99:a0': 'Xiaomi',
    '50:8f:4c': 'Xiaomi', '28:e3:1f': 'Xiaomi',
    '50:c7:bf': 'TP-Link', '84:16:f9': 'TP-Link', '5c:63:bf': 'TP-Link',
    '9c:a6:15': 'TP-Link',
    '20:e5:2a': 'Netgear', 'a0:04:60': 'Netgear',
    '84:1b:5e': 'Netgear', '28:c6:8e': 'Netgear',
    '00:e0:4c': 'Realtek'
  };

  static String _ouiVendor(String mac) {
    if (mac.length < 8) return '';
    return _oui[mac.substring(0, 8)] ?? '';
  }

  Future<void> _reportAndShare() async {
    showDialog(
      context: context,
      builder: (_) => const AlertDialog(
        content: Row(children: [
          SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2)),
          SizedBox(width: 12),
          Text('Generando informe…'),
        ]),
      ),
    );
    try {
      final pdf = await atlasReportPdf(myIp: _myIp);
      if (!mounted) return;
      Navigator.pop(context);
      await shareReport(pdf);
    } catch (e) {
      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Informe fallo: $e')));
      }
    }
  }

  Future<void> _scanLan() async {
    // subred del telefono: del primer salto (router) o fallback
    final base = _hops.isNotEmpty && _hops.first.ip != null
        ? _hops.first.ip!.split('.').take(3).join('.')
        : '192.168.10';
    showDialog(
      context: context,
      builder: (_) => const AlertDialog(
        content: Row(children: [
          SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2)),
          SizedBox(width: 12),
          Text('Escaneando la LAN…'),
        ]),
      ),
    );
    List<Map<String, dynamic>> res = [];
    try {
      res = await TraceService.scanLan(base);
    } catch (_) {}
    if (!mounted) return;
    try {
      final inv = await TraceService.loadInventory();
      for (final r in res) {
        final ip = r['ip'].toString();
        if (!inv.containsKey(ip)) {
          r['nuevo'] = true;
          inv[ip] = DateTime.now().millisecondsSinceEpoch;
        }
      }
      await TraceService.saveInventory(inv);
    } catch (_) {}
    try {
      final neigh = await TraceService.toolboxRun('ip neigh');
      for (final r in res) {
        for (final line in neigh.split('\n')) {
          if (line.startsWith(r['ip'].toString() + ' ')) {
            final m = RegExp(r'([0-9a-f]{2}:){5}[0-9a-f]{2}',
                    caseSensitive: false)
                .firstMatch(line);
            if (m != null) {
              r['mac'] = m.group(0)!.toLowerCase();
              r['vendor'] = _ouiVendor(r['mac']);
            }
          }
        }
      }
    } catch (_) {}
    await TraceService.appendSweep(base, res);
    Navigator.pop(context);
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text('LAN $base.0/24'),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final r in res)
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.computer, size: 18),
                  title: Row(children: [
                    Expanded(
                      child: Text(
                          r['ptr'].toString().isNotEmpty
                              ? r['ptr'].toString()
                              : r['ip'].toString(),
                          overflow: TextOverflow.ellipsis),
                    ),
                    if (r['nuevo'] == true)
                      const Padding(
                        padding: EdgeInsets.only(left: 6),
                        child: Chip(
                            label: Text('NUEVO',
                                style: TextStyle(fontSize: 9)),
                            visualDensity: VisualDensity.compact),
                      ),
                  ]),
                  subtitle: Text(
                      '${r['ip']} · puertos ${(r['ports'] as List).join(", ")}'
                      '${r['vendor'].toString().isNotEmpty ? " · " + r['vendor'].toString() : ""}'),
                  onTap: () {
                    Navigator.pop(context);
                    final h = TraceHop(
                        hop: 0,
                        ip: r['ip'].toString());
                    unawaited(_inspectAndShow(h));
                  },
                ),
              if (res.isEmpty)
                const Text(
                    'Nada encontrado. Si solo falta todo salvo el router: aislamiento de clientes (AP isolation) activo en el WiFi.'),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cerrar')),
        ],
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
            title: Text(
                '${t.target} — ${t.ts.toLocal()}'.substring(
                    0,
                    ('${t.target} — ${t.ts.toLocal()}').length > 42
                        ? 42
                        : '${t.target} — ${t.ts.toLocal()}'.length)),
            subtitle: Text(
                '${t.hops.length} saltos${changed ? ' · ruta cambiada' : ''}'),
            onTap: () async {
              Navigator.pop(context);
              final names = await AtlasNames.resolveAll(t.hops);
              final asPath = await AtlasNames.asPath(t.hops, names);
              if (!mounted) return;
              setState(() {
                _hops = t.hops;
                _names = names;
                _asPath = asPath;
              });
              _fitMap();
            },
          );
        },
      ),
    );
  }
}
