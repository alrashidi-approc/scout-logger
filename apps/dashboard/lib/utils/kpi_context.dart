import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Shared KPI meaning rules (good / watch / bad) — one place for Home colors.
enum KpiTone { good, watch, bad, neutral }

enum KpiDeltaUnit { percent, points }

class KpiMeaning {
  const KpiMeaning({
    required this.tone,
    required this.usual,
    required this.soWhat,
  });

  final KpiTone tone;
  final String usual;
  final String soWhat;

  Color get color => switch (tone) {
        KpiTone.good => AppTheme.success,
        KpiTone.watch => AppTheme.warning,
        KpiTone.bad => AppTheme.error,
        KpiTone.neutral => AppTheme.primary,
      };
}

/// Format delta for the badge. Null → no comparison yet.
String? formatKpiDelta(double? delta, {KpiDeltaUnit unit = KpiDeltaUnit.percent}) {
  if (delta == null) return null;
  final abs = delta.abs();
  final body = abs >= 10 ? abs.toStringAsFixed(0) : abs.toStringAsFixed(1);
  final suffix = unit == KpiDeltaUnit.points ? 'pp' : '%';
  if (delta > 0) return '▲ $body$suffix';
  if (delta < 0) return '▼ $body$suffix';
  return '● 0$suffix';
}

/// Central rules for Home KPIs.
KpiMeaning kpiMeaning({
  required String id,
  required num? value,
  double? delta,
}) {
  switch (id) {
    case 'crashFree':
      final v = value?.toDouble() ?? 100;
      if (v >= 99.5) {
        return const KpiMeaning(tone: KpiTone.good, usual: 'usual ≥ 99.5%', soWhat: 'Sessions look stable');
      }
      if (v >= 98) {
        return const KpiMeaning(tone: KpiTone.watch, usual: 'target ≥ 99.5%', soWhat: 'Crash-free dipped — check new crashes');
      }
      return const KpiMeaning(tone: KpiTone.bad, usual: 'target ≥ 99.5%', soWhat: 'Crash-free is low — open crashes');
    case 'errorRate':
      final v = value?.toDouble() ?? 0;
      if (v <= 2) {
        return const KpiMeaning(tone: KpiTone.good, usual: 'usual ≤ 2%', soWhat: 'Error rate in a healthy band');
      }
      if (v <= 5) {
        return const KpiMeaning(tone: KpiTone.watch, usual: 'target ≤ 2%', soWhat: 'Error rate elevated — scan failing endpoints');
      }
      return const KpiMeaning(tone: KpiTone.bad, usual: 'target ≤ 2%', soWhat: 'Error rate is high — triage open issues');
    case 'needsAttention':
      final v = value?.toInt() ?? 0;
      if (v == 0) {
        return const KpiMeaning(tone: KpiTone.good, usual: 'target 0 open', soWhat: 'Nothing queued for triage');
      }
      if (v <= 5) {
        return const KpiMeaning(tone: KpiTone.watch, usual: 'keep under 5', soWhat: 'A few issues need a look');
      }
      return const KpiMeaning(tone: KpiTone.bad, usual: 'keep under 5', soWhat: 'Backlog growing — open Needs attention');
    case 'newSinceRelease':
      final v = value?.toInt() ?? 0;
      if (v == 0) {
        return const KpiMeaning(tone: KpiTone.good, usual: 'target 0 new', soWhat: 'No new issues since latest release');
      }
      if (v <= 3) {
        return const KpiMeaning(tone: KpiTone.watch, usual: 'watch new issue groups', soWhat: 'New issues since release — review them');
      }
      return const KpiMeaning(tone: KpiTone.bad, usual: 'watch new issue groups', soWhat: 'Many new issues since release');
    case 'usersAffected':
      final v = value?.toInt() ?? 0;
      final rising = (delta ?? 0) > 10;
      if (v == 0) {
        return const KpiMeaning(tone: KpiTone.good, usual: 'target 0', soWhat: 'No identified users hit errors');
      }
      if (!rising && v < 20) {
        return const KpiMeaning(tone: KpiTone.watch, usual: 'watch growth', soWhat: 'Some users hit errors — check top issues');
      }
      return const KpiMeaning(tone: KpiTone.bad, usual: 'watch growth', soWhat: 'User impact is material — prioritize fixes');
    case 'sessions':
      final falling = delta != null && delta < -15;
      if (falling) {
        return const KpiMeaning(tone: KpiTone.watch, usual: 'vs prior period', soWhat: 'Session volume dropped — check traffic');
      }
      return const KpiMeaning(tone: KpiTone.neutral, usual: 'vs prior period', soWhat: 'Completed sessions in this period');
    default:
      return const KpiMeaning(tone: KpiTone.neutral, usual: '—', soWhat: '');
  }
}
