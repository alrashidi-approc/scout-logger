import 'package:scout_models/scout_models.dart';
import 'package:scout_server/alerts/alert_gate.dart';
import 'package:scout_server/alerts/alert_payload.dart';
import 'package:test/test.dart';

void main() {
  const live = ProjectAlertSettings(mode: 'live', channels: ['telegram']);
  const preview = ProjectAlertSettings();

  test('ineligible stays preview even in live', () {
    final d = decideAlert(
      settings: live,
      eligible: false,
      patternId: 'traffic_drop',
      severity: 'high',
      expectedBySettings: false,
      confirmed: true,
      inQuietHours: false,
      rateLimited: false,
      cooldownActive: false,
      escalated: false,
    );
    expect(d.decision, 'preview');
    expect(d.reason, 'not_eligible');
    expect(d.send, isFalse);
  });

  test('eligible preview logs without send; live sends', () {
    final p = decideAlert(
      settings: preview,
      eligible: true,
      patternId: 'retry_loop',
      severity: 'high',
      expectedBySettings: false,
      confirmed: true,
      inQuietHours: false,
      rateLimited: false,
      cooldownActive: false,
      escalated: false,
    );
    expect(p.decision, 'preview');
    expect(p.send, isFalse);
    final s = decideAlert(
      settings: live,
      eligible: true,
      patternId: 'retry_loop',
      severity: 'high',
      expectedBySettings: false,
      confirmed: true,
      inQuietHours: false,
      rateLimited: false,
      cooldownActive: false,
      escalated: false,
    );
    expect(s.decision, 'sent');
  });

  test('mute, force_shadow, expected, quiet hours, rate limit, confirm', () {
    expect(
      decideAlert(
        settings: live.copyWith(patternOverrides: {'retry_loop': 'mute'}),
        eligible: true,
        patternId: 'retry_loop',
        severity: 'high',
        expectedBySettings: false,
        confirmed: true,
        inQuietHours: false,
        rateLimited: false,
        cooldownActive: false,
        escalated: false,
      ).reason,
      'muted',
    );
    expect(
      decideAlert(
        settings: live.copyWith(patternOverrides: {'retry_loop': 'force_shadow'}),
        eligible: true,
        patternId: 'retry_loop',
        severity: 'high',
        expectedBySettings: false,
        confirmed: true,
        inQuietHours: false,
        rateLimited: false,
        cooldownActive: false,
        escalated: false,
      ).reason,
      'force_shadow',
    );
    expect(
      decideAlert(
        settings: live,
        eligible: true,
        patternId: 'retry_loop',
        severity: 'high',
        expectedBySettings: true,
        confirmed: true,
        inQuietHours: false,
        rateLimited: false,
        cooldownActive: false,
        escalated: false,
      ).reason,
      'expected_by_settings',
    );
    expect(
      decideAlert(
        settings: live,
        eligible: true,
        patternId: 'retry_loop',
        severity: 'medium',
        expectedBySettings: false,
        confirmed: true,
        inQuietHours: true,
        rateLimited: false,
        cooldownActive: false,
        escalated: false,
      ).reason,
      'quiet_hours',
    );
    expect(
      decideAlert(
        settings: live,
        eligible: true,
        patternId: 'retry_loop',
        severity: 'high',
        expectedBySettings: false,
        confirmed: true,
        inQuietHours: true,
        rateLimited: false,
        cooldownActive: false,
        escalated: false,
      ).decision,
      'sent',
    );
    expect(
      decideAlert(
        settings: live,
        eligible: true,
        patternId: 'retry_loop',
        severity: 'high',
        expectedBySettings: false,
        confirmed: true,
        inQuietHours: false,
        rateLimited: true,
        cooldownActive: false,
        escalated: false,
      ).reason,
      'rate_limit',
    );
    expect(
      decideAlert(
        settings: live,
        eligible: true,
        patternId: 'endpoint_broken',
        severity: 'high',
        expectedBySettings: false,
        confirmed: false,
        inQuietHours: false,
        rateLimited: false,
        cooldownActive: false,
        escalated: false,
      ).reason,
      'not_confirmed',
    );
  });

  test('resolve only sends if an alert was sent', () {
    expect(
      decideAlert(
        settings: live,
        eligible: true,
        patternId: '',
        severity: 'high',
        expectedBySettings: false,
        confirmed: true,
        inQuietHours: false,
        rateLimited: false,
        cooldownActive: false,
        escalated: false,
        resolve: true,
        previouslySent: false,
      ).send,
      isFalse,
    );
    expect(
      decideAlert(
        settings: live,
        eligible: true,
        patternId: '',
        severity: 'high',
        expectedBySettings: false,
        confirmed: true,
        inQuietHours: false,
        rateLimited: false,
        cooldownActive: false,
        escalated: false,
        resolve: true,
        previouslySent: true,
      ).send,
      isTrue,
    );
  });

  test('cooldown holds unless severity escalates', () {
    expect(
      decideAlert(
        settings: live,
        eligible: true,
        patternId: 'retry_loop',
        severity: 'medium',
        expectedBySettings: false,
        confirmed: true,
        inQuietHours: false,
        rateLimited: false,
        cooldownActive: true,
        escalated: false,
      ).reason,
      'cooldown',
    );
    expect(
      decideAlert(
        settings: live,
        eligible: true,
        patternId: 'retry_loop',
        severity: 'high',
        expectedBySettings: false,
        confirmed: true,
        inQuietHours: false,
        rateLimited: false,
        cooldownActive: true,
        escalated: true,
      ).kind,
      'escalated',
    );
  });

  test('payload drops identity keys and secrets', () {
    final clean = sanitizeAlertPayload({
      'title': 'Broken',
      'userId': 'u1',
      'email': 'a@b.c',
      'ip': '1.1.1.1',
      'sessionId': 'sess-1',
      'findingUrl': 'http://localhost/p/x/labs/problems',
    });
    expect(alertPayloadHasIdentity(clean), isFalse);
    expect(clean.containsKey('userId'), isFalse);
    expect(clean['sessionId'], 'sess-1');
    expect(formatAlertText(clean), isNot(contains('a@b.c')));
  });

  test('quiet hours wrap midnight in Kuwait', () {
    const q = QuietHours(start: 22, end: 7, tz: 'Asia/Kuwait');
    expect(inQuietHours(q, DateTime.utc(2026, 12, 31, 20)), isTrue); // 23:00 KW
    expect(inQuietHours(q, DateTime.utc(2026, 12, 31, 10)), isFalse); // 13:00 KW
  });
}
