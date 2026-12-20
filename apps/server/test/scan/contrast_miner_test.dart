import 'package:scout_server/scan/contrast_miner.dart';
import 'package:scout_server/scan/session_outcome.dart';
import 'package:test/test.dart';

void main() {
  test('fisherExact is small when association is strong', () {
    final p = fisherExact(a: 30, b: 2, c: 5, d: 80);
    expect(p, lessThan(0.01));
  });

  test('BH FDR is monotone and at least as large as p', () {
    final q = benjaminiHochberg([0.001, 0.02, 0.04, 0.8]);
    expect(q[0], lessThanOrEqualTo(q[1]));
    expect(q[0], greaterThanOrEqualTo(0.001));
  });

  test('keeps a token that hurts sessions across 3 days', () {
    final sessions = <SessionSample>[
      for (var d = 1; d <= 3; d++) ...[
        for (var i = 0; i < 15; i++)
          SessionSample(
            tokens: const ['fail:POST /pay:receive_timeout'],
            outcome: SessionOutcome.bad,
            day: '2026-12-0$d',
          ),
        for (var i = 0; i < 40; i++)
          SessionSample(
            tokens: const ['screen:/home'],
            outcome: SessionOutcome.good,
            day: '2026-12-0$d',
          ),
      ],
    ];
    final mined = mineCandidates(sessions);
    expect(mined.any((c) => c.key == 'fail:POST /pay:receive_timeout'), isTrue);
  });

  test('drops a one-hour fluke that appears on one day only', () {
    final sessions = <SessionSample>[
      for (var i = 0; i < 30; i++)
        SessionSample(
          tokens: const ['fail:GET /x:no_response'],
          outcome: SessionOutcome.bad,
          day: '2026-12-01',
        ),
      for (var i = 0; i < 80; i++)
        SessionSample(tokens: const ['screen:/home'], outcome: SessionOutcome.good, day: '2026-12-01'),
    ];
    expect(mineCandidates(sessions), isEmpty);
  });
}
