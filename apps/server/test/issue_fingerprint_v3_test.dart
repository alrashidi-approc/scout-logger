import 'package:scout_models/scout_models.dart';
import 'package:scout_server/util/ids.dart';
import 'package:test/test.dart';

void main() {
  String stack({
    required String culprit,
    String pkg = 'epa',
    int line = 10,
    String extra = '',
  }) =>
      '''
#0      _rootRun (dart:async/zone.dart:1399:13)
#1      StatelessElement.build (package:flutter/src/widgets/framework.dart:51:27)
#2      $culprit (package:$pkg/src/page.dart:$line:7)
#3      DioMixin.fetch (package:dio/src/dio_mixin.dart:400:12)
$extra
<asynchronous suspension>
#4      main (package:$pkg/main.dart:9:3)''';

  Map<String, dynamic> event(String message, String st) => {'message': message, 'stack': st};

  Set<String> fps(Iterable<Map<String, dynamic>> events, {String type = 'error'}) =>
      {for (final e in events) eventFingerprint(type, e)};

  test('error fingerprints are v3', () {
    expect(eventFingerprint('error', event('boom', stack(culprit: 'Home.build'))), startsWith('v3:'));
  });

  test('EPA PlatformException 2003 variants collapse', () {
    final events = [
      for (var i = 0; i < 25; i++)
        event(
          'PlatformException(Error 2003, Source is not authorized for build $i, null, null)',
          stack(culprit: i.isEven ? 'EmpCard._load' : 'Photo._decode', line: 10 + i),
        ),
    ];
    expect(fps(events), hasLength(1));
  });

  test('EPA RangeError empty range variants collapse', () {
    final events = [
      for (var i = 0; i < 14; i++)
        event(
          'RangeError (index): Invalid value: Valid value range is empty: 0',
          stack(culprit: 'ListPage.build', line: 20 + i, extra: '#5      Other.call (package:epa/src/other.dart:${30 + i}:1)'),
        ),
    ];
    expect(fps(events), hasLength(1));
  });

  test('EPA Invalid image data variants collapse', () {
    final events = [
      for (var i = 0; i < 9; i++)
        event(
          i.isEven ? 'Exception: Invalid image data' : 'Invalid image data',
          stack(culprit: i.isEven ? 'EmpCardImage._decode' : 'EmpCardImage._loadCached', line: 8 + i),
        ),
    ];
    expect(fps(events), hasLength(1));
  });

  test('Egypt TimeoutException duration variants collapse', () {
    final events = [
      for (var i = 0; i < 25; i++)
        event(
          'TimeoutException after 0:0${i % 2}:00.000000: Future not completed',
          stack(
            pkg: 'consulate',
            culprit: 'Api.get',
            line: 40 + i,
            extra: '#00 abs 0000aaa${i.toRadixString(16)} virt 0000bbb${i.toRadixString(16)}',
          ),
        ),
    ];
    expect(fps(events), hasLength(1));
  });

  test('Egypt ui_stuck_loading variants collapse', () {
    final events = [
      for (var i = 0; i < 8; i++)
        event('Exception: ui_stuck_loading', stack(pkg: 'consulate', culprit: 'Splash.wait', line: 12 + i)),
    ];
    expect(fps(events), hasLength(1));
  });

  test('Egypt Firebase App Check variants collapse', () {
    final events = [
      for (var i = 0; i < 6; i++)
        event(
          'Firebase App Check token unavailable.',
          stack(pkg: 'consulate', culprit: 'Bootstrap.start', line: 4 + i, extra: '#6 token (package:firebase_app_check/src.dart:$i:1)'),
        ),
    ];
    expect(fps(events), hasLength(1));
  });

  test('Egypt ATTEST_004 variants collapse', () {
    final events = [
      event('BootstrapApiException(statusCode: 400, code: ATTEST_004, message: nonce)', stack(pkg: 'consulate', culprit: 'Attest.run')),
      event('BootstrapApiException(statusCode: 400, code: ATTEST_004, message: retry-2)', stack(pkg: 'consulate', culprit: 'Attest.run', line: 88)),
      event('BootstrapApiException(statusCode: 401, code: ATTEST_004, message: expired)', stack(pkg: 'consulate', culprit: 'Attest.run', line: 12)),
    ];
    expect(fps(events), hasLength(1));
  });

  test('two different app-frame crashes stay separate', () {
    final a = eventFingerprint('crash', event('StateError: bad', stack(culprit: 'CheckoutPage._pay')));
    final b = eventFingerprint('crash', event('StateError: bad', stack(culprit: 'CartPage._add')));
    expect(a, isNot(b));
  });

  test('inAppPackages drops third-party frames from the hash', () {
    final withDio = event('boom', stack(culprit: 'Home.build'));
    final noDio = event('boom', stack(culprit: 'Home.build').replaceAll(RegExp(r'#3.*\n'), ''));
    expect(
      eventFingerprint('error', withDio, inAppPackages: const ['epa']),
      eventFingerprint('error', noDio, inAppPackages: const ['epa']),
    );
  });

  test('normalizeMessage strips signed hostless URLs, percent runs and durations', () {
    expect(
      normalizeMessage('GET cs-store.mfa.gov.eg/passports/a.png?X-Amz-Signature=abc123 took 0:01:00.000000 %2Fsecret'),
      'GET <url> took <duration> <enc>',
    );
  });

  test('error titles use normalizeMessage', () {
    expect(
      eventTitle('error', {'message': 'failed https://cdn.example/x.png?X-Amz-Credential=zzz after 0:01:00.000000'}),
      'failed <url> after <duration>',
    );
  });

  test('v3 routes collapse EPA and Egypt URL shapes', () {
    expect(
      normalizeRoute('/123/EPAMobileAppServices/resources/empCardImageM'),
      normalizeRoute('/EPAMobileAppServices/resources/empCardImageM'),
    );
    expect(
      normalizeRoute('/97F5DCDF0123456789ABCDEF%20%20/khadamat/mob/auth'),
      normalizeRoute('/:id/mob/auth'),
    );
    expect(normalizeRoute('/97F5DCDF0123456789ABCDEF%20%20/khadamat/mob/auth'), '/:id/mob/auth');
  });

  Map<String, dynamic> net({
    int? statusCode,
    String? errorType,
    String? error,
    Map<String, dynamic>? failure,
  }) =>
      {
        'network': {
          'method': 'POST',
          'url': 'https://mobileserver.epa.gov.kw/EPAMobileAppServices/resources/empCardImageM',
          if (statusCode != null) 'statusCode': statusCode,
          'hasResponse': statusCode != null,
          if (errorType != null) 'errorType': errorType,
          if (error != null) 'error': error,
          if (failure != null) 'failure': failure,
        },
      };

  test('same route 404 and receive timeout are two issues with kind titles', () {
    final timeout = net(errorType: 'receiveTimeout', error: 'Receive timeout');
    timeout['network']['readable'] = networkReadableFrom(Map<String, dynamic>.from(timeout['network'] as Map));
    final missing = net(statusCode: 404);
    missing['network']['readable'] = networkReadableFrom(Map<String, dynamic>.from(missing['network'] as Map));

    expect(eventFingerprint('network', timeout), isNot(eventFingerprint('network', missing)));
    expect(eventTitle('network', timeout), 'POST /EPAMobileAppServices/resources/empCardImageM · Receive timeout');
    expect(eventTitle('network', missing), 'POST /EPAMobileAppServices/resources/empCardImageM · 404 Not Found');
  });

  test('two different timeouts on the same route are one issue', () {
    final receive = net(errorType: 'receiveTimeout', error: 'Receive timeout');
    final connect = net(failure: {'kind': 'receive_timeout'}, error: 'timeout');
    expect(eventFingerprint('network', receive), eventFingerprint('network', connect));
  });

  test('old events without failure still fingerprint via inference', () {
    final inferred = net(error: "SocketException: Failed host lookup: 'mobileserver.epa.gov.kw'");
    final captured = net(failure: {'kind': 'dns_lookup_failed'}, error: 'dns');
    expect(eventFingerprint('network', inferred), eventFingerprint('network', captured));
  });

  test('client-side kinds group as client', () {
    final cancel = net(errorType: 'cancel', error: 'cancelled');
    final offline = net(failure: {'kind': 'device_offline'}, error: 'offline');
    expect(eventFingerprint('network', cancel), eventFingerprint('network', offline));
    expect(eventFingerprint('network', cancel), isNot(eventFingerprint('network', net(errorType: 'receiveTimeout'))));
  });

  test('5xx share one group; 4xx stay per status', () {
    expect(
      eventFingerprint('network', net(statusCode: 500)),
      eventFingerprint('network', net(statusCode: 503)),
    );
    expect(
      eventFingerprint('network', net(statusCode: 404)),
      isNot(eventFingerprint('network', net(statusCode: 401))),
    );
  });

  test('connection refused title', () {
    final refused = net(failure: {'kind': 'connection_refused'}, error: 'Connection refused');
    refused['network']['readable'] = networkReadableFrom(Map<String, dynamic>.from(refused['network'] as Map));
    expect(eventTitle('network', refused), 'POST /EPAMobileAppServices/resources/empCardImageM · Connection refused');
  });
}
