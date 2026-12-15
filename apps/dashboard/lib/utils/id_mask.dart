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

  // Long hex or base64url-ish tokens (≥ 24) within a single path/query segment.
  // Do not allow `/` in the body — that would swallow whole paths.
  out = out.replaceAllMapped(
    RegExp(r'(?<=[/=\?&_\-.]|^)[A-Za-z0-9_\-+]{24,}={0,2}(?=[/=\?&_\-.]|$)'),
    (m) {
      final v = m.group(0)!;
      if (RegExp(r'^[0-9a-fA-F]+$').hasMatch(v) && v.length >= 24) return '{token}';
      if (RegExp(r'^[A-Za-z0-9_\-+]+={0,2}$').hasMatch(v) && v.length >= 24) return '{token}';
      return v;
    },
  );

  // Long digit runs (≥ 6) including national-id-like sequences.
  out = out.replaceAllMapped(RegExp(r'\d{6,}'), (_) => '{id}');

  return out;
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
