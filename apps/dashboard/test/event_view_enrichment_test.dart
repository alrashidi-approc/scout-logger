import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/utils/event_view.dart';
import 'package:scout_dashboard/utils/product_readable.dart';

void main() {
  Map<String, dynamic> ocrFailureEvent() => {
        'id': '5af988c6965270ad102055e699fc2e29',
        'type': 'network',
        'message': 'ServerFailure',
        'environment': 'production',
        'platform': 'ios',
        'appVersion': '1.1.1+137',
        'country': 'AE',
        'payload': {
          'level': 'error',
          'category': 'network',
          'message': 'ServerFailure',
          'stack': '#0 OcrScout.fail (package:egypt_consulate/core/logging/ocr_scout.dart:48)\n',
          'screen': {
            'screenName': '/family_members/create',
            'currentRoute': '/family_members/create',
          },
          'device': {
            'platform': 'ios',
            'deviceModel': 'iPhone 13 Pro Max',
            'manufacturer': 'Apple',
            'connectivity': ['wifi'],
            'batteryLevel': '0.90',
            'osVersion': '27.2.1',
          },
          'context': {
            'area': 'ocr',
            'outcome': 'session_upload_failed',
            'error_code': 'OCR_001',
            'status_code': '422',
            'error_message':
                'جودة الصورة غير كافية تعذر معاينة المستند. يرجى التقاط صورة أوضح والمحاولة مرة أخرى',
            'sec_vpn': 'true',
          },
          'custom': {
            'sec_vpn': 'true',
            'sec_rooted': 'false',
          },
          'breadcrumbs': [
            {
              'type': 'network',
              'level': 'info',
              'method': 'POST',
              'url': 'https://cs-api.mfa.gov.eg/khadamat-service/api/v1/mobile/ocr/sessions',
              'statusCode': 200,
              'message': 'POST /ocr/sessions succeeded (200)',
            },
            {
              'type': 'network',
              'level': 'error',
              'method': 'POST',
              'url':
                  'https://cs-api.mfa.gov.eg/khadamat-service/api/v1/mobile/ocr/sessions/d8168b2a/upload',
              'statusCode': 422,
              'durationMs': 508,
              'errorType': 'badResponse',
              'message': 'POST .../upload failed with HTTP 422',
            },
          ],
          'screenTrail': [
            {
              'route': '/family_members',
              'screenName': '/family_members',
              'navigationType': 'go',
            },
            {
              'route': '/family_members/create',
              'screenName': '/family_members/create',
              'navigationType': 'go',
            },
          ],
        },
        'enrichment': {
          'geo': {'source': 'ip', 'country': 'AE', 'countryName': 'United Arab Emirates'},
        },
        'issue': {'id': 'iss1', 'title': 'ServerFailure', 'eventCount': 129},
      };

  group('EventView OCR-style failure without payload.network', () {
    late EventView view;

    setUp(() => view = EventView(ocrFailureEvent()));

    test('infers network from last failing breadcrumb', () {
      expect(view.networkRaw, isEmpty);
      expect(view.networkInferred, isTrue);
      expect(view.method, 'POST');
      expect(view.url, contains('/ocr/sessions/'));
      expect(view.url, contains('/upload'));
      expect(view.statusCode, '422');
      expect(view.networkReadable['title'], contains('422'));
      expect(view.networkOutcome, isNot(equals('—')));
    });

    test('surfaces failure context on Details helpers', () {
      expect(view.errorCode, 'OCR_001');
      expect(view.errorMessage, contains('جودة الصورة'));
      expect(view.failureOutcome, 'session_upload_failed');
      expect(view.failureArea, 'ocr');

      final fields = view.failureFields();
      expect(fields.map((f) => f.label), containsAll(['Error message', 'Error code', 'HTTP status']));
      expect(fields.firstWhere((f) => f.label == 'Error code').value, 'OCR_001');
    });

    test('summary prefers screenTrail and includes failure facts', () {
      final lines = view.summaryLines();
      expect(lines, contains('Error code: OCR_001'));
      expect(lines.any((l) => l.startsWith('Error:') && l.contains('جودة الصورة')), isTrue);
      expect(lines, contains('HTTP status: 422'));
      expect(lines, contains('Screen trail: 2 steps'));
      expect(lines, contains('Device: iPhone 13 Pro Max'));
      expect(lines, contains('Connectivity: wifi'));
      expect(
        lines.any((l) => l.contains('navigation type')),
        isFalse,
        reason: 'screenTrail has navigationType — do not warn from activity breadcrumbs',
      );
    });

    test('device fields include connectivity', () {
      expect(
        view.deviceFields().any((f) => f.label == 'Connectivity' && f.value == 'wifi'),
        isTrue,
      );
    });
  });

  group('productReadable OCR context', () {
    test('title and chips highlight error code and status', () {
      final r = productReadableFrom({
        'error_code': 'OCR_001',
        'status_code': '422',
        'error_message': 'Image quality is insufficient',
        'outcome': 'session_upload_failed',
        'area': 'ocr',
        'sec_vpn': 'true',
      });
      expect(r['title'], contains('OCR_001'));
      expect(r['title'], contains('422'));
      expect(r['title'], contains('Image quality'));
      final chips = (r['chips'] as List).cast<Map>();
      expect(chips.map((c) => c['label']), containsAll(['Error Code', 'Status Code', 'Area', 'Security VPN']));
    });
  });
}
