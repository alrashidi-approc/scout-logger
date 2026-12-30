import 'dart:convert';
import 'dart:io';

import 'package:scout_models/scout_models.dart';

/// Replacement written in place of secret values (key stays visible).
const kRedacted = '[redacted]';

/// Default denylist words (matched after camelCase / `_-.` split, case-insensitive).
/// `pass` is whole-word only so `passenger` / `bypass` stay.
const kDefaultRedactWords = {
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
};

/// Composite keys matched as a single lowered token (no split required).
const kDefaultCompositeKeys = {
  'securuser',
  'loginuser',
  'civilid',
  'nationalid',
  'securitypassword',
  'securpass',
  'userid',
  'sessionid',
  'userpassword',
  'accesstoken',
  'refreshtoken',
};

final _camelSplit = RegExp(r'[A-Z]?[a-z]+|[A-Z]+(?![a-z])|\d+');
final _sepSplit = RegExp(r'[_\-.\s]+');
final _jwt = RegExp(r'eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+');
final _hex24 = RegExp(r'^[0-9a-fA-F]{24,}$');
final _uuid = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);
final _digitsOnly = RegExp(r'^\d+$');
final _base64url = RegExp(r'^[A-Za-z0-9_-]+$');
final _queryPair = RegExp(r'([^&=#?]+)=([^&#]*)');
final _formPair = RegExp(r'([^&=]+)=([^&]*)');
final _urlInText =
    RegExp(r'(https?://[^\s<>"\]]+|www\.[^\s<>"\]]+)', caseSensitive: false);
final _amzQuery = RegExp(r'(X-Amz-[^=&]+)=([^&]*)', caseSensitive: false);
final _signatureEq =
    RegExp(r'((?:^|[&?])Signature=)([^&]*)', caseSensitive: false);
final _userInfo =
    RegExp(r'^((?:[a-z][a-z0-9+.-]*:)?//)([^/@]+)@', caseSensitive: false);
final _tokenPathKeywords = {'token', 'reset', 'verify', 'invite'};

const _concatParts = {
  'password',
  'passwd',
  'pwd',
  'secret',
  'token',
  'otp',
  'auth',
  'session',
  'credential',
  'apikey',
  'key',
  'user',
  'access',
  'refresh',
  'client',
  'security',
  'secur',
  'login',
  'api',
  'app',
  'civil',
  'national',
  'id',
  'email',
  'phone',
  'mobile',
  'username',
};

const _urlKeys = {
  'url',
  'networkurl',
  'path',
  'route',
  'currentroute',
  'previousroute',
  'currentscreen',
  'screenname',
  'query',
  'curl',
};

const _keepValueKeys = {
  'id',
  'sessionid',
  'userid',
  'installid',
  'projectid',
  'eventid',
  'issueid',
  'fingerprint',
  'type',
  'timestamp',
  'method',
  'statuscode',
  'hasresponse',
  'platform',
  'environment',
  'release',
  'action',
  'level',
  'category',
  'route',
  'path',
  'url',
  'message',
  'title',
  'summary',
  'traceid',
  'occurredat',
  'startedat',
  'endedat',
  'lastseenat',
  'canonicalkey',
  'displayname',
  'aliasof',
  'navigationtype',
  'sessionaction',
  'actionname',
  'previoussessionend',
};

const _userIdentityKeys = {
  'email',
  'phone',
  'username',
  'name',
  'displayname',
  'mobile',
};

/// Words from a key: camelCase + `_-.` separators, lowercased.
List<String> splitKeyWords(String key) {
  final decoded = _decode(key);
  final out = <String>[];
  for (final part in decoded.split(_sepSplit)) {
    if (part.isEmpty) continue;
    final lowered = part.toLowerCase();
    final camel = _camelSplit
        .allMatches(part)
        .map((m) => m.group(0)!.toLowerCase())
        .toList();
    if (camel.length > 1) {
      out.addAll(camel);
    } else {
      out.add(lowered);
      final concat = _splitConcatenated(lowered);
      if (concat != null) out.addAll(concat);
    }
  }
  if (out.isEmpty && decoded.isNotEmpty) out.add(decoded.toLowerCase());
  return out;
}

List<String>? _splitConcatenated(String lowered) {
  if (lowered.length < 6 || !_concatParts.any(lowered.contains)) return null;
  final n = lowered.length;
  final prev = List<int>.filled(n + 1, -1);
  final ok = List<bool>.filled(n + 1, false);
  ok[0] = true;
  final parts = _concatParts.toList()
    ..sort((a, b) => b.length.compareTo(a.length));
  for (var i = 0; i < n; i++) {
    if (!ok[i]) continue;
    for (final p in parts) {
      if (i + p.length <= n && lowered.startsWith(p, i) && !ok[i + p.length]) {
        ok[i + p.length] = true;
        prev[i + p.length] = i;
      }
    }
  }
  if (!ok[n]) return null;
  final out = <String>[];
  for (var i = n; i > 0; i = prev[i]) {
    if (prev[i] < 0) return null;
    out.add(lowered.substring(prev[i], i));
  }
  return out.length > 1 ? out.reversed.toList() : null;
}

/// Structural keys that must stay (identity / routing), even if a denylist word is a substring.
const kRedactKeyAllowlist = {
  'id',
  'userid',
  'sessionid',
  'installid',
  'projectid',
  'type',
  'timestamp',
  'method',
  'statuscode',
  'hasresponse',
  'platform',
  'environment',
  'release',
  'action',
  'level',
  'category',
  'route',
  'path',
  'url',
  'message',
  'title',
  'summary',
  'sessionaction',
  'actionname',
  'previoussessionend',
};

String _compactKey(String key) =>
    _decode(key).toLowerCase().replaceAll(RegExp(r'[_\-.\s]'), '');

bool _extraKeyMatch(String key, String compact, Set<String> extraKeys) {
  if (extraKeys.any((e) => _compactKey(e) == compact)) return true;
  if (extraKeys.any((e) => e.toLowerCase() == key.toLowerCase())) return true;
  return false;
}

bool _matchesDenylist(String key, {Set<String> extraKeys = const {}}) {
  final compact = _compactKey(key);
  if (kDefaultCompositeKeys.contains(compact)) return true;
  if (_extraKeyMatch(key, compact, extraKeys)) return true;
  final words = splitKeyWords(key);
  for (final w in words) {
    if (kDefaultRedactWords.contains(w)) return true;
    if (extraKeys.any((e) => e.toLowerCase() == w)) return true;
  }
  final joined = words.join();
  if (kDefaultCompositeKeys.contains(joined)) return true;
  return false;
}

/// True when [key] should have its value redacted.
bool keyIsSensitive(String key, {Set<String> extraKeys = const {}}) {
  final compact = _compactKey(key);
  if (kRedactKeyAllowlist.contains(compact)) return false;
  return _matchesDenylist(key, extraKeys: extraKeys) || keyIsPersonalId(key);
}

/// Query / fragment / displayed identifier keys — ignores [kRedactKeyAllowlist].
bool keyIsSensitiveQuery(String key, {Set<String> extraKeys = const {}}) {
  final compact = _compactKey(key);
  if (compact == 'id') return false;
  if (_matchesDenylist(key, extraKeys: extraKeys)) return true;
  const personal = {
    'userid',
    'sessionid',
    'civilid',
    'nationalid',
    'username',
    'email',
    'phone',
    'mobile',
  };
  return personal.contains(compact) || keyIsPersonalId(key);
}

Set<String> extraKeysFromEnv() {
  final raw = Platform.environment['REDACT_EXTRA_KEYS']?.trim() ?? '';
  if (raw.isEmpty) return {};
  return {
    for (final p in raw.split(RegExp(r'[,;\s]+')))
      if (p.trim().isNotEmpty) p.trim(),
  };
}

Set<String> extraKeysFromSettings(Map<String, dynamic>? settings) {
  if (settings == null) return {};
  final redaction = settings['redaction'];
  if (redaction is! Map) return {};
  final raw = redaction['extraKeys'];
  if (raw is! List) return {};
  return {
    for (final e in raw)
      if (e.toString().trim().isNotEmpty) e.toString().trim(),
  };
}

Set<String> mergeExtraKeys(
    {Map<String, dynamic>? settings, Set<String>? extra}) {
  return {...extraKeysFromEnv(), ...extraKeysFromSettings(settings), ...?extra};
}

class RedactResult {
  RedactResult(this.payload, this.count, {Set<String>? keys})
      : keys = keys ?? {};
  final Map<String, dynamic> payload;
  final int count;
  final Set<String> keys;
}

bool _querySensitive(String k, Set<String> extraKeys) =>
    keyIsSensitiveQuery(k, extraKeys: extraKeys) ||
    _isAmzSigKey(k) ||
    k.toLowerCase() == 'signature';

/// Redact sensitive query params and path token segments in a URL.
String redactUrl(String url,
    {Set<String> extraKeys = const {}, RedactCounter? counter}) {
  if (url.isEmpty) return url;
  final c = counter ?? RedactCounter();
  var out = url.replaceFirstMapped(_userInfo, (m) {
    c.bump('userinfo');
    return '${m.group(1)}$kRedacted@';
  });

  out = out.replaceAllMapped(_queryPair, (m) {
    final k = _decode(m.group(1)!);
    if (_querySensitive(k, extraKeys)) {
      c.bump(k);
      return '${m.group(1)}=$kRedacted';
    }
    return m.group(0)!;
  });

  out = out.replaceAllMapped(_amzQuery, (m) {
    c.bump(m.group(1)!);
    return '${m.group(1)}=$kRedacted';
  });

  final qAt = out.indexOf('?');
  final hAt = out.indexOf('#');
  var pathEnd = out.length;
  if (qAt >= 0) pathEnd = qAt;
  if (hAt >= 0 && hAt < pathEnd) pathEnd = hAt;
  var pathStart = 0;
  final schemeAt = out.indexOf('://');
  if (schemeAt >= 0) {
    final hostStart = schemeAt + 3;
    final slash = out.indexOf('/', hostStart);
    if (slash < 0 || slash >= pathEnd) {
      return out;
    }
    pathStart = slash;
  }
  final pathPart = out.substring(pathStart, pathEnd);
  final rest = out.substring(pathEnd);
  final parts = pathPart.split('/');
  for (var i = 0; i < parts.length; i++) {
    final seg = parts[i];
    if (seg.isEmpty) continue;
    final prev = i > 0 ? parts[i - 1].toLowerCase() : '';
    if (_isTokenSegment(seg) || _tokenPathKeywords.contains(prev)) {
      if (!_digitsOnly.hasMatch(seg) && !_uuid.hasMatch(seg)) {
        c.bump('path');
        parts[i] = '{token}';
      }
    }
  }
  var rebuilt = out.substring(0, pathStart) + parts.join('/') + rest;
  final hash = rebuilt.indexOf('#');
  if (hash >= 0) {
    final frag = rebuilt.substring(hash + 1);
    if (frag.contains('=')) {
      rebuilt =
          '${rebuilt.substring(0, hash + 1)}${redactUrl(frag, extraKeys: extraKeys, counter: c)}';
    }
  }
  return rebuilt;
}

bool _isAmzSigKey(String k) => k.toLowerCase().startsWith('x-amz-');

bool _isTokenSegment(String seg) {
  final d = _decode(seg);
  if (d.isEmpty) return false;
  if (_jwt.hasMatch(d)) return true;
  if (_hex24.hasMatch(d)) return true;
  if (d.length >= 32 &&
      _base64url.hasMatch(d) &&
      RegExp(r'[A-Za-z]').hasMatch(d) &&
      RegExp(r'\d').hasMatch(d)) {
    return true;
  }
  return false;
}

String _decode(String s) {
  if (!s.contains('%')) return s;
  try {
    return Uri.decodeQueryComponent(s);
  } catch (_) {
    return s;
  }
}

bool _looksLikeUrl(String s) =>
    s.contains('://') ||
    s.startsWith('/') ||
    s.contains('?') ||
    s.contains('#');

/// Redact URLs and key=value pairs inside free text.
String redactText(String text,
    {Set<String> extraKeys = const {}, RedactCounter? counter}) {
  if (text.isEmpty) return text;
  final c = counter ?? RedactCounter();
  var out = text;
  out = out.replaceAllMapped(_urlInText,
      (m) => redactUrl(m.group(0)!, extraKeys: extraKeys, counter: c));
  out = out.replaceAllMapped(_queryPair, (m) {
    final k = _decode(m.group(1)!);
    if (_querySensitive(k, extraKeys)) {
      c.bump(k);
      return '${m.group(1)}=$kRedacted';
    }
    return m.group(0)!;
  });
  out = out.replaceAllMapped(_jwt, (m) {
    c.bump('jwt');
    return kRedacted;
  });
  out = out.replaceAllMapped(_signatureEq, (m) {
    c.bump('Signature');
    return '${m.group(1)}$kRedacted';
  });
  return out;
}

Map<String, dynamic> redactHeaders(Map headers,
    {Set<String> extraKeys = const {}, RedactCounter? counter}) {
  final c = counter ?? RedactCounter();
  final out = <String, dynamic>{};
  headers.forEach((k, v) {
    final key = k.toString();
    if (keyIsSensitive(key, extraKeys: extraKeys) || _headerAlways(key)) {
      c.bump(key);
      out[key] = kRedacted;
    } else if (v is String) {
      out[key] = redactText(v, extraKeys: extraKeys, counter: c);
    } else {
      out[key] = v;
    }
  });
  return out;
}

bool _headerAlways(String key) {
  final k = key.toLowerCase();
  return k == 'authorization' ||
      k == 'cookie' ||
      k == 'set-cookie' ||
      k == 'x-api-key' ||
      k == 'x-auth-token' ||
      k == 'epamobkey' ||
      k == 'appapikey';
}

bool _formLike(String trimmed) {
  if (!trimmed.contains('=') || !trimmed.contains('&')) return false;
  if (trimmed.contains('://') ||
      trimmed.contains('?') ||
      trimmed.contains(' ') ||
      trimmed.startsWith('/')) {
    return false;
  }
  return true;
}

/// Recursive JSON key redaction; also handles form `a=b&c=d` strings.
dynamic redactJsonBody(dynamic body,
    {Set<String> extraKeys = const {}, RedactCounter? counter}) {
  final c = counter ?? RedactCounter();
  if (body == null) return null;
  if (body is Map) {
    final out = <String, dynamic>{};
    body.forEach((k, v) {
      final key = k.toString();
      if (keyIsSensitive(key, extraKeys: extraKeys)) {
        c.bump(key);
        out[key] = kRedacted;
      } else if (key.toLowerCase() == 'query' && v is Map) {
        out[key] = _redactQueryMap(v, extraKeys: extraKeys, counter: c);
      } else {
        out[key] = redactJsonBody(v, extraKeys: extraKeys, counter: c);
      }
    });
    return out;
  }
  if (body is List) {
    return [
      for (final e in body) redactJsonBody(e, extraKeys: extraKeys, counter: c)
    ];
  }
  if (body is String) {
    final trimmed = body.trim();
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
      try {
        final decoded = jsonDecode(trimmed);
        final redacted =
            redactJsonBody(decoded, extraKeys: extraKeys, counter: c);
        return jsonEncode(redacted);
      } catch (_) {}
    }
    var next = body;
    if (_looksLikeUrl(trimmed) || trimmed.contains('=')) {
      next = redactUrl(next, extraKeys: extraKeys, counter: c);
    }
    if (_formLike(trimmed)) {
      next = next.replaceAllMapped(_formPair, (m) {
        final k = _decode(m.group(1)!);
        if (_querySensitive(k, extraKeys) ||
            keyIsSensitive(k, extraKeys: extraKeys)) {
          c.bump(k);
          return '${m.group(1)}=$kRedacted';
        }
        return m.group(0)!;
      });
    }
    return redactText(next, extraKeys: extraKeys, counter: c);
  }
  return body;
}

Map<String, dynamic> _redactQueryMap(
  Map query, {
  required Set<String> extraKeys,
  required RedactCounter counter,
}) {
  final out = <String, dynamic>{};
  query.forEach((k, v) {
    final key = k.toString();
    if (_querySensitive(key, extraKeys)) {
      counter.bump(key);
      out[key] = kRedacted;
    } else if (v is String) {
      out[key] = redactText(v, extraKeys: extraKeys, counter: counter);
    } else {
      out[key] = redactEventData(v, extraKeys: extraKeys, counter: counter);
    }
  });
  return out;
}

bool _keepStructural(String compact, {required int depth, String? parent}) {
  if (!_keepValueKeys.contains(compact) &&
      !kRedactKeyAllowlist.contains(compact)) {
    return false;
  }
  if (compact == 'id' ||
      compact == 'sessionid' ||
      compact == 'userid' ||
      compact == 'installid' ||
      compact == 'projectid') {
    return depth == 0 || parent == 'user' || parent == 'session';
  }
  return true;
}

String _scrubString(String key, String v,
    {required Set<String> extraKeys, required RedactCounter counter}) {
  final compact = _compactKey(key);
  if (compact == 'curl' ||
      compact == 'message' ||
      compact == 'label' ||
      compact == 'name') {
    var next = v;
    if (_looksLikeUrl(v) || v.contains('=')) {
      next = redactUrl(next, extraKeys: extraKeys, counter: counter);
    }
    return redactText(next, extraKeys: extraKeys, counter: counter);
  }
  if (_urlKeys.contains(compact) || _looksLikeUrl(v)) {
    return redactUrl(v, extraKeys: extraKeys, counter: counter);
  }
  return redactText(v, extraKeys: extraKeys, counter: counter);
}

/// Recursive redacted copy of event / session / breadcrumb data. Idempotent.
dynamic redactEventData(
  dynamic value, {
  Set<String> extraKeys = const {},
  RedactCounter? counter,
  int depth = 0,
  String? parent,
}) {
  final c = counter ?? RedactCounter();
  if (value == null) return null;
  if (value is Map) {
    final out = <String, dynamic>{};
    value.forEach((k, v) {
      final key = k.toString();
      final compact = _compactKey(key);
      if (compact == 'headers' && v is Map) {
        out[key] = redactHeaders(v, extraKeys: extraKeys, counter: c);
        return;
      }
      if (compact == 'query' && v is Map) {
        out[key] = _redactQueryMap(v, extraKeys: extraKeys, counter: c);
        return;
      }
      if (compact == 'redaction') {
        out[key] = v;
        return;
      }
      final identityField =
          parent == 'user' && _userIdentityKeys.contains(compact);
      final sensitive = !identityField &&
          (keyIsSensitive(key, extraKeys: extraKeys) ||
              (!_keepStructural(compact, depth: depth, parent: parent) &&
                  keyIsSensitiveQuery(key, extraKeys: extraKeys)));
      if (sensitive &&
          !_keepStructural(compact, depth: depth, parent: parent) &&
          v is! Map &&
          v is! List) {
        c.bump(key);
        out[key] = kRedacted;
        return;
      }
      if (compact == 'body' || compact == 'responsebody') {
        out[key] = redactJsonBody(v, extraKeys: extraKeys, counter: c);
      } else if (v is String) {
        out[key] = _scrubString(key, v, extraKeys: extraKeys, counter: c);
      } else {
        out[key] = redactEventData(v,
            extraKeys: extraKeys,
            counter: c,
            depth: depth + 1,
            parent: compact);
      }
    });
    return out;
  }
  if (value is List) {
    return [
      for (final e in value)
        e is String && _looksLikeUrl(e)
            ? redactUrl(e, extraKeys: extraKeys, counter: c)
            : redactEventData(e,
                extraKeys: extraKeys, counter: c, depth: depth, parent: parent),
    ];
  }
  if (value is String) {
    return _looksLikeUrl(value)
        ? redactUrl(value, extraKeys: extraKeys, counter: c)
        : redactText(value, extraKeys: extraKeys, counter: c);
  }
  return value;
}

/// Sanitize a read response copy. Never writes; ignores stored `redaction.v`.
Map<String, dynamic> redactReadMap(Map<String, dynamic> input,
    {Set<String> extraKeys = const {}}) {
  final walked = redactEventData(input, extraKeys: extraKeys);
  return walked is Map<String, dynamic>
      ? walked
      : Map<String, dynamic>.from(input);
}

/// Deep-redact an ingest payload. Sets `payload.redaction = {v:1, n:count}` when count > 0.
RedactResult redactPayload(Map<String, dynamic> input,
    {Set<String> extraKeys = const {}}) {
  final c = RedactCounter();
  final walked = redactEventData(input, extraKeys: extraKeys, counter: c);
  final payload = walked is Map<String, dynamic>
      ? walked
      : Map<String, dynamic>.from(input);
  if (c.count > 0) {
    payload['redaction'] = {'v': 1, 'n': c.count};
  }
  return RedactResult(payload, c.count, keys: c.keys);
}

class RedactCounter {
  int count = 0;
  final Set<String> keys = {};

  void bump(String key) {
    count++;
    keys.add(key);
  }
}
