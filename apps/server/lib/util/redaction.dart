import 'dart:convert';
import 'dart:io';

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
};

/// Composite keys matched as a single lowered token (no split required).
const kDefaultCompositeKeys = {
  'securuser',
  'loginuser',
  'civilid',
  'nationalid',
  'securitypassword',
  'securpass',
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
final _urlInText = RegExp(r'(https?://[^\s<>"\]]+|www\.[^\s<>"\]]+)', caseSensitive: false);
final _amzQuery = RegExp(r'(X-Amz-[^=&]+)=([^&]*)', caseSensitive: false);
final _signatureEq = RegExp(r'((?:^|[&?])Signature=)([^&]*)', caseSensitive: false);
final _tokenPathKeywords = {'token', 'reset', 'verify', 'invite'};

/// Words from a key: camelCase + `_-.` separators, lowercased.
List<String> splitKeyWords(String key) {
  final out = <String>[];
  for (final part in key.split(_sepSplit)) {
    if (part.isEmpty) continue;
    final lowered = part.toLowerCase();
    if (lowered == part && !part.contains(RegExp(r'[A-Z]'))) {
      // already lower / no camel — still try camel on original for mixed
      final camel = _camelSplit.allMatches(part).map((m) => m.group(0)!.toLowerCase()).toList();
      if (camel.length > 1) {
        out.addAll(camel);
      } else {
        out.add(lowered);
      }
    } else {
      final camel = _camelSplit.allMatches(part).map((m) => m.group(0)!.toLowerCase()).toList();
      out.addAll(camel.isEmpty ? [lowered] : camel);
    }
  }
  if (out.isEmpty && key.isNotEmpty) out.add(key.toLowerCase());
  return out;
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
};

/// True when [key] should have its value redacted.
bool keyIsSensitive(String key, {Set<String> extraKeys = const {}}) {
  final compact = key.toLowerCase().replaceAll(RegExp(r'[_\-.\s]'), '');
  if (kRedactKeyAllowlist.contains(compact)) return false;
  if (kDefaultCompositeKeys.contains(compact)) return true;
  if (extraKeys.any((e) => e.toLowerCase().replaceAll(RegExp(r'[_\-.\s]'), '') == compact)) {
    return true;
  }
  // Extra keys may be full names matched case-insensitively.
  if (extraKeys.any((e) => e.toLowerCase() == key.toLowerCase())) return true;

  final words = splitKeyWords(key);
  for (final w in words) {
    if (kDefaultRedactWords.contains(w)) return true;
    if (extraKeys.any((e) => e.toLowerCase() == w)) return true;
  }
  // Composite extras that appear as joined words (security+password already covered by words).
  final joined = words.join();
  if (kDefaultCompositeKeys.contains(joined)) return true;
  return false;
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

Set<String> mergeExtraKeys({Map<String, dynamic>? settings, Set<String>? extra}) {
  return {...extraKeysFromEnv(), ...extraKeysFromSettings(settings), ...?extra};
}

class RedactResult {
  RedactResult(this.payload, this.count, {Set<String>? keys}) : keys = keys ?? {};
  final Map<String, dynamic> payload;
  final int count;
  final Set<String> keys;
}

/// Redact sensitive query params and path token segments in a URL.
String redactUrl(String url, {Set<String> extraKeys = const {}, RedactCounter? counter}) {
  if (url.isEmpty) return url;
  final c = counter ?? RedactCounter();
  var out = url;

  // Query / fragment style pairs (also covers relative ?a=b).
  out = out.replaceAllMapped(_queryPair, (m) {
    final k = _decode(m.group(1)!);
    if (keyIsSensitive(k, extraKeys: extraKeys) || _isAmzSigKey(k) || k.toLowerCase() == 'signature') {
      c.bump(k);
      return '${m.group(1)}=$kRedacted';
    }
    return m.group(0)!;
  });

  out = out.replaceAllMapped(_amzQuery, (m) {
    c.bump(m.group(1)!);
    return '${m.group(1)}=$kRedacted';
  });

  // Path segments — rebuild without Uri.replace so `{token}` / `[redacted]` stay literal.
  final qAt = out.indexOf('?');
  final hAt = out.indexOf('#');
  var pathEnd = out.length;
  if (qAt >= 0) pathEnd = qAt;
  if (hAt >= 0 && hAt < pathEnd) pathEnd = hAt;
  // Find path start after scheme://host
  var pathStart = 0;
  final schemeAt = out.indexOf('://');
  if (schemeAt >= 0) {
    final hostStart = schemeAt + 3;
    final slash = out.indexOf('/', hostStart);
    if (slash < 0 || slash >= pathEnd) {
      return out; // no path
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
  return out.substring(0, pathStart) + parts.join('/') + rest;
}

bool _isAmzSigKey(String k) => k.toLowerCase().startsWith('x-amz-');

bool _isTokenSegment(String seg) {
  final d = _decode(seg);
  if (d.isEmpty) return false;
  if (_jwt.hasMatch(d)) return true;
  if (_hex24.hasMatch(d)) return true;
  // base64url ≥32 with both letters and digits (avoid pure words)
  if (d.length >= 32 && _base64url.hasMatch(d) && RegExp(r'[A-Za-z]').hasMatch(d) && RegExp(r'\d').hasMatch(d)) {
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

/// Redact URLs and key=value pairs inside free text.
String redactText(String text, {Set<String> extraKeys = const {}, RedactCounter? counter}) {
  if (text.isEmpty) return text;
  final c = counter ?? RedactCounter();
  var out = text;
  out = out.replaceAllMapped(_urlInText, (m) => redactUrl(m.group(0)!, extraKeys: extraKeys, counter: c));
  out = out.replaceAllMapped(_queryPair, (m) {
    final k = _decode(m.group(1)!);
    if (keyIsSensitive(k, extraKeys: extraKeys) || _isAmzSigKey(k)) {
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

Map<String, dynamic> redactHeaders(Map headers, {Set<String> extraKeys = const {}, RedactCounter? counter}) {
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

/// Recursive JSON key redaction; also handles form `a=b&c=d` strings.
dynamic redactJsonBody(dynamic body, {Set<String> extraKeys = const {}, RedactCounter? counter}) {
  final c = counter ?? RedactCounter();
  if (body == null) return null;
  if (body is Map) {
    final out = <String, dynamic>{};
    body.forEach((k, v) {
      final key = k.toString();
      if (keyIsSensitive(key, extraKeys: extraKeys)) {
        c.bump(key);
        out[key] = kRedacted;
      } else {
        out[key] = redactJsonBody(v, extraKeys: extraKeys, counter: c);
      }
    });
    return out;
  }
  if (body is List) {
    return [for (final e in body) redactJsonBody(e, extraKeys: extraKeys, counter: c)];
  }
  if (body is String) {
    final trimmed = body.trim();
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
      try {
        final decoded = jsonDecode(trimmed);
        final redacted = redactJsonBody(decoded, extraKeys: extraKeys, counter: c);
        return jsonEncode(redacted);
      } catch (_) {}
    }
    if (trimmed.contains('=') && trimmed.contains('&')) {
      return trimmed.replaceAllMapped(_formPair, (m) {
        final k = _decode(m.group(1)!);
        if (keyIsSensitive(k, extraKeys: extraKeys)) {
          c.bump(k);
          return '${m.group(1)}=$kRedacted';
        }
        return m.group(0)!;
      });
    }
    return redactText(body, extraKeys: extraKeys, counter: c);
  }
  return body;
}

/// Deep-redact an ingest payload. Sets `payload.redaction = {v:1, n:count}` when count > 0.
RedactResult redactPayload(Map<String, dynamic> input, {Set<String> extraKeys = const {}}) {
  final c = RedactCounter();
  final payload = Map<String, dynamic>.from(input);

  void scrubStringField(Map<String, dynamic> map, String key) {
    final v = map[key];
    if (v is! String || v.isEmpty) return;
    final String next;
    if (key == 'curl') {
      next = redactText(v, extraKeys: extraKeys, counter: c);
    } else if (key == 'url' || key == 'path' || key == 'route' || key == 'query') {
      next = redactUrl(v, extraKeys: extraKeys, counter: c);
    } else {
      next = redactText(v, extraKeys: extraKeys, counter: c);
    }
    if (next != v) map[key] = next;
  }

  if (payload['message'] is String) {
    payload['message'] = redactText(payload['message'] as String, extraKeys: extraKeys, counter: c);
  }

  if (payload['route'] is String) {
    payload['route'] = redactUrl(payload['route'] as String, extraKeys: extraKeys, counter: c);
  }

  if (payload['overview'] is Map) {
    final overview = Map<String, dynamic>.from(payload['overview'] as Map);
    scrubStringField(overview, 'title');
    payload['overview'] = overview;
  }

  if (payload['diagnosis'] is Map) {
    final diagnosis = Map<String, dynamic>.from(payload['diagnosis'] as Map);
    scrubStringField(diagnosis, 'summary');
    payload['diagnosis'] = diagnosis;
  }

  if (payload['network'] is Map) {
    final network = Map<String, dynamic>.from(payload['network'] as Map);
    for (final k in ['url', 'path', 'curl', 'query', 'error']) {
      scrubStringField(network, k);
    }
    if (network['query'] is Map) {
      network['query'] = redactJsonBody(network['query'], extraKeys: extraKeys, counter: c);
    }
    if (network['headers'] is Map) {
      network['headers'] = redactHeaders(network['headers'] as Map, extraKeys: extraKeys, counter: c);
    }
    for (final part in ['request', 'response']) {
      if (network[part] is! Map) continue;
      final section = Map<String, dynamic>.from(network[part] as Map);
      for (final k in ['url', 'path', 'curl', 'query', 'error', 'summary']) {
        scrubStringField(section, k);
      }
      if (section['headers'] is Map) {
        section['headers'] = redactHeaders(section['headers'] as Map, extraKeys: extraKeys, counter: c);
      }
      if (section.containsKey('body')) {
        section['body'] = redactJsonBody(section['body'], extraKeys: extraKeys, counter: c);
      }
      network[part] = section;
    }
    if (network['responseBody'] != null) {
      network['responseBody'] = redactJsonBody(network['responseBody'], extraKeys: extraKeys, counter: c);
    }
    if (network['readable'] is Map) {
      final readable = Map<String, dynamic>.from(network['readable'] as Map);
      scrubStringField(readable, 'title');
      if (readable['lines'] is List) {
        readable['lines'] = [
          for (final line in readable['lines'] as List)
            line is String ? redactText(line, extraKeys: extraKeys, counter: c) : line,
        ];
      }
      if (readable['request'] is Map) {
        final req = Map<String, dynamic>.from(readable['request'] as Map);
        for (final k in ['url', 'path', 'summary']) {
          scrubStringField(req, k);
        }
        readable['request'] = req;
      }
      network['readable'] = readable;
    }
    payload['network'] = network;
  }

  if (payload['screen'] is Map) {
    final screen = Map<String, dynamic>.from(payload['screen'] as Map);
    scrubStringField(screen, 'currentRoute');
    payload['screen'] = screen;
  }

  if (payload['breadcrumbs'] is List) {
    payload['breadcrumbs'] = [
      for (final b in payload['breadcrumbs'] as List)
        if (b is Map)
          () {
            final m = Map<String, dynamic>.from(b);
            for (final k in ['url', 'message', 'route']) {
              scrubStringField(m, k);
            }
            return m;
          }()
        else
          b,
    ];
  }

  if (payload['screenTrail'] is List) {
    payload['screenTrail'] = [
      for (final s in payload['screenTrail'] as List)
        if (s is Map)
          () {
            final m = Map<String, dynamic>.from(s);
            scrubStringField(m, 'route');
            return m;
          }()
        else if (s is String)
          redactUrl(s, extraKeys: extraKeys, counter: c)
        else
          s,
    ];
  }

  if (payload['user'] is Map) {
    final user = Map<String, dynamic>.from(payload['user'] as Map);
    final next = <String, dynamic>{};
    user.forEach((k, v) {
      if (keyIsSensitive(k.toString(), extraKeys: extraKeys)) {
        c.bump(k.toString());
        next[k] = kRedacted;
      } else if (v is String) {
        next[k] = redactText(v, extraKeys: extraKeys, counter: c);
      } else {
        next[k] = redactJsonBody(v, extraKeys: extraKeys, counter: c);
      }
    });
    payload['user'] = next;
  }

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
