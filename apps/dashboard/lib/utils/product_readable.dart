/// Turns product `custom` / `context` maps into scannable title, chips, and lines.
Map<String, dynamic> productReadableFrom(Map<String, dynamic> fields) {
  if (fields.isEmpty) return const {};

  final lines = <String>[];
  // Keep support ids first and exact so they can be copied into the allow list.
  const lead = ['blockedId', 'deviceId'];
  void addLine(String key, dynamic value) {
    if (value is Map || value is List) return;
    final line = productHumanLine(key, value);
    if (line != null) lines.add(line);
  }

  for (final key in lead) {
    if (fields.containsKey(key)) addLine(key, fields[key]);
  }
  for (final e in fields.entries) {
    if (lead.contains(e.key)) continue;
    addLine(e.key, e.value);
  }
  if (lines.isEmpty) return const {};

  const priority = [
    'error_code',
    'status_code',
    'error_message',
    'area',
    'failure_layer',
    'step',
    'stage',
    'outcome',
    'operation',
    'attempt',
    'entrypoint',
    'platform_code',
    'sec_vpn',
  ];

  final chips = <Map<String, String>>[];
  for (final key in priority) {
    if (!fields.containsKey(key)) continue;
    final v = fields[key];
    if (v is Map || v is List || v == null) continue;
    final s = v.toString().trim();
    if (s.isEmpty) continue;
    // Keep chips short — long Arabic/server messages stay in lines/title.
    if (key == 'error_message' && s.length > 48) continue;
    chips.add({'label': humanizeProductKey(key), 'value': prettyProductScalar(v)});
  }

  return {
    'title': _title(fields, lines),
    'chips': chips,
    'lines': lines,
  };
}

String? productHumanLine(String key, dynamic value) {
  if (value == null) return null;
  if (value is Map || value is List) return null;
  final label = humanizeProductKey(key);
  if (value is bool) return '$label is ${value ? 'enabled' : 'disabled'}';
  if (value is String) {
    final t = value.trim();
    if (t.isEmpty) return null;
    if (t == 'true' || t == 'false') {
      return '$label is ${t == 'true' ? 'enabled' : 'disabled'}';
    }
    return '$label: ${prettyProductScalar(t)}';
  }
  return '$label: ${prettyProductScalar(value)}';
}

String humanizeProductKey(String key) {
  final parts = _splitKey(key);
  if (parts.isEmpty) return key;
  return parts.map(_aliasOrTitle).join(' ');
}

/// Pretty-print a scalar token (`device_guard` → `Device Guard`). Keeps routes/URLs.
String prettyProductScalar(dynamic v) {
  if (v is bool) return v ? 'enabled' : 'disabled';
  final s = v.toString().trim();
  if (s.startsWith('/') || s.contains('://') || s.contains('@')) return s;
  // Keep machine codes (OCR_001, HTTP_422) and UUIDs intact for triage copy/paste.
  if (RegExp(r'^[A-Za-z][A-Za-z0-9]*(?:_[A-Za-z0-9]+)+$').hasMatch(s) &&
      RegExp(r'\d').hasMatch(s)) {
    return s;
  }
  if (_uuid.hasMatch(s)) return s;
  return _prettyScalar(v);
}

final _uuid = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);

String _title(Map<String, dynamic> fields, List<String> lines) {
  String? pick(String k) {
    final v = fields[k];
    if (v == null || v is Map || v is List) return null;
    final s = v.toString().trim();
    return s.isEmpty ? null : prettyProductScalar(s);
  }

  final errorMessage = pick('error_message');
  final errorCode = pick('error_code');
  final status = pick('status_code');
  if (errorMessage != null) {
    final prefix = [
      if (errorCode != null) errorCode,
      if (status != null) 'HTTP $status',
    ].join(' · ');
    return prefix.isEmpty ? errorMessage : '$prefix — $errorMessage';
  }

  final layer = pick('failure_layer');
  final step = pick('step') ?? pick('stage');
  final outcome = pick('outcome');
  final operation = pick('operation');
  final attempt = pick('attempt');

  final bits = <String>[
    if (layer != null) layer,
    if (step != null) 'at $step',
    if (outcome != null) outcome,
    if (attempt != null && outcome == null) 'attempt $attempt',
  ];
  if (bits.isNotEmpty) return bits.join(' · ');
  if (operation != null) return operation;
  if (errorCode != null) {
    return status != null ? '$errorCode · HTTP $status' : errorCode;
  }
  return lines.first;
}

String _prettyScalar(dynamic v) {
  if (v is bool) return v ? 'enabled' : 'disabled';
  final s = v.toString().trim();
  if (s.contains(' ')) return s;
  if (_uuid.hasMatch(s)) return s;
  if (s.contains('_') || s.contains('-')) {
    return s.split(RegExp(r'[_\-]+')).where((p) => p.isNotEmpty).map(_aliasOrTitle).join(' ');
  }
  if (RegExp(r'^[a-z][a-z0-9]*$').hasMatch(s)) return _aliasOrTitle(s);
  return s;
}

List<String> _splitKey(String key) {
  final out = <String>[];
  for (final chunk in key.split(RegExp(r'[_\-\s]+'))) {
    if (chunk.isEmpty) continue;
    final buf = StringBuffer();
    for (var i = 0; i < chunk.length; i++) {
      final c = chunk[i];
      final isUpper = c.toUpperCase() == c && c.toLowerCase() != c;
      if (isUpper && buf.isNotEmpty) {
        out.add(buf.toString());
        buf.clear();
      }
      buf.write(c);
    }
    if (buf.isNotEmpty) out.add(buf.toString());
  }
  return out;
}

String _aliasOrTitle(String part) {
  final lower = part.toLowerCase();
  const aliases = {
    'sec': 'Security',
    'hw': 'Hardware',
    'vpn': 'VPN',
    'auth': 'Auth',
    'id': 'ID',
    'url': 'URL',
    'api': 'API',
    'os': 'OS',
    'ip': 'IP',
    'uid': 'User ID',
    'uuid': 'UUID',
    'json': 'JSON',
    'http': 'HTTP',
    'https': 'HTTPS',
    'ssl': 'SSL',
    'tls': 'TLS',
    'db': 'DB',
    'ui': 'UI',
    'ux': 'UX',
  };
  final alias = aliases[lower];
  if (alias != null) return alias;
  if (part.length <= 3 && part.toUpperCase() == part) return part;
  return '${lower[0].toUpperCase()}${lower.substring(1)}';
}
