import 'package:scout_models/scout_models.dart';
import 'package:test/test.dart';

void main() {
  test('normalizeScreenKey lowercases, strips query, trailing slash, and ids', () {
    expect(normalizeScreenKey('  /Login/  '), '/login');
    expect(normalizeScreenKey('/users/42?x=1'), '/users/:id');
    expect(normalizeScreenKey('/u/550e8400-e29b-41d4-a716-446655440000'), '/u/:id');
    expect(normalizeScreenKey('/login%20screen'), '/login screen');
  });

  test('normalizeScreenKey does not strip EPA/Egypt network prefixes', () {
    expect(
      normalizeScreenKey('/123/EPAMobileAppServices/resources/empCardImageM'),
      '/:id/epamobileappservices/resources/empcardimagem',
    );
  });

  test('merge suggestions: separator, Screen suffix, typo, plural', () {
    final pairs = screenMergeSuggestions(['/login', '/login_screen', '/logins', '/paymnt', '/payment']);
    expect(pairs.any((p) => {p.a, p.b}.containsAll(['/login', '/login_screen'])), isTrue);
    expect(pairs.any((p) => {p.a, p.b}.containsAll(['/login', '/logins'])), isTrue);
    expect(pairs.any((p) => {p.a, p.b}.containsAll(['/payment', '/paymnt'])), isTrue);
  });
}
