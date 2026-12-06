// lib/src/atlas/atlas_names.dart
// v2.48.0 Atlas - nombres para los saltos: alias del usuario, hosts
// conocidos de TermXTR, router/gateway, operadores por ASN y ciudad.
// Prioridad: alias usuario > hosts DB > router > ASN/ISP > PTR > ciudad.

import 'dart:convert';
import 'dart:io';

import '../ssh/ssh_host.dart';
import '../ssh/ssh_hosts_service.dart';
import '../storage/app_paths.dart';
import 'trace_models.dart';

class AtlasNames {
  static Map<String, String> _aliases = {};
  static List<SshHost> _hosts = [];
  static bool _loaded = false;

  static File get _aliasFile => File('${AppPaths.base}/atlas_aliases.json');

  static Future<void> _ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      if (await _aliasFile.exists()) {
        _aliases = Map<String, String>.from(
            jsonDecode(await _aliasFile.readAsString()));
      }
    } catch (_) {}
    try {
      await SshHostsService.instance.loadFrom(AppPaths.base);
      _hosts = List.of(SshHostsService.instance.hosts);
    } catch (_) {}
  }

  static Future<void> setAlias(String ip, String? name) async {
    await _ensureLoaded();
    if (name == null || name.isEmpty) {
      _aliases.remove(ip);
    } else {
      _aliases[ip] = name;
    }
    try {
      await _aliasFile.writeAsString(jsonEncode(_aliases), flush: true);
    } catch (_) {}
  }

  // Nombres cortos por patrones conocidos del ISP/AS (ip-api 'as'/'isp'/ptr).
  static final _patterns = <RegExp, String>{
    RegExp(r'telefonica|movistar', caseSensitive: false): 'Movistar',
    RegExp(r'vodafone', caseSensitive: false): 'Vodafone',
    RegExp(r'orange|openserv|openinternet', caseSensitive: false): 'Orange',
    RegExp(r'masmovil|xtratelecom|yoigo|pepephone', caseSensitive: false): 'MásMóvil',
    RegExp(r'jazztel', caseSensitive: false): 'Jazztel',
    RegExp(r'cloudflare', caseSensitive: false): 'Cloudflare',
    RegExp(r'google', caseSensitive: false): 'Google',
    RegExp(r'amazon|aws', caseSensitive: false): 'AWS',
    RegExp(r'microsoft|azure', caseSensitive: false): 'Microsoft',
    RegExp(r'meta|facebook', caseSensitive: false): 'Meta',
    RegExp(r'comcast|xfinity', caseSensitive: false): 'Xfinity',
    RegExp(r'cogent', caseSensitive: false): 'Cogent',
    RegExp(r'telia|arelion', caseSensitive: false): 'Arelion',
    RegExp(r'hurricane', caseSensitive: false): 'HE.net',
    RegExp(r'retn', caseSensitive: false): 'RETN',
    RegExp(r'level3|lumen', caseSensitive: false): 'Lumen',
    RegExp(r'deutsche.?telekom', caseSensitive: false): 'DTAG',
    RegExp(r'liberty.?global', caseSensitive: false): 'Liberty Global',
    RegExp(r'telxius', caseSensitive: false): 'Telxius',
  };

  static String _shortFrom(String? s) {
    if (s == null || s.isEmpty) return '';
    for (final e in _patterns.entries) {
      if (e.key.hasMatch(s)) return e.value;
    }
    return '';
  }

  // Etiqueta principal de un salto.
  static Future<String> label(TraceHop h,
      {int hopIndex = -1, bool isFirst = false}) async {
    await _ensureLoaded();
    final ip = h.ip;
    if (ip != null) {
      final a = _aliases[ip];
      if (a != null && a.isNotEmpty) return a;
      for (final host in _hosts) {
        if (host.hostname == ip) return host.name;
      }
    }
    if (isFirst) return 'Router (gateway)';
    if (ip == null) return 'sin respuesta';
    // ASN/ISP de ip-api
    var s = _shortFrom(h.as);
    if (s.isNotEmpty) return s;
    s = _shortFrom(h.isp);
    if (s.isNotEmpty) return s;
    // PTR
    s = _shortFrom(h.ptr);
    if (s.isNotEmpty) return s;
    if (h.isLan) return 'LAN / CGNAT';
    if (h.city != null && h.city!.isNotEmpty) return h.city!;
    return ip;
  }

  static Future<Map<String, String>> resolveAll(List<TraceHop> hops) async {
    final out = <String, String>{};
    for (var i = 0; i < hops.length; i++) {
      final h = hops[i];
      if (h.ip != null) {
        out[h.ip!] = await label(h, hopIndex: i, isFirst: i == 0);
      }
    }
    return out;
  }

  // Resumen estilo AS path: operadores en orden, sin repeticiones.
  static Future<String> asPath(List<TraceHop> hops,
      Map<String, String> names) async {
    await _ensureLoaded();
    final seen = <String>[];
    for (var i = 0; i < hops.length; i++) {
      final h = hops[i];
      var n = h.ip != null ? (names[h.ip] ?? '') : '';
      if (n.isEmpty) n = await label(h, hopIndex: i, isFirst: i == 0);
      if (n == 'sin respuesta' || n.isEmpty) continue;
      if (seen.isEmpty || seen.last != n) seen.add(n);
    }
    return seen.join(' → ');
  }
}
