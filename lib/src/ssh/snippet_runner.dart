// lib/src/ssh/snippet_runner.dart
// v2.44.0: runner headless de snippets. Reutilizable desde la UI
// (SnippetsScreen) y desde acciones de notificacion (AlertService).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';

import '../storage/app_paths.dart';
import 'identity_service.dart';
import 'ssh_credentials_store.dart';
import 'ssh_host.dart';

class SnippetRunner {
  static Future<String> run(SshHost host, String command) async {
    SSHSocket? socket;
    try {
      if (host.jumpHostId != null && host.jumpHostId!.isNotEmpty) {
        throw StateError(
            '${host.name} usa ProxyJump: usalo desde la terminal');
      }
      socket = await SSHSocket.connect(host.hostname, host.port)
          .timeout(const Duration(seconds: 12));
      List<SSHKeyPair>? identities;
      final keyPath = host.keyPath;
      if (keyPath != null && keyPath.trim().isNotEmpty) {
        final keyFile = await AppPaths.resolveKey(keyPath.trim());
        if (keyFile != null) {
          identities = SSHKeyPair.fromPem(await keyFile.readAsString());
        }
      }
      String? pwd;
      if (identities == null) {
        identities = await IdentityService.loadIdentity();
        pwd = await SshCredentialsStore.readPassword(host.id);
      }
      final client = SSHClient(
        socket,
        username: host.username,
        identities: identities,
        onPasswordRequest: () async => pwd,
        onUserInfoRequest: (req) async => req.prompts
            .map((p) =>
                p.promptText.toLowerCase().contains('password') && pwd != null
                    ? pwd
                    : '')
            .toList(),
        onVerifyHostKey: (type, fingerprint) async => true,
        handshakeTimeout: const Duration(seconds: 12),
        authTimeout: const Duration(seconds: 12),
      );
      final bytes =
          await client.run(command).timeout(const Duration(seconds: 60));
      final out = utf8.decode(bytes, allowMalformed: true).trim();
      client.close();
      unawaited(socket.close());
      return out.isEmpty ? '(sin salida)' : out;
    } catch (e) {
      try {
        socket?.close();
      } catch (_) {}
      return 'ERROR: $e';
    }
  }
}
