import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/utils/nav.dart';

void main() {
  group('detailParentCrumb', () {
    test('issue detail → Issues list', () {
      final crumb = detailParentCrumb('/p/abc/issues/iss-1', 'abc');
      expect(crumb?.label, 'Issues');
      expect(crumb?.location, '/p/abc/issues');
    });

    test('hub list is not a detail', () {
      expect(detailParentCrumb('/p/abc/issues', 'abc'), isNull);
      expect(detailParentCrumb('/p/abc/activity', 'abc'), isNull);
    });

    test('event and enhanced', () {
      final event = detailParentCrumb('/p/abc/events/e1', 'abc');
      expect(event?.label, 'Events');
      expect(event?.location, contains('activity'));

      final enhanced = detailParentCrumb('/p/abc/events/e1/enhanced', 'abc');
      expect(enhanced?.label, 'Event');
      expect(enhanced?.location, '/p/abc/events/e1');
    });
  });
}
