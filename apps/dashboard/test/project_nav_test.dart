import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/utils/labels.dart';
import 'package:scout_dashboard/utils/project_nav.dart';

void main() {
  final items = projectNavItems(wafVisible: true, apiHitsVisible: true);
  final primaryOnly = projectNavItems(wafVisible: false, apiHitsVisible: false);

  test('sidebar is six primary hubs plus optional WAF / API hits', () {
    expect(
      items.where((e) => e.group == ProjectNavGroup.primary).map((e) => e.label).toList(),
      [
        Labels.home.label,
        'Issues',
        'Activity',
        'Insights',
        Labels.uptime.label,
        'Settings',
      ],
    );
    expect(
      items.where((e) => e.group == ProjectNavGroup.footer).map((e) => e.suffix).toList(),
      ['/api-hits', '/waf'],
    );
    expect(primaryOnly.every((e) => e.group == ProjectNavGroup.primary), isTrue);
  });

  test('legacy paths select the hub parent', () {
    expect(items[projectNavIndexForPath(items, '/p/abc')].label, Labels.home.label);
    expect(items[projectNavIndexForPath(items, '/p/abc/issues/42')].label, 'Issues');
    expect(items[projectNavIndexForPath(items, '/p/abc/triage')].label, 'Issues');
    expect(items[projectNavIndexForPath(items, '/p/abc/friction')].label, 'Issues');
    expect(items[projectNavIndexForPath(items, '/p/abc/sessions/s1')].label, 'Activity');
    expect(items[projectNavIndexForPath(items, '/p/abc/events')].label, 'Activity');
    expect(items[projectNavIndexForPath(items, '/p/abc/analytics')].label, 'Insights');
    expect(items[projectNavIndexForPath(items, '/p/abc/waf')].suffix, '/waf');
    expect(primaryOnly[projectNavIndexForPath(primaryOnly, '/p/abc/waf')].label, 'Insights');
    expect(items[projectNavIndexForPath(items, '/p/abc/health-check')].label, Labels.uptime.label);
    expect(items[projectNavIndexForPath(items, '/p/abc/notifications')].label, 'Settings');
    expect(items[projectNavIndexForPath(items, '/p/abc/settings')].label, 'Settings');
  });
}
