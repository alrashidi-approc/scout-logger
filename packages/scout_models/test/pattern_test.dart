import 'package:scout_models/scout_models.dart';
import 'package:test/test.dart';

void main() {
  final retry = {
    'id': 'retry_loop',
    'version': 1,
    'family': 'journey',
    'kind': 'journey.sequence',
    'status': 'shadow',
    'origin': 'starter',
    'requires': ['sessions'],
    'title': 'Users retrying {{method}} {{route}} after failures',
    'scope': {
      'environments': ['production'],
      'groupBy': ['network.method', 'network.route'],
    },
    'match': {
      'steps': [
        {
          'id': 'fail',
          'where': {'type': 'network', 'isError': true},
          'count': 3,
          'within': '60s',
          'sameKey': ['network.method', 'network.route'],
        },
      ],
    },
  };

  test('parses starter retry_loop', () {
    final p = parsePattern(retry);
    expect(p.id, 'retry_loop');
    expect(p.match.steps.single.count, 3);
  });

  test('rejects user id groupBy and message template var', () {
    expect(
      validatePattern({
        ...retry,
        'scope': {'groupBy': ['user_id']},
      }),
      contains('groupBy'),
    );
    expect(
      validatePattern({...retry, 'hint': 'Saw {{message}}'}),
      contains('message'),
    );
  });

  test('rejects regex longer than 200 or nested quantifiers', () {
    expect(
      validatePattern({
        ...retry,
        'match': {
          'steps': [
            {
              'id': 'x',
              'where': {'regex': 'a' * 201},
            },
          ],
        },
      }),
      isNotNull,
    );
  });
}
