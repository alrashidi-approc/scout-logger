/// Whole document cap. The trigram index stores this, not `payload`.
const eventSearchTextLimit = 1024;

/// Text stored on `events.search_text` for advanced search.
///
/// Built at ingest from the full payload (and by the backfill from `event_details`)
/// so queries never cast JSON to text. Keeps message, ids, and route. Bodies stay
/// in `event_details`.
String eventSearchText(
  Map<String, dynamic> payload, {
  String? message,
  String? userId,
  String? sessionId,
  String? installId,
  String identityMode = 'hashed',
}) {
  final user = _map(payload['user']);
  final network = _map(payload['network']);
  final screen = _map(payload['screen']);
  final ident = identityMode == 'off' ? null : (userId ?? user['id'] ?? user['userId']);
  final parts = [
    _clip(message ?? payload['message']),
    _clip(ident),
    if (identityMode == 'full') ...[
      _clip(user['email']),
      _clip(user['name']),
      _clip(user['phone']),
      _clip(user['username']),
    ],
    _clip(sessionId ?? user['sessionId'] ?? payload['sessionId']),
    _clip(installId),
    _clip(network['url'] ?? network['path'] ?? payload['route'] ?? screen['currentRoute']),
    _clip(screen['currentRoute']),
    _clip(network['method'], 32),
  ];
  final doc = parts.where((p) => p.isNotEmpty).join('\u001f');
  if (doc.length <= eventSearchTextLimit) return doc;
  return doc.substring(0, eventSearchTextLimit);
}

Map<String, dynamic> _map(Object? value) => value is Map ? Map<String, dynamic>.from(value) : const {};

String _clip(Object? value, [int max = eventSearchTextLimit]) {
  final text = value?.toString() ?? '';
  if (text.length <= max) return text;
  return text.substring(0, max);
}
