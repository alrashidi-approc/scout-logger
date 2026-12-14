import 'network_failure.dart';
import 'network_fault.dart';
import 'expected_network.dart';

/// Readable flags that mark a network event as a business outcome, not an incident.
/// Gates add their own `issueWorthy` / `alertWorthy` checks on top.
bool isExpectedOrNonOperationalNetwork(Map readable) =>
    readable['faultKind'] == 'expected' || readable['operationalError'] == false;

Map<String, dynamic> networkReadableFrom(
  Map<String, dynamic> network, {
  Map<int, NetworkFaultClass>? faultOverrides,
  List<ExpectedNetworkResponse>? expectedResponses,
}) {
  final stored = network['readable'] is Map ? Map<String, dynamic>.from(network['readable'] as Map) : <String, dynamic>{};
  final method = network['method']?.toString() ?? 'REQUEST';
  final url = network['url']?.toString() ?? network['path']?.toString() ?? '';
  if (url.isEmpty) return stored;

  final statusCode = int.tryParse('${network['statusCode'] ?? ''}');
  final hasResponse = network['hasResponse'] == true || statusCode != null;
  final error = network['error']?.toString();
  final errorType = network['errorType']?.toString();
  final durationMs = network['durationMs'];

  final expected = matchExpectedNetworkResponse(
    rules: expectedResponses ?? const [],
    method: method,
    url: url,
    statusCode: statusCode,
    hasResponse: hasResponse,
    errorType: errorType,
    error: error,
    failureKind: inferNetworkFailureKind(network),
  );
  final fault = expected != null
      ? expectedNetworkFaultInfo(note: expected.displayLabel)
      : classifyNetworkFault(network, faultOverrides: faultOverrides);

  final outcome = fault.faultClass == NetworkFaultClass.success
      ? 'success'
      : !hasResponse
          ? 'no_response'
          : statusCode != null && statusCode >= 400
              ? 'http_error'
              : error != null
                  ? 'failed'
                  : 'success';

  final path = _shortUrl(url);
  final duration = durationMs is num ? _fmtMs(durationMs.toInt()) : null;
  final title = switch (outcome) {
    'success' => '$method $path succeeded (${statusCode ?? 'OK'})',
    'http_error' => '$method $path failed with HTTP $statusCode',
    'no_response' => '$method $path — no response${errorType != null ? ' ($errorType)' : ''}',
    _ => '$method $path failed',
  };

  final built = <String, dynamic>{
    'title': title,
    'outcome': outcome,
    'outcomeLabel': _outcomeLabel(outcome),
    'fault': fault.toJson(),
    'faultClass': fault.faultClass.name,
    'faultKind': fault.kind,
    'faultLabel': fault.label,
    if (fault.failureKind != null) 'failureKind': fault.failureKind,
    if (fault.failureLabel != null) 'failureLabel': fault.failureLabel,
    if (fault.kind == 'transport')
      'transportClass': fault.operationalError == false
          ? 'client_offline'
          : (fault.failureKind != null && fault.failureKind!.contains('timeout') ? 'timeout' : 'server_unreachable'),
    'actionHint': fault.actionHint,
    'alertWorthy': fault.alertWorthy,
    'issueWorthy': fault.issueWorthy,
    'operationalError': fault.operationalError,
    'lines': [
      'The app sent a $method request to $url.',
      if (hasResponse)
        'Server responded with HTTP $statusCode (${fault.label}).'
      else
        'No response was received${error != null ? ' — $error' : ''}.',
      if (duration != null) 'Completed in $duration.',
      if (fault.actionHint.isNotEmpty) fault.actionHint,
    ],
    'request': {
      'method': method,
      'url': url,
      'path': path,
      'summary': '$method $path',
    },
    'response': {
      'hasResponse': hasResponse,
      if (statusCode != null) 'statusCode': statusCode,
      'summary': hasResponse ? _statusLabel(statusCode ?? 0, fault) : (error ?? 'No response'),
      if (error != null) 'error': error,
      if (errorType != null) 'errorType': errorType,
    },
    if (duration != null) 'duration': duration,
  };

  if (stored.isEmpty) return built;
  // Server classification (mapping + expected rules) wins over a previously stored fault.
  return {
    ...stored,
    ...built,
    'fault': built['fault'],
    'faultClass': built['faultClass'],
    'faultKind': built['faultKind'],
    'faultLabel': built['faultLabel'],
    if (built['failureKind'] != null) 'failureKind': built['failureKind'],
    if (built['failureLabel'] != null) 'failureLabel': built['failureLabel'],
    'actionHint': built['actionHint'],
    'alertWorthy': built['alertWorthy'],
    'issueWorthy': built['issueWorthy'],
    'operationalError': built['operationalError'],
  };
}

String _shortUrl(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null) return url;
  // Drop query strings — they often contain tokens/PII and clutter titles.
  return uri.path.isEmpty ? '/' : uri.path;
}

String _fmtMs(int ms) {
  if (ms < 1000) return '${ms}ms';
  final sec = ms / 1000;
  return sec >= 10 ? '${sec.round()}s' : '${sec.toStringAsFixed(1)}s';
}

String _outcomeLabel(String outcome) => switch (outcome) {
      'success' => 'Success',
      'http_error' => 'HTTP error',
      'no_response' => 'No response',
      _ => 'Failed',
    };

String _statusLabel(int code, NetworkFaultInfo fault) {
  if (code < 400) return 'OK';
  return fault.label;
}
