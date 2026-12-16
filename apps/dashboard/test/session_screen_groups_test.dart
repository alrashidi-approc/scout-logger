import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/utils/session_screen_groups.dart';

void main() {
  group('groupSessionByScreens', () {
    test('uses screenTrail as spine and nests API session events by time', () {
      final groups = groupSessionByScreens(
        screens: [
          {'route': '/splash', 'at': '2026-12-16T06:23:07Z', 'navigationType': 'go'},
          {'route': '/family_members', 'at': '2026-12-16T06:24:24Z', 'navigationType': 'go'},
          {
            'route': '/family_members/create',
            'at': '2026-12-16T06:24:28Z',
            'navigationType': 'go',
          },
        ],
        activity: [
          {
            'type': 'lifecycle',
            'route': '/family_members/create',
            'message': 'App foregrounded',
            'at': '2026-12-16T06:44:05Z',
          },
          {
            'type': 'network',
            'route': '/family_members/create',
            'message': 'POST upload failed',
            'at': '2026-12-16T06:44:07Z',
            'statusCode': 422,
          },
        ],
        events: [
          {
            'id': 'e1',
            'type': 'network',
            'occurredAt': '2026-12-16T06:44:06.5Z',
            'message': 'POST /ocr/sessions succeeded (200)',
            'route': 'cs-api.mfa.gov.eg/khadamat-service/api/v1/mobile/ocr/sessions',
            'statusCode': '200',
          },
          {
            'id': 'e2',
            'type': 'network',
            'occurredAt': '2026-12-16T06:44:07Z',
            'message': 'POST upload failed with HTTP 422',
            'route': 'cs-api.mfa.gov.eg/.../upload',
            'statusCode': '422',
            'isCurrent': false,
          },
          {
            'id': 'e3',
            'type': 'network',
            'occurredAt': '2026-12-16T06:44:07.1Z',
            'message': 'ServerFailure',
            'route': '/family_members/create',
            'isCurrent': true,
          },
        ],
      );

      expect(groups.map((g) => g.route).toList(), [
        '/splash',
        '/family_members',
        '/family_members/create',
      ]);
      expect(groups[0].items, isEmpty);
      expect(groups[1].items, isEmpty);

      final create = groups[2];
      // Network breadcrumbs skipped when sessionEvents exist; lifecycle kept.
      expect(create.items.any((e) => e['message'] == 'App foregrounded'), isTrue);
      expect(create.items.any((e) => e['id'] == 'e1'), isTrue);
      expect(create.items.any((e) => e['id'] == 'e2'), isTrue);
      expect(create.items.any((e) => e['id'] == 'e3'), isTrue);
      // API host path must not become its own "screen" group.
      expect(groups.any((g) => g.route.contains('cs-api')), isFalse);
    });

    test('without screenTrail does not invent screens from API routes', () {
      final groups = groupSessionByScreens(
        events: [
          {
            'id': 'e1',
            'occurredAt': '2026-12-16T06:44:06Z',
            'message': 'GET banners',
            'route': 'cs-api.mfa.gov.eg/banners',
          },
          {
            'id': 'e2',
            'occurredAt': '2026-12-16T06:44:07Z',
            'message': 'ServerFailure',
            'route': '/family_members/create',
          },
        ],
      );
      expect(groups.map((g) => g.route), containsAll(['(session)', '/family_members/create']));
      expect(groups.any((g) => g.route.contains('cs-api')), isFalse);
    });
  });

  test('looksLikeAppScreenRoute', () {
    expect(looksLikeAppScreenRoute('/family_members/create'), isTrue);
    expect(looksLikeAppScreenRoute('cs-api.mfa.gov.eg/ocr'), isFalse);
    expect(looksLikeAppScreenRoute('https://x.test/a'), isFalse);
  });
}
