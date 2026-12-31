import 'dart:convert';

import 'package:scout_models/scout_models.dart';

import '../detectors/detector.dart';
import '../detectors/stats.dart';
import 'journey_event.dart';

class AggregateGroup {
  const AggregateGroup({
    required this.scope,
    required this.numerator,
    required this.denominator,
    this.baselineNumerator = 0,
    this.baselineDenominator = 0,
    this.metric,
    this.baselineMetric,
    this.examples = const [],
    this.sessions = 0,
  });

  final Map<String, String> scope;
  final int numerator;
  final int denominator;
  final int baselineNumerator;
  final int baselineDenominator;
  final double? metric;
  final double? baselineMetric;
  final List<String> examples;
  final int sessions;
}

class AggregateInput {
  const AggregateInput({
    required this.now,
    required this.coldStart,
    required this.groups,
    this.countMinBaseline = 0,
  });

  final DateTime now;
  final bool coldStart;
  final List<AggregateGroup> groups;
  final int countMinBaseline;
}

List<Detection> evaluateAggregate(PatternDef pattern, AggregateInput input, JourneyContext ctx) {
  if (pattern.status == 'disabled' || pattern.status == 'candidate') return const [];
  if (pattern.kind == 'plugin' || pattern.family == 'journey') return const [];
  final window = pattern.windows.isEmpty ? '1h' : pattern.windows.first;
  final windowDur = _window(window);
  final windowStart = input.now.subtract(windowDur);
  final out = <Detection>[];
  for (final group in input.groups) {
    final detection = _evaluateGroup(pattern, input, group, window, windowStart);
    if (detection != null) out.add(detection);
  }
  return out;
}

List<Detection> evaluateJourneyFindings({
  required PatternDef pattern,
  required AggregateInput input,
  required JourneyContext ctx,
}) {
  if (pattern.family != 'journey' || pattern.status == 'disabled' || pattern.status == 'candidate') return const [];
  return evaluateAggregate(
    PatternDef(
      id: pattern.id,
      version: pattern.version,
      family: 'aggregate',
      kind: 'aggregate.ratio',
      status: pattern.status,
      origin: pattern.origin,
      title: pattern.title,
      titleEn: pattern.titleEn,
      titleAr: pattern.titleAr,
      hintEn: pattern.hintEn,
      hintAr: pattern.hintAr,
      actionEn: pattern.actionEn,
      actionAr: pattern.actionAr,
      groupBy: pattern.groupBy,
      windows: pattern.windows,
      minSample: pattern.minSample,
      coldStart: pattern.coldStart,
      baseline: pattern.baseline,
      trigger: pattern.trigger,
      severity: pattern.severity,
      dedupe: pattern.dedupe,
      raw: pattern.raw,
    ),
    input,
    ctx,
  );
}

Detection? _evaluateGroup(
  PatternDef pattern,
  AggregateInput input,
  AggregateGroup group,
  String window,
  DateTime windowStart,
) {
  final minDen = _int(pattern.minSample['denominator'] ?? pattern.minSample['exposure'], 50);
  final minSessions = _int(pattern.minSample['sessions'], 0);
  final countDown = pattern.kind == 'aggregate.count' && (pattern.trigger['direction']?.toString() ?? 'up') == 'down';
  if (countDown) {
    final passed = input.countMinBaseline > 0 ? input.countMinBaseline : minDen;
    final minBaseline = passed > minDen ? passed : minDen;
    if (group.baselineNumerator < minBaseline || group.baselineNumerator <= 0) return null;
    if (group.numerator >= group.baselineNumerator) return null;
  } else if (group.denominator < minDen) {
    return null;
  }
  if (minSessions > 0 && group.sessions > 0 && group.sessions < minSessions) return null;

  final direction = pattern.trigger['direction']?.toString() ?? 'up';
  final ratio = group.baselineNumerator <= 0 ? 1.0 : group.numerator / group.baselineNumerator;
  if (countDown && ratio >= 1) return null;
  final value = countDown
      ? ratio
      : pattern.kind == 'aggregate.quantile'
          ? (group.metric ?? 0)
          : (group.denominator == 0 ? 0.0 : group.numerator / group.denominator);
  final baseline = pattern.kind == 'aggregate.quantile'
      ? (group.baselineMetric ?? 0)
      : (group.baselineDenominator == 0 ? 0.0 : group.baselineNumerator / group.baselineDenominator);

  if (input.coldStart) {
    final coldMin = _num(pattern.coldStart['minValue'] ?? pattern.coldStart['minShare'], 0.3);
    final coldDen = _int(pattern.coldStart['minDenominator'] ?? pattern.coldStart['minSessions'], minDen);
    if (group.denominator < coldDen && group.sessions < coldDen) return null;
    if (direction == 'down') {
      final ratio = baseline <= 0 ? 1.0 : value / (pattern.kind == 'aggregate.count' ? (group.baselineNumerator == 0 ? 1 : group.baselineNumerator) : baseline);
      final current = pattern.kind == 'aggregate.count'
          ? (group.baselineNumerator == 0 ? 1.0 : group.numerator / group.baselineNumerator)
          : ratio;
      if (current > coldMin) return null;
    } else if (value < coldMin) {
      return null;
    }
  } else {
    final minValue = _num(pattern.trigger['minValue'], 0);
    final minLift = _num(pattern.trigger['minLift'], 0);
    final minDelta = _num(pattern.trigger['minDelta'], 0);
    if (direction == 'down') {
      final share = group.baselineNumerator == 0 ? 1.0 : group.numerator / group.baselineNumerator;
      if (share > minValue) return null;
    } else {
      if (minValue > 0 && value < minValue) return null;
      final lift = baseline <= 0 ? (value > 0 ? 999.0 : 0.0) : value / baseline;
      if (minLift > 0 && lift < minLift) return null;
      if (minDelta > 0 && (value - baseline) < minDelta) return null;
      final test = pattern.trigger['test']?.toString();
      final pMax = _num(pattern.trigger['pMax'], 0.01);
      if (test == 'two_proportion' && group.baselineDenominator > 0) {
        final p = twoProportionP(
          successA: group.numerator,
          nA: group.denominator,
          successB: group.baselineNumerator,
          nB: group.baselineDenominator,
        );
        if (p > pMax) return null;
      } else if (test == 'poisson') {
        final lambda = baseline * group.denominator;
        if (poissonTail(group.numerator, lambda <= 0 ? 0.0001 : lambda) > pMax) return null;
      }
    }
  }

  final lift = baseline <= 0 ? (value > 0 ? 999.0 : 0.0) : value / baseline;
  final vars = <String, String>{
    ...group.scope,
    'sessions': '${group.sessions > 0 ? group.sessions : group.numerator}',
    'share': value.toStringAsFixed(2),
    'percent': '${(value * 100).round()}',
    'observed': '${group.numerator}',
    'expected': '${countDown ? group.baselineNumerator : baseline}',
    'baselineShare': baseline.toStringAsFixed(2),
    'window': window,
    'method': group.scope['method'] ?? group.scope['network.method'] ?? '',
    'route': group.scope['route'] ?? group.scope['network.route'] ?? '',
    'screen': group.scope['screen'] ?? '',
    'country': group.scope['country'] ?? '',
  };
  if (countDown) {
    final pct = int.tryParse(vars['percent'] ?? '') ?? 100;
    if (pct > 30) return null;
  }
  final fingerprint = _dedupeKey(pattern, group.scope);
  return Detection(
    detector: pattern.id,
    fingerprint: fingerprint,
    title: _fill(pattern.titleEn.isEmpty ? pattern.title : pattern.titleEn, vars),
    severity: _severity(pattern, group, countDown ? (1 - ratio).clamp(0, 1) : value),
    windowStart: windowStart,
    windowEnd: input.now,
    payload: {
      'signal': {
        'metric': pattern.kind,
        'value': value,
        'baseline': baseline,
        'lift': lift,
        'window': window,
        'before': countDown ? group.baselineNumerator : baseline,
        'after': countDown ? group.numerator : value,
        if (countDown) 'observed': group.numerator,
        if (countDown) 'expected': group.baselineNumerator,
        if (countDown) 'ratio': ratio,
        if (countDown && group.scope['hour'] != null) 'hour': group.scope['hour'],
      },
      'impact': {
        'sessions': group.sessions > 0 ? group.sessions : group.numerator,
        'exposure': group.denominator,
        'share': value,
      },
      'scope': group.scope,
      'examples': group.examples.take(3).toList(),
      'hint': _fill(pattern.hintEn, vars),
      'action': _fill(pattern.actionEn, vars),
      'title_en': _fill(pattern.titleEn.isEmpty ? pattern.title : pattern.titleEn, vars),
      'title_ar': _fill(pattern.titleAr, vars),
      'hint_en': _fill(pattern.hintEn, vars),
      'hint_ar': _fill(pattern.hintAr, vars),
      'action_en': _fill(pattern.actionEn, vars),
      'action_ar': _fill(pattern.actionAr, vars),
      'defHash': _defHash(pattern),
      'learning': input.coldStart,
      'patternId': pattern.id,
      'patternVer': pattern.version,
    },
  );
}

String _dedupeKey(PatternDef pattern, Map<String, String> scope) {
  final keys = pattern.dedupe['key'] is List ? [for (final k in pattern.dedupe['key'] as List) k.toString()] : pattern.groupBy;
  if (keys.isEmpty) return pattern.id;
  return [for (final k in keys) scope[k] ?? scope[_alias(k)] ?? ''].join('|');
}

String _alias(String key) => switch (key) {
      'network.method' => 'method',
      'network.route' => 'route',
      'method' => 'network.method',
      'route' => 'network.route',
      _ => key,
    };

String _severity(PatternDef pattern, AggregateGroup group, double share) {
  final sessions = group.sessions > 0 ? group.sessions : group.numerator;
  for (final rule in pattern.severity) {
    if (rule['critical'] == true) continue;
    final minS = _int(rule['minSessions'], 0);
    final minShare = _num(rule['minShare'], 0);
    if (sessions >= minS && share >= minShare) return rule['level']?.toString() ?? 'low';
  }
  return 'low';
}

String _fill(String template, Map<String, String> vars) {
  var out = template;
  for (final e in vars.entries) {
    out = out.replaceAll('{{${e.key}}}', e.value);
  }
  return out;
}

String _defHash(PatternDef pattern) => jsonEncode(pattern.raw).hashCode.toRadixString(16);

Duration _window(String raw) {
  if (raw.endsWith('h')) return Duration(hours: int.tryParse(raw.substring(0, raw.length - 1)) ?? 1);
  if (raw.endsWith('d')) return Duration(days: int.tryParse(raw.substring(0, raw.length - 1)) ?? 1);
  if (raw.endsWith('m')) return Duration(minutes: int.tryParse(raw.substring(0, raw.length - 1)) ?? 60);
  return const Duration(hours: 1);
}

int _int(Object? v, int fallback) => v is num ? v.toInt() : int.tryParse('$v') ?? fallback;
double _num(Object? v, double fallback) => v is num ? v.toDouble() : double.tryParse('$v') ?? fallback;
