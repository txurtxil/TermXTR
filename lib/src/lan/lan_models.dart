// lib/src/lan/lan_models.dart
//
// v2.99.0 — Modelos del escáner LAN.

class LanDevice {
  final String ip;
  String name;
  final List<int> openPorts;
  final Set<String> services; // etiquetas deducidas (SSH, RDP, SMB, HTTP...)
  final List<String> mdnsNames; // nombres publicados por mDNS
  bool added; // ya dado de alta como host SSH en esta sesión

  LanDevice({
    required this.ip,
    required this.name,
    List<int>? openPorts,
    Set<String>? services,
    List<String>? mdnsNames,
    this.added = false,
  })  : openPorts = openPorts ?? [],
        services = services ?? {},
        mdnsNames = mdnsNames ?? [];

  String get bestName => mdnsNames.isNotEmpty ? mdnsNames.first : name;

  /// Deducción burda de SO para el alta rápida (se puede editar luego).
  String get osGuess {
    if (openPorts.contains(3389) || (openPorts.contains(445) && openPorts.contains(135))) return 'windows';
    if (openPorts.contains(22) && !openPorts.contains(445)) return 'linux';
    if (openPorts.contains(548)) return 'apple';
    return 'generic';
  }
}
