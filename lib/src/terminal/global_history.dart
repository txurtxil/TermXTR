
// lib/src/terminal/global_history.dart
//
// v2.102.0: historial GLOBAL de comandos entre todos los hosts, con
// buscador (Ctrl-R del usuario de terminal). Distinto del historial
// por host (command_history.dart, sugerencia fantasma): aqui cada
// entrada lleva comando, host y fecha, orden MRU, tope 2000 FIFO.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../storage/app_paths.dart';

class GlobalHistoryEntry {
  final String cmd;
  final String host;
  final int ts; // epoch ms
  const GlobalHistoryEntry(this.cmd, this.host, this.ts);

  Map<String, dynamic> toJson() => {'cmd': cmd, 'host': host, 'ts': ts};

  factory GlobalHistoryEntry.fromJson(Map<String, dynamic> j) =>
      GlobalHistoryEntry(
        (j['cmd'] as String?) ?? '',
        (j['host'] as String?) ?? '',
        (j['ts'] as num?)?.toInt() ?? 0,
      );
}

class GlobalHistoryService {
  GlobalHistoryService._();
  static final GlobalHistoryService instance = GlobalHistoryService._();

  static const int maxEntries = 2000;

  List<GlobalHistoryEntry>? _cache;
  Future<void>? _loading;
  Timer? _flushTimer;
  bool _dirty = false;

  File get _file => File('${AppPaths.base}/global_history.json');

  /// Carga perezosa en primer uso; cache en memoria despues.
  Future<List<GlobalHistoryEntry>> entries() async {
    final cached = _cache;
    if (cached != null) return cached;
    _loading ??= _load();
    await _loading;
    return _cache ?? const [];
  }

  Future<void> _load() async {
    try {
      final f = _file;
      if (await f.exists()) {
        final raw = jsonDecode(await f.readAsString()) as List;
        _cache = raw
            .whereType<Map<String, dynamic>>()
            .map(GlobalHistoryEntry.fromJson)
            .where((e) => e.cmd.isNotEmpty)
            .take(maxEntries)
            .toList();
        return;
      }
    } catch (e) {
      debugPrint('GlobalHistory: carga fallida: $e');
    }
    _cache = <GlobalHistoryEntry>[];
  }

  /// Anade [cmd] ejecutado en [hostName]: dedup MRU (si ya existe sube
  /// al frente y actualiza ts/host), tope 2000 FIFO.
  Future<void> add(String cmd, String hostName) async {
    final c = cmd.trim();
    if (c.length <= 2) return;
    final list = List<GlobalHistoryEntry>.from(await entries());
    list.removeWhere((e) => e.cmd == c);
    list.insert(
        0, GlobalHistoryEntry(c, hostName, DateTime.now().millisecondsSinceEpoch));
    if (list.length > maxEntries) {
      list.removeRange(maxEntries, list.length);
    }
    _cache = list;
    _dirty = true;
    _scheduleFlush();
  }

  /// Busqueda por subcadena case-insensitive, orden MRU.
  Future<List<GlobalHistoryEntry>> search(String query) async {
    final list = await entries();
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return List<GlobalHistoryEntry>.from(list);
    return list.where((e) => e.cmd.toLowerCase().contains(q)).toList();
  }

  void _scheduleFlush() {
    _flushTimer?.cancel();
    _flushTimer = Timer(const Duration(milliseconds: 500), () {
      unawaited(_flush());
    });
  }

  /// Escritura atomica: write-tmp + rename, nunca el fichero real directo.
  Future<void> _flush() async {
    if (!_dirty) return;
    _dirty = false;
    try {
      final data =
          jsonEncode((_cache ?? const []).map((e) => e.toJson()).toList());
      final tmp = File('${_file.path}.tmp');
      await tmp.writeAsString(data, flush: true);
      await tmp.rename(_file.path);
    } catch (e) {
      debugPrint('GlobalHistory: guardado fallido: $e');
      _dirty = true; // reintentar en el proximo add
    }
  }
}
