import 'package:scout_server/detectors/issue_lifecycle.dart';
import 'package:test/test.dart';

void main() {
  final now = DateTime.utc(2026, 12, 14, 12);

  test('new v3 issue fires once', () {
    final hits = detectIssueLifecycle([
      IssueLifecycle(
        issueId: 'i1',
        fingerprint: 'v3:timeout',
        title: 'TimeoutException',
        status: 'open',
        firstSeenAt: now.subtract(const Duration(hours: 2)),
        lastSeenAt: now,
        actors24h: 40,
        firstRelease: '1.1.1+136',
      ),
    ], now: now);
    expect(hits.single.payload['kind'], 'new');
  });

  test('regression requires occurred after resolve and release not older', () {
    final hits = detectIssueLifecycle([
      IssueLifecycle(
        issueId: 'late',
        fingerprint: 'v3:late',
        title: 'Late event',
        status: 'resolved',
        firstSeenAt: now.subtract(const Duration(days: 10)),
        lastSeenAt: now.subtract(const Duration(days: 2)),
        resolvedAt: now.subtract(const Duration(days: 1)),
        resolvedInRelease: '1.1.1+136',
        lastRelease: '1.0.4+134',
        actors24h: 5,
      ),
      IssueLifecycle(
        issueId: 'reg',
        fingerprint: 'v3:reg',
        title: 'Regressed crash',
        status: 'regressed',
        firstSeenAt: now.subtract(const Duration(days: 10)),
        lastSeenAt: now,
        resolvedAt: now.subtract(const Duration(days: 2)),
        resolvedInRelease: '1.0.4+134',
        lastRelease: '1.1.1+136',
        actors24h: 30,
      ),
    ], now: now);
    expect(hits.map((h) => h.payload['kind']), ['regression']);
    expect(hits.single.fingerprint, contains('reg'));
  });

  test('escalation fires when actor count jumps', () {
    final hits = detectIssueLifecycle([
      IssueLifecycle(
        issueId: 'esc',
        fingerprint: 'v3:null-check',
        title: 'Null check',
        status: 'open',
        firstSeenAt: now.subtract(const Duration(days: 8)),
        lastSeenAt: now,
        actors24h: 300,
        actorsPrev24h: 20,
      ),
    ], now: now);
    expect(hits.single.payload['kind'], 'escalation');
  });
}
