import 'package:scout_models/scout_models.dart';
import 'package:test/test.dart';

void main() {
  const empCardPath = '/EPAMobileAppServices/resources/empCardImageM';

  final empCardRule = ExpectedNetworkResponse(
    method: 'POST',
    path: empCardPath,
    statusCodes: const [404],
    note: 'Employee has no card image',
  );

  group('matchExpectedNetworkResponse', () {
    test('matches POST + normalized path + 404', () {
      final hit = matchExpectedNetworkResponse(
        rules: [empCardRule],
        method: 'POST',
        url: 'https://api.example.com$empCardPath?x=1',
        statusCode: 404,
      );
      expect(hit, isNotNull);
      expect(hit!.note, 'Employee has no card image');
    });

    test('ignores numeric id segments when matching', () {
      final hit = matchExpectedNetworkResponse(
        rules: [
          const ExpectedNetworkResponse(
            method: 'GET',
            path: '/users/:id/avatar',
            statusCodes: [404],
          ),
        ],
        method: 'GET',
        url: '/users/42/avatar',
        statusCode: 404,
      );
      expect(hit, isNotNull);
    });

    test('matches trailing path segment of a longer URL', () {
      final hit = matchExpectedNetworkResponse(
        rules: [
          const ExpectedNetworkResponse(
            method: 'POST',
            path: '/resources/empCardImageM',
            statusCodes: [404],
          ),
        ],
        method: 'POST',
        url: 'https://api.example.com/EPAMobileAppServices/resources/empCardImageM',
        statusCode: 404,
      );
      expect(hit, isNotNull);
    });

    test('non-matching path stays unmatched', () {
      final hit = matchExpectedNetworkResponse(
        rules: [empCardRule],
        method: 'POST',
        url: '/other/endpoint',
        statusCode: 404,
      );
      expect(hit, isNull);
    });

    test('method must match unless *', () {
      expect(
        matchExpectedNetworkResponse(
          rules: [empCardRule],
          method: 'GET',
          url: empCardPath,
          statusCode: 404,
        ),
        isNull,
      );
      expect(
        matchExpectedNetworkResponse(
          rules: [
            ExpectedNetworkResponse(
              method: '*',
              path: empCardPath,
              statusCodes: const [404],
            ),
          ],
          method: 'GET',
          url: empCardPath,
          statusCode: 404,
        ),
        isNotNull,
      );
    });
  });

  group('networkReadableFrom with expected responses', () {
    test('matching 404 is user/expected and not issue or alert worthy', () {
      final r = networkReadableFrom(
        {
          'method': 'POST',
          'url': empCardPath,
          'statusCode': 404,
        },
        expectedResponses: [empCardRule],
      );
      expect(r['faultClass'], 'user');
      expect(r['faultKind'], 'expected');
      expect(r['alertWorthy'], isFalse);
      expect(r['issueWorthy'], isFalse);
      expect(r['faultLabel'], contains('Employee has no card image'));
    });

    test('non-matching 404 stays critical endpoint_missing', () {
      final r = networkReadableFrom(
        {
          'method': 'GET',
          'url': '/api/missing',
          'statusCode': 404,
        },
        expectedResponses: [empCardRule],
      );
      expect(r['faultClass'], 'critical');
      expect(r['faultKind'], 'endpoint_missing');
      expect(r['alertWorthy'], isTrue);
      expect(r['issueWorthy'], isTrue);
    });

    test('outcomes 404+transport cover 404, timeout, and /:id/ route variant', () {
      final rule = ExpectedNetworkResponse(
        method: 'POST',
        path: empCardPath,
        statusCodes: const [404],
        outcomes: const ['404', 'transport'],
        label: 'Employee has no photo',
      );
      Map<String, dynamic> readable(Map<String, dynamic> network) =>
          networkReadableFrom(network, expectedResponses: [rule]);

      for (final network in [
        {'method': 'POST', 'url': empCardPath, 'statusCode': 404, 'hasResponse': true},
        {
          'method': 'POST',
          'url': empCardPath,
          'hasResponse': false,
          'errorType': 'connectionTimeout',
          'error': 'connectionTimeout',
        },
        {'method': 'POST', 'url': '/:id$empCardPath', 'statusCode': 404, 'hasResponse': true},
        {
          'method': 'POST',
          'url': 'https://h/123$empCardPath',
          'hasResponse': false,
          'errorType': 'connectionTimeout',
        },
      ]) {
        final r = readable(network);
        expect(r['faultKind'], 'expected', reason: '$network');
        expect(r['issueWorthy'], isFalse);
        expect(r['alertWorthy'], isFalse);
        expect(r['operationalError'], isFalse);
        expect(r['faultLabel'], contains('Employee has no photo'));
      }

      final server = readable({
        'method': 'POST',
        'url': empCardPath,
        'statusCode': 500,
        'hasResponse': true,
      });
      expect(server['faultKind'], 'server_error');
      expect(server['faultClass'], 'critical');
      expect(server['issueWorthy'], isTrue);
    });

    test('legacy 404-only rules still skip transport', () {
      final r = networkReadableFrom(
        {
          'method': 'POST',
          'url': empCardPath,
          'hasResponse': false,
          'errorType': 'connectionTimeout',
        },
        expectedResponses: [empCardRule],
      );
      expect(r['faultKind'], 'transport');
      expect(r['issueWorthy'], isTrue);
    });

    test('outcomes can target failure kinds such as receive_timeout', () {
      final rule = ExpectedNetworkResponse(
        method: 'POST',
        path: '/EPAMobileAppServices/resources/empCardImageM',
        outcomes: const ['404', 'receive_timeout'],
        label: 'no photo yet',
      );
      expect(
        networkReadableFrom(
          {
            'method': 'POST',
            'url': '/EPAMobileAppServices/resources/empCardImageM',
            'statusCode': 404,
            'hasResponse': true,
          },
          expectedResponses: [rule],
        )['faultKind'],
        'expected',
      );
      expect(
        networkReadableFrom(
          {
            'method': 'POST',
            'url': '/EPAMobileAppServices/resources/empCardImageM',
            'hasResponse': false,
            'errorType': 'receiveTimeout',
          },
          expectedResponses: [rule],
        )['faultKind'],
        'expected',
      );
      expect(
        networkReadableFrom(
          {
            'method': 'POST',
            'url': '/EPAMobileAppServices/resources/empCardImageM',
            'hasResponse': false,
            'error': 'Connection refused',
          },
          expectedResponses: [rule],
        )['faultKind'],
        isNot('expected'),
      );
      expect(ExpectedNetworkResponse.fromJson(rule.toJson()).outcomes, containsAll(['404', 'receive_timeout']));
    });

    test('timeout outcome matches HTTP 504 and receiveTimeout, not a generic drop', () {
      final rule = ExpectedNetworkResponse(
        method: 'GET',
        path: '/pay',
        outcomes: const ['timeout'],
        label: 'Payment timed out',
      );
      expect(
        networkReadableFrom(
          {'method': 'GET', 'url': '/pay', 'statusCode': 504, 'hasResponse': true},
          expectedResponses: [rule],
        )['faultKind'],
        'expected',
      );
      expect(
        networkReadableFrom(
          {'method': 'GET', 'url': '/pay', 'hasResponse': false, 'errorType': 'receiveTimeout'},
          expectedResponses: [rule],
        )['faultKind'],
        'expected',
      );
      expect(
        networkReadableFrom(
          {'method': 'GET', 'url': '/pay', 'hasResponse': false, 'errorType': 'connectionError'},
          expectedResponses: [rule],
        )['faultKind'],
        'transport',
      );
    });

    test('any outcome matches failures but not HTTP 200', () {
      final rule = ExpectedNetworkResponse(method: 'GET', path: '/x', outcomes: const ['any']);
      expect(
        networkReadableFrom(
          {'method': 'GET', 'url': '/x', 'statusCode': 500, 'hasResponse': true},
          expectedResponses: [rule],
        )['faultKind'],
        'expected',
      );
      expect(
        networkReadableFrom(
          {'method': 'GET', 'url': '/x', 'statusCode': 200, 'hasResponse': true},
          expectedResponses: [rule],
        )['faultKind'],
        'success',
      );
    });

    test('expected rule overrides client-supplied readable fault', () {
      final r = networkReadableFrom(
        {
          'method': 'POST',
          'url': empCardPath,
          'statusCode': 404,
          'readable': {
            'faultClass': 'critical',
            'faultKind': 'endpoint_missing',
            'alertWorthy': true,
            'issueWorthy': true,
          },
        },
        expectedResponses: [empCardRule],
      );
      expect(r['faultKind'], 'expected');
      expect(r['alertWorthy'], isFalse);
      expect(r['issueWorthy'], isFalse);
    });
  });

  group('ProjectSdkConfig expectedNetworkResponses', () {
    test('legacy settings without the field still load', () {
      final sdk = ProjectSdkConfig.fromJson({
        'enabledLevels': ['error'],
      });
      expect(sdk.expectedNetworkRules, isEmpty);
    });

    test('round-trips expected rules', () {
      final sdk = ProjectSdkConfig(
        expectedNetworkResponses: [empCardRule],
      );
      final parsed = ProjectSdkConfig.fromJson(sdk.toJson());
      expect(parsed.expectedNetworkRules, hasLength(1));
      expect(parsed.expectedNetworkRules.first.path, empCardPath);
      expect(parsed.expectedNetworkRules.first.statusCodes, [404]);
    });

    test('upsert is idempotent', () {
      final once = upsertExpectedNetworkResponse([], empCardRule);
      final twice = upsertExpectedNetworkResponse(once, empCardRule);
      expect(twice, hasLength(1));
    });

    test('round-trips outcomes and label', () {
      final sdk = ProjectSdkConfig(
        expectedNetworkResponses: [
          ExpectedNetworkResponse(
            method: 'POST',
            path: empCardPath,
            statusCodes: const [404],
            outcomes: const ['404', 'transport'],
            label: 'Employee has no photo',
          ),
        ],
      );
      final parsed = ProjectSdkConfig.fromJson(sdk.toJson());
      expect(parsed.expectedNetworkRules.single.outcomes, ['404', 'transport']);
      expect(parsed.expectedNetworkRules.single.label, 'Employee has no photo');
    });
  });

  test('404 in Critical is overridden by expected-404 rules', () {
    final n = expected404OverrideRouteCount(
      [
        ExpectedNetworkResponse(method: 'POST', path: empCardPath, outcomes: const ['404', 'transport']),
        ExpectedNetworkResponse(method: 'GET', path: '/other', statusCodes: const [404]),
        ExpectedNetworkResponse(method: 'GET', path: '/ok', outcomes: const ['transport']),
      ],
      faultOverrides: {404: NetworkFaultClass.critical},
    );
    expect(n, 2);
    expect(
      expected404OverrideRouteCount(
        [ExpectedNetworkResponse(method: 'POST', path: empCardPath, statusCodes: const [404])],
        faultOverrides: {404: NetworkFaultClass.user},
      ),
      0,
    );
  });

  test('canonicalNetworkRoute turns host/path into /path', () {
    expect(canonicalNetworkRoute(storedRoute: 'api.example.com/empCardImageM'), '/empCardImageM');
    expect(
      isExpectedByProject(
        rules: [empCardRule],
        method: 'POST',
        storedRoute: 'api.example.com$empCardPath',
        status: 404,
        hasResponse: true,
      ),
      isTrue,
    );
    expect(
      isExpectedByProject(
        rules: [empCardRule],
        method: 'POST',
        url: 'https://api.example.com$empCardPath',
        status: 500,
        hasResponse: true,
      ),
      isFalse,
    );
  });

  test('routeCoveredByExpectedRules matches path without a status', () {
    expect(
      routeCoveredByExpectedRules(rules: [empCardRule], method: 'POST', route: empCardPath),
      isTrue,
    );
    expect(
      routeCoveredByExpectedRules(rules: [empCardRule], method: 'GET', route: empCardPath),
      isFalse,
    );
  });
}
