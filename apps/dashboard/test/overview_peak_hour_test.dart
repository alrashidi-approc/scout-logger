import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/screens/overview_screen.dart';
import 'package:scout_dashboard/utils/date_range.dart';

void main() {
  test('24h overview still shows peak hour when the hour is known', () {
    expect(
      hidePeakHourCards({'peakHour': 14, 'peakHourAvailable': true, 'insightsLite': false}, const PeriodFilter.days(1)),
      isFalse,
    );
  });

  test('30d overview hides peak hour cards and explains why', () {
    final data = {
      'peakHour': null,
      'peakHourAvailable': false,
      'insightsLite': true,
      'peakHourReason': 'Peak hour needs hourly rollups. Daily totals stay available for this range.',
    };
    expect(hidePeakHourCards(data, const PeriodFilter.days(30)), isTrue);
    expect(peakHourUnavailableReason(data), contains('hourly'));
  });
}
