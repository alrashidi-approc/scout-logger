import '../util/redaction.dart';

const alertPayloadAllow = {
  'severity',
  'title',
  'projectName',
  'metric',
  'before',
  'after',
  'observed',
  'expected',
  'window',
  'environment',
  'route',
  'screen',
  'release',
  'hint',
  'action',
  'findingUrl',
  'sessionId',
  'sessionUrl',
  'precision',
  'labeled',
  'incidentId',
  'patterns',
  'kind',
  'test',
};

const _bannedKeys = {
  'user_id',
  'userid',
  'userId',
  'install_id',
  'installid',
  'ip',
  'email',
  'device',
  'device_id',
  'deviceId',
  'message',
  'body',
  'secret',
  'token',
  'password',
};

Map<String, dynamic> sanitizeAlertPayload(Map<String, dynamic> raw) {
  final out = <String, dynamic>{};
  for (final e in raw.entries) {
    if (_bannedKeys.contains(e.key) || !alertPayloadAllow.contains(e.key)) continue;
    final v = e.value;
    if (v is String) {
      out[e.key] = redactText(v);
    } else if (v is List) {
      out[e.key] = [
        for (final item in v)
          if (item is String) redactText(item) else if (item is num || item is bool) item,
      ];
    } else if (v is num || v is bool) {
      out[e.key] = v;
    }
  }
  return out;
}

String formatAlertText(Map<String, dynamic> payload) {
  final p = sanitizeAlertPayload(payload);
  final sev = '${p['severity'] ?? 'medium'}'.toUpperCase();
  final test = p['test'] == true ? 'TEST ' : '';
  final lines = <String>[
    '[$test$sev] ${p['title'] ?? 'Detector alert'}',
    if (p['projectName'] != null) 'Project: ${p['projectName']}',
    if (p['metric'] != null || p['before'] != null)
      'Signal: ${p['metric'] ?? 'metric'} ${p['before'] ?? '—'} → ${p['after'] ?? '—'}'
          '${p['window'] != null ? ' · ${p['window']}' : ''}',
    [
      if (p['environment'] != null) p['environment'],
      if (p['route'] != null) p['route'],
      if (p['screen'] != null) p['screen'],
      if (p['release'] != null) 'release ${p['release']}',
    ].whereType<Object>().join(' · '),
    if (p['hint'] != null) 'Hint: ${p['hint']}',
    if (p['action'] != null) 'Action: ${p['action']}',
    if (p['patterns'] is List && (p['patterns'] as List).isNotEmpty)
      'Patterns: ${(p['patterns'] as List).join(', ')}',
    if (p['findingUrl'] != null) 'Finding: ${p['findingUrl']}',
    if (p['sessionUrl'] != null) 'Session: ${p['sessionUrl']}',
    if (p['precision'] != null)
      'shadow precision ${p['precision']} over ${p['labeled'] ?? 0} labels',
    if (p['incidentId'] != null) 'Incident: ${p['incidentId']}',
  ];
  return redactText(lines.where((l) => l.trim().isNotEmpty).join('\n'));
}

bool alertPayloadHasIdentity(Map<String, dynamic> payload) {
  bool walk(Object? node) {
    if (node is Map) {
      for (final e in node.entries) {
        if (_bannedKeys.contains(e.key.toString())) return true;
        if (walk(e.value)) return true;
      }
    } else if (node is List) {
      for (final item in node) {
        if (walk(item)) return true;
      }
    }
    return false;
  }

  return walk(payload);
}
