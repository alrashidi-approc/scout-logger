import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/utils/enhanced_event_brief.dart';
import 'package:scout_dashboard/utils/event_view.dart';

void main() {
  test('app hang bootstrap → verdict, identity evidence, caveat, next checks', () {
    final brief = EnhancedEventBrief.fromEvent(EventView(_hangEvent()));

    expect(brief.verdict, contains('App hang'));
    expect(brief.verdict, contains('device_bootstrap_launch-auth-retry-recovery'));
    expect(brief.caveat, isNotNull);
    expect(brief.caveat!, contains('symptom'));

    final labels = brief.evidence.map((e) => e.label).toList();
    expect(labels, contains('Device identity OK'));
    expect(labels, contains('Attestation enabled'));
    expect(labels, contains('HW attested'));

    final deviceOk = brief.evidence.firstWhere((e) => e.label == 'Device identity OK');
    expect(deviceOk.value, 'false');

    expect(brief.whatFailed.any((f) => f.label == 'Operation'), isTrue);
    expect(brief.timeline, isNotEmpty);
    expect(brief.timeline.any((b) => b.label.contains('ui_stuck_loading')), isTrue);
    expect(brief.nextChecks, isNotEmpty);
    expect(
      brief.nextChecks.any((n) => n.toLowerCase().contains('timeout') || n.contains('splash')),
      isTrue,
    );
  });

  test('diagnosis payload preferred for verdict when present', () {
    final brief = EnhancedEventBrief.fromEvent(EventView({
      'id': 'e1',
      'type': 'error',
      'occurredAt': '2026-12-16T11:29:20.636264Z',
      'payload': {
        'message': 'TimeoutException after 0:01:00.000000: Future not completed',
        'diagnosis': {
          'summary': 'Device bootstrap hung waiting on attestation',
          'likelyCause': 'Attestation call never returned',
          'confidence': 'medium',
          'nextSteps': ['Inspect attestation SDK logs', 'Add fail-open on splash'],
        },
        'context': {'area': 'app_hang', 'operation': 'device_bootstrap'},
        'screen': {'currentRoute': '/splash'},
        'device': {'platform': 'android'},
      },
    }));

    expect(brief.verdict, 'Device bootstrap hung waiting on attestation');
    expect(brief.caveat, isNull);
    expect(brief.nextChecks.first, contains('attestation'));
  });
}

Map<String, dynamic> _hangEvent() => {
      'id': '506b7a68dbe5db4cc1f205e4b0369cfa',
      'type': 'error',
      'occurredAt': '2026-12-16T11:29:20.636264Z',
      'userId': 'anonymous',
      'sessionId': 'e87e51c1-2dab-4b22-8ea4-4321bbd9d68c',
      'release': 'com.approc.mfa.egyptconsulate@1.1.1+137',
      'environment': 'production',
      'platform': 'android',
      'appVersion': '1.1.1+137',
      'country': 'AE',
      'message': 'TimeoutException after 0:01:00.000000: Future not completed',
      'payload': {
        'level': 'error',
        'category': 'crashing',
        'message': 'TimeoutException after 0:01:00.000000: Future not completed',
        'stack':
            '#0      Future.timeout.<anonymous closure> (dart:async/future_impl.dart:1042)\n'
            '#1      AppHangGuard.run (package:egypt_consulate/core/async/app_hang_guard.dart:20)\n'
            '#2      DeviceBootstrapCoordinator._startOwnedBootstrap (package:egypt_consulate/features/login/login_data/services/device_bootstrap_coordinator.dart:743)\n',
        'custom': {
          'ds_guest_ok': 'false',
          'ds_device_ok': 'false',
          'ds_device_cred_set': 'false',
          'ds_guest_cred_set': 'false',
          'ds_device_uuid_set': '',
          'ds_identity_state': '',
          'ds_attestation_enabled': 'true',
          'ds_hw_attested': '',
          'ds_attest_level': '',
          'sec_rooted': 'false',
          'sec_secure': 'true',
        },
        'device': {
          'platform': 'android',
          'deviceName': 'Xiaomi 22101316UG',
          'appVersion': '1.1.1',
          'buildNumber': '137',
          'connectivity': ['wifi'],
        },
        'screen': {
          'screenName': '/splash',
          'currentRoute': '/splash',
          'currentScreenMs': 306999,
        },
        'context': {
          'area': 'app_hang',
          'operation': 'device_bootstrap_launch-auth-retry-recovery',
          'hang_timeout_sec': '60',
          'ds_device_ok': 'false',
          'ds_guest_ok': 'false',
          'ds_attestation_enabled': 'true',
          'ds_hw_attested': '',
          'ds_attest_level': '',
          'sec_secure': 'true',
        },
        'breadcrumbs': [
          {
            'at': '2026-12-16T11:24:13.637078Z',
            'type': 'navigation',
            'label': '/splash',
            'route': '/splash',
          },
          {
            'at': '2026-12-16T11:24:15.065254Z',
            'type': 'network',
            'label': 'GET /khadamat-service/api/v1/mobile/app-version succeeded (200)',
            'statusCode': 200,
          },
          {
            'at': '2026-12-16T11:25:00.117984Z',
            'type': 'error',
            'label': 'Exception: ui_stuck_loading',
            'level': 'error',
            'category': 'ui',
          },
          {
            'at': '2026-12-16T11:25:21.867893Z',
            'type': 'error',
            'label': 'TimeoutException after 0:01:00.000000: Future not completed',
            'level': 'error',
            'category': 'crashing',
          },
        ],
      },
      'issue': {
        'id': 'a75d725abf313ec2068331dc8110ec68',
        'title': 'TimeoutException after 0:01:00.000000: Future not completed',
        'status': 'open',
        'eventCount': 163,
      },
    };
