// lib/src/backup/encrypted_backup.dart
//
// v2.104.0: backup cifrado portable (.xtrbak). Exporta hosts + snippets
// + historial global a UN fichero cifrado con passphrase del usuario
// (AES-256-GCM, package cryptography ya en deps) para moverlo entre
// equipos con el SFTP de la propia app; importar FUSIONA, nunca borra.
// Nada remoto: la sync automatica queda para otra version.
//
// Formato: magic "XTRBAK1" + salt(16) + nonce(12) + ciphertext + mac(16)
// Derivacion: Argon2id (cryptography 2.9.0 lo trae y su README lo
// recomienda para passwords): memoria 19456 KiB, iteraciones 2,
// paralelismo 1, clave 32 bytes. La passphrase nunca se guarda ni loguea.
// Las contrasenas SSH guardadas NO van en el backup: solo lo que ya
// serializan los servicios (SshHost.toJson no lleva password).

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../ssh/snippet.dart';
import '../ssh/ssh_host.dart';
import '../ssh/ssh_hosts_service.dart';
import '../storage/app_paths.dart';
import '../terminal/global_history.dart';

class BackupPreview {
  final int hostsTotal;
  final int hostsNew;
  final int hostsNewer;
  final int snippetsTotal;
  final int snippetsNew;
  final int snippetsNewer;
  final int historyTotal;
  final int historyNew;
  const BackupPreview({
    required this.hostsTotal,
    required this.hostsNew,
    required this.hostsNewer,
    required this.snippetsTotal,
    required this.snippetsNew,
    required this.snippetsNewer,
    required this.historyTotal,
    required this.historyNew,
  });
}

class _Envelope {
  final int ts;
  final List<Map<String, dynamic>> hosts;
  final List<Map<String, dynamic>> snippets;
  final List<GlobalHistoryEntry> history;
  const _Envelope(this.ts, this.hosts, this.snippets, this.history);
}

class EncryptedBackupService {
  EncryptedBackupService._();
  static final EncryptedBackupService instance = EncryptedBackupService._();

  static const String _magic = 'XTRBAK1';
  static const int _saltLen = 16;
  static const int _nonceLen = 12;
  static const int _macLen = 16;

  Argon2id get _kdf => Argon2id(
        memory: 19456,
        iterations: 2,
        parallelism: 1,
        hashLength: 32,
      );

  List<int> _randomBytes(int n) {
    final rnd = Random.secure();
    return List<int>.generate(n, (_) => rnd.nextInt(256));
  }

  Future<SecretKey> _derive(String passphrase, List<int> salt) {
    return _kdf.deriveKeyFromPassword(password: passphrase, nonce: salt);
  }

  /// Envelope JSON con todo lo exportable. Cada host/snippet lleva "ts"
  /// = momento de exportacion: es el reloj de conflicto al fusionar
  /// (los modelos no guardan fecha de edicion; ver _mergeHosts).
  Future<Map<String, dynamic>> _buildEnvelope() async {
    await SshHostsService.instance.loadFrom(AppPaths.base);
    final int ts = DateTime.now().millisecondsSinceEpoch;
    final List<Snippet> snippets = await SnippetStore.load();
    final List<GlobalHistoryEntry> history =
        await GlobalHistoryService.instance.entries();
    return <String, dynamic>{
      'v': 1,
      'ts': ts,
      'hosts': SshHostsService.instance.hosts
          .map((SshHost h) => <String, dynamic>{...h.toJson(), 'ts': ts})
          .toList(),
      'snippets': snippets
          .map((Snippet s) => <String, dynamic>{...s.toJson(), 'ts': ts})
          .toList(),
      'history': history.map((GlobalHistoryEntry e) => e.toJson()).toList(),
    };
  }

  Future<Uint8List> exportBytes(String passphrase) async {
    final Map<String, dynamic> envelope = await _buildEnvelope();
    final List<int> plain = utf8.encode(jsonEncode(envelope));
    final List<int> salt = _randomBytes(_saltLen);
    final List<int> nonce = _randomBytes(_nonceLen);
    final SecretKey key = await _derive(passphrase, salt);
    final SecretBox box =
        await AesGcm.with256bits().encrypt(plain, secretKey: key, nonce: nonce);
    final BytesBuilder out = BytesBuilder()
      ..add(utf8.encode(_magic))
      ..add(salt)
      ..add(nonce)
      ..add(box.cipherText)
      ..add(box.mac.bytes);
    return out.toBytes();
  }

  /// Descifra y parsea. Lanza FormatException con mensaje claro si el
  /// magic no cuadra o la passphrase es mala; no toca nada local.
  Future<_Envelope> _decrypt(Uint8List bytes, String passphrase) async {
    const int headerLen = 7 + _saltLen + _nonceLen;
    if (bytes.length <= headerLen + _macLen ||
        utf8.decode(bytes.sublist(0, 7), allowMalformed: true) != _magic) {
      throw const FormatException(
          'No es un backup .xtrbak de TermXTR (magic incorrecto)');
    }
    final List<int> salt = bytes.sublist(7, 7 + _saltLen);
    final List<int> nonce = bytes.sublist(7 + _saltLen, headerLen);
    final List<int> cipher =
        bytes.sublist(headerLen, bytes.length - _macLen);
    final List<int> mac = bytes.sublist(bytes.length - _macLen);
    final SecretKey key = await _derive(passphrase, salt);
    final List<int> plain;
    try {
      plain = await AesGcm.with256bits().decrypt(
        SecretBox(cipher, nonce: nonce, mac: Mac(mac)),
        secretKey: key,
      );
    } on SecretBoxAuthenticationError catch (e) {
      debugPrint('EncryptedBackup: MAC invalido: $e');
      throw const FormatException(
          'Contraseña incorrecta o fichero corrupto');
    }
    final dynamic decoded = jsonDecode(utf8.decode(plain));
    if (decoded is! Map<String, dynamic> || decoded['v'] != 1) {
      throw const FormatException(
          'Contraseña incorrecta o fichero corrupto');
    }
    List<Map<String, dynamic>> maps(String k) {
      final dynamic v = decoded[k];
      if (v is! List) return <Map<String, dynamic>>[];
      return v.whereType<Map<String, dynamic>>().toList();
    }

    return _Envelope(
      (decoded['ts'] as num?)?.toInt() ?? 0,
      maps('hosts'),
      maps('snippets'),
      maps('history').map(GlobalHistoryEntry.fromJson).toList(),
    );
  }

  int _itemTs(Map<String, dynamic> j) => (j['ts'] as num?)?.toInt() ?? 0;

  Future<BackupPreview> _preview(_Envelope env) async {
    await SshHostsService.instance.loadFrom(AppPaths.base);
    final Map<String, SshHost> localHosts = <String, SshHost>{
      for (final SshHost h in SshHostsService.instance.hosts) h.id: h,
    };
    int hostsNew = 0;
    int hostsNewer = 0;
    for (final Map<String, dynamic> j in env.hosts) {
      final SshHost? local = localHosts[j['id']];
      if (local == null) {
        hostsNew++;
      } else if (_hostDiffers(j, local) &&
          _itemTs(j) > (local.lastUsed?.millisecondsSinceEpoch ?? 0)) {
        hostsNewer++;
      }
    }
    final List<Snippet> localSnips = await SnippetStore.load();
    final Map<String, Snippet> localById = <String, Snippet>{
      for (final Snippet s in localSnips) s.id: s,
    };
    int snipsNew = 0;
    int snipsNewer = 0;
    for (final Map<String, dynamic> j in env.snippets) {
      final Snippet? local = localById[j['id']];
      if (local == null) {
        snipsNew++;
      } else if (_snippetDiffers(j, local)) {
        snipsNewer++;
      }
    }
    final List<GlobalHistoryEntry> localHist =
        await GlobalHistoryService.instance.entries();
    final Set<String> localCmds =
        localHist.map((GlobalHistoryEntry e) => e.cmd).toSet();
    final int histNew =
        env.history.where((GlobalHistoryEntry e) => !localCmds.contains(e.cmd)).length;
    return BackupPreview(
      hostsTotal: env.hosts.length,
      hostsNew: hostsNew,
      hostsNewer: hostsNewer,
      snippetsTotal: env.snippets.length,
      snippetsNew: snipsNew,
      snippetsNewer: snipsNewer,
      historyTotal: env.history.length,
      historyNew: histNew,
    );
  }

  bool _hostDiffers(Map<String, dynamic> j, SshHost local) {
    final Map<String, dynamic> imported = Map<String, dynamic>.from(j)
      ..remove('ts');
    final Map<String, dynamic> mine = local.toJson()..remove('lastUsed');
    imported.remove('lastUsed');
    return jsonEncode(imported) != jsonEncode(mine);
  }

  bool _snippetDiffers(Map<String, dynamic> j, Snippet local) {
    final Snippet? imported = Snippet.fromJson(j);
    if (imported == null) return false;
    return jsonEncode(imported.toJson()) != jsonEncode(local.toJson());
  }

  /// Fusiona sin borrar nada local. Conflictos por id: gana el ts mas
  /// reciente. Hosts: ts del item (exportacion) contra lastUsed local
  /// (no hay fecha de edicion en el modelo); si el backup es mas viejo
  /// que el ultimo uso local y difiere, se conserva el local. Snippets:
  /// sin ts local, el importado que difiere gana. Historial: add() del
  /// servicio (dedup MRU), de mas viejo a mas nuevo para conservar el
  /// orden; el ts se refresca a ahora, decision documentada.
  Future<void> _merge(_Envelope env) async {
    await SshHostsService.instance.loadFrom(AppPaths.base);
    final Map<String, SshHost> localHosts = <String, SshHost>{
      for (final SshHost h in SshHostsService.instance.hosts) h.id: h,
    };
    for (final Map<String, dynamic> j in env.hosts) {
      final Map<String, dynamic> clean = Map<String, dynamic>.from(j)
        ..remove('ts');
      final SshHost imported = SshHost.fromJson(clean);
      final SshHost? local = localHosts[imported.id];
      if (local == null) {
        await SshHostsService.instance.add(imported);
      } else if (_hostDiffers(j, local) &&
          _itemTs(j) > (local.lastUsed?.millisecondsSinceEpoch ?? 0)) {
        await SshHostsService.instance.update(imported);
      }
    }
    final List<Snippet> merged = await SnippetStore.load();
    final Map<String, int> indexById = <String, int>{
      for (int i = 0; i < merged.length; i++) merged[i].id: i,
    };
    for (final Map<String, dynamic> j in env.snippets) {
      final Snippet? imported = Snippet.fromJson(j);
      if (imported == null || imported.id.isEmpty) continue;
      final int? idx = indexById[imported.id];
      if (idx == null) {
        indexById[imported.id] = merged.length;
        merged.add(imported);
      } else if (_snippetDiffers(j, merged[idx])) {
        merged[idx] = imported;
      }
    }
    final File sf = File('${AppPaths.base}/snippets.json');
    final File tmp = File('${sf.path}.tmp');
    await tmp.writeAsString(
        jsonEncode(merged.map((Snippet s) => s.toJson()).toList()),
        flush: true);
    await tmp.rename(sf.path);
    final List<GlobalHistoryEntry> chronological =
        List<GlobalHistoryEntry>.from(env.history)
          ..sort((GlobalHistoryEntry a, GlobalHistoryEntry b) =>
              a.ts.compareTo(b.ts));
    for (final GlobalHistoryEntry e in chronological) {
      await GlobalHistoryService.instance.add(e.cmd, e.host);
    }
  }

  // ---- UI: dialogos de export/import (mismo patron share/openFile) ----

  Future<String?> _askPassphrase(BuildContext context,
      {required String title, bool confirm = false}) async {
    final TextEditingController c1 = TextEditingController();
    final TextEditingController c2 = TextEditingController();
    String? error;
    final String? result = await showDialog<String>(
      context: context,
      builder: (BuildContext ctx) => StatefulBuilder(
        builder: (BuildContext ctx, StateSetter setDlg) => AlertDialog(
          backgroundColor: const Color(0xFF1A1A1A),
          title: Text(title, style: const TextStyle(color: Colors.white)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              TextField(
                controller: c1,
                obscureText: true,
                autofocus: true,
                style: const TextStyle(color: Colors.white),
                decoration: const InputDecoration(
                  labelText: 'Contraseña del backup',
                  labelStyle: TextStyle(color: Colors.white54),
                ),
              ),
              if (confirm)
                TextField(
                  controller: c2,
                  obscureText: true,
                  style: const TextStyle(color: Colors.white),
                  decoration: const InputDecoration(
                    labelText: 'Repite la contraseña',
                    labelStyle: TextStyle(color: Colors.white54),
                  ),
                ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(error!,
                      style: const TextStyle(color: Colors.redAccent)),
                ),
            ],
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancelar'),
            ),
            TextButton(
              onPressed: () {
                if (c1.text.isEmpty) {
                  setDlg(() => error = 'La contraseña no puede estar vacía');
                  return;
                }
                if (confirm && c1.text != c2.text) {
                  setDlg(() => error = 'Las contraseñas no coinciden');
                  return;
                }
                Navigator.pop(ctx, c1.text);
              },
              child: const Text('Aceptar'),
            ),
          ],
        ),
      ),
    );
    c1.dispose();
    c2.dispose();
    return result;
  }

  void _snack(BuildContext context, String msg) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  Future<void> exportFlow(BuildContext context) async {
    final String? pass = await _askPassphrase(context,
        title: 'Exportar backup cifrado', confirm: true);
    if (pass == null || !context.mounted) return;
    try {
      final Uint8List bytes = await exportBytes(pass);
      final DateTime now = DateTime.now();
      final String stamp =
          '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}';
      final XFile file = XFile.fromData(
        bytes,
        name: 'termxtr-backup-$stamp.xtrbak',
        mimeType: 'application/octet-stream',
      );
      await SharePlus.instance.share(ShareParams(
          files: <XFile>[file], text: 'Backup cifrado TermXTR (.xtrbak)'));
    } catch (e) {
      debugPrint('EncryptedBackup export: $e');
      if (context.mounted) _snack(context, 'Error al exportar: $e');
    }
  }

  Future<void> importFlow(BuildContext context) async {
    final XFile? file = await openFile();
    if (file == null || !context.mounted) return;
    final String? pass =
        await _askPassphrase(context, title: 'Importar backup cifrado');
    if (pass == null || !context.mounted) return;
    final _Envelope env;
    try {
      env = await _decrypt(await file.readAsBytes(), pass);
    } on FormatException catch (e) {
      if (context.mounted) _snack(context, e.message);
      return;
    } catch (e) {
      debugPrint('EncryptedBackup import: $e');
      if (context.mounted) {
        _snack(context, 'Contraseña incorrecta o fichero corrupto');
      }
      return;
    }
    if (!context.mounted) return;
    final BackupPreview p = await _preview(env);
    if (!context.mounted) return;
    final bool? go = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1A1A),
        title: const Text('Importar backup',
            style: TextStyle(color: Colors.white)),
        content: Text(
          'Hosts: ${p.hostsTotal} (${p.hostsNew} nuevos, ${p.hostsNewer} con ts mas nuevo)\n'
          'Snippets: ${p.snippetsTotal} (${p.snippetsNew} nuevos, ${p.snippetsNewer} actualizados)\n'
          'Historial: ${p.historyTotal} (${p.historyNew} nuevos)\n\n'
          'Fusionar no borra nada local.',
          style: const TextStyle(color: Colors.white70),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Fusionar'),
          ),
        ],
      ),
    );
    if (go != true || !context.mounted) return;
    try {
      await _merge(env);
      if (context.mounted) _snack(context, 'Backup fusionado');
    } catch (e) {
      debugPrint('EncryptedBackup merge: $e');
      if (context.mounted) _snack(context, 'Error al fusionar: $e');
    }
  }
}
