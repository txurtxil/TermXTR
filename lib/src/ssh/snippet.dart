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
  const Snippet({required this.id, required this.name, required this.command});

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'command': command};

  static Snippet? fromJson(dynamic j) {
    if (j is! Map) return null;
    return Snippet(
      id: (j['id'] ?? '').toString(),
      name: (j['name'] ?? '').toString(),
      command: (j['command'] ?? '').toString(),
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
