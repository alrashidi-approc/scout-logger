import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/utils/id_mask.dart'
    show maskIdentifiers, maskNetworkReadable, maskUrlOrPath;

void main() {
  test('masks long numeric ids', () {
    expect(
      maskIdentifiers('/users/123456/orders/9876543210'),
      '/users/{id}/orders/{id}',
    );
  });

  test('masks uuid segments', () {
    expect(
      maskIdentifiers('/items/550e8400-e29b-41d4-a716-446655440000/edit'),
      '/items/{uuid}/edit',
    );
  });

  test('masks emails', () {
    expect(
      maskIdentifiers(
          'https://api.example.com/u/qa.tester@example.com/profile'),
      'https://api.example.com/u/{email}/profile',
    );
  });

  test('masks long hex/base64 tokens', () {
    expect(
      maskIdentifiers('/session/abcdef0123456789abcdef0123456789'),
      '/session/{token}',
    );
    expect(
      maskIdentifiers('/tok/YWJjZGVmZ2hpamtsbW5vcHFyc3R1dnd4eXoxMjM0'),
      '/tok/{token}',
    );
  });

  test('leaves short numbers alone', () {
    expect(maskIdentifiers('/v2/items/42'), '/v2/items/42');
  });

  test('maskUrlOrPath skips plain KPI text', () {
    expect(maskUrlOrPath('1234567 events'), '1234567 events');
    expect(
      maskUrlOrPath('/users/123456/profile'),
      '/users/{id}/profile',
    );
  });

  test('maskNetworkReadable masks title lines and request url', () {
    final masked = maskNetworkReadable({
      'title': 'GET /users/123456 failed',
      'lines': [
        'The app sent a GET request to https://api.example.com/users/123456.'
      ],
      'request': {
        'url': 'https://api.example.com/users/123456',
        'path': '/users/123456',
        'summary': 'GET /users/123456',
      },
      'faultLabel': 'HTTP 500',
    });
    expect(masked['title'], 'GET /users/{id} failed');
    expect(masked['lines'], [
      'The app sent a GET request to https://api.example.com/users/{id}.',
    ]);
    expect((masked['request'] as Map)['url'],
        'https://api.example.com/users/{id}');
    expect((masked['request'] as Map)['path'], '/users/{id}');
    expect(masked['faultLabel'], 'HTTP 500');
  });

  test('preserves readable path segments and still masks tokens', () {
    expect(
      maskIdentifiers(
          '/EPAChatbotAPIs-context-root/permissionTypes/getEmployeePermissionTypes'),
      '/EPAChatbotAPIs-context-root/permissionTypes/getEmployeePermissionTypes',
    );
    expect(maskIdentifiers('/employee-permission-types'),
        '/employee-permission-types');
    expect(
      maskIdentifiers('https://x.test/cb?next=/outbox&tok=${'ab' * 16}'),
      contains('{token}'),
    );
    const jwt =
        'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxIn0.signature';
    expect(maskIdentifiers('/f/$jwt'), '/f/{token}');
    expect(maskIdentifiers('/h/${'a' * 24}'), '/h/{token}');
    expect(maskIdentifiers('/h/${'ab' * 16}'), '/h/{token}');
    expect(
      maskIdentifiers('/tok/Ab12Cd34Ef56Gh78Ij90Kl12Mn34Op56'),
      '/tok/{token}',
    );
    expect(
        maskIdentifiers('/reset/readableWordHereTooLongXx'), '/reset/{token}');
  });
}
