// lib/src/lan/lan_scanner_service.dart
//
// v2.99.0 — Motor de descubrimiento LAN. Pure Dart (dart:io + multicast_dns):
// sin plugins de red, sin riesgo de firma de API ajena (lección v2.44.0).
//
// - IP local: truco del socket TCP a destino público (no se envía datos).
// - Descubrimiento: barrido /24 con TCP connect-scan sobre puertos comunes,
//   ~40 hosts en paralelo y timeout corto (nada bloqueante en UI; la
//   cancelación se chequea entre tandas).
// - Banners: probe HTTP mínimo (GET / 1.0) solo en puertos web, con tope de
//   bytes y timeout (lección v2.45.2: nada bloqueante sin watchdog).
// - mDNS: PTR/SRV/A sobre servicios típicos (_ssh, _rdp, _vnc, _smb...).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:multicast_dns/multicast_dns.dart';

import 'lan_models.dart';

class LanScannerService {
  static const Map<int, String> portLabels = {
    22: 'SSH', 23: 'Telnet', 53: 'DNS', 80: 'HTTP', 88: 'Kerberos',
    111: 'RPC', 135: 'MSRPC', 139: 'SMB', 443: 'HTTPS', 445: 'SMB',
    548: 'AFP', 873: 'rsync', 1900: 'UPnP', 2049: 'NFS', 3000: 'Dev',
    3389: 'RDP', 5000: 'Dev', 5060: 'SIP', 5900: 'VNC', 5985: 'WinRM',
    7001: 'Admin', 8000: 'HTTP', 8080: 'HTTP', 8443: 'HTTPS', 9000: 'Web',
    9100: 'Impresora',
  };

  static const List<int> _scanPorts = [
    22, 23, 53, 80, 88, 111, 135, 139, 443, 445, 548, 873, 1900, 2049,
    3000, 3389, 5000, 5060, 5900, 5985, 7001, 8000, 8080, 8443, 9000, 9100,
  ];

  static const List<int> _httpProbePorts = [80, 3000, 5000, 7001, 8000, 8080, 9000];
  static const _connectTimeout = Duration(milliseconds: 350);
  static const _probeTimeout = Duration(milliseconds: 700);

  bool _cancelled = false;

  void cancel() => _cancelled = true;

  /// IP local (v4) o null si no hay ruta. Prueba destinos públicos hasta que
  /// uno conteste al handshake; el socket se destruye sin enviar datos de app.
  static Future<String?> localIp() async {
    const targets = ['8.8.8.8:53', '1.1.1.1:53', '9.9.9.9:53', '208.67.222.222:53'];
    for (final t in targets) {
      try {
        final s = await Socket.connect(t.split(':')[0], int.parse(t.split(':')[1]),
            timeout: const Duration(milliseconds: 900));
        final ip = s.address.address;
        s.destroy();
        if (ip.isNotEmpty && !ip.startsWith('127.')) return ip;
      } catch (_) {}
    }
    return null;
  }

  /// Lanza el barrido TCP de la subred de [localIp] (asume /24).
  /// [onProgress] recibe "hosts terminados / total".
  Future<List<LanDevice>> tcpScan(String localIp, {void Function(int done, int total)? onProgress}) async {
    _cancelled = false;
    final parts = localIp.split('.');
    if (parts.length != 4) return [];
    final subnet = '${parts[0]}.${parts[1]}.${parts[2]}';
    final devices = <String, LanDevice>{};
    const batch = 40;
    final ips = List.generate(254, (i) => '$subnet.${i + 1}')..remove(localIp);
    var done = 0;
    for (var i = 0; i < ips.length; i += batch) {
      if (_cancelled) break;
      final group = ips.sublist(i, i + batch > ips.length ? ips.length : i + batch);
      await Future.wait(group.map((ip) => _scanHost(ip, devices)));
      done += group.length;
      onProgress?.call(done, ips.length);
    }
    return devices.values.toList()
      ..sort((a, b) {
        final ac = _weight(a), bc = _weight(b);
        if (ac != bc) return ac.compareTo(bc);
        return _ipNum(a.ip).compareTo(_ipNum(b.ip));
      });
  }

  static int _weight(LanDevice d) {
    if (d.openPorts.contains(22)) return 0;
    if (d.openPorts.any((p) => p == 3389 || p == 445)) return 1;
    return 2;
  }

  static int _ipNum(String ip) {
    final p = ip.split('.');
    var n = 0;
    for (final x in p) {
      n = n * 256 + (int.tryParse(x) ?? 0);
    }
    return n;
  }

  Future<void> _scanHost(String ip, Map<String, LanDevice> devices) async {
    final open = <int>[];
    await Future.wait(_scanPorts.map((port) async {
      Socket? s;
      try {
        s = await Socket.connect(ip, port, timeout: _connectTimeout);
        open.add(port);
      } catch (_) {} finally {
        s?.destroy();
      }
    }));
    if (open.isEmpty || _cancelled) return;
    final services = open.map((p) => portLabels[p] ?? 'p$p').toSet();
    var name = services.contains('SSH')
        ? 'host-ssh'
        : services.contains('RDP')
            ? 'pc-windows'
            : 'dispositivo';
    String? banner;
    for (final p in open) {
      if (_httpProbePorts.contains(p)) {
        banner = await _httpProbe(ip, p);
        if (banner != null) break;
      }
    }
    if (banner != null && banner.isNotEmpty) name = banner;
    devices[ip] = LanDevice(ip: ip, name: name, openPorts: open.toList()..sort(), services: services);
  }

  /// Probe HTTP/1.0 mínimo: devuelve Server o <title> (tope 2 KB, timeout).
  Future<String?> _httpProbe(String ip, int port) async {
    Socket? s;
    try {
      s = await Socket.connect(ip, port, timeout: _connectTimeout);
      s.add(ascii.encode('GET / HTTP/1.0\r\nHost: $ip\r\nUser-Agent: XTR-LAN\r\n\r\n'));
      final data = await s.timeout(_probeTimeout).first;
      final head = latin1.decode(data, allowInvalid: true);
      final server = RegExp(r'Server:\s*([^\r\n]+)', caseSensitive: false).firstMatch(head)?.group(1)?.trim();
      if (server != null && server.isNotEmpty) return server.split(' ').first;
      final title = RegExp(r'<title[^>]*>([^<]+)</title>', caseSensitive: false).firstMatch(head)?.group(1)?.trim();
      if (title != null && title.isNotEmpty && title.length <= 40) return title;
    } catch (_) {} finally {
      s?.destroy();
    }
    return null;
  }

  /// Descubrimiento mDNS (bonjour). Devuelve dispositivos con nombre real.
  Future<List<LanDevice>> mdnsDiscovery() async {
    const queries = [
      '_ssh._tcp.local', '_sftp-ssh._tcp.local', '_rdp._tcp.local',
      '_vnc._tcp.local', '_http._tcp.local', '_ipp._tcp.local',
      '_smb._tcp.local', '_device-info._tcp.local', '_companion-link._tcp.local',
    ];
    final devices = <String, LanDevice>{};
    final client = MDnsClient();
    try {
      await client.start();
      for (final q in queries) {
        if (_cancelled) break;
        try {
          await for (final ptr in client
              .lookup<PtrResourceRecord>(ResourceRecordQuery.serverPointer(q))
              .timeout(const Duration(seconds: 2))) {
            await for (final srv in client
                .lookup<SrvResourceRecord>(ResourceRecordQuery.service(ptr.domainName))
                .timeout(const Duration(seconds: 2))) {
              var ip = srv.target;
              try {
                await for (final a in client
                    .lookup<IPAddressResourceRecord>(ResourceRecordQuery.addressIPv4(srv.target))
                    .timeout(const Duration(seconds: 1))) {
                  ip = a.address.address;
                  break;
                }
              } catch (_) {}
              final host = ip.replaceAll('.local', '').replaceAll('.', '-');
              final dev = devices.putIfAbsent(ip, () => LanDevice(ip: ip, name: host));
              final pretty = ptr.domainName
                  .replaceAll('.$q', '')
                  .replaceAll('._tcp.local', '')
                  .replaceAll(RegExp(r'\.$'), '');
              if (!dev.mdnsNames.contains(pretty)) dev.mdnsNames.add(pretty);
              final svc = q.split('._').first.toUpperCase();
              dev.services.add(svc == 'SFTP-SSH' ? 'SSH' : svc);
            }
          }
        } catch (_) {}
      }
    } catch (_) {} finally {
      client.stop();
    }
    return devices.values.toList();
  }
}
