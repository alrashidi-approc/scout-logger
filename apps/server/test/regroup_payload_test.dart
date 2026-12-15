import 'package:scout_server/util/event_filters.dart';
import 'package:scout_server/util/ids.dart';
import 'package:test/test.dart';

void main() {
  Map<String, dynamic> fullCrash() => {
        'message': 'PlatformException(Error 2003, Source is not authorized, null, null)',
        'stack': '''
#0      EmpCard._load (package:epa/src/emp_card.dart:42:7)
#1      _rootRun (dart:async/zone.dart:1399:13)
#2      main (package:epa/main.dart:9:3)
''',
        'device': {'platform': 'android', 'appVersion': '1.2.3', 'deviceName': 'Pixel'},
        'network': {
          'method': 'GET',
          'url': 'https://api.test/emp',
          'statusCode': 500,
          'error': 'timeout',
          'readable': {'faultKind': 'timeout', 'failureKind': 'receive_timeout'},
        },
        'breadcrumbs': [
          {'message': 'opened emp card'},
        ],
      };

  test('post-056 summary loses stack so crash fingerprints diverge from full payload', () {
    final full = fullCrash();
    final summary = eventSummary(full);
    expect(summary.containsKey('stack'), isFalse);
    expect(summary.containsKey('message'), isFalse);

    final fullFp = eventFingerprint('error', full, inAppPackages: const ['epa']);
    final summaryFp = eventFingerprint('error', summary, inAppPackages: const ['epa']);
    expect(fullFp, startsWith('v3:'));
    expect(summaryFp, isNot(fullFp), reason: 'regroup must not fingerprint events.payload summaries');
  });

  test('sqlFullPayload joins event_details when PAYLOAD_SPLIT is on', () {
    final sql = sqlFullPayload(details: true);
    expect(sql, contains('event_details'));
    expect(sql, contains('event_id'));
    expect(sql, contains('received_at'));
    expect(sqlFullPayload(details: false), equals('payload'));
  });

  test('full payloads with same stack fingerprint equal (pre/post split restore)', () {
    final a = fullCrash();
    final b = Map<String, dynamic>.from(a);
    // Detail row restores the same stack/message the summary dropped.
    expect(
      eventFingerprint('error', a, inAppPackages: const ['epa']),
      eventFingerprint('error', b, inAppPackages: const ['epa']),
    );
  });
}
