// lib/src/ssh/snippet.dart
// v2.44.0: modelo Snippet extraido de snippets_screen.dart para uso
// compartido UI + acciones de notificacion (AlertService).

import 'dart:convert';
import 'dart:io';

import '../storage/app_paths.dart';

class Snippet {
  final String id;
  final String name;
  final String command;
  // v2.100.0: confirmación previa (comandos que modifican/reinician) y
  // host fijo opcional (pack Windows: ejecutar en 1 toque en su host).
  final bool needsConfirm;
  final String? hostId;
  const Snippet({required this.id, required this.name, required this.command, this.needsConfirm = false, this.hostId});

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'command': command, 'needsConfirm': needsConfirm, if (hostId != null) 'hostId': hostId};

  static Snippet? fromJson(dynamic j) {
    if (j is! Map) return null;
    return Snippet(
      id: (j['id'] ?? '').toString(),
      name: (j['name'] ?? '').toString(),
      command: (j['command'] ?? '').toString(),
      needsConfirm: j['needsConfirm'] == true,
      hostId: j['hostId']?.toString(),
    );
  }
}

class SnippetStore {
  static Future<List<Snippet>> load() async {
    try {
      final f = File('${AppPaths.base}/snippets.json');
      if (!await f.exists()) return [];
      final list = jsonDecode(await f.readAsString()) as List;
      return list.map(Snippet.fromJson).whereType<Snippet>().toList();
    } catch (_) {
      return [];
    }
  }
}
