import 'package:scout_models/scout_models.dart';

import 'id_mask.dart';

const _hidden = '[hidden]';

final _camelSplit = RegExp(r'[A-Z]?[a-z]+|[A-Z]+(?![a-z])|\d+');
final _sepSplit = RegExp(r'[_\-.\s]+');
final _queryPair = RegExp(r'([?&]?)([^=&\s#?/]+)=([^&\s#]*)');
final _jwt = RegExp(r'eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+');
final _amz = RegExp(r'(X-Amz-[^=&\s]+)=([^&\s]*)', caseSensitive: false);

const _denyWords = {
  'password',
  'passwd',
  'pass',
  'pwd',
  'secret',
  'token',
  'otp',
  'pin',
  'auth',
  'authorization',
  'cookie',
  'session',
  'signature',
  'sig',
  'credential',
  'apikey',
  'api_key',
  'key',
  'username',
  'email',
  'phone',
  'mobile',
  'securpass',
  'securuser',
  'securitypassword',
  'loginuser',
  'civilid',
  'nationalid',
  'userid',
  'sessionid',
  'userpassword',
  'accesstoken',
};

bool _keySensitive(String key) {
  var decoded = key;
  if (key.contains('%')) {
    try {
      decoded = Uri.decodeQueryComponent(key);
    } catch (_) {}
  }
  final compact = decoded.toLowerCase().replaceAll(RegExp(r'[_\-.\s]'), '');
  if ({'id', 'path', 'url', 'route', 'message'}.contains(compact)) {
    return false;
  }
  if (_denyWords.contains(compact)) return true;
  if (keyIsPersonalId(decoded)) return true;
  if (decoded.toLowerCase().startsWith('x-amz-')) return true;
  final words = <String>[];
  for (final part in decoded.split(_sepSplit)) {
    if (part.isEmpty) continue;
    words.addAll(
        _camelSplit.allMatches(part).map((m) => m.group(0)!.toLowerCase()));
  }
  for (final w in words) {
    if (_denyWords.contains(w)) return true;
  }
  return _denyWords.contains(words.join());
}

/// Hide secret query values then mask identifiers for safe on-screen text.
String safeText(String input, {int? maxLen}) {
  if (input.isEmpty) return input;
  var out = input;
  out = out.replaceAllMapped(_queryPair, (m) {
    final key = Uri.decodeQueryComponent(m.group(2)!);
    if (_keySensitive(key)) return '${m.group(1)}${m.group(2)}=$_hidden';
    return m.group(0)!;
  });
  out = out.replaceAllMapped(_amz, (m) => '${m.group(1)}=$_hidden');
  out = out.replaceAll(_jwt, '{token}');
  out = maskIdentifiers(out);
  out = _dedupeRepeatedUrls(out);
  if (maxLen != null && out.length > maxLen) {
    out = '${out.substring(0, maxLen)}…';
  }
  return out;
}

/// Collapse the same URL appearing ≥2 times in a title (Egypt duplicate titles).
String _dedupeRepeatedUrls(String input) {
  final urls = RegExp(r'https?://\S+', caseSensitive: false)
      .allMatches(input)
      .map((m) => m.group(0)!)
      .toList();
  if (urls.length < 2) return input;
  final seen = <String>{};
  var out = input;
  for (final u in urls) {
    if (!seen.add(u)) {
      out = out.replaceFirst(u, '').replaceAll(RegExp(r'\s{2,}'), ' ').trim();
    }
  }
  return out;
}

/// True when a header/body key should hide its value even in raw mode (until Reveal).
bool isSensitiveDisplayKey(String key) => _keySensitive(key);

String safeHeaderValue(String key, String value, {bool revealed = false}) {
  if (revealed) return value;
  return isSensitiveDisplayKey(key) ? _hidden : safeText(value);
}

/// Path + redacted query, without scheme or host.
String safePathQuery(String url) {
  final safe = safeText(url);
  final noHash = safe.split('#').first;
  final q = noHash.indexOf('?');
  final pathPart = q < 0 ? noHash : noHash.substring(0, q);
  final query = q < 0 ? '' : noHash.substring(q);
  final scheme = pathPart.indexOf('://');
  if (scheme < 0) return '$pathPart$query';
  final slash = pathPart.indexOf('/', scheme + 3);
  final path = slash < 0 ? '/' : pathPart.substring(slash);
  return '$path$query';
}
