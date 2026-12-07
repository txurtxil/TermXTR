// lib/src/atlas/antenas_screen.dart
// v2.55.0 Atlas Antenas - audit + ANALITICA de cobertura: estadisticas
// por celda desde atlas_cells.jsonl, estimacion de torres por centroide
// ponderado (peso ~ dBm), handovers, WCDMA parseado.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:path_provider/path_provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'report.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:share_plus/share_plus.dart';

import 'route_models.dart';

import '../storage/app_paths.dart';
import 'trace_service.dart';

class AntenasScreen extends StatefulWidget {
  const AntenasScreen({super.key});
  @override
  State<AntenasScreen> createState() => _AntenasScreenState();
}

class _CellStat {
  String key = '';
  String label = '';
  int count = 0;
  int sumDbm = 0;
  int minDbm = 0;
  int maxDbm = -200;
  int lastTs = 0;
  double lat = 0;
  double lon = 0;
  double radius = 0;
  int rawId = 0;
}

class _AntenasScreenState extends State<AntenasScreen> {
  List<dynamic> _cells = [];
  String _err = '';
  bool _busy = false;
  Position? _pos;
  final MapController _mapCtrl = MapController();
  final GlobalKey _mapKeyNow = GlobalKey();
  _CellStat? _pinned;
  List<Map<String, dynamic>> _coverage = [];
  int _lowSince = 0;
  int _recInterval = 5;
  bool _recBusy = false;
  int _lastLowWarn = 0;
  Map<String, dynamic> _net = {};
  int _view = 0;
  final List<_CellStat> _stats = [];
  int _handovers = 0;
  bool _recording = false;
  Timer? _recTimer;
  final List<RoutePoint> _routePts = [];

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
      try {
        final ni = await TraceService.netInfo();
        if (ni.isNotEmpty) _net = ni;
      } catch (_) {}
    } catch (e) {
      _err = _err.isEmpty ? '$e' : '$_err\n$e';
    }
    await _loadAnalytics();
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _saveMeasurement() async {
    if (_pos == null) return;
    try {
      final f = File('${AppPaths.base}/atlas_cells.jsonl');
      List<String> lines = [];
      if (await f.exists()) {
        lines = (await f.readAsString())
            .split('\n')
            .where((l) => l.isNotEmpty)
            .toList();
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

  // ---- Analitica: estadisticas por celda + centroides de torre ----
  Future<void> _maybeWeeklyReport() async {
    if (_cells.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final last = prefs.getInt('lastWeeklyReport') ?? 0;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - last < 7 * 24 * 3600 * 1000) return;
      final myIp = await TraceService.myIp();
      final f = await atlasReportPdf(myIp: myIp);
      await prefs.setInt('lastWeeklyReport', now);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Informe semanal generado: ${f.path.split('/').last}')),
        );
      }
    } catch (_) {}
  }

  Future<void> _loadCoverage() async {
    try {
      final f = File('${AppPaths.base}/coverage.jsonl');
      if (!await f.exists()) return;
      final lines = await f.readAsLines();
      final start = lines.length > 8000 ? lines.length - 8000 : 0;
      _coverage = lines
          .sublist(start)
          .where((l) => l.trim().isNotEmpty)
          .map((l) => (jsonDecode(l) as Map).cast<String, dynamic>())
          .toList();
      if (mounted) setState(() {});
    } catch (_) {}
  }

  Future<void> _loadAnalytics() async {
    _maybeWeeklyReport();
    _loadCoverage();
    _stats.clear();
    _handovers = 0;
    try {
      final f = File('${AppPaths.base}/atlas_cells.jsonl');
      if (!await f.exists()) return;
      final lines =
          (await f.readAsString()).split('\n').where((l) => l.isNotEmpty);
      final byKey = <String, _CellStat>{};
      final sums = <String, double>{}; // wlat, wlon, wsum
      String? prevKey;
      for (final line in lines) {
        final m = jsonDecode(line);
        final lat = (m['lat'] as num?)?.toDouble() ?? 0;
        final lon = (m['lon'] as num?)?.toDouble() ?? 0;
        dynamic serving;
        for (final c in (m['cells'] as List? ?? const [])) {
          if (c['registered'] == true) {
            serving = c;
            break;
          }
        }
        if (serving == null) continue;
        final id = serving['ci'] ?? serving['nci'] ?? serving['cid'];
        if (id == null) continue;
        final key = '${serving['type']}-$id';
        final dbm = (serving['dbm'] as num?)?.toInt() ?? -120;
        final st = byKey.putIfAbsent(key, () {
          final s = _CellStat();
          s.key = key;
          s.label =
              '${serving['type']} · CI $id · ${_band(serving)}';
          s.minDbm = 0;
          return s;
        });
        st.count++;
        st.rawId = id as int;
        st.sumDbm += dbm;
        if (dbm < st.minDbm || st.count == 1) st.minDbm = dbm;
        if (dbm > st.maxDbm) st.maxDbm = dbm;
        if ((m['ts'] as int? ?? 0) > st.lastTs) {
          st.lastTs = m['ts'];
        }
        if (lat != 0 || lon != 0) {
          final w = (dbm + 130.0).clamp(1.0, 60.0);
          sums['$key.wlat'] = (sums['$key.wlat'] ?? 0) + w * lat;
          sums['$key.wlon'] = (sums['$key.wlon'] ?? 0) + w * lon;
          sums['$key.wsum'] = (sums['$key.wsum'] ?? 0) + w;
        }
        if (prevKey != null && prevKey != key) _handovers++;
        prevKey = key;
      }
      for (final st in byKey.values) {
        final wsum = sums['${st.key}.wsum'] ?? 0;
        if (wsum > 0) {
          st.lat = sums['${st.key}.wlat']! / wsum;
          st.lon = sums['${st.key}.wlon']! / wsum;
          // radio: distancia maxima al centroide (muestras)
          double maxR = 0;
          for (final line in lines) {
            final m = jsonDecode(line);
            final lat = (m['lat'] as num?)?.toDouble() ?? 0;
            final lon = (m['lon'] as num?)?.toDouble() ?? 0;
            if (lat == 0 && lon == 0) continue;
            dynamic serving;
            for (final c in (m['cells'] as List? ?? const [])) {
              if (c['registered'] == true) {
                serving = c;
                break;
              }
            }
            if (serving == null) continue;
            final id = serving['ci'] ?? serving['nci'] ?? serving['cid'];
            if (id == null) continue;
            if ('${serving['type']}-$id' != st.key) continue;
            final d = _distM(st.lat, st.lon, lat, lon);
            if (d > maxR) maxR = d;
          }
          st.radius = maxR;
        }
        _stats.add(st);
      }
      _stats.sort((a, b) => b.count.compareTo(a.count));
    } catch (_) {}
  }

  static double _distM(double lat1, double lon1, double lat2, double lon2) {
    final dx = (lat2 - lat1) * 111320.0;
    final dy = (lon2 - lon1) * 111320.0 * cos(lat1 * pi / 180.0);
    return sqrt(dx * dx + dy * dy);
  }

  static String _band(dynamic c) {
    final t = c['type']?.toString() ?? '';
    final e = c['earfcn'] ?? c['nrarfcn'] ?? c['arfcn'] ?? c['uarfcn'];
    if (e == null) return '';
    final n = e as int;
    if (t == 'LTE') {
      if (n >= 0 && n <= 599) return 'B1 (2100)';
      if (n >= 1200 && n <= 1949) return 'B3 (1800)';
      if (n >= 2750 && n <= 3449) return 'B7 (2600)';
      if (n >= 3450 && n <= 3799) return 'B8 (900)';
      if (n >= 6150 && n <= 6449) return 'B20 (800)';
      if (n >= 8040 && n <= 8689) return 'B28 (700)';
      if (n >= 13100 && n <= 13199) return 'B38 (2600)';
      if (n >= 36200 && n <= 36349) return 'B41 (2500)';
      return 'EARFCN $n';
    }
    if (t == 'NR') {
      if (n >= 620000 && n <= 680000) return 'n78 (3500)';
      if (n >= 121100 && n <= 123400) return 'n28 (700)';
      return 'NR-ARFCN $n';
    }
    if (t == 'WCDMA') {
      if (n >= 10562 && n <= 10838) return 'U B1 (2100)';
      if (n >= 2937 && n <= 3088) return 'U B8 (900)';
      return 'UARFCN $n';
    }
    return '';
  }

  Color _sigColor(int dbm) {
    if (dbm >= -70) return Colors.green;
    if (dbm >= -90) return Colors.lightGreen;
    if (dbm >= -105) return Colors.amber;
    return Colors.redAccent;
  }

  dynamic get _serving {
    for (final c in _cells) {
      if (c['registered'] == true) return c;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final serving = _serving;
    final others =
        _cells.where((c) => c['registered'] != true).toList();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Antenas'),
        actions: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: SegmentedButton<int>(
              segments: const [
                ButtonSegment(value: 0, label: Text('Ahora')),
                ButtonSegment(value: 1, label: Text('Analítica')),
              ],
              selected: {_view},
              onSelectionChanged: (s) =>
                  setState(() => _view = s.first),
            ),
          ),
          TextButton(
            onPressed: _recording
                ? null
                : () => setState(() => _recInterval = _recInterval == 1
                    ? 2
                    : _recInterval == 2
                        ? 5
                        : _recInterval == 5
                            ? 10
                            : 1),
            child: Text('cada ${_recInterval}s',
                style: const TextStyle(fontSize: 12, color: Colors.white70)),
          ),
          IconButton(
            tooltip: _recording ? 'Parar y exportar ruta' : 'Grabar ruta (GPS+celda)',
            icon: Icon(_recording ? Icons.stop : Icons.fiber_manual_record,
                color: _recording ? Colors.red : null),
            onPressed: () => unawaited(_toggleRecording()),
          ),
          IconButton(
            tooltip: 'Capturar y compartir mapa',
            icon: const Icon(Icons.ios_share),
            onPressed: () => unawaited(_captureMap()),
          ),
          IconButton(
            tooltip: 'Informe de cobertura (acumulado)',
            icon: const Icon(Icons.picture_as_pdf),
            onPressed: () => unawaited(_coverageReport()),
          ),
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
      body: _view == 0 ? _ahoraView(serving, others) : _analyticsView(),
    );
  }

  Widget _ahoraView(dynamic serving, List<dynamic> others) {
    return Column(
      children: [
        if (_err.isNotEmpty)
          Padding(
            padding: const EdgeInsets.all(8),
            child:
                Text(_err, style: const TextStyle(color: Colors.redAccent)),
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
                    style:
                        const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 6),
                  Text(
                      'MCC/MNC: ${serving['mcc']}/${serving['mnc']} · TAC: ${serving['tac']} · CI: ${serving['ci'] ?? serving['nci'] ?? serving['cid']}'),
                  Text(
                      'EARFCN: ${serving['earfcn'] ?? serving['nrarfcn'] ?? serving['arfcn'] ?? serving['uarfcn']} · PCI/PSC: ${serving['pci'] ?? serving['psc'] ?? '-'}'),
                  if (serving['rsrp'] != null)
                    Text(
                        "RSRP ${serving['rsrp']} · RSRQ ${serving['rsrq']} · SINR ${serving['rssnr'] ?? serving['sinr']} · CQI ${serving['cqi'] ?? '-'} dB"),
                  if ((serving['ta'] as int?) != null && (serving['ta'] as int) > 0 && (serving['ta'] as int) < 5000)
                    Text(
                        "Distancia estimada (TA): ~${((serving['ta'] as int) * 78)} m de la antena"),
                  if (_net.isNotEmpty)
                    Text(
                        "Red: ${_net['opName']} (${_net['opCode']}) · ${_netTypeName(_net['netType'])} · roaming: ${_net["roaming"]}"),
                  if (_net.isNotEmpty && (_net['ips'] as List? ?? const []).isNotEmpty)
                    Text(
                        "IP: ${(_net['ips'] as List).first} · gw: ${(_net['gateway'] as List? ?? const []).isNotEmpty ? (_net['gateway'] as List).first : '-'} · DNS: ${(_net['dns'] as List? ?? const []).join(', ')}"),
                  const SizedBox(height: 6),
                  Row(children: [
                    Expanded(
                      child: LinearProgressIndicator(
                        value: (((serving['dbm'] as int?) ?? -120) +
                                120) /
                            70,
                        color:
                            _sigColor(serving['dbm'] as int? ?? -120),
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
        Expanded(
          child: others.isEmpty
              ? const Center(
                  child: Text('Sin vecinas visibles ahora mismo'))
              : ListView.builder(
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
                          'EARFCN/UARFCN ${c['earfcn'] ?? c['nrarfcn'] ?? c['arfcn'] ?? c['uarfcn']} · PCI ${c['pci'] ?? c['psc'] ?? '-'} · TAC ${c['tac'] ?? '-'}'),
                    );
                  },
                ),
        ),
        RepaintBoundary(key: _mapKeyNow, child: _mapBox()),
      ],
    );
  }

  Widget _analyticsView() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: Row(children: [
            Expanded(
              child: Text(
                '${_stats.length} celdas · $_handovers handovers',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
            const Text('torres estimadas por señal acumulada',
                style: TextStyle(fontSize: 10)),
          ]),
        ),
        Expanded(
          child: _stats.isEmpty
              ? const Center(
                  child: Text(
                      'Sin mediciones aún: pasea con Antenas abierta'))
              : ListView.builder(
                  itemCount: _stats.length,
                  itemBuilder: (_, i) {
                    final st = _stats[i];
                    final avg =
                        (st.sumDbm / max(1, st.count)).round();
                    return ListTile(
                      dense: true,
                      leading: Icon(Icons.cell_tower,
                          size: 18, color: _sigColor(avg)),
                      title: Text(st.label,
                          overflow: TextOverflow.ellipsis),
                      subtitle: Text(
                          '${st.count} muestras · media $avg · min ${st.minDbm} · max ${st.maxDbm} dBm'),
                      onTap: () => _cellDetail(st),
                      trailing: Text(
                        st.radius > 0
                            ? '±${st.radius.round()}m'
                            : 'sin GPS',
                        style: const TextStyle(fontSize: 11),
                      ),
                    );
                  },
                ),
        ),
        _mapBox(),
      ],
    );
  }

  Future<void> _toggleRecording() async {
    if (_recording) {
      await _stopRecording();
    } else {
      await _startRecording();
    }
  }

  Future<void> _startRecording() async {
    var p = await Geolocator.checkPermission();
    if (p == LocationPermission.denied) {
      p = await Geolocator.requestPermission();
    }
    if (p == LocationPermission.denied ||
        p == LocationPermission.deniedForever) {
      setState(() => _err = 'Sin permiso de ubicacion');
      return;
    }
    setState(() {
      _recording = true;
      unawaited(WakelockPlus.enable());
      _routePts.clear();
      _err = '';
    });
    _recTimer =
        Timer.periodic(Duration(seconds: _recInterval), (_) {
          if (_recBusy) return;
          _recBusy = true;
          _recTick().whenComplete(() => _recBusy = false);
        });
  }

  Future<void> _recTick() async {
    try {
      final pos = await Geolocator.getCurrentPosition(
          desiredAccuracy: LocationAccuracy.high);
      final cells = await TraceService.cellAudit();
      dynamic serving;
      for (final c in cells) {
        if (c['registered'] == true) {
          serving = c;
          break;
        }
      }
      if (mounted) setState(() => _cells = cells);
      final key = serving == null
          ? '-'
          : '${serving['type']}-${serving['ci'] ?? serving['nci'] ?? serving['cid']}';
      final dbm = (serving?['dbm'] as num?)?.toInt() ?? -120;
      var pingMs = -1;
      try {
        final pch = MethodChannel('xtr/atlas');
        final ps = await pch
            .invokeMethod<String>('nativeInfo', {'kind': 'ping8'})
            .timeout(const Duration(seconds: 3), onTimeout: () => '-1');
        pingMs = int.tryParse((ps ?? '-1').trim()) ?? -1;
      } catch (_) {}
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (dbm < -115) {
        if (_lowSince == 0) _lowSince = nowMs;
        if (nowMs - _lowSince > 30000 && nowMs - _lastLowWarn > 120000) {
          _lastLowWarn = nowMs;
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                content: Text(
                    'senal muy baja: $dbm dBm - posible celda lejana; modo avion 10 s fuerza el cambio')));
          }
        }
      } else {
        _lowSince = 0;
      }
      _routePts.add(RoutePoint(
          lat: pos.latitude,
          lon: pos.longitude,
          ts: DateTime.now().millisecondsSinceEpoch,
          cellKey: key,
          dbm: dbm,
          pingMs: pingMs));
      if (mounted) setState(() {});
    } catch (_) {}
  }

  Future<void> _stopRecording() async {
    _recTimer?.cancel();
    setState(() => _recording = false);
    unawaited(WakelockPlus.disable());
    if (_routePts.length < 2) {
      setState(() => _err = 'Ruta corta (<2 puntos)');
      return;
    }
    final name = 'ruta_${DateTime.now().millisecondsSinceEpoch}';
    try {
      final dir = Directory('${AppPaths.base}/atlas_routes');
      await dir.create(recursive: true);
      await File('${dir.path}/$name.json').writeAsString(
          jsonEncode(_cleanPoints(_routePts).map((p) => p.toJson()).toList()),
          flush: true);
      try {
        final cov = File('${AppPaths.base}/coverage.jsonl');
        final sink = cov.openWrite(mode: FileMode.append);
        for (final p in _cleanPoints(_routePts)) {
          sink.writeln(jsonEncode(p.toJson()));
        }
        await sink.flush();
        await sink.close();
      } catch (_) {}
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Ruta guardada: ${_routePts.length} puntos'),
          action: SnackBarAction(
            label: 'Informe cobertura',
            onPressed: () => unawaited(_coverageReport()),
          ),
        ));
      }
      final gpxF = File('${dir.path}/$name.gpx');
      await gpxF.writeAsString(buildGpx(name, _cleanPoints(_routePts)), flush: true);
      await Share.shareXFiles([XFile(gpxF.path)], subject: 'Ruta Atlas $name');
    } catch (e) {
      setState(() => _err = 'Guardar ruta: $e');
    }
  }

  Color _covColor(int dbm) {
    if (dbm >= -85) return Colors.green;
    if (dbm >= -100) return Colors.amber;
    return Colors.red;
  }

  Future<void> _captureMap() async {
    try {
      final boundary = _mapKeyNow.currentContext?.findRenderObject()
          as RenderRepaintBoundary?;
      if (boundary == null) {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('Mapa no disponible')));
        }
        return;
      }
      final img = await boundary.toImage(pixelRatio: 2.5);
      final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
      if (bytes == null) return;
      final dir = await getTemporaryDirectory();
      final f = File(
          '${dir.path}/termxtr_mapa_${DateTime.now().millisecondsSinceEpoch}.png');
      await f.writeAsBytes(bytes.buffer.asUint8List(), flush: true);
      await shareReport(f);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Error captura: $e')));
      }
    }
  }

  List<RoutePoint> _cleanPoints(List<RoutePoint> inPts) {
    final out = <RoutePoint>[];
    RoutePoint? last;
    for (final p in inPts) {
      if (last != null) {
        final d = _distM(last.lat, last.lon, p.lat, p.lon);
        final dt = p.ts - last.ts;
        if (d < 3 && dt < 2000) continue;
        if (dt > 0 && dt < 30000 && d / (dt / 1000) * 3.6 > 250) continue;
      }
      out.add(p);
      last = p;
    }
    return out;
  }

  Future<void> _coverageReport() async {
    try {
      final f = File('${AppPaths.base}/coverage.jsonl');
      final lines = await f.readAsLines();
      final start = lines.length > 20000 ? lines.length - 20000 : 0;
      final maps = lines
          .sublist(start)
          .where((l) => l.trim().isNotEmpty)
          .map((l) => (jsonDecode(l) as Map).cast<String, dynamic>())
          .toList();
      if (maps.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('sin datos de cobertura todavia')));
        }
        return;
      }
      Uint8List? png;
      try {
        final boundary = _mapKeyNow.currentContext?.findRenderObject()
            as RenderRepaintBoundary?;
        if (boundary != null) {
          final img = await boundary.toImage(pixelRatio: 2.0);
          final bd = await img.toByteData(format: ui.ImageByteFormat.png);
          if (bd != null) png = bd.buffer.asUint8List();
        }
      } catch (_) {}
      final pdf = await coverageReportPdf(
          pts: maps, deviceInfo: 'Android / TermXTR', mapPng: png);
      await shareReport(pdf);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Error informe: $e')));
      }
    }
  }

  void _cellDetail(_CellStat st) {
    final isLte = st.label.startsWith('LTE');
    final enb = isLte && st.rawId > 0 ? (st.rawId >> 8) : 0;
    final sector = isLte && st.rawId > 0 ? (st.rawId & 0xff) : 0;
    final avg = (st.sumDbm / (st.count < 1 ? 1 : st.count)).round();
    showModalBottomSheet(
      context: context,
      builder: (_) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(st.label,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 8),
          Text('Muestras: ${st.count} · media $avg dBm (min ${st.minDbm} · max ${st.maxDbm})'),
          if (enb > 0)
            Text('eNB: $enb · sector: $sector (derivado de CI ${st.rawId})'),
          Text(st.radius > 0
              ? 'Estimada en ${st.lat.toStringAsFixed(5)}, ${st.lon.toStringAsFixed(5)} (±${st.radius.round()} m)'
              : 'Acumula muestras con GPS (pasea con Antenas) para estimar su posicion'),
          Text('Ultima vez vista: ${DateTime.fromMillisecondsSinceEpoch(st.lastTs).toLocal()}'),
          if (st.radius > 0)
            TextButton.icon(
              onPressed: () {
                Navigator.pop(context);
                setState(() => _pinned = _pinned == st ? null : st);
                if (_pinned != null) {
                  _mapCtrl.move(LatLng(st.lat, st.lon), 17);
                }
              },
              icon: const Icon(Icons.location_pin, color: Colors.tealAccent),
              label: Text(
                _pinned == st ? 'Quitar chincheta' : 'Ver en mapa (chincheta + distancia)',
                style: const TextStyle(color: Colors.tealAccent),
              ),
            ),
          const SizedBox(height: 6),
          const Text(
              'El modelo de antena no lo expone la red: lo identificable es eNB/sector/banda/PCI y su posicion estimada por tus propias mediciones.',
              style: TextStyle(fontSize: 11)),
        ]),
      ),
    );
  }

  static const _netTypes = {
    0: 'UNKNOWN', 1: 'GPRS', 2: 'EDGE', 3: 'UMTS', 8: 'HSDPA', 10: 'HSPA',
    13: 'LTE', 19: 'LTE_CA', 20: 'NR (5G)', 9: 'HSUPA'
  };

  static String _netTypeName(dynamic t) =>
      _netTypes[t] ?? 'tipo $t';

  Widget _mapBox() {
    if (_pos == null && _stats.every((s) => s.radius == 0)) {
      return const SizedBox(
          height: 200,
          child: Center(child: Text('Sin posición GPS aún')));
    }
    final center = _pos != null
        ? LatLng(_pos!.latitude, _pos!.longitude)
        : LatLng(_stats.first.lat, _stats.first.lon);
    final towers = _stats
        .where((s) => s.radius > 0)
        .map((s) => LatLng(s.lat, s.lon))
        .toList();
    final all = [center, ...towers];
    return SizedBox(
      height: 230,
      child: FlutterMap(
        options: MapOptions(
          initialCenter: center,
          initialZoom: towers.isEmpty ? 15 : 13,
        ),
        mapController: _mapCtrl,
        children: [
          TileLayer(
            urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
            userAgentPackageName: 'com.example.linux_container',
          ),
          if (_routePts.length >= 2)
            PolylineLayer(polylines: [
              for (var i = 1; i < _routePts.length; i++)
                Polyline(
                  points: [
                    LatLng(_routePts[i - 1].lat, _routePts[i - 1].lon),
                    LatLng(_routePts[i].lat, _routePts[i].lon)
                  ],
                  strokeWidth: 5,
                  color: _sigColor(_routePts[i].dbm),
                ),
            ]),
          if (_pinned != null && _pos != null)
            PolylineLayer(polylines: [
              Polyline(
                points: [
                  LatLng(_pos!.latitude, _pos!.longitude),
                  LatLng(_pinned!.lat, _pinned!.lon),
                ],
                strokeWidth: 3,
                color: Colors.tealAccent,
              ),
            ]),
          if (_coverage.isNotEmpty)
            CircleLayer<Object>(
              circles: [
                for (final c in _coverage)
                  CircleMarker(
                    point: LatLng((c['lat'] as num).toDouble(), (c['lon'] as num).toDouble()),
                    radius: 15,
                    useRadiusInMeter: true,
                    color: _covColor((c['dbm'] as num?)?.toInt() ?? -120)
                        .withOpacity(0.45),
                    borderColor: Colors.transparent,
                  ),
              ],
            ),
          CircleLayer(
            circles: [
              for (final s in _stats)
                if (s.radius > 0)
                  CircleMarker(
                    point: LatLng(s.lat, s.lon),
                    radius: (s.radius * 1.2 / 14).clamp(20.0, 120.0),
                    color: Colors.red.withValues(alpha: 0.06),
                    borderColor: Colors.red.withValues(alpha: 0.4),
                    borderStrokeWidth: 1.5,
                  ),
            ],
          ),
          MarkerLayer(markers: [
            if (_pinned != null)
              Marker(
                point: LatLng(_pinned!.lat, _pinned!.lon),
                width: 44,
                height: 44,
                child: const Icon(Icons.location_pin,
                    color: Colors.tealAccent, size: 40),
              ),
            if (_pinned != null && _pos != null)
              Marker(
                point: LatLng(
                  (_pos!.latitude + _pinned!.lat) / 2,
                  (_pos!.longitude + _pinned!.lon) / 2,
                ),
                width: 170,
                height: 30,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.black87,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.tealAccent),
                  ),
                  child: Text(
                    'a ${_distM(_pos!.latitude, _pos!.longitude, _pinned!.lat, _pinned!.lon).round()} m de tu posicion',
                    style: const TextStyle(
                        color: Colors.tealAccent,
                        fontSize: 11,
                        fontFamily: 'monospace'),
                  ),
                ),
              ),
            if (_pos != null)
              Marker(
                point: center,
                width: 30,
                height: 30,
                child: const Icon(Icons.my_location,
                    color: Colors.blueAccent, size: 26),
              ),
            for (final t in towers)
              Marker(
                point: t,
                width: 30,
                height: 30,
                child:
                    const Icon(Icons.cell_tower, color: Colors.red, size: 24),
              ),
          ]),
          const SimpleAttributionWidget(
              source: Text('© OpenStreetMap')),
        ],
      ),
    );
  }
}
