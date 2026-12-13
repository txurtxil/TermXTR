import 'dart:io' show Platform;
import 'dart:async';
import '../monitor/ghost_settings.dart';
import '../monitor/ghost_config.dart';
import '../monitor/monitor_log.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:flutter/services.dart';
import 'package:flutter/scheduler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';

import '../storage/app_paths.dart';
import 'terminal_keybar.dart';
import 'global_history.dart';
import 'terminal_aliases.dart';
import '../atlas/atlas_screen.dart';
import '../atlas/antenas_screen.dart';
import '../atlas/reports_screen.dart';
import '../atlas/backup_screen.dart';
import '../monitor/map_screen.dart';
import '../ssh/ssh_server_screen.dart';
import '../atlas/linux_screen.dart';
import 'terminal_session.dart';
import 'keybar_config.dart';
import 'keybar_settings_screen.dart';
import 'clipboard_vault.dart';
import 'clipboard_vault_sheet.dart';
import 'selection_overlay_termux.dart';
import '../ssh/ssh_host.dart';
import '../ssh/ssh_hosts_service.dart';
import '../ssh/ssh_credentials_store.dart';
import '../ssh/hosts_screen.dart';
import '../lan/lan_scanner_screen.dart';
import '../sftp/sftp_browser_screen.dart';
import '../sftp/sftp_favorites_service.dart';
import '../security/app_lock.dart';
import '../backup/encrypted_backup.dart';

class TerminalScreen extends StatefulWidget {
  const TerminalScreen({super.key});
  @override
  State<TerminalScreen> createState() => _TerminalScreenState();
}

class _TerminalScreenState extends State<TerminalScreen> with WidgetsBindingObserver {
  final List<TerminalSession> _sessions = [];
  int _activeIndex = 0;
  static const int _maxSessions = 5;
  static String _appVersion = '';
  Future<void> _loadVersion() async {
    try {
      final p = await PackageInfo.fromPlatform();
      _appVersion = 'v${p.version}';
    } catch (_) {
      _appVersion = '';
    }
  }

  // Canal con el lado nativo para el widget de escritorio (XTR Hosts).
  static const MethodChannel _widgetCh = MethodChannel('xtr/widget');
  // Canal keep-alive: foreground service que mantiene el proceso (y las
  // sesiones SSH/SFTP hijas) vivo con la app en segundo plano.
  static const MethodChannel _keepAliveCh = MethodChannel('xtr/keepalive');

  List<KeyConfigItem> _keybarConfig = KeyCatalog.defaultConfig;
  final List<String> _logLines = [];
  double? _progress = 0.0;
  bool _spinning = false;
  bool _booting = true;
  bool _showHostsOnStartup = false;
  bool _keepAlive = true;
  bool _suggestionsEnabled = false;
  bool _locked = false;
  bool _lockEnabled = false;
  DateTime? _backgroundAt;
  String? _lockNotice;
  String? _error;

  // v2.13.12: clavados por IDENTIDAD de sesion, no por indice de pestana.
  // Antes putIfAbsent(i): al cerrar una pestana intermedia los indices
  // se desplazaban y las sesiones supervivientes heredaban el FocusNode y
  // el GlobalKey de OTRO — el overlay de seleccion hablaba con el
  // renderTerminal equivocado (clic arriba -> selecciona abajo) y el
  // desfase empeoraba tras cada ciclo cerrar/reconectar.
  final Map<TerminalSession, FocusNode> _focusNodes = {};
  final Map<TerminalSession, GlobalKey<TerminalViewState>> _viewKeys = {};
  final Set<TerminalSession> _sftpOpened = {};
  final Set<TerminalSession> _sftpOpen = {};

  double _fontSize = 12.0;
  static const double _minFont = 8.0;
  static const double _maxFont = 28.0;

  TerminalSession get _active => _sessions[_activeIndex];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadVersion().then((_) {
      if (mounted) setState(() {});
    });
    _boot();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _backgroundAt = DateTime.now();
    }
    if (state == AppLifecycleState.resumed) {
      final DateTime? bg = _backgroundAt;
      _backgroundAt = null;
      if (_lockEnabled && !_locked && bg != null &&
          DateTime.now().difference(bg) > const Duration(minutes: 2)) {
        setState(() { _locked = true; _lockNotice = null; });
        _tryUnlock();
      }
      Future.delayed(const Duration(milliseconds: 150), () {
        if (mounted) {
          _focusNodes[_active]?.requestFocus();
          SystemChannels.textInput.invokeMethod('TextInput.show');
        }
      });
    }
  }

  void _appendLog(String line, {bool spinning = false, double? progress}) {
    if (!mounted) return;
    setState(() {
      _logLines.add(line);
      _spinning = spinning;
      if (progress != null) _progress = progress;
    });
  }

  Future<void> _boot() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _showHostsOnStartup = prefs.getBool('showHostsOnStartup') ?? false;
      _suggestionsEnabled = prefs.getBool('cmdSuggestions') ?? false;
      TerminalSession.suggestionsEnabled = _suggestionsEnabled;
      // Keep-alive en 2o plano: por defecto ON. Sin un foreground service
      // Android mata el proceso al minimizar y las sesiones mueren con el
      // (el ServerAliveInterval no sirve si el proceso ya no existe).
      _keepAlive = prefs.getBool('keepAliveService') ?? true;
      // KeepAlive y widget son Android-only: en Windows no existe el canal
      // nativo (MissingPluginException) y el proceso no lo necesita.
      if (_keepAlive && Platform.isAndroid) {
        try { await _keepAliveCh.invokeMethod('start'); } catch (_) {}
      }

      _keybarConfig = await KeybarConfig.load();

      // v14.24: sin contenedor Debian — los datos viven en el almacenamiento
      // privado de la app y se migran desde el rootfs antiguo si existe.
      await AppPaths.init();
      await AppPaths.migrateLegacyData();
      await ClipboardVault.instance.loadFrom(AppPaths.base);
      await SshHostsService.instance.loadFrom(AppPaths.base);
      await SftpFavoritesService.instance.loadFrom(AppPaths.base);
      if (Platform.isAndroid) _initWidgetChannel();

      _lockEnabled = await AppLockService.instance.loadEnabled();
      await Future.delayed(const Duration(milliseconds: 300));
      if (!mounted) return;
      setState(() { _booting = false; _locked = _lockEnabled; });
      if (_locked) _tryUnlock();

    } catch (e) {
      if (!mounted) return;
      setState(() { _error = e.toString(); _booting = false; });
    }
  }

  Future<void> _tryUnlock() async {
    final AppLockResult r =
        await AppLockService.instance.authenticate('Desbloquea TermXTR');
    if (!mounted) return;
    if (r == AppLockResult.ok) {
      setState(() { _locked = false; _lockNotice = null; });
    } else if (r == AppLockResult.noBiometrics) {
      setState(() {
        _locked = false;
        _lockEnabled = false;
        _lockNotice = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Biometria no disponible: bloqueo desactivado')));
    } else {
      setState(() => _lockNotice = 'Autenticacion cancelada o fallida');
    }
  }

  void _addSession({bool initial = false}) {
    // Sin ghost local: 'nueva sesion' = conectar a un host SSH.
    _openHosts();
  }

  void _startActiveSession() {
    final s = _active;
    if (s.isStarted) return;
    s.start(columns: s.terminal.viewWidth, rows: s.terminal.viewHeight);
  }

  // v2.17.0: creacion de sesion factorizada (password guardada + hook de
  // cierre remoto). Devuelve null si se alcanzo el maximo de sesiones.
  Future<TerminalSession?> _createSession(SshHost host) async {
    if (_sessions.length >= _maxSessions) return null;
    // La contraseña guardada (Keystore) se inyecta en el cliente dartssh2;
    // el hack del fichero sshpass dentro del rootfs muere con el contenedor.
    String? pwd;
    final hasKey = host.keyPath != null && host.keyPath!.trim().isNotEmpty;
    if (!hasKey) {
      pwd = await SshCredentialsStore.readPassword(host.id);
      if (!mounted) return null;
    }
    final s = TerminalSession(host.name, sourceHost: host, password: pwd);
    // v2.17.0: si el shell remoto termina (exit) o la conexion cae, cerrar
    // la pestana automaticamente, a lo navegador.
    s.onHistoryRequest = () => _showGlobalHistory(s);
    s.onSessionEnded = () {
      final i = _sessions.indexOf(s);
      if (i >= 0 && mounted) _closeSession(i);
    };
    _sessions.add(s);
    return s;
  }

  // v2.17.0: multi-seleccion desde Hosts — abre todos en pestanas y
  // activa la primera; el resto arrancan al tocarlas (el switch ya
  // arranca sesiones perezosas).
  Future<void> _connectHosts(List<SshHost> hosts) async {
    TerminalSession? first;
    var opened = 0;
    for (final host in hosts) {
      final s = await _createSession(host);
      if (s == null) break;
      first ??= s;
      opened++;
    }
    if (opened == 0) { _toast('Máximo $_maxSessions sesiones'); return; }
    if (opened < hosts.length) {
      _toast('Abiertas $opened de ${hosts.length} (máximo $_maxSessions sesiones)');
    }
    setState(() => _activeIndex = _sessions.indexOf(first!));
    SchedulerBinding.instance.addPostFrameCallback((_) {
      WidgetsBinding.instance.endOfFrame.then((_) { if (mounted) _startActiveSession(); });
    });
  }

  Future<void> _connectToHost(SshHost host) async {
    final s = await _createSession(host);
    if (s == null) { _toast('Máximo $_maxSessions sesiones'); return; }
    setState(() => _activeIndex = _sessions.indexOf(s));
    SchedulerBinding.instance.addPostFrameCallback((_) {
      WidgetsBinding.instance.endOfFrame.then((_) { if (mounted) _startActiveSession(); });
    });
  }

  void _toggleSftp(TerminalSession s) {
    if (s.sourceHost == null) return;
    setState(() {
      if (_sftpOpen.remove(s)) return;
      _sftpOpened.add(s); _sftpOpen.add(s);
    });
  }

  /// v2.99.0 — Escáner LAN (descubrimiento + alta rápida de host).
  void _openLanScanner() {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => const LanScannerScreen(),
    ));
  }

  void _openHosts() {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => HostsScreen(
        rootfsPath: AppPaths.base,
        onConnect: (host) { Navigator.of(context).pop(); _connectToHost(host); },
        onConnectMany: (hosts) { Navigator.of(context).pop(); _connectHosts(hosts); },
        onOpenTerminalFromSftp: (host) { Navigator.of(context).popUntil((r) => r.isFirst); _connectToHost(host); },
      ),
    ));
  }

  void _switchTo(int index) {
    if (index == _activeIndex) return;
    setState(() => _activeIndex = index);
    SchedulerBinding.instance.addPostFrameCallback((_) {
      WidgetsBinding.instance.endOfFrame.then((_) { if (mounted) _startActiveSession(); });
    });
  }

  void _closeSession(int index) {
    final s = _sessions[index];
    // v2.13.12: soltar los objetos clavados por identidad (ver arriba).
    _focusNodes.remove(s)?.dispose();
    _viewKeys.remove(s);
    _sftpOpen.remove(s); _sftpOpened.remove(s); s.dispose();
    setState(() {
      _sessions.removeAt(index);
      if (_sessions.isNotEmpty && _activeIndex >= _sessions.length) _activeIndex = _sessions.length - 1;
    });
    if (_sessions.isEmpty) _openHosts();
  }

  void _changeFont(double delta) { setState(() { _fontSize = (_fontSize + delta).clamp(_minFont, _maxFont); }); }

  Future<bool> _copyWithVerify(String text) async {
    // v2.37.0: en Windows Clipboard.setData falla en silencio si el
    // portapapeles esta bloqueado (CLIPBRD_E_CANT_OPEN): reintenta y
    // VERIFICA leyendo de vuelta antes de dar el copia por buena.
    for (var i = 0; i < 4; i++) {
      try {
        await Clipboard.setData(ClipboardData(text: text));
        final back = await Clipboard.getData(Clipboard.kTextPlain).timeout(
            const Duration(milliseconds: 600),
            onTimeout: () => null);
        if (back?.text == text) return true;
      } catch (_) {}
      await Future.delayed(Duration(milliseconds: 100 * (i + 1)));
    }
    return false;
  }

  void _copySelection() {
    // v2.10.2: copiar YA NO borra la seleccion (como Termux): permite
    // re-copiar o ampliar y copiar de nuevo; se limpia tocando fuera o
    // con la X de la barra. Feedback con nº de caracteres + haptico.
    final sel = _active.controller.selection;
    if (sel != null) {
      final text = _active.terminal.buffer.getText(sel);
      if (text.isNotEmpty) {
        _copyWithVerify(text).then((ok) {
          if (ok) {
            _toast('Copiado (${text.length} caracteres)');
          } else {
            unawaited(ClipboardVault.instance
                .copy(text, label: 'Copia (portapapeles bloqueado)'));
            _toast('Portapapeles bloqueado; copia guardada en la boveda');
          }
        });
        HapticFeedback.selectionClick();
      }
    }
  }
  
  void _copyEntireSession(TerminalSession s) {
    final buf = s.terminal.buffer;
    final base = buf.createAnchor(0, 0);
    final extent = buf.createAnchor(buf.viewWidth - 1, buf.height - 1);
    s.controller.setSelection(base, extent);
    final sel = s.controller.selection;
    if (sel != null) {
      final text = buf.getText(sel);
      if (text.isNotEmpty) {
        Clipboard.setData(ClipboardData(text: text));
        _toast('Sesión completa copiada');
      }
    }
    s.controller.clearSelection();
  }

  void _selectAll() {
    final buf = _active.terminal.buffer;
    final topAbsolute = (buf.height - buf.viewHeight - buf.scrollBack).clamp(0, buf.height - 1).toInt();
    final bottomAbsolute = (topAbsolute + buf.viewHeight - 1).clamp(0, buf.height - 1).toInt();
    final base = buf.createAnchor(0, topAbsolute);
    final extent = buf.createAnchor(buf.viewWidth - 1, bottomAbsolute);
    _active.controller.setSelection(base, extent);
  }

  // ── Widget de escritorio (XTR Hosts) ──────────────────────────────────

  /// Escucha los avisos del lado nativo y recoge la accion pendiente
  /// (fetch+clear atomico en "getPendingAction": sin duplicados).
  void _initWidgetChannel() {
    _widgetCh.setMethodCallHandler((call) async {
      if (call.method == 'onWidgetAction') await _consumeWidgetAction();
    });
    // Arranque en frio por click del widget.
    _consumeWidgetAction();
  }

  Future<void> _consumeWidgetAction() async {
    try {
      final Map<dynamic, dynamic>? action =
          await _widgetCh.invokeMethod<Map<dynamic, dynamic>>('getPendingAction');
      if (action != null) _handleWidgetAction(action);
    } catch (_) {}
  }

  void _handleWidgetAction(Map<dynamic, dynamic> action) {
    if (!mounted) return;
    final type = action['type']?.toString();
    final hostId = action['hostId']?.toString();
    if (hostId == null || hostId.isEmpty) return;
    final matches = SshHostsService.instance.hosts.where((h) => h.id == hostId);
    if (matches.isEmpty) {
      _toast('El host del widget ya no existe');
      return;
    }
    final host = matches.first;
    if (type == 'sftp') {
      final path = action['path']?.toString();
      Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => SftpBrowserScreen(
          host: host,
          rootfsPath: AppPaths.base,
          initialDir: (path != null && path.isNotEmpty) ? path : null,
          onOpenTerminal: (h) {
            Navigator.of(context).popUntil((r) => r.isFirst);
            _connectToHost(h);
          },
        ),
      ));
    } else {
      _connectToHost(host);
    }
  }

  // v2.17.1: rescate del portapapeles. Cuando el portapapeles del sistema
  // se queda bloqueado (otro proceso lo mantiene abierto: gestores de
  // portapapeles, CLIPBRD_E_CANT_OPEN en Windows...), Clipboard.getData
  // puede NO VOLVER NUNCA y la unica salida era cerrar la sesion y entrar
  // de nuevo. _resetClipboard() lo rescata: lectura con timeout corto,
  // reparacion empujando la ultima entrada de ClipboardVault al sistema y,
  // si tampoco responde, pegado directo desde el historial interno.
  bool _clipboardFallback = false;

  Future<void> _resetClipboard() async {
    String? sys;
    try {
      final data = await Future.any<ClipboardData?>([
        Clipboard.getData(Clipboard.kTextPlain),
        Future<ClipboardData?>.delayed(const Duration(seconds: 2), () => null),
      ]);
      sys = data?.text;
    } catch (_) {}

    if (sys != null && sys.isNotEmpty) {
      _clipboardFallback = false;
      _toast('Portapapeles responde (${sys.length} caracteres)');
      return;
    }

    final vault = ClipboardVault.instance;
    final entry = vault.history.isEmpty ? null : vault.history.first;
    if (entry == null) {
      _toast('Sin historial interno que rescatar');
      return;
    }
    final repaired = await vault.forceSystemClipboard(entry);
    if (repaired) {
      _clipboardFallback = false;
      _toast('Portapapeles reiniciado desde el historial (${entry.bytes} B)');
    } else {
      _clipboardFallback = true;
      _toast('Sistema no responde; pegando desde el historial interno');
    }
  }

  Future<void> _pasteClipboard() async {
    // v2.17.3: unica implementacion en _pasteInto (antes esta funcion y
    // la barra de seleccion/Utilidades pegaban por caminos distintos).
    await _pasteInto(_active);
  }

  // v2.17.3: UNICO camino de pegado (barra de seleccion, keybar y
  // Utilidades): timeout de 2 s al portapapeles del sistema (puede
  // quedarse colgado para siempre), bracketed paste via Terminal.paste
  // (multilinea sin ejecutar a medias, con fallback a textInput) y
  // rescate al historial interno si el sistema falla.
  Future<void> _pasteInto(TerminalSession s) async {
    if (_clipboardFallback) {
      final vault = ClipboardVault.instance;
      final entry = vault.history.isEmpty ? null : vault.history.first;
      if (entry == null) {
        _toast('Historial interno vacio');
        return;
      }
      _pasteText(s, entry.text);
      _toast('Pegado desde historial (${entry.text.length} caracteres)');
      return;
    }
    String? text;
    try {
      final data = await Future.any<ClipboardData?>([
        Clipboard.getData(Clipboard.kTextPlain),
        Future<ClipboardData?>.delayed(const Duration(seconds: 2), () => null),
      ]);
      text = data?.text;
    } catch (_) {}
    if (text != null && text.isNotEmpty) {
      _pasteText(s, text);
      _toast('Pegado (${text.length} caracteres)');
    } else if (ClipboardVault.instance.history.isNotEmpty) {
      _clipboardFallback = true;
      _toast('Portapapeles del sistema fallo; usando historial interno');
    } else {
      _toast('Portapapeles vacio');
    }
  }

  void _pasteText(TerminalSession s, String text) {
    try {
      s.terminal.paste(text);
    } catch (_) {
      s.terminal.textInput(text);
    }
  }

  void _toast(String msg) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 1)));
  }

  void _openKeybarSettings() {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => KeybarSettingsScreen(initial: _keybarConfig, onChanged: (newConfig) { setState(() => _keybarConfig = List.from(newConfig)); }),
    ));
  }

  void _showSettings() {
    showModalBottomSheet<void>(
      context: context, backgroundColor: const Color(0xFF1A1A1A),
      builder: (ctx) => SafeArea(
        child: StatefulBuilder(
          builder: (BuildContext context, StateSetter setModalState) {
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(leading: const Icon(Icons.keyboard, color: Colors.greenAccent), title: const Text('Configurar teclado', style: TextStyle(color: Colors.white)), subtitle: const Text('Mostrar, ocultar y reordenar teclas', style: TextStyle(color: Colors.white54)), onTap: () { Navigator.pop(ctx); _openKeybarSettings(); }),
                ListTile(leading: const Icon(Icons.content_paste_go, color: Colors.greenAccent), title: const Text('Portapapeles e historial', style: TextStyle(color: Colors.white)), subtitle: const Text('Clips guardados y texto de la sesion', style: TextStyle(color: Colors.white54)), onTap: () { Navigator.pop(ctx); _openClipboardVault(_active); }),
                ListTile(leading: const Icon(Icons.restart_alt, color: Colors.orangeAccent), title: const Text('Reiniciar portapapeles', style: TextStyle(color: Colors.white)), subtitle: const Text('Rescata el pegado si el sistema no responde', style: TextStyle(color: Colors.white54)), onTap: () { Navigator.pop(ctx); _resetClipboard(); }),
                ListTile(
                  leading: const Icon(Icons.format_size, color: Colors.greenAccent), title: const Text('Tamaño de fuente', style: TextStyle(color: Colors.white)), subtitle: Text('${_fontSize.toInt()} pt', style: const TextStyle(color: Colors.white54)),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    IconButton(icon: const Icon(Icons.remove, color: Colors.white), onPressed: () { _changeFont(-1); setModalState(() {}); }),
                    IconButton(icon: const Icon(Icons.add, color: Colors.white), onPressed: () { _changeFont(1); setModalState(() {}); }),
                  ]),
                ),
                SwitchListTile(
                  activeColor: Colors.greenAccent, secondary: const Icon(Icons.rocket_launch, color: Colors.amberAccent),
                  title: const Text('Arranque directo en Hosts', style: TextStyle(color: Colors.white)), subtitle: const Text('Abrir lista SSH/SFTP al iniciar', style: TextStyle(color: Colors.white54)),
                  value: _showHostsOnStartup,
                  onChanged: (bool value) async {
                    final prefs = await SharedPreferences.getInstance();
                    await prefs.setBool('showHostsOnStartup', value);
                    setState(() => _showHostsOnStartup = value);
                    setModalState(() => _showHostsOnStartup = value);
                  },
                ),
                SwitchListTile(
                  activeColor: Colors.greenAccent, secondary: const Icon(Icons.auto_awesome, color: Colors.amberAccent),
                  title: const Text('Sugerencias de comandos', style: TextStyle(color: Colors.white)), subtitle: const Text('Autocompletar con el historial del host (fish-style)', style: TextStyle(color: Colors.white54)),
                  value: _suggestionsEnabled,
                  onChanged: (bool value) async {
                    final prefs = await SharedPreferences.getInstance();
                    await prefs.setBool('cmdSuggestions', value);
                    TerminalSession.suggestionsEnabled = value;
                    setState(() => _suggestionsEnabled = value);
                    setModalState(() => _suggestionsEnabled = value);
                  },
                ),
                if (Platform.isAndroid)
                  SwitchListTile(
                    activeThumbColor: Colors.greenAccent, secondary: const Icon(Icons.fingerprint, color: Colors.greenAccent),
                    title: const Text('Bloquear app con biometria', style: TextStyle(color: Colors.white)), subtitle: const Text('Al arrancar, al volver tras 2 min y para el vault de claves', style: TextStyle(color: Colors.white54)),
                    value: _lockEnabled,
                    onChanged: (bool value) async {
                      if (value) {
                        final bool avail = await AppLockService.instance.biometricsAvailable();
                        if (!avail) {
                          if (ctx.mounted) {
                            ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(content: Text('Registra huella/face en Android primero')));
                          }
                          return;
                        }
                        final AppLockResult r = await AppLockService.instance.authenticate('Confirma para activar el bloqueo');
                        if (r != AppLockResult.ok) return;
                      }
                      await AppLockService.instance.setEnabled(value);
                      setState(() => _lockEnabled = value);
                      setModalState(() => _lockEnabled = value);
                    },
                  ),
                const ListTile(leading: Icon(Icons.lock_outline, color: Colors.greenAccent), title: Text('Backup cifrado', style: TextStyle(color: Colors.white)), subtitle: Text('Hosts, snippets e historial en un .xtrbak con contraseña', style: TextStyle(color: Colors.white54))),
                ListTile(leading: const Icon(Icons.upload_file, color: Colors.greenAccent), title: const Text('Exportar backup', style: TextStyle(color: Colors.white)), onTap: () { Navigator.pop(ctx); EncryptedBackupService.instance.exportFlow(context); }),
                ListTile(leading: const Icon(Icons.download, color: Colors.greenAccent), title: const Text('Importar backup', style: TextStyle(color: Colors.white)), subtitle: const Text('Fusiona sin borrar nada local', style: TextStyle(color: Colors.white54)), onTap: () { Navigator.pop(ctx); EncryptedBackupService.instance.importFlow(context); }),
                if (Platform.isAndroid)
                  SwitchListTile(
                    activeColor: Colors.greenAccent, secondary: const Icon(Icons.bolt, color: Colors.greenAccent),
                    title: const Text('Mantener sesiones en 2º plano', style: TextStyle(color: Colors.white)), subtitle: const Text('Servicio en primer plano + wake lock (notificación persistente)', style: TextStyle(color: Colors.white54)),
                    value: _keepAlive,
                    onChanged: (bool value) async {
                      final prefs = await SharedPreferences.getInstance();
                      await prefs.setBool('keepAliveService', value);
                      try { await _keepAliveCh.invokeMethod(value ? 'start' : 'stop'); } catch (_) {}
                      setState(() => _keepAlive = value);
                      setModalState(() => _keepAlive = value);
                    },
                  ),
                if (Platform.isAndroid)
                  ListTile(
                    leading: const Icon(Icons.battery_saver, color: Colors.orangeAccent),
                    title: const Text('Excluir de optimización de batería', style: TextStyle(color: Colors.white)),
                    subtitle: const Text('Evita que Android/Samsung mate la app en segundo plano', style: TextStyle(color: Colors.white54)),
                    onTap: () async {
                      try { await _keepAliveCh.invokeMethod('batterySettings'); } catch (_) {}
                    },
                  ),
                const SizedBox(height: 8),
              ],
            );
          },
        ),
      ),
    );
  }

  /// Portapapeles guardados (ClipboardVault): existía grabando desde hace
  /// versiones pero NO tenía entrada en ningún menú — quedó cableado aquí
  /// y en Utilidades en v14.22.
  /// v2.102.0: buscador de historial global (bottom-sheet, no pantalla).
  /// Al tocar una entrada se INSERTA en la linea actual sin enviar.
  void _showGlobalHistory(TerminalSession s) {
    showModalBottomSheet<void>(
      context: context, backgroundColor: const Color(0xFF1A1A1A),
      isScrollControlled: true,
      builder: (ctx) {
        String query = '';
        return StatefulBuilder(
          builder: (sheetCtx, setSheet) {
            return SafeArea(
              child: Padding(
                padding: EdgeInsets.only(bottom: MediaQuery.of(sheetCtx).viewInsets.bottom),
                child: SizedBox(
                  height: MediaQuery.of(sheetCtx).size.height * 0.6,
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                        child: TextField(
                          autofocus: true,
                          style: const TextStyle(color: Colors.white, fontFamily: 'monospace'),
                          decoration: const InputDecoration(
                            hintText: 'Buscar en el historial global…',
                            hintStyle: TextStyle(color: Colors.white38),
                            prefixIcon: Icon(Icons.history, color: Colors.greenAccent),
                            enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: Colors.white24)),
                            focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: Colors.greenAccent)),
                          ),
                          onChanged: (v) => setSheet(() => query = v),
                        ),
                      ),
                      Expanded(
                        child: FutureBuilder<List<GlobalHistoryEntry>>(
                          future: GlobalHistoryService.instance.search(query),
                          builder: (fbCtx, snap) {
                            if (!snap.hasData) {
                              return const Center(child: CircularProgressIndicator(color: Colors.greenAccent));
                            }
                            final items = snap.data!;
                            if (items.isEmpty) {
                              return const Center(child: Text('Sin resultados', style: TextStyle(color: Colors.white54)));
                            }
                            return ListView.builder(
                              itemCount: items.length,
                              itemBuilder: (itemCtx, i) {
                                final e = items[i];
                                final d = DateTime.fromMillisecondsSinceEpoch(e.ts);
                                final fecha = '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')} ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
                                return ListTile(
                                  dense: true,
                                  title: Text(e.cmd, style: const TextStyle(color: Colors.white, fontFamily: 'monospace', fontSize: 13), maxLines: 2, overflow: TextOverflow.ellipsis),
                                  subtitle: Text('${e.host} · $fecha', style: const TextStyle(color: Colors.white38, fontSize: 11)),
                                  onTap: () {
                                    Navigator.pop(ctx);
                                    s.insertLine(e.cmd);
                                  },
                                );
                              },
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _openClipboardVault(TerminalSession s) {
    showClipboardVault(
      context,
      recorder: s.recorder,
      sessionLabel: _sessions.length > 1 ? s.name : null,
    );
  }

  Widget _menuHeader(String label) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
    child: Align(
      alignment: Alignment.centerLeft,
      child: Text(label.toUpperCase(), style: const TextStyle(color: Colors.white38, fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 1.1)),
    ),
  );

  void _showQuickScripts(TerminalSession s) {
    showModalBottomSheet<void>(
      context: context, backgroundColor: const Color(0xFF1A1A1A),
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const ListTile(title: Text('Utilidades', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)), dense: true),
              const Divider(color: Colors.white24),
              _menuHeader('Portapapeles'),
              // v2.17.3: mismo camino de pegado que la barra de seleccion
              // y el keybar (feedback + bracketed paste + rescate).
              _scriptTile(ctx, s, 'Pegar', '', icon: Icons.paste, customAction: () { Navigator.pop(ctx); _pasteInto(s); }),
              _scriptTile(ctx, s, 'Copiar toda la sesión', '', icon: Icons.copy_all, customAction: () { Navigator.pop(ctx); _copyEntireSession(s); }),
              _scriptTile(ctx, s, 'Portapapeles guardados', '', icon: Icons.content_paste_go, customAction: () { Navigator.pop(ctx); _openClipboardVault(s); }),
              // v2.17.2: el rescate del portapapeles tambien en el menu rapido
              // de Utilidades (antes solo en ajustes); mismo _resetClipboard.
              _scriptTile(ctx, s, 'Reiniciar portapapeles', '', icon: Icons.restart_alt, customAction: () { Navigator.pop(ctx); _resetClipboard(); }),
              _menuHeader('Sesión'),
              _scriptTile(ctx, s, 'Autocompletar (Doble Tab)', '\t\t', icon: Icons.keyboard_tab),
              StatefulBuilder(
                builder: (sheetCtx, setSheet) => SwitchListTile(
                  activeColor: Colors.greenAccent,
                  secondary: const Icon(Icons.auto_awesome, color: Colors.amberAccent),
                  title: const Text('Sugerencias de comandos (fantasma)', style: TextStyle(color: Colors.white)),
                  subtitle: const Text('Autocompletar con el historial, difuminado junto al cursor', style: TextStyle(color: Colors.white54)),
                  value: _suggestionsEnabled,
                  onChanged: (bool value) async {
                    final prefs = await SharedPreferences.getInstance();
                    await prefs.setBool('cmdSuggestions', value);
                    TerminalSession.suggestionsEnabled = value;
                    setState(() => _suggestionsEnabled = value);
                    setSheet(() {});
                  },
                ),
              ),
              _scriptTile(ctx, s, 'Limpiar terminal (clear)', 'clear\n', icon: Icons.cleaning_services),
              _scriptTile(ctx, s, 'Reiniciar sesión actual', '', icon: Icons.restart_alt, customAction: () {
                Navigator.pop(ctx);
                s.restart(columns: s.terminal.viewWidth, rows: s.terminal.viewHeight);
              }),
              _menuHeader('Sistema'),
              _scriptTile(ctx, s, 'Espacio en disco (df -h)', 'df -h\n', icon: Icons.storage),
              _scriptTile(ctx, s, 'Memoria (free -h)', 'free -h\n', icon: Icons.bar_chart),
              // proot-safe: free lee /proc/meminfo (funciona); en cambio
              // `ip neigh` (netlink) y `ps/uptime` están capados en proot,
              // por eso ARP va por /proc y htop tiene fallback a top.
              _scriptTile(ctx, s, 'Tabla ARP (/proc/net/arp)', 'cat /proc/net/arp\n', icon: Icons.router),
              _scriptTile(ctx, s, 'Info de red (ip a)', 'ip a\n', icon: Icons.network_cell),
              _scriptTile(ctx, s, 'Mapeos de unidades (mount)', 'mount | column -t 2>/dev/null || mount\n', icon: Icons.usb),
              _scriptTile(ctx, s, 'Procesos activos (htop/top)', 'htop 2>/dev/null || top\n', icon: Icons.memory),
              _scriptTile(ctx, s, 'Atajos de shell…', '', icon: Icons.keyboard,
                  customAction: () {
                Navigator.pop(ctx);
                showAliasesManager(context);
              }),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  Widget _scriptTile(BuildContext ctx, TerminalSession s, String label, String cmd, {IconData? icon, VoidCallback? customAction}) {
    return ListTile(
      dense: true, leading: Icon(icon ?? Icons.code, color: Colors.lightBlueAccent, size: 20),
      title: Text(label, style: const TextStyle(color: Colors.white)),
      onTap: () {
        if (customAction != null) {
          customAction();
        } else {
          Navigator.pop(ctx);
          s.terminal.textInput(cmd);
        }
      },
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final n in _focusNodes.values) n.dispose();
    for (final s in _sessions) s.dispose();
    super.dispose();
  }

  Color _lineColor(String line) {
    if (line.contains('[ OK ]')) return Colors.greenAccent;
    if (line.contains('[ .. ]')) return Colors.amberAccent;
    if (line.contains('[ !! ]')) return Colors.orangeAccent;
    return Colors.white70;
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) return Scaffold(backgroundColor: Colors.black, body: SafeArea(child: Padding(padding: const EdgeInsets.all(16), child: SingleChildScrollView(child: Text('ERROR:\n$_error', style: const TextStyle(color: Colors.red, fontFamily: 'monospace'))))));
    if (_booting) return Scaffold(backgroundColor: Colors.black, body: SafeArea(child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [const Text('TermXTR · arranque', style: TextStyle(color: Colors.white38, fontFamily: 'monospace', fontSize: 12)), const SizedBox(height: 12), Expanded(child: ListView.builder(itemCount: _logLines.length, itemBuilder: (ctx, i) => Padding(padding: const EdgeInsets.symmetric(vertical: 1), child: Text(_logLines[i], style: TextStyle(color: _lineColor(_logLines[i]), fontFamily: 'monospace', fontSize: 13, height: 1.3))))), const SizedBox(height: 12), LinearProgressIndicator(value: _spinning ? null : _progress, backgroundColor: Colors.white10, color: Colors.greenAccent), const SizedBox(height: 8)]))));
    if (_locked) return AppLockScreen(onRetry: _tryUnlock, notice: _lockNotice);
    return Scaffold(backgroundColor: Colors.black, body: SafeArea(child: _sessions.isEmpty ? _emptyState() : _terminalView()));
  }

  Widget _emptyState() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.terminal, color: Colors.white38, size: 64),
          const SizedBox(height: 16),
          const Text('TermXTR', style: TextStyle(color: Colors.white70, fontSize: 20, fontFamily: 'monospace', fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          const Text('Sin sesiones activas', style: TextStyle(color: Colors.white38, fontSize: 13)),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _openHosts,
            icon: const Icon(Icons.dns_rounded),
            label: const Text('Conectar a un host'),
          ),
          const SizedBox(height: 28),
          const Text('HERRAMIENTAS', style: TextStyle(color: Colors.white24, fontSize: 11, fontFamily: 'monospace', letterSpacing: 2)),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              _toolShortcut(Icons.cell_tower, 'Antenas', () => Navigator.push(context, MaterialPageRoute(builder: (_) => const AntenasScreen()))),
              _toolShortcut(Icons.route, 'Ruta WAN', () => Navigator.push(context, MaterialPageRoute(builder: (_) => const AtlasScreen(initialView: 1)))),
              _toolShortcut(Icons.wifi_tethering, 'Escanear LAN', () => Navigator.push(context, MaterialPageRoute(builder: (_) => const AtlasScreen(autoOpen: 'scan')))),
              _toolShortcut(Icons.settings_ethernet, 'Inspector', () => Navigator.push(context, MaterialPageRoute(builder: (_) => const AtlasScreen(autoOpen: 'inspector')))),
              _toolShortcut(Icons.terminal, 'Sistema', () => Navigator.push(context, MaterialPageRoute(builder: (_) => LinuxScreen()))),
              _toolShortcut(Icons.hub, 'Grafo', () => Navigator.push(context, MaterialPageRoute(builder: (_) => MapScreen(hosts: SshHostsService.instance.hosts)))),
              _toolShortcut(Icons.picture_as_pdf, 'Informes', () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ReportsScreen()))),
              _toolShortcut(Icons.vpn_key, 'Servidor SSH', () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SshServerScreen()))),
              _toolShortcut(Icons.cloud_upload, 'Backup', () => Navigator.push(context, MaterialPageRoute(builder: (_) => const BackupScreen()))),
            ],
          ),
        ],
      ),
    );
  }

  Widget _toolShortcut(IconData icon, String label, VoidCallback onTap) {
    return ActionChip(
      avatar: Icon(icon, size: 18, color: Colors.tealAccent),
      label: Text(label, style: const TextStyle(color: Colors.white70, fontSize: 13)),
      backgroundColor: const Color(0xFF161618),
      side: const BorderSide(color: Colors.white12),
      onPressed: onTap,
    );
  }

  Widget _suggestionBar(TerminalSession s) {
    return GestureDetector(
      onTap: s.acceptSuggestion,
      child: Container(
        width: double.infinity,
        color: const Color(0xFF161618),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            Expanded(
              child: Text.rich(
                TextSpan(children: [
                  TextSpan(
                      text: s.currentLine,
                      style: const TextStyle(
                          color: Colors.white70,
                          fontFamily: 'monospace',
                          fontSize: 13)),
                  TextSpan(
                      text: s.suggestion!.substring(s.currentLine.length),
                      style: const TextStyle(
                          color: Colors.white30,
                          fontFamily: 'monospace',
                          fontSize: 13,
                          fontStyle: FontStyle.italic)),
                ]),
                overflow: TextOverflow.ellipsis,
                maxLines: 1,
              ),
            ),
            const SizedBox(width: 8),
            const Icon(Icons.keyboard_tab,
                size: 14, color: Colors.white30),
          ],
        ),
      ),
    );
  }

  Widget _terminalView() {
    return Column(
      children: [
        Container(
          color: const Color(0xFF1A1A1A), padding: const EdgeInsets.fromLTRB(6, 4, 6, 4),
          child: Row(
            children: [
              const SizedBox(width: 8),
              Expanded(child: Text('TermXTR $_appVersion', style: TextStyle(color: Colors.white70, fontSize: 14, fontFamily: 'monospace', fontWeight: FontWeight.bold))),
              IconButton(tooltip: 'Escáner LAN', onPressed: _openLanScanner, icon: const Icon(Icons.radar, color: Colors.tealAccent, size: 22)),
              IconButton(tooltip: 'Hosts SSH / SFTP', onPressed: _openHosts, icon: const Icon(Icons.dns_rounded, color: Colors.lightBlueAccent, size: 22)),
              if (_active.sourceHost != null) IconButton(tooltip: _sftpOpen.contains(_active) ? 'Volver a la shell' : 'SFTP de este host', onPressed: () => _toggleSftp(_active), icon: Icon(_sftpOpen.contains(_active) ? Icons.terminal : Icons.folder_open, color: Colors.amberAccent, size: 22)),
              // v2.39.0 — entrada visible al menu Utilidades (antes solo doble toque)
              if (_active.sourceHost != null) IconButton(tooltip: 'Utilidades (atajos, portapapeles…)', onPressed: () => _showQuickScripts(_active), icon: const Icon(Icons.construction_rounded, color: Colors.white70, size: 22)),
              if (_sessions.length < _maxSessions) IconButton(tooltip: 'Nueva sesión', onPressed: _addSession, icon: const Icon(Icons.add, color: Colors.greenAccent, size: 22)),
            ],
          ),
        ),
        Container(
          height: 38,
          color: const Color(0xFF121212),
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            itemCount: _sessions.length,
            itemBuilder: (context, i) {
              final s = _sessions[i];
              final isActive = i == _activeIndex;
              return GestureDetector(
                onTap: () => _switchTo(i),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(
                    color: isActive ? const Color(0xFF2A2A2A) : Colors.transparent,
                    border: Border(bottom: BorderSide(color: isActive ? Colors.lightBlueAccent : Colors.transparent, width: 2)),
                  ),
                  child: Row(
                    children: [
                      Icon(s.sourceHost != null ? Icons.dns_rounded : Icons.computer, size: 14, color: s.sourceHost != null ? Colors.lightBlueAccent : Colors.tealAccent),
                      const SizedBox(width: 8),
                      Text(s.name, style: TextStyle(color: isActive ? Colors.white : Colors.white54, fontSize: 13, fontWeight: isActive ? FontWeight.bold : FontWeight.normal)),
                      const SizedBox(width: 8),
                      GestureDetector(
                        onTap: () => _closeSession(i),
                        child: Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.1), shape: BoxShape.circle),
                          child: const Icon(Icons.close, size: 12, color: Colors.white70),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        Expanded(
          child: IndexedStack(
            index: _activeIndex,
            children: _sessions.asMap().entries.map((entry) {
              final i = entry.key; final s = entry.value;
              final focusNode = _focusNodes.putIfAbsent(s, () => FocusNode());
              final viewKey = _viewKeys.putIfAbsent(s, () => GlobalKey<TerminalViewState>());
              
              final terminalPane = GestureDetector(
                behavior: HitTestBehavior.translucent,
                onDoubleTap: () => _showQuickScripts(s),
                child: TermuxSelectionOverlay(
                  terminal: s.terminal, controller: s.controller, terminalViewKey: viewKey, scrollController: s.scrollController,
                  onCopy: _copySelection, onPaste: () => _pasteInto(s), onSelectAll: _selectAll,
                  child: TerminalView(s.terminal, key: viewKey, controller: s.controller, focusNode: focusNode, autofocus: true, backgroundOpacity: 1.0, deleteDetection: true, keyboardType: TextInputType.visiblePassword, hardwareKeyboardOnly: Platform.isWindows, // v2.9.0: en Windows el IME no entrega caracteres; fuerza listener de teclado fisico. En Android sigue false (teclado virtual por InputConnection).
                  padding: EdgeInsets.zero, // v2.17.3: sin insets de MediaQuery en el mapeo celdas/pixeles (teclado/nav bar ya no desplazan la seleccion)
                  scrollController: s.scrollController, textStyle: TerminalStyle(fontSize: _fontSize, fontFamily: 'monospace')),
                ),
              );

              if (s.sourceHost == null) return terminalPane;
              final sftpOpen = _sftpOpen.contains(s);
              final pane = Stack(
                children: [
                  Offstage(offstage: sftpOpen, child: terminalPane),
                  if (_sftpOpened.contains(s)) Offstage(offstage: !sftpOpen, child: SftpBrowserScreen(host: s.sourceHost!, rootfsPath: AppPaths.base, embedded: true, onOpenTerminal: (_) => setState(() => _sftpOpen.remove(s)))),
                  _GhostMeter(s: s),
                ],
              );
              // v2.13.10: sugerencia fantasma DENTRO del terminal, difuminada
              // junto al cursor (antes era una barra bajo el terminal, que
              // molestaba). Tocar el fantasma acepta la sugerencia.
              return ValueListenableBuilder<String?>(
                valueListenable: s.suggestionNotify,
                builder: (_, sug, __) {
                  final String? ghost = (!_suggestionsEnabled ||
                          sug == null ||
                          sug.isEmpty ||
                          s.currentLine.isEmpty ||
                          !sug.startsWith(s.currentLine))
                      ? null
                      : sug.substring(s.currentLine.length);
                  if (ghost == null || ghost.isEmpty) return pane;
                  final tp = TextPainter(
                    text: TextSpan(
                        text: 'M',
                        style: TextStyle(fontSize: _fontSize, fontFamily: 'monospace')),
                    textDirection: TextDirection.ltr,
                  )..layout();
                  final cw = tp.width;
                  const padL = 6.0;
                  const padT = 4.0;
                  final left = padL + s.terminal.buffer.cursorX * cw;
                  final top = padT + s.terminal.buffer.cursorY * tp.height;
                  return Stack(
                    children: [
                      pane,
                      Positioned(
                        left: left,
                        top: top,
                        child: GestureDetector(
                          onTap: () => s.acceptSuggestion(),
                          child: Container(
                            color: Colors.transparent,
                            padding: const EdgeInsets.symmetric(horizontal: 2),
                            child: Text(
                              ghost,
                              maxLines: 1,
                              overflow: TextOverflow.clip,
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.28),
                                fontFamily: 'monospace',
                                fontSize: _fontSize,
                                fontStyle: FontStyle.italic,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              );
            }).toList(),
          ),
        ),
        if (!_sftpOpen.contains(_active)) TerminalKeybar(terminal: _active.terminal, config: _active.sourceHost.osTag == 'windows' ? KeybarConfig.withWindowsRow(_keybarConfig) : _keybarConfig, onFontIncrease: () => _changeFont(1), onFontDecrease: () => _changeFont(-1), onMenu: _showSettings, onCopy: _copySelection, onPaste: _pasteClipboard, onHistory: () => _showGlobalHistory(_active)),
      ],
    );
  }
}


/// v2.21.1: SOMBRA FANTASMA arrastrable — se mueve con el dedo (arrastre
/// sobre el panel), doble toque vuelve arriba-derecha, posicion persistida
/// en GhostSettings. Resto intacto: metricas/dirs/sparklines/config/nitidez.
class _GhostMeter extends StatefulWidget {
  final dynamic s;
  const _GhostMeter({required this.s});
  @override
  State<_GhostMeter> createState() => _GhostMeterState();
}

class _GhostMeterState extends State<_GhostMeter> {
  Timer? _tFast;
  Timer? _tSlow;
  Timer? _pendingTimeout;
  Timer? _retryFast;
  Timer? _retrySlow;
  String _line = '';
  List<String> _dirs = const [];
  GhostCfg _cfg = GhostCfg();
  String _hostId = '';
  bool _dirsPending = true;
  final List<double> _loads = [];
  final List<double> _mems = [];
  // v2.21.1: posicion arrastrada (null = defecto arriba-derecha)
  double? _dx;
  double? _dy;

  @override
  void initState() {
    super.initState();
    GhostSettings.load();
    _loadPos();
    _loadCfg();
    _paintFromCaches();
    _pollFast();
    _pollSlow();
    _tFast = Timer.periodic(const Duration(seconds: 30), (_) => _pollFast());
    _tSlow = Timer.periodic(const Duration(minutes: 3), (_) => _pollSlow());
    _pendingTimeout = Timer(const Duration(minutes: 3), () {
      if (mounted) setState(() => _dirsPending = false);
    });
    GhostRefreshBus.n.addListener(_onBus);
  }

  Future<void> _loadPos() async {
    await GhostSettings.load();
    if (mounted) {
      setState(() {
        _dx = GhostSettings.posX;
        _dy = GhostSettings.posY;
      });
    }
  }

  void _onBus() {
    _paintFromCaches();
    _pollFast();
    _pollSlow();
  }

  Future<void> _loadCfg() async {
    try {
      final h = widget.s.sourceHost;
      final id = h?.id?.toString() ?? '';
      _hostId = id;
      if (id.isNotEmpty) {
        _cfg = await GhostConfigStore.forHost(id);
        if (mounted) setState(() {});
      }
    } catch (_) {}
  }

  Future<void> _paintFromCaches() async {
    try {
      final h = widget.s.sourceHost;
      final id = h?.id?.toString() ?? '';
      if (id.isEmpty) return;
      final mc = await GhostMetricCache.get(id);
      final String? dv = await widget.s.ghostDirsPreview();
      final bool hasFavs = await widget.s.hasGhostFavorites();
      if (!mounted) return;
      setState(() {
        if (mc != null && _line.isEmpty) _line = mc;
        if (dv != null) {
          _dirs = dv.split('\n').where((e) => e.trim().isNotEmpty).toList();
          _dirsPending = false;
        } else if (!hasFavs) {
          _dirsPending = false;
        }
      });
    } catch (_) {}
  }

  void _scheduleRetry() {
    _retryFast ??= Timer(const Duration(seconds: 2), () {
      _retryFast = null;
      _pollFast();
    });
    _retrySlow ??= Timer(const Duration(seconds: 2), () {
      _retrySlow = null;
      _pollSlow();
    });
  }

  @override
  void dispose() {
    _tFast?.cancel();
    _tSlow?.cancel();
    _pendingTimeout?.cancel();
    _retryFast?.cancel();
    _retrySlow?.cancel();
    GhostRefreshBus.n.removeListener(_onBus);
    super.dispose();
  }

  Future<void> _pollFast() async {
    try {
      final String? v = await widget.s.monitorGhostLine();
      if (!mounted) return;
      if (v == null) {
        _scheduleRetry();
        return;
      }
      final p = v.split('\n');
      final l1 = double.tryParse(p.isNotEmpty ? p[0] : '');
      final mm = p.length > 2 ? double.tryParse(p[2].replaceAll(',', '.')) : null;
      if (l1 != null) {
        _loads.add(l1);
        if (_loads.length > 40) _loads.removeAt(0);
      }
      if (mm != null) {
        _mems.add(mm);
        if (_mems.length > 40) _mems.removeAt(0);
      }
      if (v != _line) setState(() => _line = v);
      if (_hostId.isNotEmpty && p.length >= 3) {
        GhostMetricCache.put(_hostId, p[0], p[1], p[2]);
      }
      final String? dv = await widget.s.ghostDirsPreview();
      if (mounted && dv != null) {
        setState(() {
          _dirs = dv.split('\n').where((e) => e.trim().isNotEmpty).toList();
          _dirsPending = false;
        });
      }
    } catch (_) {
      _scheduleRetry();
    }
  }

  Future<void> _pollSlow() async {
    try {
      final String? v = await widget.s.monitorGhostDirs();
      if (!mounted) return;
      if (v == null) {
        _scheduleRetry();
        return;
      }
      setState(() {
        _dirs = v.split('\n').where((e) => e.trim().isNotEmpty).toList();
        _dirsPending = false;
      });
    } catch (_) {
      _scheduleRetry();
    }
  }

  // v2.21.1: arrastre
  void _ensureDragPos() {
    if (_dx != null) return;
    try {
      final rb = context.findRenderObject() as RenderBox?;
      if (rb == null) return;
      final tl = rb.localToGlobal(Offset.zero);
      final scr = MediaQuery.of(context).size;
      _dx = tl.dx.clamp(0.0, scr.width - 48);
      _dy = tl.dy.clamp(0.0, scr.height - 48);
    } catch (_) {}
  }

  static String _spark(List<double> vals) {
    if (vals.length < 2) return '';
    const ch = '▁▂▃▄▅▆▇█';
    final lo = vals.reduce((a, b) => a < b ? a : b);
    final hi = vals.reduce((a, b) => a > b ? a : b);
    if (hi == lo) return ch[0] * vals.length;
    final take = vals.length > 24 ? vals.sublist(vals.length - 24) : vals;
    return take
        .map((v) => ch[((v - lo) / (hi - lo) * 7.999).clamp(0, 7).floor()])
        .join();
  }

  @override
  Widget build(BuildContext context) {
    if (_line.isEmpty && _dirs.isEmpty && !_dirsPending) {
      return const SizedBox.shrink();
    }
    final parts = _line.split('\n');
    final load = parts.isNotEmpty ? parts[0] : '?';
    final disk = parts.length > 1 ? parts[1] : '?';
    final mem = parts.length > 2 ? parts[2] : '?';
    final op = GhostSettings.opacity;
    final rows = <Widget>[];
    final chips = <String>[
      if (_cfg.showLoad) '⚡ $load',
      if (_cfg.showDisk) '▣ $disk',
      if (_cfg.showMem) '▥ ${mem}%',
    ];
    if (chips.isNotEmpty) {
      rows.add(Text(chips.join('  '),
          style: TextStyle(
              color: Colors.white.withValues(alpha: op),
              fontSize: 10 * GhostSettings.scale,
              fontFamily: 'monospace')));
    }
    if (_dirs.isEmpty && _dirsPending && _cfg.showDirs) {
      rows.add(Text('⏳ midiendo carpetas...',
          style: TextStyle(
              color: Colors.white.withValues(alpha: op * 0.7),
              fontSize: 9 * GhostSettings.scale,
              fontFamily: 'monospace')));
    }
    for (final d in _dirs) {
      final p = d.split('\t');
      if (p.length == 3 && p[0] == 'u') {
        final ok = p[2] == 'active';
        rows.add(Text('${ok ? 'ok' : 'KO'} ${p[1]}',
            style: TextStyle(
                color: Colors.white.withValues(alpha: ok ? op * 0.85 : op),
                fontSize: 9 * GhostSettings.scale,
                fontFamily: 'monospace')));
      } else if (_cfg.showDirs && p.length >= 2) {
        rows.add(Text('${p[0]} ${p[1]}',
            style: TextStyle(
                color: Colors.white.withValues(alpha: op * 0.85),
                fontSize: 9 * GhostSettings.scale,
                fontFamily: 'monospace')));
      }
    }
    if (_cfg.showSparks) {
      final spLoad = _spark(_loads);
      final spMem = _spark(_mems);
      if (spLoad.isNotEmpty) {
        rows.add(Text('carga $spLoad',
            style: TextStyle(
                color: Colors.white.withValues(alpha: op * 0.75),
                fontSize: 8 * GhostSettings.scale,
                fontFamily: 'monospace')));
      }
      if (spMem.isNotEmpty) {
        rows.add(Text('mem   $spMem',
            style: TextStyle(
                color: Colors.white.withValues(alpha: op * 0.75),
                fontSize: 8 * GhostSettings.scale,
                fontFamily: 'monospace')));
      }
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    final panel = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanUpdate: (d) {
        _ensureDragPos();
        setState(() {
          _dx = (_dx ?? 0) + d.delta.dx;
          _dy = (_dy ?? 4) + d.delta.dy;
          if (_dx! < 0) _dx = 0;
          if (_dy! < 0) _dy = 0;
        });
      },
      onPanEnd: (_) => GhostSettings.setPos(_dx, _dy),
      onDoubleTap: () {
        setState(() {
          _dx = null;
          _dy = null;
        });
        GhostSettings.setPos(null, null);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: op * 0.55),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisSize: MainAxisSize.min,
            children: rows),
      ),
    );
    if (_dx == null || _dy == null) {
      return Positioned(top: 4, right: 8, child: panel);
    }
    return Positioned(left: _dx!, top: _dy!, child: panel);
  }
}
