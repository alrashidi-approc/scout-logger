/// Masks identifiers in URLs/paths for display and copy (not server fingerprints).
String maskIdentifiers(String input) {
  if (input.isEmpty) return input;
  var out = input;

  // Emails first so they aren't partially eaten by digit/token rules.
  out = out.replaceAllMapped(
    RegExp(r'[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}', caseSensitive: false),
    (_) => '{email}',
  );

  // UUID (with or without braces).
  out = out.replaceAllMapped(
    RegExp(
      r'\{?[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\}?',
    ),
    (_) => '{uuid}',
  );

  // JWT
  out = out.replaceAll(
    RegExp(r'eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+'),
    '{token}',
  );

  // X-Amz-* signature values
  out = out.replaceAllMapped(
    RegExp(r'(X-Amz-[^=&\s/]+)=([^&\s]*)', caseSensitive: false),
    (m) => '${m.group(1)}={token}',
  );

  out = _maskPathAndQuery(out);

  // Long digit runs (≥ 6) including national-id-like sequences.
  out = out.replaceAllMapped(RegExp(r'\d{6,}'), (_) => '{id}');

  return out;
}

const _tokenPathKeywords = {'token', 'reset', 'verify', 'invite'};

String _maskPathAndQuery(String input) {
  if (!input.contains('/') &&
      !input.contains('?') &&
      !input.contains('#') &&
      !input.startsWith('http')) {
    return _maskTokenRuns(input, pathWords: false);
  }
  final hash = input.indexOf('#');
  final beforeHash = hash < 0 ? input : input.substring(0, hash);
  final frag = hash < 0 ? '' : input.substring(hash);
  final q = beforeHash.indexOf('?');
  final pathPart = q < 0 ? beforeHash : beforeHash.substring(0, q);
  final query = q < 0 ? '' : beforeHash.substring(q);
  return '${_maskPathSegments(pathPart)}${_maskQueryOrFragment(query)}${_maskQueryOrFragment(frag)}';
}

String _maskPathSegments(String pathPart) {
  if (pathPart.isEmpty) return pathPart;
  final parts = pathPart.split('/');
  for (var i = 0; i < parts.length; i++) {
    final seg = parts[i];
    if (seg.isEmpty) continue;
    final prev = i > 0 ? parts[i - 1].toLowerCase() : '';
    if (_tokenPathKeywords.contains(prev)) {
      parts[i] = '{token}';
      continue;
    }
    parts[i] = _maskSegment(seg, pathWords: true);
  }
  return parts.join('/');
}

String _maskQueryOrFragment(String raw) {
  if (raw.isEmpty) return raw;
  return raw.replaceAllMapped(
    RegExp(r'([?&#]?)([^=&#]+)=([^&#]*)'),
    (m) =>
        '${m.group(1)}${m.group(2)}=${_maskSegment(m.group(3)!, pathWords: false)}',
  );
}

String _maskSegment(String raw, {required bool pathWords}) {
  if (raw.isEmpty) return raw;
  final decoded = _decodeSeg(raw);
  if (_jwtLike(decoded) || _jwtLike(raw)) return '{token}';
  if (_hexId(decoded) || _hexId(raw)) return '{token}';
  if (pathWords && _wordLikeSegment(decoded)) return raw;
  if (_mixedToken(decoded) || _mixedToken(raw)) return '{token}';
  if (decoded != raw &&
      (_hexId(decoded) || _mixedToken(decoded) || _jwtLike(decoded))) {
    return '{token}';
  }
  if (!pathWords) return _maskTokenRuns(raw, pathWords: false);
  return raw;
}

String _decodeSeg(String s) {
  if (!s.contains('%')) return s;
  try {
    return Uri.decodeComponent(s);
  } catch (_) {
    return s;
  }
}

bool _jwtLike(String s) =>
    RegExp(r'^eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$').hasMatch(s);

bool _hexId(String s) {
  final compact = s.replaceAll(RegExp(r'[%_\-]'), '');
  return compact.length >= 16 && RegExp(r'^[0-9a-fA-F]+$').hasMatch(compact);
}

bool _mixedToken(String s) {
  final compact = s.replaceAll(RegExp(r'%[0-9A-Fa-f]{2}'), 'XX');
  if (compact.length >= 32 &&
      RegExp(r'^[A-Za-z0-9_\-]+$').hasMatch(s) &&
      RegExp(r'[A-Za-z]').hasMatch(s) &&
      RegExp(r'\d').hasMatch(s)) {
    return true;
  }
  if (compact.length >= 24 &&
      RegExp(r'^(?:[A-Za-z0-9_\-+]|%[0-9A-Fa-f]{2})+={0,2}$').hasMatch(s) &&
      !_wordLikeSegment(_decodeSeg(s))) {
    return true;
  }
  return false;
}

bool _wordLikeSegment(String s) {
  if (s.isEmpty || s.length > 64) return false;
  if (!RegExp(r'^[A-Za-z]+(?:[-_][A-Za-z]+)*$').hasMatch(s) &&
      !RegExp(r'^[A-Za-z]+$').hasMatch(s)) {
    return false;
  }
  final parts = s
      .split(RegExp(r'[-_]+'))
      .expand(_camelParts)
      .where((p) => p.isNotEmpty)
      .toList();
  if (parts.isEmpty || parts.any((p) => p.length > 20)) return false;
  if (!parts.any((p) => p.length >= 4)) return false;
  for (final p in parts) {
    if (p.length >= 8 && p == p.toUpperCase()) return false;
    if (p.length >= 8 && !RegExp(r'[a-z]').hasMatch(p)) return false;
  }
  return true;
}

Iterable<String> _camelParts(String part) {
  final matches = RegExp(r'[A-Z]?[a-z]+|[A-Z]+(?![a-z])|\d+')
      .allMatches(part)
      .map((m) => m.group(0)!)
      .toList();
  return matches.isEmpty ? [part] : matches;
}

String _maskTokenRuns(String input, {required bool pathWords}) {
  return input.replaceAllMapped(
    RegExp(
        r'(?<=[/=\?&_\-.]|^)(?:[A-Za-z0-9_\-+]|%[0-9A-Fa-f]{2}){16,}={0,2}(?=[/=\?&_\-.]|$)'),
    (m) {
      final v = m.group(0)!;
      if (pathWords && _wordLikeSegment(_decodeSeg(v))) return v;
      if (_hexId(v) || _mixedToken(v)) return '{token}';
      return v;
    },
  );
}

/// Mask URL/path-like strings only (avoids mangling plain KPI numbers).
String maskUrlOrPath(String input) {
  if (input.isEmpty) return input;
  if (input.contains('/') ||
      input.contains('@') ||
      input.startsWith('http') ||
      input.contains('://')) {
    return maskIdentifiers(input);
  }
  return input;
}

/// Masks title/lines/request URL fields in a network-readable map for display.
Map<String, dynamic> maskNetworkReadable(Map<String, dynamic> readable) {
  if (readable.isEmpty) return readable;
  final out = Map<String, dynamic>.from(readable);
  final title = out['title'];
  if (title is String) out['title'] = maskIdentifiers(title);
  final lines = out['lines'];
  if (lines is List) {
    out['lines'] = [
      for (final line in lines) line is String ? maskIdentifiers(line) : line,
    ];
  }
  final request = out['request'];
  if (request is Map) {
    final r = Map<String, dynamic>.from(request);
    for (final key in ['url', 'path', 'summary']) {
      final v = r[key];
      if (v is String) r[key] = maskIdentifiers(v);
    }
    out['request'] = r;
  }
  return out;
}
