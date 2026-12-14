import 'package:scout_models/scout_models.dart';
import 'package:test/test.dart';

Map<String, dynamic> _net({
  String method = 'POST',
  String url = '/EPAMobileAppServices/resources/empCardImageM',
  int? statusCode,
  bool? hasResponse,
  String? error,
  String? errorType,
  Map<String, dynamic>? failure,
}) =>
    {
      'method': method,
      'url': url,
      if (statusCode != null) 'statusCode': statusCode,
      'hasResponse': hasResponse ?? statusCode != null,
      if (error != null) 'error': error,
      if (errorType != null) 'errorType': errorType,
      if (failure != null) 'failure': failure,
    };

void main() {
  group('inferNetworkFailureKind', () {
    test('reads additive network.failure.kind', () {
      expect(
        inferNetworkFailureKind(_net(failure: {'kind': 'receive_timeout'})),
        'receive_timeout',
      );
    });

    test('old SDK receiveTimeout → receive_timeout', () {
      expect(inferNetworkFailureKind(_net(errorType: 'receiveTimeout', error: 'Timeout')), 'receive_timeout');
    });

    test('old SDK Failed host lookup → dns_lookup_failed', () {
      expect(
        inferNetworkFailureKind(
          _net(error: "SocketException: Failed host lookup: 'mobileserver.epa.gov.kw'"),
        ),
        'dns_lookup_failed',
      );
    });

    test('old SDK cancel → request_cancelled', () {
      expect(inferNetworkFailureKind(_net(errorType: 'cancel', error: 'cancelled')), 'request_cancelled');
    });

    test('404 → http_error', () {
      expect(inferNetworkFailureKind(_net(statusCode: 404)), 'http_error');
    });
  });

  group('classifyNetworkFault by failure kind', () {
    test('empCardImageM receiveTimeout is receive_timeout, still transport umbrella', () {
      final f = classifyNetworkFault(_net(errorType: 'receiveTimeout', error: 'Receive timeout'));
      expect(f.failureKind, 'receive_timeout');
      expect(f.failureLabel, 'Receive timeout');
      expect(f.kind, 'transport');
      expect(f.faultClass, NetworkFaultClass.critical);
      expect(f.issueWorthy, isTrue);
    });

    test('empCardImageM 404 stays http_error / 404 mapping', () {
      final f = classifyNetworkFault(_net(statusCode: 404, hasResponse: true));
      expect(f.failureKind, 'http_error');
      expect(f.failureLabel, '404 Not Found');
      expect(f.kind, 'endpoint_missing');
      expect(f.faultClass, NetworkFaultClass.critical);
    });

    test('old-SDK DNS failure is critical config', () {
      final f = classifyNetworkFault(
        _net(error: "SocketException: Failed host lookup: 'mobileserver.epa.gov.kw'"),
      );
      expect(f.failureKind, 'dns_lookup_failed');
      expect(f.failureLabel, 'DNS lookup failed');
      expect(f.kind, 'transport');
      expect(f.faultClass, NetworkFaultClass.critical);
      expect(f.issueWorthy, isTrue);
    });

    test('cancel is user-class and not issue-worthy', () {
      final f = classifyNetworkFault(_net(errorType: 'cancel', error: 'cancelled'));
      expect(f.failureKind, 'request_cancelled');
      expect(f.faultClass, NetworkFaultClass.user);
      expect(f.issueWorthy, isFalse);
      expect(f.alertWorthy, isFalse);
      expect(f.operationalError, isFalse);
    });

    test('device_offline and no_route are user-class', () {
      for (final kind in ['device_offline', 'no_route']) {
        final f = classifyNetworkFault(_net(failure: {'kind': kind}, error: kind));
        expect(f.failureKind, kind);
        expect(f.faultClass, NetworkFaultClass.user);
        expect(f.issueWorthy, isFalse);
      }
    });

    test('tls and bad_certificate are critical config', () {
      for (final kind in ['tls_handshake_failed', 'bad_certificate']) {
        final f = classifyNetworkFault(_net(failure: {'kind': kind}, error: kind));
        expect(f.failureKind, kind);
        expect(f.faultClass, NetworkFaultClass.critical);
        expect(f.issueWorthy, isTrue);
      }
    });

    test('server-side no-response kinds stay critical transport candidates', () {
      for (final kind in [
        'connection_refused',
        'connection_reset',
        'connect_timeout',
        'send_timeout',
        'receive_timeout',
        'socket_closed_mid_response',
      ]) {
        final f = classifyNetworkFault(_net(failure: {'kind': kind}, error: kind));
        expect(f.failureKind, kind);
        expect(f.kind, 'transport');
        expect(f.faultClass, NetworkFaultClass.critical);
        expect(f.issueWorthy, isTrue);
      }
    });

    test('generic SocketException still classifies as transport', () {
      final f = classifyNetworkFault({'error': 'SocketException'});
      expect(f.faultClass, NetworkFaultClass.critical);
      expect(f.kind, 'transport');
    });
  });

  group('networkReadableFrom stores failure kind labels', () {
    test('receiveTimeout readable has failureKind and failureLabel', () {
      final r = networkReadableFrom(_net(errorType: 'receiveTimeout', error: 'Receive timeout'));
      expect(r['failureKind'], 'receive_timeout');
      expect(r['failureLabel'], 'Receive timeout');
      expect(r['issueWorthy'], isTrue);
    });

    test('cancel readable is not issue-worthy', () {
      final r = networkReadableFrom(_net(errorType: 'cancel', error: 'cancelled'));
      expect(r['failureKind'], 'request_cancelled');
      expect(r['issueWorthy'], isFalse);
    });
  });
}
