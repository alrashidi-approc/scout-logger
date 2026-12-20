import '../detectors/stats.dart';

class ScanIncident {
  const ScanIncident({
    required this.metric,
    required this.startedAt,
    required this.endedAt,
    required this.peakZ,
  });

  final String metric;
  final DateTime startedAt;
  final DateTime endedAt;
  final double peakZ;
}

List<ScanIncident> findIncidents(
  List<({DateTime at, double value})> hours, {
  required String metric,
  double zMin = 4,
}) {
  if (hours.isEmpty) return const [];
  final ordered = [...hours]..sort((a, b) => a.at.compareTo(b.at));
  final flagged = <({DateTime at, double z})>[];
  for (final h in ordered) {
    final base = hourOfWeekBaseline(ordered, h.at);
    final mad = base.mad;
    final delta = (h.value - base.median).abs();
    double z;
    if (mad == 0) {
      z = delta == 0 ? 0 : zMin;
    } else {
      z = delta / (1.4826 * mad);
    }
    final drop = metric == 'volume' && h.value <= 0.3 * base.median;
    if (z >= zMin && (metric != 'volume' || drop || base.median == 0)) {
      flagged.add((at: h.at, z: z));
    }
  }
  if (flagged.isEmpty) return const [];

  final out = <ScanIncident>[];
  var start = flagged.first.at;
  var end = flagged.first.at;
  var peak = flagged.first.z;
  for (var i = 1; i < flagged.length; i++) {
    final gap = flagged[i].at.difference(end);
    if (gap <= const Duration(hours: 1)) {
      end = flagged[i].at;
      if (flagged[i].z > peak) peak = flagged[i].z;
    } else {
      out.add(ScanIncident(metric: metric, startedAt: start, endedAt: end.add(const Duration(hours: 1)), peakZ: peak));
      start = flagged[i].at;
      end = flagged[i].at;
      peak = flagged[i].z;
    }
  }
  out.add(ScanIncident(metric: metric, startedAt: start, endedAt: end.add(const Duration(hours: 1)), peakZ: peak));
  return out;
}
