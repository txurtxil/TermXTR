// lib/src/atlas/report.dart
// v2.57.0 Atlas - informe PDF del estado de red: WAN (ultima traza),
// LAN (ultimo barrido), antenas (stats), inspector (ultimas
// inspecciones). Guarda en filesDir y comparte con share_plus.

import 'dart:convert';
import 'dart:io';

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
