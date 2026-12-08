// lib/src/atlas/linux_screen.dart
// v2.58.0 Atlas - Linux ARM embebido: consola del busybox (sin root).
// Chips de diagnostico de red + campo de comando libre. Todo proceso
// propio del UID de la app.

import 'dart:async';

import 'dart:io';
import 'package:flutter/material.dart';
import 'dart:convert';
import '../storage/app_paths.dart';
import 'package:flutter/services.dart';

import 'trace_service.dart';

class LinuxScreen extends StatefulWidget {
  const LinuxScreen({super.key});
  @override
  State<LinuxScreen> createState() => _LinuxScreenState();
}

class _LinuxScreenState extends State<LinuxScreen> {
  final _ctrl = TextEditingController();
  final _scroll = ScrollController();
  final List<String> _log = [];
  bool _busy = false;
  String _banner = '';

  static const _nativos = [
    'batt',
    'wifi',
    'mem',
    'storage',
    'uptime',
    'props',
    'cell',
  ];
  static const _seguridad = [
    'ping8',
    'dns <host>',
    'http <host>',
    'cert <host>',
    'port <host> <p>',
    'ports <host>',
    'banner <host> <p>',
    'whois <dom>',
    'ipinfo <host>',
    'ping <host> [p]',
  ];
  static const _sistema = [
    'uname -a',
    'net',
    'df',
    'ps -ef',
    'mount | head -20',
    'cat /proc/meminfo',
    'ip addr',
    'ip route',
    'free',
    'printenv',
    'cat /proc/version',
    'ls /system/bin | head -30',
  ];

  @override
  void initState() {
    super.initState();
    unawaited(_boot());
  }

  Widget _seccion(String titulo) {
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 4),
      child: Text(
        titulo,
        style: const TextStyle(
            color: Colors.tealAccent,
            fontSize: 11,
            fontFamily: 'monospace',
            letterSpacing: 1.5),
      ),
    );
  }

  static const _helpText = """
NATIVOS (API Android)
  batt              bateria real: nivel, fuente, voltaje, temperatura
  wifi              SSID, RSSI dBm, velocidad de enlace, IP
  mem               RAM total/disponible
  storage           interno/cache/externo libre y total
  uptime            tiempo desde el arranque
  props             ficha del telefono
  cell              celda servidora actual
  net               interfaces de red (IPv4/IPv6)

SEGURIDAD (nativos)
  ping8             latencia TCP a 8.8.8.8:53 (= RTT; -1 = perdida)
  ping <host> [p]   latencia TCP a cualquier host (puerto por defecto 443)
  dns <host>        ej: dns www.google.com
  http <host>       status y cabeceras de un servicio (server, location...)
                    ej: http 192.168.1.10:8080
  cert <host>       certificado TLS 443 (titular, emisor, validez, SANs)
  port <host> <p>   prueba un puerto
  ports <host>      escaneo rapido de 26 puertos comunes
  banner <host> <p> captura el banner del servicio
  whois <dom>       registro whois (ej: whois google.com)
  ipinfo <host>     pais/ISP/ASN de una IP

SISTEMA (toybox)
  uname -a          kernel
  df                discos
  ps -ef            procesos
  mount | head -20  montajes
  ip addr / ip route
  free              resumen de memoria
  printenv          variables de entorno

Ojo: comandos interactivos o sin fichero (cat, grep, top, sh...)
leen de stdin y congelan la consola - usalos SIEMPRE con argumentos.
Escribe el comando y pulsa Enter (o la flecha). help imprime este resumen.
""";

  Future<void> _showAyuda() async {
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Ayuda - Linux embebido'),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: SelectableText(_helpText,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 11)),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(const ClipboardData(text: _helpText));
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('ayuda copiada al portapapeles')));
              }
            },
            child: const Text('Copiar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cerrar'),
          ),
        ],
      ),
    );
  }

  Future<void> _boot() async {
    _print('arrancando consola...');
    final b = await TraceService.toolboxRun('uname -a');
    setState(() => _banner = b.trim());
    _print(b.trim());
    _print('listo. comandos de solo lectura recomendados. escribe help para el resumen.');
  }

  void _print(String s) {
    _log.addAll(s.split('\n'));
    if (_log.length > 400) _log.removeRange(0, _log.length - 400);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  Future<void> _run(String cmd) async {
    final c = cmd.trim();
    if (c.isEmpty || _busy) return;
      if (c == 'help' || c == 'ayuda') {
        setState(() => _print(
            'NATIVOS: batt wifi mem storage uptime props cell net\n'
            'SEGURIDAD: ping8 | dns <host> | http <host> | cert <host> | port <host> <p> | ports <host> | banner <host> <p> | whois <dom> | ipinfo <host>\n'
            'SISTEMA: uname -a net df ps -ef mount meminfo\n'
            'Ojo: comandos interactivos o sin argumento (cat, head, grep, sh, top...) leen de stdin y congelan la consola — usalos SIEMPRE con fichero.'));
        return;
      }
      final cmd0 = c.split(' ')[0];
      const interactivos = {'sh', 'bash', 'dash', 'less', 'more', 'vi', 'vim', 'watch', 'top', 'nano'};
      if (interactivos.contains(cmd0)) {
        setState(() => _print(
            '$cmd0 es interactivo: congelaria la consola. Vetado. Prueba los nativos (batt wifi mem net) o la suite de seguridad (dns http cert ports...).'));
        return;
      }
      final nargs = c.trim().split(' ').length;
      const stdinPatron = {'grep', 'sed', 'awk', 'tr', 'cut', 'xargs'};
      const stdinCero = {'cat', 'head', 'tail', 'sort', 'uniq', 'wc', 'tee'};
      if ((stdinPatron.contains(cmd0) && nargs <= 1) ||
          (stdinCero.contains(cmd0) && nargs == 1)) {
        setState(() => _print(
            '$cmd0 sin fichero lee de stdin y congela la consola — usa $cmd0 <fichero>'));
        return;
      }

    if (c == 'cell') {
      setState(() {
        _busy = true;
        _print('\$ $c');
      });
      try {
        final f = File('${AppPaths.base}/atlas_cells.jsonl');
        final lines = await f.readAsLines();
        Map<String, dynamic>? serving;
        for (var i = lines.length - 1; i >= 0 && serving == null; i--) {
          try {
            final m = (jsonDecode(lines[i]) as Map).cast<String, dynamic>();
            final cells = (m['cells'] as List?) ?? const [];
            for (final x in cells) {
              final cm = (x as Map).cast<String, dynamic>();
              if (cm['registered'] == true) {
                serving = cm;
                break;
              }
            }
          } catch (_) {}
        }
        if (serving == null) {
          setState(() => _print('sin datos de celda todavia (abre Antenas)'));
        } else {
          final ci = serving['ci'] ?? serving['nci'] ?? serving['cid'];
          final dbm = serving['dbm'];
          final ear = serving['earfcn'] ?? serving['nrarfcn'] ?? serving['uarfcn'];
          final tac = serving['tac'];
          setState(() => _print('servidora: ${serving?["type"] ?? "-"} CI $ci\ndbm: $dbm | earfcn: $ear | tac: $tac'));
        }
      } catch (e) {
        setState(() => _print('ERR: $e'));
      }
      setState(() => _busy = false);
      return;
    }
      final sp = c.split(' ');
      if (['dns', 'http', 'cert', 'port', 'ports', 'banner', 'whois', 'ipinfo', 'ping'].contains(sp[0])) {
        if (sp.length < 2) {
          setState(() => _print('uso: dns|http|cert|port|ports|banner|whois|ipinfo|ping <host> [puerto]'));
          return;
        }
        setState(() {
          _busy = true;
          _print('\$ $c');
        });
        try {
          const ch = MethodChannel('xtr/atlas');
          final out = await ch.invokeMethod<String>('nativeInfo', {'kind': sp[0], 'host': sp.length > 1 ? sp[1] : '', 'port': sp.length > 2 ? sp[2] : ''}) ?? 'n/d';
          setState(() => _print(out.trim()));
        } catch (e) {
          setState(() => _print('ERR: $e'));
        }
        setState(() => _busy = false);
        return;
      }
    if (c == 'batt' || c == 'wifi' || c == 'mem' || c == 'storage' || c == 'ping8' || c == 'uptime' || c == 'props' || c == 'net') {
      setState(() {
        _busy = true;
        _print('\$ $c');
      });
      try {
        const ch = MethodChannel('xtr/atlas');
        final out = await ch.invokeMethod<String>('nativeInfo', {'kind': c}) ?? 'n/d';
        setState(() => _print(out.trim()));
      } catch (e) {
        setState(() => _print('ERR: $e'));
      }
      setState(() => _busy = false);
      return;
    }

    setState(() {
      _busy = true;
      _print('\$ $c');
    });
    final out = await TraceService.toolboxRun(c);
    setState(() {
      _print(out.trimRight());
      _busy = false;
    });
    _scrollToEnd();
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  Widget _grupo(String titulo, List<String> cmds) {
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      dense: true,
      title: Text(titulo,
          style: const TextStyle(
              color: Colors.tealAccent,
              fontSize: 11,
              fontFamily: 'monospace',
              letterSpacing: 1.5)),
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: Wrap(spacing: 8, runSpacing: 4, children: [
            for (final q in cmds)
              ActionChip(
                label: Text(q, style: const TextStyle(fontSize: 11)),
                onPressed: _busy ? null : () => unawaited(_run(q.split(' ')[0])),
              ),
          ]),
        ),
        const SizedBox(height: 4),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Linux embebido'),
        actions: [
          IconButton(
            tooltip: 'Volver a arrancar',
            icon: const Icon(Icons.restart_alt),
            onPressed: () {
              _log.clear();
              unawaited(_boot());
            },
          ),
          PopupMenuButton<String>(
            onSelected: (v) {
              if (v == 'limpiar') {
                setState(() => _log.clear());
              } else if (v == 'ayuda') {
                unawaited(_showAyuda());
              }
            },
            itemBuilder: (ctx) => const [
                  PopupMenuItem(value: 'ayuda', child: Text('Ayuda de comandos')),
                  PopupMenuItem(value: 'limpiar', child: Text('Limpiar consola')),
                ],
          ),
        ],
      ),
      body: Column(
        children: [
          if (_banner.isNotEmpty)
            Container(
              width: double.infinity,
              color: Colors.green.withValues(alpha: 0.12),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Text(_banner,
                  style: const TextStyle(
                      fontFamily: 'monospace', fontSize: 11)),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _grupo('NATIVOS (API Android)', _nativos),
                const SizedBox(height: 8),
                _grupo('SEGURIDAD (nativos)', _seguridad),
                const SizedBox(height: 8),
                _grupo('SISTEMA (toybox)', _sistema),
              ],
            ),
          ),
          Expanded(
            child: ListView.builder(
              controller: _scroll,
              padding: const EdgeInsets.all(12),
              itemCount: _log.length,
              itemBuilder: (_, i) => Text(
                _log[i],
                style: const TextStyle(
                    fontFamily: 'monospace', fontSize: 11, height: 1.3),
              ),
            ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              child: Row(children: [
                Expanded(
                  child: TextField(
                    controller: _ctrl,
                    enabled: !_busy,
                    decoration: const InputDecoration(
                      labelText: 'comando busybox',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    style: const TextStyle(
                        fontFamily: 'monospace', fontSize: 12),
                    onSubmitted: (_) {
                      unawaited(_run(_ctrl.text));
                      _ctrl.clear();
                    },
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  onPressed: _busy
                      ? null
                      : () {
                          unawaited(_run(_ctrl.text));
                          _ctrl.clear();
                        },
                  icon: _busy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.send),
                ),
              ]),
            ),
          ),
        ],
      ),
    );
  }
}
