/// Shared network failure kinds captured by SDK 1.1+ and inferred for older events.

const kNetworkFailureKinds = {
  'dns_lookup_failed',
  'connection_refused',
  'connection_reset',
  'connect_timeout',
  'send_timeout',
  'receive_timeout',
  'tls_handshake_failed',
  'bad_certificate',
  'device_offline',
  'no_route',
  'request_cancelled',
  'socket_closed_mid_response',
  'http_error',
  'unknown',
};

const kClientSideFailureKinds = {'device_offline', 'no_route', 'request_cancelled'};

const kCriticalConfigFailureKinds = {
  'dns_lookup_failed',
  'tls_handshake_failed',
  'bad_certificate',
};

const kServerSideFailureKinds = {
  'connection_refused',
  'connection_reset',
  'connect_timeout',
  'send_timeout',
  'receive_timeout',
  'socket_closed_mid_response',
};

const _httpReasons = {
  400: 'Bad Request',
  401: 'Unauthorized',
  403: 'Forbidden',
  404: 'Not Found',
  408: 'Request Timeout',
  409: 'Conflict',
  413: 'Payload Too Large',
  422: 'Unprocessable Entity',
  429: 'Too Many Requests',
  500: 'Internal Server Error',
  502: 'Bad Gateway',
  503: 'Service Unavailable',
  504: 'Gateway Timeout',
};

/// Prefer `network.failure.kind`; otherwise infer from Dio type + error text.
String? inferNetworkFailureKind(Map network) {
  final failure = network['failure'];
  if (failure is Map) {
    final kind = failure['kind']?.toString().trim();
    if (kind != null && kind.isNotEmpty) return kind;
  }
  final readable = network['readable'];
  if (readable is Map) {
    final stored = readable['failureKind']?.toString().trim();
    if (stored != null && stored.isNotEmpty) return stored;
  }

  final statusCode = int.tryParse('${network['statusCode'] ?? ''}');
  final hasResponse = network['hasResponse'] == true || statusCode != null;
  if (hasResponse && statusCode != null && statusCode >= 400) return 'http_error';
  if (hasResponse && statusCode != null && statusCode < 400) return null;

  final errorType = (network['errorType'] ?? '').toString();
  final error = (network['error'] ?? '').toString();
  final type = errorType.toLowerCase().replaceAll('_', '');
  final text = '$errorType $error'.toLowerCase();

  if (type.contains('cancel')) return 'request_cancelled';
  if (type.contains('receivetimeout') || text.contains('receive timeout')) return 'receive_timeout';
  if (type.contains('connectiontimeout') || type.contains('connecttimeout')) return 'connect_timeout';
  if (type.contains('sendtimeout')) return 'send_timeout';
  if (type.contains('badcertificate')) return 'bad_certificate';

  if (text.contains('failed host lookup')) return 'dns_lookup_failed';
  if (text.contains('connection refused')) return 'connection_refused';
  if (text.contains('connection reset')) return 'connection_reset';
  if (text.contains('handshake') ||
      text.contains('handshakeexception') ||
      text.contains('certificate_verify_failed') ||
      text.contains('certificate')) {
    return 'tls_handshake_failed';
  }
  if (text.contains('connection closed') || text.contains('before full header')) {
    return 'socket_closed_mid_response';
  }
  if (text.contains('broken pipe') || text.contains('software caused connection abort')) {
    return 'connection_reset';
  }
  if (text.contains('connection timed out') || text.contains('errno 110') || text.contains('os error')) {
    return 'connect_timeout';
  }
  if (text.contains('network is unreachable') || text.contains('no route')) return 'no_route';
  if (text.contains('network is down') || text.contains('offline')) return 'device_offline';

  if (!hasResponse || (statusCode == null && error.isNotEmpty)) return 'unknown';
  return null;
}

String networkFailureLabel(String kind, {int? statusCode, String? reason}) {
  if (kind == 'http_error') {
    final phrase = (reason != null && reason.trim().isNotEmpty)
        ? reason.trim()
        : (statusCode != null ? _httpReasons[statusCode] : null);
    if (statusCode != null && phrase != null) return '$statusCode $phrase';
    if (statusCode != null) return 'HTTP $statusCode';
    return 'HTTP error';
  }
  return switch (kind) {
    'dns_lookup_failed' => 'DNS lookup failed',
    'connection_refused' => 'Connection refused',
    'connection_reset' => 'Connection reset',
    'connect_timeout' => 'Connect timeout',
    'send_timeout' => 'Send timeout',
    'receive_timeout' => 'Receive timeout',
    'tls_handshake_failed' => 'TLS handshake failed',
    'bad_certificate' => 'Bad certificate',
    'device_offline' => 'Device offline',
    'no_route' => 'No route',
    'request_cancelled' => 'Request cancelled',
    'socket_closed_mid_response' => 'Connection closed',
    _ => 'No response (unclassified)',
  };
}

bool isClientSideFailureKind(String? kind) => kind != null && kClientSideFailureKinds.contains(kind);
