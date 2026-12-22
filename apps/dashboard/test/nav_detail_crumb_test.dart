import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/utils/nav.dart';

void main() {
  group('detailParentCrumb', () {
    test('issue detail → Issues list', () {
      final crumb = detailParentCrumb('/p/abc/issues/iss-1', 'abc');
      expect(crumb?.label, 'Issues');
      expect(crumb?.location, '/p/abc/issues');
    });

    test('hub pages go back home', () {
      expect(detailParentCrumb('/p/abc', 'abc'), isNull);
      expect(detailParentCrumb('/p/abc/issues', 'abc')?.location, '/p/abc');
      expect(detailParentCrumb('/p/abc/activity', 'abc')?.label, 'Home');
      expect(detailParentCrumb('/p/abc/insights', 'abc')?.location, '/p/abc');
      expect(detailParentCrumb('/p/abc/uptime', 'abc')?.location, '/p/abc');
      expect(detailParentCrumb('/p/abc/settings', 'abc')?.location, '/p/abc');
    });

    test('event and enhanced', () {
      final event = detailParentCrumb('/p/abc/events/e1', 'abc');
      expect(event?.label, 'Events');
      expect(event?.location, contains('activity'));

      final enhanced = detailParentCrumb('/p/abc/events/e1/enhanced', 'abc');
      expect(enhanced?.label, 'Event');
      expect(enhanced?.location, '/p/abc/events/e1');
    });

    test('nested labs and notification pages go back to settings', () {
      expect(detailParentCrumb('/p/abc/labs/logs', 'abc')?.location, contains('tab=labs'));
      expect(detailParentCrumb('/p/abc/labs/problems', 'abc')?.label, 'Labs');
      expect(detailParentCrumb('/p/abc/notifications/manage', 'abc')?.location, contains('tab=notifications'));
    });

    test('session, device, and user details keep their list parents', () {
      expect(detailParentCrumb('/p/abc/sessions/s1', 'abc')?.label, 'Sessions');
      expect(detailParentCrumb('/p/abc/devices/d1', 'abc')?.label, 'Devices');
      expect(detailParentCrumb('/p/abc/users/u1', 'abc')?.label, 'Users');
    });
  });

  group('dashboardBackCrumb', () {
    test('project pages reuse the parent crumb', () {
      expect(dashboardBackCrumb('/p/abc/activity', 'abc')?.label, 'Home');
      expect(dashboardBackCrumb('/p/abc', 'abc'), isNull);
    });

    test('alerts and admin pages go back to Projects', () {
      expect(dashboardBackCrumb('/alerts', null)?.location, '/projects');
      expect(dashboardBackCrumb('/admin/users', null)?.label, 'Projects');
      expect(dashboardBackCrumb('/admin/notifications', null)?.location, '/projects');
      expect(dashboardBackCrumb('/projects', null), isNull);
    });
  });
}
