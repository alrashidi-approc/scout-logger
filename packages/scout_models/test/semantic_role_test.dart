import 'package:scout_models/scout_models.dart';
import 'package:test/test.dart';

void main() {
  test('fixed role list v1', () {
    expect(semanticRoles, [
      'auth',
      'onboarding',
      'home',
      'search',
      'listing',
      'detail',
      'booking',
      'payment',
      'checkout',
      'upload',
      'profile',
      'settings',
      'notifications',
      'support',
      'other',
    ]);
  });

  test('EN and AR-transliteration tokens map to roles', () {
    expect(guessRole('/login')!.role, 'auth');
    expect(guessRole('/tasjeel')!.role, 'auth');
    expect(guessRole('/mawid')!.role, 'booking');
    expect(guessRole('/pay')!.role, 'payment');
    expect(guessRole('/checkout')!.role, 'checkout');
    expect(guessRole('GET /search')!.role, 'search');
    expect(guessRole('/upload-photo')!.role, 'upload');
    expect(guessRole('/profile')!.role, 'profile');
    expect(guessRole('/home')!.role, 'home');
  });

  test('first screen after launch is home or auth', () {
    expect(guessRole('/splash', firstAfterLaunch: true)!.role, anyOf('home', 'auth'));
    expect(guessRole('/unknown-xyz'), isNull);
  });

  test(r'roleToken parses $role.auth and rejects others', () {
    expect(roleToken(r'$role.auth'), 'auth');
    expect(roleToken(r'$role.not_a_role'), isNull);
    expect(roleToken('/login'), isNull);
  });
}
