import 'package:scout_models/scout_models.dart';
import 'package:scout_server/util/ids.dart';
import 'package:scout_server/util/redaction.dart';
import 'package:test/test.dart';

void main() {
  group('keyIsSensitive', () {
    test('camelCase and case variants', () {
      expect(keyIsSensitive('securityPassword'), isTrue);
      expect(keyIsSensitive('SECURITYPASSWORD'), isTrue);
      expect(keyIsSensitive('securPass'), isTrue);
      expect(keyIsSensitive('securUser'), isTrue);
      expect(keyIsSensitive('loginUser'), isTrue);
      expect(keyIsSensitive('otp'), isTrue);
      expect(keyIsSensitive('token'), isTrue);
      expect(keyIsSensitive('Authorization'), isTrue);
      expect(keyIsSensitive('x-api-key'), isTrue);
    });

    test('passenger and bypass are not redacted', () {
      expect(keyIsSensitive('passenger'), isFalse);
      expect(keyIsSensitive('bypass'), isFalse);
      expect(keyIsSensitive('ok'), isFalse);
    });

    test('structural identity keys stay', () {
      expect(keyIsSensitive('sessionId'), isFalse);
      expect(keyIsSensitive('userId'), isFalse);
      expect(keyIsSensitive('id'), isFalse);
      expect(keyIsSensitive('previousSessionEnd'), isFalse);
      expect(
        redactReadMap({'previousSessionEnd': true})['previousSessionEnd'],
        isTrue,
      );
    });

    test('query keys ignore the allowlist and match concat/case/encoding', () {
      expect(keyIsSensitiveQuery('SecurityPassword'), isTrue);
      expect(keyIsSensitiveQuery('CIVIL_ID'), isTrue);
      expect(keyIsSensitiveQuery('civilId'), isTrue);
      expect(keyIsSensitiveQuery('userId'), isTrue);
      expect(keyIsSensitiveQuery('session_id'), isTrue);
      expect(keyIsSensitiveQuery('userpassword'), isTrue);
      expect(keyIsSensitiveQuery('accesstoken'), isTrue);
      expect(keyIsSensitiveQuery('passenger'), isFalse);
      expect(keyIsSensitiveQuery('bypass'), isFalse);
      expect(keyIsSensitiveQuery(Uri.encodeQueryComponent('civilId')), isTrue);
    });

    test('abbreviated personal-identifier keys', () {
      for (final key in [
        'securityUsrId',
        'SECURITY_USR_ID',
        'empId',
        'emp_no',
        'empNo',
        'employeeNumber',
        'custId',
        'customerNo',
        'securityusrid',
        'usrid',
        'empid',
        'empno',
        'employeeno',
        'idUsr',
        'id_emp',
        Uri.encodeQueryComponent('securityUsrId'),
      ]) {
        expect(keyIsSensitiveQuery(key), isTrue, reason: key);
        expect(keyIsPersonalId(key), isTrue, reason: key);
      }
      for (final key in [
        'course',
        'empty',
        'template',
        'tempId',
        'passenger',
        'employeeCount',
        'empCardImage',
        'page',
        'requestId',
      ]) {
        expect(keyIsPersonalId(key), isFalse, reason: key);
        expect(keyIsSensitiveQuery(key), isFalse, reason: key);
      }
      expect(keyIsSensitive('userId'), isFalse);
      expect(keyIsSensitive('sessionId'), isFalse);
      expect(keyIsSensitive('id'), isFalse);
    });
  });

  group('redactUrl', () {
    test('query secrets become [redacted] with key visible', () {
      final url =
          'https://api.example.com/login?securityPassword=SECRET_VALUE_1&loginUser=SECRET_VALUE_2&ok=1';
      final out = redactUrl(url);
      expect(out, contains('securityPassword='));
      expect(out, contains('loginUser='));
      expect(out, contains(kRedacted));
      expect(out, contains('ok=1'));
      expect(out, isNot(contains('SECRET_VALUE_1')));
      expect(out, isNot(contains('SECRET_VALUE_2')));
    });

    test('securPass and token variants', () {
      final out = redactUrl(
        'https://x.test/a?securPass=SECRET_VALUE_1&token=SECRET_VALUE_2&otp=SECRET_VALUE_3',
      );
      expect(out, isNot(contains('SECRET_VALUE_')));
      expect(out, contains('securPass='));
      expect(out, contains(kRedacted));
    });

    test('encoded query still redacts', () {
      final out = redactUrl(
        'https://x.test/a?securityPassword=SECRET%2FVALUE_1&passenger=1',
      );
      expect(out, isNot(contains('SECRET')));
      expect(out, contains('passenger=1'));
    });

    test('X-Amz-Signature redacted', () {
      final out = redactUrl(
        'https://bucket.s3.amazonaws.com/f?X-Amz-Algorithm=AWS4&X-Amz-Signature=SECRET_VALUE_1&X-Amz-Credential=SECRET_VALUE_2',
      );
      expect(out, isNot(contains('SECRET_VALUE_')));
      expect(out, contains('X-Amz-Signature='));
      expect(out, contains(kRedacted));
    });

    test('path token segments become {token}; uuid and digits stay', () {
      final hex = 'a' * 24;
      final out = redactUrl('https://x.test/v1/$hex/items/42');
      expect(out, contains('{token}'));
      expect(out, contains('/42'));
      expect(out, isNot(contains(hex)));

      final uuid = '550e8400-e29b-41d4-a716-446655440000';
      final keep = redactUrl('https://x.test/users/$uuid/profile');
      expect(keep, contains(uuid));
    });

    test('segment after token/ keyword', () {
      final out = redactUrl('https://x.test/reset/SECRET_VALUE_1/done');
      expect(out, contains('/reset/{token}/done'));
      expect(out, isNot(contains('SECRET_VALUE_1')));
    });

    test('relative URLs, fragments, user-info, and personal query keys', () {
      final rel = redactUrl(
          '/outbox?securityPassword=SECRET_VALUE_1&civilId=SECRET_VALUE_2&ok=1');
      expect(rel, isNot(contains('SECRET_VALUE_')));
      expect(rel, contains('ok=1'));
      final frag = redactUrl('https://x.test/a#civilId=SECRET_VALUE_3&ok=1');
      expect(frag, isNot(contains('SECRET_VALUE_3')));
      final creds = redactUrl('https://user:SECRET_VALUE_4@x.test/a?ok=1');
      expect(creds, isNot(contains('SECRET_VALUE_4')));
      expect(creds, contains('ok=1'));
      final ids = redactUrl(
          'https://x.test/a?userId=SECRET_VALUE_5&sessionId=SECRET_VALUE_6&passenger=1');
      expect(ids, isNot(contains('SECRET_VALUE_')));
      expect(ids, contains('passenger=1'));
    });
  });

  group('redactText / headers / body', () {
    test('message with URL', () {
      final out = redactText(
        'failed https://api.example.com/x?securityPassword=SECRET_VALUE_1 err',
      );
      expect(out, isNot(contains('SECRET_VALUE_1')));
      expect(out, contains('securityPassword=$kRedacted'));
    });

    test('headers', () {
      final out = redactHeaders({
        'Authorization': 'Bearer SECRET_VALUE_1',
        'Cookie': 'sid=SECRET_VALUE_2',
        'x-api-key': 'SECRET_VALUE_3',
        'Accept': 'application/json',
      });
      expect(out['Authorization'], kRedacted);
      expect(out['Cookie'], kRedacted);
      expect(out['x-api-key'], kRedacted);
      expect(out['Accept'], 'application/json');
    });

    test('nested JSON body and form body', () {
      final json = redactJsonBody({
        'user': {'loginUser': 'SECRET_VALUE_1', 'name': 'Ada'},
        'meta': {'otp': 'SECRET_VALUE_2'},
        'passenger': 1,
      });
      expect(json['passenger'], 1);
      expect((json['user'] as Map)['loginUser'], kRedacted);
      expect((json['user'] as Map)['name'], 'Ada');
      expect((json['meta'] as Map)['otp'], kRedacted);

      final form = redactJsonBody(
          'loginUser=SECRET_VALUE_1&passenger=1&otp=SECRET_VALUE_2');
      expect(form, isNot(contains('SECRET_VALUE_')));
      expect(form, contains('passenger=1'));

      final mixed = redactJsonBody(
        'GET https://x.test/outbox?securityPassword=SECRET_VALUE_8&civilId=SECRET_VALUE_9',
      );
      expect(mixed, isNot(contains('SECRET_VALUE_')));
    });

    test('curl string', () {
      final out = redactText(
        "curl 'https://x.test/a?securityPassword=SECRET_VALUE_1' -H 'Authorization: Bearer SECRET_VALUE_2'",
      );
      expect(out, isNot(contains('SECRET_VALUE_')));
    });
  });

  group('redactPayload', () {
    test('network payload + redaction stamp; passenger kept', () {
      final result = redactPayload({
        'message': 'boom https://x.test?securityPassword=SECRET_VALUE_1',
        'network': {
          'url':
              'https://x.test/login?securityPassword=SECRET_VALUE_1&passenger=1',
          'curl': 'curl https://x.test?token=SECRET_VALUE_2',
          'headers': {'Authorization': 'Bearer SECRET_VALUE_3'},
          'request': {
            'body': '{"securPass":"SECRET_VALUE_4","passenger":1}',
          },
          'readable': {
            'title': 'fail ?otp=SECRET_VALUE_5',
            'lines': ['line securityPassword=SECRET_VALUE_6'],
            'request': {
              'url': 'https://x.test?loginUser=SECRET_VALUE_7',
              'path': '/a',
              'summary': 'ok'
            },
          },
        },
        'overview': {'title': 't securityPassword=SECRET_VALUE_8'},
        'diagnosis': {'summary': 's token=SECRET_VALUE_9'},
        'breadcrumbs': [
          {
            'url': 'https://x.test?otp=SECRET_VALUE_a',
            'message': 'm',
            'route': '/r'
          },
        ],
        'screenTrail': [
          {'route': '/reset/SECRET_VALUE_b'},
        ],
        'user': {
          'id': 'u1',
          'sessionId': 's1',
          'securityPassword': 'SECRET_VALUE_c'
        },
      });
      final p = result.payload;
      final encoded = p.toString();
      expect(encoded, isNot(contains('SECRET_VALUE_')));
      expect(p['network'], isA<Map>());
      expect((p['network'] as Map)['url'], contains('passenger=1'));
      expect(p['redaction'], isA<Map>());
      expect((p['redaction'] as Map)['v'], 1);
      expect(((p['redaction'] as Map)['n'] as int) > 0, isTrue);
      expect((p['user'] as Map)['id'], 'u1');
      expect((p['user'] as Map)['sessionId'], 's1');
      expect((p['user'] as Map)['securityPassword'], kRedacted);
    });

    test('breadcrumb label/name, numeric civilId, extra keys, idempotent', () {
      final once = redactPayload({
        'breadcrumbs': [
          {
            'url':
                'https://x.test/outbox?securityPassword=SECRET_VALUE_1&civilId=99',
            'message': 'GET ?civilId=99',
            'label': 'open ?securityPassword=SECRET_VALUE_1',
            'name': 'open ?securityPassword=SECRET_VALUE_1',
            'civilId': 99,
          },
        ],
        'screenTrail': [
          {'route': '/outbox?civilId=99'},
        ],
        'custom': {'employeeBadge': 'SECRET_VALUE_2', 'passenger': 1},
      }, extraKeys: {
        'employeeBadge'
      });
      final encoded = once.payload.toString();
      expect(encoded, isNot(contains('SECRET_VALUE_')));
      expect(encoded, isNot(contains('civilId=99')));
      expect((once.payload['custom'] as Map)['employeeBadge'], kRedacted);
      expect((once.payload['custom'] as Map)['passenger'], 1);
      final twice = redactPayload(once.payload, extraKeys: {'employeeBadge'});
      expect(twice.payload['breadcrumbs'].toString(),
          once.payload['breadcrumbs'].toString());
    });

    test('normalizeRoute and empCardImageM fingerprint unchanged', () {
      const path = '/EPAMobileAppServices/resources/empCardImageM';
      final url =
          'https://epa.example.com$path?securityPassword=SECRET_VALUE_1';
      final redacted = redactUrl(url);
      expect(normalizeRoute(redacted), normalizeRoute(url));
      expect(normalizeRoute(redacted), normalizeRoute(path));

      final before = eventFingerprint('network', {
        'network': {'url': url, 'method': 'GET', 'statusCode': 404},
      });
      final after = eventFingerprint('network', {
        'network': {'url': redacted, 'method': 'GET', 'statusCode': 404},
      });
      expect(after, before);

      final rule = ExpectedNetworkResponse(
        method: 'GET',
        path: path,
        outcomes: const ['404'],
      );
      expect(rule.isValid, isTrue);
      expect(
        matchExpectedNetworkResponse(
          rules: [rule],
          method: 'GET',
          url: redacted,
          statusCode: 404,
        ),
        isNotNull,
      );
    });
  });
}
