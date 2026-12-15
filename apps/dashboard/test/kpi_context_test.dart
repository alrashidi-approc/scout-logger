import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/utils/kpi_context.dart';

void main() {
  test('crashFree tones', () {
    expect(kpiMeaning(id: 'crashFree', value: 99.9).tone, KpiTone.good);
    expect(kpiMeaning(id: 'crashFree', value: 98.5).tone, KpiTone.watch);
    expect(kpiMeaning(id: 'crashFree', value: 90).tone, KpiTone.bad);
  });

  test('errorRate tones and so-what', () {
    final bad = kpiMeaning(id: 'errorRate', value: 8);
    expect(bad.tone, KpiTone.bad);
    expect(bad.soWhat.toLowerCase(), contains('triage'));
  });

  test('formatKpiDelta no comparison', () {
    expect(formatKpiDelta(null), isNull);
    expect(formatKpiDelta(12), '▲ 12%');
    expect(formatKpiDelta(-1.5, unit: KpiDeltaUnit.points), '▼ 1.5pp');
  });

  test('needsAttention good when zero', () {
    expect(kpiMeaning(id: 'needsAttention', value: 0).tone, KpiTone.good);
  });
}
