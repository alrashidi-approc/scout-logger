import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/utils/user_identity.dart';

void main() {
  group('maskUserLabel', () {
    test('uses first letter of name', () {
      expect(maskUserLabel(displayName: 'Alice', userId: 'u1'), 'A•••');
    });

    test('falls back to email then short id', () {
      expect(maskUserLabel(email: 'bob@example.com', userId: 'u1'), 'B•••');
      expect(maskUserLabel(userId: 'abcdefghijklmnop'), 'abcdefgh…mnop');
    });

    test('never echoes phone or email in masked form', () {
      final masked = maskUserLabel(email: 'secret@x.com', phone: '5551234567', userId: 'id');
      expect(masked.contains('secret'), isFalse);
      expect(masked.contains('5551234567'), isFalse);
    });
  });

  group('affectedUsersFromEvents', () {
    test('dedupes by user id and skips guests', () {
      final users = affectedUsersFromEvents([
        {
          'userId': 'u1',
          'payload': {
            'user': {'id': 'u1', 'email': 'a@x.com', 'displayName': 'Ann'},
          },
        },
        {
          'userId': 'u1',
          'payload': {
            'user': {'id': 'u1', 'email': 'a@x.com'},
          },
        },
        {
          'userId': '550e8400-e29b-41d4-a716-446655440000',
          'payload': {
            'user': {'id': '550e8400-e29b-41d4-a716-446655440000'},
            'device': {'installId': '550e8400-e29b-41d4-a716-446655440000'},
          },
        },
        {
          'userId': 'u2',
          'payload': {
            'user': {'id': 'u2', 'email': 'b@x.com'},
          },
        },
      ]);
      expect(users.map((u) => u['userId']), ['u1', 'u2']);
      expect(users.first['displayName'], 'Ann');
    });
  });
}
