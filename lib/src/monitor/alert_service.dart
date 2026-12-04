// lib/src/monitor/alert_service.dart
// v2.21.0: alertas por umbral — compara cada snapshot del Monitor con el
// estado anterior y lanza NOTIFICACION LOCAL en las transiciones a mal
// estado: disco >= 90%, unidad auditada caida, instancia Oracle down.
// Antispam: solo alerta al entrar en mal estado (o tras cooldown de 30 min)
// y avisa tambien cuando se recupera. Estado persistido en JSON por host.
// v2.44.0: las alertas llevan hasta 3 ACCIONES (los 3 primeros snippets del
// store). El telefono ejecuta el snippet por SSH y responde con una
// notificacion de resultado (canal termxtr_snip). Espejado a Android Wear
// sin codigo Wear: la accion se pulsa en el reloj y corre en el telefono.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../ssh/snippet.dart';
import '../ssh/snippet_runner.dart';
import '../ssh/ssh_host.dart';
import '../ssh/ssh_hosts_service.dart';
import '../storage/app_paths.dart';
import 'monitor_models.dart';
import 'threshold_store.dart';

class AlertService {
  static final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  static bool _ready = false;
  static Map<String, dynamic> _state = {};

  static File get _stateFile => File('${AppPaths.base}/alert_state.json');

  static const int _cooldownMs = 30 * 60 * 1000;

  static Future<void> init() async {
    try {
      const android = AndroidInitializationSettings('@mipmap/ic_launcher');
      await _plugin.initialize(
        const InitializationSettings(android: android),
        onDidReceiveNotificationResponse: _onResponse,
      );
      _ready = true;
      try {
        await _plugin
            .resolvePlatformSpecificImplementation<
                AndroidFlutterLocalNotificationsPlugin>()
            ?.requestNotificationsPermission();
      } catch (_) {}
      try {
        if (await _stateFile.exists()) {
          _state = jsonDecode(await _stateFile.readAsString());
        }
      } catch (_) {}
    } catch (_) {}
  }

  static Future<void> _save() async {
    try {
      await _stateFile.writeAsString(jsonEncode(_state), flush: true);
    } catch (_) {}
  }

  static Future<void> check(String hostId, String hostName, MonitorSnapshot s,
      List<String> units) async {
    if (!_ready) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final alerts = <String>[];
    final th = await ThresholdStore.forHost(hostId);

    for (final f in s.fs) {
      if (f.pct >= th.diskPct) {
        alerts.add('Disco ${f.mount} al ${f.pct.toStringAsFixed(0)}%');
      }
    }
    for (final e in s.unitStates.entries) {
      if (units.contains(e.key) && e.value != 'active') {
        alerts.add('Servicio ${e.key}: ${e.value}');
      }
    }
    if (s.oracle.present && !s.oracle.up) {
      alerts.add('Instancia Oracle DOWN');
    }
    // v2.35.0 - memoria/swap/FRA
    final ld = s.load;
    if (ld != null) {
      if (ld.memPct >= th.memPct) {
        alerts.add('Memoria al ${ld.memPct.toStringAsFixed(0)}% (sin caché)');
      }
      if (ld.swapPct >= th.swapPct) {
        alerts.add('Swap al ${ld.swapPct.toStringAsFixed(0)}%');
      }
    }
    if (s.oracle.present && s.oracle.up && s.oracle.fraPct >= th.fraPct) {
      alerts.add('FRA Oracle al ${s.oracle.fraPct}% (archivelog)');
    }

    _state[hostId] ??= <String, dynamic>{};
    final st = _state[hostId] as Map<String, dynamic>;
    final prevBad = (st['bad'] as bool?) ?? false;
    final lastTs = (st['ts'] as int?) ?? 0;

    if (alerts.isNotEmpty) {
      if (!prevBad || (now - lastTs) > _cooldownMs) {
        await _notify(hostId, hostName, alerts.join(' · '));
        st['bad'] = true;
        st['ts'] = now;
        await _save();
      }
    } else if (prevBad) {
      st['bad'] = false;
      await _save();
      await _notify(hostId, hostName, 'Recuperado: todo OK', recovery: true);
    }
  }

  static Future<void> _notify(String hostId, String host, String body,
      {bool recovery = false}) async {
    try {
      final actions = <AndroidNotificationAction>[];
      if (!recovery) {
        final snips = await SnippetStore.load();
        for (final s in snips.take(3)) {
          actions.add(AndroidNotificationAction(
            'snip_${s.id}',
            s.name,
            showsUserInterface: false,
          ));
        }
      }
      final android = AndroidNotificationDetails(
        'termxtr_alerts',
        'Alertas de sistemas',
        channelDescription: 'Umbrales de discos, memoria, swap, servicios y Oracle',
        importance: Importance.high,
        priority: Priority.high,
        actions: actions.isEmpty ? null : actions,
      );
      await _plugin.show(
        host.hashCode & 0x7fffffff,
        recovery ? 'TermXTR — $host recuperado' : 'ALERTA — $host',
        body,
        NotificationDetails(android: android),
        payload: 'host|$hostId',
      );
    } catch (_) {}
  }

  // v2.44.0: accion "Ejecutar snippet" pulsada desde la alerta (movil o
  // reloj). Corre AQUI, en el telefono, y la salida vuelve como otra
  // notificacion (canal termxtr_snip).
  static Future<void> _onResponse(NotificationResponse response) async {
    try {
      final actionId = response.actionId;
      if (actionId == null || !actionId.startsWith('snip_')) return;
      final payload = response.payload;
      if (payload == null || !payload.startsWith('host|')) return;
      final hostId = payload.substring(5);
      final snippetId = actionId.substring(5);

      await SshHostsService.instance.loadFrom(AppPaths.base);
      SshHost? host;
      for (final h in SshHostsService.instance.hosts) {
        if (h.id == hostId) {
          host = h;
          break;
        }
      }
      if (host == null) return;
      Snippet? snip;
      for (final s in await SnippetStore.load()) {
        if (s.id == snippetId) {
          snip = s;
          break;
        }
      }
      if (snip == null) return;
      final out = await SnippetRunner.run(host, snip.command);
      await _showResult(host.name, snip.name, out);
    } catch (_) {}
  }

  static Future<void> _showResult(
      String hostName, String snipName, String out) async {
    final trimmed = out.length > 350 ? '${out.substring(0, 350)}…' : out;
    final android = AndroidNotificationDetails(
      'termxtr_snip',
      'Resultados de snippets',
      channelDescription:
          'Salida de snippets ejecutados desde las alertas (movil/reloj)',
      importance: Importance.defaultImportance,
      priority: Priority.defaultPriority,
      styleInformation: BigTextStyleInformation(trimmed),
    );
    await _plugin.show(
      (hostName + snipName).hashCode & 0x7fffffff,
      'Snippet: $snipName — $hostName',
      trimmed,
      NotificationDetails(android: android),
    );
  }
}
