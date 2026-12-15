import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/widgets/sdk_health_card.dart';

void main() {
  test('rollup stub zeros are unreported, not red-low', () {
    final health = {
      'total': 500,
      'withSession': 0,
      'withInstall': 0,
      'withScreenTrail': 0,
      'withNavigationType': 0,
      'withSessionPct': 0,
      'withInstallPct': 0,
      'withScreenTrailPct': 0,
      'withNavigationTypePct': 0,
    };
    expect(SdkHealthInsight.isUnreported(health), isTrue);
    expect(SdkHealthInsight.hasActionableLowQuality(health), isFalse);
  });

  test('denominator zero is unreported', () {
    expect(
      SdkHealthInsight.isUnreported({'total': 0, 'withSessionPct': 100}),
      isTrue,
    );
  });

  test('missing pct fields are unreported', () {
    expect(SdkHealthInsight.isUnreported({'total': 40}), isTrue);
  });

  test('real low coverage with sample shows chip', () {
    final health = {
      'total': 100,
      'withSession': 40,
      'withInstall': 90,
      'withScreenTrail': 70,
      'withNavigationType': 50,
      'withSessionPct': 40.0,
      'withInstallPct': 90.0,
      'withScreenTrailPct': 70.0,
      'withNavigationTypePct': 50.0,
    };
    expect(SdkHealthInsight.isUnreported(health), isFalse);
    expect(SdkHealthInsight.hasActionableLowQuality(health), isTrue);
    expect(SdkHealthInsight.lowestMetricSummary(health), contains('Session ID'));
  });

  test('healthy coverage does not show chip', () {
    final health = {
      'total': 100,
      'withSession': 95,
      'withInstall': 95,
      'withScreenTrail': 90,
      'withNavigationType': 85,
      'withSessionPct': 95.0,
      'withInstallPct': 95.0,
      'withScreenTrailPct': 90.0,
      'withNavigationTypePct': 85.0,
    };
    expect(SdkHealthInsight.hasActionableLowQuality(health), isFalse);
  });
}
