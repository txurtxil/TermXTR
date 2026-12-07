// lib/src/atlas/report.dart
// v2.57.0 Atlas - informe PDF del estado de red: WAN (ultima traza),
// LAN (ultimo barrido), antenas (stats), inspector (ultimas
// inspecciones). Guarda en filesDir y comparte con share_plus.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';

import '../storage/app_paths.dart';
import 'trace_models.dart';

Future<File> atlasReportPdf({required String myIp}) async {
  final doc = pw.Document();
  final now = DateTime.now();

  // ---- datos ----
  List<dynamic> lastTrace = [];
  String lastTarget = '';
  try {
    final f = File('${AppPaths.base}/atlas_traces.json');
    if (await f.exists()) {
      final all = jsonDecode(await f.readAsString()) as List;
      if (all.isNotEmpty) {
        lastTarget = (all.first['target'] ?? '') as String;
        lastTrace = (all.first['hops'] as List? ?? const []);
      }
    }
  } catch (_) {}

  List<dynamic> lastSweep = [];
  try {
    final f = File('${AppPaths.base}/atlas_sweeps.json');
    if (await f.exists()) {
      final all = jsonDecode(await f.readAsString()) as List;
      if (all.isNotEmpty) lastSweep = (all.first['devices'] as List? ?? const []);
    }
  } catch (_) {}

  Map<String, dynamic> inspections = {};
  try {
    final f = File('${AppPaths.base}/atlas_inspections.json');
    if (await f.exists()) {
      inspections = Map<String, dynamic>.from(jsonDecode(await f.readAsString()));
    }
  } catch (_) {}

  // antenas: agregado ligero del jsonl
  final cellRows = <List<String>>[];
  var handovers = 0;
  try {
    final f = File('${AppPaths.base}/atlas_cells.jsonl');
    if (await f.exists()) {
      final byKey = <String, List<int>>{};
      String? prev;
      for (final line in (await f.readAsString()).split('\n')) {
        if (line.isEmpty) continue;
        final m = jsonDecode(line);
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
        byKey.putIfAbsent(key, () => []).add(dbm);
        if (prev != null && prev != key) handovers++;
        prev = key;
      }
      for (final e in byKey.entries) {
        final ds = e.value;
        final avg = ds.reduce((a, b) => a + b) / ds.length;
        cellRows.add([
          e.key,
          '${ds.length}',
          avg.round().toString(),
          ds.reduce((a, b) => a < b ? a : b).toString(),
          ds.reduce((a, b) => a > b ? a : b).toString(),
        ]);
      }
      cellRows.sort((a, b) => int.parse(b[1]).compareTo(int.parse(a[1])));
    }
  } catch (_) {}

  final hstyle = pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 14);
  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      build: (ctx) => [
        pw.Text('TermXTR Atlas — Informe de red',
            style: pw.TextStyle(fontSize: 20, fontWeight: pw.FontWeight.bold)),
        pw.SizedBox(height: 4),
        pw.Text(
            'Generado: ${now.toLocal()} · Móvil: $myIp · TermXTR 2.57.0'),
        pw.SizedBox(height: 12),
        pw.Text('Ruta WAN (última traza: $lastTarget)', style: hstyle),
        pw.SizedBox(height: 4),
        if (lastTrace.isEmpty)
          pw.Text('Sin trazas aún.')
        else
          pw.TableHelper.fromTextArray(
            headers: ['Salto', 'IP', 'ms'],
            data: [
              for (final h in lastTrace)
                [
                  '${h['hop']}',
                  (h['ip'] ?? '*').toString(),
                  (h['ms'] ?? '-').toString(),
                ]
            ],
          ),
        pw.SizedBox(height: 12),
        pw.Text('LAN (último barrido)', style: hstyle),
        pw.SizedBox(height: 4),
        if (lastSweep.isEmpty)
          pw.Text('Sin barridos aún.')
        else
          pw.TableHelper.fromTextArray(
            headers: ['IP', 'Nombre', 'Vendor', 'Puertos'],
            data: [
              for (final d in lastSweep)
                [
                  d['ip'].toString(),
                  (d['ptr'] ?? '').toString(),
                  (d['vendor'] ?? '').toString(),
                  (d['ports'] as List? ?? const []).join(', '),
                ]
            ],
          ),
        pw.SizedBox(height: 12),
        pw.Text('Antenas (celdas observadas)', style: hstyle),
        pw.SizedBox(height: 4),
        if (cellRows.isEmpty)
          pw.Text('Sin mediciones aún.')
        else ...[
          pw.TableHelper.fromTextArray(
            headers: ['Celda', 'Muestras', 'Media', 'Min', 'Max (dBm)'],
            data: cellRows.take(12).toList(),
          ),
          pw.Text('Handovers registrados: $handovers'),
        ],
        pw.SizedBox(height: 12),
        pw.Text('Inspector (últimas inspecciones)', style: hstyle),
        pw.SizedBox(height: 4),
        if (inspections.isEmpty)
          pw.Text('Sin inspecciones aún.')
        else
          for (final e in inspections.entries.take(10))
            pw.Text(
                '${e.key}: ${(e.value['ports'] as List? ?? const []).map((p) => p['port']).join(', ')}'),
        pw.SizedBox(height: 16),
        pw.Text(
          'Documento generado por TermXTR Atlas sobre datos medidos en este dispositivo. '
          'Solo lectura; sin acciones sobre terceros.',
          style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey),
        ),
      ],
    ),
  );
  final file = File('${AppPaths.base}/atlas_report.pdf');
  await file.writeAsBytes(await doc.save(), flush: true);
  return file;
}

Future<void> shareReport(File pdf) async {
  await Share.shareXFiles([XFile(pdf.path)],
      subject: 'Informe Atlas TermXTR');
}

// v2.70.0 - informe de una traza concreta (1 pagina, para compartir).
Future<File> tracePdf(Trace t, Map<String, String> names,
    {required String myIp}) async {
  final doc = pw.Document();
  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      build: (ctx) => [
        pw.Text('TermXTR Atlas — Traza WAN',
            style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold)),
        pw.SizedBox(height: 4),
        pw.Text(
            'Destino: ${t.target} — ${t.ts.toLocal()} · Movil: $myIp'),
        pw.SizedBox(height: 10),
        pw.TableHelper.fromTextArray(
          headers: ['Salto', 'Nombre', 'IP', 'PTR', 'ms'],
          data: [
            for (final h in t.hops)
              [
                '${h.hop}',
                h.ip != null ? (names[h.ip] ?? '') : '',
                (h.ip ?? '*').toString(),
                (h.ptr ?? '').toString(),
                (h.ms ?? '-').toString(),
              ]
          ],
        ),
        pw.SizedBox(height: 12),
        pw.Text(
          'Generado por TermXTR Atlas. Solo lectura.',
          style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey),
        ),
      ],
    ),
  );
  final file = File('${AppPaths.base}/atlas_trace.pdf');
  await file.writeAsBytes(await doc.save(), flush: true);
  return file;
}

Future<File> coverageReportPdf({
  required List<Map<String, dynamic>> pts,
  required String deviceInfo,
  Uint8List? mapPng,
}) async {
  double avg(List<int> l) => l.isEmpty ? 0 : l.reduce((a, b) => a + b) / l.length;
  final dbms = pts.map((p) => (p['dbm'] as num).toInt()).toList();
  final pings = pts.map((p) => (p['pingMs'] as num?)?.toInt() ?? -1).toList();
  final ok = pings.where((x) => x >= 0).toList()..sort();

  final zones = <String, List<Map<String, dynamic>>>{};
  for (final p in pts) {
    final k = '${(p['lat'] as num).toDouble().toStringAsFixed(3)},${(p['lon'] as num).toDouble().toStringAsFixed(3)}';
    zones.putIfAbsent(k, () => []).add(p);
  }
  final zoneList = zones.entries.where((e) => e.value.length >= 5).map((e) {
    final z = e.value;
    final d = z.map((p) => (p['dbm'] as num).toInt()).toList();
    final lat = z.map((p) => (p['lat'] as num).toDouble()).reduce((a, b) => a + b) / z.length;
    final lon = z.map((p) => (p['lon'] as num).toDouble()).reduce((a, b) => a + b) / z.length;
    return {'lat': lat, 'lon': lon, 'n': z.length, 'avg': avg(d), 'min': d.reduce((a, b) => a < b ? a : b)};
  }).toList()
    ..sort((a, b) => (a['avg'] as double).compareTo(b['avg'] as double));
  final worst = zoneList.take(6).toList();

  final cells = <String, List<int>>{};
  for (final p in pts) {
    cells.putIfAbsent('${p['cell']}', () => []).add((p['dbm'] as num).toInt());
  }
  final cellRows = cells.entries.map((e) {
    final parts = e.key.split('-');
    final id = parts.length > 1 ? (int.tryParse(parts.last) ?? 0) : 0;
    return [e.key, '${e.value.length}', '${avg(e.value).round()}', '${e.value.reduce((a, b) => a < b ? a : b)}', '${id >> 8}', '${id & 0xff}'];
  }).toList()
    ..sort((a, b) => int.parse(b[1]).compareTo(int.parse(a[1])));

  final doc = pw.Document();
  doc.addPage(pw.MultiPage(pageFormat: PdfPageFormat.a4, build: (ctx) => [
        pw.Header(level: 0, child: pw.Text('Informe de cobertura movil - TermXTR')),
        pw.Text('Fecha: ${DateTime.now().toLocal().toString().substring(0, 16)}'),
        pw.Text('Dispositivo: $deviceInfo'),
        if (mapPng != null)
          pw.Container(
            width: 500,
            child: pw.Image(pw.MemoryImage(mapPng), fit: pw.BoxFit.fitWidth),
          ),
        pw.SizedBox(height: 8),
        pw.SizedBox(height: 8),
        pw.Text('Muestras: ${pts.length} | dBm medio: ${avg(dbms).round()} | min: ${dbms.reduce((a, b) => a < b ? a : b)} dBm'),
        pw.Text('Ping (TCP 8.8.8.8:53): ${ok.length}/${pings.length} ok | medio ${avg(ok).round()} ms | p95 ${ok.isEmpty ? '-' : '${ok[(ok.length * 0.95).floor()]}'} ms | perdidas: ${pings.length - ok.length}'),
        pw.SizedBox(height: 8),
        pw.Text('Zonas con peor cobertura (rejilla ~110 m, WGS84):', style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
        pw.Table.fromTextArray(
          headers: ['Lat', 'Lon', 'Muestras', 'Media dBm', 'Min dBm'],
          data: [for (final z in worst) ['${(z['lat'] as double).toStringAsFixed(5)}', '${(z['lon'] as double).toStringAsFixed(5)}', '${z['n']}', '${(z['avg'] as double).round()}', '${z['min']}']],
        ),
        pw.SizedBox(height: 8),
        pw.Text('Celdas detectadas:', style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
        pw.Table.fromTextArray(headers: ['Celda', 'Muestras', 'Media dBm', 'Min', 'eNB', 'Sector'], data: cellRows),
        pw.SizedBox(height: 8),
        pw.Text('Metodo: muestreo GPS + telefonia cada 5 s en trayecto peatonal; dBm reportado por el modem del dispositivo. Fichero complementario GPX disponible.', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey)),
      ]));
  final f = File('${AppPaths.base}/informe_cobertura_${DateTime.now().millisecondsSinceEpoch}.pdf');
  await f.writeAsBytes(await doc.save(), flush: true);
  return f;
}

Future<File> exportBackupBundle() async {
  final base = Directory(AppPaths.base);
  final files = <String, String>{};
  var total = 0;
  if (await base.exists()) {
    await for (final e in base.list(recursive: true)) {
      if (e is File) {
        final rel = e.path.substring(base.path.length + 1);
        if (rel.startsWith('termxtr_backup_')) continue;
        final len = await e.length();
        if (len > 10 * 1024 * 1024) continue;
        total += len;
        if (total > 40 * 1024 * 1024) break;
        files[rel] = base64Encode(await e.readAsBytes());
      }
    }
  }
  final bundle = jsonEncode({
    'app': 'termxtr',
    'v': 1,
    'ts': DateTime.now().millisecondsSinceEpoch,
    'files': files,
  });
  final f = File('${AppPaths.base}/termxtr_backup_${DateTime.now().millisecondsSinceEpoch}.json');
  await f.writeAsString(bundle, flush: true);
  return f;
}

Future<int> restoreBackupBundle(Uint8List bytes) async {
  final m = (jsonDecode(utf8.decode(bytes)) as Map).cast<String, dynamic>();
  if (m['app'] != 'termxtr' || m['files'] is! Map) {
    throw const FormatException('no es un backup de TermXTR');
  }
  var n = 0;
  for (final e in (m['files'] as Map).entries) {
    final rel = e.key as String;
    if (rel.contains('..')) continue;
    final f = File('${AppPaths.base}/$rel');
    await f.create(recursive: true);
    await f.writeAsBytes(base64Decode(e.value as String), flush: true);
    n++;
  }
  return n;
}
