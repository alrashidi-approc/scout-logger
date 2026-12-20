import 'package:scout_models/scout_models.dart';
import 'package:scout_server/patterns/capabilities.dart';
import 'package:test/test.dart';

void main() {
  test('sessions capability is false when fewer than 80 percent of events have session ids', () {
    final caps = computeCapabilities(
      events: [
        for (var i = 0; i < 5; i++) {'session_id': 's$i', 'payload': <String, dynamic>{}},
        for (var i = 0; i < 5; i++) {'payload': <String, dynamic>{}},
      ],
    );
    expect(caps['sessions'], isFalse);
  });

  test('sessions capability is true at 80 percent', () {
    final caps = computeCapabilities(
      events: [
        for (var i = 0; i < 8; i++) {'session_id': 's$i', 'payload': <String, dynamic>{}},
        for (var i = 0; i < 2; i++) {'payload': <String, dynamic>{}},
      ],
    );
    expect(caps['sessions'], isTrue);
  });

  test('pattern requiring sessions is skipped when the capability is unmet', () {
    final pattern = parsePattern({
      'id': 'retry_loop',
      'version': 1,
      'family': 'journey',
      'kind': 'journey.sequence',
      'status': 'shadow',
      'origin': 'starter',
      'requires': ['sessions'],
      'match': {
        'steps': [
          {
            'id': 'fail',
            'where': {'type': 'network', 'isError': true},
          },
        ],
      },
    });
    expect(patternRunnable(pattern, {'sessions': false}), isFalse);
    expect(patternRunnable(pattern, {'sessions': true}), isTrue);
  });
}
