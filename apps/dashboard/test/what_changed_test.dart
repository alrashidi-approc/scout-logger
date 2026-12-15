import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/utils/what_changed.dart';

void main() {
  test('nothing unusual when quiet', () {
    final lines = buildWhatChanged(overview: {});
    expect(lines, hasLength(1));
    expect(lines.first.text, 'Nothing unusual in this period.');
  });

  test('new since release is deterministic', () {
    final a = buildWhatChanged(
      overview: {'latestRelease': '1.2.0', 'newIssuesSinceLatestRelease': 2},
      recentIssues: [
        {'title': 'Null check', 'firstRelease': '1.2.0', 'affectedUsers': 7},
      ],
    );
    final b = buildWhatChanged(
      overview: {'latestRelease': '1.2.0', 'newIssuesSinceLatestRelease': 2},
      recentIssues: [
        {'title': 'Null check', 'firstRelease': '1.2.0', 'affectedUsers': 7},
      ],
    );
    expect(a.first.text, b.first.text);
    expect(a.first.text, contains('1.2.0'));
    expect(a.first.text, contains('7 users'));
  });

  test('skips expected endpoints', () {
    final lines = buildWhatChanged(overview: {
      'topFailingEndpoints': [
        {'route': '/geo-only', 'errorRatePct': 40, 'baselineErrorRatePct': 5, 'expected': true},
      ],
    });
    expect(lines.first.text, 'Nothing unusual in this period.');
  });

  test('crashes back to normal', () {
    final lines = buildWhatChanged(overview: {
      'deltas': {'crashes': -45},
    });
    expect(lines.any((l) => l.text.contains('Crashes back to normal')), isTrue);
  });

  test('no personal data in sentences', () {
    final lines = buildWhatChanged(
      overview: {'latestRelease': '2.0', 'newIssuesSinceLatestRelease': 1},
      recentIssues: [
        {
          'title': 'Crash in checkout',
          'firstRelease': '2.0',
          'affectedUsers': 3,
          'email': 'secret@example.com',
          'userId': 'user-should-not-appear',
        },
      ],
    );
    final joined = lines.map((e) => e.text).join(' ');
    expect(joined.contains('secret@'), isFalse);
    expect(joined.contains('user-should-not-appear'), isFalse);
  });
}
