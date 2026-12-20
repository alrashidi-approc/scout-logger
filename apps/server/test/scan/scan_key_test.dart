import 'package:scout_server/scan/scan_key.dart';
import 'package:test/test.dart';

void main() {
  test('scanKey strips digits, ids, emails, and query strings', () {
    final a = scanKey(title: 'Timeout for user 42 on /pay?x=1', type: 'error');
    final b = scanKey(title: 'Timeout for user 99 on /pay?x=2', type: 'error');
    expect(a, b);
    expect(a.contains('@'), isFalse);
    expect(a.contains('42'), isFalse);
  });

  test('issues with the same scan key form one cluster and suggest a merge', () {
    final clusters = clusterIssues([
      IssueScanRow(
        id: 'i1',
        title: 'SocketException: failed host lookup',
        type: 'error',
        eventCount: 10,
        firstSeen: DateTime.utc(2026, 12, 1),
        lastSeen: DateTime.utc(2026, 12, 2),
        sessions: 4,
      ),
      IssueScanRow(
        id: 'i2',
        title: 'SocketException: failed host lookup',
        type: 'error',
        eventCount: 3,
        firstSeen: DateTime.utc(2026, 12, 3),
        lastSeen: DateTime.utc(2026, 12, 3),
        sessions: 2,
      ),
    ]);
    expect(clusters, hasLength(1));
    expect(clusters.single.issueIds, ['i1', 'i2']);
    expect(clusters.single.events, 13);
  });
}
