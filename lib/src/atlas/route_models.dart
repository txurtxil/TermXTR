// lib/src/atlas/route_models.dart
// v2.71.0 Atlas - puntos de ruta (GPS + celda servidora) y export GPX.

class RoutePoint {
  final double lat, lon;
  final int ts;
  final String cellKey;
  final int dbm;
  final int pingMs;
  const RoutePoint(
      {required this.lat,
      required this.lon,
      required this.ts,
      required this.cellKey,
      required this.dbm, this.pingMs = -1});

  Map<String, dynamic> toJson() =>
      {'lat': lat, 'lon': lon, 'ts': ts, 'cell': cellKey, 'dbm': dbm, 'pingMs': pingMs};
}

// GPX 1.1 estandar: trkpt con extensiones <cell> y <dbm>.
String buildGpx(String name, List<RoutePoint> pts) {
  final b = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
    ..writeln(
        '<gpx version="1.1" creator="TermXTR Atlas" xmlns="http://www.topografix.com/GPX/1/1">')
    ..writeln('<metadata><name>$name</name></metadata>')
    ..writeln('<trk><name>$name</name><trkseg>');
  for (final p in pts) {
    final t = DateTime.fromMillisecondsSinceEpoch(p.ts).toUtc().toIso8601String();
    b.writeln(
        '<trkpt lat="${p.lat}" lon="${p.lon}"><time>$t</time><extensions><cell>${p.cellKey}</cell><dbm>${p.dbm}</dbm><pingMs>${p.pingMs}</pingMs></extensions></trkpt>');
  }
  b.writeln('</trkseg></trk></gpx>');
  return b.toString();
}
