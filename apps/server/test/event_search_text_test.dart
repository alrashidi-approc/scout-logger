import 'package:scout_server/util/event_filters.dart';
import 'package:scout_server/util/event_search_text.dart';
import 'package:test/test.dart';

void main() {
  test('keeps message, route, and user id', () {
    final text = eventSearchText(
      {
        'message': 'POST /orders',
        'user': {'id': 'user-9'},
        'network': {'url': 'https://api.test/orders', 'method': 'POST'},
        'screen': {'currentRoute': '/checkout'},
      },
      userId: 'user-9',
    );

    expect(text, contains('POST /orders'));
    expect(text, contains('https://api.test/orders'));
    expect(text, contains('/checkout'));
    expect(text, contains('user-9'));
  });

  test('strips bodies and PII from the search document', () {
    final text = eventSearchText(
      {
        'message': 'POST /orders',
        'user': {
          'id': 'user-9',
          'phone': '+966511122233',
          'email': 'alice@example.com',
          'name': 'Alice Smith',
          'username': 'alice',
        },
        'network': {
          'url': 'https://api.test/orders',
          'method': 'POST',
          'request': {'body': '{"sku":"ORD-7781-JSON"}'},
          'response': {'body': '{"ref":"REF-4412-JSON"}'},
        },
      },
      userId: 'user-9',
    );

    expect(text, isNot(contains('ORD-7781-JSON')));
    expect(text, isNot(contains('REF-4412-JSON')));
    expect(text, isNot(contains('+966511122233')));
    expect(text, isNot(contains('alice@example.com')));
    expect(text, isNot(contains('Alice Smith')));
    expect(text, isNot(contains('alice')));
    expect(text, isNot(contains('{')));
  });

  test('caps the whole document at 1 KB', () {
    final text = eventSearchText({
      'message': 'm' * 4000,
      'network': {'url': 'https://api.test/${'p' * 4000}'},
    });

    expect(eventSearchTextLimit, 1024);
    expect(text.length, lessThanOrEqualTo(1024));
  });

  test('event search SQL reads the stored search_text column', () {
    expect(sqlEventSearchText(), contains('search_text'));
    expect(sqlEventSearchText(alias: 'e'), contains('e.search_text'));
    expect(sqlEventSearchText(), isNot(contains("payload->'user'->>'email'")));
  });
}
