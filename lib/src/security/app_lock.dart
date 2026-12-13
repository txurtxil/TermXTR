
// lib/src/security/app_lock.dart
// v2.103.0: bloqueo biometrico de la app (local_auth 3.0.3).
// Sin bypass de PIN: biometricOnly. Si el dispositivo pierde la
// biometria, el toggle se desactiva solo para no autobloquear.
import 'dart:io' show Platform;
import 'package:flutter/material.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum AppLockResult { ok, failed, noBiometrics }

class AppLockService {
  AppLockService._();
  static final AppLockService instance = AppLockService._();
  static const String _prefKey = 'biometricLock';
  final LocalAuthentication _auth = LocalAuthentication();
  bool _enabled = false;
  bool get enabled => _enabled;

  Future<bool> loadEnabled() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    _enabled = prefs.getBool(_prefKey) ?? false;
    return _enabled;
  }

  Future<void> setEnabled(bool value) async {
    _enabled = value;
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefKey, value);
  }

  /// true solo si hay hardware Y biometria registrada.
  Future<bool> biometricsAvailable() async {
    if (!Platform.isAndroid) return false;
    try {
      final bool can = await _auth.canCheckBiometrics;
      if (!can) return false;
      final List<BiometricType> enrolled =
          await _auth.getAvailableBiometrics();
      return enrolled.isNotEmpty;
    } catch (e) {
      debugPrint('AppLock biometricsAvailable: $e');
      return false;
    }
  }

  Future<AppLockResult> authenticate(String reason) async {
    if (!await biometricsAvailable()) {
      // Sin biometria: desactivar para no dejar la app autobloqueada.
      if (_enabled) await setEnabled(false);
      return AppLockResult.noBiometrics;
    }
    try {
      final bool ok = await _auth.authenticate(
        localizedReason: reason,
        biometricOnly: true,
        persistAcrossBackgrounding: true,
      );
      return ok ? AppLockResult.ok : AppLockResult.failed;
    } on LocalAuthException catch (e) {
      debugPrint('AppLock authenticate: ${e.code} ${e.description}');
      if (e.code == LocalAuthExceptionCode.noBiometricHardware ||
          e.code == LocalAuthExceptionCode.noBiometricsEnrolled) {
        if (_enabled) await setEnabled(false);
        return AppLockResult.noBiometrics;
      }
      return AppLockResult.failed;
    } catch (e) {
      debugPrint('AppLock authenticate inesperado: $e');
      return AppLockResult.failed;
    }
  }

  /// Para acciones sensibles (vault): true si se puede seguir.
  /// Con el toggle OFF no pide nada.
  Future<bool> guardSensitive(String reason) async {
    await loadEnabled();
    if (!_enabled) return true;
    final AppLockResult r = await authenticate(reason);
    return r != AppLockResult.failed;
  }
}

class AppLockScreen extends StatelessWidget {
  const AppLockScreen({super.key, required this.onRetry, this.notice});
  final VoidCallback onRetry;
  final String? notice;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.lock, color: Colors.greenAccent, size: 64),
            const SizedBox(height: 16),
            const Text('Desbloquea TermXTR',
                style: TextStyle(color: Colors.white, fontSize: 18)),
            if (notice != null) ...[
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Text(notice!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white54)),
              ),
            ],
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.fingerprint),
              label: const Text('Reintentar'),
            ),
          ],
        ),
      ),
    );
  }
}
