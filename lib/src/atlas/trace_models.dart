// lib/src/atlas/trace_models.dart
// v2.45.0 Atlas - modelos de la traza WAN.

class TraceHop {
  final int hop;
  final String? ip;
  final int? ms;
  final String? ptr;
  String? country;
  String? city;
  String? isp;
  String? as;
  double? lat;
  double? lon;
  bool isLan;

  TraceHop(
      {required this.hop, this.ip, this.ms, this.ptr, this.isLan = false});

  bool get hasCoords =>
      lat != null && lon != null && (lat != 0.0 || lon != 0.0);

  Map<String, dynamic> toJson() => {
        'hop': hop,
        'ip': ip,
        'ms': ms,
        'ptr': ptr,
        'country': country,
        'city': city,
        'isp': isp,
        'as': as,
        'lat': lat,
        'lon': lon,
        'lan': isLan,
      };

  static TraceHop? fromJson(dynamic j) {
    if (j is! Map) return null;
    final h = TraceHop(
      hop: (j['hop'] ?? 0) as int,
      ip: j['ip'] as String?,
      ms: (j['ms'] as num?)?.toInt(),
      ptr: j['ptr'] as String?,
      isLan: (j['lan'] ?? false) as bool,
    );
    h.country = j['country'] as String?;
    h.city = j['city'] as String?;
    h.isp = j['isp'] as String?;
    h.as = j['as'] as String?;
    h.lat = (j['lat'] as num?)?.toDouble();
    h.lon = (j['lon'] as num?)?.toDouble();
    return h;
  }
}

class Trace {
  final DateTime ts;
  final String target;
  final List<TraceHop> hops;

  Trace({required this.ts, required this.target, required this.hops});

  // Firma de la ruta: cadena de IPs (o *). Dos firmas distintas = cambio.
  String get signature => hops.map((h) => h.ip ?? '*').join('|');

  Map<String, dynamic> toJson() => {
        'ts': ts.millisecondsSinceEpoch,
        'target': target,
        'hops': hops.map((h) => h.toJson()).toList(),
      };

  static Trace? fromJson(dynamic j) {
    if (j is! Map) return null;
    final list = (j['hops'] as List?) ?? const [];
    return Trace(
      ts: DateTime.fromMillisecondsSinceEpoch((j['ts'] ?? 0) as int),
      target: (j['target'] ?? '') as String,
      hops: list.map(TraceHop.fromJson).whereType<TraceHop>().toList(),
    );
  }
}
