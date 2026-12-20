import 'screen_key.dart';

const semanticRoles = [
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
];

class RoleGuess {
  const RoleGuess({required this.role, required this.confidence});

  final String role;
  final double confidence;
}

const _tokens = <String, List<String>>{
  'auth': ['login', 'signin', 'sign-in', 'auth', 'otp', 'verify', 'tasjeel', 'dkhul'],
  'onboarding': ['onboarding', 'welcome', 'intro', 'start'],
  'home': ['home', 'dashboard', 'main', 'root'],
  'search': ['search', 'find', 'query', 'bahth'],
  'listing': ['list', 'listing', 'index', 'catalog'],
  'detail': ['detail', 'details', 'item', 'show'],
  'booking': ['book', 'appointment', 'reserve', 'slot', 'mawid', 'hajz'],
  'payment': ['pay', 'payment', 'invoice', 'daf'],
  'checkout': ['checkout', 'cart', 'basket'],
  'upload': ['upload', 'image', 'photo', 'attachment', 'scan', 'ocr'],
  'profile': ['profile', 'account', 'me', 'user', 'hesab'],
  'settings': ['settings', 'setting', 'preferences'],
  'notifications': ['notification', 'notifications', 'alerts'],
  'support': ['support', 'help', 'contact', 'faq'],
};

RoleGuess? guessRole(String key, {bool firstAfterLaunch = false}) {
  final tokens = _keyTokens(key);
  for (final role in semanticRoles) {
    final dict = _tokens[role];
    if (dict == null) continue;
    if (tokens.any(dict.contains)) {
      return RoleGuess(role: role, confidence: 0.8);
    }
  }
  if (!firstAfterLaunch) return null;
  final auth = tokens.any(_tokens['auth']!.contains);
  return RoleGuess(role: auth ? 'auth' : 'home', confidence: 0.6);
}

String? roleToken(dynamic value) {
  if (value is! String || !value.startsWith(r'$role.')) return null;
  final suffix = value.substring(r'$role.'.length);
  return semanticRoles.contains(suffix) ? suffix : null;
}

String canonicalRoleKey(String kind, String key, Map<String, String> aliasToCanonical) {
  if (kind != 'screen') return key;
  final normalized = normalizeScreenKey(key);
  return aliasToCanonical[normalized] ?? aliasToCanonical[key] ?? normalized;
}

Set<String> _keyTokens(String key) {
  final lower = key.toLowerCase();
  final stripped = lower.replaceAll(RegExp(r'^/+|/+$'), '');
  final out = <String>{stripped};
  for (final seg in lower.split(RegExp(r'[/\s]+'))) {
    if (seg.isEmpty) continue;
    out.add(seg);
    out.addAll(seg.split(RegExp(r'[_\-]+')).where((p) => p.isNotEmpty));
  }
  return out;
}
