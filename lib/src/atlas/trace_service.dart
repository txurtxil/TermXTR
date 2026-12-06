// lib/src/atlas/trace_service.dart
// v2.45.0 Atlas - traceroute por VpnService local (sin root, sin
// servidores) + geolocalizacion por batch sin clave (ip-api.com) con
// cache local. Los saltos privados se marcan LAN y no se consultan.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../storage/app_paths.dart';
import 'trace_models.dart';

class TraceService {
  static const _ch = MethodChannel('xtr/atlas');

  // Consentimiento del dialogo VPN (el sistema lo recuerda tras aceptar).
  static Future<bool> ensureVpnConsent() async {
    try {
      final ok = await _ch.invokeMethod<bool>('prepareVpn');
      return ok ?? false;
    } on PlatformException {
      return false;
    }
  }

  // Red del dispositivo: IPs, gateway, DNS, operador, tipo.
  static Future<Map<String, dynamic>> netInfo() async {
    try {
      final raw = await _ch.invokeMethod<String>('netInfo');
      if (raw == null) return {};
      final d = jsonDecode(raw);
      if (d is Map && d.containsKey('error')) return {};
      return Map<String, dynamic>.from(d as Map);
    } catch (_) {
      return {};
    }
  }

  // Barrido de la LAN local: equipos vivos + PTR + puertos.
  static Future<List<Map<String, dynamic>>> scanLan(String base) async {
    final raw = await _ch.invokeMethod<String>('scanLan', {'base': base});
    if (raw == null || raw == '[]') return [];
    final list = jsonDecode(raw) as List;
    return list.map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  // Linux ARM embebido (busybox): ejecuta comando, devuelve stdout.
  static Future<String> toolboxRun(String cmd) async {
    try {
      return await _ch.invokeMethod<String>('toolbox', {'cmd': cmd}) ??
          '(sin salida)';
    } catch (e) {
      return 'ERR: $e';
    }
  }

  // Historial de barridos LAN (atlas_sweeps.json, tope 50).
  static File get _sweepsFile => File('${AppPaths.base}/atlas_sweeps.json');

  static Future<void> appendSweep(String base, List devices) async {
    try {
      List<dynamic> all = [];
      if (await _sweepsFile.exists()) {
        all = jsonDecode(await _sweepsFile.readAsString()) as List;
      }
      all.insert(0, {
        'ts': DateTime.now().millisecondsSinceEpoch,
        'base': base,
        'devices': devices,
      });
      await _sweepsFile.writeAsString(
          jsonEncode(all.take(50).toList()), flush: true);
    } catch (_) {}
  }

  // Inspecciones por IP (atlas_inspections.json).
  static File get _insFile =>
      File('${AppPaths.base}/atlas_inspections.json');

  static Future<void> upsertInspection(String ip, List ports) async {
    try {
      Map<String, dynamic> all = {};
      if (await _insFile.exists()) {
        all = Map<String, dynamic>.from(
            jsonDecode(await _insFile.readAsString()));
      }
      all[ip] = {'ts': DateTime.now().millisecondsSinceEpoch, 'ports': ports};
      await _insFile.writeAsString(jsonEncode(all), flush: true);
    } catch (_) {}
  }

  // Auditoria celular (servidora + vecinas).
  static Future<List<dynamic>> cellAudit() async {
    final raw = await _ch.invokeMethod<String>('cellAudit');
    if (raw == null) return [];
    final d = jsonDecode(raw);
    if (d is Map && d.containsKey('error')) throw StateError(d['error']);
    return d as List;
  }

  // Inventario LAN para deteccion de equipos nuevos.
  static File get _invFile => File('${AppPaths.base}/atlas_lan_inventory.json');

  static Future<Map<String, int>> loadInventory() async {
    try {
      if (!await _invFile.exists()) return {};
      return Map<String, int>.from(
          jsonDecode(await _invFile.readAsString()));
    } catch (_) {
      return {};
    }
  }

  static Future<void> saveInventory(Map<String, int> inv) async {
    try {
      await _invFile.writeAsString(jsonEncode(inv), flush: true);
    } catch (_) {}
  }

  // IP local del telefono en la red actual.
  static Future<String> myIp() async {
    try {
      return await _ch.invokeMethod<String>('myIp') ?? '';
    } catch (_) {
      return '';
    }
  }

  // Ficha técnica: puertos abiertos + banners (solo lectura).
  static Future<List<Map<String, dynamic>>> inspect(String ip) async {
    final raw = await _ch.invokeMethod<String>('inspectHop', {'ip': ip});
    if (raw == null || raw == '[]') return [];
    final list = jsonDecode(raw) as List;
    return list.map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  // Diagnóstico: últimas líneas del log en anillo nativo.
  static Future<String> getLog() async {
    try {
      return await _ch.invokeMethod<String>('getLog') ?? '(log vacío)';
    } catch (e) {
      return '(sin log: $e)';
    }
  }

  static Future<List<TraceHop>> trace(String target,
      {int maxHops = 24, int timeoutMs = 2000}) async {
    final res = await _ch.invokeMethod<String>('traceRoute',
        {'target': target, 'maxHops': maxHops, 'timeoutMs': timeoutMs});
    if (res == null) throw StateError('Sin respuesta del canal nativo');
    if (res.startsWith('ERROR: ')) throw StateError(res.substring(7));
    final list = jsonDecode(res) as List;
    return list.map((e) {
      final m = Map<String, dynamic>.from(e as Map);
      return TraceHop(
        hop: (m['hop'] ?? 0) as int,
        ip: m['ip'] as String?,
        ms: (m['ms'] as num?)?.toInt(),
        ptr: m['ptr'] as String?,
      );
    }).toList();
  }

  static bool _isPrivate(String ip) {
    if (ip.startsWith('10.') ||
        ip.startsWith('192.168.') ||
        ip.startsWith('169.254.') ||
        ip.startsWith('100.')) {
      return true; // 100.0.0.0/10 = CGNAT
    }
    final parts = ip.split('.');
    if (parts.length == 4 && parts[0] == '172') {
      final s = int.tryParse(parts[1]) ?? 0;
      if (s >= 16 && s <= 31) return true;
    }
    return false;
  }

  static Future<void> geocode(List<TraceHop> hops) async {
    for (final h in hops) {
      if (h.ip != null && _isPrivate(h.ip!)) h.isLan = true;
    }
    final toQuery = hops
        .where((h) => h.ip != null && !h.isLan)
        .map((h) => h.ip!)
        .toSet()
        .toList();
    if (toQuery.isEmpty) return;
    Map<String, dynamic> cache = {};
    try {
      final f = File('${AppPaths.base}/atlas_geo_cache.json');
      if (await f.exists()) {
        cache = Map<String, dynamic>.from(jsonDecode(await f.readAsString()));
      }
    } catch (_) {}
    final missing = toQuery.where((ip) => cache[ip] == null).toList();
    if (missing.isNotEmpty) {
      try {
        final res = await http.post(
          Uri.parse('http://ip-api.com/batch'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode(missing
              .map((q) => {
                    'query': q,
                    'fields': 'status,country,city,lat,lon,isp,as,query',
                  })
              .toList()),
        ).timeout(const Duration(seconds: 15));
        if (res.statusCode == 200) {
          final list = jsonDecode(res.body) as List;
          for (final e in list) {
            if (e is Map && e['status'] == 'success') {
              cache[(e['query'] ?? '').toString()] = e;
            }
          }
          try {
            await File('${AppPaths.base}/atlas_geo_cache.json')
                .writeAsString(jsonEncode(cache), flush: true);
          } catch (_) {}
        }
      } catch (_) {}
    }
    for (final h in hops) {
      if (h.ip == null || h.isLan) continue;
      final g = cache[h.ip!];
      if (g is Map) {
        h.country = (g['country'] ?? '') as String;
        h.city = (g['city'] ?? '') as String;
        h.isp = (g['isp'] ?? '') as String;
        h.as = (g['as'] ?? '') as String;
        h.lat = (g['lat'] as num?)?.toDouble();
        h.lon = (g['lon'] as num?)?.toDouble();
      }
    }
  }

  static File get _histFile => File('${AppPaths.base}/atlas_traces.json');

  static Future<List<Trace>> loadHistory() async {
    try {
      if (!await _histFile.exists()) return [];
      final list = jsonDecode(await _histFile.readAsString()) as List;
      return list.map(Trace.fromJson).whereType<Trace>().toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> saveTrace(Trace t) async {
    try {
      final all = await loadHistory();
      all.insert(0, t);
      final keep = all.take(50).toList();
      await _histFile.writeAsString(
          jsonEncode(keep.map((e) => e.toJson()).toList()),
          flush: true);
    } catch (_) {}
  }
}
