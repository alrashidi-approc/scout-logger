import 'dart:math';

import 'package:scout_models/scout_models.dart';

import '../detectors/stats.dart';
import '../patterns/journey_event.dart';

class NoiseObs {
  const NoiseObs({
    required this.token,
    required this.day,
    required this.bad,
    required this.continued,
  });

  final String token;
  final String day;
  final bool bad;
  final bool continued;
}

class NoiseSuggestion {
  const NoiseSuggestion({
    required this.token,
    required this.daysShare,
    required this.cv,
    required this.lift,
    required this.liftCiLow,
    required this.liftCiHigh,
    required this.noResponse,
  });

  final String token;
  final double daysShare;
  final double cv;
  final double lift;
  final double liftCiLow;
  final double liftCiHigh;
  final bool noResponse;
}

List<NoiseSuggestion> suggestNoise(
  List<NoiseObs> rows, {
  required JourneyContext ctx,
  required int windowDays,
}) {
  if (rows.isEmpty || windowDays <= 0) return const [];
  final byToken = <String, List<NoiseObs>>{};
  for (final r in rows) {
    byToken.putIfAbsent(r.token, () => []).add(r);
  }
  final overallBad = rows.where((r) => r.bad).length;
  final overallRate = rows.isEmpty ? 0.0 : overallBad / rows.length;
  final out = <NoiseSuggestion>[];

  for (final e in byToken.entries) {
    final token = e.key;
    if (!_suggestable(token)) continue;
    if (_alreadyExpected(token, ctx)) continue;
    final hits = e.value;
    final days = {for (final h in hits) h.day};
    final daysShare = days.length / windowDays;
    if (daysShare < 0.8) continue;

    final daily = <String, int>{};
    for (final h in hits) {
      daily[h.day] = (daily[h.day] ?? 0) + 1;
    }
    final counts = daily.values.map((n) => n.toDouble()).toList();
    final mean = counts.fold<double>(0, (a, b) => a + b) / counts.length;
    final variance = counts.fold<double>(0, (a, b) => a + (b - mean) * (b - mean)) / counts.length;
    final cv = mean == 0 ? 0.0 : sqrt(variance) / mean;
    if (cv > 0.5) continue;

    final continued = hits.where((h) => h.continued).length / hits.length;
    if (continued < 1) continue;

    final badX = hits.where((h) => h.bad).length;
    final rateX = badX / hits.length;
    final lift = overallRate == 0 ? 1.0 : rateX / overallRate;
    final ci = wilsonInterval(badX, hits.length);
    final liftLow = overallRate == 0 ? 1.0 : ci.low / overallRate;
    final liftHigh = overallRate == 0 ? 1.0 : ci.high / overallRate;
    if (!(liftLow <= 1 && liftHigh >= 1)) continue;
    if ((lift - 1).abs() > 0.1) continue;

    final noResponse = token.startsWith('fail:') &&
        (token.contains('timeout') || token.contains('no_response') || token.contains('no-response'));
    out.add(NoiseSuggestion(
      token: token,
      daysShare: daysShare,
      cv: cv,
      lift: lift,
      liftCiLow: liftLow,
      liftCiHigh: liftHigh,
      noResponse: noResponse,
    ));
  }
  return out;
}

bool _suggestable(String token) =>
    token.startsWith('http:') || token.startsWith('fail:') || token.startsWith('err:');

bool _alreadyExpected(String token, JourneyContext ctx) {
  final http = RegExp(r'^http:(\S+) (\S+):(\d+|4xx|5xx)$').firstMatch(token);
  if (http != null) {
    final status = int.tryParse(http.group(3)!);
    return isExpectedByProject(
      rules: ctx.expected,
      ignoredEndpoints: ctx.ignoredEndpoints,
      ignoredStatusCodes: ctx.ignoredStatusCodes,
      faultOverrides: ctx.faultOverrides,
      method: http.group(1),
      url: http.group(2),
      status: status,
      hasResponse: true,
    );
  }
  final fail = RegExp(r'^fail:(\S+) (\S+):(\S+)$').firstMatch(token);
  if (fail != null) {
    return isExpectedByProject(
      rules: ctx.expected,
      ignoredEndpoints: ctx.ignoredEndpoints,
      ignoredStatusCodes: ctx.ignoredStatusCodes,
      faultOverrides: ctx.faultOverrides,
      method: fail.group(1),
      url: fail.group(2),
      hasResponse: false,
      failureKind: fail.group(3),
    );
  }
  return false;
}
