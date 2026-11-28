// lib/src/monitor/threshold_store.dart
// v2.42.0: umbrales de alerta configurables por host.

import 'dart:convert';
import 'dart:io';

import '../storage/app_paths.dart';

class HostThresholds {
  final int diskPct;
  final int memPct;
  final int swapPct;
  final int fraPct;

  const HostThresholds({
    this.diskPct = 90,
    this.memPct = 95,
    this.swapPct = 50,
    this.fraPct = 85,
  });

  Map<String, dynamic> toJson() => {
        'disk': diskPct,
        'mem': memPct,
        'swap': swapPct,
        'fra': fraPct,
      };

  factory HostThresholds.fromJson(Map<String, dynamic> j) => HostThresholds(
        diskPct: (j['disk'] as num?)?.toInt() ?? 90,
        memPct: (j['mem'] as num?)?.toInt() ?? 95,
        swapPct: (j['swap'] as num?)?.toInt() ?? 50,
        fraPct: (j['fra'] as num?)?.toInt() ?? 85,
      );
}

class ThresholdStore {
  static File get _file => File('${AppPaths.base}/monitor_thresholds.json');
  static final Map<String, HostThresholds> _cache = {};

  static Future<HostThresholds> forHost(String hostId) async {
    await _load();
    return _cache[hostId] ?? const HostThresholds();
  }

  static Future<void> save(String hostId, HostThresholds t) async {
    _cache[hostId] = t;
    try {
      final map = _cache.map((k, v) => MapEntry(k, v.toJson()));
      await _file.writeAsString(jsonEncode(map), flush: true);
    } catch (_) {}
  }

  static Future<void> _load() async {
    if (_cache.isNotEmpty) return;
    try {
      if (await _file.exists()) {
        final raw = jsonDecode(await _file.readAsString());
        if (raw is Map) {
          raw.forEach((k, v) {
            if (v is Map) {
              _cache[k as String] = HostThresholds.fromJson(Map<String, dynamic>.from(v));
            }
          });
        }
      }
    } catch (_) {}
  }
}
