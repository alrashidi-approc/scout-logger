import 'package:scout_server/util/ingest_rollups.dart';
import 'package:test/test.dart';

void main() {
  test('receive buckets truncate to UTC minute and hour', () {
    final at = DateTime.utc(2026, 12, 13, 10, 15, 30, 12);
    expect(receiveMinute(at), DateTime.utc(2026, 12, 13, 10, 15));
    expect(receiveHour(at), DateTime.utc(2026, 12, 13, 10));
  });

  test('device hour is occurred_at truncated to the UTC hour', () {
    expect(
      deviceHour(DateTime.utc(2026, 12, 13, 9, 40, 1)),
      DateTime.utc(2026, 12, 13, 9),
    );
  });

  test('latency buckets follow 100 / 300 / 1000 / 3000 ms edges', () {
    expect(latencyBucket(80), 'lt100');
    expect(latencyBucket(100), 'lt300');
    expect(latencyBucket(299), 'lt300');
    expect(latencyBucket(300), 'lt1000');
    expect(latencyBucket(999), 'lt1000');
    expect(latencyBucket(1000), 'lt3000');
    expect(latencyBucket(2999), 'lt3000');
    expect(latencyBucket(3000), 'gte3000');
    expect(latencyBucket(null), isNull);
  });

  test('actor hash prefers install id over user id', () {
    expect(actorHash(userId: 'u1', installId: 'i1'), 'i1');
    expect(actorHash(userId: 'u1', installId: null), 'u1');
    expect(actorHash(userId: null, installId: null), isNull);
    expect(issueActorHash(userId: 'u1', installId: 'i1'), 'i1');
    expect(issueActorHash(userId: 'u1', installId: null), isNot('u1'));
    expect(issueActorHash(userId: 'u1', installId: null), issueActorHash(userId: 'u1'));
    expect(issueActorHash(userId: null, installId: null), isNull);
  });
}
