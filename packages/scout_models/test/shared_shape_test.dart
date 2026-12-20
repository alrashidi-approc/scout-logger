import 'package:scout_models/scout_models.dart';
import 'package:test/test.dart';

void main() {
  final local = {
    'id': 'pay_retry',
    'version': 1,
    'family': 'journey',
    'kind': 'journey.sequence',
    'status': 'eligible',
    'origin': 'project',
    'title': 'Users retrying POST /pay after failures',
    'hint': 'Timeouts on /pay',
    'action': 'Check /pay',
    'scope': {
      'groupBy': ['network.method', 'network.route'],
    },
    'match': {
      'steps': [
        {
          'id': 'fail',
          'where': {'type': 'network', 'isError': true, 'network.route': '/pay', 'screen': '/checkout'},
          'count': 3,
          'within': '60s',
        },
      ],
    },
    'minSample': {'sessions': 10, 'exposure': 50},
    'coldStart': {'minSessions': 10, 'minShare': 0.03},
  };

  test('generalizer replaces confirmed literals and drops counts/regex/messages', () {
    final shape = generalizePattern(
      definition: {
        ...local,
        'match': {
          'steps': [
            {
              'id': 'fail',
              'where': {
                'type': 'network',
                'isError': true,
                'network.route': '/pay',
                'screen': '/checkout',
                'regex': 'timeout on empCard',
              },
              'count': 3,
              'within': '60s',
            },
          ],
        },
      },
      confirmedRoles: {'endpoint:/pay': 'payment', 'screen:/checkout': 'checkout'},
    );
    expect(shape, isNotNull);
    final encoded = shape.toString();
    expect(encoded.contains('/pay'), isFalse);
    expect(encoded.contains('/checkout'), isFalse);
    expect(encoded.contains('empCard'), isFalse);
    expect(shape!['origin'], 'shared');
    expect((shape['minSample'] as Map).containsKey('sessions'), isFalse);
    expect(validateSharedShape(shape), isNull);
  });

  test('generalizer returns null when a literal has no confirmed role', () {
    expect(
      generalizePattern(definition: local, confirmedRoles: {'endpoint:/pay': 'payment'}),
      isNull,
    );
  });

  test('shape validator rejects origin routes, screens, ids, messages', () {
    expect(validateSharedShape({...local, 'origin': 'shared'}), isNotNull);
    expect(
      validateSharedShape({
        'id': 'shared_x',
        'version': 1,
        'kind': 'journey.sequence',
        'origin': 'shared',
        'status': 'shadow',
        'match': {
          'steps': [
            {'id': 'a', 'where': {'message': 'boom'}},
          ],
        },
      }),
      isNotNull,
    );
  });

  test('templates are bilingual and use roles not origin routes', () {
    final t = sharedTemplates({
      'id': 'shared_retry',
      'kind': 'journey.sequence',
      'match': {
        'steps': [
          {
            'id': 'fail',
            'where': {'network.route': r'$role.payment'},
          },
        ],
      },
    });
    expect(t['title_en'], isNotEmpty);
    expect(t['title_ar'], isNotEmpty);
    expect(t['title_en']!.contains('/pay'), isFalse);
    expect(t['hint_ar'], isNotEmpty);
    expect(t['action_en'], isNotEmpty);
  });
}
