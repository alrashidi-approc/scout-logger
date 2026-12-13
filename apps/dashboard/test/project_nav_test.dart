import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/utils/project_nav.dart';

void main() {
  final items = projectNavItems(wafVisible: true, apiHitsVisible: true);

  test('primary screens stay in daily order', () {
    expect(
      [for (final i in items.where((e) => e.group == ProjectNavGroup.primary)) i.label],
      ['Overview', 'Issues', 'Friction', 'Events', 'Logged-in users'],
    );
  });

  test('notifications and settings are footer items', () {
    expect(
      [for (final i in items.where((e) => e.group == ProjectNavGroup.footer)) i.label],
      ['Notifications', 'Settings'],
    );
  });

  test('optional WAF and API hits stay in Advanced when enabled', () {
    final hidden = projectNavItems(wafVisible: false, apiHitsVisible: false);
    expect(hidden.any((e) => e.suffix == '/waf' || e.suffix == '/api-hits'), isFalse);
    expect(items.where((e) => e.group == ProjectNavGroup.advanced).map((e) => e.label), containsAll(['WAF rejects', 'API hits', 'Sessions', 'Server health']));
  });

  test('detail routes select the parent nav item', () {
    expect(items[projectNavIndexForPath(items, '/p/abc')].label, 'Overview');
    expect(items[projectNavIndexForPath(items, '/p/abc/issues/42')].label, 'Issues');
    expect(items[projectNavIndexForPath(items, '/p/abc/sessions/s1')].label, 'Sessions');
    expect(items[projectNavIndexForPath(items, '/p/abc/friction')].label, 'Friction');
    expect(projectNavIsAdvanced(items, projectNavIndexForPath(items, '/p/abc/friction')), isFalse);
    expect(projectNavIsAdvanced(items, projectNavIndexForPath(items, '/p/abc/analytics')), isTrue);
    expect(projectNavIsAdvanced(items, projectNavIndexForPath(items, '/p/abc/settings')), isFalse);
  });
}
