import 'package:scout_models/scout_models.dart';
import 'package:scout_server/util/ids.dart';
import 'package:test/test.dart';

void main() {
  test('client id wins; otherwise identical retries share a hash id', () {
    expect(
      ingestEventId(
        clientId: 'abc',
        projectId: 'p',
        type: 'log',
        timestamp: '2026-01-01T00:00:00Z',
        payload: const {},
      ),
      'abc',
    );
    final a = ingestEventId(
      projectId: 'p',
      type: 'log',
      timestamp: '2026-01-01T00:00:00Z',
      payload: {'message': 'hi'},
    );
    final b = ingestEventId(
      projectId: 'p',
      type: 'log',
      timestamp: '2026-01-01T00:00:00Z',
      payload: {'message': 'hi'},
    );
    expect(a, b);
    expect(a.length, 32);
  });

  test('IngestEvent.fromJson reads id', () {
    final e = IngestEvent.fromJson({
      'id': 'evt-1',
      'type': 'log',
      'timestamp': '2026-01-01T00:00:00Z',
      'payload': {},
    });
    expect(e.id, 'evt-1');
  });
}
