import 'package:scout_models/scout_models.dart';
import 'package:scout_server/reports/report_service.dart';
import 'package:test/test.dart';

void main() {
  test('toPlainText renders kpis with deltas and tables', () {
    final report = Report(
      type: ReportType.executiveSummary.id,
      title: 'Executive Summary',
      projectName: 'Acme',
      from: DateTime.utc(2026, 1, 1),
      to: DateTime.utc(2026, 1, 8),
      generatedAt: DateTime.utc(2026, 1, 8),
      sections: const [
        ReportSection(
          title: 'Overview',
          kpis: [
            ReportKpi(label: 'Errors', value: '12', deltaPct: -25.0),
            ReportKpi(label: 'Open issues', value: '3'),
          ],
          tables: [
            ReportTable(title: 'Top issues', columns: ['Issue', 'Type', 'Version', 'Events'], rows: [
              ReportTableRow(cells: ['Crash A', 'crash', '2.4.1', '9'])
            ]),
          ],
        ),
      ],
    );

    final text = ReportService.toPlainText(report);
    expect(text, contains('Acme'));
    expect(text, contains('• Errors: 12 (-25%)'));
    expect(text, contains('• Open issues: 3'));
    expect(text, contains('Top issues:'));
    expect(text, contains('Crash A · crash · 2.4.1 · 9'));
  });

  test('balancedTopIssues collapses same endpoint regardless of status', () {
    final rows = ReportService.balancedTopIssues([
      {'title': 'GET /users/123 (404)', 'type': 'network', 'count': 5, 'version': '1.0.0'},
      {'title': 'GET /users/456 (500)', 'type': 'network', 'count': 7, 'version': '1.1.0'},
    ]);
    expect(rows.length, 1);
    expect(rows.single.cells[0], 'GET /users/:id');
    expect(rows.single.cells[2], '1.1.0');
    expect(rows.single.cells[3], '12');
  });

  test('balancedTopIssues guarantees one row per category', () {
    final issues = [
      for (var i = 0; i < 10; i++) {'title': 'err $i', 'type': 'error', 'count': 100 - i},
      {'title': 'rare crash', 'type': 'crash', 'count': 1},
    ];
    final rows = ReportService.balancedTopIssues(issues, limit: 8);
    expect(rows.any((r) => r.cells[1] == 'crash'), isTrue);
    expect(rows.length, 8);
  });

  test('engineering ranking prefers crash over huge transport volume', () {
    final rows = ReportService.balancedTopIssues(
      [
        {
          'title': 'GET /empCardImageM · Transport failure',
          'type': 'network',
          'count': 50000,
          'version': '1.0.0',
        },
        {
          'title': 'Null check operator used on a null value',
          'type': 'crash',
          'count': 24,
          'version': '1.0.0',
        },
        {
          'title': 'TimeoutException after 0:00:30',
          'type': 'error',
          'count': 100,
          'version': '1.0.0',
        },
      ],
      limit: 3,
      audience: ReportAudience.engineering,
    );
    expect(rows.first.cells[1], 'crash');
    expect(rows.map((r) => r.cells[1]).toList(), ['crash', 'error', 'network']);
  });
}
